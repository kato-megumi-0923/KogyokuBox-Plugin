-- 特殊奇波超视距雷达 · 安全脉冲版
-- 平时保持游戏原值（外圈 1225，即 35 米，零写入）；按 V 短暂拉远并自动还原，
-- 按 F9 在「安全脉冲」与「常驻」之间切换；离开世界或停用模组时立即还原。

local mod = { manages_status = true }

local KEY_SCAN, KEY_PIN = 0x56, 0x78 -- V / F9
local BASE_OUTER, BASE_HUD = 1225, 100
local AUTO_SCAN_SEC = 3.0
local SAMPLE_GAP = 0.25

local world_type -- AzurWorld 类型，查一次后复用
local target -- 当前 HUD 管理器
local target_tag -- 管理器标识，换图/换角色时会变
local baseline -- 接管前的原值
local pulse_left = 0
local pinned = false
local scan_blocked = true -- 新图需要先扫一次
local scene_seen
local scan_key, pin_key = false, false
local since_sample = 0
local since_count, special_now = 0, nil
local last_cmd = ""

local function number_at(g, obj, field)
  local ok, value = pcall(g.get, obj, field)
  if ok and type(value) == "number" then
    return value
  end
end

local function collection_count(value)
  local ok, count = pcall(function() return value.Count end)
  if ok and type(count) == "number" then
    return count
  end
  ok, count = pcall(function() return value.Length end)
  if ok and type(count) == "number" then
    return count
  end
end

local function special_count(g, manager, world_type)
  for _, method in ipairs({
    "get_SpecialMonsterCount", "get_SpecialMonsterHudCount", "get_HudCount",
    "get_SpecialMonsterHudDataList", "get_SpecialMonsterHudDatas", "get_SpecialMonsterHudDataDic",
  }) do
    local ok, value = pcall(g.invoke, manager, method, {})
    if ok then
      if type(value) == "number" then
        return value
      end
      local count = collection_count(value)
      if count then
        return count
      end
    end
  end
  for _, field in ipairs({
    "m_SpecialMonsterHudDataList", "m_SpecialMonsterHudDatas", "m_SpecialMonsterHudDataDic",
    "m_SpecialMonsterHudData", "m_SpecialMonsterList", "m_SpecialMonsters", "m_MonsterHudDatas",
  }) do
    local ok, value = pcall(g.get, manager, field)
    if ok and value then
      local count = collection_count(value)
      if count then
        return count
      end
    end
  end
  local ok, count = pcall(function()
    local flags = CS.System.Enum.Parse(typeof(CS.System.Reflection.BindingFlags), "Public, NonPublic, Instance")
    local t = manager:GetType()
    local best
    local fields = t:GetFields(flags)
    for i = 0, fields.Length - 1 do
      local name = tostring(fields[i].Name):lower()
      if name:find("special", 1, true) or name:find("hud", 1, true) or name:find("monster", 1, true) then
        local okv, value = pcall(function() return fields[i]:GetValue(manager) end)
        if okv and value then
          local c = collection_count(value)
          if c and (not best or c > best) then
            best = c
          end
        end
      end
    end
    local props = t:GetProperties(flags)
    for i = 0, props.Length - 1 do
      local name = tostring(props[i].Name):lower()
      if name:find("special", 1, true) or name:find("hud", 1, true) or name:find("monster", 1, true) then
        local getter = props[i]:GetGetMethod(true)
        if getter and getter.GetParameters().Length == 0 then
          local okv, value = pcall(function() return props[i]:GetValue(manager, nil) end)
          if okv and value then
            local c = collection_count(value)
            if c and (not best or c > best) then
              best = c
            end
          end
        end
      end
    end
    return best
  end)
  if ok then
    return count
  end
end

local function status_with_count(text, count)
  if type(count) == "number" then
    return text .. "（发现=" .. tostring(count) .. "）"
  end
  return text
end

local function stamp_of(g, obj)
  local ok, hash = pcall(g.invoke, obj, "GetHashCode", {})
  if ok and type(hash) == "number" then
    return hash
  end
end

local function scene_stamp(g)
  local field = "<service>k__BackingField"
  local ok, scene = pcall(g.get, world_type, field)
  if not ok or not scene then
    local ready, world = pcall(g.invoke, world_type, "get_Instance", {})
    if not ready or not world then
      return nil
    end
    ok, scene = pcall(g.get, world, field)
  end
  if ok and scene then
    return stamp_of(g, scene)
  end
end

local function configured_sq(ctx)
  local meters = ctx.setting("range_m", 5000)
  if type(meters) ~= "number" or meters < 50 then
    meters = 5000
  end
  return meters * meters, meters
end

local function configured_pulse(ctx)
  local seconds = ctx.setting("pulse_sec", 5)
  if type(seconds) ~= "number" or seconds < 1 then
    seconds = 5
  end
  return seconds
end

-- 把管理器上的两个距离字段恢复到接管前的值；只在不一致时写一次。
local function release(g)
  if not baseline then
    return
  end
  local outer = number_at(g, baseline.obj, "m_MainScreenOuterDistanceSqr")
  if outer and outer ~= baseline.outer then
    pcall(g.set, baseline.obj, "m_MainScreenOuterDistanceSqr", baseline.outer)
  end
  local hud = number_at(g, baseline.obj, "m_MainScreenHudDistanceSqr")
  if hud and hud > 1e10 then
    pcall(g.set, baseline.obj, "m_MainScreenHudDistanceSqr", baseline.hud)
  end
