-- @description ct_chitter - channel analysis, split and join
-- @version 1.0
-- @author crunchtone99
local r=reaper
local title="ct_chitter v1.0"
if not r.ImGui_GetBuiltinPath then return r.MB("ReaImGui 0.9+ required.",title,0) end
local I=dofile(r.ImGui_GetBuiltinPath().."/imgui.lua")("0.9")
local ctx=I.CreateContext(title)
local P=r.EnumProjects(-1)
local gi,si=r.GetMediaItemInfo_Value,r.SetMediaItemInfo_Value
local gt,st=r.GetMediaItemTakeInfo_Value,r.SetMediaItemTakeInfo_Value
local tr,settr=r.GetMediaTrackInfo_Value,r.SetMediaTrackInfo_Value
local function check(x,msg) if not x then error(msg,0) end return x end
local function stem(path) return path:match("([^/\\]+)%.[^%.]+$") or "Audio" end
local roles={{"M"},{"L","R"},{"L","R","C"},{"L","R","Ls","Rs"},{"L","R","C","Ls","Rs"},{"L","R","C","LFE","Ls","Rs"}}
local films={[3]={"L","C","R"},[5]={"L","C","R","Ls","Rs"},[6]={"L","C","R","Ls","Rs","LFE"}}
local masks={4,3,7,0x603,0x607,0x60f}
local layouts={"Mono","Stereo","LCR","Quad","5.0","5.1"}
local function role(name,order)
  name=name:lower()
  for _,v in ipairs(order) do if name:match("[._%-]"..v:lower().."$") or name==v:lower() then return v end end
  for _,prefix in ipairs({"channel","ch"}) do
    local digits=name:match("[._%-%s]"..prefix.."[-_]?([0-9]+)$") or name:match("^"..prefix.."[-_]?([0-9]+)$")
    if digits then return order[tonumber(digits)] end
  end
