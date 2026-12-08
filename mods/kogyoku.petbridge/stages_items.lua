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
  buildings = {},
  farm_normal = 0,
  farm_fertile = 0,
  player_name = "",
  player_uid = "",
  player_lv = 0,
  home_lv = 0,
  chunk = 40,
}
package.loaded["__kogyoku_items_ctx"] = ctx

local commonTpl = nil
if type(L_GameTpl) == "table" then
  local ok, t = pcall(function() return L_GameTpl:getCommonItemTpl() end)
  if ok then commonTpl = t end
end
ctx.common = commonTpl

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
        if num > 0 then add_item(id, num, "bag") end
      end
      pcall(function() e:Dispose() end)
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

if type(L_HomeStore) == "table" then
  local okCs, cs = pcall(function() return L_HomeStore:getCsHomeStore() end)
  if okCs and cs ~= nil then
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
          if bid == 20161 then
            ctx.farm_normal = ctx.farm_normal + 1
          elseif bid == 20331 then
            ctx.farm_fertile = ctx.farm_fertile + 1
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
  if okU and uid ~= nil and tostring(uid) ~= "0" then ctx.player_uid = tostring(uid) end
  local okN, name = pcall(function() return L_PlayerStore:getPlayerName() end)
  if okN and type(name) == "string" then ctx.player_name = name end
  local okL, lv = pcall(function() return L_PlayerStore:getLv() end)
  if okL and type(lv) == "number" then ctx.player_lv = math.floor(lv) end
  local okB, base = pcall(function() return L_PlayerStore:getPlayerBaseInfo() end)
  if okB and type(base) == "table" and type(base.home_lv) == "number" then
    ctx.home_lv = math.floor(base.home_lv)
  end
end

return "ready"
]=],

  batch = [=[
local ctx = package.loaded["__kogyoku_items_ctx"]
if type(ctx) ~= "table" then return "采集上下文丢失" end
local common = ctx.common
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

local last = math.min(ctx.done + ctx.chunk, #ctx.items)
for i = ctx.done + 1, last do
  local rec = ctx.items[i]
  rec.name, rec.bag_type, rec.item_type, rec.rarity = "", 0, 0, 0
  local okRow, row = pcall(common.getTplById, common, rec.id)
  if okRow and row ~= nil then
    local okName, name = pcall(function() return common:getName(row) end)
    if okName and type(name) == "string" then rec.name = name end
    local okBag, bagType = pcall(function() return common:getBagType(row) end)
    if okBag and type(bagType) == "number" then rec.bag_type = bagType end
    local okType, itemType = pcall(function() return common:getType(row) end)
    if okType and type(itemType) == "number" then rec.item_type = itemType end
    local okRarity, rarity = pcall(function() return common:getRarity(row) end)
    if okRarity and type(rarity) == "number" then rec.rarity = rarity end
    local subType = tonumber(pick(row, "subType")) or 0
    ctx.details[tostring(rec.id)] = {
      name = rec.name,
      desc = lang_text(pick(row, "desc")),
      special_desc = lang_text(pick(row, "specialDesc")),
      icon = lang_text(pick(row, "icon")),
      sub_type = subType,
    }
  end
end
ctx.done = last
if last < #ctx.items then return "more" end
return "done"
]=],

  finish = [=[
local ctx = package.loaded["__kogyoku_items_ctx"]
if type(ctx) ~= "table" then return "采集上下文丢失" end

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

local seeds = {}
for id, count in pairs(ctx.seed_by_id) do
  local meta
  for _, rec in ipairs(ctx.items) do
    if rec.id == id then meta = rec; break end
  end
  seeds[#seeds + 1] = {
    id = id,
    name = meta and meta.name or "",
    count = count,
    bag_type = meta and meta.bag_type or 0,
    item_type = meta and meta.item_type or 0,
    rarity = meta and meta.rarity or 0,
  }
end
table.sort(seeds, function(a, b) return a.id < b.id end)

local out = {}
out[#out + 1] = "{"
out[#out + 1] = '  "schema": 2,'
out[#out + 1] = '  "player_uid": ' .. json_str(ctx.player_uid) .. ","
out[#out + 1] = '  "player_name": ' .. json_str(ctx.player_name) .. ","
out[#out + 1] = '  "player_lv": ' .. ctx.player_lv .. ","
out[#out + 1] = '  "home_lv": ' .. ctx.home_lv .. ","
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
    '    {"id": %d, "name": %s, "count": %d, "bag_type": %d, "item_type": %d, "rarity": %d}%s',
    sw.id, json_str(sw.name), sw.count, sw.bag_type, sw.item_type, sw.rarity, comma)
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
out[#out + 1] = '  "farmlands": {"normal": ' .. ctx.farm_normal .. ', "fertile": ' .. ctx.farm_fertile .. '},'
out[#out + 1] = '  "item_details": ' .. json_val(ctx.details or {})
out[#out + 1] = "}"

package.loaded["__kogyoku_items_ctx"] = nil
return table.concat(out, "\n") .. "\n"
]=],
}
