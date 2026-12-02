-- ai.lua -- Claude in Rex's command palette and panes.
--
--   ai         Ask about the focused terminal: screen + cwd + question, opened
--              in a framed, streaming panel.
--   ai_cmd     Natural language to one command, generated in place: the pane
--              label shows progress, then the command is offered for insertion.
--   ai_model   Choose model and effort.
--   ai_chat    Open an interactive Claude session in the focused cwd.
--
-- Load from ~/.config/rex/init.lua:
--   dofile(os.getenv("HOME") .. "/person/rex-plugins/ai/ai.lua")
-- then run `rex config reload`.
--
-- Keys: Option+Cmd+A ask, Option+Cmd+G generate, Option+Cmd+M model

local M = {}

local HOME = os.getenv("HOME") or ""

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

M.claude = find_exec("claude", {
  HOME .. "/.local/bin/claude",
  "/opt/homebrew/bin/claude",
  "/usr/local/bin/claude",
})

M.ps = find_exec("ps", { "/bin/ps", "/usr/bin/ps" })

M.prefs_path = HOME .. "/.config/rex/ai.json"

local MODEL_CHOICES = {
  { id = "__default", title = "环境默认", subtitle = "与 opus 同一后端 · 实测首字 ~8.5s" },
  { id = "opus", title = "opus", subtitle = "实测首字 ~8.5s / 总计 ~11.5s" },
  { id = "sonnet", title = "sonnet", subtitle = "实测首字 ~11.7s / 总计 ~14.7s" },
  { id = "haiku", title = "haiku", subtitle = "实测首字 ~12.5s（走 deepseek）" },
  { id = "__custom", title = "自定义…", subtitle = "输入任意模型名" },
}

local EFFORT_CHOICES = {
  { id = "low", title = "low", subtitle = "最快 · 实测总计 ~11.3s（默认）" },
  { id = "medium", title = "medium", subtitle = "平衡 · 实测与 low 接近" },
  { id = "high", title = "high", subtitle = "更慢、更深入" },
  { id = "__none", title = "不指定", subtitle = "交给 Claude Code 的默认" },
}

function M.load_prefs()
  local file = io.open(M.prefs_path, "r")
  if not file then return { model = "", effort = "low" } end
  local text = file:read("*a")
  file:close()
  local ok, data = pcall(rex.json.decode, text)
  if ok and type(data) == "table" then
    return {
      model = type(data.model) == "string" and data.model or "",
      effort = type(data.effort) == "string" and data.effort or "low",
    }
  end
  return { model = "", effort = "low" }
end

function M.save_prefs(prefs)
  local text = rex.json.encode(prefs, { indent = true })
  if text == nil then return nil, "序列化失败" end
  local tmp = M.prefs_path .. ".tmp"
  local file, err = io.open(tmp, "w")
  if not file then return nil, err end
  file:write(text)
  file:close()
  return os.rename(tmp, M.prefs_path)
end

local function trim(text)
  return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function one_line(text, limit)
  text = trim((text or ""):gsub("%s+", " "))
  if #text > limit then return text:sub(1, limit - 1) .. "…" end
  return text
end

local function decode_file_url(value)
  local path = value:gsub("^file://[^/]*", "")
  return (path:gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end))
end

local function focused_cwd()
  local r = rex.block.call("com.superlogical.terminal", "pwd", {})
  if type(r) ~= "table" or not r.pwd then return nil end
  return decode_file_url(r.pwd)
end

