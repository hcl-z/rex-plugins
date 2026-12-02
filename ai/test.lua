-- test.lua -- offline harness for ai.lua, run with luajit.
-- The panel itself is tested separately by test_panel.py.

local actions, bindings = {}, {}
local splits, writes, labels, execs = {}, {}, {}, {}
local exec_answers = {}
local answers = { input = {}, pick = {} }
local pick_calls = {}

rex = {
  log = function() end,
  bind = function(key, name) bindings[#bindings + 1] = { key = key, name = name } end,
  session_id = nil,
  layout = { block = function(t) return t end },
  json = {
    decode = function(text)
      return {
        model = text:match('"model"%s*:%s*"([^"]*)"') or "",
        effort = text:match('"effort"%s*:%s*"([^"]*)"') or "low",
      }
    end,
    encode = function(value)
      return '{"model":"' .. (value.model or "") .. '","effort":"' .. (value.effort or "") .. '"}'
    end,
  },
  ui = {
    input = function(opts) return table.remove(answers.input, 1) end,
    pick = function(opts)
      pick_calls[#pick_calls + 1] = opts
      return table.remove(answers.pick, 1)
    end,
  },
  block = {
    call = function(creator, method, args)
      if method == "pwd" then return { pwd = "file:///tmp/proj" } end
      if method == "format" then return { content = "L1\nL2\nL200" } end
      if method == "process" then return { foreground = { pid = 4242 } } end
      if method == "write" then
        writes[#writes + 1] = args.data
        return {}
      end
      return nil, "unexpected " .. tostring(method)
    end,
  },
  session = {
    new_split = function(opts)
      splits[#splits + 1] = opts
      return { session_id = "s", block_ids = { "block:new" } }
    end,
    set_block_label = function(args) labels[#labels + 1] = args end,
    describe_block = function(args)
      return { block = { block_id = args.block_id, label = "my-shell" } }
    end,
  },
  exec = function(argv, opts)
    if argv[1] == "/bin/ps" or argv[1] == "/usr/bin/ps" then
      return { ok = true, stdout = "ttys042\n" }
    end
    execs[#execs + 1] = {
      argv = argv,
      opts = opts,
      label = labels[#labels] and labels[#labels].label,
    }
    return table.remove(exec_answers, 1)
  end,
  action = function(def) actions[def.name] = def end,
}

local M = dofile("ai.lua")
M.claude = "/fake/claude"
M.prefs_path = os.tmpname() .. "-ai.json"
os.remove(M.prefs_path)

local failures = 0
local function check(cond, label)
  if cond then
    print("PASS  " .. label)
  else
    failures = failures + 1
    print("FAIL  " .. label)
  end
end

local function read(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local text = f:read("*a")
  f:close()
  return text
end

local function find_arg(argv, flag)
  for i, value in ipairs(argv) do
    if value == flag then return argv[i + 1], i end
  end
  return nil
end

-- helpers ------------------------------------------------------------------
check(M.tail("a\nb\nc\nd", 2) == "c\nd", "tail keeps the last lines")

local command_prompt = M.build_command_prompt("/tmp/x", "看看 8080 谁在用")
check(command_prompt:match("只输出一条") and command_prompt:match("8080"), "command prompt carries the request")

local question_prompt = M.build_question_prompt("/tmp/x", "L1\nL2", "为什么失败")
check(question_prompt:match("为什么失败") and question_prompt:match("L2"), "question prompt carries screen and question")

-- ai -----------------------------------------------------------------------
local ai = actions.ai
check(ai ~= nil, "ai action registered")

ai.run({}, { question = "为什么构建失败" })
check(#splits == 1, "ai opens one split")
local argv = splits[1].layout.options.command
check(argv[1] == M.claude, "ai launches Claude Code itself")
check(argv[#argv]:match("为什么构建失败") ~= nil, "the seeded prompt carries the question")
check(argv[#argv]:match("L200") ~= nil, "the seeded prompt carries the terminal tail")
check(splits[1].layout.options.cwd == "/tmp/proj", "ai opens in the terminal cwd")
check(#labels == 1 and labels[1].label:match("^Claude · "), "the new pane is labelled Claude · …")

-- ai_cmd: no split, tab status via OSC 7501, command offered ---------------
local cmd = actions.ai_cmd
check(cmd ~= nil, "ai_cmd action registered")

check(M.b64("AI 生成中") == "QUkg55Sf5oiQ5Lit", "base64 encodes the message")
check(M.tty_for_block() == "/dev/ttys042", "the tty is resolved from the foreground process")

local status_file = os.tmpname()
M.tty_for_block = function() return status_file end

splits, writes, labels, execs = {}, {}, {}, {}
exec_answers = { { ok = true, stdout = "```sh\nlsof -i :3000\n```" } }
answers.pick = { "lsof -i :3000" }

local cmd_result = cmd.run({ session_id = "session:x", block_id = "block:y" }, { request = "看看 8080 被谁占了" })
check(#splits == 0, "ai_cmd opens no pane")
check(#execs == 1, "ai_cmd calls claude directly")
check(execs[1].argv[1] == M.claude and execs[1].argv[2] == "-p", "ai_cmd runs claude headless")
local has_flag = false
for _, value in ipairs(execs[1].argv) do
  if value == "--tools" or value == "--max-turns" then has_flag = true end
end
check(not has_flag, "ai_cmd leaves tools and turn limits unrestricted")
check(execs[1].argv[#execs[1].argv]:match("8080 被谁占了"), "ai_cmd passes the request")
check(find_arg(execs[1].argv, "--effort") == "low", "ai_cmd applies the saved effort")
check(#labels == 0, "the pane label is untouched when the tty works")
local reported = read(status_file) or ""
check(reported:find("state=working", 1, true) ~= nil, "reports working status to the tty")
check(reported:find("app=rex-ai", 1, true) ~= nil, "the status is tagged rex-ai")
check(reported:find("state=clear", 1, true) ~= nil, "clears the status afterwards")
check(#writes == 1 and writes[1] == "lsof -i :3000", "ai_cmd inserts the generated command")
check(cmd_result and cmd_result.command == "lsof -i :3000", "ai_cmd returns the command")

-- cancelled pick -----------------------------------------------------------
writes = {}
exec_answers = { { ok = true, stdout = "git status" } }
answers.pick = {}
cmd.run({ block_id = "block:y" }, { request = "状态" })
check(#writes == 0, "cancelling the command picker inserts nothing")

-- fallback: no tty, status moves to the pane label -------------------------
M.tty_for_block = function() return nil end
labels, writes, exec_answers = {}, {}, { { ok = true, stdout = "git status" } }
answers.pick = { "git status" }
cmd.run({ block_id = "block:y" }, { request = "状态" })
check(labels[1] ~= nil and labels[1].label == "AI 生成中…", "without a tty the label shows progress")
check(labels[#labels].label == "my-shell", "the label is restored afterwards")

-- timeout ------------------------------------------------------------------
labels = {}
exec_answers = { { ok = false, timed_out = true, stdout = "" } }
local timed_out, timeout_err = pcall(cmd.run, { block_id = "block:y" }, { request = "很慢的请求" })
check(not timed_out and tostring(timeout_err):match("28 秒"), "a timeout is reported")
check(labels[#labels].label == "my-shell", "the label is restored even on timeout")

-- no command in the answer -------------------------------------------------
exec_answers = { { ok = true, stdout = "我觉得你可以自己写" } }
local no_command, no_command_err = pcall(cmd.run, { block_id = "block:y" }, { request = "空回答" })
check(not no_command and tostring(no_command_err):match("没有返回可用的命令"), "a prose answer without a command fails readably")

-- ai_chat ------------------------------------------------------------------
local chat = actions.ai_chat
check(chat ~= nil, "ai_chat action registered")

-- model switch -------------------------------------------------------------
local model_action = actions.ai_model
check(model_action ~= nil, "ai_model action registered")
check(M.load_prefs().model == "" and M.load_prefs().effort == "low", "defaults: no model, low effort")

answers.pick = { "opus", "medium" }
local picked_model = model_action.run({}, {})
check(picked_model and picked_model.model == "opus", "model switch returns the choice")
check(M.load_prefs().model == "opus", "model switch persists the choice")
check(M.load_prefs().effort == "medium", "effort is persisted too")

splits = {}
actions.ai.run({}, { question = "换个模型" })
local model_argv = splits[1].layout.options.command
check(find_arg(model_argv, "--model") == "opus", "the saved model is passed to the panel")
check(find_arg(model_argv, "--effort") == "medium", "the saved effort is passed to the panel")

answers.pick = { "__custom", "high" }
answers.input = { "claude-sonnet-4-5" }
model_action.run({}, {})
check(M.load_prefs().model == "claude-sonnet-4-5", "custom model names are saved")
check(M.load_prefs().effort == "high", "custom effort is saved")

answers.pick = { "__default", "__none" }
model_action.run({}, {})
check(M.load_prefs().model == "", "环境默认 clears --model")
check(M.load_prefs().effort == "", "不指定 clears --effort")

-- A pick with an empty id is rejected by Rex, so every item needs one.
local bad_ids, seen_ids = 0, {}
for _, opts in ipairs(pick_calls) do
  seen_ids = {}
  for _, item in ipairs(opts.items or {}) do
    if item.id == nil or item.id == "" then bad_ids = bad_ids + 1 end
    if seen_ids[item.id] then bad_ids = bad_ids + 1 end
    seen_ids[item.id] = true
  end
end
check(bad_ids == 0, "every pick item has a non-empty unique id")

os.remove(M.prefs_path)

splits = {}
chat.run({}, {})
check(#splits == 1, "ai_chat opens a split")
check(splits[1].layout.options.command[1] == M.claude, "ai_chat runs claude interactively")

-- bindings -----------------------------------------------------------------
check(#bindings == 3, "three AI actions are bound")
check(bindings[1].key == "alt+cmd+a" and bindings[1].name == "ai", "ask is on alt+cmd+a")
check(bindings[2].key == "alt+cmd+g" and bindings[2].name == "ai_cmd", "generate is on alt+cmd+g")
check(bindings[3].key == "alt+cmd+m" and bindings[3].name == "ai_model", "model is on alt+cmd+m")
check(actions.ai_insert == nil, "the insert action is gone")

os.exit(failures == 0 and 0 or 1)
