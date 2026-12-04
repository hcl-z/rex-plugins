-- autocmd.lua -- run commands automatically when a terminal enters a directory.
--
-- Load from ~/.config/rex/init.lua:
--   dofile(os.getenv("HOME") .. "/person/rex-plugins/autocmd/autocmd.lua")
-- then run `rex config reload`.
--
-- Palette: "Autocmd: Add a Rule for This Directory", "Autocmd: Manage…"
-- CLI:     rex do autocmd, rex do autocmd_manage
--
-- A rule matches the directory a terminal reports (the shell's OSC 7, which it
-- sends on every prompt) and types the command at that prompt. Storage is
-- ~/.config/rex/autocmd.json.

local M = {}

local HOME = os.getenv("HOME") or ""
M.path = HOME .. "/.config/rex/autocmd.json"

local function trim(text)
  return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function notice(title, message)
  rex.ui.pick { title = title, items = { { id = "none", title = message } } }
end

-- Storage ------------------------------------------------------------------

function M.load(path)
  local f = io.open(path or M.path, "r")
  if not f then return { enabled = true, rules = {} } end
  local text = f:read("*a")
  f:close()

  if (path == nil or path == M.path) and M.loaded and M.loaded.text == text then
    return M.loaded.data
  end

  local ok, data = pcall(rex.json.decode, text)
  if not ok or type(data) ~= "table" or type(data.rules) ~= "table" then
    rex.log("warn", "autocmd: ignoring unreadable " .. (path or M.path))
    return { enabled = true, rules = {} }
  end
  if data.enabled == nil then data.enabled = true end
  M.loaded = { text = text, data = data }
  return data
end

function M.save(data, path)
  local target = path or M.path
  local text, encode_err = rex.json.encode(data, { indent = true })
  if text == nil then return nil, encode_err or "encode failed" end

  local tmp = target .. ".tmp"
  local f, open_err = io.open(tmp, "w")
  if not f then return nil, open_err end
  f:write(text)
  f:close()

  local ok, rename_err = os.rename(tmp, target)
  if not ok then return nil, rename_err or "rename failed" end
  if target == M.path then M.loaded = nil end
  return true
end

-- Paths --------------------------------------------------------------------

-- OSC 7 sends a file:// URL, OSC 9 and 1337 a plain path. Rex passes whichever
-- the program used straight through.
function M.decode_pwd(value)
  if type(value) ~= "string" or value == "" then return nil end

  local path = value
  local scheme, rest = value:match("^(%a[%w+.-]*)://(.+)$")
  if scheme then
    if scheme ~= "file" then return nil end
    -- Drop the host: file://host/path. A file:///path has an empty host.
    path = rest:match("^[^/]*(/.*)$") or ("/" .. rest)
  end
  path = path:gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end)
  if path == "" then return nil end
  return path
end

local function expand_home(path)
  if HOME == "" then return path end
  if path == "~" then return HOME end
  if path:sub(1, 2) == "~/" then return HOME .. path:sub(2) end
  return path
end

local function strip_trailing_slash(path)
  while #path > 1 and path:sub(-1) == "/" do
    path = path:sub(1, -2)
  end
  return path
end

-- A leading "~" is expanded and a trailing "/" ignored. Patterns with glob
-- characters match against the whole path; a plain path also covers the
-- directories below it.
function M.normalize_pattern(pattern)
  local path = expand_home(trim(pattern))
  return strip_trailing_slash(path)
end

