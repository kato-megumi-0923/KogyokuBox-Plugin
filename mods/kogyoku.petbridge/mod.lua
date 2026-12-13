local new_dispatch = require("dispatch")
local mod = { manages_status = true }
local tick

-- The module only executes its own collection stages through the existing Lua API.
-- 长阶段源码首次经 DoString 编译并缓存在游戏 Lua 的 package.loaded["__kogyoku_stage_fns"]，
-- 后续帧仅调用极短入口，避免每帧重复解析与编译数百行脚本。
local function stage_runner(game)
  local slot_by_src = {}
  local next_slot = 0
  local miss_sentinel = "__KOGYOKU_STAGE_MISS__"

  local function exec(manager, code)
    local result = assert(game.invoke(manager, "DoString", {"System.String"}, code), "同步阶段未返回结果")
    return game.invoke(result, "GetValue", {"System.Int32"}, 0)
  end

  return function(source)
    local manager = assert(game.find("Lens.Framework.Managers", "LuaManager"), "游戏 Lua 尚未就绪")
    assert(game.invoke(manager, "IsLuaStarted", {}), "游戏 Lua 尚未就绪")
    if type(source) ~= "string" or #source <= 200 then
      return exec(manager, source)
    end
    local slot = slot_by_src[source]
    if slot then
      local invoke_code = 'local t=package.loaded["__kogyoku_stage_fns"];local f=t and t[' .. slot .. '];if not f then return "' .. miss_sentinel .. '" end;return f()'
      local val = exec(manager, invoke_code)
      if val ~= miss_sentinel then
        return val
      end
    else
      next_slot = next_slot + 1
      slot = next_slot
      slot_by_src[source] = slot
    end
    local reg_code = 'local t=package.loaded["__kogyoku_stage_fns"];if type(t)~="table" then t={};package.loaded["__kogyoku_stage_fns"]=t end;local f=function()\n' .. source .. '\nend;t[' .. slot .. ']=f;return f()'
    return exec(manager, reg_code)
  end
end

local identity = [[
local uid = L_PlayerStore and L_PlayerStore:getPlayerId()
if not uid or tostring(uid) == "0" then return "" end
return tostring(uid) .. ":" .. CS.UnityEngine.SceneManagement.SceneManager.GetActiveScene().name
]]

local WORLD_SETTLE_SECONDS = 15
local world_ready_fn, report_fn
local world_ready_since, world_settled = nil, false

function mod.on_start(ctx)
  local bridge = ctx.pet_bridge
  if not bridge then
    ctx.report("waiting_bridge", "当前运行时尚未连接同步桥")
    return
  end
  local run = stage_runner(ctx.game)
  tick = new_dispatch(run, function()
    if not ctx.world_ready() then return nil end
    local ok, value = pcall(run, identity)
    if ok and type(value) == "string" and value ~= "" then return value end
  end, bridge.take, bridge.publish)
  world_ready_fn = ctx.world_ready
  report_fn = ctx.report
  world_ready_since = nil
  world_settled = false
  ctx.report("active", "等待进入大世界")
end

function mod.on_tick()
  if world_ready_fn and report_fn then
    if world_ready_fn() then
      if not world_settled then
        local clock_fn = type(os) == "table" and os.clock or nil
        if clock_fn then
          local now = clock_fn()
          if not world_ready_since then
            world_ready_since = now
          elseif (now - world_ready_since) >= WORLD_SETTLE_SECONDS then
            world_settled = true
            report_fn("active", "大世界已就绪，等待小玉工具箱同步")
          end
        else
          world_ready_since = (world_ready_since or 0) + 1
          if world_ready_since >= 900 then
            world_settled = true
            report_fn("active", "大世界已就绪，等待小玉工具箱同步")
          end
        end
      end
    else
      world_ready_since = nil
      if world_settled then
        world_settled = false
        report_fn("active", "等待进入大世界")
      end
    end
  end
  if tick then tick() end
end

function mod.on_stop()
  tick = nil
  world_ready_fn = nil
  report_fn = nil
  world_ready_since = nil
  world_settled = false
  return true
end

return mod
