local new_collector = require("collector")

-- take and publish communicate with the host's worker without blocking the game thread.
return function(run, session, take, publish)
  local collector = new_collector(run, session)
  local active = false

  -- 宿主断开时 publish 会抛错；这里吞掉，避免异常冒进游戏的帧循环。
  local function emit(id, payload, failure)
    pcall(publish, id, payload, failure)
  end

  return function()
    if active then
      collector.tick()
      return
    end

    local id = take()
    if not id then return end
    local accepted, err = collector.request(function(snapshot, failure)
      active = false
      emit(id, snapshot, failure)
    end)
    if not accepted then
      emit(id, nil, err)
      return
    end
    active = true
  end
end
