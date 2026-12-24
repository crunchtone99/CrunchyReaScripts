-- @description ct_painter 1.1 - popup track, item, marker and region colors
-- @version 1.1
-- @author CrunchyReaScripts
-- @about Native Lua/gfx. Assign a shortcut in the Main action list.
local r,g=reaper,gfx
local function read(k) return r.GetExtState("ct_palette",k) end
local function save(k,v) r.SetExtState("ct_palette",k,tostring(v),true) end
local mac=r.GetOS():match("OSX") or r.GetOS():match("macOS")
local cmd=mac and "Cmd" or "Ctrl"
local base={0xBB484F,0xDE6255,0xBC7752,0xCD9850,0xBBA855,0x929F56,0x63A267,0x479979,0x419994,0x458FA9,0x5684BC,0x7378BD,0x9672B7,0xB16CA1,0xC47791,0xA68A78,0x8796A5,0x919191}
local names={"Crimson","Vermilion","Copper","Amber","Honey","Olive","Leaf","Jade","Teal","Lagoon","Denim","Iris","Violet","Orchid","Rose","Clay","Slate","Gray"}
local function rgb(c) return c>>16,(c>>8)&255,c&255 end
local function tint(c,a)
  local function mix(v) return math.floor(v*(1-math.abs(a))+255*math.max(a,0)+.5) end
  local x,y,z=rgb(c)
  return mix(x)<<16 | mix(y)<<8 | mix(z)
