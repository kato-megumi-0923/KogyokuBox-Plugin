local stages = require("stages")
local cleanup = [[package.loaded["__kogyoku_pet_plugin_ctx"] = nil]]

-- run executes one of the bundled collection stages on the runtime's game thread.
-- session returns one opaque identity for the current ready world and character.
return function(run, session)
  local stage, owner, done

  local function finish(payload, err)
    local callback = done
    stage, owner, done = nil, nil, nil
    callback(payload, err)
  end

  local collector = {}

  function collector.request(callback)
    if done then return false, "已有奇波采集请求正在执行" end
    local current = session()
    if not current then return false, "当前角色尚未进入大世界" end
    stage, owner, done = "init", current, callback
    return true
  end

  function collector.tick()
    if not done then return end
    if session() ~= owner then
      finish(nil, "采集期间角色或世界已切换，请重新刷新")
      return
    end

    local ok, result = pcall(run, stages[stage])
    if ok then
      if stage == "init" and result == "ready" then
        stage = "batch"
        return
      elseif stage == "batch" then
        if result == "done" then
          stage = "finish"
          return
        elseif result == "more" then
          return
        end
      elseif stage == "finish" and type(result) == "string" and result:match("^%s*{") then
        finish(result)
        return
      end
    end

    pcall(run, cleanup)
    local reason = tostring(result)
    if ok and (result == nil or reason == "") then
      reason = "采集阶段没有返回数据（角色或场景可能已卸载）"
    end
    finish(nil, "奇波采集失败：" .. reason)
  end

  return collector
end
