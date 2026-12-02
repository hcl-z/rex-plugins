-- test.lua -- offline harness for toolkit.lua, run with luajit.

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

local home = os.getenv("HOME")
local root = home .. "/.cache/rex-toolkit-test"
sh("rm -rf " .. quote(root) .. " && mkdir -p " .. quote(root .. "/proj") .. " " .. quote(root .. "/empty") .. " " .. quote(root .. "/bunproj"))
local project = root .. "/proj"

local function write(path, text)
  local f = assert(io.open(path, "w"))
  f:write(text)
  f:close()
end

write(project .. "/package.json", '{"scripts":{"dev":"vite --port 3000","build":"vite build"}}')
write(project .. "/pnpm-lock.yaml", "")
write(root .. "/bunproj/package.json", '{"scripts":{}}')
write(root .. "/bunproj/bun.lockb", "")

local calls = { splits = {}, writes = {}, picks = {} }
local actions = {}
local decode_input

rex = {
  log = function() end,
  bind = function() end,
  session_id = nil,
  layout = { block = function(t) return t end },
  json = {
    decode = function(text)
      decode_input = text
      return { scripts = { dev = "vite --port 3000", build = "vite build" } }
    end,
  },
  ui = {
    pick = function(opts)
      calls.picks[#calls.picks + 1] = opts
      return table.remove(calls.answers or {}, 1)
    end,
  },
  block = {
    call = function(creator, method, args)
      if method == "pwd" then return { pwd = "file://" .. project } end
      if method == "write" then
        calls.writes[#calls.writes + 1] = args.data
        return {}
      end
      return nil, "unexpected " .. method
    end,
  },
  session = {
    new_split = function(opts)
      calls.splits[#calls.splits + 1] = opts
      return { session_id = "s", block_id = "b" }
    end,
  },
  action = function(def) actions[def.name] = def end,
}

local M = dofile("toolkit.lua")

local failures = 0
local function check(cond, label)
  if cond then
    print("PASS  " .. label)
  else
    failures = failures + 1
    print("FAIL  " .. label)
  end
end

-- task_items ---------------------------------------------------------------
local items = M.task_items({ build = "vite build", dev = "vite" }, "pnpm")
check(#items == 2 and items[1].id == "build" and items[2].id == "dev", "task_items sorts by name")
check(items[1].detail == "pnpm" and items[1].icon == "package", "task_items carries the package manager")

-- package_manager ----------------------------------------------------------
check(M.package_manager(project) == "pnpm", "detects pnpm from pnpm-lock.yaml")
check(M.package_manager(root .. "/bunproj") == "bun", "detects bun from bun.lockb")
check(M.package_manager(root .. "/empty") == "npm", "defaults to npm")

-- tasks --------------------------------------------------------------------
local task_items, task_err, pm = M.tasks(project)
check(task_items ~= nil and #task_items == 2, "tasks reads package.json in the directory")
check(pm == "pnpm", "tasks reports the package manager")
check(decode_input ~= nil and decode_input:match("vite"), "tasks hands the file to rex.json.decode")

local missing_items, missing_err = M.tasks(root .. "/empty")
check(missing_items == nil and type(missing_err) == "string", "tasks reports a missing package.json")

-- history ------------------------------------------------------------------
local raw = table.concat({
  ": 1700000000:0;git status",
  ": 1700000001:0;npm run dev",
  ": 1700000002:0;git status",
  "",
  ": 1700000003:0;ls -la",
}, "\n")
local commands = M.parse_history(raw)
check(#commands == 4, "parse_history drops blank lines and the zsh prefix")
check(commands[1] == "git status" and commands[4] == "ls -la", "parse_history keeps commands verbatim")

local hist_items, by_id = M.history_items(commands, 10)
check(#hist_items == 3, "history_items drops exact duplicates")
check(by_id[hist_items[1].id] == "ls -la", "history_items shows the newest command first")
check(by_id[hist_items[3].id] == "npm run dev", "history_items keeps the older unique command")

local limited = M.history_items(commands, 1)
check(#limited == 1, "history_items honours the limit")

-- action: task -------------------------------------------------------------
local task = actions.task
check(task ~= nil, "task action registered")

calls.answers = { "dev" }
local task_result = task.run({ origin = "api" }, {})
check(#calls.splits == 1, "task opens one new split")
local split = calls.splits[1] or {}
local command = split.layout and split.layout.options and split.layout.options.command
check(split.direction == "horizontal" and split.side == "after", "task splits to the right")
check(split.layout and split.layout.options.cwd == project, "task runs in the project directory")
check(type(command) == "table" and command[3] == "pnpm run 'dev'", "task runs the script with the detected manager")
check(task_result and task_result.script == "dev", "task returns what it ran")

-- action: hist -------------------------------------------------------------
local hist = actions.hist
check(hist ~= nil, "hist action registered")

M.history = function() return M.history_items({ "git status", "ls -la" }, 10) end
calls.answers = { "1" }
local hist_result = hist.run({ origin = "api" }, {})
check(#calls.writes == 1 and calls.writes[1] == "ls -la", "hist writes the picked command without Return")
check(hist_result and hist_result.inserted == "ls -la", "hist returns the inserted command")

sh("rm -rf " .. quote(root))
os.exit(failures == 0 and 0 or 1)
