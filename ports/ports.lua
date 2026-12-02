-- ports.lua -- Rex action: list TCP ports in LISTEN state and close the
-- processes holding them, from the command palette.
--
-- Load from ~/.config/rex/init.lua:
--   dofile(os.getenv("HOME") .. "/person/rex-plugins/ports/ports.lua")
-- then run `rex config reload` (or restart Rex).
--
-- Palette: "Ports: Close a Listening Port"
-- Key:     Option+Cmd+P
-- CLI:     rex do ports
--
-- Only processes owned by you are listed (they are also the only ones you can
-- signal). Rex itself is never signalled.

local M = {}

M.all_users = false

local PROTECTED = { Rex = true, rex = true }

local function find_exec(name, candidates)
  for _, p in ipairs(candidates or {}) do
    local f = io.open(p, "r")
    if f then
      f:close()
      return p
    end
  end
  for dir in (os.getenv("PATH") or ""):gmatch("[^:]+") do
    local p = dir .. "/" .. name
    local f = io.open(p, "r")
    if f then
      f:close()
      return p
    end
  end
  return nil
end

local lsof = find_exec("lsof", { "/usr/sbin/lsof", "/usr/bin/lsof", "/sbin/lsof", "/bin/lsof" })
local ss = find_exec("ss", { "/usr/sbin/ss", "/usr/bin/ss", "/sbin/ss", "/bin/ss" })
local kill = find_exec("kill", { "/bin/kill", "/usr/bin/kill" }) or "kill"
local id = find_exec("id", { "/usr/bin/id", "/bin/id" })
local ps = find_exec("ps", { "/bin/ps", "/usr/bin/ps" })
local sleep_bin = find_exec("sleep", { "/bin/sleep", "/usr/bin/sleep" })

-- rex.sleep exists in scripts but is nil inside an action defined in the
-- configuration file, so wait through the sleep command there.
local function pause(seconds)
  if rex.sleep then
    rex.sleep(seconds)
  elseif sleep_bin then
    rex.exec({ sleep_bin, tostring(seconds) }, { timeout = 5 })
  end
end