-- Keeps the tail only: a terminal's scrollback can be far more than a prompt
-- should carry.
function M.tail(text, max_lines)
  local lines = {}
  for line in ((text or "") .. "\n"):gmatch("(.-)\n") do
    lines[#lines + 1] = line
  end
  local first = math.max(1, #lines - max_lines + 1)
  local kept = {}
  for i = first, #lines do kept[#kept + 1] = lines[i] end
  return table.concat(kept, "\n")
end

function M.screen(max_lines)
  local r = rex.block.call("com.superlogical.terminal", "format", {
    format = "text",
    trim = true,
    max_bytes = 24000,
  })
  if type(r) ~= "table" or not r.content then return "" end
  return M.tail(r.content, max_lines or 160)
end

function M.build_question_prompt(dir, screen, question)
  return table.concat({
    "你是运行在 Rex 终端里的助手。",
    "当前目录：" .. dir,
    "",
    "下面是终端最近的输出（可能被截断）：",
    "----- 终端输出开始 -----",
    screen,
    "----- 终端输出结束 -----",
    "",
    "用户的问题：" .. question,
    "",
    "请用中文回答。需要命令时放在 ```bash 代码块里。不要复述整段终端输出。",
  }, "\n")
end

function M.build_command_prompt(dir, request)
  return table.concat({
    "你是一个命令行助手，用户在目录 " .. dir .. " 下提出需求。",
    "只输出一条可以直接在 shell 里运行的命令。",
    "不要解释，不要代码块标记，不要行首提示符。",
    "",
    "需求：" .. request,
  }, "\n")
end

-- Pulls the first usable line out of an answer. A fenced block is trusted;
-- without one, prose is rejected so we do not offer a sentence as a command.
function M.extract_command(text)
  if not text then return nil end
  text = text:gsub("\r", "")
  local fenced = text:match("```[%w%-]*\n(.-)\n```")
  local candidate = fenced or text
  for line in candidate:gmatch("[^\n]+") do
    line = trim(line)
    if line ~= "" then
      line = line:gsub("^%$ ", "")
      if fenced then return line end
      local prose = line:match("^[-*+>]%s") or line:match("^#") or line:match("^%s*%d+[%.%)]%s")
      if not prose and line:byte() and line:byte() < 128 then
        return line
      end
      return nil
    end
  end
  return nil
end

local function split(dir, command)
  return rex.session.new_split {
    direction = "horizontal",
    side = "after",
    ratio = 0.5,
    focus = true,
    layout = rex.layout.block {
      flavor = "com.superlogical.terminal.shell",
      options = { cwd = dir, command = command },
    },
  }
end

-- Rex actions cannot write to a terminal (write is input), but the terminal's
-- tty device accepts output. That is enough to report OSC 7501 status, which
-- Rex shows as a spinner / dot on the tab.
local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

function M.b64(text)
  local bits = text:gsub(".", function(char)
    local byte = char:byte()
    local out = ""
    for i = 8, 1, -1 do
      out = out .. (byte % 2 ^ i - byte % 2 ^ (i - 1) > 0 and "1" or "0")
    end
    return out
  end)
  bits = bits .. "0000"
  local encoded = bits:gsub("%d%d%d?%d?%d?%d?", function(chunk)
    if #chunk < 6 then return "" end
    local value = 0
    for i = 1, 6 do
      if chunk:sub(i, i) == "1" then value = value + 2 ^ (6 - i) end
    end
    return B64:sub(value + 1, value + 1)
  end)
  return encoded .. ({ "", "==", "=" })[#text % 3 + 1]
end

-- The tty behind the focused terminal, found through its foreground process.
function M.tty_for_block()
  local info = rex.block.call("com.superlogical.terminal", "process", {})
  if type(info) ~= "table" then return nil end
  local pid = (info.foreground and info.foreground.pid)
    or (info.child and info.child.pid)
  if not pid or not M.ps then return nil end

  local r = rex.exec({ M.ps, "-o", "tty=", "-p", tostring(pid) }, { timeout = 5 })
  if not r or not r.ok then return nil end
  local tty = trim(r.stdout or "")
  if tty == "" or tty == "?" or tty == "-" then return nil end
  return "/dev/" .. tty
end

function M.report_status(path, state, msg)
  local file = io.open(path, "a")
  if not file then return false end
  local body = "state=" .. state .. ":app=rex-ai"
  if msg and msg ~= "" then body = body .. ":msg=" .. M.b64(msg) end
  file:write("\27]7501;" .. body .. "\7")
  file:close()
  return true
end

-- Running status: the tab first, the pane label as a fallback.
local function with_status(block_id, text, fn)
  if block_id then
    local tty = M.tty_for_block()
    if tty and M.report_status(tty, "working", text) then
      local ok, result, err = pcall(fn)
      M.report_status(tty, "clear")
      if not ok then error(result, 0) end
      return result, err
    end
  end

  if not block_id then return fn() end

  local info = rex.session.describe_block { block_id = block_id }
  if type(info) ~= "table" or type(info.block) ~= "table" then
    return fn()
  end
  local previous = info.block.label or ""

  rex.session.set_block_label { block_id = block_id, label = text }
  local ok, result, err = pcall(fn)
  rex.session.set_block_label { block_id = block_id, label = previous }
  if not ok then error(result, 0) end
  return result, err
end

-- Launches an interactive Claude Code session in a split, seeded with the
-- question. Claude keeps the whole context, tools and session features.
local function open_claude(dir, prompt, title)
  local argv = { M.claude }
  local prefs = M.load_prefs()
  if (prefs.model or "") ~= "" then
    argv[#argv + 1] = "--model"
    argv[#argv + 1] = prefs.model
  end
  if (prefs.effort or "") ~= "" then
    argv[#argv + 1] = "--effort"
    argv[#argv + 1] = prefs.effort
  end
  argv[#argv + 1] = prompt

  local result, err = split(dir, argv)
  if result == nil then return nil, err end

  local block_id = result.block_ids and result.block_ids[1]
  if block_id then
    rex.session.set_block_label { block_id = block_id, label = "Claude · " .. one_line(title, 40) }
  end
  return result
end

rex.action {
  name = "ai",
  title = "AI: Ask About This Terminal",
  description = "Opens Claude Code in a split, seeded with the terminal's recent output, the cwd and your question.",
  category = "AI",
  keywords = "ai claude explain error fix why",
  args = { question = "string?" },
  run = function(ctx, args)
    if not M.claude then error("找不到 claude 命令，请先安装 Claude Code", 0) end

    local dir = focused_cwd()
    if not dir then error("请先聚焦一个终端", 0) end

    local question = args.question
    if question == nil then
      question = rex.ui.input {
        title = "问 AI",
        placeholder = "解释这个报错 / 下一步该怎么办",
        confirm = "发送",
      }
      if question == nil then return end
    end
    question = trim(question)
    if question == "" then return end

    local prompt = M.build_question_prompt(dir, M.screen(160), question)
    local opened, open_err = open_claude(dir, prompt, question)
    if opened == nil then error(open_err, 0) end
    return { cwd = dir, mode = "chat" }
  end,
}

rex.action {
  name = "ai_cmd",
  title = "AI: Natural Language to Command",
  description = "Generates one shell command in a panel; Enter inserts it back into the calling terminal without running it.",
  category = "AI",
  keywords = "ai claude command generate shell natural language",
  args = { request = "string?" },
  run = function(ctx, args)
    if not M.claude then error("找不到 claude 命令，请先安装 Claude Code", 0) end

    local request = args.request
    if request == nil then
      request = rex.ui.input {
        title = "AI 生成命令",
        placeholder = "例如：看看 8080 被谁占了",
        confirm = "生成",
      }
      if request == nil then return end
    end
    request = trim(request)
    if request == "" then return end

    local dir = focused_cwd() or HOME
    local prefs = M.load_prefs()
    local argv = { M.claude, "-p" }
    if (prefs.model or "") ~= "" then
      argv[#argv + 1] = "--model"
      argv[#argv + 1] = prefs.model
    end
    if (prefs.effort or "") ~= "" then
      argv[#argv + 1] = "--effort"
      argv[#argv + 1] = prefs.effort
    end
    argv[#argv + 1] = M.build_command_prompt(dir, request)

    local result, err = with_status(ctx.block_id, "AI 生成中…", function()
      return rex.exec(argv, { timeout = 28, cwd = dir })
    end)
    if result == nil then error(err, 0) end

    if result.timed_out then
      error("AI 超过 28 秒没有返回，请再试一次（长任务请用 ⌥⌘A 开会话）", 0)
    end

    local command = M.extract_command(result.stdout)
    if not command then
      local detail = (result.stderr or ""):gsub("%s+$", "")
      error("AI 没有返回可用的命令" .. (detail ~= "" and ("：" .. detail:sub(1, 200)) or ""), 0)
    end

    local picked, why = rex.ui.pick {
      title = "AI 生成的命令",
      confirm = "插入到终端",
      items = {
        { id = command, title = command, subtitle = "插入后自己按回车执行", icon = "terminal" },
      },
    }
    if picked == nil then
      if why ~= "cancelled" then rex.log("warn", "ai_cmd: " .. tostring(why)) end
      return
    end

    local written, write_err = rex.block.call("com.superlogical.terminal", "write", { data = command })
    if written == nil then error(write_err, 0) end
    return { command = command }
  end,
}

rex.action {
  name = "ai_model",
  title = "AI: Choose Model",
  description = "Picks the model passed to claude for the AI panel; saved to ~/.config/rex/ai.json.",
  category = "AI",
  keywords = "ai claude model sonnet opus haiku",
  run = function(ctx, args)
    local prefs = M.load_prefs()
    local current_model = (prefs.model or "") == "" and "__default" or prefs.model
    local items = {}
    for _, choice in ipairs(MODEL_CHOICES) do
      items[#items + 1] = {
        id = choice.id,
        title = choice.title,
        subtitle = choice.subtitle,
        detail = (choice.id == current_model) and "当前" or "",
        icon = "gear",
      }
    end

    local picked, why = rex.ui.pick {
      title = "AI 模型",
      placeholder = "选择或自定义",
      confirm = "使用",
      items = items,
    }
    if picked == nil then
      if why ~= "cancelled" then rex.log("warn", "ai_model: " .. tostring(why)) end
      return
    end

    local model = picked
    if picked == "__default" then
      model = ""
    elseif picked == "__custom" then
      model = rex.ui.input {
        title = "模型名",
        placeholder = "例如 sonnet、claude-sonnet-4-5",
        value = prefs.model or "",
        confirm = "保存",
      }
      if model == nil then return end
      model = trim(model)
    end

    local effort = prefs.effort or "low"
    local current_effort = effort == "" and "__none" or effort
    local effort_items = {}
    for _, choice in ipairs(EFFORT_CHOICES) do
      if choice.id == current_effort then
        effort_items[#effort_items + 1] = {
          id = choice.id, title = choice.title, subtitle = choice.subtitle,
          detail = "当前", icon = "gear",
        }
      end
    end
    for _, choice in ipairs(EFFORT_CHOICES) do
      if choice.id ~= current_effort then
        effort_items[#effort_items + 1] = {
          id = choice.id, title = choice.title, subtitle = choice.subtitle, icon = "gear",
        }
      end
    end

    local picked_effort = rex.ui.pick {
      title = "推理强度",
      placeholder = "low 更快，high 更深",
      confirm = "保存",
      items = effort_items,
    }
    if picked_effort ~= nil then
      effort = (picked_effort == "__none") and "" or picked_effort
    end

    local ok, err = M.save_prefs { model = model, effort = effort }
    if not ok then error(err, 0) end
    return { model = model, effort = effort }
  end,
}

rex.action {
  name = "ai_chat",
  title = "AI: Open a Claude Session Here",
  description = "Opens an interactive Claude Code session in the focused terminal's directory, in a new split.",
  category = "AI",
  keywords = "ai claude chat session agent",
  run = function(ctx, args)
    if not M.claude then error("找不到 claude 命令，请先安装 Claude Code", 0) end

    local dir = focused_cwd() or HOME
    local result, err = split(dir, { M.claude })
    if result == nil then error(err, 0) end
    return { cwd = dir }
  end,
}

if rex.bind and rex.session_id == nil then
  rex.bind("alt+cmd+a", "ai")
  rex.bind("alt+cmd+g", "ai_cmd")
  rex.bind("alt+cmd+m", "ai_model")
end

return M
