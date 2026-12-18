-- 家园/道具采集阶段：从 AzurLua-Mods home.inventory（MIT）迁移并改写为按请求分帧执行。
-- 与奇波阶段一样，每个阶段都是一段在游戏 Lua 里执行的源码。
return {
  init = [=[
package.loaded["__kogyoku_items_ctx"] = nil
local ctx = {
  items = {},          -- 已收集的道具原始记录（id/count/bag/seed）
  by_id = {},
  seeds = {},
  seed_by_id = {},
  seed_order = {},
  buildings = {},
  trees = {},          -- 已种植果树（crop.field_type == 3）
  crops = {},          -- 已种植农田作物（旱田 / 良田）
  farm_normal = 0,
  farm_fertile = 0,
  crop_setting_mask = -1,
  player_name = "",
  player_uid = "",
  player_lv = 0,
  home_lv = 0,
  stamina = nil,
  weekly = nil,
  market = nil,
  droplet_expire_at = 0,
  chunk = 10,
  accessories = {},       -- 装备位：guid / id / quality / level
  accessory_done = 0,
  accessory_list = nil,
  heroes = {},            -- 已拥有角色：id / level / star / rank
}
package.loaded["__kogyoku_items_ctx"] = ctx

-- 装备仓库走 C_AccessoryMgr，guid 列表一次取回，逐帧读字段。
if C_AccessoryMgr ~= nil then
  local okList, list = pcall(function() return C_AccessoryMgr:getAccessoryGuidList() end)
  if okList and list ~= nil then ctx.accessory_list = list end
end

local commonTpl, taskTpl = nil, nil
if type(L_GameTpl) == "table" then
  local ok, t = pcall(function() return L_GameTpl:getCommonItemTpl() end)
  if ok then commonTpl = t end
  local okTask, tt = pcall(function() return L_GameTpl:getTaskItemTpl() end)
  if okTask and tt ~= nil then taskTpl = tt end
end
ctx.common = commonTpl
ctx.task_tpl = taskTpl

local function add_item(id, count, source)
  id = tonumber(id) or 0
  count = tonumber(count) or 0
  if id <= 0 or count <= 0 then return end
  local rec = ctx.by_id[id]
  if not rec then
    rec = { id = id, count = 0, bag = 0, seed = 0 }
    ctx.by_id[id] = rec
    ctx.items[#ctx.items + 1] = rec
  end
  rec.count = rec.count + count
  if source == "bag" then rec.bag = rec.bag + count else rec.seed = rec.seed + count end
end

-- 1. 普通背包（C_BagMgr）
if C_BagMgr ~= nil then
  local okDict, dict = pcall(function() return C_BagMgr:getAllItem() end)
  if okDict and dict ~= nil then
    local okEnum, e = pcall(function() return dict:GetEnumerator() end)
    if okEnum and e ~= nil then
      while e:MoveNext() do
        local kv = e.Current
        local id = kv.Key
        local num = 0
        local okNum, value = pcall(function() return C_BagMgr:getItemNumByItemId(id) end)
        if okNum and type(value) == "number" then
          num = value
        else
          local okNum2, value2 = pcall(function() return C_BagMgr:getItemNum(id) end)
          if okNum2 and type(value2) == "number" then num = value2 end
        end
        if num > 0 then
          add_item(id, num, "bag")
          if (id == 100010 or id == 100011 or id == 100012) and kv.Value ~= nil then
            local okDT, dt = pcall(function() return kv.Value.deadTime end)
            if okDT and type(dt) == "number" and dt > 0 then
              dt = math.floor(dt)
              if ctx.droplet_expire_at == 0 or dt < ctx.droplet_expire_at then
                ctx.droplet_expire_at = dt
              end
            end
          end
        end
      end
      pcall(function() e:Dispose() end)
    end
  end
end

-- 1.2 元素微粒（700~708）在游戏里是货币，不在普通背包字典中，单独按货币读取并以道具记录输出。
if type(L_PlayerStore) == "table" then
  for pid = 700, 708 do
    local okP, pnum = pcall(function() return L_PlayerStore:getCurrencyNum(pid) end)
    if okP and type(pnum) == "number" and pnum > 0 then
      add_item(pid, math.floor(pnum), "bag")
      if ctx.by_id[pid] then ctx.by_id[pid].is_currency = true end
    end
  end
end

-- 1.5 任务道具背包（C_BagMgr:GetTaskPropDataList）
local function add_task_item(id, count)
  id = tonumber(id) or 0
  count = tonumber(count) or 0
  if id <= 0 or count <= 0 then return end
  if ctx.by_id[id] then
    ctx.by_id[id].is_task = true
    return
  end
  add_item(id, count, "bag")
  if ctx.by_id[id] then
    ctx.by_id[id].is_task = true
  end
end

if C_BagMgr ~= nil then
  local okTask, taskList = pcall(function() return C_BagMgr:GetTaskPropDataList() end)
  if okTask and taskList ~= nil then
    local okCnt, cnt = pcall(function() return taskList.Count end)
    if okCnt and type(cnt) == "number" then
      for i = 0, cnt - 1 do
        local it = taskList[i]
        if it ~= nil then
          local okId, tid = pcall(function() return it.itemId end)
          local okNum, tnum = pcall(function() return it.itemNum end)
          if okId and okNum then
            add_task_item(tid, tnum)
          end
        end
      end
    end
  end
end

table.sort(ctx.items, function(a, b) return a.id < b.id end)

-- 2. 耕作小屋种子仓库与田块数量（HomeStore.GetBuildDatas）
local function read_common_item(ci)
  if ci == nil then return 0, 0 end
  local id, num = 0, 0
  for _, k in ipairs({ "itemId", "itemid", "item_id", "id", "configId", "config_id" }) do
    local ok, v = pcall(function() return ci[k] end)
    if ok and type(v) == "number" and v > 0 then id = v; break end
  end
  for _, k in ipairs({ "itemNum", "itemnum", "item_num", "num", "count", "itemCount" }) do
    local ok, v = pcall(function() return ci[k] end)
    if ok and type(v) == "number" and v > 0 then num = v; break end
  end
  return id, num
end

local function num_of(obj, keys, default)
  for _, k in ipairs(keys) do
    local ok, v = pcall(function() return obj[k] end)
    if ok and type(v) == "number" then return v end
  end
  return default
end

-- HomeCropState 是 C# 枚举，tostring 形如 "GROW2: 3"。
local function state_num(v)
  if type(v) == "number" then return v end
  local n = tonumber(tostring(v or ""):match("(%d+)%s*$"))
  return n or 0
end

-- 协议缓存里每块已种植的地 field_type 都是 3，区分不了果树；真正的判据是
-- crop.homeBuildCropTreeData 非空（只有果树有，良田为 nil）。
local function tree_data_of(crop)
  if crop == nil then return nil end
  local ok, tree = pcall(function() return crop.homeBuildCropTreeData end)
  if ok and tree ~= nil then return tree end
  return nil
end

local function find_crop_info(guid)
  if type(L_HomeStore) ~= "table" or type(L_HomeStore.data) ~= "table" then return nil end
  local datas = L_HomeStore.data.buildingDatas
  if type(datas) ~= "table" then return nil end
  local bd = datas[guid]
  if bd == nil then bd = datas[tostring(guid)] end
  if bd == nil then
    for k, v in pairs(datas) do
      if tostring(k) == tostring(guid) then bd = v; break end
    end
  end
  if type(bd) == "table" and type(bd.crop_info) == "table" then
    return bd.crop_info
  end
  return nil
end

-- 果树与农田作物共用的采集逻辑：星级取种子表的 cropStar；收获明细优先取 drop_result / rewards。
local function collect_planted(b, guid, bid, cropInfo, tree, outList)
  local okCrop, crop = pcall(function() return b.crop end)
  if not okCrop or crop == nil then return end
  local seedId = num_of(crop, { "seedId", "seed_id" }, 0)
  if seedId <= 0 then return end

  local star, expireExp = 1, 0
  local okSeeds, seeds = pcall(function() return crop.tdHomeSeeds end)
  if okSeeds and seeds ~= nil then
    local okStar, v = pcall(function() return seeds.cropStar end)
    if okStar and type(v) == "number" and v > 0 then star = math.floor(v) end
  end
  if tree ~= nil then
    local okExp, v = pcall(function() return tree.curStarLevelExp end)
    if okExp and type(v) == "number" and v > 0 then expireExp = math.floor(v) end
  end

  local okState, rawState = pcall(function() return crop.state end)
  local harvest, harvestCount = {}, 0
  local function add_rewards(rewards)
    if type(rewards) ~= "table" then return end
    local count = 0
    local okCnt, c = pcall(function() return rewards.Count end)
    if okCnt and type(c) == "number" then count = c else count = #rewards end
    for i = 1, count do
      local okR, r = pcall(function() return rewards[i] end)
      if okR and r ~= nil then
        local id = num_of(r, { "itemid", "itemId", "item_id" }, 0)
        local n = num_of(r, { "itemnum", "itemNum", "item_num", "num" }, 0)
        if id > 0 and n > 0 then
          harvest[#harvest + 1] = { id = id, count = n }
          harvestCount = harvestCount + n
        end
      end
    end
  end
  if cropInfo ~= nil then
    for _, key in ipairs({ "dna_fruit_drop_result", "drop_result", "crop_drop_result" }) do
      local drop = cropInfo[key]
      if type(drop) == "table" then
        if type(drop.reward) == "table" then add_rewards(drop.reward.rewards) end
        if harvestCount <= 0 and type(drop.rewards) == "table" then add_rewards(drop.rewards) end
        if harvestCount <= 0 and type(drop.drop_ids) == "table" then harvestCount = #drop.drop_ids end
      end
      if harvestCount > 0 then break end
    end
    if harvestCount <= 0 and type(cropInfo.reward) == "table" then
      add_rewards(cropInfo.reward.rewards)
    end
  end
  if harvestCount <= 0 and type(tree) == "table" then
    local okList, list = pcall(function() return tree.dnaTreeFruitDropIdList end)
    if okList and list ~= nil then
      local okCnt, c = pcall(function() return list.Count end)
      if okCnt and type(c) == "number" then harvestCount = math.floor(c) end
    end
  end
  if harvestCount <= 0 and okSeeds and seeds ~= nil then
    local n = num_of(seeds, { "harvestNum", "harvestCount", "cropNum" }, 0)
    if n > 0 then harvestCount = math.floor(n) end
  end

  outList[#outList + 1] = {
    guid = guid,
    build_id = bid,
    seed_id = seedId,
    star = star,
    star_exp = expireExp,
    state = okState and state_num(rawState) or 0,
    state_start_time = num_of(crop, { "stateStartTime", "state_start_time" }, 0),
    state_finish_time = num_of(crop, { "finishTime", "stateFinishTime", "state_finish_time" }, 0),
    water_num = num_of(crop, { "waterNum", "water_num" }, 0),
    water_max = num_of(crop, { "waterMax", "water_max" }, 0),
    harvest = harvest,
    harvest_count = harvestCount,
  }
end

if type(L_HomeStore) == "table" then
  local okCs, cs = pcall(function() return L_HomeStore:getCsHomeStore() end)
  if okCs and cs ~= nil then
    local okCM, cm = pcall(function() return cs.cropModule end)
    if okCM and cm ~= nil then
      local okMask, mask = pcall(function() return cm.homeCropSetting end)
      if okMask and type(mask) == "number" and mask >= 0 then
        ctx.crop_setting_mask = math.floor(mask)
      end
    end
    -- 采集今日集市行情与明日预告（ExchangeModule._exchangeInfoData）
    pcall(function()
      local ex = cs.ExchangeModule
      if ex == nil then return end
      local bf = CS.System.Reflection.BindingFlags.Public | CS.System.Reflection.BindingFlags.NonPublic | CS.System.Reflection.BindingFlags.Instance
      local exTyp = ex:GetType()
      local fInfo = exTyp:GetField("_exchangeInfoData", bf)
      local info = fInfo and fInfo:GetValue(ex) or nil
      if info == nil then return end
      local tagTbl = CS.Azur.Gameplay.Table.TDHomeExchangeTagTable
      local evTbl = CS.Azur.Gameplay.Table.TDHomeExchangeEventTable
      local itemTbl = CS.Azur.Gameplay.Table.TDHomeExchangeItemTable

      local function resolve_tag_list(tagList)
        local names, seen = {}, {}
        if tagList == nil or tagTbl == nil then return names end
        local okCnt, cnt = pcall(function() return tagList.Count or tagList.Length or 0 end)
        if not okCnt or type(cnt) ~= "number" then return names end
        for i = 0, cnt - 1 do
          local okId, tid = pcall(function() return tagList[i] end)
          if okId and type(tid) == "number" and tid > 0 then
            local okTd, td = pcall(function() return tagTbl.GetData(tid) end)
            if okTd and td ~= nil and td.tagName ~= nil then
              local okS, s = pcall(function() return td.tagName:ToString() end)
              if okS and type(s) == "string" and s ~= "" and not seen[s] then
                seen[s] = true
                names[#names + 1] = s
              end
            end
          end
        end
        return names
      end

      local nowEvId = tonumber(info.NowEventId) or 0
      local nextEvId = tonumber(info.NextEventId) or 0
      local todayTags = resolve_tag_list(info.riseTags)
      if #todayTags == 0 and nowEvId > 0 and evTbl ~= nil then
        local okEv, ev = pcall(function() return evTbl.GetData(nowEvId) end)
        if okEv and ev ~= nil then
          todayTags = resolve_tag_list(ev.priceIncreaseTag)
        end
      end
      local tomorrowTags = {}
      if nextEvId > 0 and evTbl ~= nil then
        local okEv, ev = pcall(function() return evTbl.GetData(nextEvId) end)
        if okEv and ev ~= nil then
          tomorrowTags = resolve_tag_list(ev.priceIncreaseTag)
        end
      end

      local itemPrices = {}
      local itemPercents = {}
      local pctCounts = {}
      local pinfos = info.priceInfos
      if pinfos ~= nil and itemTbl ~= nil then
        local okCnt, cnt = pcall(function() return pinfos.Count or 0 end)
        if okCnt and type(cnt) == "number" then
          for i = 0, cnt - 1 do
            local okPi, pi = pcall(function() return pinfos[i] end)
            if okPi and pi ~= nil then
              local objId = tonumber(pi.objId) or 0
              local pct = tonumber(pi.priceChangePercent) or 0
              if objId > 0 and pct ~= 0 then
                local okIt, it = pcall(function() return itemTbl.GetData(objId) end)
                if okIt and it ~= nil then
                  local itemId = tonumber(it.itemId) or 0
                  local basePrice = tonumber(it.price) or 0
                  if itemId > 0 then
                    local key = tostring(math.floor(itemId))
                    local ipct = math.floor(pct + 0.5)
                    itemPercents[key] = ipct
                    if basePrice > 0 then
                      itemPrices[key] = math.floor(basePrice * (100 + pct) / 100 + 0.5)
                    end
                    if ipct > 0 then
                      pctCounts[ipct] = (pctCounts[ipct] or 0) + 1
                    end
                  end
                end
              end
            end
          end
        end
      end

      local bestPct, bestCnt = 0, 0
      for p, c in pairs(pctCounts) do
        if c > bestCnt or (c == bestCnt and p > bestPct) then
          bestPct, bestCnt = p, c
        end
      end
      local defaultMult = 1.35
      if bestPct > 0 then
        defaultMult = 1.0 + bestPct / 100.0
      end

      local refreshSec = 14400
      local fRef = exTyp:GetField("dayRefreshSecond", bf)
      if fRef ~= nil then
        local okR, rv = pcall(function() return fRef:GetValue(ex) end)
        if okR and type(rv) == "number" and rv >= 0 and rv < 86400 then
          refreshSec = math.floor(rv)
        end
      end
      local nowTs = math.floor(os.time())
      local marketDate = os.date("%Y-%m-%d", nowTs - refreshSec)

      if #todayTags > 0 or #tomorrowTags > 0 or next(itemPrices) ~= nil then
        ctx.market = {
          date = marketDate,
          now_event_id = math.floor(nowEvId),
          next_event_id = math.floor(nextEvId),
          today_tags = todayTags,
          tomorrow_tags = tomorrowTags,
          default_mult = defaultMult,
          item_prices = itemPrices,
          item_percents = itemPercents,
          collected_at = nowTs,
        }
      end
    end)
    local okBuilds, dict = pcall(function() return cs:GetBuildDatas() end)
    if okBuilds and dict ~= nil then
      local okEnum, e = pcall(function() return dict:GetEnumerator() end)
      if okEnum and e ~= nil then
        while e:MoveNext() do
          local b = e.Current.Value
          local bid = 0
          for _, bk in ipairs({ "buildId", "build_id", "id" }) do
            local okBid, vBid = pcall(function() return b[bk] end)
            if okBid and type(vBid) == "number" and vBid > 0 then bid = vBid; break end
          end
          local guid = 0
          for _, gk in ipairs({ "guid", "Guid", "buildGuid" }) do
            local okG, vG = pcall(function() return b[gk] end)
            if okG and type(vG) == "number" and vG > 0 then guid = vG; break end
          end
          -- 果树和良田共用 buildId（20331），只有带 crop.homeBuildCropTreeData 的才是果树。
          local cropInfo, treeData, isTree = nil, nil, false
          if guid > 0 then
            local okCrop, crop = pcall(function() return b.crop end)
            if okCrop then treeData = tree_data_of(crop) end
            cropInfo = find_crop_info(guid)
            isTree = treeData ~= nil
          end
          if bid == 20161 then
            ctx.farm_normal = ctx.farm_normal + 1
          elseif bid == 20331 and not isTree then
            ctx.farm_fertile = ctx.farm_fertile + 1
          end
          if isTree then
            collect_planted(b, guid, bid, cropInfo, treeData, ctx.trees)
          elseif bid == 20161 or bid == 20331 then
            collect_planted(b, guid, bid, cropInfo, nil, ctx.crops)
          end
          local okAuto, auto = pcall(function() return b.auto end)
          if okAuto and auto ~= nil then
            local okSeeds, seeds = pcall(function() return auto.seeds end)
            if okSeeds and seeds ~= nil then
              local okCnt, cnt = pcall(function() return seeds.Count end)
              if okCnt and type(cnt) == "number" and cnt > 0 then
                for i = 0, cnt - 1 do
                  local okItem, ci = pcall(function() return seeds[i] end)
                  if okItem and ci ~= nil then
                    local sid, snum = read_common_item(ci)
                    if sid > 0 and snum > 0 then
                      add_item(sid, snum, "seed")
                      if not ctx.seed_by_id[sid] then
                        ctx.seed_order = ctx.seed_order or {}
                        ctx.seed_order[#ctx.seed_order + 1] = sid
                      end
                      ctx.seed_by_id[sid] = (ctx.seed_by_id[sid] or 0) + snum
                    end
                  end
                end
              end
            end
          end
        end
        pcall(function() e:Dispose() end)
      end
    end
  end
end

-- 3. 家园建筑库存
if type(L_HomeStore) == "table" and type(L_HomeStore.data) == "table" and type(L_HomeStore.data.buildingBag) == "table" then
  for bid, bdata in pairs(L_HomeStore.data.buildingBag) do
    local id = tonumber(bdata.build_id or bid) or 0
    local total = tonumber(bdata.total_num) or 0
    local used = tonumber(bdata.used_num) or 0
    if id > 0 and (total > 0 or used > 0) then
      ctx.buildings[#ctx.buildings + 1] = {
        id = id, total = total, used = used, available = math.max(0, total - used),
      }
    end
  end
end
table.sort(ctx.buildings, function(a, b) return a.id < b.id end)

-- 4. 玩家与家园等级
if type(L_PlayerStore) == "table" then
  local okU, uid = pcall(function() return L_PlayerStore:getPlayerId() end)
  if okU and uid ~= nil and tostring(uid) ~= "0" then
    ctx.player_uid = tostring(uid)
    if type(L_PlayerManager) == "table" and type(L_PlayerManager.EncodePlayerUid) == "function" then
      local okE, eu = pcall(function() return L_PlayerManager:EncodePlayerUid(uid) end)
      if not okE or eu == nil or tostring(eu) == "0" or tostring(eu) == "" then
        okE, eu = pcall(function() return L_PlayerManager:EncodePlayerUid() end)
      end
      if okE and eu ~= nil and tostring(eu) ~= "0" and tostring(eu) ~= "" then
        ctx.player_uid = tostring(eu)
      end
    end
  end
  local okN, name = pcall(function() return L_PlayerStore:getPlayerName() end)
  if okN and type(name) == "string" then ctx.player_name = name end
  local okL, lv = pcall(function() return L_PlayerStore:getLv() end)
  if okL and type(lv) == "number" then ctx.player_lv = math.floor(lv) end
  local okB, base = pcall(function() return L_PlayerStore:getPlayerBaseInfo() end)
  if okB and type(base) == "table" and type(base.home_lv) == "number" then
    ctx.home_lv = math.floor(base.home_lv)
  end
  local okSt, stamVal = pcall(function() return L_PlayerStore:getCurrencyNum(3) end)
  if okSt and type(stamVal) == "number" then
    local stamMax = 300
    if type(L_GameTpl) == "table" and ctx.player_lv > 0 then
      local okPT, pt = pcall(function() return L_GameTpl:getPlayerLevelTpl() end)
      if okPT and pt ~= nil then
        local okTpl, row = pcall(function() return pt:getTplById(ctx.player_lv) end)
        if okTpl and row ~= nil then
          local okM, mv = pcall(function() return row.stamina end)
          if okM and type(mv) == "number" and mv > 0 then stamMax = math.floor(mv) end
        end
      end
    end
    local collectedAt = (type(os) == "table" and type(os.time) == "function") and os.time() or 0
    local serverNow = collectedAt
    if type(L_TimeUtil) == "table" and type(L_TimeUtil.getServerTime) == "function" then
      local okST, stVal = pcall(function() return L_TimeUtil.getServerTime() end)
      if okST and type(stVal) == "number" and stVal > 0 then serverNow = stVal end
    end
    local elapsed, interval = 0, 360
    if type(L_PlayerStore.staminaTimer) == "table" then
      local d = L_PlayerStore.staminaTimer.duration
      if type(d) == "number" and d > 0 then interval = math.floor(d) end
    end
    local okLast, lastRecoverTs = pcall(function() return L_PlayerStore:getCurrencyNum(200030) end)
    if okLast and type(lastRecoverTs) == "number" and lastRecoverTs > 0 and serverNow >= lastRecoverTs then
      elapsed = serverNow - lastRecoverTs
    elseif type(L_PlayerStore.staminaTimer) == "table" then
      local c = L_PlayerStore.staminaTimer.consume
      if type(c) == "number" and c >= 0 then elapsed = c end
    end
    ctx.stamina = {
      current = math.floor(stamVal),
      max = stamMax,
      recover_elapsed = elapsed,
      recover_interval = interval,
      collected_at = collectedAt,
      droplet_expire_at = ctx.droplet_expire_at or 0,
    }
  end

  -- 4.1 周常与周期进度（周本、出售硬币上限、危机讨伐钥石、轮换深渊周期）
  local function cur_num(cid)
    local ok, v = pcall(function() return L_PlayerStore:getCurrencyNum(cid) end)
    if ok and type(v) == "number" and v >= 0 then return math.floor(v) end
    return 0
  end
  local function parse_ymdhms(s)
    if type(s) ~= "string" then return 0 end
    local y, m, d, hh, mm, ss = s:match("^(%d%d%d%d)(%d%d)(%d%d)%-(%d%d)(%d%d)(%d%d)$")
    if not y then return 0 end
    if type(os) ~= "table" or type(os.time) ~= "function" then return 0 end
    local ok, ts = pcall(os.time, {
      year = tonumber(y), month = tonumber(m), day = tonumber(d),
      hour = tonumber(hh), min = tonumber(mm), sec = tonumber(ss),
    })
    if ok and type(ts) == "number" then return math.floor(ts) end
    return 0
  end

  local nowTs = (type(os) == "table" and type(os.time) == "function") and os.time() or 0
  local sellIncome, sellLimit, sellValid = 0, 10000000, false
  if type(L_HomeStore) == "table" then
    pcall(function()
      local csHome = L_HomeStore:getCsHomeStore()
      local ex = csHome and csHome.ExchangeModule
      if ex ~= nil then
        local lim = ex.weekLimitIncome
        if type(lim) == "number" and lim > 0 then sellLimit = math.floor(lim) end
        local box = ex.ExchangeBoxData
        if box ~= nil then
          if type(box.weekIncome) == "number" and box.weekIncome >= 0 then
            sellIncome = math.floor(box.weekIncome)
          end
          if type(box.IsValid) == "boolean" then
            sellValid = box.IsValid
          end
        end
      end
    end)
  end

  local abyssStart, abyssEnd, abyssStar, abyssStarMax = 0, 0, 0, 21
  pcall(function()
    local sm = CS.Lens.Gameplay.UI.StoreManager.Instance
    if sm ~= nil then
      local BF = CS.System.Reflection.BindingFlags
      local f = sm:GetType():GetField("m_typeDict", BF.Public | BF.NonPublic | BF.Instance)
      local dict = f and f:GetValue(sm)
      local ab = nil
      if dict ~= nil then
        local e = dict:GetEnumerator()
        local fallback = nil
        while e:MoveNext() do
          local key = tostring(e.Current.Key)
          if key == "Azur.Gameplay.UI.AbbysStore" then
            ab = e.Current.Value
            break
          elseif fallback == nil and key:find("AbbysStore", 1, true) then
            fallback = e.Current.Value
          end
        end
        if ab == nil then ab = fallback end
        pcall(function() e:Dispose() end)
      end
      if ab ~= nil then
        local okCfg, cfg = pcall(function() return ab:GetRotateModeTimeCfg() end)
        if okCfg and cfg ~= nil then
          local st = parse_ymdhms(cfg.startTime)
          local et = parse_ymdhms(cfg.endTime)
          if st > 0 then abyssStart = st end
          if et > 0 then abyssEnd = et end
        end
        local okAll, curStar = pcall(function() return ab:OnGetCurrentModeLevelAllStarNum(3) end)
        if okAll and type(curStar) == "number" and curStar >= 0 then
          abyssStar = math.floor(curStar)
        end
        local okAvail, maxStar = pcall(function() return ab:OnGetModeAvailableStarNum(3) end)
        if okAvail and type(maxStar) == "number" and maxStar > 0 then
          abyssStarMax = math.floor(maxStar)
        end
      end
    end
  end)

  local function catalog_obtain_count(pid)
    if type(L_CatalogStore) ~= "table" then return -1 end
    local ok, c = pcall(function() return L_CatalogStore:getPetCatalogByPetId(pid) end)
    if ok and type(c) == "table" and type(c.obtainCount) == "number" then
      return math.floor(c.obtainCount)
    end
    return -1
  end

  local crisisKeyMax, crisisBrightKeyMax, weeklyBossMax = 10, 5, 3
  if type(L_GameTpl) == "table" then
    pcall(function()
      local gt = L_GameTpl:getGameConstTpl()
      if gt and type(gt.data) == "table" then
        for _, row in pairs(gt.data) do
          if type(row) == "table" then
            if row.title == "DUNGEON_ADMISSION_FEE_LIMIT" and type(row.value) == "string" then
              local _, lim = row.value:match("^(%d+)|(%d+)$")
              if tonumber(lim) and tonumber(lim) > 0 then crisisKeyMax = math.floor(tonumber(lim)) end
            elseif row.title == "SPECIAL_DUNGEON_ADMISSION_FEE_LIMIT" and type(row.value) == "string" then
              local _, lim = row.value:match("^(%d+)|(%d+)$")
              if tonumber(lim) and tonumber(lim) > 0 then crisisBrightKeyMax = math.floor(tonumber(lim)) end
            elseif row.title == "Weeklychallengetimes" and tonumber(row.value) and tonumber(row.value) > 0 then
              weeklyBossMax = math.floor(tonumber(row.value))
            end
          end
        end
      end
    end)
  end

  ctx.weekly = {
    home_sell_income = sellIncome,
    home_sell_limit = sellLimit,
    home_sell_valid = sellValid,
    weekly_boss_remain = cur_num(104),
    weekly_boss_max = weeklyBossMax,
    resonance_crystal = cur_num(2001),
    crisis_key = cur_num(411),
    crisis_key_max = crisisKeyMax,
    crisis_bright_key = cur_num(412),
    crisis_bright_key_max = crisisBrightKeyMax,
    abyss_start_at = abyssStart,
    abyss_end_at = abyssEnd,
    abyss_star = abyssStar,
    abyss_star_max = abyssStarMax,
    nebula_obtain_count = catalog_obtain_count(500220),
    velvet_obtain_count = catalog_obtain_count(500313),
    collected_at = nowTs,
  }
  ctx.currencies = {
    home_coin = cur_num(103),
    yuni = cur_num(2),
    rainbow_crystal = cur_num(1),
    star_rainbow = cur_num(901),
    collected_at = nowTs,
  }
end

return "ready"
]=],

  batch = [=[
local ctx = package.loaded["__kogyoku_items_ctx"]
if type(ctx) ~= "table" then return "采集上下文丢失" end
local common = ctx.common
local task_tpl = ctx.task_tpl
ctx.done = ctx.done or 0
ctx.details = ctx.details or {}

local function lang_text(v)
  local ok, str = pcall(tostring, v)
  if not ok or str == nil then return "" end
  str = str:gsub(": %-?%d+$", "")
  if str == "" or str:sub(1, 1) == ":" then return "" end
  return str
end

local function pick(row, key)
  local ok, v = pcall(function() return row[key] end)
  if ok then return v end
  return nil
end

local clock_fn = type(os) == "table" and os.clock or nil
local batch_start = clock_fn and clock_fn() or 0
local BUDGET = 0.0025
local item_tpl_cache = package.loaded["__kogyoku_item_tpl_cache"]
if type(item_tpl_cache) ~= "table" then
  item_tpl_cache = {}
  package.loaded["__kogyoku_item_tpl_cache"] = item_tpl_cache
end
local last = math.min(ctx.done + ctx.chunk, #ctx.items)
local done_until = ctx.done
for i = ctx.done + 1, last do
  done_until = i
  local rec = ctx.items[i]
  local cache_key = (rec.is_task and "t:" or "c:") .. tostring(rec.id)
  local cached = item_tpl_cache[cache_key]
  if type(cached) == "table" then
    rec.name = cached.name
    rec.bag_type = cached.bag_type
    rec.item_type = cached.item_type
    rec.rarity = cached.rarity
    if cached.detail ~= nil then
      ctx.details[tostring(rec.id)] = cached.detail
    end
  else
    rec.name, rec.bag_type, rec.item_type, rec.rarity = "", 0, 0, 0
    local det = nil
    local okRow, row = false, nil
    if common ~= nil and not rec.is_task and not rec.is_currency then
      okRow, row = pcall(common.getTplById, common, rec.id)
    end
    if rec.is_currency then
      local okCT, ctpl = pcall(function() return L_GameTpl:getCurrencyTpl() end)
      if okCT and ctpl ~= nil then
        local okCR, crow = pcall(ctpl.getTplById, ctpl, rec.id)
        if okCR and crow ~= nil then
          local okN, nm = pcall(function() return ctpl:getName(crow) end)
          if okN and type(nm) == "string" then rec.name = nm end
          local function ctext(getter, key)
            local okG, g = pcall(function() return ctpl[getter](ctpl, crow) end)
            if okG and type(g) == "string" and g ~= "" then return g end
            return lang_text(pick(crow, key))
          end
          det = {
            name = rec.name,
            desc = ctext("getDesc", "desc"),
            special_desc = ctext("getSpecialDesc", "specialDesc"),
            icon = lang_text(pick(crow, "icon")),
            sub_type = 0,
          }
          ctx.details[tostring(rec.id)] = det
        end
      end
    elseif okRow and row ~= nil then
      local okName, name = pcall(function() return common:getName(row) end)
      if okName and type(name) == "string" then rec.name = name end
      local okBag, bagType = pcall(function() return common:getBagType(row) end)
      if okBag and type(bagType) == "number" then rec.bag_type = bagType end
      local okType, itemType = pcall(function() return common:getType(row) end)
      if okType and type(itemType) == "number" then rec.item_type = itemType end
      local okRarity, rarity = pcall(function() return common:getRarity(row) end)
      if okRarity and type(rarity) == "number" then rec.rarity = rarity end
      local subType = tonumber(pick(row, "subType")) or 0
      det = {
        name = rec.name,
        desc = lang_text(pick(row, "desc")),
        special_desc = lang_text(pick(row, "specialDesc")),
        icon = lang_text(pick(row, "icon")),
        sub_type = subType,
      }
      ctx.details[tostring(rec.id)] = det
    elseif task_tpl ~= nil then
      local okTRow, trow = pcall(task_tpl.getTplById, task_tpl, rec.id)
      if okTRow and trow ~= nil then
        local okName, name = pcall(function() return task_tpl:getName(trow) end)
        if okName and type(name) == "string" and name ~= "" then
          rec.name = name
        else
          local okN2, n2 = pcall(function() return task_tpl:_getName(trow) end)
          rec.name = (okN2 and type(n2) == "string" and n2 ~= "") and n2 or lang_text(pick(trow, "name"))
        end
        local okBag, bagType = pcall(function() return task_tpl:getBagType(trow) end)
        if okBag and type(bagType) == "number" and bagType > 0 then
          rec.bag_type = bagType
        else
          local okB2, b2 = pcall(function() return task_tpl:_getBagtype(trow) end)
          rec.bag_type = (okB2 and type(b2) == "number" and b2 > 0) and b2 or (tonumber(pick(trow, "bagType")) or 5)
        end
        local okRarity, rarity = pcall(function() return task_tpl:getRarity(trow) end)
        if okRarity and type(rarity) == "number" then
          rec.rarity = rarity
        else
          local okR2, r2 = pcall(function() return task_tpl:_getRarity(trow) end)
          rec.rarity = (okR2 and type(r2) == "number") and r2 or (tonumber(pick(trow, "rarity")) or 0)
        end
        local okDesc, desc = pcall(function() return task_tpl:_getDesc(trow) end)
        local okSDesc, sdesc = pcall(function() return task_tpl:_getSpecialdesc(trow) end)
        local okIcon, icon = pcall(function() return task_tpl:_getIcon(trow) end)
        det = {
          name = rec.name,
          desc = (okDesc and type(desc) == "string") and desc or lang_text(pick(trow, "desc")),
          special_desc = (okSDesc and type(sdesc) == "string") and sdesc or lang_text(pick(trow, "specialDesc")),
          icon = (okIcon and type(icon) == "string") and icon or lang_text(pick(trow, "icon")),
          sub_type = 0,
        }
        ctx.details[tostring(rec.id)] = det
      end
    end
    if rec.is_task and rec.bag_type == 0 then
      rec.bag_type = 5
    end
    if common ~= nil or task_tpl ~= nil then
      item_tpl_cache[cache_key] = {
        name = rec.name,
        bag_type = rec.bag_type,
        item_type = rec.item_type,
        rarity = rec.rarity,
        detail = det,
      }
    end
  end
  if clock_fn and (clock_fn() - batch_start) >= BUDGET then
    break
  end
end
ctx.done = done_until
if done_until < #ctx.items then return "more" end

-- 装备位：每次最多读 25 件，且受本帧时间预算约束，避免触发宿主 100ms 超时。
if ctx.accessory_list ~= nil then
  local read = 0
  while ctx.accessory_done < ctx.accessory_list.Count and read < 25 do
    if clock_fn and (clock_fn() - batch_start) >= BUDGET then
      break
    end
    local guid = ctx.accessory_list[ctx.accessory_done]
    ctx.accessory_done = ctx.accessory_done + 1
    read = read + 1
    local ok, item = pcall(function() return C_AccessoryMgr:getAccessory(guid) end)
    if ok and item ~= nil then
      ctx.accessories[#ctx.accessories + 1] = {
        guid = guid,
        id = item.accessoryId,
        quality = item.quality,
        level = item.level,
        grade = item.grade,
        rarity = item.rarity,
        locked = item.bLock and 1 or 0,
        equip_hero = tostring(item.wearHero),
      }
    end
  end
  if ctx.accessory_done < ctx.accessory_list.Count then return "more" end
end

-- 角色列表：从 L_HeroStore 采集已拥有角色及其等级/星级/阶数（通常二十余名，单帧耗时极短）。
if type(L_HeroStore) == "table" and not ctx.heroes_done then
  ctx.heroes_done = true
  local seen = {}
  local function record_hero(h)
    if h == nil then return end
    local cid = 0
    for _, k in ipairs({ "configId", "heroId", "id" }) do
      local ok, v = pcall(function() return h[k] end)
      if ok and type(v) == "number" and v > 0 then cid = math.floor(v); break end
    end
    if cid <= 0 then return end
    local lv, star, rank, grade = 0, 0, 0, 0
    local okL, vL = pcall(function() return h.lv or h.level end)
    if okL and type(vL) == "number" then lv = math.floor(vL) end
    local okS, vS = pcall(function() return h.heroStar or h.star end)
    if okS and type(vS) == "number" then star = math.floor(vS) end
    local okR, vR = pcall(function() return h.heroRank or h.rank end)
    if okR and type(vR) == "number" then rank = math.floor(vR) end
    local okG, vG = pcall(function() return h.heroGrade or h.grade end)
    if okG and type(vG) == "number" then grade = math.floor(vG) end
    local id = tostring(cid)
    local prev = seen[id]
    if prev then
      if lv > prev.level then
        prev.level, prev.star, prev.rank, prev.grade = lv, star, rank, grade
      end
      return
    end
    local rec = { id = id, level = lv, star = star, rank = rank, grade = grade }
    seen[id] = rec
    ctx.heroes[#ctx.heroes + 1] = rec
  end

  local function read_hero_map(src)
    if src == nil then return false end
    if type(src) == "table" then
      local any = false
      for _, v in pairs(src) do
        record_hero(v)
        any = true
      end
      return any
    end
    local okE, e = pcall(function() return src:GetEnumerator() end)
    if okE and e ~= nil then
      local any = false
      while e:MoveNext() do
        record_hero(e.Current.Value)
        any = true
      end
      pcall(function() e:Dispose() end)
      return any
    end
    return false
  end

  local okAll, all = pcall(function() return L_HeroStore:getAllHero() end)
  if not (okAll and read_hero_map(all)) then
    local okCs, cs = pcall(function() return L_HeroStore:getCsHeroStore() end)
    if okCs and cs ~= nil then
      local okDic, dic = pcall(function() return cs.heroDic end)
      if not (okDic and read_hero_map(dic)) then
        local okDic2, dic2 = pcall(function() return cs:get_heroDic() end)
        if okDic2 then read_hero_map(dic2) end
      end
    end
  end
  table.sort(ctx.heroes, function(a, b) return a.id < b.id end)
end
return "done"
]=],

  finish = [=[
local ctx = package.loaded["__kogyoku_items_ctx"]
if type(ctx) ~= "table" then return "采集上下文丢失" end

local clock_fn = type(os) == "table" and os.clock or nil
local frame_start = clock_fn and clock_fn() or 0
local BUDGET = 0.0025
local function over_budget()
  return clock_fn ~= nil and (clock_fn() - frame_start) >= BUDGET
end

local function json_str(s)
  s = tostring(s)
  s = s:gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", "\\n"):gsub("\r", "\\r"):gsub("\t", "\\t")
  s = s:gsub("[%z\1-\31]", function(c) return string.format("\\u%04x", string.byte(c)) end)
  return '"' .. s .. '"'
end

local function json_val(v)
  local tv = type(v)
  if tv == "nil" then return "null"
  elseif tv == "boolean" then return v and "true" or "false"
  elseif tv == "number" then
    if v ~= v or v == math.huge or v == -math.huge then return "0" end
    if math.floor(v) == v and math.abs(v) < 9e15 then return string.format("%d", v) end
    return tostring(v)
  elseif tv == "string" then return json_str(v)
  elseif tv == "table" then
    local n, is_arr = 0, true
    for k in pairs(v) do
      n = n + 1
      if type(k) ~= "number" or k < 1 or math.floor(k) ~= k then is_arr = false end
    end
    if is_arr and n > 0 then
      for i = 1, n do if v[i] == nil then is_arr = false; break end end
    end
    local parts = {}
    if is_arr then
      for i = 1, n do parts[#parts + 1] = json_val(v[i]) end
      return "[" .. table.concat(parts, ",") .. "]"
    end
    -- 空表按字典输出；本采集器的对象字段都是 map 或已排序数组。
    local keys = {}
    for k in pairs(v) do
      if type(v[k]) ~= "function" and type(v[k]) ~= "userdata" then keys[#keys + 1] = k end
    end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    for i = 1, #keys do
      local k = keys[i]
      parts[#parts + 1] = json_str(tostring(k)) .. ":" .. json_val(v[k])
    end
    return "{" .. table.concat(parts, ",") .. "}"
  end
  return json_str(tostring(v))
end

local detail_json_cache = package.loaded["__kogyoku_item_detail_json"]
if type(detail_json_cache) ~= "table" then
  detail_json_cache = {}
  package.loaded["__kogyoku_item_detail_json"] = detail_json_cache
end

-- 分帧序列化 item_details（按物品 ID 复用已序列化片段，避免 125KB 字典单帧卡顿）。
local det_state = ctx.det_state
if type(det_state) ~= "table" then
  local det_keys = {}
  for k in pairs(ctx.details or {}) do det_keys[#det_keys + 1] = tostring(k) end
  table.sort(det_keys)
  det_state = { keys = det_keys, idx = 1, parts = {} }
  ctx.det_state = det_state
end
if det_state.idx <= #det_state.keys then
  local details = ctx.details or {}
  local keys = det_state.keys
  local parts = det_state.parts
  local n = #keys
  while det_state.idx <= n do
    local k = keys[det_state.idx]
    det_state.idx = det_state.idx + 1
    local entry = detail_json_cache[k]
    if type(entry) ~= "string" then
      local val = details[k]
      entry = json_str(k) .. ":" .. json_val(val)
      detail_json_cache[k] = entry
      parts[#parts + 1] = entry
      if over_budget() and det_state.idx <= n then return "more" end
    else
      parts[#parts + 1] = entry
    end
  end
  det_state.json = "{" .. table.concat(parts, ",") .. "}"
  if over_budget() then return "more" end
elseif det_state.json == nil then
  det_state.json = "{}"
end

local seeds = {}
local seed_seen = {}
local function append_seed_slot(id)
  local count = ctx.seed_by_id[id]
  if not count or count <= 0 or seed_seen[id] then return end
  seed_seen[id] = true
  local meta
  for _, rec in ipairs(ctx.items) do
    if rec.id == id then meta = rec; break end
  end
  seeds[#seeds + 1] = {
    id = id,
    slot = #seeds + 1,
    name = meta and meta.name or "",
    count = count,
    bag_type = meta and meta.bag_type or 0,
    item_type = meta and meta.item_type or 0,
    rarity = meta and meta.rarity or 0,
  }
end
-- 优先按游戏内 b.auto.seeds 的真实槽位顺序输出，保证与游戏种子仓库顺序完全一致。
for _, id in ipairs(ctx.seed_order or {}) do
  append_seed_slot(id)
end
local extra_ids = {}
for id, _ in pairs(ctx.seed_by_id) do
  if not seed_seen[id] then extra_ids[#extra_ids + 1] = id end
end
table.sort(extra_ids)
for _, id in ipairs(extra_ids) do
  append_seed_slot(id)
end

-- 果树：名称优先取首个果实，其次种子名（去掉「种子」后缀）。
local function item_name(id)
  if id <= 0 then return "" end
  local detail = ctx.details and ctx.details[tostring(id)]
  if type(detail) == "table" and detail.name ~= "" then return detail.name end
  local rec = ctx.by_id and ctx.by_id[id]
  if rec and rec.name ~= "" then return rec.name end
  local common = ctx.common
  if common ~= nil then
    local okRow, row = pcall(common.getTplById, common, id)
    if okRow and row ~= nil then
      local okName, name = pcall(function() return common:getName(row) end)
      if okName and type(name) == "string" then return name end
    end
  end
  return ""
end

-- 果树名必须取种子表的 cropName（星语果树 / 因子果树 / 源脉果树），
-- 不能从首个果实推导：同一棵树可能掉多种果实，果实名还带「微甜 / 青涩的」品质前缀。
local function read_tpl_name(tpl, row)
  for _, fn in ipairs({ "getCropName", "getName", "getTitle" }) do
    if type(tpl[fn]) == "function" then
      local ok, name = pcall(function() return tpl[fn](tpl, row) end)
      if ok and type(name) == "string" and name ~= "" then return name end
    end
  end
  local ok, name = pcall(function() return row.cropName end)
  if ok and type(name) == "string" and name ~= "" then return name end
  return ""
end

local function seed_crop_name(seed_id)
  if seed_id <= 0 or type(L_GameTpl) ~= "table" then return "" end
  local tpl = ctx.seed_tpl
  if tpl == nil then
    local function usable(t)
      if type(t) ~= "table" or type(t.getTplById) ~= "function" then return false end
      local ok, row = pcall(t.getTplById, t, seed_id)
      if not ok or type(row) ~= "table" then return false end
      local okName, name = pcall(function() return row.cropName end)
      return okName and name ~= nil and (type(t.getCropName) == "function" or type(t.getName) == "function")
    end
    for _, method in ipairs({ "getHomeSeedsTpl", "getHomeSeedTpl", "getSeedsTpl", "getSeedTpl" }) do
      if type(L_GameTpl[method]) == "function" then
        local ok, t = pcall(function() return L_GameTpl[method](L_GameTpl) end)
        if ok and usable(t) then tpl = t; break end
      end
    end
    if tpl == nil then
      -- 不同版本 L_GameTpl 的 getter 名字可能不一样，按「能按 seed_id 查到带 cropName 的行」兜底发现。
      local names, seen = {}, {}
      local mt = getmetatable(L_GameTpl)
      local sources = { L_GameTpl }
      if mt ~= nil and type(mt.__index) == "table" then sources[#sources + 1] = mt.__index end
      for _, src in ipairs(sources) do
        for k, v in pairs(src) do
          if type(k) == "string" and type(v) == "function" and not seen[k] and k:sub(1, 3) == "get" and k:sub(-3) == "Tpl" then
            seen[k] = true
            names[#names + 1] = k
          end
        end
      end
      table.sort(names)
      for _, method in ipairs(names) do
        local ok, t = pcall(function() return L_GameTpl[method](L_GameTpl) end)
        if ok and usable(t) then tpl = t; break end
      end
    end
    ctx.seed_tpl = tpl or false
    tpl = ctx.seed_tpl
  end
  if tpl == false then return "" end
  local okRow, row = pcall(tpl.getTplById, tpl, seed_id)
  if not okRow or type(row) ~= "table" then return "" end
  return read_tpl_name(tpl, row)
end

local function seed_plot_count(seed_id)
  if seed_id <= 0 or type(ctx.seed_tpl) ~= "table" then return 1 end
  local okRow, row = pcall(ctx.seed_tpl.getTplById, ctx.seed_tpl, seed_id)
  if not okRow or type(row) ~= "table" then return 1 end
  local okSz, sz = pcall(function() return row.homeItemSize end)
  if okSz and type(sz) == "table" then
    local w, h = tonumber(sz[1]) or 0, tonumber(sz[2]) or 0
    if w >= 2 and h >= 2 then
      return math.max(1, math.floor((w / 2) * (h / 2) + 0.5))
    end
  end
  return 1
end

local function build_planted_entries(rawList, isTree)
  local res = {}
  for _, entry in ipairs(rawList or {}) do
    local harvest = {}
    local first = ""
    for _, item in ipairs(entry.harvest or {}) do
      local name = item_name(item.id)
      if first == "" then first = name end
      harvest[#harvest + 1] = { id = item.id, name = name, count = item.count }
    end
    -- 先查种子表；查不到再退回种子名，最后才用果实名兜底。
    local name = seed_crop_name(entry.seed_id)
    if name == "" then
      name = item_name(entry.seed_id):gsub("种子$", "")
      if isTree and name ~= "" and not name:match("树$") then name = name .. "树" end
    end
    if name == "" then
      name = first
      if isTree and name ~= "" then name = name:gsub("果$", "果树") end
    end
    res[#res + 1] = {
      guid = entry.guid,
      build_id = entry.build_id,
      seed_id = entry.seed_id,
      name = name,
      star = entry.star,
      star_exp = entry.star_exp,
      plot_count = isTree and seed_plot_count(entry.seed_id) or 1,
      state = entry.state,
      state_start_time = entry.state_start_time,
      state_finish_time = entry.state_finish_time,
      water_num = entry.water_num,
      water_max = entry.water_max,
      harvest = harvest,
      harvest_count = entry.harvest_count,
    }
  end
  return res
end

local trees = build_planted_entries(ctx.trees, true)
local crops = build_planted_entries(ctx.crops, false)

local out = {}
out[#out + 1] = "{"
out[#out + 1] = '  "schema": 4,'
out[#out + 1] = '  "player_uid": ' .. json_str(ctx.player_uid) .. ","
out[#out + 1] = '  "player_name": ' .. json_str(ctx.player_name) .. ","
out[#out + 1] = '  "player_lv": ' .. ctx.player_lv .. ","
out[#out + 1] = '  "home_lv": ' .. ctx.home_lv .. ","
if ctx.stamina ~= nil then
  out[#out + 1] = string.format(
    '  "stamina": {"current": %d, "max": %d, "recover_elapsed": %.3f, "recover_interval": %d, "collected_at": %d, "droplet_expire_at": %d},',
    ctx.stamina.current, ctx.stamina.max, ctx.stamina.recover_elapsed, ctx.stamina.recover_interval, ctx.stamina.collected_at, ctx.stamina.droplet_expire_at or 0)
end
if ctx.weekly ~= nil then
  out[#out + 1] = string.format(
    '  "weekly": {"home_sell_income": %d, "home_sell_limit": %d, "home_sell_valid": %s, "weekly_boss_remain": %d, "weekly_boss_max": %d, "resonance_crystal": %d, "crisis_key": %d, "crisis_key_max": %d, "crisis_bright_key": %d, "crisis_bright_key_max": %d, "abyss_start_at": %d, "abyss_end_at": %d, "abyss_star": %d, "abyss_star_max": %d, "nebula_obtain_count": %d, "velvet_obtain_count": %d, "collected_at": %d},',
    ctx.weekly.home_sell_income, ctx.weekly.home_sell_limit, ctx.weekly.home_sell_valid and "true" or "false",
    ctx.weekly.weekly_boss_remain, ctx.weekly.weekly_boss_max, ctx.weekly.resonance_crystal,
    ctx.weekly.crisis_key, ctx.weekly.crisis_key_max, ctx.weekly.crisis_bright_key, ctx.weekly.crisis_bright_key_max,
    ctx.weekly.abyss_start_at, ctx.weekly.abyss_end_at, ctx.weekly.abyss_star, ctx.weekly.abyss_star_max,
    ctx.weekly.nebula_obtain_count, ctx.weekly.velvet_obtain_count,
    ctx.weekly.collected_at)
end
if ctx.currencies ~= nil then
  out[#out + 1] = string.format(
    '  "currencies": {"home_coin": %d, "yuni": %d, "rainbow_crystal": %d, "star_rainbow": %d, "collected_at": %d},',
    ctx.currencies.home_coin, ctx.currencies.yuni, ctx.currencies.rainbow_crystal,
    ctx.currencies.star_rainbow, ctx.currencies.collected_at)
end
out[#out + 1] = '  "item_count": ' .. #ctx.items .. ","
out[#out + 1] = '  "seed_warehouse_count": ' .. #seeds .. ","
out[#out + 1] = '  "home_building_count": ' .. #ctx.buildings .. ","
out[#out + 1] = '  "items": ['
for i = 1, #ctx.items do
  local it = ctx.items[i]
  local comma = (i < #ctx.items) and "," or ""
  out[#out + 1] = string.format(
    '    {"id": %d, "name": %s, "count": %d, "bag_count": %d, "seed_warehouse_count": %d, "bag_type": %d, "item_type": %d, "rarity": %d}%s',
    it.id, json_str(it.name or ""), it.count, it.bag, it.seed, it.bag_type or 0, it.item_type or 0, it.rarity or 0, comma)
end
out[#out + 1] = "  ],"
out[#out + 1] = '  "seed_warehouse": ['
for i = 1, #seeds do
  local sw = seeds[i]
  local comma = (i < #seeds) and "," or ""
  out[#out + 1] = string.format(
    '    {"id": %d, "slot": %d, "name": %s, "count": %d, "bag_type": %d, "item_type": %d, "rarity": %d}%s',
    sw.id, sw.slot or i, json_str(sw.name), sw.count, sw.bag_type, sw.item_type, sw.rarity, comma)
end
out[#out + 1] = "  ],"
out[#out + 1] = '  "home_buildings": ['
for i = 1, #ctx.buildings do
  local b = ctx.buildings[i]
  local comma = (i < #ctx.buildings) and "," or ""
  out[#out + 1] = string.format('    {"id": %d, "total": %d, "used": %d, "available": %d}%s',
    b.id, b.total, b.used, b.available, comma)
end
out[#out + 1] = "  ],"
-- 2×2 等大型果树仅主格挂有 homeBuildCropTreeData，其余 (plot_count - 1) 块副格在遍历中被计入了 ctx.farm_fertile，
-- 这里按种子表 homeItemSize 扣除副格，使 farmlands.fertile 为真正可用于种作物的良田数，并输出 fertile_total / tree_plots。
local tree_fertile_primary, tree_fertile_plots, tree_fertile_extra = 0, 0, 0
for _, t in ipairs(trees) do
  local pc = tonumber(t.plot_count) or 1
  if t.build_id == 20331 or t.build_id == 0 then
    tree_fertile_primary = tree_fertile_primary + 1
    tree_fertile_plots = tree_fertile_plots + pc
    if pc > 1 then
      tree_fertile_extra = tree_fertile_extra + (pc - 1)
    end
  end
end
local usable_fertile = math.max(0, ctx.farm_fertile - tree_fertile_extra)
local total_fertile = ctx.farm_fertile + tree_fertile_primary
if type(ctx.crop_setting_mask) == "number" and ctx.crop_setting_mask >= 0 then
  -- EHomeCorpSetting: CHOOSE_MORE_STARS_SEED_TO_PLANT = 4
  local prefer_high = (math.floor(ctx.crop_setting_mask / 4) % 2) == 1
  out[#out + 1] = string.format(
    '  "farmlands": {"normal": %d, "fertile": %d, "fertile_total": %d, "tree_plots": %d, "crop_setting_mask": %d, "prefer_high_star": %s},',
    ctx.farm_normal, usable_fertile, total_fertile, tree_fertile_plots, ctx.crop_setting_mask, prefer_high and "true" or "false")
else
  out[#out + 1] = string.format(
    '  "farmlands": {"normal": %d, "fertile": %d, "fertile_total": %d, "tree_plots": %d},',
    ctx.farm_normal, usable_fertile, total_fertile, tree_fertile_plots)
end
if type(ctx.market) == "table" then
  local m = ctx.market
  out[#out + 1] = string.format(
    '  "market": {"date": %s, "now_event_id": %d, "next_event_id": %d, "today_tags": %s, "tomorrow_tags": %s, "default_mult": %.4f, "item_prices": %s, "item_percents": %s, "collected_at": %d},',
    json_str(m.date or ""), m.now_event_id or 0, m.next_event_id or 0,
    json_val(m.today_tags or {}), json_val(m.tomorrow_tags or {}),
    m.default_mult or 1.35, json_val(m.item_prices or {}), json_val(m.item_percents or {}),
    m.collected_at or 0)
end
local function append_planted_json(out, fieldCount, fieldList, list)
  out[#out + 1] = '  "' .. fieldCount .. '": ' .. #list .. ","
  out[#out + 1] = '  "' .. fieldList .. '": ['
  for i = 1, #list do
    local t = list[i]
    local comma = (i < #list) and "," or ""
    out[#out + 1] = string.format(
      '    {"guid": %d, "build_id": %d, "seed_id": %d, "name": %s, "star": %d, "star_exp": %d, "plot_count": %d, "state": %d, "state_start_time": %d, "state_finish_time": %d, "water_num": %d, "water_max": %d, "harvest_count": %d, "harvest": %s}%s',
      t.guid, t.build_id, t.seed_id, json_str(t.name or ""), t.star or 1, t.star_exp or 0, t.plot_count or 1,
      t.state or 0, t.state_start_time or 0, t.state_finish_time or 0, t.water_num or 0, t.water_max or 0,
      t.harvest_count or 0, json_val(t.harvest or {}), comma)
  end
  out[#out + 1] = "  ],"
end
append_planted_json(out, "tree_count", "trees", trees)
append_planted_json(out, "crop_count", "crops", crops)
out[#out + 1] = '  "accessory_count": ' .. #(ctx.accessories or {}) .. ","
out[#out + 1] = '  "accessories": ['
local accs = ctx.accessories or {}
for i = 1, #accs do
  local a = accs[i]
  local comma = (i < #accs) and "," or ""
  out[#out + 1] = string.format(
    '    {"guid": %d, "id": %d, "quality": %d, "level": %d, "grade": %d, "rarity": %d, "locked": %d, "equip_hero": %s}%s',
    a.guid, a.id or 0, a.quality or 0, a.level or 0, a.grade or 0, a.rarity or 0, a.locked or 0, json_str(a.equip_hero or "0"), comma)
end
out[#out + 1] = "  ],"
out[#out + 1] = '  "heroes": ['
local heroes = ctx.heroes or {}
for i = 1, #heroes do
  local h = heroes[i]
  local comma = (i < #heroes) and "," or ""
  out[#out + 1] = string.format(
    '    {"id": %s, "level": %d, "star": %d, "rank": %d, "grade": %d}%s',
    json_str(h.id), h.level or 0, h.star or 0, h.rank or 0, h.grade or 0, comma)
end
out[#out + 1] = "  ],"
out[#out + 1] = '  "item_details": ' .. det_state.json
out[#out + 1] = "}"

local owner = tostring(package.loaded["__kogyoku_collect_owner"] or "")
if owner ~= "" and (ctx.stamina ~= nil or ctx.weekly ~= nil or ctx.currencies ~= nil) then
  local st, wk, cur = ctx.stamina, ctx.weekly, ctx.currencies
  package.loaded["__kogyoku_status_cache"] = {
    owner = owner,
    fp = table.concat({
      tostring(st and st.current or -1),
      tostring(st and st.max or -1),
      tostring(wk and wk.home_sell_income or -1),
      tostring(wk and wk.home_sell_limit or -1),
      tostring(wk and wk.home_sell_valid == true),
      tostring(wk and wk.weekly_boss_remain or -1),
      tostring(wk and wk.resonance_crystal or -1),
      tostring(wk and wk.crisis_key or -1),
      tostring(wk and wk.crisis_bright_key or -1),
      tostring(wk and wk.abyss_star or -1),
      tostring(wk and wk.nebula_obtain_count or -1),
      tostring(wk and wk.velvet_obtain_count or -1),
      tostring(cur and cur.home_coin or -1),
      tostring(cur and cur.yuni or -1),
      tostring(cur and cur.rainbow_crystal or -1),
      tostring(cur and cur.star_rainbow or -1),
    }, "|"),
  }
end

package.loaded["__kogyoku_items_ctx"] = nil
return table.concat(out, "\n") .. "\n"
]=],

  -- 轻量状态采集：仅读取体力与周常进度（不扫背包/装备/果树，耗时 < 1ms）。
  status = [=[
if type(L_PlayerStore) ~= "table" then return "unchanged" end
local owner = tostring(package.loaded["__kogyoku_collect_owner"] or "")
local player_lv = 0
local okL, lv = pcall(function() return L_PlayerStore:getLv() end)
if okL and type(lv) == "number" then player_lv = math.floor(lv) end

local nowTs = (type(os) == "table" and type(os.time) == "function") and os.time() or 0
local stamina = nil
local okSt, stamVal = pcall(function() return L_PlayerStore:getCurrencyNum(3) end)
if okSt and type(stamVal) == "number" then
  local stamMax = 300
  if type(L_GameTpl) == "table" and player_lv > 0 then
    local okPT, pt = pcall(function() return L_GameTpl:getPlayerLevelTpl() end)
    if okPT and pt ~= nil then
      local okTpl, row = pcall(function() return pt:getTplById(player_lv) end)
      if okTpl and row ~= nil then
        local okM, mv = pcall(function() return row.stamina end)
        if okM and type(mv) == "number" and mv > 0 then stamMax = math.floor(mv) end
      end
    end
  end
  local serverNow = nowTs
  if type(L_TimeUtil) == "table" and type(L_TimeUtil.getServerTime) == "function" then
    local okST, stVal = pcall(function() return L_TimeUtil.getServerTime() end)
    if okST and type(stVal) == "number" and stVal > 0 then serverNow = stVal end
  end
  local elapsed, interval = 0, 360
  if type(L_PlayerStore.staminaTimer) == "table" then
    local d = L_PlayerStore.staminaTimer.duration
    if type(d) == "number" and d > 0 then interval = math.floor(d) end
  end
  local okLast, lastRecoverTs = pcall(function() return L_PlayerStore:getCurrencyNum(200030) end)
  if okLast and type(lastRecoverTs) == "number" and lastRecoverTs > 0 and serverNow >= lastRecoverTs then
    elapsed = serverNow - lastRecoverTs
  elseif type(L_PlayerStore.staminaTimer) == "table" then
    local c = L_PlayerStore.staminaTimer.consume
    if type(c) == "number" and c >= 0 then elapsed = c end
  end
  stamina = {
    current = math.floor(stamVal),
    max = stamMax,
    recover_elapsed = elapsed,
    recover_interval = interval,
    collected_at = nowTs,
    droplet_expire_at = 0,
  }
end

local function cur_num(cid)
  local ok, v = pcall(function() return L_PlayerStore:getCurrencyNum(cid) end)
  if ok and type(v) == "number" and v >= 0 then return math.floor(v) end
  return 0
end
local function parse_ymdhms(s)
  if type(s) ~= "string" then return 0 end
  local y, m, d, hh, mm, ss = s:match("^(%d%d%d%d)(%d%d)(%d%d)%-(%d%d)(%d%d)(%d%d)$")
  if not y then return 0 end
  if type(os) ~= "table" or type(os.time) ~= "function" then return 0 end
  local ok, ts = pcall(os.time, {
    year = tonumber(y), month = tonumber(m), day = tonumber(d),
    hour = tonumber(hh), min = tonumber(mm), sec = tonumber(ss),
  })
  if ok and type(ts) == "number" then return math.floor(ts) end
  return 0
end

local sellIncome, sellLimit, sellValid = 0, 10000000, false
if type(L_HomeStore) == "table" then
  pcall(function()
    local csHome = L_HomeStore:getCsHomeStore()
    local ex = csHome and csHome.ExchangeModule
    if ex ~= nil then
      local lim = ex.weekLimitIncome
      if type(lim) == "number" and lim > 0 then sellLimit = math.floor(lim) end
      local box = ex.ExchangeBoxData
      if box ~= nil then
        if type(box.weekIncome) == "number" and box.weekIncome >= 0 then
          sellIncome = math.floor(box.weekIncome)
        end
        if type(box.IsValid) == "boolean" then
          sellValid = box.IsValid
        end
      end
    end
  end)
end

local abyssStart, abyssEnd, abyssStar, abyssStarMax = 0, 0, 0, 21
pcall(function()
  local sm = CS.Lens.Gameplay.UI.StoreManager.Instance
  if sm ~= nil then
    local BF = CS.System.Reflection.BindingFlags
    local f = sm:GetType():GetField("m_typeDict", BF.Public | BF.NonPublic | BF.Instance)
    local dict = f and f:GetValue(sm)
    local ab = nil
    if dict ~= nil then
      local e = dict:GetEnumerator()
      local fallback = nil
      while e:MoveNext() do
        local key = tostring(e.Current.Key)
        if key == "Azur.Gameplay.UI.AbbysStore" then
          ab = e.Current.Value
          break
        elseif fallback == nil and key:find("AbbysStore", 1, true) then
          fallback = e.Current.Value
        end
      end
      if ab == nil then ab = fallback end
      pcall(function() e:Dispose() end)
    end
    if ab ~= nil then
      local okCfg, cfg = pcall(function() return ab:GetRotateModeTimeCfg() end)
      if okCfg and cfg ~= nil then
        local st = parse_ymdhms(cfg.startTime)
        local et = parse_ymdhms(cfg.endTime)
        if st > 0 then abyssStart = st end
        if et > 0 then abyssEnd = et end
      end
      local okAll, curStar = pcall(function() return ab:OnGetCurrentModeLevelAllStarNum(3) end)
      if okAll and type(curStar) == "number" and curStar >= 0 then abyssStar = math.floor(curStar) end
      local okAvail, maxStar = pcall(function() return ab:OnGetModeAvailableStarNum(3) end)
      if okAvail and type(maxStar) == "number" and maxStar > 0 then abyssStarMax = math.floor(maxStar) end
    end
  end
end)

local function catalog_obtain_count(pid)
  if type(L_CatalogStore) ~= "table" then return -1 end
  local ok, c = pcall(function() return L_CatalogStore:getPetCatalogByPetId(pid) end)
  if ok and type(c) == "table" and type(c.obtainCount) == "number" then
    return math.floor(c.obtainCount)
  end
  return -1
end

local crisisKeyMax, crisisBrightKeyMax, weeklyBossMax = 10, 5, 3
if type(L_GameTpl) == "table" then
  pcall(function()
    local gt = L_GameTpl:getGameConstTpl()
    if gt and type(gt.data) == "table" then
      for _, row in pairs(gt.data) do
        if type(row) == "table" then
          if row.title == "DUNGEON_ADMISSION_FEE_LIMIT" and type(row.value) == "string" then
            local _, lim = row.value:match("^(%d+)|(%d+)$")
            if tonumber(lim) and tonumber(lim) > 0 then crisisKeyMax = math.floor(tonumber(lim)) end
          elseif row.title == "SPECIAL_DUNGEON_ADMISSION_FEE_LIMIT" and type(row.value) == "string" then
            local _, lim = row.value:match("^(%d+)|(%d+)$")
            if tonumber(lim) and tonumber(lim) > 0 then crisisBrightKeyMax = math.floor(tonumber(lim)) end
          elseif row.title == "Weeklychallengetimes" and tonumber(row.value) and tonumber(row.value) > 0 then
            weeklyBossMax = math.floor(tonumber(row.value))
          end
        end
      end
    end
  end)
end

local weekly = {
  home_sell_income = sellIncome,
  home_sell_limit = sellLimit,
  home_sell_valid = sellValid,
  weekly_boss_remain = cur_num(104),
  weekly_boss_max = weeklyBossMax,
  resonance_crystal = cur_num(2001),
  crisis_key = cur_num(411),
  crisis_key_max = crisisKeyMax,
  crisis_bright_key = cur_num(412),
  crisis_bright_key_max = crisisBrightKeyMax,
  abyss_start_at = abyssStart,
  abyss_end_at = abyssEnd,
  abyss_star = abyssStar,
  abyss_star_max = abyssStarMax,
  nebula_obtain_count = catalog_obtain_count(500220),
  velvet_obtain_count = catalog_obtain_count(500313),
  collected_at = nowTs,
}
local currencies = {
  home_coin = cur_num(103),
  yuni = cur_num(2),
  rainbow_crystal = cur_num(1),
  star_rainbow = cur_num(901),
  collected_at = nowTs,
}

local fp = table.concat({
  tostring(stamina and stamina.current or -1),
  tostring(stamina and stamina.max or -1),
  tostring(weekly.home_sell_income),
  tostring(weekly.home_sell_limit),
  tostring(weekly.home_sell_valid == true),
  tostring(weekly.weekly_boss_remain),
  tostring(weekly.resonance_crystal),
  tostring(weekly.crisis_key),
  tostring(weekly.crisis_bright_key),
  tostring(weekly.abyss_star),
  tostring(weekly.nebula_obtain_count),
  tostring(weekly.velvet_obtain_count),
  tostring(currencies.home_coin),
  tostring(currencies.yuni),
  tostring(currencies.rainbow_crystal),
  tostring(currencies.star_rainbow),
}, "|")

local prev = package.loaded["__kogyoku_status_cache"]
if owner ~= "" and type(prev) == "table" and prev.owner == owner and prev.fp == fp then
  return "unchanged"
end
if owner ~= "" then
  package.loaded["__kogyoku_status_cache"] = { owner = owner, fp = fp }
end

local parts = { '"partial_status": true' }
if stamina ~= nil then
  parts[#parts + 1] = string.format(
    '"stamina": {"current": %d, "max": %d, "recover_elapsed": %.3f, "recover_interval": %d, "collected_at": %d, "droplet_expire_at": %d}',
    stamina.current, stamina.max, stamina.recover_elapsed, stamina.recover_interval, stamina.collected_at, stamina.droplet_expire_at or 0)
end
parts[#parts + 1] = string.format(
  '"weekly": {"home_sell_income": %d, "home_sell_limit": %d, "home_sell_valid": %s, "weekly_boss_remain": %d, "weekly_boss_max": %d, "resonance_crystal": %d, "crisis_key": %d, "crisis_key_max": %d, "crisis_bright_key": %d, "crisis_bright_key_max": %d, "abyss_start_at": %d, "abyss_end_at": %d, "abyss_star": %d, "abyss_star_max": %d, "nebula_obtain_count": %d, "velvet_obtain_count": %d, "collected_at": %d}',
  weekly.home_sell_income, weekly.home_sell_limit, weekly.home_sell_valid and "true" or "false",
  weekly.weekly_boss_remain, weekly.weekly_boss_max, weekly.resonance_crystal,
  weekly.crisis_key, weekly.crisis_key_max, weekly.crisis_bright_key, weekly.crisis_bright_key_max,
  weekly.abyss_start_at, weekly.abyss_end_at, weekly.abyss_star, weekly.abyss_star_max,
  weekly.nebula_obtain_count, weekly.velvet_obtain_count,
  weekly.collected_at)
parts[#parts + 1] = string.format(
  '"currencies": {"home_coin": %d, "yuni": %d, "rainbow_crystal": %d, "star_rainbow": %d, "collected_at": %d}',
  currencies.home_coin, currencies.yuni, currencies.rainbow_crystal,
  currencies.star_rainbow, currencies.collected_at)

return "{" .. table.concat(parts, ", ") .. "}\n"
]=],
}
