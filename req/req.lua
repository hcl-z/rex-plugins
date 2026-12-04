-- req.lua -- a small HTTP client for Rex: saved requests, sent with curl, the
-- response opened in a split.
--
-- Load from ~/.config/rex/init.lua:
--   dofile(os.getenv("HOME") .. "/person/rex-plugins/req/req.lua")
-- then run `rex config reload`.
--
-- Keys: Option+Cmd+R  send a saved request
-- CLI:  rex do req [name=…], rex do req_manage

local M = {}

local HOME = os.getenv("HOME") or ""
M.path = HOME .. "/.config/rex/requests.json"

local METHODS = { "GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS" }

local function trim(text)
  return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function shorten(text, limit)
  text = (text or ""):gsub("%s+$", "")
  if #text > limit then return text:sub(1, limit - 1) .. "…" end
  return text
end

local function find_exec(name, candidates)
  for _, path in ipairs(candidates or {}) do
    local f = io.open(path, "r")
    if f then
      f:close()
      return path
    end
  end
  for dir in (os.getenv("PATH") or ""):gmatch("[^:]+") do
    local path = dir .. "/" .. name
    local f = io.open(path, "r")
    if f then
      f:close()
      return path
    end
  end
  return nil
end

M.curl = find_exec("curl", { "/usr/bin/curl", "/opt/homebrew/bin/curl" })
M.less = find_exec("less", { "/usr/bin/less", "/opt/homebrew/bin/less" })

