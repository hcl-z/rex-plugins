-- test.lua -- offline harness for autocmd.lua, run with luajit.
-- The Rex event registration and terminal write are stubbed; path matching,
-- per-directory dedupe and the open/enter split are covered here.

local handlers = {}
local writes = {}
local action_defs = {}

rex = {
  log = function() end,
  bind = function() end,
  session_id = nil,
  json = {
    decode = function(text) return nil end,
    encode = function() return "{}" end,
  },
  ui = {
    input = function() return nil, "cancelled" end,
    pick = function() return nil, "cancelled" end,
  },
  block = {
    call = function(creator, method, args)
      if method == "write" then
        writes[#writes + 1] = args
        return {}
      end
      return nil, "unexpected method " .. tostring(method)
    end,
  },
  on = function(name, fn)
    handlers[name] = handlers[name] or {}
    table.insert(handlers[name], fn)
  end,
  action = function(def) action_defs[def.name] = def end,
}

local M = dofile("autocmd.lua")

local failures = 0
local function check(cond, label)
  if cond then
    print("PASS  " .. label)
  else
    failures = failures + 1
    print("FAIL  " .. label)
  end
end

local function emit(name, ev)
  for _, fn in ipairs(handlers[name] or {}) do fn({}, ev) end
end

-- decode_pwd ---------------------------------------------------------------
check(M.decode_pwd("file://LPT019186/tmp") == "/tmp", "file URL drops the host")
check(M.decode_pwd("file:///Users/me/a") == "/Users/me/a", "file URL with empty host")
check(M.decode_pwd("/plain/path") == "/plain/path", "plain path passes through")
check(M.decode_pwd("file://host/with%20space") == "/with space", "percent escapes decode")
check(M.decode_pwd("https://example.com") == nil, "non-file URL ignored")
check(M.decode_pwd("") == nil, "empty pwd ignored")

-- matches ------------------------------------------------------------------
local home = os.getenv("HOME")
check(M.matches("~/a", home .. "/a"), "~ expands")
check(M.matches("~/a", home .. "/a/sub"), "plain path covers subdirectories")
check(not M.matches("~/a", home .. "/ab"), "plain path does not cover siblings")
check(M.matches("/a/", "/a"), "trailing slash ignored")
check(M.matches("/work/*", "/work/proj"), "* matches one segment")
check(not M.matches("/work/*", "/work/proj/sub"), "* does not cross /")
check(M.matches("/work/**", "/work/proj/sub"), "** crosses /")
check(M.matches("/work/**/src", "/work/src"), "**/ matches zero directories")
check(M.matches("/work/**/src", "/work/a/b/src"), "**/ matches several directories")
check(M.matches("/w?rk", "/work"), "? matches one character")

-- plan ---------------------------------------------------------------------
local rules = {
  { path = "/a", command = "nvm use 20" },
  { path = "/a", command = "echo second" },
  { path = "/b", command = "echo b" },
  { path = "/a/*", command = "echo child", on = "open" },
}

local first, state = M.plan(rules, "/a", nil)
check(#first == 2, "first prompt runs enter rules")
check(first[1].command == "nvm use 20" and first[2].command == "echo second", "rule order kept")

local again = M.plan(rules, "/a", state)
check(#again == 0, "same directory at the next prompt runs nothing")

local moved, moved_state = M.plan(rules, "/a/sub", state)
check(#moved == 2, "entering a subdirectory runs the parent's enter rules")
check(moved[1].command ~= "echo child", "open rule stays quiet when a directory is entered later")

local open_rules = { { path = "/a/*", command = "echo child", on = "open" } }
local opened, opened_state = M.plan(open_rules, "/a/sub", nil)
check(#opened == 1 and opened[1].command == "echo child", "open rule runs on a new block's first directory")
check(#(M.plan(open_rules, "/a/sub", opened_state)) == 0, "open rule does not run again")

local back = M.plan(rules, "/a", moved_state)
check(#back == 2, "returning to a directory runs its rules again")

-- handler ------------------------------------------------------------------
M.listen()

M.load = function() return { enabled = true, rules = { { path = "/proj", command = "nvm use 20" } } } end

local pwd_handler = handlers["com.superlogical.terminal.pwd_changed"]
check(type(pwd_handler) == "table" and #pwd_handler == 1, "pwd_changed handler registered")
check(handlers["block_closed"] ~= nil, "block_closed handler registered")

emit("com.superlogical.terminal.pwd_changed", {
  block_id = "block:1",
  pwd = "file://host/proj",
})
emit("com.superlogical.terminal.pwd_changed", {
  block_id = "block:1",
  pwd = "file://host/proj",
})
check(#writes == 1, "repeated prompt reports write once")
check(writes[1].block_id == "block:1" and writes[1].data == "nvm use 20\r", "write targets the reporting block")

emit("com.superlogical.terminal.pwd_changed", {
  block_id = "block:2",
  payload = { pwd = "file://host/proj" },
})
check(#writes == 2, "another block gets its own run, payload.pwd is read")

M.load = function() return { enabled = false, rules = { { path = "/proj", command = "nvm use 20" } } } end
emit("com.superlogical.terminal.pwd_changed", { block_id = "block:3", pwd = "file://host/proj" })
check(#writes == 2, "disabled rules write nothing")

check(action_defs["autocmd"] ~= nil and action_defs["autocmd_manage"] ~= nil, "actions registered")

if failures > 0 then
  error(failures .. " check(s) failed")
end
print("autocmd test: ok")
