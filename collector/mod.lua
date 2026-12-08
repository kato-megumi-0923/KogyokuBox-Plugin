local new_dispatch = require("dispatch")
local mod = { manages_status = true }
local tick

-- The module only executes its own collection stages through the existing Lua API.
local function stage_runner(game)
  return function(source)
    local manager = assert(game.find("Lens.Framework.Managers", "LuaManager"), "游戏 Lua 尚未就绪")
    assert(game.invoke(manager, "IsLuaStarted", {}), "游戏 Lua 尚未就绪")
    local result = assert(game.invoke(manager, "DoString", {"System.String"}, source), "采集阶段未返回结果")
    return game.invoke(result, "GetValue", {"System.Int32"}, 0)
  end
end

local identity = [[
local uid = L_PlayerStore and L_PlayerStore:getPlayerId()
if not uid or tostring(uid) == "0" then return "" end
return tostring(uid) .. ":" .. CS.UnityEngine.SceneManagement.SceneManager.GetActiveScene().name
]]

function mod.on_start(ctx)
  local bridge = ctx.pet_bridge
  if not bridge then
    ctx.report("waiting_bridge", "当前运行时尚未连接采集桥")
    return
  end
  local run = stage_runner(ctx.game)
  tick = new_dispatch(run, function()
    if not ctx.world_ready() then return nil end
    local ok, value = pcall(run, identity)
    if ok and type(value) == "string" and value ~= "" then return value end
  end, bridge.take, bridge.publish)
  ctx.report("active", "等待小玉工具箱请求奇波数据")
end

function mod.on_tick()
  if tick then tick() end
end

function mod.on_stop()
  tick = nil
  return true
end

return mod
