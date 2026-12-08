local stages = require("stages")
local items = require("stages_items")
local cleanup = [[package.loaded["__kogyoku_pet_plugin_ctx"] = nil package.loaded["__kogyoku_items_ctx"] = nil]]

-- run executes one of the bundled collection stages on the runtime's game thread.
-- session returns one opaque identity for the current ready world and character.
-- 一次请求同时采集奇波与家园：先跑奇波阶段，再跑道具阶段，最后拼成一个回包。
return function(run, session)
  local step, owner, done, pets_json

  local chunks = {
    init = stages.init,
    batch = stages.batch,
    finish = stages.finish,
    items_init = items.init,
    items_batch = items.batch,
    items_finish = items.finish,
  }

  local function finish(payload, err)
    local callback = done
    step, owner, done, pets_json = nil, nil, nil, nil
    callback(payload, err)
  end

  local function combine(inventory)
    local pets = pets_json:gsub("%s+$", "")
    inventory = inventory:gsub("%s+$", "")
    return '{"protocol_version":1,"pets_export":' .. pets .. ',"inventory":' .. inventory .. '}'
  end

  local collector = {}

  function collector.request(callback)
    if done then return false, "已有采集请求正在执行" end
    local current = session()
    if not current then return false, "当前角色尚未进入大世界" end
    step, owner, done = "init", current, callback
    return true
  end

  function collector.tick()
    if not done then return end
    if session() ~= owner then
      finish(nil, "采集期间角色或世界已切换，请重新刷新")
      return
    end

    local source = chunks[step]
    local ok, result = pcall(run, source)
    if ok then
      if step == "init" and result == "ready" then
        step = "batch"
        return
      elseif step == "batch" then
        if result == "done" then
          step = "finish"
          return
        elseif result == "more" then
          return
        end
      elseif step == "finish" and type(result) == "string" and result:match("^%s*{") then
        pets_json = result
        step = "items_init"
        return
      elseif step == "items_init" and result == "ready" then
        step = "items_batch"
        return
      elseif step == "items_batch" then
        if result == "done" then
          step = "items_finish"
          return
        elseif result == "more" then
          return
        end
      elseif step == "items_finish" and type(result) == "string" and result:match("^%s*{") then
        finish(combine(result))
        return
      end
    end

    pcall(run, cleanup)
    local reason = tostring(result)
    if ok and (result == nil or reason == "") then
      reason = "采集阶段没有返回数据（角色或场景可能已卸载）"
    end
    finish(nil, "采集失败：" .. reason)
  end

  return collector
end
