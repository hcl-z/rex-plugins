-- test.lua -- offline harness for ports.lua, run with luajit.
-- Stubs the `rex` table so the module can be driven without Rex running.
--
--   TEST_PORT=8912 luajit test.lua              # normal process, SIGTERM closes it
--   TEST_PORT2=8914 luajit test.lua             # process ignoring SIGTERM, force path
--
-- Start a fixture first, e.g. python3 -m http.server 8912 --bind 127.0.0.1

local TEST_PORT = tonumber(os.getenv("TEST_PORT") or "0")
local TEST_PORT2 = tonumber(os.getenv("TEST_PORT2") or "0")
local VERBOSE = os.getenv("VERBOSE") == "1"

assert(TEST_PORT > 0 or TEST_PORT2 > 0, "set TEST_PORT and/or TEST_PORT2")

local function quote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

-- LuaJIT's io.popen:close() drops the exit status, so go through os.execute
-- and a temp file to keep stdout and the status apart.
local function run_argv(argv)
  local parts = {}
  for _, a in ipairs(argv) do parts[#parts + 1] = quote(a) end
  local tmp = os.tmpname()
  local status = os.execute(table.concat(parts, " ") .. " >" .. quote(tmp) .. " 2>/dev/null")
  local out = ""
  local f = io.open(tmp, "r")
  if f then
    out = f:read("*a")
    f:close()
  end
  os.remove(tmp)
  return { ok = (status == 0), code = status, stdout = out, stderr = "" }
end

local picks = { answers = {} }
local action

rex = {
  exec = function(argv) return run_argv(argv) end,
  -- Deliberately absent: rex.sleep is nil inside an action defined in the
  -- config file, which is where the module runs in Rex. The module must work
  -- without it.
  log = function(level, msg)
    if VERBOSE then io.stderr:write("[log:" .. tostring(level) .. "] " .. tostring(msg) .. "\n") end
  end,
  bind = function(key, name) picks.bound = { key = key, name = name } end,
  json = { encode = function() return "" end },
  ui = {
    pick = function(opts)
      picks[#picks + 1] = opts
      return table.remove(picks.answers, 1)
    end,
  },
  action = function(def) action = def end,
  session_id = nil,
}

local M = dofile("ports.lua")

local failures = 0
local function check(cond, label)
  if cond then
    print("PASS  " .. label)
  else
    failures = failures + 1
    print("FAIL  " .. label)
  end
end

local function find(entries, port)
  for _, e in ipairs(entries) do
    if e.port == port then return e end
  end
  return nil
end

local function listed(port, pid)
  local entries = assert(M.scan())
  local e = find(entries, port)
  return e ~= nil and e.pid == pid
end

local first = assert(M.scan())
print("listeners found: " .. #first)
if VERBOSE then
  for _, e in ipairs(first) do
    print(string.format("  %-6d %-20s pid=%-6d %-8s %s | %s | %s",
      e.port, e.cmd, e.pid, e.scope or "?", e.cwd or "?", e.uptime or "?",
      e.command or ""))
  end
end

check(picks.bound and picks.bound.name == "ports", "action bound to alt+cmd+p in config context")

-- A normal listener: SIGTERM is enough, the SIGKILL prompt is never reached.
if TEST_PORT > 0 then
  print("-- case 1: plain TERM, port " .. TEST_PORT)
  local startup = assert(M.scan())
  local target = find(startup, TEST_PORT)
  check(target ~= nil, "scan lists the fixture port " .. TEST_PORT)
  if target then
    check(target.cwd ~= nil and target.cwd:match("/") ~= nil, "scan carries the working directory")
    check(target.command ~= nil and target.command:match("http%.server") ~= nil,
      "scan carries the full command line")
    check(target.uptime ~= nil, "scan carries the uptime")
    check(target.scope == "local", "loopback-only listener is scoped to local")
    picks.answers = { { target.pid .. ":" .. target.port } }
    local result = action.run({ origin = "api" }, {})
    if VERBOSE then
      for _, opt in ipairs(picks) do
        if type(opt) == "table" and opt.items then
          for _, item in ipairs(opt.items) do
            print(string.format("  item | %-18s | %-90s | %s", item.title, item.subtitle, item.detail or ""))
          end
        end
      end
    end
    check(#result.closed == 1, "the fixture process was closed")
    check(result.closed[1] ~= nil and result.closed[1].pid == target.pid,
      "closed the process that held the port")
    check(not listed(TEST_PORT, target.pid), "port is no longer listed after closing")
  end
end

-- A process that ignores SIGTERM: the second prompt must offer SIGKILL and the
-- process must be gone afterwards.
if TEST_PORT2 > 0 then
  print("-- case 2: process ignoring SIGTERM, port " .. TEST_PORT2)
  local startup = assert(M.scan())
  local target = find(startup, TEST_PORT2)
  check(target ~= nil, "scan lists the stubborn fixture port " .. TEST_PORT2)
  if target then
    picks.answers = {
      { target.pid .. ":" .. target.port },
      { tostring(target.pid) },
    }
    local result = action.run({ origin = "api" }, {})
    check(#result.closed == 1, "the stubborn process was force-closed")
    check(#result.failed == 0, "no failures reported after SIGKILL")
    check(not listed(TEST_PORT2, target.pid), "port is no longer listed after SIGKILL")
  end
end

os.exit(failures == 0 and 0 or 1)
