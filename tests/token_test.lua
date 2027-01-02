-- What the plugin makes of the Readwise token. Run on a Kindle, from KOReader's folder:
--   ./luajit /tmp/kr/tests/token_test.lua /tmp/kr/plugins
require("setupkoenv")
local dir = os.tmpname()
os.remove(dir)
os.execute("mkdir " .. dir)
package.loaded["datastorage"] = { getSettingsDir = function() return dir end }
package.loaded["socketutil"] = { set_timeout = function() end, reset_timeout = function() end, table_sink = function() end }
local exporter
G_reader_settings = { readSetting = function() return exporter end }
local answer, used -- the pretend Readwise
package.loaded["socket.http"] = { request = function(r) used = r.headers.Authorization return 1, answer end }
local Core = dofile((arg[1] or "plugins") .. "/readwisesync.koplugin/core.lua")
local fails = 0
local function check(name, ok, ...) if not ok then fails = fails + 1 end print(ok and "ok  " or "FAIL", name, ...) end
local function ask(code) answer = code return Core.request("GET", "/api/v3/list/") end

check("new install", Core.tokenState() == "missing")
ask(401)
check("still missing after asking without one", Core.tokenState() == "missing")
exporter = { readwise = { token = "fromexporter" } }
check("KOReader's own exporter token counts", Core.token() == "fromexporter" and Core.tokenState() == "ok")
check("saved", Core.saveToken("first") and Core.token() == "first" and Core.tokenState() == "ok")
ask(200)
check("works", Core.tokenState() == "ok" and used == "Token first")
ask(500) ask(403) ask(429) ask("timeout")
check("other errors say nothing about the token", Core.tokenState() == "ok")
ask(401)
check("refused", Core.tokenState() == "rejected")
ask("timeout") ask(500)
check("still refused while offline", Core.tokenState() == "rejected")
answer = 401
check("a wrong new one is told", Core.checkToken("typo") == false and used == "Token typo")
answer = 204
check("a right one too", Core.checkToken("second") == true and Core.tokenState() == "rejected" and Core.token() == "first")
answer = "timeout"
check("or that nobody knows", Core.checkToken("second") == nil)
Core.saveToken("second")
check("a new token starts afresh", Core.tokenState() == "ok")
ask(200)
Core.saveToken("first")
check("one that works clears the note", Core.tokenState() == "ok")
local f = io.open(Core.token_file, "w") f:write("  copied \r\n") f:close()
check("a file made on a computer", Core.token() == "copied")
ask(401)
f = io.open(Core.rejected_file) local kept = f:read("*a") f:close()
check("the token itself isn't in the note", not kept:find("copied"))
os.execute("rm -r " .. dir)
print(fails == 0 and "ALL OK" or "FAILS " .. fails)
