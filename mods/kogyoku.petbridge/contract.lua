-- 契约样例：一只集合字段全为空、牧场与图鉴也为空的快照。
-- Go 侧 collector_test.go 读取这份输出，确认所有切片字段都输出 []，
-- 而不是会被 encoding/json 拒绝的 {}。
local stages = require("stages")

local numeric = {
  "pet_id", "lv", "rank", "grade", "grade_rank", "speed", "mount_speed", "mount_roulette_pos",
  "satiety", "favor_lv", "favor_val", "catch_lv", "catch_item", "mutation_times", "special",
  "color", "box_index", "box_slot", "work_build_guid", "work_build_id", "work_block_id",
  "work_status", "capacity_id", "show_build_guid", "ranch_block_id", "ranch_slot",
  "pet_talent_id", "feature_id",
}

local p = {
  guid = "empty", name = "", hero_id = "0", ranch_role = "", box_name = "",
  comprehension = {}, labor_info = {}, talent_ids = {}, skills = {}, genes = {},
}
for _, key in ipairs(numeric) do p[key] = 0 end

package.loaded["__kogyoku_pet_plugin_ctx"] = {
  idx = 1, raw_pets = {}, pets = { p }, species_map = {},
  used_build_ids = {}, ranchs_list = {}, home_hub_guids = {},
  home_stationed_count = 0, home_stationed_limit = 0,
  box_names = {}, box_used = {}, box_count = 0, box_limit = 30, egg_count = 0,
}

io.write(assert(load(stages.finish))())