local function split_segments(path)
  local parts = {}
  for part in path:gmatch("[^/]+") do parts[#parts + 1] = part end
  return parts
end

local function segment_matches(pattern, segment)
  local out = "^"
  for i = 1, #pattern do
    local ch = pattern:sub(i, i)
    if ch == "*" then
      out = out .. "[^/]*"
    elseif ch == "?" then
      out = out .. "[^/]"
    else
      out = out .. ch:gsub("%p", "%%%0")
    end
  end
  return segment:match(out .. "$") ~= nil
end

-- "**" stands for any number of whole directories, so /w/**/src matches both
-- /w/src and /w/a/b/src.
local function glob_matches(pattern, path)
  local pats, segs = split_segments(pattern), split_segments(path)

  local function walk(pi, si)
    if pi > #pats then return si > #segs end
    local segment = pats[pi]
    if segment == "**" then
      for skip = si, #segs + 1 do
        if walk(pi + 1, skip) then return true end
      end
      return false
    end
    if si > #segs then return false end
    return segment_matches(segment, segs[si]) and walk(pi + 1, si + 1)
  end

  return walk(1, 1)
end

function M.matches(pattern, path)
  local p = M.normalize_pattern(pattern)
  local target = strip_trailing_slash(expand_home(path))
  if p == "" or target == "" then return false end

  if p:find("[*?]") then
    return glob_matches(p, target)
  end
  return target == p or target:sub(1, #p + 1) == p .. "/"
end

-- Decisions ----------------------------------------------------------------

local function rule_on(rule)
  if rule.on == "open" then return "open" end
  return "enter"
end

-- Pure: which rules run for one pwd report. `state` is the per-block record
-- kept by the handler ({ pwd = last path, fired = set, opened = bool }).
-- Returns a list of rule tables and the updated state.
function M.plan(rules, path, state)
  state = state or {}
  local is_open = not state.opened
  local changed = state.pwd ~= path

  local next_state = {
    pwd = path,
    opened = true,
    fired = changed and {} or state.fired or {},
  }

  local matched = {}
  if not changed and not is_open then return matched, next_state end

  for _, rule in ipairs(rules) do
    if type(rule) == "table" and type(rule.path) == "string" and type(rule.command) == "string" then
      local kind = rule_on(rule)
      local wants = (kind == "enter" and changed) or (kind == "open" and is_open)
      if wants and not next_state.fired[rule] and M.matches(rule.path, path) then
        next_state.fired[rule] = true
        matched[#matched + 1] = rule
      end
    end
  end
  return matched, next_state
end

-- Runtime ------------------------------------------------------------------
--
-- This Rex version only runs rex.on handlers in a script, not in init.lua, so
-- a long-lived watcher registers them: see watch.lua. init.lua loads this file
-- for the actions and the storage helpers alone.

local block_state = {}

local function run_commands(block_id, rules)
  for _, rule in ipairs(rules) do
    local result, err = rex.block.call("com.superlogical.terminal", "write", {
      block_id = block_id,
      data = rule.command .. "\r",
    })
    if result == nil then
      rex.log("warn", "autocmd: write failed: " .. tostring(err))
      return
    end
    rex.log("info", "autocmd: ran " .. tostring(rule.command) .. " for " .. tostring(rule.path))
  end
end

function M.listen()
  block_state = {}

  rex.on("com.superlogical.terminal.pwd_changed", function(_, ev)
    if type(ev) ~= "table" or type(ev.block_id) ~= "string" then return end
    local reported = ev.pwd or (type(ev.payload) == "table" and ev.payload.pwd)
    local path = M.decode_pwd(reported)
    if path == nil then return end

    local data = M.load()
    if data.enabled == false then return end

    local rules, next_state = M.plan(data.rules, path, block_state[ev.block_id])
    block_state[ev.block_id] = next_state
    if #rules > 0 then run_commands(ev.block_id, rules) end
  end)

  rex.on("block_closed", function(_, ev)
    if type(ev) == "table" and ev.block_id then block_state[ev.block_id] = nil end
  end)
end

-- Management ---------------------------------------------------------------

local function focused_cwd()
  local r = rex.block.call("com.superlogical.terminal", "pwd", {})
  if type(r) ~= "table" or not r.pwd then return nil end
  return M.decode_pwd(r.pwd)
end

local function add_rule(data)
  local cwd = focused_cwd()
  local path, path_why = rex.ui.input {
    title = "目录",
    placeholder = "/path 或 ~/path，支持 * 与 **",
    value = cwd,
    confirm = "下一步",
  }
  if path == nil then return nil, path_why end
  path = trim(path)
  if path == "" then return nil, "目录不能为空" end

  local command, command_why = rex.ui.input {
    title = "进入目录后执行",
    placeholder = "例如：nvm use 20",
    confirm = "保存",
  }
  if command == nil then return nil, command_why end
  command = trim(command)
  if command == "" then return nil, "命令不能为空" end

  local rule = { path = path, command = command, on = "enter" }
  data.rules[#data.rules + 1] = rule
  local ok, err = M.save(data)
  if not ok then return nil, "保存失败：" .. tostring(err) end
  return rule
end

local function rule_kind_label(rule)
  return rule.on == "open" and "新窗口" or "进入目录"
end

local function rule_items(rules)
  local items = {}
  for index, rule in ipairs(rules) do
    items[#items + 1] = {
      id = tostring(index),
      title = rule.path,
      subtitle = rule.command,
      detail = rule_kind_label(rule),
      icon = "terminal",
    }
  end
  items[#items + 1] = { id = "__new", title = "＋ 新建规则", subtitle = "为当前目录添加一条", icon = "plus" }
  return items
end

rex.action {
  name = "autocmd",
  title = "Autocmd: Add a Rule for This Directory",
  description = "Adds a rule that runs a command when a terminal enters a directory.",
  category = "Autocmd",
  keywords = "autocmd directory cd hook rule",
  run = function(ctx, args)
    local data = M.load()
    local rule, why = add_rule(data)
    if rule == nil then
      if why ~= "cancelled" then
        rex.log("warn", "autocmd: " .. tostring(why))
        notice("Autocmd", tostring(why))
      end
      return
    end
    return { path = rule.path, command = rule.command }
  end,
}

rex.action {
  name = "autocmd_manage",
  title = "Autocmd: Manage…",
  description = "Lists rules, adds one, or deletes one.",
  category = "Autocmd",
  keywords = "autocmd manage rules delete",
  run = function(ctx, args)
    local data = M.load()
    local picked, why = rex.ui.pick {
      title = "Autocmd",
      placeholder = "搜索，或选择新建",
      confirm = "选择",
      items = rule_items(data.rules),
    }
    if picked == nil then
      if why ~= "cancelled" then rex.log("warn", "autocmd_manage: " .. tostring(why)) end
      return
    end

    if picked == "__new" then
      local rule, add_why = add_rule(data)
      if rule == nil then
        if add_why ~= "cancelled" then rex.log("warn", "autocmd_manage: " .. tostring(add_why)) end
        return
      end
      return { added = rule.path }
    end

    local index = tonumber(picked)
    local rule = data.rules[index]
    if rule == nil then return end

    local operation = rex.ui.pick {
      title = rule.path,
      placeholder = "选择操作",
      items = {
        { id = "delete", title = "删除", subtitle = rule.command, icon = "tag" },
      },
    }
    if operation == nil then return end

    table.remove(data.rules, index)
    local ok, err = M.save(data)
    if not ok then
      notice("Autocmd", "保存失败：" .. tostring(err))
      return
    end
    return { deleted = rule.path }
  end,
}

return M
