local mod = { manages_status = true }

local worldType = nil
local record = nil
local scene_key = nil
local pulse_timer = 0
local always_on = false
local prev_v_down = false
local prev_f9_down = false
local auto_scan_pending = true
local tick_accum = 0

local VK_V   = 0x56 -- V键：点亮雷达 5 秒后自动还原原版 1225
local VK_F9  = 0x78 -- F9键：切换「安全脉冲模式」与「常驻显示模式」

local function key_of(g, obj)
  local ok, h = pcall(g.invoke, obj, 'GetHashCode', {})
  if ok and type(h) == 'number' then return h end
end

local function current_scene_key(g)
  -- 与奇波蛋标记使用同一个场景服务，覆盖 HUD 管理器被复用的切图。
  local field = '<service>k__BackingField'
  local ok, scene = pcall(g.get, worldType, field)
  if not ok then
    local ready, world = pcall(g.invoke, worldType, 'get_Instance', {})
    if not ready or not world then return nil end
    ok, scene = pcall(g.get, world, field)
  end
  if ok and scene then return key_of(g, scene) end
end

-- 修复原作者 select(1, pcall(...)) 拿到布尔值 true 导致每秒死循环写内存的严重 Bug
local function get_num(g, obj, field)
  local ok, val = pcall(g.get, obj, field)
  if ok and type(val) == 'number' then return val end
  return nil
end

local function range_sq(ctx)
  local meters = ctx.setting('range_m', 5000)
  if type(meters) ~= 'number' or meters < 50 then meters = 5000 end
  return meters * meters, meters
end

local function pulse_seconds(ctx)
  local sec = ctx.setting('pulse_sec', 5)
  if type(sec) ~= 'number' or sec < 1 then sec = 5 end
  return sec
end

local function restore(g, r)
  local cur_o = get_num(g, r.obj, 'm_MainScreenOuterDistanceSqr')
  if cur_o and cur_o ~= r.outer then
    pcall(g.set, r.obj, 'm_MainScreenOuterDistanceSqr', r.outer)
  end
  local cur_h = get_num(g, r.obj, 'm_MainScreenHudDistanceSqr')
  if cur_h and cur_h > 1e10 then
    pcall(g.set, r.obj, 'm_MainScreenHudDistanceSqr', r.hud)
  end
end

function mod.on_start(ctx)
  worldType = nil
  record, scene_key = nil, nil
  pulse_timer = 0
  always_on = ctx.setting('always_on', false) == true
  prev_v_down = false
  prev_f9_down = false
  auto_scan_pending = true
  tick_accum = 0
end

function mod.on_tick(ctx, dt)
  if not ctx.world_ready() then
    if record then restore(ctx.game, record) end
    record, scene_key = nil, nil
    pulse_timer, tick_accum = 0, 0
    auto_scan_pending = true
    return
  end

  local step = math.min(math.max(dt or 0, 0), 0.5)

  -- 检测按键（V键触发脉冲扫描，F9切换模式）
  local v_down = false
  local f9_down = false
  if ctx.key_down then
    local ok1, r1 = pcall(ctx.key_down, VK_V)
    if ok1 and r1 then v_down = true end
    local ok2, r2 = pcall(ctx.key_down, VK_F9)
    if ok2 and r2 then f9_down = true end
  end

  if v_down and not prev_v_down then
    pulse_timer = pulse_seconds(ctx)
  end
  prev_v_down = v_down

  if f9_down and not prev_f9_down then
    always_on = not always_on
    if not always_on then
      pulse_timer = 0
    end
  end
  prev_f9_down = f9_down

  if pulse_timer > 0 then
    pulse_timer = math.max(0, pulse_timer - step)
  end

  tick_accum = tick_accum + step
  if tick_accum < 0.25 then return end
  tick_accum = 0

  local g = ctx.game
  worldType = worldType or g.find('Lens.Gameplay.Modules.Azur', 'AzurWorld')
  if not worldType then return end

  local scene = current_scene_key(g)
  if scene then
    if scene_key and scene ~= scene_key then auto_scan_pending = true end
    scene_key = scene
  end

  local ok, m = pcall(g.invoke, worldType, 'get_SpecialMonsterHudManager', {})
  if not ok or not m then
    auto_scan_pending = true
    return
  end

  local sq, meters = range_sq(ctx)
  local k = key_of(g, m)
  if not k then return end
  if record and k ~= record.key then
    restore(g, record)
    record = nil
    auto_scan_pending = true
  end

  local cur_o = get_num(g, m, 'm_MainScreenOuterDistanceSqr')
  if not cur_o then
    auto_scan_pending = true
    return
  end
  local cur_h = get_num(g, m, 'm_MainScreenHudDistanceSqr')
  if not record then
    local outer, hud = cur_o, cur_h
    if outer > 1e10 or outer == sq then outer = 1225 end
    if not hud or hud > 1e10 then hud = 100 end
    record = { key = k, obj = m, outer = outer, hud = hud }
  end

  -- 新地图的 HUD 距离字段可读之后才开始计时。
  local scan_now = auto_scan_pending and not always_on
  local should_expand = always_on or scan_now or pulse_timer > 0
  local target_o = should_expand and sq or record.outer

  -- 仅在当前内存值与目标值真正不一致时才执行 1 次写入，平时 0 内存写入！
  if cur_o ~= target_o then
    pcall(g.set, m, 'm_MainScreenOuterDistanceSqr', target_o)
  end
  if cur_h and cur_h > 1e10 then
    pcall(g.set, m, 'm_MainScreenHudDistanceSqr', record.hud)
  end

  local verify_o = get_num(g, m, 'm_MainScreenOuterDistanceSqr')
  if verify_o == target_o then
    if scan_now then pulse_timer = math.max(pulse_timer, 3.0) end
    auto_scan_pending = false
  end
  if always_on then
    ctx.report('active', '常驻模式：特殊奇波范围 ' .. meters .. 'm (实测内存=' .. tostring(verify_o) .. '，按F9切回安全脉冲)')
  elseif pulse_timer > 0 then
    ctx.report('active', string.format('雷达扫描中 (%.1fs 后自动恢复原版1225，实测=%s)', pulse_timer, tostring(verify_o)))
  else
    ctx.report('active', '安全待机：内存已恢复原版1225 (实测=' .. tostring(verify_o) .. '，按V键扫描' .. pulse_seconds(ctx) .. '秒 / 按F9常驻)')
  end
end

function mod.on_stop(ctx)
  if record then restore(ctx.game, record) end
  record, scene_key = nil, nil
  pulse_timer = 0
  auto_scan_pending = true
  return true
end

return mod
