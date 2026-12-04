-- @description Breath Edit v0.9 — find and edit breaths using reference samples
-- @version 0.9
-- @requires ReaImGui 0.9+
local r = reaper
if not r.ImGui_GetBuiltinPath then return r.MB("ReaImGui 0.9 or later is required.", "Breath Edit v0.9", 0) end
local I = dofile(r.ImGui_GetBuiltinPath() .. "/imgui.lua")("0.9")
local ctx = I.CreateContext("Breath Edit v0.9")
local project = r.EnumProjects(-1)
local rate, size, dt = 16000, 320, 0.02
local samples, queue, index = {}, {}, 1
local item, take, job, accessor, audition, revision
local sensitivity, target = 50, 180
local shorten, inPlace, pad = "Cut & shorten", "Cut in place", "Breath PAD"
local fadeMs, prerollMs = 5, 550
local mode, ceiling = shorten, -32
local message = "Select an audio item and make a time selection around one breath."
local function pos(it) return r.GetMediaItemInfo_Value(it,"D_POSITION") end
local function length(it) return r.GetMediaItemInfo_Value(it,"D_LENGTH") end
local function release()
  if accessor then r.DestroyAudioAccessor(accessor) accessor=nil end
end
local function stop()
  if audition then
    if audition.originalGain and r.ValidatePtr2(project,audition.item,"MediaItem*")
      and r.GetMediaItemInfo_Value(audition.item,"D_VOL")==audition.writtenGain then
      r.SetMediaItemInfo_Value(audition.item,"D_VOL",audition.originalGain)
    end
    if r.GetPlayStateEx(project)&1~=0 then r.OnStopButtonEx(project) end
    r.SetEditCurPos2(project,audition.cursor,false,false)
    audition=nil
    revision=r.GetProjectStateChangeCount(project)
  end
end
r.atexit(function() release() stop() end)
local function selected()
  if r.CountSelectedMediaItems(project)~=1 then return nil end
  local it=r.GetSelectedMediaItem(project,0)
  local tk=r.GetActiveTake(it)
  if tk and not r.TakeIsMIDI(tk) then return it,tk end
end
-- Normalized short-lag correlations describe spectral shape independently of gain.
local lags={1,2,4,8,16}
local function feature(x,offset)
  local energy=0
  for i=1,size do energy=energy+x[offset+i]^2 end
  local f={db=10*math.log(math.max(energy/size,1e-12),10)}
  for k,lag in ipairs(lags) do
    local corr=0
    for i=lag+1,size do corr=corr+x[offset+i]*x[offset+i-lag] end
    f[k]=corr/math.max(energy,1e-12)
  end
  return f
end
-- Pull on the main ReaScript stack. Both capture and scan use this reader.
local function frameReader(it,tk,start,count,consume)
  accessor=r.CreateTakeAudioAccessor(tk)
  assert(accessor,"Could not open the audio take.")
  local base=r.GetAudioAccessorStartTime(accessor)+(start-pos(it))
  local block=4
  local buf=r.new_array(block*size)
  local n=0
  return function()
    if n>=count then release() return true end
    local batch=math.min(block,count-n)
    buf.clear()
    local status=r.GetAudioAccessorSamples(accessor,rate,1,base+n*dt,batch*size,buf)
    assert(status==nil or (type(status)=="number" and status>=0),
      ("Audio read failed at %.3f s (status %s)."):format(base+n*dt,tostring(status)))
    local x=buf.table(1,batch*size)
    for j=0,batch-1 do consume(feature(x,j*size)) end
    n=n+batch
    if n==count then release() return true end
    return false
  end
