-- The shelf rules against a pretend Readwise. Run on a Kindle, from KOReader's folder:
--   ./luajit /tmp/kr/tests/shelves_test.lua /tmp/kr/plugins
require("setupkoenv")
local PLUGINS = arg[1] or "plugins"
local STORE = os.tmpname()
local fails=0; local function check(n,ok,...) if not ok then fails=fails+1 end print(ok and "ok  " or "FAIL",n,...) end
local S=dofile(PLUGINS .. "/readwisesync.koplugin/shelves.lua")
local null=require("json").null or function() end
local R,calls,down,nopatch={},{},false,false
local function add(id,title,status,o) o=o or {}; R[id]={id=id,title=title,status=status,creation_origin=o.o or "uploaded_ebook",status_changed_at=o.c or "2026-12-31T10:00:00Z",started_reading_at=o.s or null,finished_reading_at=o.f or null,progress=null} end
local core={request=function(m,p,b) if down then return nil end; calls[#calls+1]={m,p,b}
 if m=="GET" then local ids=p:match("ids=([%d,]+)"); local r={} for id,x in pairs(R) do if not ids or (","..ids..","):find(","..id..",",1,true) then local y={} for k,v in pairs(x) do y[k]=v end r[#r+1]=y end end return 200,{results=r} end
 if nopatch then return 500 end
 local r={} for _,i in ipairs(b.items) do local x=R[i.id]; if x.refuse then r[#r+1]={id=i.id,status="error",error={}} else x.status=i.status; x.status_changed_at="2027-01-01T12:00:01Z"; if i.finished_reading_at then x.finished_reading_at=i.finished_reading_at end if i.started_reading_at then x.started_reading_at=i.started_reading_at end r[#r+1]={id=i.id,status="updated"} end end return 200,{results=r} end}
local function n(m) local c=0 for _,x in ipairs(calls) do if x[1]==m then c=c+1 end end return c end
os.remove(STORE); local store=require("luasettings"):open(STORE)
store:saveSetting("links",{a={book_id=1,title="Alpha: Sub"},b={book_id=2,title="Beta"},c={book_id=3,title="Gamma Book"},d={title="Nomatch"},e={book_id=5,title="Eps"}})
add(1,"Alpha","currently_reading",{s="2026-12-01T00:00:00Z"}) add(2,"Beta","want_to_read") add(3,"Gamma Book","deleted") add(5,"Eps","finished",{f="2026-05-01T00:00:00Z"})
add(8,"Gamma book","currently_reading",{o="audible"}) add(9,"Gamma Book","currently_reading",{o="bookwise"})
local N=os.time{year=2027,month=1,day=1,hour=18}; local s=S:new(store,core)
local ok,ch=s:refresh(N); check("first refresh",ok and ch and s:get("a").shelf=="currently_reading" and s:get("e").finished=="2026-05-01T00:00:00")
check("removed entry replaced by the live one, not the audiobook",store:readSetting("links").c.book_id==9 and s:get("c").shelf=="currently_reading"); check("unmatched has no shelf",s:get("d")==nil and not s:move("d","finished"))
calls={}; ok,ch=s:refresh(N+60); check("second refresh: one small request, no change",ok and not ch and #calls==1 and n("PATCH")==0,#calls)
s:move("a","finished",N); check("shown at once",s:get("a").shelf=="finished" and s:waiting()); ok=s:refresh(N+1)
check("sent with the date",R[1].status=="finished" and R[1].finished_reading_at==S.utc(N).."Z" and not s:waiting() and s:get("a").shelf=="finished",R[1].finished_reading_at)
s:move("e","currently_reading",N); s:refresh(N+1); check("finished date kept when reading again",R[5].finished_reading_at=="2026-05-01T00:00:00Z" and R[5].status=="currently_reading" and s:get("e").left)
s:move("e","finished",N+100); s:refresh(N+101); check("slip undone: old date stays",R[5].status=="finished" and R[5].finished_reading_at=="2026-05-01T00:00:00Z",R[5].finished_reading_at)
down=true; s:move("b","currently_reading",N); ok=s:refresh(N); check("offline: waits, shown here",not ok and s:waiting() and s:get("b").shelf=="currently_reading")
store=require("luasettings"):open(STORE); s=S:new(store,core); check("waiting move survives a restart",s:waiting() and s:get("b").shelf=="currently_reading")
down=false; nopatch=true; ok=s:refresh(N); check("server error: keeps waiting and keeps the shelf",not ok and s:waiting() and s:get("b").shelf=="currently_reading"); nopatch=false
s:refresh(N); check("sent later with start date",R[2].status=="currently_reading" and R[2].started_reading_at==S.utc(N).."Z" and not s:waiting())
s:move("b","paused",N); R[2].status="did_not_finish"; R[2].status_changed_at=S.utc(N+500).."Z"; s:refresh(N+600); check("later change in Readwise wins",s:get("b").shelf=="did_not_finish" and R[2].status=="did_not_finish" and not s:waiting())
R[2].refuse=true; s:move("b","want_to_read",N+700); s:refresh(N+701); check("refused: back to Readwise's shelf",s:get("b").shelf=="did_not_finish" and not s:waiting()); R[2].refuse=nil
s:move("b","want_to_read",N+800); s:move("b","currently_reading",N+801); s:move("b","want_to_read",N+802); s:refresh(N+803); check("last of several moves counts",R[2].status=="want_to_read")
check("ask to start",s:suggest("b",0.1,false,200)=="currently_reading"); check("asked only once",s:suggest("b",0.1,false,200)==nil); check("short look: not asked",s:suggest("b",0.1,false,20)==nil)
check("ask at the end",s:suggest("b",0.99,false,10)=="finished"); check("finished book reread: not asked",s:suggest("a",0.3,false,900)==nil and s:suggest("a",1,true,900)==nil); check("unlinked: not asked",s:suggest("zz",1,true,900)==nil)
os.remove(STORE)
print(fails == 0 and "ALL OK" or fails .. " FAILED")
os.exit(fails == 0 and 0 or 1)