local function scan_lsof()
  local r, err = rex.exec({ lsof, "-nP", "-w", "-iTCP", "-sTCP:LISTEN", "-FpcPnu" }, { timeout = 10 })
  if r == nil then return nil, err end
  if not r.ok and (r.stdout or "") == "" then
    if r.code == 1 then return {} end
    return nil, ((r.stderr or ""):gsub("%s+$", "") ~= "" and (r.stderr or ""):gsub("%s+$", ""))
      or ("lsof exited with " .. tostring(r.code))
  end

  local rows, pid, cmd, uid = {}, nil, nil, nil
  for line in (r.stdout or ""):gmatch("[^\r\n]+") do
    local tag, value = line:sub(1, 1), line:sub(2)
    if tag == "p" then
      pid, cmd, uid = tonumber(value), nil, nil
    elseif tag == "c" then
      cmd = value
    elseif tag == "u" then
      uid = tonumber(value)
    elseif tag == "n" then
      local port = tonumber(value:match(":(%d+)$"))
      if pid and port then
        rows[#rows + 1] = { pid = pid, cmd = cmd or "?", port = port, addr = value, uid = uid }
      end
    end
  end
  return rows
end

local function scan_ss()
  local r, err = rex.exec({ ss, "-lntp" }, { timeout = 10 })
  if r == nil then return nil, err end
  if not r.ok and (r.stdout or "") == "" then
    return nil, ((r.stderr or ""):gsub("%s+$", "") ~= "" and (r.stderr or ""):gsub("%s+$", ""))
      or ("ss exited with " .. tostring(r.code))
  end

  local rows = {}
  for line in (r.stdout or ""):gmatch("[^\r\n]+") do
    local local_addr = line:match("^%S+%s+%d+%s+%d+%s+(%S+)")
    local port = local_addr and tonumber(local_addr:match(":(%d+)$"))
    if port then
      local cmd, pid = line:match('%(%("([^"]*)",pid=(%d+)')
      rows[#rows + 1] = { pid = tonumber(pid) or 0, cmd = cmd or "?", port = port, addr = local_addr }
    end
  end
  return rows
end

local function current_uid()
  if not id then return nil end
  local r = rex.exec({ id, "-u" }, { timeout = 5 })
  if r and r.ok then return tonumber(r.stdout) end
  return nil
end

local function fmt_uptime(etime)
  if not etime then return nil end
  local days, hours, mins, _ = etime:match("^(%d+)%-(%d+):(%d+):(%d+)$")
  if days then return days .. "d" .. hours .. "h" end
  hours, mins = etime:match("^(%d+):(%d+):(%d+)$")
  if hours then return hours .. "h" .. mins .. "m" end
  mins = etime:match("^(%d+):(%d+)$")
  if mins then return mins .. "m" end
  return etime
end

local function shorten(text, limit)
  text = (text or ""):gsub("%s+$", "")
  if #text > limit then return text:sub(1, limit - 1) .. "…" end
  return text
end

local function home_short(path)
  local home = os.getenv("HOME")
  if home and home ~= "" and path:sub(1, #home) == home then
    return "~" .. path:sub(#home + 1)
  end
  return path
end

-- The command line usually repeats the working directory; show it relative to
-- the directory instead so the row stays readable.
local function strip_dir(text, dir)
  if not text or not dir or #dir < 2 then return text end
  local pattern = dir:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0")
  return (text:gsub(pattern, "."))
end

-- nil when the command line says nothing beyond the process name.
local function command_hint(e)
  local cmd = e.command
  if not cmd or cmd == "" then return nil end
  local base = cmd:match("^(%S+)")
  local name = base and base:match("([^/]+)$")
  if base and name == e.cmd and not cmd:match("%s") then return nil end
  return strip_dir(cmd, e.cwd)
end

-- ps for the command line, uptime, CPU and memory; lsof for the working
-- directory. Both are best-effort: a missing field just drops out of the UI.
local function process_info(pids)
  local info = {}
  if #pids == 0 then return info end
  local list = table.concat(pids, ",")

  if ps then
    local r = rex.exec(
      { ps, "-ww", "-o", "pid=,ppid=,etime=,pcpu=,pmem=,user=,command=", "-p", list },
      { timeout = 10 })
    if r and r.ok then
      for line in (r.stdout or ""):gmatch("[^\r\n]+") do
        local pid, ppid, etime, cpu, mem, user, command =
          line:match("^%s*(%d+)%s+(%d+)%s+(%S+)%s+([%d%.]+)%s+([%d%.]+)%s+(%S+)%s+(.+)$")
        if pid then
          info[tonumber(pid)] = {
            ppid = tonumber(ppid),
            etime = etime,
            cpu = tonumber(cpu),
            mem = tonumber(mem),
            user = user,
            command = command,
          }
        end
      end
    end
  end

  if lsof then
    local r = rex.exec({ lsof, "-nP", "-w", "-a", "-p", list, "-d", "cwd", "-Fn" }, { timeout = 10 })
    if r and r.ok then
      local pid
      for line in (r.stdout or ""):gmatch("[^\r\n]+") do
        local tag, value = line:sub(1, 1), line:sub(2)
        if tag == "p" then
          pid = tonumber(value)
        elseif tag == "n" and pid and info[pid] then
          info[pid].cwd = value
        end
      end
    end
  end

  return info
end

local function scope(addrs)
  local reach = "local"
  for _, addr in ipairs(addrs) do
    local host = addr:gsub(":(%d+)$", "")
    if host == "*" or host == "" or host == "0.0.0.0" or host == "[::]" or host == "::" then
      return "all"
    elseif host:match("^127%.") or host == "[::1]" or host == "::1" or host == "localhost" then
      -- loopback, keep looking for something wider
    else
      reach = "lan"
    end
  end
  return reach
end

-- Returns a list of { pid, cmd, port, addrs = { ... }, cwd, command, uptime,
-- user, cpu, mem }, one per process/port.
function M.scan()
  local rows, err
  if lsof then
    rows, err = scan_lsof()
  elseif ss then
    rows, err = scan_ss()
  else
    return nil, "找不到 lsof 或 ss，无法列出监听端口"
  end
  if rows == nil then return nil, err end

  local uid = (not M.all_users and lsof) and current_uid() or nil

  local entries, index = {}, {}
  for _, row in ipairs(rows) do
    if uid == nil or row.uid == nil or row.uid == uid then
      local key = row.pid .. ":" .. row.port
      local e = index[key]
      if not e then
        e = { pid = row.pid, cmd = row.cmd, port = row.port, addrs = {} }
        index[key] = e
        entries[#entries + 1] = e
      end
      local seen = false
      for _, a in ipairs(e.addrs) do
        if a == row.addr then
          seen = true
          break
        end
      end
      if not seen then e.addrs[#e.addrs + 1] = row.addr end
    end
  end

  local pids, seen_pid = {}, {}
  for _, e in ipairs(entries) do
    if not seen_pid[e.pid] then
      seen_pid[e.pid] = true
      pids[#pids + 1] = tostring(e.pid)
    end
  end
  local info = process_info(pids)
  for _, e in ipairs(entries) do
    local d = info[e.pid]
    if d then
      e.cwd = d.cwd
      e.command = d.command
      e.uptime = fmt_uptime(d.etime)
      e.user = d.user
      e.cpu = d.cpu
      e.mem = d.mem
    end
    e.scope = scope(e.addrs)
  end

  table.sort(entries, function(a, b)
    if a.port ~= b.port then return a.port < b.port end
    return a.pid < b.pid
  end)
  return entries
end

local function send(pid, sig)
  local r, err = rex.exec({ kill, "-" .. sig, tostring(pid) }, { timeout = 5 })
  if r == nil then return nil, err end
  if not r.ok then
    local msg = ((r.stderr or ""):gsub("%s+$", ""))
    return nil, msg ~= "" and msg or ("kill exited with " .. tostring(r.code))
  end
  return true
end

local function running(pid)
  local r = rex.exec({ kill, "-0", tostring(pid) }, { timeout = 5 })
  return r ~= nil and r.ok
end

-- Signals every distinct process behind `entries` with `sig` (default TERM),
-- waits up to two seconds, and reports who actually exited.
function M.close(entries, sig)
  sig = sig or "TERM"

  local by_pid, order = {}, {}
  for _, e in ipairs(entries) do
    local g = by_pid[e.pid]
    if not g then
      g = { pid = e.pid, cmd = e.cmd, ports = {}, cwd = e.cwd, command = e.command }
      by_pid[e.pid] = g
      order[#order + 1] = g
    end
    g.ports[#g.ports + 1] = e.port
  end

  local result = { signalled = {}, closed = {}, surviving = {}, failed = {}, skipped = {} }

  for _, g in ipairs(order) do
    table.sort(g.ports)
    if PROTECTED[g.cmd] then
      result.skipped[#result.skipped + 1] = g
    else
      local ok, err = send(g.pid, sig)
      if ok then
        result.signalled[#result.signalled + 1] = g
      else
        result.failed[#result.failed + 1] = { pid = g.pid, cmd = g.cmd, ports = g.ports, error = err }
      end
    end
  end

  local deadline = 2.0
  while deadline > 0 do
    local any = false
    for _, g in ipairs(result.signalled) do
      if running(g.pid) then
        any = true
        break
      end
    end
    if not any then break end
    pause(0.1)
    deadline = deadline - 0.1
  end

  for _, g in ipairs(result.signalled) do
    if running(g.pid) then
      result.surviving[#result.surviving + 1] = g
    else
      result.closed[#result.closed + 1] = g
    end
  end
  result.signalled = nil
  return result
end

local function describe(g)
  return {
    pid = g.pid,
    cmd = g.cmd,
    ports = g.ports,
    cwd = g.cwd,
    command = g.command,
  }
end

local function summary(result)
  local out = { closed = {}, failed = {}, skipped = {} }
  for _, g in ipairs(result.closed) do out.closed[#out.closed + 1] = describe(g) end
  for _, g in ipairs(result.surviving) do
    out.failed[#out.failed + 1] = { pid = g.pid, cmd = g.cmd, ports = g.ports, error = "still running" }
  end
  for _, g in ipairs(result.failed) do out.failed[#out.failed + 1] = g end
  for _, g in ipairs(result.skipped) do out.skipped[#out.skipped + 1] = describe(g) end
  return out
end

rex.action {
  name = "ports",
  title = "Ports: Close a Listening Port",
  description = "Lists TCP ports in LISTEN state, then ends the processes you pick (SIGTERM, then SIGKILL on request).",
  category = "Ports",
  keywords = "port lsof kill listen pid",
  args = { port = "integer?", pid = "integer?", force = "boolean?" },
  run = function(ctx, args)
    local entries, err = M.scan()
    if entries == nil then error(err, 0) end

    if #entries == 0 then
      rex.ui.pick { title = "监听端口", items = { { id = "none", title = "没有发现监听端口" } } }
      return { ports = {} }
    end

    -- Non-interactive: `rex do ports port=3000` closes without a palette.
    if args.port or args.pid then
      local chosen = {}
      for _, e in ipairs(entries) do
        if (not args.port or e.port == args.port) and (not args.pid or e.pid == args.pid) then
          chosen[#chosen + 1] = e
        end
      end
      if #chosen == 0 then error("没有找到匹配的监听端口", 0) end
      local result = M.close(chosen, args.force and "KILL" or "TERM")
      return summary(result)
    end

    local items = {}
    for _, e in ipairs(entries) do
      local parts = {}
      if e.cwd then parts[#parts + 1] = home_short(e.cwd) end
      local hint = command_hint(e)
      if hint then parts[#parts + 1] = shorten(hint, 72) end
      parts[#parts + 1] = "pid " .. e.pid
      if e.uptime then parts[#parts + 1] = e.uptime end

      items[#items + 1] = {
        id = e.pid .. ":" .. e.port,
        title = tostring(e.port) .. " · " .. e.cmd,
        subtitle = table.concat(parts, " · "),
        detail = shorten(table.concat(e.addrs, " "), 36),
        icon = (e.scope == "local") and "server" or "globe",
      }
    end

    local picked, why = rex.ui.pick {
      title = "监听端口（选中后结束进程）",
      placeholder = "过滤端口 / 进程名 / pid",
      confirm = "关闭进程",
      multiple = true,
      items = items,
    }
    if picked == nil then
      if why ~= "cancelled" then rex.log("warn", "ports: " .. tostring(why)) end
      return
    end

    local chosen, wanted = {}, {}
    for _, item_id in ipairs(picked) do wanted[item_id] = true end
    for _, e in ipairs(entries) do
      if wanted[e.pid .. ":" .. e.port] then chosen[#chosen + 1] = e end
    end
    if #chosen == 0 then return { closed = {}, failed = {}, skipped = {} } end

    local result = M.close(chosen, "TERM")

    if #result.surviving > 0 then
      local survivors = {}
      for _, g in ipairs(result.surviving) do
        local parts = { "端口 " .. table.concat(g.ports, ", ") }
        if g.cwd then parts[#parts + 1] = home_short(g.cwd) end
        if g.command then parts[#parts + 1] = shorten(strip_dir(g.command, g.cwd), 60) end
        survivors[#survivors + 1] = {
          id = tostring(g.pid),
          title = "pid " .. g.pid .. " · " .. g.cmd,
          subtitle = table.concat(parts, " · "),
          selected = true,
          icon = "server",
        }
      end
      local force = rex.ui.pick {
        title = "以下进程没有响应 SIGTERM",
        confirm = "强制关闭（SIGKILL）",
        multiple = true,
        items = survivors,
      }
      if force then
        local wanted_pid, forced = {}, {}
        for _, pid_text in ipairs(force) do wanted_pid[tonumber(pid_text)] = true end
        for _, g in ipairs(result.surviving) do
          if wanted_pid[g.pid] then
            for _, port in ipairs(g.ports) do
              forced[#forced + 1] = { pid = g.pid, cmd = g.cmd, port = port }
            end
          end
        end
        if #forced > 0 then
          local second = M.close(forced, "KILL")
          for _, g in ipairs(second.closed) do result.closed[#result.closed + 1] = g end
          for _, g in ipairs(second.surviving) do result.surviving[#result.surviving + 1] = g end
          for _, g in ipairs(second.failed) do result.failed[#result.failed + 1] = g end
          -- drop the ones that just exited from surviving
          local still = {}
          for _, g in ipairs(result.surviving) do
            if not wanted_pid[g.pid] then still[#still + 1] = g end
          end
          result.surviving = still
        end
      end
    end

    local out = summary(result)
    rex.log("info", string.format("ports: closed %d, failed %d, skipped %d",
      #out.closed, #out.failed, #out.skipped))
    return out
  end,
}

if rex.bind and rex.session_id == nil then
  rex.bind("alt+cmd+p", "ports")
end

return M