end
-- RIFF PCM/IEEE float. Work with original sample bytes throughout.
local suffix=string.char(0,0,16,0,128,0,0,170,0,56,155,113)
local function wave(f)
  local function read(n) local s=f:read(n); check(s and #s==n,"Truncated WAV"); return s end
  local h=read(12)
  check(h:sub(1,4)=="RIFF" and h:sub(9)=="WAVE","Requires a RIFF WAV source (PCM or float).")
  local w={}
  while not (w.start and w.rate) do
    local id,n=string.unpack("<c4I4",read(8))
    local at=f:seek()
    if id=="fmt " then
      local fmt=read(math.min(n,40))
      w.tag,w.ch,w.rate,_,w.align,w.bits=string.unpack("<I2I2I4I4I2I2",fmt)
      if w.tag==65534 then
        check(#fmt>=40 and fmt:sub(29,40)==suffix,"Unsupported WAV subtype.")
        w.valid=string.unpack("<I2",fmt,19)
        w.tag=string.unpack("<I4",fmt,25)
      end
    elseif id=="data" then w.start,w.bytes=at,n end
    assert(f:seek("set",at+n+n%2))
  end
  w.width=w.bits//8
  check((w.tag==1 and (w.bits==8 or w.bits==16 or w.bits==24 or w.bits==32) or w.tag==3 and (w.bits==32 or w.bits==64))
     and w.align==w.ch*w.width and w.rate>0 and w.bytes%w.align==0,"Unsupported WAV encoding.")
  check(f:seek("end")>=w.start+w.bytes,"Incomplete source WAV.")
  w.frames=w.bytes//w.align
  return w
end
local function header(w,ch,frames,mask)
  local bytes=frames*ch*w.width
  local fmt=string.pack("<I2I2I4I4I2I2I2I2I4I4",65534,ch,w.rate,w.rate*ch*w.width,ch*w.width,w.bits,22,w.valid or w.bits,mask,w.tag)..suffix
  local fact=w.tag==3 and ("fact"..string.pack("<I4I4",4,frames)) or ""
  local riff=20+#fmt+#fact+bytes+bytes%2
  check(riff<=0xffffffff,"Output exceeds RIFF's 4 GiB limit.")
  return "RIFF"..string.pack("<I4",riff).."WAVEfmt "..string.pack("<I4",#fmt)..fmt..fact.."data"..string.pack("<I4",bytes),bytes%2
end
local function readFrames(x,start,n)
  assert(x.f:seek("set",x.w.start+start*x.w.align))
  local s=x.f:read(n*x.w.align)
  check(s and #s==n*x.w.align,"Could not read all samples.")
  return s
end
local mode,place="Analyze","Takes"
local keep=r.GetExtState("ct_chitter","keep")=="1"
local ins,outs="Standard","Standard"
local map,sel,signature={},{},""
local equal,side,status,output=nil,1,"","Joined"
local job,files,paths,projectEdit
local function closeFiles()
  for _,f in ipairs(files or {}) do if io.type(f)=="file" then f:close() end end
end
local function cleanup()
  closeFiles()
  if not projectEdit then for _,path in ipairs(paths or {}) do os.remove(path) end end
  files,paths,job=nil,nil,nil
end
r.atexit(cleanup)
local function open(path,mode)
  local f=assert(io.open(path,mode)); files[#files+1]=f; return f
end
local function selection()
  local a,ids={},{}
  for i=0,r.CountSelectedMediaItems(P)-1 do
    local it=r.GetSelectedMediaItem(P,i); local tk=r.GetActiveTake(it)
    if tk then
      local src=r.GetMediaItemTake_Source(tk)
      local path=r.GetMediaSourceFileName(src)
      a[#a+1]={it=it,tk=tk,src=src,path=path,name=r.GetTakeName(tk),track=r.GetMediaItemTrack(it)}
      ids[#ids+1]=tostring(it)..tostring(tk)..path..a[#a].name
    end
  end
  return a,table.concat(ids,"|")
end
-- Find the longest shared run of complete filename words, preserving the
-- first file's spelling and separators. Channel suffixes are not titles.
local function suggestName(items)
  local first=stem(items[1].path)
  local titles={}
  for i,item in ipairs(items) do
    local name=stem(item.path)
    local lower=name:lower()
    local cut=lower:find("[._%s%-]+channel[-_]?%d+$") or lower:find("[._%s%-]+ch[-_]?%d+$")
    if not cut then
      for _,role in ipairs(roles[6]) do
        cut=lower:find("[._%s%-]+"..role:lower().."$")
        if cut then break end
      end
    end
    if cut then name=name:sub(1,cut-1)
    elseif role(lower,roles[6]) then name="" end
    titles[i]=name
  end
  local words,ends,starts={},{},{}
  for a,word,b in titles[1]:gmatch("()([^._%s%-]+)()") do
    words[#words+1]=word:lower();starts[#words]=a;ends[#words]=b-1
  end
  local normalized={}
  for i,name in ipairs(titles) do
    normalized[i]=" "..name:lower():gsub("[._%s%-]+"," ").." "
  end
  for count=#words,1,-1 do
    for a=1,#words-count+1 do
      local b=a+count-1
      local phrase=" "..table.concat(words," ",a,b).." "
      local shared=true
      for _,name in ipairs(normalized) do
        if not name:find(phrase,1,true) then shared=false break end
      end
      if shared then return titles[1]:sub(starts[a],ends[b]) end
    end
  end
  return first
end
local function automap()
  local n=#sel; map={}
  if not roles[n] then return end
  local order=(ins=="Film" and films[n]) or roles[n]
  local used={}
  for i,x in ipairs(sel) do
    local key=role(x.name:gsub("%.[Ww][Aa][Vv]$",""),order) or role(stem(x.path),order)
    if key then
      if used[key] then map[used[key]]=nil else map[i]=key end
      used[key]=i
    end
  end
end
local function splitBytes(data,w,ch)
  local a={}
  for pos=(ch-1)*w.width+1,#data,w.align do a[#a+1]=data:sub(pos,pos+w.width-1) end
  return table.concat(a)
end
local function itemName(tk,name) r.GetSetMediaItemTakeInfo_String(tk,"P_NAME",name,true) end
local function attach(it,path)
  local src=check(r.PCM_Source_CreateFromFile(path),"REAPER could not open the new WAV.")
  local tk=assert(r.AddTakeToMediaItem(it))
  assert(r.SetMediaItemTake_Source(tk,src))
  itemName(tk,stem(path)); r.SetActiveTake(tk)
  return tk
end
local function itemCopy(x,track)
  local ok,chunk=r.GetItemStateChunk(x.it,"",false);check(ok,"Cannot copy item state.")
  chunk=chunk:gsub("([\r\n]%s*I?GUID%s+){[^}]+}",function(p) return p..r.genGuid() end)
  local it=assert(r.AddMediaItemToTrack(track))
  assert(r.SetItemStateChunk(it,chunk,false));return it
end
local function setMono(it,x,path,save)
  local old=r.GetActiveTake(it)
  local tk
  if save then
    itemName(old,x.name.."_src")
    tk=attach(it,path)
    for _,k in ipairs({"D_STARTOFFS","D_PLAYRATE","D_PITCH","B_PPITCH","D_VOL","D_PAN"}) do st(tk,k,gt(old,k)) end
  else
    tk=old
    local source=check(r.PCM_Source_CreateFromFile(path),"Cannot open output.")
    local previous=r.GetMediaItemTake_Source(tk)
    assert(r.SetMediaItemTake_Source(tk,source));r.PCM_Source_Destroy(previous)
    itemName(tk,stem(path))
  end
  st(tk,"I_CHANMODE",0)
end
local function itemLane(track,it)
  if tr(track,"I_FREEMODE")~=2 then return 0 end
  return math.max(0,gi(it,"I_FIXEDLANE"))
end
local function occupiedLanes(track,start,finish,ignore)
  local occupied={}
  for i=0,r.CountTrackMediaItems(track)-1 do
    local it=r.GetTrackMediaItem(track,i)
    local pos=gi(it,"D_POSITION")
    if not ignore[it] and pos<finish and pos+gi(it,"D_LENGTH")>start then
      occupied[itemLane(track,it)]=true
    end
  end
  return occupied
end
local function revealLanes(track)
  if tr(track,"I_FREEMODE")~=2 then
    check(settr(track,"I_FREEMODE",2),"Cannot enable fixed lanes.")
    r.UpdateTimeline()
  end
  settr(track,"C_LANESCOLLAPSED",0)
end
local function outputLanes(x,count,preserve)
  local start=gi(x.it,"D_POSITION")
  local occupied=occupiedLanes(x.track,start,start+gi(x.it,"D_LENGTH"),{[x.it]=true})
  local first=itemLane(x.track,x.it)+(preserve and 1 or 0)
  local lane=first
  while lane<first+count do
    if occupied[lane] then first=lane+1 end
    lane=lane+1
  end
  revealLanes(x.track)
  if first+count>tr(x.track,"I_NUMFIXEDLANES") then
    check(settr(x.track,"I_NUMFIXEDLANES",first+count),"Cannot add output lanes.")
  end
  local lanes={}
  for ch=1,count do lanes[ch]=first+ch-1 end
  return lanes
end
local function placeSplit(x,result)
  local track=x.track
  local channels=#result
  local preserve=keep and mode=="Split"
  if place=="Takes" or channels==1 then
    local offset,rate=gt(x.tk,"D_STARTOFFS"),gt(x.tk,"D_PLAYRATE")
    local props={}
    for _,k in ipairs({"D_VOL","D_PAN","D_PITCH","B_PPITCH"}) do props[k]=gt(x.tk,k) end
    local it=x.it
    if preserve then
      local lanes=outputLanes(x,1,true)
      it=itemCopy(x,track)
      assert(si(it,"I_FIXEDLANE",lanes[1]))
    elseif mode=="Split" then
      local start=gi(it,"D_POSITION")
      local occupied=occupiedLanes(track,start,start+gi(it,"D_LENGTH"),{[it]=true})
      if occupied[itemLane(track,it)] then
        local lanes=outputLanes(x,1,false)
        assert(si(it,"I_FIXEDLANE",lanes[1]))
      end
    end
    setMono(it,x,result[1],keep and not preserve)
    local first=r.GetActiveTake(it)
    for ch=2,channels do
      local tk=attach(it,result[ch]); st(tk,"D_STARTOFFS",offset); st(tk,"D_PLAYRATE",rate)
      for k,v in pairs(props) do st(tk,k,v) end
    end
    si(it,"B_ALLTAKESPLAY",0); r.SetActiveTake(first)
  elseif place=="Fixed lanes" then
    local lanes=outputLanes(x,channels,preserve)
    for ch=channels,1,-1 do
      local it=(ch==1 and not preserve) and x.it or itemCopy(x,track)
      setMono(it,x,result[ch],false)
      assert(si(it,"I_FIXEDLANE",lanes[ch]))
    end
  else
    check(tr(track,"I_FOLDERDEPTH")==0,"Tracks below requires a track outside a folder boundary.")
    for ch=channels,1,-1 do
      r.SetOnlyTrackSelected(track)
      r.Main_OnCommand(40062,0)
      local copy=r.GetTrack(P,tr(track,"IP_TRACKNUMBER"))
      check(copy and copy~=track and r.IsTrackSelected(copy),"Track duplication failed.")
      for j=r.CountTrackMediaItems(copy)-1,0,-1 do assert(r.DeleteTrackMediaItem(copy,r.GetTrackMediaItem(copy,j))) end
      local it=itemCopy(x,copy);setMono(it,x,result[ch],false)
      r.GetSetMediaTrackInfo_String(copy,"P_NAME",stem(result[ch]),true)
    end
    if not preserve then assert(r.DeleteTrackMediaItem(track,x.it)) end
  end
  if preserve then
    si(x.it,"B_MUTE",1)
    if x.name:sub(-4)~="_src" then itemName(x.tk,x.name.."_src") end
  end
end
local function joinName(base,n,order)
  local code=({"","20","30","40","50","51"})[n]
  if n>=5 then code=code..(order=="Film" and "-film" or "-standard") end
  return base..code
end
local function start()
  local joining=mode=="Join";local analyze=mode=="Analyze" and equal~=true
  local n=#sel
  check((joining and n>=2 and n<=6) or (not joining and n==1),"Select one source, or 2–6 mono items for Join.")
  local current=signature
  local revision=r.GetProjectStateChangeCount(P)
  files,paths,projectEdit={},{},false
  job=coroutine.create(function()
    for _,x in ipairs(sel) do
      check(not r.TakeIsMIDI(x.tk) and not r.GetMediaSourceParent(x.src),"Select a file-backed WAV take without reverse or section processing.")
      x.f=open(x.path,"rb");x.w=wave(x.f)
      check(gi(x.it,"C_LOCK")==0,"Unlock the selected item.")
      check((not joining or x.w.ch==1) and x.w.ch<=6,"Join requires mono WAVs; maximum layout is 5.1.")
      x.pos,x.len=gi(x.it,"D_POSITION"),gi(x.it,"D_LENGTH")
      x.offset=gt(x.tk,"D_STARTOFFS")
      check(gt(x.tk,"I_CHANMODE")==0 and r.GetTakeNumStretchMarkers(x.tk)==0,"Use normal channel mode and takes without stretch markers.")
      check(r.TakeFX_GetCount(x.tk)==0 and r.CountTakeEnvelopes(x.tk)==0,"Render take FX/envelopes before conversion.")
    end
    local x=sel[1];local w=x.w
    if mode=="Split" and place=="Tracks below" then check(tr(x.track,"I_FOLDERDEPTH")==0,"Choose Takes or Fixed lanes for a folder boundary track.") end
    if mode=="Analyze" then check(w.ch==2,"Analyze requires a stereo WAV.") end
    if not joining then check(w.ch>=2,"Split requires a multichannel WAV.") end
    local out,handles,pads={},{},{}
    local function create(name,ch,frames,mask)
      local dir=r.GetProjectPathEx(P).."/ct_chitter"
      r.RecursiveCreateDirectory(dir,0)
      local base=dir.."/"..name;local path=base..".wav";local i=1
      while r.file_exists(path) do i=i+1;path=base.."_"..i..".wav" end
      local h,pad=header(w,ch,frames,mask)
      local f=open(path,"wb");paths[#paths+1]=path;assert(f:write(h))
      out[#out+1]=path;handles[#handles+1]=f;pads[#pads+1]=pad
    end
    local origin,ending=x.pos,x.pos+x.len
    local newLane=false
    local destinationLane=itemLane(x.track,x.it)
    local sorted={}
    if joining then
      check(output~="" and output~="." and output~=".." and not output:find("[/\\:%c]"),"Enter a valid output filename.")
      local order=(outs=="Film" and films[n]) or roles[n]
      for i,v in ipairs(sel) do
        check(map[i] and not sorted[map[i]],"Assign each channel exactly once.")
        sorted[map[i]]=v
        check(v.w.rate==w.rate and v.w.tag==w.tag and v.w.bits==w.bits and (v.w.valid or v.w.bits)==(w.valid or w.bits),"Match source sample rates and sample formats before Join.")
        check(gt(v.tk,"D_PLAYRATE")==1 and gt(v.tk,"D_PITCH")==0,"Render pitch or rate changes before Join.")
        origin=math.min(origin,v.pos);ending=math.max(ending,v.pos+v.len)
      end
      local function frame(t) return math.floor(t*w.rate+.5) end
      for _,v in ipairs(sel) do
        v.first=frame(v.pos-origin);v.last=frame(v.pos+v.len-origin);v.skip=frame(v.offset)
        check(v.skip>=0 and v.skip+v.last-v.first<=v.w.frames,"Join needs a continuous source range inside each file.")
      end
      if not keep then
        local ignore={}
        for _,v in ipairs(sel) do ignore[v.it]=true end
        -- Ignore floating-point noise at abutting edges (one nanosecond).
        local occupied=occupiedLanes(x.track,origin+1e-9,ending-1e-9,ignore)
        if occupied[destinationLane] then
          local answer=r.MB("The joined item would overlap an existing item. Create it on a new fixed lane?","ct_chitter - Join",1)
          if answer~=1 then status="Join canceled.";return end
          newLane=true
        end
      end
      local total=frame(ending-origin)
      create(joinName(output,n,outs),n,total,outs=="Film" and films[n] and 0 or masks[n])
      for k=0,total-1,2048 do
        local size=math.min(2048,total-k);local channels={}
        local blank=string.rep(w.bits==8 and string.char(128) or string.char(0),w.width)
        for j,key in ipairs(order) do
          local v=sorted[key];local a,b=math.max(k,v.first),math.min(k+size,v.last)
          if a>=b then channels[j]=blank:rep(size)
          else channels[j]=blank:rep(a-k)..readFrames(v,v.skip+a-v.first,b-a)..blank:rep(k+size-b) end
        end
        local block={}
        for i=1,size*w.width,w.width do for j=1,n do block[#block+1]=channels[j]:sub(i,i+w.width-1) end end
        assert(handles[1]:write(table.concat(block)));status=("Joining… %d%%"):format(100*(k+size)//total);coroutine.yield()
      end
    else
      local count=mode=="Analyze" and 1 or w.ch
      if not analyze then
        for j=1,count do
          local ch=count==1 and side or j
          create(stem(x.path)..(w.ch==2 and (ch==1 and ".L" or ".R") or ".channel"..ch),1,w.frames,4)
        end
      end
      for k=0,w.frames-1,8192 do
        local size=math.min(8192,w.frames-k);local block=readFrames(x,k,size)
        if analyze then
          local l,rr=splitBytes(block,w,1),splitBytes(block,w,2)
          if l~=rr then
            local identical=true
            if w.tag==3 then
              local fmt=w.bits==32 and "<f" or "<d"
              for i=1,#l,w.width do if string.unpack(fmt,l,i)~=string.unpack(fmt,rr,i) then identical=false break end end
            else identical=false end
            if not identical then equal=false;status="L/R differ.";return end
          end
        else
          for j,f in ipairs(handles) do assert(f:write(splitBytes(block,w,count==1 and side or j))) end
        end
        status=("Reading… %d%%"):format((k+size)*100//w.frames);coroutine.yield()
      end
      if analyze then equal=true;status="L/R identical across the full source.";return end
    end
    for i,f in ipairs(handles) do if pads[i]==1 then assert(f:write(string.char(0))) end;assert(f:close()) end
    closeFiles()
    local _,key=selection()
    check(key==current and revision==r.GetProjectStateChangeCount(P),"Project changed. Run again.")
    r.Undo_BeginBlock2(P);projectEdit=true
    local ok,err=pcall(function()
      if joining then
        local dest=x.track
        if keep then
          local top=r.CountTracks(P)
          for _,v in ipairs(sel) do top=math.min(top,tr(v.track,"IP_TRACKNUMBER")-1) end
          r.InsertTrackAtIndex(top,false)
          dest=check(r.GetTrack(P,top),"Cannot create output track.")
          check(dest~=x.track and tr(dest,"IP_TRACKNUMBER")<tr(x.track,"IP_TRACKNUMBER"),"Output track insertion failed.")
          r.GetSetMediaTrackInfo_String(dest,"P_NAME",stem(out[1]),true)
        elseif newLane then
          revealLanes(dest)
          destinationLane=math.max(1,tr(dest,"I_NUMFIXEDLANES"))
          check(settr(dest,"I_NUMFIXEDLANES",destinationLane+1),"Cannot add a new lane.")
        end
        local it=assert(r.AddMediaItemToTrack(dest));si(it,"D_POSITION",origin);si(it,"D_LENGTH",ending-origin)
        if not keep and tr(dest,"I_FREEMODE")==2 then assert(si(it,"I_FIXEDLANE",destinationLane)) end
        attach(it,out[1])
        if n>tr(dest,"I_NCHAN") then settr(dest,"I_NCHAN",n+n%2) end
        for _,v in ipairs(sel) do
          if keep then si(v.it,"B_MUTE",1)
          else assert(r.DeleteTrackMediaItem(v.track,v.it)) end
        end
        r.SetMediaItemSelected(it,true)
      else placeSplit(x,out) end
    end)
    local undo="ct_chitter: "..mode
    r.Undo_EndBlock2(P,undo,-1)
    if not ok then
      if r.Undo_CanUndo2(P)==undo then r.Undo_DoUndo2(P) end
      error(err,0)
    end
    r.TrackList_AdjustWindows(false)
    r.Main_OnCommandEx(40047,0,P) -- Peaks: Build any missing peaks
    r.UpdateArrange()
    status="Created "..#out.." WAV file(s) in ct_chitter.";equal=nil
  end)
end
local function combo(label,value,list)
  if I.BeginCombo(ctx,label,value or "Unassigned") then
    for _,v in ipairs(list) do if I.Selectable(ctx,v,value==v) then value=v end end
    I.EndCombo(ctx)
  end
  return value
end
local function loop()
  if r.EnumProjects(-1)~=P then return end
  if job then
    local untilTime=r.time_precise()+.014
    repeat
      local ok,err=coroutine.resume(job)
      if not ok then status=tostring(err);cleanup();break end
      if coroutine.status(job)=="dead" then cleanup();break end
    until r.time_precise()>=untilTime
  end
  local visible,opened=I.Begin(ctx,title,true,I.WindowFlags_AlwaysAutoResize)
  if visible then
    if job then
      if I.Button(ctx,"Cancel") then cleanup();status="Canceled." end
    else
      local selected,key=selection()
      if key~=signature then
        sel,signature=selected,key
        equal=nil
        automap()
        if #sel>=2 then output=suggestName(sel) end
      end
      local nextMode=combo("Operation",mode,{"Analyze","Split","Join"})
      if nextMode~=mode then mode=nextMode;equal=nil;status="" end
      local n=#sel;local ready=n==1
      local label
      if mode=="Join" then
        ready=n>=2 and n<=6
        if ready then
          I.Text(ctx,layouts[n].." | Source audio (pre-FX, pre-gain)")
          if films[n] then
            local v=combo("Input order",ins,{"Standard","Film"})
            if v~=ins then ins=v;automap() end
            outs=combo("Output order",outs,{"Standard","Film"})
          end
          local order=(outs=="Film" and films[n]) or roles[n]
          I.Text(ctx,"Output: "..table.concat(order,"  "))
          local used={}
          for i,x in ipairs(sel) do
            map[i]=combo(("ch%d  %s##%d"):format(i,x.name,i),map[i],order)
            if not map[i] or used[map[i]] then ready=false else used[map[i]]=true end
          end
          local changed;changed,output=I.InputText(ctx,"Base name",output)
          I.Text(ctx,joinName(output,n,outs)..".wav")
        else I.Text(ctx,"Select 2–6 mono items.") end
        label="Join"
      else
        I.Text(ctx,n==1 and sel[1].name or "Select one multichannel item.")
        if mode=="Split" and n==1 then
          local count=r.GetMediaSourceNumChannels(sel[1].src)
          I.Text(ctx,("%d channels | %s%s.wav"):format(count,stem(sel[1].path),count==2 and ".L / .R" or ".channel1 … .channel"..count))
        end
        if mode=="Split" then place=combo("Place as",place,{"Takes","Fixed lanes","Tracks below"});label="Split"
        elseif equal then
          side=combo("Keep channel",side==1 and "Left" or "Right",{"Left","Right"})=="Left" and 1 or 2
          label="Create mono"
        else label="Compare L/R" end
      end
      if I.CollapsingHeader(ctx,"Settings") then
        local changed;changed,keep=I.Checkbox(ctx,mode=="Join" and "Keep source (mute inputs)" or "Keep source (_src)",keep)
        if changed then r.SetExtState("ct_chitter","keep",keep and "1" or "0",true) end
      end
      I.BeginDisabled(ctx,not ready)
      if I.Button(ctx,label) then local ok,err=pcall(start);if not ok then cleanup();status=tostring(err) end end
      I.EndDisabled(ctx)
    end
    if status~="" then I.TextWrapped(ctx,status) end
    I.End(ctx)
  end
  if opened then r.defer(loop) end
end
loop()
