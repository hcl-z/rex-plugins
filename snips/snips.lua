-- snips.lua -- searchable command snippets for Rex, with add/edit/delete from
-- the command palette. Storage is ~/.config/rex/snippets.json.
--
-- Load from ~/.config/rex/init.lua:
--   dofile(os.getenv("HOME") .. "/person/rex-plugins/snips/snips.lua")
-- then run `rex config reload`.
--
-- Keys: Option+Cmd+K  search & insert, Option+Cmd+L  manage
-- CLI:  rex do snip, rex do snip_manage

local M = {}

local CONFIG_DIR = (os.getenv("HOME") or "") .. "/.config/rex"
M.path = CONFIG_DIR .. "/snippets.json"

local function trim(text)
  return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function notice(title, message)
  rex.ui.pick { title = title, items = { { id = "none", title = message } } }
end

-- Storage ------------------------------------------------------------------

function M.load(path)
  local f = io.open(path or M.path, "r")
  if not f then return { snippets = {} } end
  local text = f:read("*a")
  f:close()

  local ok, data = pcall(rex.json.decode, text)
  if not ok or type(data) ~= "table" or type(data.snippets) ~= "table" then
    rex.log("warn", "snips: ignoring unreadable " .. (path or M.path))
    return { snippets = {} }
  end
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
  return true
end

-- Pure helpers -------------------------------------------------------------

