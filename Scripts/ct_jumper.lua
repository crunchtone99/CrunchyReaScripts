-- @description ct_jumper - segmented cursor navigation
-- @version 1.4
-- @requires ReaImGui 0.9+
local r=reaper
local title="ct_jumper v0.4"
if not r.ImGui_GetBuiltinPath then return r.MB("ReaImGui 0.9+ required.",title,0) end
local I=dofile(r.ImGui_GetBuiltinPath().."/imgui.lua")("0.9")
local ctx=I.CreateContext(title)
local project=r.EnumProjects(-1)
local choices={"Follow project ruler","Time","Beats","Frames"}
local choice=choices[1]
local function ruler()
  local function matches(mode)
    for _,t in ipairs({1.234,67.891}) do
      if r.format_timestr_pos(t,"",-1)~=r.format_timestr_pos(t,"",mode) then return false end
    end
    return true
  end
  if matches(5) or not matches(4) and not matches(3) and r.format_timestr_pos(67.891,"",-1):match("^%d+$") then return "Frames" end
  if matches(1) or matches(2) then return "Beats" end
  return "Time"
end
local fmt=ruler()
local prefix,field,data,replace,query,msg="",1,{},true,"",""
local labels={Time={"HH","MM","SS","ms"},Frames={"HH","MM","SS","FF"},Beats={"Bar","Beat","Fraction"}}
local modes={[""]="Position",["+"]="Forward",["-"]="Backward",i="Item offset",s="Source time",m="Marker",r="Region"}
local function reset(p)
  prefix,field,data,replace,query,msg=p,1,{},true,"",""
  if (p=="+" or p=="-" or p=="s") and fmt~="Beats" then field=2 end
end
local function number(i)
  if data[i] and data[i]~="" then return tonumber(data[i]) end
  return fmt=="Beats" and prefix=="" and i<=2 and 1 or 0
end
local function itemInfo()
  assert(r.CountSelectedMediaItems(project)==1,"Select one media item.")
  local it=r.GetSelectedMediaItem(project,0)
  return it,r.GetMediaItemInfo_Value(it,"D_POSITION"),r.GetMediaItemInfo_Value(it,"D_LENGTH")
end
local function marker()
  local byName=query:sub(1,1)==" "
  local name=byName and query:sub(2) or query
  assert(name~="","Enter a number or name.")
  assert(byName or query:match("^%d+$"),"Enter a number, or put a space before the name.")
  local id=not byName and tonumber(query)
  local _,markers,regions=r.CountProjectMarkers(project)
  local found
  for i=0,markers+regions-1 do
    local ok,region,pos,_,label,num=r.EnumProjectMarkers3(project,i)
    if ok~=0 and region==(prefix=="r") and ((id and num==id) or (not id and label==name)) then
      assert(not found,"Duplicate name. Use the marker or region number.")
      found=pos
    end
  end
  assert(found,"Marker or region not found.")
  return found
end
local function destination()
  if prefix=="m" or prefix=="r" then return marker() end
  local it,origin,len
  if prefix=="i" or prefix=="s" then it,origin,len=itemInfo() end
  local cursor=r.GetCursorPositionEx(project)
  local sign=prefix=="-" and -1 or 1
  local a,b,c=number(1),number(2),number(3)
  local value
  if fmt=="Beats" then
    assert(prefix~="s","For source time choose Time or Frames.")
    local frac=c/1000
    if prefix=="" then
      assert(b>=1,"Beat numbering starts at 1.")
      local first=tonumber(r.format_timestr_pos(0,"",2):match("^(-?%d+)")) or 1
      local m=a-first
      local start=r.TimeMap2_beatsToTime(project,0,m)
      local _,_,beats=r.TimeMap2_timeToBeats(project,start+1e-8)
      assert(b<=beats,"Beat is outside this bar.")
      return r.TimeMap2_beatsToTime(project,b-1+frac,m)
    end
    local anchor=origin or cursor
    local beat,bar=r.TimeMap2_timeToBeats(project,anchor)
    value=r.TimeMap2_beatsToTime(project,beat+sign*(b+frac),bar+sign*a)
    if not it then return value end
    value=value-origin
  else
    assert(b<60 and c<60,"Minutes and seconds must be 0–59.")
    local d=number(4)
    if fmt=="Frames" then
      local fps=r.TimeMap_curFrameRate(project)
      assert(d<math.floor(fps+0.5),"Frame exceeds the project frame rate.")
      local tc=("%02d:%02d:%02d:%02d"):format(a,b,c,d)
      local position=r.parse_timestr_pos(tc,5)
      if prefix=="" then return position end
      value=position-r.parse_timestr_pos("00:00:00:00",5)
    else
      value=a*3600+b*60+c+d/1000
      if prefix=="" then return value-r.GetProjectTimeOffset(project,false) end
    end
    if not it then return cursor+sign*value end
  end
  if prefix=="s" then
    local take=r.GetActiveTake(it)
    assert(take and not r.TakeIsMIDI(take),"Select an audio take.")
    assert(r.GetTakeNumStretchMarkers(take)==0,"Source jump is unavailable for stretch-marked takes.")
    local source=r.GetMediaItemTake_Source(take)
    assert(not r.GetMediaSourceParent(source),"Source jump is unavailable for section or reversed sources.")
    local offset=r.GetMediaItemTakeInfo_Value(take,"D_STARTOFFS")
    local rate=r.GetMediaItemTakeInfo_Value(take,"D_PLAYRATE")
    local duration=r.GetMediaSourceLength(source)
    assert(rate>0 and value<=duration,"Time is outside the source.")
    value=value-offset
    if r.GetMediaItemInfo_Value(it,"B_LOOPSRC")~=0 and duration>0 and value<0 then value=value%duration end
    value=value/rate
  end
  assert(value>=-1e-8 and value<=len+1e-8,"Time is outside the selected item.")
  return origin+value
