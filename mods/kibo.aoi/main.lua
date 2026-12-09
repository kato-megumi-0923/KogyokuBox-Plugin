-- kibo.aoi / 实体加载范围扩大（含最远加载距离统计）
local mod = { manages_status = true }

local scale = 3.0
local original = nil
local worldType, aoiCls, aoi = nil, nil, nil
local aoiKey, refreshPending, pollTimer = nil, false, 0
local logged, lastReport = false, ''
local countTimer, aoiCount = 0, 0
local scanEn, scanTotal, scanDone, scanMax = nil, 0, 0, 0
local aoiMax = 0

local function find_class(g, ns, name)
  local ok, cls = pcall(g.find, ns, name)
  if ok and cls ~= nil then return cls end
  return nil
end

local function get_scale(g)
  local ok, v = pcall(g.invoke, aoiCls, 'get_AOIRangeScale', {})
  if ok and type(v) == 'number' then return v end
  return nil
end

local function reset_scan()
  scanEn, scanTotal, scanDone, scanMax = nil, 0, 0, 0
end

local function set_aoi(instance, key)
  aoi, aoiKey, refreshPending = instance, key, instance ~= nil
  countTimer, aoiCount, aoiMax = 0, 0, 0
  reset_scan()
end

local function start_scan(g)
  local ok, dict = pcall(g.invoke, aoi, 'GetCreateItemDict', {})
  if not ok or dict == nil then return end
  local okc, count = pcall(g.invoke, dict, 'get_Count', {})
  if not okc or type(count) ~= 'number' then return end
  aoiCount = count
  local okv, values = pcall(g.invoke, dict, 'get_Values', {})
  if not okv or values == nil then return end
  local oke, en = pcall(g.invoke, values, 'GetEnumerator', {})
  if not oke or en == nil then return end
  scanEn, scanTotal, scanDone, scanMax = en, count, 0, 0
end

local function step_scan(g)
  if scanEn == nil then return end
  for _ = 1, 100 do
    local okm, more = pcall(g.invoke, scanEn, 'MoveNext', {})
    if not okm or more ~= true then
      aoiMax = math.floor(scanMax + 0.5)
      reset_scan()
      return
    end
    local okc, item = pcall(g.invoke, scanEn, 'get_Current', {})
    if okc and item ~= nil then
      scanDone = scanDone + 1
      local okd, d = pcall(g.get, item, 'm_Dist2D')
      if okd and type(d) == 'number' and d > scanMax then scanMax = d end
    end
  end
  if scanDone >= scanTotal then
    aoiMax = math.floor(scanMax + 0.5)
    reset_scan()
  end
end

local function configured_scale(ctx)
  local v = ctx.setting('scale', 3.0)
  if type(v) ~= 'number' then v = 3.0 end
  if v < 1.0 then v = 1.0 end
  if v > 10.0 then v = 10.0 end
  return v
end

function mod.on_start(ctx)
  scale = configured_scale(ctx)
  original, worldType, aoiCls = nil, nil, nil
  logged, lastReport = false, ''
  pollTimer = 0
  set_aoi(nil, nil)
  ctx.log(string.format('kibo.aoi start target=%.2f', scale))
end

function mod.on_tick(ctx, dt)
  pollTimer = pollTimer + math.min(dt or 0, 1)
  if pollTimer < 0.25 then return end
  local elapsed = pollTimer
  pollTimer = 0

  scale = configured_scale(ctx)

  local g = ctx.game
  aoiCls = aoiCls or find_class(g, 'Lens.Gameplay.Modules.Azur', 'WorldAOIMgr')
  if not aoiCls then return end
  local current = get_scale(g)
  if current == nil then return end
  if original == nil then original = current end

  local instance, key
  if ctx.world_ready() then
    worldType = worldType or find_class(g, 'Lens.Gameplay.Modules.Azur', 'AzurWorld')
    if worldType then
      local ok, value = pcall(g.invoke, worldType, 'get_AOI', {})
      if ok and value then
        local identified, hash = pcall(g.invoke, value, 'GetHashCode', {})
        if identified and type(hash) == 'number' then instance, key = value, hash end
      end
    end
  end
  if key ~= aoiKey then set_aoi(instance, key) end

  if math.abs(current - scale) > 0.001 then
    local applied = pcall(g.invoke, aoiCls, 'set_AOIRangeScale', { 'System.Single' }, scale)
    if not applied then return end
    refreshPending = aoi ~= nil
    if not logged then
      logged = true
      ctx.log(string.format('kibo.aoi %.2f -> %.2f', current, scale))
    end
  end
  -- 新地图的管理器也需要刷新，即使全局倍率已经是目标值。
  if refreshPending then
    refreshPending = not pcall(g.invoke, aoi, 'RefreshCurGetter', {})
  end

  countTimer = countTimer + elapsed
  if countTimer >= 1.0 and aoi ~= nil then
    countTimer = 0
    if scanEn == nil then start_scan(g) end
    step_scan(g)
  end

  local text
  if aoiMax > 0 then
    text = string.format('实体加载范围 x%.1f，已加载 %d 个，最远 %d 米', scale, aoiCount, aoiMax)
  else
    text = string.format('实体加载范围 x%.1f，已加载 %d 个', scale, aoiCount)
  end
  if text ~= lastReport then
    lastReport = text
    ctx.report('active', text)
  end
end

function mod.on_stop(ctx)
  local g = ctx.game
  if aoiCls ~= nil and original ~= nil then
    pcall(g.invoke, aoiCls, 'set_AOIRangeScale', { 'System.Single' }, original)
    if aoi ~= nil then pcall(g.invoke, aoi, 'RefreshCurGetter', {}) end
  end
  aoiCls, worldType, original = nil, nil, nil
  set_aoi(nil, nil)
  return true
end

return mod
