-- test.lua -- offline harness for req.lua, run with luajit.

local function quote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function sh(cmd)
  local tmp = os.tmpname()
  local status = os.execute(cmd .. " >" .. quote(tmp) .. " 2>/dev/null")
  local out = ""
  local f = io.open(tmp, "r")
  if f then
    out = f:read("*a")
    f:close()
  end
  os.remove(tmp)
  return status, out
end

local root = (os.getenv("HOME") or "/tmp") .. "/.cache/rex-req-test"
local store = root .. "/requests.json"
sh("rm -rf " .. quote(root) .. " && mkdir -p " .. quote(root))

-- M.perform writes its temp files here; the exec stub stands in for mkdir.
local tmpdir = ((os.getenv("TMPDIR") or "/tmp"):gsub("/$", "")) .. "/rex-req"
sh("mkdir -p " .. quote(tmpdir))

local actions = {}
local calls = { picks = {}, inputs = {}, splits = {}, labels = {}, execs = {} }
local answers = { picks = {}, inputs = {} }
local storage = { last = { requests = {} } }

-- Fixed replies: the file curl would write for each -D/-o pair.
local reply = {
  headers = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nX-Request-Id: 7\r\n\r\n",
  body = '{"id":1,"name":"rex"}',
  stdout = "200 0.123",
  stderr = "",
  code = 0,
  ok = true,
}

local function next_pick()
  return table.remove(answers.picks, 1)
end

local function next_input()
  return table.remove(answers.inputs, 1)
end

