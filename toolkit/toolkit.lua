-- toolkit.lua -- two small Rex actions aimed at the repeated bits of a dev day:
--
--   task  Run a package.json script of the focused terminal's project in a
--         new split (package manager detected from the lock file).
--   hist  Pick a recent shell command and type it at the focused prompt.
--
-- Load from ~/.config/rex/init.lua:
--   dofile(os.getenv("HOME") .. "/person/rex-plugins/toolkit/toolkit.lua")
-- then run `rex config reload`.
--
-- Palette: "Tasks: Run a package.json Script", "History: Insert a Recent Command"
-- Keys:    Option+Cmd+T, Option+Cmd+H
-- CLI:     rex do task [dir=…], rex do hist

local M = {}

local function read_file(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local text = f:read("*a")
  f:close()
  return text
end

local function exists(path)
  local f = io.open(path, "r")
  if f then
    f:close()
    return true
  end
  return false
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

local function decode_file_url(value)
  local path = value:gsub("^file://[^/]*", "")
  path = path:gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end)
  return path
end

local function shquote(text)
  return "'" .. text:gsub("'", "'\\''") .. "'"
end

local function focused_cwd()
  local r = rex.block.call("com.superlogical.terminal", "pwd", {})
  if type(r) ~= "table" or not r.pwd then return nil end
  return decode_file_url(r.pwd)
end

-- Identifies the package manager from the lock files next to package.json.
function M.package_manager(dir)
  if exists(dir .. "/bun.lockb") or exists(dir .. "/bun.lock") then return "bun" end
  if exists(dir .. "/pnpm-lock.yaml") then return "pnpm" end
  if exists(dir .. "/yarn.lock") then return "yarn" end
  return "npm"
end

-- Pure: turns a scripts table into palette items, sorted by name.
function M.task_items(scripts, pm)
  local names = {}
  for name in pairs(scripts) do names[#names + 1] = name end
  table.sort(names)

  local items = {}
  for _, name in ipairs(names) do
    items[#items + 1] = {
      id = name,
      title = name,
      subtitle = shorten(tostring(scripts[name]), 110),
      detail = pm,
      icon = "package",
    }
  end
  return items
end

function M.tasks(dir)
  local text = read_file(dir .. "/package.json")
  if not text then return nil, "这个目录里没有 package.json" end

  local ok, data = pcall(rex.json.decode, text)
  if not ok or type(data) ~= "table" or type(data.scripts) ~= "table" then
    return nil, "package.json 解析失败，或里面没有 scripts"
  end

  local pm = M.package_manager(dir)
  return M.task_items(data.scripts, pm), nil, pm
end

-- Strips zsh's extended-history prefix (": 1700000000:0;") and empty lines.
function M.parse_history(text)
  local commands = {}
  for line in text:gmatch("[^\n]+") do
    line = line:gsub("\r$", "")
    line = line:gsub("^: %d+:%d+;", "")
    if line ~= "" then commands[#commands + 1] = line end
  end
  return commands
end

-- Pure: newest first, exact duplicates dropped, at most `limit` items.
-- Returns items and an id -> command map.
function M.history_items(commands, limit)
  limit = limit or 500
  local items, by_id, seen = {}, {}, {}
  for i = #commands, 1, -1 do
    local command = commands[i]
    if not seen[command] then
      seen[command] = true
      local id = tostring(#items + 1)
      by_id[id] = command
      items[#items + 1] = {
        id = id,
        title = shorten(command, 160),
        icon = "terminal",
      }
      if #items >= limit then break end
    end
  end
  return items, by_id
end

function M.history(limit, path)
  local home = os.getenv("HOME") or ""
  local candidates = { path, home .. "/.zsh_history", home .. "/.zhistory", home .. "/.bash_history" }
  local text
  for _, candidate in ipairs(candidates) do
    if candidate and candidate ~= "" then
      text = read_file(candidate)
      if text then break end
    end
  end
  if not text then return {}, {} end
  return M.history_items(M.parse_history(text), limit)
end

local function notice(title, message)
  rex.ui.pick { title = title, items = { { id = "none", title = message } } }
end

rex.action {
  name = "task",
  title = "Tasks: Run a package.json Script",
  description = "Lists the scripts of the focused terminal's package.json and runs the one you pick in a new split.",
  category = "Toolkit",
  keywords = "npm pnpm yarn bun script dev build start test",
  args = { dir = "string?" },
  run = function(ctx, args)
    local dir = args.dir or focused_cwd()
    if not dir or dir == "" then
      notice("Tasks", "没有可用目录：先聚焦一个终端，或用 rex do task dir=/path")
      return
    end

    local items, err, pm = M.tasks(dir)
    if items == nil then
      notice(home_short(dir), err)
      return
    end
    if #items == 0 then
      notice(home_short(dir), "package.json 里没有 scripts")
      return
    end

    local picked, why = rex.ui.pick {
      title = "运行脚本 · " .. home_short(dir),
      placeholder = "过滤脚本名",
      confirm = "在新分屏中运行",
      items = items,
    }
    if picked == nil then
      if why ~= "cancelled" then rex.log("warn", "task: " .. tostring(why)) end
      return
    end
    if type(picked) ~= "string" then return end

    local shell = os.getenv("SHELL") or "/bin/zsh"
    local command = { shell, "-lic", pm .. " run " .. shquote(picked) }
    local result, split_err = rex.session.new_split {
      direction = "horizontal",
      side = "after",
      ratio = 0.5,
      focus = true,
      layout = rex.layout.block {
        flavor = "com.superlogical.terminal.shell",
        options = { cwd = dir, command = command },
      },
    }
    if result == nil then error(split_err, 0) end

    return { script = picked, package_manager = pm, cwd = dir, command = command }
  end,
}

rex.action {
  name = "hist",
  title = "History: Insert a Recent Command",
  description = "Picks a recent shell command and types it at the focused prompt without pressing Return.",
  category = "Toolkit",
  keywords = "history recent command shell again",
  run = function(ctx, args)
    local items, by_id = M.history(500)
    if #items == 0 then
      notice("最近命令", "找不到 shell 历史文件（~/.zsh_history 等）")
      return
    end

    local picked, why = rex.ui.pick {
      title = "最近命令",
      placeholder = "过滤命令",
      confirm = "插入到终端",
      items = items,
    }
    if picked == nil then
      if why ~= "cancelled" then rex.log("warn", "hist: " .. tostring(why)) end
      return
    end

    local command = by_id[picked]
    if not command then return end

    local result, err = rex.block.call("com.superlogical.terminal", "write", { data = command })
    if result == nil then error(err, 0) end
    return { inserted = command }
  end,
}

if rex.bind and rex.session_id == nil then
  rex.bind("alt+cmd+t", "task")
  rex.bind("alt+cmd+h", "hist")
end

return M
