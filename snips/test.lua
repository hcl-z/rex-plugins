-- test.lua -- offline harness for snips.lua, run with luajit.
-- Storage is stubbed; storage round-trip with the real rex.json is covered by
-- selftest.lua, which runs inside Rex.

local actions = {}
local bindings = {}
local writes, inputs, picks = {}, {}, {}
local answers = { input = {}, pick = {} }

rex = {
  log = function() end,
  bind = function(key, name) bindings[#bindings + 1] = { key = key, name = name } end,
  session_id = nil,
  json = {},
  ui = {
    input = function(opts)
      inputs[#inputs + 1] = opts
      return table.remove(answers.input, 1)
    end,
    pick = function(opts)
      picks[#picks + 1] = opts
      return table.remove(answers.pick, 1)
    end,
  },
  block = {
    call = function(creator, method, args)
      if method == "write" then
        writes[#writes + 1] = args.data
        return {}
      end
      return nil, "unexpected method " .. tostring(method)
    end,
  },
  action = function(def) actions[def.name] = def end,
}

local M = dofile("snips.lua")

local store
M.load = function() return store end
M.save = function(data) store = data; return true end

local failures = 0
local function check(cond, label)
  if cond then
    print("PASS  " .. label)
  else
    failures = failures + 1
    print("FAIL  " .. label)
  end
end

local function reset(snippets)
  store = { snippets = snippets or {} }
  writes, inputs, picks = {}, {}, {}
  answers.input, answers.pick = {}, {}
end

-- pure helpers -------------------------------------------------------------
local names = M.placeholders("git checkout {branch} && ls {dir} {branch}")
check(#names == 2 and names[1] == "branch" and names[2] == "dir", "placeholders keeps order and drops repeats")

local filled = M.fill("echo {a} {b}", { a = "100%" })
check(filled == "echo 100% {b}", "fill replaces known names and keeps the rest")

local items = M.items({ snippets = { { name = "x", command = "echo x", mode = "run" } } })
check(items[1].id == "__new" and items[2].title == "x", "items puts 新建 first and lists snippets")
check(items[2].detail == "run", "items shows the run mode")

-- insert flow --------------------------------------------------------------
reset({ { name = "看端口", command = "lsof -i:{port}", mode = "insert" } })
answers.pick = { "1" }
answers.input = { "3000" }
local result = actions.snip.run({}, {})
check(#writes == 1 and writes[1] == "lsof -i:3000", "snip fills placeholders and inserts")
check(result and result.mode == "insert", "snip reports the mode")

-- run flow -----------------------------------------------------------------
reset({ { name = "hi", command = "echo hi", mode = "run" } })
answers.pick = { "1" }
actions.snip.run({}, {})
check(#writes == 1 and writes[1] == "echo hi\r", "run mode appends Return")

-- cancelled placeholder ----------------------------------------------------
reset({ { name = "x", command = "echo {a}", mode = "insert" } })
answers.pick = { "1" }
actions.snip.run({}, {})
check(#writes == 0, "cancelling a placeholder writes nothing")

-- create from the search list ----------------------------------------------
reset({})
answers.pick = { "__new", "insert" }
answers.input = { "新命令", "echo {who}", "me" }
local created = actions.snip.run({}, {})
check(store.snippets[1] ~= nil and store.snippets[1].name == "新命令", "creating from the list saves the snippet")
check(store.snippets[1].mode == "insert", "creating uses the picked mode")
check(#writes == 1 and writes[1] == "echo me", "a freshly created snippet is inserted right away")
check(created and created.created ~= nil, "create flow returns the new snippet")

-- manage: edit -------------------------------------------------------------
reset({ { name = "old", command = "old cmd", mode = "insert" } })
answers.pick = { "1", "edit", "run" }
answers.input = { "new name", "new cmd" }
actions.snip_manage.run({}, {})
check(store.snippets[1].name == "new name", "edit updates the name")
check(store.snippets[1].command == "new cmd", "edit updates the command")
check(store.snippets[1].mode == "run", "edit updates the mode")

-- manage: delete -----------------------------------------------------------
reset({ { name = "gone", command = "rm -rf ./tmp" } })
answers.pick = { "1", "delete", "delete" }
actions.snip_manage.run({}, {})
check(#store.snippets == 0, "delete removes the snippet")

-- manage: delete cancelled -------------------------------------------------
reset({ { name = "stay", command = "echo stay" } })
answers.pick = { "1", "delete" }
actions.snip_manage.run({}, {})
check(#store.snippets == 1, "cancelling the delete keeps the snippet")

-- manage: insert operation -------------------------------------------------
reset({ { name = "ins", command = "echo {x}", mode = "run" } })
answers.pick = { "1", "insert" }
answers.input = { "v" }
actions.snip_manage.run({}, {})
check(#writes == 1 and writes[1] == "echo v", "manage insert always inserts, whatever the saved mode")

-- write failure -----------------------------------------------------------
reset({ { name = "x", command = "echo x", mode = "insert" } })
answers.pick = { "1" }
local original_call = rex.block.call
rex.block.call = function() return nil, "no terminal in focus" end
local ok, err = pcall(actions.snip.run, {}, {})
rex.block.call = original_call
check(not ok and tostring(err):match("no terminal"), "a write failure surfaces as an action error")

-- bindings -----------------------------------------------------------------
check(#bindings == 2, "both actions are bound in the config context")
check(bindings[1].key == "alt+cmd+k" and bindings[1].name == "snip", "search is on alt+cmd+k")
check(bindings[2].key == "alt+cmd+l" and bindings[2].name == "snip_manage", "manage is on alt+cmd+l")

os.exit(failures == 0 and 0 or 1)