end
local colors,favs={},{}
local function factory()
  colors,favs={},{}
  for _,a in ipairs({-.39,-.21,0,.24,.46}) do
    for _,c in ipairs(base) do colors[#colors+1]=tint(c,a) end
  end
end
local function persist(key)
  save(key,table.concat(colors,",").."|"..table.concat(favs,","))
end
local function restore(key)
  local a,b=read(key):match("^(.*)|(.*)$")
  if not a then return end
  local list={}
  for n in a:gmatch("%d+") do list[#list+1]=tonumber(n) end
  if #list~=90 then return end
  colors,favs=list,{}
  for n in b:gmatch("%d+") do favs[#favs+1]=tonumber(n) end
end
factory()
restore("current")
local children=read("children")=="true"
local scale=tonumber(read("scale")) or 1
local mode="Auto"
local closeAfter=read("closeAfter")~="false"
local closeModified=read("closeModified")=="true"
local policy=read("takeRule")
if policy~="keep" and policy~="paint" then policy="ask" end
local message,done,pending="",false,nil
local function native(c) return r.ColorToNative(rgb(c)) | 0x1000000 end



local function markers()
  local list={}
  if not r.GetNumRegionsOrMarkers then return list end
  local info=r.GetRegionOrMarkerInfo_Value
  for i=0,r.GetNumRegionsOrMarkers(0)-1 do
    local m=r.GetRegionOrMarker(0,i,"")
    if m and info(0,m,"B_UISEL")==1 then
      list[#list+1]=m
    end
  end
  return list
end
-- Compare identities as well as counts when switching between selections.
local autoDest, last, refreshAt, markerCount = "Tracks", nil, 0, 0
local function changed(a,b)
  if #a~=#b then return true end
  for i,v in ipairs(a) do if b[i]~=v then return true end end
  return false
end
local function updateAuto(force)
  local now=r.time_precise()
  if not force and now<refreshAt then return end
  refreshAt=now+0.1
  local t,i,m={},{},markers()
  markerCount=#m
  for k=0,r.CountSelectedTracks(0)-1 do t[k+1]=r.GetSelectedTrack(0,k) end
  for k=0,r.CountSelectedMediaItems(0)-1 do i[k+1]=r.GetSelectedMediaItem(0,k) end
  local ctx=r.GetCursorContext2(true)
  local project=r.EnumProjects(-1,"")
  local fallback=(#i>0 and (ctx~=0 or #t==0)) and "Items" or "Tracks"
  if #t==0 and #i==0 and #m>0 then fallback="M/R" end
  if not last or last.project~=project then
    autoDest=fallback
  elseif #m>0 and changed(m,last.m) then
    autoDest="M/R"
  elseif #i>0 and (changed(i,last.i) or (ctx==1 and ctx~=last.ctx)) then
    autoDest="Items"
  elseif #t>0 and (changed(t,last.t) or (ctx==0 and ctx~=last.ctx)) then
    autoDest="Tracks"
  elseif (autoDest=="M/R" and #m==0) or (autoDest=="Items" and #i==0)
      or (autoDest=="Tracks" and #t==0) then
    autoDest=fallback
  end
  last={project=project,t=t,i=i,m=m,ctx=ctx}
end
local function target(cap)
  if cap&12==12 then return "M/R" end
  if cap&8~=0 then return "Tracks" end
  if cap&4~=0 then return "Items" end
  if mode~="Auto" then return mode end
  return autoDest
end
local function finish(cap)
  done=(cap&12==0 and closeAfter) or (cap&12~=0 and closeModified)
  message=""
end
local function commitItems(job,repaint)
  if job.project~=r.EnumProjects(-1,"") then message="Project changed. Try again." return end
  for _,row in ipairs(job.rows) do
    if not r.ValidatePtr2(0,row.item,"MediaItem*") or r.GetActiveTake(row.item)~=row.take
       or (row.take and r.GetMediaItemTakeInfo_Value(row.take,"I_CUSTOMCOLOR")~=row.custom) then
      message="Takes changed. Try again." return
    end
  end
  r.Undo_BeginBlock2(0)
  for _,row in ipairs(job.rows) do
    r.SetMediaItemInfo_Value(row.item,"I_CUSTOMCOLOR",job.value)
    if repaint and row.conflict then
      r.SetMediaItemTakeInfo_Value(row.take,"I_CUSTOMCOLOR",job.value)
    end
    r.UpdateItemInProject(row.item)
  end
  r.UpdateArrange()
  r.Undo_EndBlock2(0,"ct_painter: "..(job.value==0 and "Reset" or "Color").." items",-1)
  finish(job.cap)
end
local function items(value,cap)
  local job={rows={},value=value,cap=cap,project=r.EnumProjects(-1,""),count=0}
  for i=0,r.CountSelectedMediaItems(0)-1 do
    local item=r.GetSelectedMediaItem(0,i)
    local take=r.GetActiveTake(item)
    local custom=take and r.GetMediaItemTakeInfo_Value(take,"I_CUSTOMCOLOR") or 0
    local conflict=(custom & 0x1000000)~=0 and custom~=value and
      r.GetDisplayedMediaItemColor2(item,take)==custom
    if conflict then job.count=job.count+1 end
    table.insert(job.rows,{item=item,take=take,custom=custom,conflict=conflict})
  end
  if job.count>0 and policy=="ask" then pending=job
  else commitItems(job,policy=="paint") end
end
local function apply(c,cap)
  local dest=target(cap)
  local list=dest=="M/R" and markers()
  local count=list and #list or dest=="Tracks" and r.CountSelectedTracks(0) or r.CountSelectedMediaItems(0)
  if count==0 then message="No matching selection" return end
  local value=c and native(c) or 0
  if dest=="Items" then items(value,cap) return end
  r.Undo_BeginBlock2(0)
  if dest=="Tracks" then
    local depth={}
    for i=0,r.CountTracks(0)-1 do
      local tr=r.GetTrack(0,i)
      local d
      if r.IsTrackSelected(tr) then d=0
      elseif children then
        local parent=r.GetParentTrack(tr)
        if parent and depth[parent] then d=depth[parent]+1 end
      end
      if d then
        depth[tr]=d
        local value=c and native(tint(c,math.min(.45,d*.12))) or 0
        r.SetMediaTrackInfo_Value(tr,"I_CUSTOMCOLOR",value)
      end
    end
    r.TrackList_AdjustWindows(false)
  else
    for _,m in ipairs(list) do r.SetRegionOrMarkerInfo_Value(0,m,"I_CUSTOMCOLOR",value) end
    r.UpdateTimeline()
  end
  r.UpdateArrange()
  r.Undo_EndBlock2(0,"ct_painter: "..(c and "Color " or "Reset ")..dest,-1)
  finish(cap)
end
local mx,my=r.GetMousePosition()
local W,H=560,272
local function open()
  local w,h=math.floor(W*scale),math.floor(H*scale)
  local l,t,rr,b=r.my_getViewport(0,0,0,0,mx,my,mx+1,my+1,true)
  local x,y=mx-w/2,my-h/2
  if l and rr>l then x=math.max(l,math.min(rr-w,x)) end
  if t and b>t then y=math.max(t+32,math.min(b-h-32,y)) end
  g.ext_retina=1
  g.init("ct_painter",w,h,0,math.floor(x),math.floor(y))
end
local function help()
  r.MB("Click     Apply (auto-close is optional)\nShift + click     Tracks only\n"..cmd.." + click     Items only\nShift + "..cmd.." + click     Markers and regions\nAlt / Option + click     Toggle favorite (up to 18)\nRight-click     Edit swatch with system picker\nReset     Clear target color\nEsc     Cancel\nF1     Show help\n\nAuto follows the latest selection of tracks, items, or markers and regions.\nPreferences controls plain and modified click closing separately.\nTake conflicts: Enter = Yes, Esc = No. Only active takes are affected.\nPreferences: auto-close and take conflict policy.\nFavorites are marked in the grid. The last favorite in each column appears above it. Edits are saved automatically.\nChildren includes all folder descendants, also on Reset. Selected tracks always get the exact color.","ct_painter 1.1  |  Controls",0)
end
local function menu()
  g.x,g.y=g.mouse_x,g.mouse_y
  local entries={"Save as..."}
  local ids={}
  for i=1,20 do
    local name=read("name"..i)
    if name~="" then entries[#entries+1]="Load  "..name ids[#entries]=i end
  end
  entries[#entries+1]="Restore factory colors"
  local choice=g.showmenu(table.concat(entries,"|"))
  if choice==1 then
    local ok,name=r.GetUserInputs("Save palette",1,"Name","")
    if not ok then return end
    name=name:gsub("[|<>#!,\r\n]",""):match("^%s*(.-)%s*$")
    if not ok or name=="" then return end
    local slot
    for i=1,20 do
      local old=read("name"..i)
      if old==name then
        if r.MB("Replace "..name.."?","ct_painter",4)~=6 then return end
        slot=i break
      elseif old=="" and not slot then slot=i end
    end
    if not slot then message="20 presets full. Reuse a name." return end
    persist("preset"..slot) save("name"..slot,name) message="Saved"
  elseif ids[choice] then restore("preset"..ids[choice]) persist("current") message="Loaded"
  elseif choice==#entries and r.MB("Reset colors and favorites? Saved presets are kept.","ct_painter",4)==6 then
    factory() persist("current")
  end
end
local function edit(i,cap)
  if cap&2~=0 then
    local ok,col=r.GR_SelectColor(0)
    if ok==0 or not ok then return end
    local x,y,z=r.ColorFromNative(col)
    colors[i]=x<<16|y<<8|z
  elseif cap&16~=0 then
    for j,k in ipairs(favs) do
      if i==k then table.remove(favs,j) persist("current") return end
    end
    if #favs==18 then message="Favorites full" return end
    favs[#favs+1]=i
  else apply(colors[i],cap) return end
  persist("current")
end
local previous=0


local function loop()
  local key=g.getchar()
  if key<0 or (key==27 and not pending) then g.quit() return end
  if key==26161 then help() end
  local s=math.min(g.w/W,g.h/H)
  if s<=0 then r.defer(loop) return end
  local cap=g.mouse_cap
  local click=cap&3~=0 and previous==0
  updateAuto(click)
  previous=cap&3
  local x,y=g.mouse_x/s,g.mouse_y/s
  local function inside(a,b,w,h) return x>=a and y>=b and x<a+w and y<b+h end
  local function box(a,b,w,h,c,fill)
    local u,v,q=rgb(c)
    g.set(u/255,v/255,q/255,1)
    g.rect(a*s,b*s,w*s,h*s,fill~=false)
  end
  local function label(a,b,str,active)
    if active then g.set(.51,.89,.8,1) else g.set(.86,.87,.88,1) end
    g.x,g.y=a*s,b*s-g.texth/2
    g.drawstr(str)
  end
  g.setfont(1,mac and "Helvetica" or "Arial",math.floor(14*s))
  box(0,0,g.w/s,g.h/s,0x212324)
  local function button(a,w,str,on)
    local over=inside(a,4,w,26)
    if over or on then box(a,4,w,26,over and 0x404547 or 0x303738) end
    label(a+(w-g.measurestr(str)/s)/2,17,str,on)
    return over and click and cap&1~=0
  end
  if pending then
    local job=pending
    box(25,27,510,218,0x303437)
    label(51,60,"Take color conflict  /  "..job.count.." active take(s)",true)
    label(51,97,"These takes have custom colors that override item colors.")
    label(51,122,job.value==0 and "Reset their colors too?" or "Recolor these takes too?")
    label(51,150,"No keeps their colors. Items are updated either way.")
    local answer
    local function option(a,str,yes)
      local hot=inside(a,181,210,41)
      box(a,181,210,41,hot and 0x526663 or yes and 0x345650 or 0x202426)
      label(a+18,201,str,hot)
      if hot and click and cap&1~=0 then answer=yes end
    end
    option(51,"Yes   /   Enter",true)
    option(294,"No   /   Esc",false)
    if key==13 or key==10 then answer=true elseif key==27 then answer=false end
    if answer~=nil then
      pending=nil
      commitItems(job,answer)
      if done then g.quit() return end
    end
    g.update() r.defer(loop) return
  end
  if button(5,40,"Auto",mode=="Auto") then mode="Auto" end
  if button(46,50,"Tracks",mode=="Tracks") then mode="Tracks" end
  if button(97,45,"Items",mode=="Items") then mode="Items" end
  if button(143,126,"Markers / Regions",mode=="M/R") then mode="M/R" end
  if button(270,68,"Children",children) then children=not children save("children",children) end
  box(358,9,1,16,0x484B4D)
  if button(378,58,"Presets") then menu() end
  if button(437,52,math.floor(scale*100+.5).."%") then
    g.x,g.y=g.mouse_x,g.mouse_y
    local n=g.showmenu("80%|100%|125%|150%|175%|200%")
    if n>0 then
      scale=({.8,1,1.25,1.5,1.75,2})[n] save("scale",scale)
      g.quit() open() r.defer(loop) return
    end
  end
  if button(490,60,"Reset") then apply(nil,cap) end
  local top,marked={},{}
  for j=1,18 do top[j]=36+j end
  for _,i in ipairs(favs) do top[(i-1)%18+1]=i marked[i]=true end
  local hover
  local function swatch(i,a,b,star)
    box(a,b,27,27,colors[i])
    if star then box(a+3,b+3,6,6,0x222222) box(a+4,b+4,4,4,0xffffff) end
    if inside(a,b,27,27) then
      hover=i
      box(a-1,b-1,29,29,0xffffff,false)
      if click then message="" edit(i,cap) end
    end
  end
  for j=1,18 do swatch(top[j],10+(j-1)*30,39,marked[top[j]]) end
  for i=1,90 do swatch(i,10+(i-1)%18*30,82+((i-1)//18)*30,marked[i]) end
  local dest=target(cap)
  local n=dest=="M/R" and markerCount or dest=="Items" and r.CountSelectedMediaItems(0) or r.CountSelectedTracks(0)
  label(10,250,dest.."  "..n,true)
  if hover then
    box(110,241,18,18,colors[hover])
    label(138,250,("%s  #%06X"):format(names[(hover-1)%18+1],colors[hover]))
  end
  if message~="" then label(276,250,message) else label(306,250,"F1 Help") end
  local over=inside(446,235,106,30)
  if over then box(446,235,106,30,0x404547) end
  label(457,250,"Preferences",over)
  if over and click and cap&1~=0 then
    g.x,g.y=g.mouse_x,g.mouse_y
    local function tick(v) return v and "!" or "" end
    local choice=g.showmenu(tick(closeAfter).."Close after plain click|"..tick(closeModified).."Close after modified click||"..tick(policy=="ask").."Take conflicts: Ask every time|"..tick(policy=="paint").."Take conflicts: Always recolor|"..tick(policy=="keep").."Take conflicts: Always keep")
    if choice==1 then closeAfter=not closeAfter save("closeAfter",closeAfter)
    elseif choice==2 then closeModified=not closeModified save("closeModified",closeModified)
    elseif choice>=3 and choice<=5 then policy=({"ask","paint","keep"})[choice-2] save("takeRule",policy) end
  end
  if done then g.quit() return end
  g.update()
  r.defer(loop)
end
updateAuto(true) -- Capture the project context before gfx takes focus.
open()
loop()