local function read_file(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local text = f:read("*a")
  f:close()
  return text
end

local function notice(title, message)
  rex.ui.pick { title = title, items = { { id = "none", title = message } } }
end

local function failed(why)
  return why ~= "cancelled"
end

-- Storage ------------------------------------------------------------------

function M.load(path)
  local text = read_file(path or M.path)
  if not text then return { requests = {} } end

  local ok, data = pcall(rex.json.decode, text)
  if not ok or type(data) ~= "table" or type(data.requests) ~= "table" then
    rex.log("warn", "req: ignoring unreadable " .. (path or M.path))
    return { requests = {} }
  end
  for index, entry in ipairs(data.requests) do
    data.requests[index] = M.normalize(entry)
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

function M.normalize(entry)
  local headers = {}
  if type(entry.headers) == "table" then
    for _, header in ipairs(entry.headers) do
      if type(header) == "string" and trim(header) ~= "" then
        headers[#headers + 1] = trim(header)
      end
    end
  end
  local method = type(entry.method) == "string" and entry.method:upper() or "GET"
  return {
    name = type(entry.name) == "string" and entry.name ~= "" and entry.name or "未命名",
    method = method,
    url = type(entry.url) == "string" and trim(entry.url) or "",
    headers = headers,
    body = type(entry.body) == "string" and entry.body or "",
  }
end

-- One header per line, or several on one line separated by ';'.
function M.parse_headers(text)
  local headers = {}
  for part in (text or ""):gmatch("[^;\n]+") do
    part = trim(part)
    if part ~= "" then headers[#headers + 1] = part end
  end
  return headers
end

-- Names used inside {braces}, in order of first appearance, without repeats.
function M.placeholders(text)
  local seen, names = {}, {}
  for name in (text or ""):gmatch("{(%w[%w_%-]*)}") do
    if not seen[name] then
      seen[name] = true
      names[#names + 1] = name
    end
  end
  return names
end

function M.fill(text, values)
  return ((text or ""):gsub("{(%w[%w_%-]*)}", function(name)
    local value = values and values[name]
    if value == nil then return "{" .. name .. "}" end
    return value
  end))
end

function M.items(data)
  local items = {
    { id = "__new", title = "＋ 新建请求", subtitle = "方法、URL、请求头、body", icon = "plus" },
  }
  for index, request in ipairs(data.requests) do
    local host = request.url:match("^%a[%w+.-]*://([^/?#]+)") or ""
    items[#items + 1] = {
      id = tostring(index),
      title = request.name,
      subtitle = request.method .. " " .. request.url,
      detail = host,
      icon = "globe",
    }
  end
  return items
end

function M.find(data, name)
  for index, request in ipairs(data.requests) do
    if request.name == name then return index end
  end
  local needle = name:lower()
  for index, request in ipairs(data.requests) do
    if request.name:lower() == needle then return index end
  end
  for index, request in ipairs(data.requests) do
    if request.name:lower():find(needle, 1, true) then return index end
  end
  return nil
end

function M.names(data)
  local names = {}
  for _, request in ipairs(data.requests) do names[#names + 1] = request.name end
  if #names == 0 then return "（空）" end
  return table.concat(names, "、")
end

function M.add(data, request)
  data.requests[#data.requests + 1] = request
  return #data.requests
end

function M.update(data, index, request)
  if data.requests[index] == nil then return nil, "请求不存在" end
  data.requests[index] = request
  return index
end

function M.remove(data, index)
  if data.requests[index] == nil then return nil, "请求不存在" end
  table.remove(data.requests, index)
  return true
end

-- Puts the request that just ran first, so the list learns what you use.
function M.promote(data, index)
  if index == nil or index <= 1 or data.requests[index] == nil then return index end
  local request = table.remove(data.requests, index)
  table.insert(data.requests, 1, request)
  return 1
end

function M.default_name(method, url)
  local host, path = url:match("^%a[%w+.-]*://([^/?#]+)([^?#]*)")
  if not host then return method .. " 请求" end
  if path == "" or path == "/" then return method .. " " .. host end
  return shorten(method .. " " .. host .. path, 48)
end

function M.build_curl(curl, request, paths)
  local argv = {
    curl, "-sS", "-L", "--max-time", "30",
    "-X", request.method,
    "-D", paths.headers,
    "-o", paths.body,
    "-w", "%{http_code} %{time_total}",
  }
  for _, header in ipairs(request.headers or {}) do
    argv[#argv + 1] = "-H"
    argv[#argv + 1] = header
  end
  if (request.body or "") ~= "" then
    argv[#argv + 1] = "--data-raw"
    argv[#argv + 1] = request.body
  end
  argv[#argv + 1] = request.url
  return argv
end

-- The status line and headers of the last response (redirects leave earlier
-- blocks in the file).
function M.split_response(text)
  local status, lines = nil, {}
  for line in ((text or "") .. "\n"):gmatch("(.-)\n") do
    line = line:gsub("\r$", "")
    if line:match("^HTTP/") then
      status = line
      lines = {}
    elseif status and line ~= "" then
      lines[#lines + 1] = line
    end
  end
  return status, lines
end

function M.bytes(size)
  if size < 1024 then return size .. " B" end
  if size < 1024 * 1024 then return string.format("%.1f KB", size / 1024) end
  return string.format("%.1f MB", size / (1024 * 1024))
end

-- Pretty-prints a JSON body; anything else is shown as it arrived.
function M.pretty(body)
  body = body or ""
  if #body > 512 * 1024 then return body end
  local first = body:match("^%s*(.)") or ""
  if first ~= "{" and first ~= "[" then return body end
  local ok, data = pcall(rex.json.decode, body)
  if not ok then return body end
  return rex.json.encode(data, { indent = true }) or body
end

function M.render(request, status, seconds, header_lines, body, notes, size)
  local out = { request.method .. " " .. request.url }

  local summary = status or "没有收到响应"
  if seconds then summary = summary .. "  ·  " .. string.format("%.0f ms", seconds * 1000) end
  size = size or #body
  if size > 0 then summary = summary .. "  ·  " .. M.bytes(size) end
  out[#out + 1] = summary

  local rule = string.rep("─", 56)
  out[#out + 1] = rule
  for _, line in ipairs(header_lines or {}) do out[#out + 1] = line end
  if #(header_lines or {}) > 0 then out[#out + 1] = rule end
  out[#out + 1] = body
  if notes and notes ~= "" then
    out[#out + 1] = ""
    out[#out + 1] = notes
  end
  return table.concat(out, "\n")
end

-- Palette flows ------------------------------------------------------------

local function ask_method(current)
  local ordered = {}
  for _, method in ipairs(METHODS) do
    if method == current then ordered[#ordered + 1] = method end
  end
  for _, method in ipairs(METHODS) do
    if method ~= current then ordered[#ordered + 1] = method end
  end

  local items = {}
  for _, method in ipairs(ordered) do
    items[#items + 1] = {
      id = method,
      title = method,
      detail = method == current and "当前" or "",
      icon = "globe",
    }
  end
  local picked, why = rex.ui.pick { title = "请求方法", items = items }
  if picked == nil then return nil, why end
  return picked
end

-- Asks for the fields of a request. Returns the new request, or nil.
local function ask_request(existing)
  existing = existing or M.normalize { method = "GET" }

  local name, name_why = rex.ui.input {
    title = "请求名称",
    placeholder = "例如：查用户",
    value = existing.name ~= "未命名" and existing.name or "",
    confirm = "下一步",
  }
  if name == nil then return nil, name_why end
  name = trim(name)

  local method, method_why = ask_method(existing.method)
  if method == nil then return nil, method_why end

  local url, url_why = rex.ui.input {
    title = "URL",
    placeholder = "https://api.example.com/users/{id}",
    value = existing.url,
    confirm = "下一步",
  }
  if url == nil then return nil, url_why end
  url = trim(url)
  if url == "" then
    notice("新建请求", "URL 不能为空")
    return nil, "cancelled"
  end

  local headers, headers_why = rex.ui.input {
    title = "请求头",
    placeholder = "Authorization: Bearer {token}; Accept: application/json",
    value = table.concat(existing.headers, "; "),
    confirm = "下一步",
  }
  if headers == nil then return nil, headers_why end

  local body, body_why = rex.ui.input {
    title = "请求体",
    placeholder = "JSON 或 a=1&b=2，留空则不带 body",
    value = existing.body,
    confirm = "保存",
  }
  if body == nil then return nil, body_why end

  return M.normalize {
    name = name ~= "" and name or M.default_name(method, url),
    method = method,
    url = url,
    headers = M.parse_headers(headers),
    body = trim(body),
  }
end

-- Prompts for any {placeholder}, then sends the request and opens the reply.
function M.perform(request)
  if not M.curl then return nil, "找不到 curl" end

  local material = table.concat({
    request.url,
    table.concat(request.headers or {}, "\n"),
    request.body or "",
  }, "\n")

  local values = {}
  for _, name in ipairs(M.placeholders(material)) do
    local value, why = rex.ui.input {
      title = "参数 {" .. name .. "}",
      placeholder = name,
      confirm = "使用",
    }
    if value == nil then return nil, why end
    values[name] = value
  end

  local filled = {
    method = request.method,
    url = M.fill(request.url, values),
    headers = {},
    body = M.fill(request.body or "", values),
  }
  for _, header in ipairs(request.headers or {}) do
    filled.headers[#filled.headers + 1] = M.fill(header, values)
  end

  local dir = ((os.getenv("TMPDIR") or "/tmp"):gsub("/$", "")) .. "/rex-req"
  local mk = rex.exec({ "/bin/mkdir", "-p", dir }, { timeout = 5 })
  if mk == nil then return nil, "建不了临时目录 " .. dir end

  local stamp = tostring(os.time())
  local paths = {
    headers = dir .. "/headers-" .. stamp .. ".txt",
    body = dir .. "/body-" .. stamp .. ".txt",
  }
  local display_path = dir .. "/response-" .. stamp .. ".txt"

  local result, err = rex.exec(M.build_curl(M.curl, filled, paths), { timeout = 35 })
  if result == nil then return nil, "请求没有发出去：" .. tostring(err) end

  local headers_text = read_file(paths.headers) or ""
  local body = read_file(paths.body) or ""
  local status, header_lines = M.split_response(headers_text)
  local _, raw_time = (result.stdout or ""):match("(%d+)%s+([%d%.]+)")
  local seconds = tonumber(raw_time)

  local notes = {}
  if result.timed_out then notes[#notes + 1] = "请求超过 30 秒，已中止。" end
  if (result.stderr or "") ~= "" then
    notes[#notes + 1] = "[curl] " .. trim(result.stderr)
  end
  if #body > 512 * 1024 then
    notes[#notes + 1] = "响应体超过 512 KB，完整内容在 " .. paths.body
  end

  local text = M.render(filled, status, seconds, header_lines, M.pretty(body), table.concat(notes, "\n"), #body)

  local f, write_err = io.open(display_path, "w")
  if not f then return nil, write_err end
  f:write(text)
  f:close()

  local label = "API " .. ((status and status:match("^HTTP/%d+%.?%d* (%d+)") or "ERR"))
    .. " · " .. shorten(request.name, 40)
  local command = M.less and { M.less, "-R", display_path } or { "/bin/cat", display_path }

  local opened, split_err = rex.session.new_split {
    direction = "horizontal",
    side = "after",
    ratio = 0.5,
    focus = true,
    layout = rex.layout.block {
      flavor = "com.superlogical.terminal.shell",
      options = { cwd = dir, command = command },
    },
  }
  if opened == nil then return nil, split_err end

  local block_id = (opened.block_ids and opened.block_ids[1]) or opened.block_id
  if block_id then
    rex.session.set_block_label { block_id = block_id, label = shorten(label, 60) }
  end

  return {
    name = request.name,
    method = filled.method,
    url = filled.url,
    status = status and status:match("^HTTP/%d+%.?%d* (%d+)") or nil,
    seconds = seconds or 0,
    body_bytes = #body,
    response_file = display_path,
    block_id = block_id,
  }
end

local function finish(data, request, index, action_label)
  M.promote(data, index)
  local ok, err = M.save(data)
  if not ok then error("保存失败：" .. tostring(err), 0) end
  rex.log("info", "req: " .. action_label .. " " .. request.name)
end

rex.action {
  name = "req",
  title = "HTTP: Send a Saved Request",
  description = "Picks a saved request, fills its {placeholders}, sends it with curl and opens the response in a split.",
  category = "HTTP",
  keywords = "http api request curl rest post get",
  args = { name = "string?" },
  run = function(ctx, args)
    local data = M.load()
    local index

    if args.name and args.name ~= "" then
      index = M.find(data, args.name)
      if index == nil then
        error("找不到请求「" .. args.name .. "」，现有：" .. M.names(data), 0)
      end
    else
      local picked, why = rex.ui.pick {
        title = "发送请求",
        placeholder = "搜索名称或 URL",
        confirm = "发送",
        items = M.items(data),
      }
      if picked == nil then
        if failed(why) then rex.log("warn", "req: " .. tostring(why)) end
        return
      end

      if picked == "__new" then
        local request, create_why = ask_request()
        if request == nil then
          if failed(create_why) then rex.log("warn", "req: " .. tostring(create_why)) end
          return
        end
        M.add(data, request)
        finish(data, request, #data.requests, "created")
        index = M.find(data, request.name)
      else
        index = tonumber(picked)
      end
    end

    local request = data.requests[index]
    if request == nil then return end

    local result, err = M.perform(request)
    if result == nil then
      if failed(err) then rex.log("warn", "req: " .. tostring(err)) end
      if err == nil or err == "cancelled" then return end
      error(tostring(err), 0)
    end
    finish(data, request, index, "sent")
    return result
  end,
}

rex.action {
  name = "req_manage",
  title = "HTTP: Manage Saved Requests…",
  description = "Add, edit, duplicate, delete or send saved HTTP requests.",
  category = "HTTP",
  keywords = "http api request manage add edit delete curl",
  run = function(ctx, args)
    local data = M.load()
    local picked, why = rex.ui.pick {
      title = "请求 · 管理",
      placeholder = "搜索，或选择新建",
      confirm = "选择",
      items = M.items(data),
    }
    if picked == nil then
      if failed(why) then rex.log("warn", "req_manage: " .. tostring(why)) end
      return
    end

    if picked == "__new" then
      local request, create_why = ask_request()
      if request == nil then
        if failed(create_why) then rex.log("warn", "req_manage: " .. tostring(create_why)) end
        return
      end
      M.add(data, request)
      M.save(data)
      return { created = request, count = #data.requests }
    end

    local index = tonumber(picked)
    local request = data.requests[index]
    if request == nil then return end

    local operation, op_why = rex.ui.pick {
      title = request.name,
      placeholder = "选择操作",
      items = {
        { id = "send", title = "发送", subtitle = request.method .. " " .. request.url, icon = "globe" },
        { id = "edit", title = "编辑", subtitle = "改名称、方法、URL、请求头或 body", icon = "gear" },
        { id = "duplicate", title = "复制一份", subtitle = "以这份为模板新建", icon = "plus" },
        { id = "delete", title = "删除", subtitle = "从列表里移除", icon = "tag" },
      },
    }
    if operation == nil then
      if failed(op_why) then rex.log("warn", "req_manage: " .. tostring(op_why)) end
      return
    end

    if operation == "edit" then
      local updated, edit_why = ask_request(request)
      if updated == nil then
        if failed(edit_why) then rex.log("warn", "req_manage: " .. tostring(edit_why)) end
        return
      end
      M.update(data, index, updated)
      M.save(data)
      return { edited = updated, index = index }
    end

    if operation == "duplicate" then
      local copy = M.normalize(request)
      copy.name = shorten(request.name .. " 副本", 60)
      M.add(data, copy)
      M.save(data)
      return { created = copy, count = #data.requests }
    end

    if operation == "delete" then
      local confirm = rex.ui.pick {
        title = "删除「" .. request.name .. "」？",
        confirm = "删除",
        items = {
          { id = "delete", title = "删除", subtitle = request.method .. " " .. request.url, icon = "tag" },
        },
      }
      if confirm ~= "delete" then return end
      M.remove(data, index)
      M.save(data)
      return { deleted = request, count = #data.requests }
    end

    local result, err = M.perform(request)
    if result == nil then
      if failed(err) then rex.log("warn", "req_manage: " .. tostring(err)) end
      if err == nil or err == "cancelled" then return end
      error(tostring(err), 0)
    end
    finish(data, request, index, "sent")
    return result
  end,
}

if rex.bind and rex.session_id == nil then
  rex.bind("alt+cmd+r", "req")
end

return M
