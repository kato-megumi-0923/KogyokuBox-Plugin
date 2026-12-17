local stages = require("stages")
local items = require("stages_items")
local gacha = require("stages_gacha")
local cleanup = [[package.loaded["__kogyoku_pet_plugin_ctx"] = nil package.loaded["__kogyoku_items_ctx"] = nil package.loaded["__kogyoku_gacha_ctx"] = nil package.loaded["__kogyoku_collect_scope"] = nil package.loaded["__kogyoku_collect_owner"] = nil]]

-- run executes one of the bundled collection stages on the runtime's game thread.
-- session returns one opaque identity for the current ready world and character.
-- full 模式一次采集奇波与家园道具；pets 模式只做奇波轻量增量采集，跳过道具阶段。
return function(run, session)
  local step, owner, done, pets_json, scope

  local chunks = {
    init = stages.init,
    batch = stages.batch,
    finish = stages.finish,
    status = items.status,
    items_init = items.init,
    items_batch = items.batch,
    items_finish = items.finish,
    gacha_init = gacha.init,
    gacha_step = gacha.step,
    gacha_finish = gacha.finish,
  }

  local function finish(payload, err)
    local callback = done
    step, owner, done, pets_json, scope = nil, nil, nil, nil, nil
    callback(payload, err)
  end

  local function combine(inventory)
    local pets = pets_json:gsub("%s+$", "")
    inventory = inventory:gsub("%s+$", "")
    return '{"protocol_version":1,"pets_export":' .. pets .. ',"inventory":' .. inventory .. '}'
  end

  local function combine_pets_only()
    local pets = pets_json:gsub("%s+$", "")
    return '{"protocol_version":1,"pets_export":' .. pets .. '}'
  end

  local function combine_status_only(status_json)
    local status = status_json:gsub("%s+$", "")
    return '{"protocol_version":1,"inventory":' .. status .. '}'
  end

  local function combine_gacha_only(gacha_json)
    local g = gacha_json:gsub("%s+$", "")
    return '{"protocol_version":1,"gacha_export":' .. g .. '}'
  end

  local collector = {}

  function collector.request(req_scope, callback)
    if type(req_scope) == "function" then
      callback = req_scope
      req_scope = "full"
    end
    if done then return false, "已有同步请求正在执行" end
    local current = session()
    if not current then return false, "当前角色尚未进入大世界" end
    if req_scope == "gacha" then
      scope = "gacha"
      step, owner, done = "gacha_init", current, callback
    else
      scope = (req_scope == "pets") and "pets" or "full"
      step, owner, done = "init", current, callback
    end
    return true
  end

  function collector.tick()
    if not done then return end
    if session() ~= owner then
      pcall(run, cleanup)
      finish(nil, "同步期间角色或世界已切换，请重新刷新")
      return
    end

    if step == "init" then
      local mode = (scope == "pets") and "pets" or "full"
      pcall(run, 'package.loaded["__kogyoku_collect_scope"] = "' .. mode .. '"\npackage.loaded["__kogyoku_collect_owner"] = ' .. string.format("%q", tostring(owner)))
    end

    local source = chunks[step]
    local ok, result = pcall(run, source)
    if ok then
      if step == "init" then
        if result == "unchanged" then
          pets_json = nil
          step = "status"
          return
        elseif result == "ready" then
          step = "batch"
          return
        end
      elseif step == "batch" then
        if result == "done" then
          step = "finish"
          return
        elseif result == "more" then
          return
        end
      elseif step == "finish" then
        if result == "more" then
          return
        elseif type(result) == "string" and result:match("^%s*{") then
          pets_json = result
          if scope == "pets" then
            step = "status"
            return
          end
          step = "items_init"
          return
        end
      elseif step == "status" then
        if result == "unchanged" then
          pcall(run, cleanup)
          if pets_json then
            finish(combine_pets_only())
          else
            finish('{"protocol_version":1,"unchanged":true}')
          end
          return
        elseif type(result) == "string" and result:match("^%s*{") then
          pcall(run, cleanup)
          if pets_json then
            finish(combine(result))
          else
            finish(combine_status_only(result))
          end
          return
        end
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
      elseif step == "items_finish" then
        if result == "more" then
          return
        elseif type(result) == "string" and result:match("^%s*{") then
          pcall(run, cleanup)
          finish(combine(result))
          return
        end
      elseif step == "gacha_init" and result == "ready" then
        step = "gacha_step"
        return
      elseif step == "gacha_step" then
        if result == "done" then
          step = "gacha_finish"
          return
        elseif result == "more" then
          return
        end
      elseif step == "gacha_finish" then
        if type(result) == "string" and result:match("^%s*{") then
          pcall(run, cleanup)
          finish(combine_gacha_only(result))
          return
        end
      end
    end

    pcall(run, cleanup)
    local reason = tostring(result)
    if ok and (result == nil or reason == "") then
      reason = "同步阶段没有返回数据（角色或场景可能已卸载）"
    end
    finish(nil, "同步失败：" .. reason)
  end

  return collector
end