end
-- Compare independent reads at the same audible point without touching the project.
local function diagnose()
  local it,tk=selected()
  if not it then message="Select one audio item." return end
  local a,b=r.GetSet_LoopTimeRange2(project,false,false,0,0,false)
  if b<=a or a<pos(it)-1e-8 or b>pos(it)+length(it)+1e-8 then
    message="Select an audible breath inside the selected item." return
  end
  local src=r.GetMediaItemTake_Source(tk)
  local hz=r.GetMediaSourceSampleRate(src)
  local channels=r.GetMediaSourceNumChannels(src)
  local report={("Breath Edit v0.9 | REAPER %s | Source %g Hz, %d ch")
    :format(r.GetAppVersion(),hz,channels),
    ("Item %.3f s | Selection %.3f–%.3f s | Last status: %s"):format(pos(it),a,b,message)}
  local probeTime=(a+b)/2
  local function probe(label,track,sr,ch)
    local aa
    if track then aa=r.CreateTrackAudioAccessor(r.GetMediaItemTrack(it))
    else aa=r.CreateTakeAudioAccessor(tk) end
    if not aa then return label.." | accessor unavailable" end
    local ok,result=pcall(function()
      local first=r.GetAudioAccessorStartTime(aa)
      local t=track and probeTime or first+(probeTime-pos(it))
      local n=math.min(1280,math.max(1,math.floor((b-probeTime)*sr)))
      local buf=r.new_array(n*ch)
      local status=r.GetAudioAccessorSamples(aa,sr,ch,t,n,buf)
      local peak=0
      for _,v in ipairs(buf.table(1,n*ch)) do peak=math.max(peak,math.abs(v)) end
      return ("%s | t=%.3f | range %.3f–%.3f | status=%s | peak %.1f dBFS")
        :format(label,t,first,r.GetAudioAccessorEndTime(aa),tostring(status),
        20*math.log(math.max(peak,1e-6),10))
    end)
    r.DestroyAudioAccessor(aa)
    return ok and result or (label.." | "..tostring(result))
  end
  report[#report+1]=probe("Take / detector",false,rate,1)
  if hz>0 and channels>0 then
    report[#report+1]=probe("Take / source rate",false,math.floor(hz+.5),math.min(2,channels))
  end
  report[#report+1]=probe("Track / same time",true,rate,1)
  I.SetClipboardText(ctx,table.concat(report,"\n"))
  message="Audio diagnostics copied to clipboard."
end
local function add()
  local it,tk=selected()
  if not it then message="Select one audio item." return end
  local a,b=r.GetSet_LoopTimeRange2(project,false,false,0,0,false)
  if a<pos(it)-1e-8 or b>pos(it)+length(it)+1e-8 or b-a<0.08 or b-a>2 then
    message="Select 80–2000 ms inside the item, covering only the breath." return
  end
  local frames={}
  local offset=math.max(0,math.ceil((a-pos(it))/dt-1e-8))
  local ending=math.floor((b-pos(it))/dt+1e-8)
  local read=frameReader(it,tk,pos(it)+offset*dt,ending-offset,function(f) frames[#frames+1]=f end)
  while not read() do end
  local peak=-120
  for _,f in ipairs(frames) do peak=math.max(peak,f.db) end
  if peak < -88 then message="No usable signal in the selection. Check the take and select an audible breath." return end
  local s={0,0,0,0,0,db=0,duration=b-a,frames=frames,source=tk,offset=offset}
  local count=0
  for _,f in ipairs(frames) do
    if f.db>=peak-15 then
      count=count+1
      for k=1,#lags do s[k]=s[k]+f[k] end
      s.db=s.db+f.db
    end
  end
  for k=1,#lags do s[k]=s[k]/count end
  s.db=s.db/count
  samples[#samples+1]=s
  queue={} message="Sample added."
end
local function scan()
  item,take=selected()
  if not item or #samples==0 then message="Add a sample and select one audio item." return end
  queue={} index=1
  revision=r.GetProjectStateChangeCount(project)
  local count=math.floor(length(item)/dt)
  local origin=pos(item)
  local frames={}
  local scanPeak=-120
  local read=frameReader(item,take,origin,count,function(f)
    frames[#frames+1]=f
    scanPeak=math.max(scanPeak,f.db)
  end)
  local analysis=coroutine.create(function()
    local first,last
    local shortest,longest=2,0
    for _,s in ipairs(samples) do shortest=math.min(shortest,s.duration) longest=math.max(longest,s.duration) end
    local function finish()
      if not first then return end
      local dur=(last-first+1)*dt
      if dur>=math.max(.06,shortest*.35) and dur<=math.min(2,longest*2.5) then
        queue[#queue+1]={a=origin+(first-1)*dt,b=origin+last*dt,i=first,j=last}
      end
      first=nil
    end
    for n,f in ipairs(frames) do
      local match=false
      for _,s in ipairs(samples) do
        local d=0
        for k=1,#lags do d=d+(s[k]-f[k])^2 end
        if math.abs(s.db-f.db)<10+sensitivity*.14 and d/#lags < (.08+sensitivity*.0028)^2 then match=true break end
      end
      if match then first=first or n last=n elseif first and n-last>=3 then finish() end
      if n%2000==0 then coroutine.yield() end
    end
    finish()
    -- Compare whole windows as well as runs of matching frames. Integrated
    -- windows tolerate the changing timbre within one inhale.
    local peak=-120
    local sums={{0},{0},{0},{0},{0},{0}}
    for n,f in ipairs(frames) do
      peak=math.max(peak,f.db)
      for k=1,6 do sums[k][n+1]=sums[k][n]+(k==6 and f.db or f[k]) end
      if n%5000==0 then coroutine.yield() end
    end
    local function mean(k,i,j) return (sums[k][j+1]-sums[k][i])/(j-i+1) end
    local candidates={}
    local best=math.huge
    local selfScore
    for _,sample in ipairs(samples) do
      local m=#sample.frames
      local bins={}
      for part=1,3 do
        local lo=math.floor((part-1)*m/3)+1
        local hi=math.floor(part*m/3)
        local ref={}
        for k=1,6 do
          local sum=0
          for n=lo,hi do
            local f=sample.frames[n]
            sum=sum+(k==6 and f.db or f[k])
          end
          ref[k]=sum/(hi-lo+1)
        end
        bins[part]={lo=lo,hi=hi,ref=ref}
      end
      local runBest
      local function flush()
        if runBest then candidates[#candidates+1]=runBest runBest=nil end
      end
      for i=1,#frames-m+1 do
        local score=0
        for _,bin in ipairs(bins) do
          for k=1,6 do
            local delta=mean(k,i+bin.lo-1,i+bin.hi-1)-bin.ref[k]
            if k==6 then delta=delta/38 end
            score=score+delta*delta
          end
        end
        score=math.sqrt(score/18)
        best=math.min(best,score)
        if sample.source==take and i==sample.offset+1 then selfScore=math.min(selfScore or math.huge,score) end
        if score<=0.045+sensitivity*.00155 then
          if not runBest or score<runBest.score then runBest={i=i,j=i+m-1,score=score} end
        else flush() end
        if i%1000==0 then coroutine.yield() end
      end
      flush()
    end
    table.sort(candidates,function(x,y) return x.score<y.score end)
    local occupied={}
    for _,c in ipairs(queue) do for n=c.i,c.j do occupied[n]=true end end
    for _,c in ipairs(candidates) do
      local overlap=false
      for n=c.i,c.j do if occupied[n] then overlap=true break end end
      if not overlap then
        c.a=origin+(c.i-1)*dt c.b=origin+c.j*dt
        queue[#queue+1]=c
        for n=c.i,c.j do occupied[n]=true end
      end
    end
    table.sort(queue,function(x,y) return x.i<y.i end)
    local diagnostic=("Scan peak %.1f dBFS | Reference: %s"):format(peak,
      selfScore and (selfScore<0.015 and "verified" or ("difference %.3f"):format(selfScore)) or "outside scan")
    for _,c in ipairs(queue) do
      local peak=-120
      for k=c.i,c.j do peak=math.max(peak,frames[k].db) end
      local floor=peak-15
      local lo,hi=c.i,c.j
      while lo<hi and frames[lo].db<floor do lo=lo+1 end
      while hi>lo and frames[hi].db<floor do hi=hi-1 end
      c.trimStart=(lo-c.i)*dt
      c.trimEnd=(c.j-hi)*dt
      local l,h=c.i,c.j
      while l>1 and frames[l-1].db<floor do l=l-1 end
      while h<#frames and frames[h+1].db<floor do h=h+1 end
      c.left=origin+(l-1)*dt c.right=origin+h*dt
    end
    message=(#queue==0 and "No matches. " or ("Found %d. "):format(#queue)) .. diagnostic
  end)
  job=function()
    if read then
      local deadline=r.time_precise()+0.012
      repeat
        if read() then read=nil break end
      until r.time_precise()>=deadline
      if read then
        message=("Reading audio… %d%%"):format(#frames*100//count)
        return false
      end
      if scanPeak<=-119.99 then
        message=("Audio read returned silence | %d frames | Take: %s | REAPER %s")
          :format(#frames,r.GetTakeName(take),r.GetAppVersion())
        return true
      end
      message="Matching breath samples…"
    end
    local ok,err=coroutine.resume(analysis)
    if not ok then error(err,0) end
    return coroutine.status(analysis)=="dead"
  end
end
local function mark()
  local c=queue[index]
  if c then
    r.GetSet_LoopTimeRange2(project,true,false,c.a,c.b,false)
    r.SetEditCurPos2(project,c.a,true,false)
  end
  revision=r.GetProjectStateChangeCount(project)
end
local function plan(c)
  if mode~=shorten then return c.a,c.b end
  local spare=c.right-c.left-(c.b-c.a)
  local extra=math.max(0,spare-target/1000)
  local left=math.min(c.a-c.left,extra/2)
  local right=math.min(c.right-c.b,extra-left)
  return c.a-(extra-right),c.b+right
end
-- Measure the active take at source rate across all channels. The ceiling
-- refers to item/take gain before track processing.
local function measureRMS(c)
  local tk=r.GetActiveTake(item)
  local source=r.GetMediaItemTake_Source(tk)
  local hz=math.floor(r.GetMediaSourceSampleRate(source)+0.5)
  local channels=r.GetMediaSourceNumChannels(source)
  assert(hz>0 and channels>0,"Source format unavailable")
  local first=c.a+c.trimStart
  local count=math.max(1,math.floor((c.b-c.trimEnd-first)*hz+0.5))
  local aa=assert(r.CreateTakeAudioAccessor(tk),"Cannot read take")
  local ok,result=pcall(function()
    local base=r.GetAudioAccessorStartTime(aa)+(first-pos(item))
    local buf=r.new_array(1024*channels)
    local power=0
    for offset=0,count-1,1024 do
      local n=math.min(1024,count-offset)
      buf.clear()
      local status=r.GetAudioAccessorSamples(aa,hz,channels,base+offset/hz,n,buf)
      assert(status==nil or status>=0,"RMS read failed")
      for _,v in ipairs(buf.table(1,n*channels)) do power=power+v*v end
    end
    assert(power>0,"RMS read returned silence")
    local gain=r.GetMediaItemInfo_Value(item,"D_VOL")*math.abs(r.GetMediaItemTakeInfo_Value(tk,"D_VOL"))
    return 20*math.log(math.max(1e-12,gain*math.sqrt(power/(count*channels))),10)
  end)
  r.DestroyAudioAccessor(aa)
  if not ok then error(result,0) end
  return result
end
local function padGain(c)
  if c.rms==nil and not c.rmsError then
    local ok,value=pcall(measureRMS,c)
    if ok then c.rms=value else c.rmsError=tostring(value) end
  end
  if c.rms then return math.min(0,ceiling-c.rms) end
end
local function listen(after)
  stop()
  if r.GetPlayStateEx(project)~=0 then message="Stop playback before auditioning." return end
  local c=queue[index]
  local a,b=plan(c)
  local start=math.max(0,a-prerollMs/1000)
  local ending=math.min(pos(item)+length(item),c.right+.55)
  audition={cursor=r.GetCursorPositionEx(project),jump=after and mode==shorten and a,landing=b,
    deadline=r.time_precise()+4+(ending-start)/math.max(.01,r.Master_GetPlayRate(project)),
    ending=ending}
  if after and mode~=shorten then
    local db=mode==pad and padGain(c) or 0
    if mode==pad and not c.rms then audition=nil message=c.rmsError return end
    audition.item=item
    audition.originalGain=r.GetMediaItemInfo_Value(item,"D_VOL")
    audition.factor=mode==inPlace and 0 or 10^(db/20)
    audition.a, audition.b=a,b
  end
  r.SetEditCurPos2(project,start,false,false)
  r.OnPlayButtonEx(project)
  revision=r.GetProjectStateChangeCount(project)
end
local function effectiveFade(a,b)
  return math.max(0,math.min(fadeMs/1000,(b-a)/3,pos(item)+length(item)-b,a-pos(item)))
end
local function apply()
  stop()
  if r.GetPlayStateEx(project)~=0 then message="Stop playback before editing." return end
  local c=queue[index]
  local a,b=plan(c)
  local fade=effectiveFade(a,b)
  if a<=pos(item)+.001 or b>=pos(item)+length(item)-.001 then message="Candidate at item edge. Skip it or edit manually." return end
  if r.GetMediaItemInfo_Value(item,"C_LOCK")~=0 or r.GetMediaItemInfo_Value(item,"I_GROUPID")~=0 then
    message="Unlock and ungroup the item before editing." return
  end
  local track=r.GetMediaItemTrack(item)
  local db=mode==pad and padGain(c)
  if mode==pad and db==nil then message=c.rmsError return end
  local function set(it,key,value)
    assert(r.SetMediaItemInfo_Value(it,key,value),"Could not set "..key)
  end
  local function edge(it,side,len)
    set(it,"D_FADE"..side.."LEN_AUTO",0)
    set(it,"D_FADE"..side.."LEN",len)
    set(it,"C_FADE"..side.."SHAPE",0)
    set(it,"D_FADE"..side.."DIR",0)
  end
  local title="Breath Edit: "..mode
  local changed=false
  r.Undo_BeginBlock2(project)
  local ok,err=pcall(function()
    local split=mode==shorten and a+fade or a
    local middle=assert(r.SplitMediaItem(item,split),"First split failed")
    changed=true
    local tail=assert(r.SplitMediaItem(middle,b),"Second split failed")
    if mode==pad then
      set(item,"D_LENGTH",a-pos(item)+fade)
      set(middle,"D_LENGTH",b-a+fade)
      edge(item,"OUT",fade)
      edge(middle,"IN",fade)
      edge(middle,"OUT",fade)
      edge(tail,"IN",fade)
      set(middle,"D_VOL",r.GetMediaItemInfo_Value(middle,"D_VOL")*10^(db/20))
    else
      assert(r.DeleteTrackMediaItem(track,middle),"Could not remove breath")
      local endpoint=mode==shorten and a+fade or a
      set(item,"D_LENGTH",endpoint-pos(item))
      if mode==shorten then
        assert(r.SetMediaItemPosition(tail,a,false),"Could not move the remaining audio")
      end
      edge(item,"OUT",fade)
      edge(tail,"IN",fade)
    end
    item=tail
  end)
  r.Undo_EndBlock2(project,title,-1)
  r.UpdateArrange()
  if not ok then
    if changed and r.Undo_CanUndo2(project)==title then r.Undo_DoUndo2(project) end
    queue={} message=tostring(err) return
  end
  for n=index+1,#queue do
    local q=queue[n]
    for _,k in ipairs({"a","b","left","right"}) do q[k]=q[k]-(mode==shorten and (b-a) or 0) end
    q.left=math.max(q.left,pos(item))
  end
  index=index+1 mark()
  message=index>#queue and "Review complete." or "Edit applied."
end
local function loop()
  if r.EnumProjects(-1)~=project then return end
  if (job or queue[index]) and r.GetProjectStateChangeCount(project)~=revision then
    stop() release() job=nil queue={} message="Project changed. Run the scan again."
  end
  if audition then
    local p=r.GetPlayPositionEx(project)
    if r.GetPlayStateEx(project)&1==0 or r.time_precise()>audition.deadline or p>=audition.ending then stop()
    elseif audition.originalGain then
      local inside=p>=audition.a and p<audition.b
      if inside~=audition.inside then
        local gain=audition.originalGain*(inside and audition.factor or 1)
        r.SetMediaItemInfo_Value(audition.item,"D_VOL",gain)
        audition.writtenGain=r.GetMediaItemInfo_Value(audition.item,"D_VOL")
        audition.inside=inside
        revision=r.GetProjectStateChangeCount(project)
      end
    elseif audition.jump and p>=audition.jump then
      audition.jump=nil r.SetEditCurPos2(project,audition.landing,false,true)
    end
  end
  if job then
    local ok,done=pcall(job)
    if not ok then release() queue={} message=tostring(done) end
    if not ok or done then job=nil mark() end
  end
  local visible,open=I.Begin(ctx,"Breath Edit v0.9",true,I.WindowFlags_AlwaysAutoResize)
  if visible then
    if I.BeginCombo(ctx,"Edit mode",mode) then
      for _,option in ipairs({shorten,inPlace,pad}) do
        if I.Selectable(ctx,option,mode==option) and mode~=option then stop() mode=option end
      end
      I.EndCombo(ctx)
    end
    local adjusted
    if mode==shorten then
      adjusted,target=I.SliderInt(ctx,"Pause to keep (ms)",target,0,800)
    elseif mode==pad then
      adjusted,ceiling=I.SliderInt(ctx,"RMS ceiling (dBFS)",ceiling,-60,-6)
    end
    local fadeLabel=mode==inPlace and "Edge fades (ms)" or "Crossfade (ms)"
    local fadeChanged,prerollChanged
    fadeChanged,fadeMs=I.SliderInt(ctx,fadeLabel,fadeMs,0,50)
    prerollChanged,prerollMs=I.SliderInt(ctx,"Pre-roll (ms)",prerollMs,0,5000)
    if adjusted or fadeChanged or prerollChanged then stop() end
    I.Text(ctx,("Breath samples: %d"):format(#samples))
    if job then
      if I.Button(ctx,"Cancel scan") then job=nil release() queue={} message="Scan canceled." end
    else
      if I.Button(ctx,"Add sample") then
        stop()
        local ok, err = pcall(add)
        if not ok then release() message = tostring(err) end
      end
      I.SameLine(ctx)
      if I.Button(ctx,"Clear samples") then stop() samples={} queue={} message="Samples cleared." end
      local changed
      changed,sensitivity=I.SliderInt(ctx,"Sensitivity",sensitivity,0,100)
      if changed then stop() queue={} message="Run the scan again with the new sensitivity." end
      if I.Button(ctx,"Find breaths") then
        stop()
        local ok,err=pcall(scan)
        if not ok then release() job=nil queue={} message=tostring(err) end
      end
      local c=queue[index]
      if c and not job then
        local a,b=plan(c)
        I.Separator(ctx)
        I.Text(ctx,("Candidate %d of %d"):format(index,#queue))
        if mode==shorten then
          I.Text(ctx,("Pause: %.0f → %.0f ms"):format((c.right-c.left)*1000,(c.right-c.left-b+a)*1000))
        elseif mode==inPlace then
          I.Text(ctx,("Gap: %.0f ms"):format((b-a)*1000))
        else
          local db=padGain(c)
          if db then
            local label=db==0 and "Below or at ceiling" or "Breath PAD"
            I.Text(ctx,("%s | RMS: %.1f → %.1f dBFS | Gain: %.1f dB"):format(label,c.rms,c.rms+db,db))
          else I.TextWrapped(ctx,c.rmsError) end
        end
        local actualMs=effectiveFade(a,b)*1000
        if actualMs<fadeMs-.01 then
          I.Text(ctx,("Fade limited to %.1f ms at this edit"):format(actualMs))
        end
        local keys=I.IsWindowFocused(ctx) and not I.IsAnyItemActive(ctx)
        if I.Button(ctx,"Before [A]") or keys and I.IsKeyPressed(ctx,I.Key_A,false) then listen(false) end
        I.SameLine(ctx)
        if I.Button(ctx,"After [B]") or keys and I.IsKeyPressed(ctx,I.Key_B,false) then listen(true) end
        if I.Button(ctx,"Apply [Enter]") or keys and I.IsKeyPressed(ctx,I.Key_Enter,false) then apply()
        else
          I.SameLine(ctx)
          if I.Button(ctx,"Skip [S]") or keys and I.IsKeyPressed(ctx,I.Key_S,false) then
            stop() index=index+1 mark() if index>#queue then message="Review complete." end
          end
        end
      end
    end
    I.TextWrapped(ctx,message)
    if not job and I.CollapsingHeader(ctx,"Diagnostics") then
      if I.Button(ctx,"Copy audio diagnostics") then
        local ok,err=pcall(diagnose)
        if not ok then message=tostring(err) end
      end
    end
    I.End(ctx)
  end
  if open then r.defer(loop) end
end
loop()