-- Names used inside {braces}, in order of first appearance, without repeats.
function M.placeholders(command)
  local seen, names = {}, {}
  for name in (command or ""):gmatch("{(%w[%w_%-]*)}") do
    if not seen[name] then
      seen[name] = true
      names[#names + 1] = name
    end
  end
  return names
end

function M.fill(command, values)
  return (command:gsub("{(%w[%w_%-]*)}", function(name)
    local value = values and values[name]
    if value == nil then return "{" .. name .. "}" end
    return value
  end))
end

function M.add(data, snippet)
  data.snippets[#data.snippets + 1] = snippet
  return #data.snippets
end

function M.update(data, index, snippet)
  if data.snippets[index] == nil then return nil, "片段不存在" end
  data.snippets[index] = snippet
  return index
end

function M.remove(data, index)
  if data.snippets[index] == nil then return nil, "片段不存在" end
  table.remove(data.snippets, index)
  return true
end

function M.items(data)
  local items = {
    { id = "__new", title = "＋ 新建片段", subtitle = "添加一条命令", icon = "plus" },
  }
  for index, snippet in ipairs(data.snippets) do
    items[#items + 1] = {
      id = tostring(index),
      title = snippet.name,
      subtitle = snippet.command,
      detail = snippet.mode == "run" and "run" or "insert",
      icon = "terminal",
    }
  end
  return items
end

-- Palette flows ------------------------------------------------------------

local MODES = {
  { id = "insert", title = "插入到 prompt", subtitle = "不自动执行，确认后再回车", icon = "terminal" },
  { id = "run", title = "直接执行", subtitle = "选中即回车运行", icon = "terminal" },
}

local function ask_mode(current)
  local ordered = {}
  if current == "run" then
    ordered = { MODES[2], MODES[1] }
  else
    ordered = { MODES[1], MODES[2] }
  end
  local mode, why = rex.ui.pick {
    title = "运行方式",
    items = ordered,
  }
  if mode == nil then return nil, why end
  return mode
end

-- Returns the new snippet, or nil when the person backed out.
local function create_snippet(ctx)
  local name, why = rex.ui.input {
    title = "片段名称",
    placeholder = "例如：看端口",
    confirm = "下一步",
  }
  if name == nil then return nil, why end
  name = trim(name)
  if name == "" then name = "未命名" end

  local command, command_why = rex.ui.input {
    title = "命令",
    placeholder = "支持 {参数} 占位符",
    confirm = "下一步",
  }
  if command == nil then return nil, command_why end
  command = trim(command)
  if command == "" then
    notice("新建片段", "命令不能为空")
    return nil
  end

  local mode, mode_why = ask_mode("insert")
  if mode == nil then return nil, mode_why end

  return { name = name, command = command, mode = mode }
end

local function edit_snippet(snippet)
  local name, why = rex.ui.input {
    title = "片段名称",
    value = snippet.name,
    confirm = "下一步",
  }
  if name == nil then return nil, why end

  local command, command_why = rex.ui.input {
    title = "命令",
    value = snippet.command,
    confirm = "下一步",
  }
  if command == nil then return nil, command_why end
  command = trim(command)
  if command == "" then
    notice("编辑片段", "命令不能为空")
    return nil
  end

  local mode, mode_why = ask_mode(snippet.mode)
  if mode == nil then return nil, mode_why end

  return { name = trim(name) ~= "" and trim(name) or "未命名", command = command, mode = mode }
end

-- Types the snippet at the focused prompt, asking for {placeholders} first.
local function apply_snippet(snippet)
  local values = {}
  for _, name in ipairs(M.placeholders(snippet.command)) do
    local value, why = rex.ui.input {
      title = "参数 {" .. name .. "}",
      placeholder = name,
      confirm = "使用",
    }
    if value == nil then return nil, why end
    values[name] = value
  end

  local command = M.fill(snippet.command, values)
  local data = command
  if snippet.mode == "run" then data = command .. "\r" end

  local result, err = rex.block.call("com.superlogical.terminal", "write", { data = data })
  if result == nil then error(err, 0) end
  return { command = command, mode = snippet.mode }
end

local function finish(data, snapshot, action_label)
  -- Put the last used snippet first, so the list learns what you reach for.
  if snapshot and snapshot.command then
    for index, snippet in ipairs(data.snippets) do
      if snippet.command == snapshot.command and snippet.name == snapshot.name then
        if index > 1 then
          table.remove(data.snippets, index)
          table.insert(data.snippets, 1, snippet)
        end
        break
      end
    end
  end
  local ok, err = M.save(data)
  if not ok then error("保存失败：" .. tostring(err), 0) end
  rex.log("info", "snips: " .. action_label)
end

rex.action {
  name = "snip",
  title = "Snippets: Search and Insert a Command",
  description = "Searches saved command snippets and types the picked one at the focused prompt.",
  category = "Snippets",
  keywords = "snippet command insert text macro",
  run = function(ctx, args)
    local data = M.load()
    local picked, why = rex.ui.pick {
      title = "快捷命令",
      placeholder = "搜索名称或命令",
      confirm = "使用",
      items = M.items(data),
    }
    if picked == nil then
      if why ~= "cancelled" then rex.log("warn", "snip: " .. tostring(why)) end
      return
    end

    if picked == "__new" then
      local snippet, create_why = create_snippet(ctx)
      if snippet == nil then
        if create_why ~= "cancelled" then rex.log("warn", "snip: " .. tostring(create_why)) end
        return
      end
      M.add(data, snippet)
      finish(data, snippet, "created " .. snippet.name)
      local result, apply_why = apply_snippet(snippet)
      if result == nil then
        if apply_why ~= "cancelled" then rex.log("warn", "snip: " .. tostring(apply_why)) end
        return { created = snippet }
      end
      return { created = snippet, inserted = result.command, mode = result.mode }
    end

    local snippet = data.snippets[tonumber(picked)]
    if snippet == nil then return end

    local result, apply_why = apply_snippet(snippet)
    if result == nil then
      if apply_why ~= "cancelled" then rex.log("warn", "snip: " .. tostring(apply_why)) end
      return
    end
    finish(data, snippet, "used " .. snippet.name)
    return { inserted = result.command, mode = result.mode }
  end,
}

rex.action {
  name = "snip_manage",
  title = "Snippets: Manage…",
  description = "Add, edit, delete or run saved command snippets.",
  category = "Snippets",
  keywords = "snippet manage add edit delete command",
  run = function(ctx, args)
    local data = M.load()
    local picked, why = rex.ui.pick {
      title = "快捷命令 · 管理",
      placeholder = "搜索，或选择新建",
      confirm = "选择",
      items = M.items(data),
    }
    if picked == nil then
      if why ~= "cancelled" then rex.log("warn", "snip_manage: " .. tostring(why)) end
      return
    end

    if picked == "__new" then
      local snippet, create_why = create_snippet(ctx)
      if snippet == nil then
        if create_why ~= "cancelled" then rex.log("warn", "snip_manage: " .. tostring(create_why)) end
        return
      end
      M.add(data, snippet)
      finish(data, snippet, "created " .. snippet.name)
      return { created = snippet, count = #data.snippets }
    end

    local index = tonumber(picked)
    local snippet = data.snippets[index]
    if snippet == nil then return end

    local operation, op_why = rex.ui.pick {
      title = snippet.name,
      placeholder = "选择操作",
      items = {
        { id = "insert", title = "插入到 prompt", subtitle = snippet.command, icon = "terminal" },
        { id = "run", title = "直接执行", subtitle = snippet.command, icon = "terminal" },
        { id = "edit", title = "编辑", subtitle = "改名称、命令或运行方式", icon = "gear" },
        { id = "delete", title = "删除", subtitle = "从列表里移除", icon = "tag" },
      },
    }
    if operation == nil then
      if op_why ~= "cancelled" then rex.log("warn", "snip_manage: " .. tostring(op_why)) end
      return
    end

    if operation == "edit" then
      local updated, edit_why = edit_snippet(snippet, index)
      if updated == nil then
        if edit_why ~= "cancelled" then rex.log("warn", "snip_manage: " .. tostring(edit_why)) end
        return
      end
      M.update(data, index, updated)
      M.save(data)
      return { edited = updated, index = index }
    end

    if operation == "delete" then
      local confirm = rex.ui.pick {
        title = "删除「" .. snippet.name .. "」？",
        confirm = "删除",
        items = {
          { id = "delete", title = "删除", subtitle = snippet.command, icon = "tag" },
        },
      }
      if confirm ~= "delete" then return end
      M.remove(data, index)
      M.save(data)
      return { deleted = snippet, count = #data.snippets }
    end

    local result, apply_why = apply_snippet({ command = snippet.command, mode = operation })
    if result == nil then
      if apply_why ~= "cancelled" then rex.log("warn", "snip_manage: " .. tostring(apply_why)) end
      return
    end
    finish(data, snippet, operation .. " " .. snippet.name)
    return { inserted = result.command, mode = result.mode }
  end,
}

if rex.bind and rex.session_id == nil then
  rex.bind("alt+cmd+k", "snip")
  rex.bind("alt+cmd+l", "snip_manage")
end

return M