end

local function drop_target()
  target, target_tag, baseline = nil, nil, nil
  pulse_left, since_sample = 0, 0
  since_count, special_now = 0, nil
  scan_blocked = true
end

function mod.on_start(ctx)
  world_type, target, target_tag, baseline, scene_seen = nil, nil, nil, nil, nil
  pulse_left, since_sample = 0, 0
  pinned = ctx.setting("always_on", false) == true
  -- 工具箱点开关时会写一个带序号的 command，运行时按它切换常驻；
  -- F9 仍然只在游戏内切换，不会去改配置文件。
  last_cmd = tostring(ctx.setting("command", ""))
  scan_key, pin_key = false, false
  scan_blocked = true
end

function mod.on_tick(ctx, dt)
  if not ctx.world_ready() then
    if baseline then
      release(ctx.game)
    end
    drop_target()
    scene_seen = nil
    return
  end

  local step = math.min(math.max(dt or 0, 0), 0.5)

  -- 工具箱开关写入 command（on/off + 序号）后立即应用；F9 只切内存，
  -- 不回写配置，所以下一个命令序号变化前不会被覆盖。
  local cmd = tostring(ctx.setting("command", "") or "")
  if cmd ~= "" and cmd ~= last_cmd then
    last_cmd = cmd
    pinned = cmd:sub(1, 2) == "on"
    if not pinned then
      pulse_left = 0
    end
  end

  local v_now, f9_now = false, false
  if ctx.key_down then
    local ok1, pressed = pcall(ctx.key_down, KEY_SCAN)
    v_now = ok1 and pressed == true
    local ok2, held = pcall(ctx.key_down, KEY_PIN)
    f9_now = ok2 and held == true
  end
  if v_now and not scan_key then
    pulse_left = configured_pulse(ctx)
  end
  scan_key = v_now
  if f9_now and not pin_key then
    pinned = not pinned
    if not pinned then
      pulse_left = 0
    end
  end
  pin_key = f9_now
  if pulse_left > 0 then
    pulse_left = math.max(0, pulse_left - step)
  end

  since_sample = since_sample + step
  if since_sample < SAMPLE_GAP then
    return
  end
  since_sample = 0

  local g = ctx.game
  world_type = world_type or g.find("Lens.Gameplay.Modules.Azur", "AzurWorld")
  if not world_type then
    return
  end

  -- 切图后 HUD 管理器会被复用，靠场景标识判断要不要重新扫一遍。
  local scene = scene_stamp(g)
  if scene then
    if scene_seen and scene ~= scene_seen then
      scan_blocked = true
    end
    scene_seen = scene
  end

  local ok, manager = pcall(g.invoke, world_type, "get_SpecialMonsterHudManager", {})
  if not ok or not manager then
    scan_blocked = true
    return
  end

  local tag = stamp_of(g, manager)
  if not tag then
    return
  end
  if baseline and tag ~= target_tag then
    release(g)
    baseline = nil
    scan_blocked = true
  end
  target, target_tag = manager, tag

  since_count = since_count + step
  if since_count >= 0.2 then
    since_count = 0
    special_now = special_count(g, manager, world_type)
  end


  local outer_now = number_at(g, manager, "m_MainScreenOuterDistanceSqr")
  if not outer_now then
    scan_blocked = true
    return
  end
  if not baseline then
    local outer, hud = outer_now, number_at(g, manager, "m_MainScreenHudDistanceSqr")
    if outer > 1e10 or outer == configured_sq(ctx) then
      outer = BASE_OUTER
    end
    if not hud or hud > 1e10 then
      hud = BASE_HUD
    end
    baseline = { obj = manager, outer = outer, hud = hud }
  end

  local sq, meters = configured_sq(ctx)
  local want_scan = scan_blocked and not pinned
  local should_pull = pinned or want_scan or pulse_left > 0
  local outer_goal = should_pull and sq or baseline.outer

  if outer_now ~= outer_goal then
    pcall(g.set, manager, "m_MainScreenOuterDistanceSqr", outer_goal)
  end
  local hud_now = number_at(g, manager, "m_MainScreenHudDistanceSqr")
  if hud_now and hud_now > 1e10 then
    pcall(g.set, manager, "m_MainScreenHudDistanceSqr", baseline.hud)
  end

  local actual = number_at(g, manager, "m_MainScreenOuterDistanceSqr")
  if actual == outer_goal then
    if want_scan then
      pulse_left = math.max(pulse_left, AUTO_SCAN_SEC)
    end
    scan_blocked = false
  end

  if pinned then
    ctx.report("active", status_with_count("常驻：特殊奇波 " .. meters .. "m（内存=" .. tostring(actual) .. "，按 F9 回安全脉冲）", special_now))
  elseif pulse_left > 0 then
    ctx.report("active", status_with_count(string.format("脉冲扫描中：%.1fs 后还原 %d（内存=%s）", pulse_left, BASE_OUTER, tostring(actual)), special_now))
  else
    ctx.report("active", status_with_count("待机：已还原 " .. BASE_OUTER .. "（内存=" .. tostring(actual) .. "，按 V 扫 " .. configured_pulse(ctx) .. " 秒 / F9 常驻）", special_now))
  end
end

function mod.on_stop(ctx)
  if baseline then
    release(ctx.game)
  end
  world_type, target, target_tag, baseline, scene_seen = nil, nil, nil, nil, nil
  pulse_left, scan_blocked = 0, true
  return true
end

return mod
