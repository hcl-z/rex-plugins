-- watch.lua -- the long-running half of autocmd: keep a rex.on handler for
-- every terminal's pwd_changed event and type the matching commands.
--
-- Run it with: rex do --all /Users/clhong/person/rex-plugins/autocmd/watch.lua
--
-- This Rex version doesn't run rex.on handlers from init.lua, so the hooks
-- live in this script. Keep it running (launchd, tmux, a spare tab) and it
-- covers every session, including ones created later.

local HOME = os.getenv("HOME") or ""

local M = dofile(HOME .. "/person/rex-plugins/autocmd/autocmd.lua")
M.listen()

rex.log("info", "autocmd: watching")
