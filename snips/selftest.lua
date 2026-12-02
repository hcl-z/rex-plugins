-- selftest.lua -- storage round-trip against the real Rex JSON codec.
-- Run inside Rex:  rex do /Users/clhong/person/rex-plugins/snips/selftest.lua
-- It never touches ~/.config/rex/snippets.json.

local M = dofile("/Users/clhong/person/rex-plugins/snips/snips.lua")

local path = os.tmpname() .. "-snips.json"
os.remove(path)

local empty = M.load(path)
assert(#empty.snippets == 0, "missing file loads as empty")

M.add(empty, { name = "看端口", command = "lsof -i:{port}", mode = "insert" })
M.add(empty, { name = "hi", command = "echo hi", mode = "run" })
local ok, err = M.save(empty, path)
assert(ok, "save failed: " .. tostring(err))

local again = M.load(path)
assert(#again.snippets == 2, "round-trip lost snippets")
assert(again.snippets[1].name == "看端口", "round-trip lost the name")
assert(again.snippets[1].command == "lsof -i:{port}", "round-trip lost the command")
assert(again.snippets[2].mode == "run", "round-trip lost the mode")

M.update(again, 1, { name = "看端口2", command = "lsof -nP -iTCP:{port}", mode = "run" })
assert(M.save(again, path))
local third = M.load(path)
assert(third.snippets[1].name == "看端口2" and third.snippets[1].mode == "run", "update survived the save")

M.remove(third, 1)
assert(M.save(third, path))
assert(#M.load(path).snippets == 1, "remove survived the save")

os.remove(path)
print("snips selftest: ok")
