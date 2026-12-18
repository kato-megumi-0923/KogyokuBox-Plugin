local stages = require("stages")
local items = require("stages_items")
local new_collector = require("collector")

local current = nil
local calls = 0
local finished = 0
local pets_snapshot = '{"total_pets":1,"pets":[{"guid":"sample","pet_id":1}]}'
local items_snapshot = '{"schema":2,"items":[]}'
local snapshot = '{"protocol_version":1,"pets_export":' .. pets_snapshot .. ',"inventory":' .. items_snapshot .. '}'
-- 一次请求按固定顺序跑完奇波与家园两段。
local expected = {
  { stages.init, "ready" },
  { stages.batch, "more" },
  { stages.batch, "done" },
  { stages.finish, pets_snapshot },
  { items.init, "ready" },
  { items.batch, "done" },
  { items.finish, items_snapshot },
}
local collector = new_collector(function(code)
  calls = calls + 1
  assert(code == expected[calls][1])
  return expected[calls][2]
end, function()
  return current
end)

local function on_result(payload, err)
  assert(payload == snapshot and not err)
  finished = finished + 1
end

assert(not collector.request(on_result))
collector.tick()
assert(calls == 0)
current = "world1:role1"
assert(collector.request(on_result))
assert(not collector.request(on_result))
for tick = 1, #expected do
  collector.tick()
  assert(calls == tick)
  assert(finished == (tick == #expected and 1 or 0))
end
collector.tick()
assert(calls == #expected)

assert(collector.request(function(payload, err)
  assert(not payload and err:find("角色或世界已切换", 1, true))
  finished = finished + 1
end))
current = "world2:role1"
collector.tick()
assert(calls == #expected and finished == 2)

local cleanup_calls = 0
local failed = new_collector(function(code)
  if code == stages.init then error("fixture error") end
  cleanup_calls = cleanup_calls + 1
  assert(code:find("__kogyoku_pet_plugin_ctx", 1, true))
end, function()
  return current
end)
assert(failed.request(function(payload, err)
  assert(not payload and err:find("fixture error", 1, true))
  finished = finished + 1
end))
failed.tick()
assert(cleanup_calls == 1 and finished == 3)

for _, source in pairs(stages) do
  assert(load(source))
end
for _, source in pairs(items) do
  assert(load(source))
end

L_PetStore = { getPetList = function() return {{guid = "sample", petId = 1}} end }
L_PlayerStore = { getPlayerId = function() return 42 end }
local imported = new_collector(function(code)
  return assert(load(code))()
end, function()
  return current
end)
assert(imported.request(function(payload, err)
  assert(not err, err)
  assert(payload:match('"total_pets":%s*1'))
  assert(payload:match('"guid":%s*"sample"'))
  assert(payload:match('"inventory":%s*{'))
  assert(payload:match('"item_count":%s*0'))
  finished = finished + 1
end))
for _ = 1, 10 do imported.tick() end
assert(finished == 4)

local dispatch = require("dispatch")
local reads, replies = 0, 0
local tick = dispatch(function(code)
  return assert(load(code))()
end, function()
  return current
end, function()
  reads = reads + 1
  if reads == 1 then return 101 end
end, function(id, payload, err)
  assert(id == 101 and payload and not err)
  replies = replies + 1
end)
for _ = 1, 7 do tick() end
assert(reads == 1 and replies == 1)
tick()
assert(reads == 2 and replies == 1)

local mod = require("mod")
local status
local gameCalls = 0
local ctx = {
  world_ready = function() return true end,
  report = function(state) status = state end,
  game = {
    find = function(_, name) assert(name == "LuaManager"); return {} end,
    invoke = function(obj, name, _, source)
      if name == "IsLuaStarted" then return true end
      if name == "DoString" then
        gameCalls = gameCalls + 1
        if source:find("GetActiveScene", 1, true) then return {"42:fixture-world"} end
        return {assert(load(source))()}
      end
      if name == "GetValue" then return obj[1] end
    end,
  },
}
mod.on_start(ctx)
mod.on_tick()
assert(status == "waiting_bridge" and gameCalls == 0)
local task = 9
ctx.pet_bridge = {
  take = function()
    local id = task
    task = nil
    return id
  end,
  publish = function(id, payload, err)
    assert(id == 9 and not err and payload:match('"guid":%s*"sample"'))
    replies = replies + 1
  end,
}
mod.on_start(ctx)
assert(status == "active" and gameCalls == 0)
for _ = 1, 7 do mod.on_tick() end
assert(replies == 2)
local count = gameCalls
mod.on_stop()
mod.on_tick()
assert(gameCalls == count)

-- 空牧场、空图鉴、空个体：这些字段在 Go 端是切片，必须输出 [] 而不是 {}。
-- 否则 encoding/json 把 {} 解码进 []T 会报错，整包快照会被丢弃。
local function empty_array(field)
  return field .. ":%s*%[%]"
end

package.loaded["__kogyoku_pet_plugin_ctx"] = {
  idx = 1, raw_pets = {}, pets = {}, species_map = {},
  used_build_ids = {}, ranchs_list = {}, home_hub_guids = {},
  home_stationed_count = 0, home_stationed_limit = 0,
  box_names = {}, box_used = {}, box_count = 0, box_limit = 30, egg_count = 0,
}
local bare = assert(load(stages.finish))()
for _, field in ipairs({ "ranchs", "pet_catalog", "home_hub_pet_guids" }) do
  assert(bare:find(empty_array('"' .. field .. '"')), field .. " 必须序列化成 []")
end

local function pet(overrides)
  local p = {
    guid = "empty", pet_id = 1, name = "空个体", lv = 1, rank = 0, grade = 0, grade_rank = 0,
    speed = 0, mount_speed = 0, mount_roulette_pos = 0, satiety = 0, favor_lv = 0, favor_val = 0,
    hero_id = "0", catch_lv = 0, catch_item = 0, mutation_times = 0, mutation_info = nil,
    special = 0, color = 0, is_flash = false, is_color = false, is_special = false, is_lock = false,
    box_index = 1, box_name = "奇波小屋 1", box_slot = 1, work_build_guid = 0, work_build_id = 0,
    work_block_id = 0, work_status = 0, work_pause = false, capacity_id = 0, show_build_guid = 0,
    in_home_hub = false, ranch_block_id = 0, ranch_role = "", ranch_slot = 0,
    comprehension = {}, six_dim_level = nil, panel_attrs = nil, labor_info = {}, talent_ids = {},
    pet_talent_id = 0, feature_id = 0, skills = {}, genes = {},
  }
  for key, value in pairs(overrides or {}) do p[key] = value end
  return p
end

package.loaded["__kogyoku_pet_plugin_ctx"] = {
  idx = 1, raw_pets = {}, pets = { pet() }, species_map = {},
  used_build_ids = {}, ranchs_list = { { block_id = 1, lv = 1, harvest_pet_guid = "0", product_pets = {} } },
  home_hub_guids = {}, home_stationed_count = 0, home_stationed_limit = 0,
  box_names = {}, box_used = {}, box_count = 0, box_limit = 30, egg_count = 0,
}
local sparse = assert(load(stages.finish))()
for _, field in ipairs({ "product_pets", "comprehension", "labor_info", "talent_ids", "skills", "genes" }) do
  assert(sparse:find(empty_array('"' .. field .. '"')), field .. " 必须序列化成 []")
end

-- 果树：没数据必须输出 []；有数据时带星级、成熟时间与收获明细。
package.loaded["__kogyoku_items_ctx"] = {
  items = {}, by_id = {}, seed_by_id = {}, buildings = {}, trees = {},
  farm_normal = 0, farm_fertile = 0, player_uid = "", player_name = "",
  player_lv = 0, home_lv = 0, details = {},
}
local no_tree = assert(load(items.finish))()
assert(no_tree:find('"schema":%s*3'))
assert(no_tree:find('"tree_count":%s*0'))
assert(no_tree:find('"trees":%s*%[%s*%]'), "空果树必须序列化成 []")

-- 果树名按 seed_id 查种子表；不能取首个果实（果实可能带品质前缀，甚至不是同树种）。
L_GameTpl = {
  getHomeSeedsTpl = function()
    return {
      getTplById = function(_, id)
        if id == 58 then return { id = 58, cropName = 1 } end
        if id == 84 then return { id = 84, cropName = 1 } end
        return nil
      end,
      getCropName = function(_, row)
        if row.id == 58 then return "星语果树" end
        if row.id == 84 then return "因子果树" end
        return ""
      end,
    }
  end,
}
package.loaded["__kogyoku_items_ctx"] = {
  items = {}, by_id = {}, seed_by_id = {}, buildings = {},
  trees = {
    { guid = 11, build_id = 20331, seed_id = 58, star = 2, star_exp = 40, state = 3,
      state_start_time = 100, state_finish_time = 200, water_num = 60, water_max = 60,
      harvest = { { id = 402001, count = 18 } }, harvest_count = 18 },
  },
  farm_normal = 0, farm_fertile = 0, player_uid = "", player_name = "",
  player_lv = 0, home_lv = 0, details = { ["402001"] = { name = "红果" } },
}
local with_tree = assert(load(items.finish))()
assert(with_tree:find('"tree_count":%s*1'))
assert(with_tree:find('"star":%s*2'))
assert(with_tree:find('"state_finish_time":%s*200'))
assert(with_tree:find('"harvest_count":%s*18'))
assert(with_tree:find('"name":%s*"星语果树"'))
assert(not with_tree:find('"name":%s*"红果树"'))
L_GameTpl = nil

-- 果树判据是 crop.homeBuildCropTreeData：已种植的良田 field_type 同样是 3，不能被算成树。
L_HomeStore = { data = { buildingDatas = {}, buildingBag = {} } }

local function make_build(build_id, guid, seed, star, rewards, tree_data)
  local build = {
    buildId = build_id,
    guid = guid,
    crop = {
      seedId = seed,
      state = "GROW2: 3",
      stateStartTime = 100,
      finishTime = 200,
      waterNum = 60,
      waterMax = 60,
      tdHomeSeeds = { cropStar = star },
      homeBuildCropTreeData = tree_data,
    },
  }
  L_HomeStore.data.buildingDatas[guid] = {
    crop_info = {
      field_type = 3,
      seed_id = seed,
      dna_fruit_drop_result = { reward = { rewards = rewards or {} } },
    },
  }
  return build
end

local builds = {
  make_build(20161, 1, 17, 2, {}, nil),
  make_build(20331, 2, 18, 3, {}, nil),
  make_build(20331, 3, 58, 1, { { itemid = 402001, itemnum = 18 } }, { curStarLevelExp = 0 }),
}

L_HomeStore = {
  data = L_HomeStore.data,
  getCsHomeStore = function()
    return {
      GetBuildDatas = function()
        local index = 0
        local e = { Current = nil }
        function e:MoveNext()
          index = index + 1
          if index > #builds then return false end
          self.Current = { Value = builds[index] }
          return true
        end
        function e:Dispose() end
        return { GetEnumerator = function() return e end }
      end,
    }
  end,
}

package.loaded["__kogyoku_items_ctx"] = nil
assert(load(items.init))()
assert(load(items.batch))()
local classified = assert(load(items.finish))()
assert(classified:find('"tree_count":%s*1'), "只应采到 1 棵果树")
assert(classified:find('"crop_count":%s*2'), "应采到 2 块农田作物")
assert(classified:find('"guid":%s*3'), "应采到带 homeBuildCropTreeData 的树")
assert(classified:find('"farmlands":%s*{%s*"normal":%s*1,%s*"fertile":%s*1,%s*"fertile_total":%s*2,%s*"tree_plots":%s*1%s*}'), "良田不能被算成树")
assert(classified:find('"harvest_count":%s*18'), "树的收获数量应取 dna 掉落")
L_HomeStore = nil

-- 玩家 UID 应通过 L_PlayerManager:EncodePlayerUid 编码为游戏内显示的完整 UID。
L_PlayerStore = {
  getPlayerId = function() return 1797846235 end,
  getPlayerName = function() return "夏川真凉" end,
  getLv = function() return 50 end,
  getPlayerBaseInfo = function() return { home_lv = 8 } end,
}
L_PlayerManager = {
  EncodePlayerUid = function(_, raw)
    if raw == 1797846235 then return "14682748123" end
    return "0"
  end,
}
package.loaded["__kogyoku_items_ctx"] = nil
assert(load(items.init))()
assert(load(items.batch))()
local encoded_uid_out = assert(load(items.finish))()
assert(encoded_uid_out:find('"player_uid":%s*"14682748123"'), "player_uid 应为 EncodePlayerUid 编码后的完整 UID")
L_PlayerStore = nil
L_PlayerManager = nil