local function fake_exec(argv, opts)
  calls.execs[#calls.execs + 1] = { argv = argv, opts = opts }

  if argv[1] == "/bin/mkdir" then return { code = 0, ok = true, stdout = "", stderr = "" } end

  -- Stand in for curl: write the canned header and body files.
  local headers_path, body_path
  local program = argv[1] or ""
  if program:match("/mkdir$") then return { code = 0, ok = true, stdout = "", stderr = "" } end
  for i = 1, #argv do
    if argv[i] == "-D" then headers_path = argv[i + 1] end
    if argv[i] == "-o" then body_path = argv[i + 1] end
  end
  if headers_path then
    local f = io.open(headers_path, "w")
    if f then f:write(reply.headers); f:close() end
  end
  if body_path then
    local f = io.open(body_path, "w")
    if f then f:write(reply.body); f:close() end
  end
  return {
    code = reply.code, ok = reply.ok, timed_out = false,
    stdout = reply.stdout, stderr = reply.stderr,
  }
end

rex = {
  log = function() end,
  bind = function() end,
  session_id = nil,
  layout = { block = function(t) return t end },
  json = {
    encode = function(data)
      storage.last = data
      return "encoded"
    end,
    decode = function(text)
      return storage.last
    end,
  },
  ui = {
    pick = function(opts)
      calls.picks[#calls.picks + 1] = opts
      return next_pick()
    end,
    input = function(opts)
      calls.inputs[#calls.inputs + 1] = opts
      local answer = next_input()
      if answer == nil then return nil, "cancelled" end
      return answer
    end,
  },
  exec = fake_exec,
  block = {
    call = function() return nil, "unexpected block.call" end,
  },
  session = {
    new_split = function(opts)
      calls.splits[#calls.splits + 1] = opts
      return { session_id = "s", block_ids = { "b1" } }
    end,
    set_block_label = function(opts)
      calls.labels[#calls.labels + 1] = opts
    end,
  },
  action = function(def) actions[def.name] = def end,
}

local M = dofile("req.lua")
M.path = store
M.curl = "/usr/bin/curl"
M.less = "/usr/bin/less"

local failures = 0
local function check(cond, label)
  if cond then
    print("PASS  " .. label)
  else
    failures = failures + 1
    print("FAIL  " .. label)
  end
end

local function reset()
  calls.execs = {}
  calls.splits = {}
  calls.labels = {}
  calls.inputs = {}
  calls.picks = {}
  answers.picks = {}
  answers.inputs = {}
end

local function seed(requests)
  storage.last = { requests = requests }
  local f = assert(io.open(store, "w"))
  f:write("seeded")
  f:close()
end

-- Pure helpers -------------------------------------------------------------

check(M.default_name("GET", "https://api.example.com") == "GET api.example.com",
  "default_name uses the host")
check(M.default_name("POST", "https://api.example.com/users") == "POST api.example.com/users",
  "default_name keeps the path")
check(#M.default_name("GET", "https://example.com/" .. string.rep("a", 80)) <= 51,
  "default_name stays short")

local headers = M.parse_headers("Authorization: Bearer t; Accept: application/json")
check(#headers == 2 and headers[1] == "Authorization: Bearer t",
  "parse_headers splits on semicolons")
check(#M.parse_headers("\n  \n") == 0, "parse_headers drops blank input")
check(#M.parse_headers("X-A: 1\nX-B: 2") == 2, "parse_headers accepts newlines")

check(#M.placeholders("https://x/{id}?t={token}&u={id}") == 2,
  "placeholders deduplicate and keep order")
check(M.fill("https://x/{id}", { id = "42" }) == "https://x/42", "fill substitutes")
check(M.fill("https://x/{id}", {}) == "https://x/{id}", "fill leaves unknown values alone")

local argv = M.build_curl("/usr/bin/curl", {
  method = "POST", url = "https://x/y",
  headers = { "A: 1", "B: 2" }, body = '{"k":1}',
}, { headers = "/tmp/h", body = "/tmp/b" })
check(argv[1] == "/usr/bin/curl" and argv[#argv] == "https://x/y", "build_curl starts with curl and ends with the URL")
check(table.concat(argv, " "):find("-X POST", 1, true) ~= nil, "build_curl sets the method")
check(table.concat(argv, " "):find("-H A: 1", 1, true) ~= nil, "build_curl passes headers")
check(argv[#argv - 1] == '{"k":1}' and argv[#argv - 2] == "--data-raw", "build_curl passes the body")

local no_body = M.build_curl("curl", { method = "GET", url = "https://x", headers = {} }, { headers = "/h", body = "/b" })
local flat = table.concat(no_body, "\x01")
check(not flat:find("--data-raw", 1, true), "build_curl omits the body when it is empty")

local status, lines = M.split_response(
  "HTTP/1.1 301 Moved\r\nLocation: /new\r\n\r\nHTTP/2 200\r\nContent-Type: application/json\r\n\r\n")
check(status == "HTTP/2 200", "split_response reads the last status block")
check(#lines == 1 and lines[1] == "Content-Type: application/json", "split_response keeps the last headers")

check(M.bytes(512) == "512 B" and M.bytes(2048) == "2.0 KB", "bytes formats sizes")

local rendered = M.render({ method = "GET", url = "https://x" }, "HTTP/1.1 200 OK", 0.25,
  { "content-type: text/plain" }, "hello", "note here")
check(rendered:find("GET https://x", 1, true) == 1, "render starts with the request line")
check(rendered:find("250 ms", 1, true) ~= nil, "render shows the duration")
check(rendered:find("content-type: text/plain", 1, true) ~= nil, "render shows the headers")
check(rendered:find("hello", 1, true) ~= nil and rendered:find("note here", 1, true) ~= nil,
  "render shows the body and the notes")
check(M.render({ method = "GET", url = "https://x" }, "HTTP/1.1 200 OK", nil, {}, "pretty", nil, 53)
  :find("53 B", 1, true) ~= nil, "render reports the received size, not the formatted one")

local real_json = rex.json
rex.json = {
  decode = function(text)
    if text == '{"a":1}' then return { a = 1 } end
    error("not json")
  end,
  encode = function() return '{\n  "a": 1\n}' end,
}
check(M.pretty('{"a":1}') == '{\n  "a": 1\n}', "pretty formats a JSON body")
check(M.pretty("plain text") == "plain text", "pretty leaves non-JSON alone")
rex.json = real_json

-- Items and the store ------------------------------------------------------

local data = { requests = {
  M.normalize { name = "查用户", method = "GET", url = "https://api.example.com/users" },
  M.normalize { name = "建用户", method = "POST", url = "https://api.example.com/users" },
} }
local items = M.items(data)
check(items[1].id == "__new" and #items == 3, "items starts with the new-request row")
check(items[2].detail == "api.example.com", "items shows the host as detail")

check(M.find(data, "查用户") == 1, "find matches an exact name")
check(M.find(data, "建用") == 2 and M.find(data, "查用") == 1, "find falls back to a substring")
check(M.find(data, "nope") == nil, "find returns nil for an unknown name")

M.add(data, M.normalize { name = "删除我", method = "DELETE", url = "https://x/1" })
check(#data.requests == 3 and data.requests[3].name == "删除我", "add appends")
M.update(data, 3, M.normalize { name = "改过", method = "PATCH", url = "https://x/2" })
check(data.requests[3].name == "改过" and data.requests[3].method == "PATCH", "update replaces")
M.promote(data, 3)
check(data.requests[1].name == "改过", "promote moves the request to the top")
M.remove(data, 3)
check(#data.requests == 2, "remove drops the request")
check(M.remove(data, 9) == nil, "remove reports an unknown index")

local saved, save_err = M.save(data)
check(saved == true and save_err == nil, "save writes the store")
check(storage.last.requests[1].name == "改过", "save encodes the whole document")

-- Sending a request --------------------------------------------------------

seed({
  M.normalize { name = "查用户", method = "GET", url = "https://api.example.com/users" },
  M.normalize { name = "带参数", method = "GET", url = "https://api.example.com/users/{id}" },
})
reset()
answers.picks = { "1" }
local result = actions.req.run({ origin = "api" }, {})
check(result ~= nil and result.status == "200", "req sends the picked request and reports the status")
check(#calls.execs == 2, "req makes the temp dir and calls curl once")
check(calls.execs[2].argv[1] == "/usr/bin/curl", "req runs curl")
check(#calls.splits == 1, "req opens the response in one split")
local command = calls.splits[1].layout.options.command
check(command[1] == "/usr/bin/less" and command[3] ~= nil, "req shows the response with less")
check(#calls.labels == 1 and calls.labels[1].label:find("API 200", 1, true) == 1,
  "req labels the response pane with the status")
check(storage.last.requests[1].name == "查用户", "req promotes the sent request")
check(result.seconds == 0.123, "req reports the duration from curl")

reset()
seed({
  M.normalize { name = "查用户", method = "GET", url = "https://api.example.com/users" },
  M.normalize { name = "建用户", method = "POST", url = "https://api.example.com/users" },
})
answers.picks = { "2" }
actions.req.run({ origin = "api" }, {})
check(storage.last.requests[1].name == "建用户", "req moves the sent request to the top")

reset()
seed({ M.normalize { name = "带参数", method = "GET", url = "https://api.example.com/users/{id}" } })
answers.picks = { "1" }
answers.inputs = { "42" }
local filled_result = actions.req.run({ origin = "api" }, {})
check(calls.execs[2].argv[#calls.execs[2].argv] == "https://api.example.com/users/42",
  "req fills {placeholders} before sending")
check(filled_result.url == "https://api.example.com/users/42", "req returns the filled URL")

reset()
seed({ M.normalize { name = "带参数", method = "GET", url = "https://x/{id}" } })
answers.picks = { "1" }
answers.inputs = {}
local cancelled = actions.req.run({ origin = "api" }, {})
check(cancelled == nil and #calls.splits == 0, "req stops when a placeholder is cancelled")

reset()
seed({ M.normalize { name = "查用户", method = "GET", url = "https://api.example.com/users" } })
local via_cli = actions.req.run({ origin = "cli" }, { name = "查用" })
check(via_cli ~= nil and via_cli.name == "查用户", "req accepts a name from the CLI")

reset()
seed({ M.normalize { name = "查用户", method = "GET", url = "https://x" } })
local missing, missing_err = pcall(function() return actions.req.run({ origin = "cli" }, { name = "不存在" }) end)
check(not missing and tostring(missing_err):find("找不到请求", 1, true) ~= nil,
  "req errors with the known names for an unknown CLI name")

-- Failure paths ------------------------------------------------------------

reset()
seed({ M.normalize { name = "坏的", method = "GET", url = "https://x" } })
reply.code, reply.ok, reply.stdout, reply.stderr = 6, false, "000 0.001", "Could not resolve host: x"
reply.headers, reply.body = "", ""
answers.picks = { "1" }
local failed_send = actions.req.run({ origin = "api" }, {})
check(failed_send ~= nil and failed_send.status == nil, "req still opens the pane when curl fails")
check(failed_send ~= nil and failed_send.response_file ~= nil, "req writes a response file on failure")
reply.code, reply.ok, reply.stdout, reply.stderr = 0, true, "200 0.123", ""
reply.headers = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nX-Request-Id: 7\r\n\r\n"
reply.body = '{"id":1,"name":"rex"}'

-- Managing requests --------------------------------------------------------

reset()
seed({})
answers.picks = { "__new", "POST" }
answers.inputs = { "新请求", "https://api.example.com/items", "X-Trace: 1; Accept: application/json", '{"a":1}' }
local created = actions.req_manage.run({ origin = "api" }, {})
check(created and created.created and created.created.name == "新请求", "manage creates a request")
check(storage.last.requests[1].method == "POST", "manage saves the method")
check(#storage.last.requests[1].headers == 2, "manage saves parsed headers")
check(storage.last.requests[1].body == '{"a":1}', "manage saves the body")

reset()
seed({ M.normalize { name = "原名", method = "GET", url = "https://x/1", headers = { "A: 1" } } })
answers.picks = { "1", "edit", "PUT" }
answers.inputs = { "改名", "https://x/2", "", "" }
local edited = actions.req_manage.run({ origin = "api" }, {})
check(edited and edited.edited.name == "改名", "manage edits a request")
check(storage.last.requests[1].method == "PUT" and #storage.last.requests[1].headers == 0,
  "manage saves the edited fields")

reset()
seed({ M.normalize { name = "原名", method = "GET", url = "https://x/1" } })
answers.picks = { "1", "duplicate" }
local duplicated = actions.req_manage.run({ origin = "api" }, {})
check(duplicated and duplicated.created.name == "原名 副本", "manage duplicates with a new name")
check(#storage.last.requests == 2, "manage saves the copy")

reset()
seed({ M.normalize { name = "删我", method = "GET", url = "https://x/1" } })
answers.picks = { "1", "delete", "delete" }
local deleted = actions.req_manage.run({ origin = "api" }, {})
check(deleted and deleted.deleted.name == "删我", "manage deletes after confirmation")
check(#storage.last.requests == 0, "manage saves the deletion")

reset()
seed({ M.normalize { name = "删我", method = "GET", url = "https://x/1" } })
answers.picks = { "1", "delete", nil }
actions.req_manage.run({ origin = "api" }, {})
check(#storage.last.requests == 1, "manage keeps the request when the confirmation is dismissed")

reset()
seed({ M.normalize { name = "发我", method = "GET", url = "https://api.example.com/users" } })
answers.picks = { "1", "send" }
local managed_send = actions.req_manage.run({ origin = "api" }, {})
check(managed_send and managed_send.status == "200", "manage sends from the action menu")

sh("rm -rf " .. quote(root) .. " " .. quote(tmpdir))
os.exit(failures == 0 and 0 or 1)