end
local function jump()
  local ok,t=pcall(destination)
  if not ok then msg=t:gsub("^.-:%d+: ","") return false end
  r.SetEditCurPos2(project,t,true,true)
  return true
end
local function named() return prefix=="m" or prefix=="r" end
local function input(ch)
  if named() then query=query..ch
  elseif modes[ch:lower()] and ch~="" then reset(ch:lower())
  elseif ch:match("^%d$") then
    local text=replace and "" or data[field] or ""
    local limit=fmt=="Beats" and (field==3 and 3 or 6) or (field==4 and fmt=="Time" and 3 or 2)
    if #text<limit then data[field]=text..ch end
    replace=false
  end
  msg=""
end
local function step(delta)
  if named() then
    if not query:match("^%d*$") then return end
    query=tostring(math.max(0,math.min(2147483647,(tonumber(query) or 0)+delta)))
  else
    local low,high=0,99
    if fmt=="Beats" then
      high=field==3 and 999 or 999999
      if prefix=="" and field<=2 then
        local first=tonumber(r.format_timestr_pos(0,"",2):match("^(-?%d+)")) or 1
        low=field==1 and first or 1
        if field==2 then
          local t=r.TimeMap2_beatsToTime(project,0,number(1)-first)
          local _,_,beats=r.TimeMap2_timeToBeats(project,t+1e-8)
          high=beats
        end
      end
    elseif field==2 or field==3 then high=59
    elseif field==4 then
      high=fmt=="Time" and 999 or math.floor(r.TimeMap_curFrameRate(project)+0.5)-1
    end
    data[field]=tostring(math.min(high,math.max(low,number(field)+delta)))
    replace=true
  end
  msg=""
end
local function pressed(key) return I.IsKeyPressed(ctx,key,false) end
local function loop()
  if r.EnumProjects(-1)~=project then return end
  local visible,open=I.Begin(ctx,title,true,I.WindowFlags_AlwaysAutoResize | I.WindowFlags_NoNavInputs)
  if visible then
    local menuOpen=I.BeginCombo(ctx,"Format",choice)
    if menuOpen then
      for _,option in ipairs(choices) do
        if I.Selectable(ctx,option,option==choice) and option~=choice then
          choice=option
          fmt=choice==choices[1] and ruler() or choice
          reset(prefix)
        end
      end
      I.EndCombo(ctx)
    end
    I.Text(ctx,modes[prefix].."   |   "..fmt)
    I.SameLine(ctx)
    I.TextDisabled(ctx,"Modifiers (?)")
    if I.IsItemHovered(ctx) then
      I.SetTooltip(ctx,[[+    Forward from cursor
-    Backward from cursor
i    From the selected item's left edge
s    From the source start
m    Marker by number or name: m12 or m Intro
r    Region by number or name: r3 or r Chorus]])
    end
    if named() then
      I.Text(ctx,prefix..query.."|")
    else
      for i,label in ipairs(labels[fmt]) do
        if i>1 then I.SameLine(ctx) end
        local width=(label=="ms" or label=="Fraction") and 3 or 2
        local text=("%s  %0"..width.."d"):format(label,number(i))
        if i==field then I.PushStyleColor(ctx,I.Col_Button,0x34678EFF) end
        local clicked=I.Button(ctx,text.."##"..i)
        if i==field then I.PopStyleColor(ctx) end
        if clicked then field,replace=i,true end
      end
    end
    if not menuOpen and I.IsWindowFocused(ctx) then
      local n=0
      while true do
        local ok,char=I.GetInputQueueCharacter(ctx,n)
        if not ok then break end
        if char>=32 and char<0x110000 then input(utf8.char(char)) end
        n=n+1
      end
      if not named() then
        local delta=pressed(I.Key_RightArrow) and 1 or pressed(I.Key_LeftArrow) and -1 or 0
        if delta~=0 then field=math.min(#labels[fmt],math.max(1,field+delta)) replace=true end
      end
      if I.IsKeyPressed(ctx,I.Key_UpArrow,true) then step(1)
      elseif I.IsKeyPressed(ctx,I.Key_DownArrow,true) then step(-1) end
      if pressed(I.Key_Backspace) then
        if named() and query~="" then query=query:sub(1,utf8.offset(query,-1)-1)
        elseif not named() and data[field] and data[field]~="" then data[field]=data[field]:sub(1,-2) replace=false
        else reset("") end
        msg=""
      end
      if pressed(I.Key_Enter) or pressed(I.Key_KeypadEnter) then open=not jump() end
      if pressed(I.Key_Escape) then open=false end
    end
    if msg~="" then I.Text(ctx,msg) end
    if I.SmallButton(ctx,"Jump") then open=not jump() end

    I.End(ctx)
  end
  if open then r.defer(loop) end
end
reset("")
loop()
