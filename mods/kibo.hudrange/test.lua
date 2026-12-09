-- 离线行为测试：用假 ctx 跑一遍状态机，不依赖游戏。
local path = arg and arg[0] and arg[0]:gsub("test%.lua$", "main.lua") or "main.lua"
local mod = assert(loadfile(path))()

local SQUARE = 5000 * 5000

local function new_ctx(opts)
  opts = opts or {}
  local manager = { outer = 1225, hud = 100, tag = 7, count = 3 }
  local scene = { tag = 11 }
  local world = { type = "AzurWorld" }
  local keys = {}
  local writes = 0
  local g = {
    find = function(ns, name) return world end,
  }
  function g.get(obj, field)
    if obj == scene and field == "<service>k__BackingField" then return scene end
    if field == "m_MainScreenOuterDistanceSqr" then return obj.outer end
    if field == "m_MainScreenHudDistanceSqr" then return obj.hud end
    if field == "m_MainScreenTipsTargets" then return { Count = obj.count } end
  end
  function g.set(obj, field, value)
    writes = writes + 1
    if field == "m_MainScreenOuterDistanceSqr" then obj.outer = value end
    if field == "m_MainScreenHudDistanceSqr" then obj.hud = value end
  end
  function g.invoke(obj, method, args)
    if method == "get_SpecialMonsterHudManager" then return manager end
    if method == "GetHashCode" then return obj.tag end
    if method == "get_Instance" then return world end
  end
  local settings = { range_m = 5000, pulse_sec = 5, always_on = opts.always_on or false }
  local ctx
  ctx = {
    game = g,
    world_ready = function() return opts.ready ~= false end,
    key_down = function(vk) return keys[vk] == true end,
    setting = function(key, default)
      if settings[key] == nil then return default end
      return settings[key]
    end,
    report = function(state, message) ctx.last = message end,
  }
  return ctx, manager, keys, function() return writes end, settings
end

local function ticks(ctx, seconds)
  local left = seconds
  while left > 0 do
    mod.on_tick(ctx, 0.1)
    left = left - 0.1
  end
end

local failed = 0
local function check(name, ok)
  if ok then
    print("ok   " .. name)
  else
    failed = failed + 1
    print("FAIL " .. name)
  end
end

-- 1. 进图自动扫 3 秒后还原原值
local ctx, manager = new_ctx()
mod.on_start(ctx)
ticks(ctx, 0.9)
check("进图后拉到配置距离", manager.outer == SQUARE)
check("上报带发现数量", tostring(ctx.last):find("发现=3", 1, true) ~= nil)
ticks(ctx, 3.4)
check("自动扫描结束回到 1225", manager.outer == 1225)

-- 2. 待机不再写内存
local writes_idle = 0
local before = nil
for _ = 1, 20 do
  mod.on_tick(ctx, 0.1)
  if manager.outer ~= 1225 then writes_idle = writes_idle + 1 end
end
check("待机保持 1225", writes_idle == 0)

-- 3. 按 V 扫 5 秒
local ctx2, manager2, keys2 = new_ctx()
mod.on_start(ctx2)
ticks(ctx2, 0.4)
keys2[0x56] = true
ticks(ctx2, 0.2)
keys2[0x56] = false
ticks(ctx2, 0.2)
check("按 V 后拉远", manager2.outer == SQUARE)
ticks(ctx2, 5.2)
check("5 秒后还原", manager2.outer == 1225)

-- 4. F9 常驻
local ctx3, manager3, keys3 = new_ctx()
mod.on_start(ctx3)
ticks(ctx3, 0.4)
keys3[0x78] = true
ticks(ctx3, 0.2)
keys3[0x78] = false
ticks(ctx3, 2.0)
check("F9 常驻保持拉远", manager3.outer == SQUARE)

-- 5. 停用还原
mod.on_stop(ctx3)
check("on_stop 还原 1225", manager3.outer == 1225)

-- 6. 离开世界还原
local ctx4, manager4 = new_ctx()
mod.on_start(ctx4)
ticks(ctx4, 0.4)
check("进入世界拉远", manager4.outer == SQUARE)
ctx4.world_ready = function() return false end
mod.on_tick(ctx4, 0.1)
check("离开世界后还原", manager4.outer == 1225)

-- 7. 工具箱开关现场切换（command）
local ctx5, manager5, _, _, settings5 = new_ctx()
mod.on_start(ctx5)
ticks(ctx5, 0.4)
settings5.command = "on:1"
ticks(ctx5, 0.4)
check("工具箱开启后常驻", manager5.outer == SQUARE)
settings5.command = "off:2"
ticks(ctx5, 0.4)
check("工具箱关闭后还原", manager5.outer == 1225)

-- 8. 待机时发现新特殊奇波自动触发 5 秒脉冲扫描
local ctx6, manager6 = new_ctx()
manager6.count = 0
mod.on_start(ctx6)
ticks(ctx6, 4.0)
check("初始扫描后待机 1225", manager6.outer == 1225)
manager6.count = 1
ticks(ctx6, 1.3)
check("发现新目标自动脉冲拉远", manager6.outer == SQUARE)
ticks(ctx6, 5.4)
check("自动脉冲 5 秒后还原 1225", manager6.outer == 1225)

if failed > 0 then
  error(failed .. " 项失败")
end
print("全部通过")
