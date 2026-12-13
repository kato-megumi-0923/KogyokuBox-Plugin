-- Ported from AzurLua-Mods home.inventory (6e57f8f), MIT; see LICENSE.
return {
  init = [=[
package.loaded["__kogyoku_pet_plugin_ctx"] = nil
-- 先建立 建筑GUID -> {build_id, block_id}、奇波GUID -> 驻扎建筑、以及 牧场(HomeRanchDataDic) 映射
local build_info = {}
local pet_to_build = {}
local used_build_ids = {}
local ranchs_list = {}
local pet_to_ranch = {}
local home_hub_guids = {}
local home_hub_set = {}
local home_stationed_count = 0
local home_stationed_limit = 0
local home_labor_base = 0
local home_labor_limit = 0
local pasture_base = 0
local pasture_limit = 0
if type(L_HomeStore) == "table" then
  local okCur, curNum = pcall(function() return L_HomeStore:getCurPetStationedNum() end)
  if okCur and type(curNum) == "number" then home_stationed_count = curNum end
  local okMax, maxNum = pcall(function() return L_HomeStore:getUnlockedPetStationedNum() end)
  if okMax and type(maxNum) == "number" then home_stationed_limit = maxNum end
  -- getUnlockedPetStationedNum 读的 unlockedPetStationedNum 常年是 0，
  -- 真正的上限在家园等级配表 TDHomeLevel.worker_max / pasture_woker_max 里。
  -- 唯一能拿到的入口是 UI 工具：按 (1, 当前等级) 取等级对比数据，
  -- OldValue = 1 级初始值，LatestValue = 当前等级值。
  local lv = 0
  local okBi, bi = pcall(function() return L_PlayerStore:getPlayerBaseInfo() end)
  if okBi and type(bi) == "table" and type(bi.home_lv) == "number" then lv = math.floor(bi.home_lv) end
  local okU, U = pcall(function() return CS.Lens.Gameplay.UI.HomeLevelUtil end)
  if okU and U ~= nil then
    local okC, list = pcall(function() return U.CalculateScrollRendererCount(1, math.max(lv, 2)) end)
    if okC and list ~= nil then
      local cnt = 0
      pcall(function() cnt = list.Count end)
      if type(cnt) == "number" then
        for ci = 0, cnt - 1 do
          local item = list[ci]
          if item ~= nil then
            local pt, ov, nv = "", 0, 0
            pcall(function() pt = tostring(item.PropertyType) end)
            pcall(function() ov = tonumber(item.OldValue) or 0 end)
            pcall(function() nv = tonumber(item.LatestValue) or 0 end)
            if pt:find("^WorkerMax") then
              home_labor_base = ov
              home_labor_limit = (lv <= 1) and ov or nv
            elseif pt:find("PastureWokerMax") then
              pasture_base = ov
              pasture_limit = (lv <= 1) and ov or nv
            end
          end
        end
      end
    end
  end
  if home_labor_limit > 0 then home_stationed_limit = home_labor_limit end
  local okHub, hubList = pcall(function() return L_HomeStore:getHomeHubStationedPetGuidList() end)
  if okHub and hubList ~= nil then
    if type(hubList) == "table" then
      for _, hg in pairs(hubList) do
        local s = tostring(hg)
        if s ~= "0" and not home_hub_set[s] then home_hub_set[s] = true; home_hub_guids[#home_hub_guids + 1] = s end
      end
    else
      local okC, cnt = pcall(function() return hubList.Count end)
      if okC and type(cnt) == "number" and cnt > 0 then
        for hi = 0, cnt - 1 do
          local okI, hg = pcall(function() return hubList[hi] end)
          if okI and hg ~= nil and tostring(hg) ~= "0" then
            local s = tostring(hg)
            if not home_hub_set[s] then home_hub_set[s] = true; home_hub_guids[#home_hub_guids + 1] = s end
          end
        end
      end
    end
  end
  local okCs, cs = pcall(function() return L_HomeStore:getCsHomeStore() end)
  if okCs and cs ~= nil then
    local okB, dict = pcall(function() return cs:GetBuildDatas() end)
    if okB and dict ~= nil then
      local okE, e = pcall(function() return dict:GetEnumerator() end)
      if okE and e ~= nil then
        while e:MoveNext() do
          local b = e.Current.Value
          local gid, bid, blk = 0, 0, 0
          pcall(function() gid = tonumber(b.guid) or 0 end)
          pcall(function() bid = tonumber(b.buildId) or 0 end)
          pcall(function() blk = tonumber(b.blockId) or 0 end)
          if gid > 0 then
            local info = { build_guid = gid, build_id = bid, block_id = blk }
            build_info[gid] = info
            if bid > 0 then used_build_ids[bid] = true end
            local okP, pg = pcall(function() return b.petGuid end)
            if okP and pg ~= nil and tostring(pg) ~= "0" then pet_to_build[tostring(pg)] = info end
            local okS, sl = pcall(function() return b.stationedPetGuidList end)
            if okS and sl ~= nil then
              local okC, cnt = pcall(function() return sl.Count end)
              if okC and type(cnt) == "number" and cnt > 0 then
                for si = 0, cnt - 1 do
                  local okI, spg = pcall(function() return sl[si] end)
                  if okI and spg ~= nil and tostring(spg) ~= "0" then pet_to_build[tostring(spg)] = info end
                end
              end
            end
          end
        end
        pcall(function() e:Dispose() end)
      end
    end
    -- 读取牧场数据 (HomeRanchDataDic)
    local okR, rdict = pcall(function() return cs.HomeRanchDataDic end)
    if okR and rdict ~= nil then
      local okRE, re = pcall(function() return rdict:GetEnumerator() end)
      if okRE and re ~= nil then
        while re:MoveNext() do
          local rkv = re.Current
          local rd = rkv.Value
          local blk = tonumber(rkv.Key) or 0
          local rlv = 0
          pcall(function() rlv = tonumber(rd.lv) or 0 end)
          local hguid = "0"
          local okH, hg = pcall(function() return rd.harvestPetGuid end)
          if okH and hg ~= nil and tostring(hg) ~= "0" then
            hguid = tostring(hg)
            pet_to_ranch[hguid] = { block_id = blk, role = "harvest", slot = 0 }
          end
          local ppets = {}
          local okPP, ppdict = pcall(function() return rd.productPets end)
          if okPP and ppdict ~= nil then
            local okPE, pe = pcall(function() return ppdict:GetEnumerator() end)
            if okPE and pe ~= nil then
              while pe:MoveNext() do
                local pkv = pe.Current
                local slot = tonumber(pkv.Key) or 0
                local pinfo = pkv.Value
                local pguid = "0"
                for _, fk in ipairs({ "petGuid", "pet_guid", "guid", "PetGuid" }) do
                  local okG, gv = pcall(function() return pinfo[fk] end)
                  if okG and gv ~= nil and tostring(gv) ~= "0" then pguid = tostring(gv); break end
                end
                if pguid ~= "0" then
                  ppets[#ppets + 1] = { slot = slot, pet_guid = pguid }
                  pet_to_ranch[pguid] = { block_id = blk, role = "product", slot = slot }
                end
              end
              pcall(function() pe:Dispose() end)
            end
          end
          table.sort(ppets, function(a, b) return a.slot < b.slot end)
          ranchs_list[#ranchs_list + 1] = { block_id = blk, lv = rlv, harvest_pet_guid = hguid, product_pets = ppets }
        end
        pcall(function() re:Dispose() end)
      end
    end
  end
end
table.sort(ranchs_list, function(a, b) return a.block_id < b.block_id end)

local box_count = 0
local box_limit = 30
local box_names = {}
local box_used = {}
local egg_count = 0
local pets = {}
local species_map = {}

if type(L_PetStore) == "table" then
  if type(L_PetStore.data) == "table" then
    box_count = tonumber(L_PetStore.data.petBoxNum) or 0
    box_limit = tonumber(L_PetStore.data.petBoxLimit) or 30
    if type(L_PetStore.data.petEggList) == "table" then
      for _ in pairs(L_PetStore.data.petEggList) do egg_count = egg_count + 1 end
    end
  end

  local custom_names = (type(L_PetStore.data) == "table" and type(L_PetStore.data.petBoxCustomNameList) == "table") and L_PetStore.data.petBoxCustomNameList or nil
  for bi = 1, box_count do
    local bname = nil
    if custom_names then
      local cn = custom_names[bi] or custom_names[tostring(bi)]
      if type(cn) == "string" and #cn > 0 then bname = cn end
    end
    if not bname then
      local okC, cn = pcall(function() return L_PetStore:getPetBoxCustomName(bi) end)
      if okC and type(cn) == "string" and #cn > 0 then bname = cn end
    end
    if not bname then
      local okN, n = pcall(function() return L_PetStore:getPetBoxDisplayName(bi) end)
      if okN and type(n) == "string" and #n > 0 then bname = n end
    end
    if not bname then
      local okN2, n2 = pcall(function() return L_PetStore:getPetBoxName(bi) end)
      if okN2 and type(n2) == "string" and #n2 > 0 then bname = n2 end
    end
    box_names[bi] = bname or ("奇波小屋" .. bi .. "号")
    box_used[bi] = 0
  end

  local all_raw = {}
  local okAll, petList = pcall(function() return L_PetStore:getPetList() end)
  if not okAll or type(petList) ~= "table" then
    return "读取奇波列表失败：" .. tostring(petList)
  end
  for _, p in pairs(petList) do
    if type(p) == "table" then all_raw[#all_raw + 1] = p end
  end

  local scope = package.loaded["__kogyoku_collect_scope"]
  local owner = tostring(package.loaded["__kogyoku_collect_owner"] or "")
  local box_name_parts = {}
  for bi = 1, box_count do
    box_name_parts[bi] = tostring(box_names[bi] or "")
  end
  local header_fp = tostring(egg_count) .. "|" .. tostring(box_count) .. "|" .. tostring(home_stationed_count) .. "|" .. tostring(#home_hub_guids) .. "|" .. table.concat(box_name_parts, ",")
  local function list_fp(tbl, fmt_fn)
    if type(tbl) ~= "table" then return "" end
    local parts = {}
    for i = 1, #tbl do
      local v = tbl[i]
      if v ~= nil then parts[#parts + 1] = fmt_fn(v) end
    end
    if #parts == 0 then
      for _, v in pairs(tbl) do
        if v ~= nil then parts[#parts + 1] = fmt_fn(v) end
      end
      if #parts > 1 then table.sort(parts) end
    end
    return table.concat(parts, ",")
  end
  local function pet_fp(p)
    local guid = tostring(p.guid or "")
    local bi = pet_to_build[guid]
    local ri = pet_to_ranch[guid]
    local raw_box = tonumber(p.box_id) or 0
    local bidx = raw_box > 0 and math.floor(raw_box / 100) or 0
    local bname = bidx > 0 and (box_names[bidx] or "") or ""
    local comp_fp = list_fp(p.comprehension, function(v)
      if type(v) ~= "table" then return tostring(v) end
      return tostring(v.attr_id or 0) .. ":" .. tostring(v.level or 0) .. ":" .. tostring(v.value or 0) .. ":" .. tostring(v.cur_exp or 0) .. ":" .. tostring(v.feed_fruit == true)
    end)
    local gene_fp = list_fp(p.gene_infos, function(v)
      if type(v) ~= "table" then return tostring(v) end
      return tostring(v.pos or 0) .. ":" .. tostring(v.gene_id or 0) .. ":" .. tostring(v.gene_lv or 0)
    end)
    local skill_src = (type(p.skills) == "table" and next(p.skills) ~= nil) and p.skills or p.skillSlotInfo
    local skill_fp = list_fp(skill_src, function(v)
      if type(v) ~= "table" then return tostring(v) end
      return tostring(v.skill_slot or 0) .. ":" .. tostring(v.skill_id or v.skillId or v.id or 0) .. ":" .. tostring(v.skill_lv or 0)
    end)
    local labor_fp = list_fp(p.laborInfoList, function(v)
      if type(v) ~= "table" then return tostring(v) end
      return tostring(v.laborId or 0) .. ":" .. tostring(v.laborGrade or 0)
    end)
    local talent_fp = list_fp(p.talent_id, function(v) return tostring(v) end)
    return table.concat({
      guid,
      tostring(p.petId or p.id or 0),
      tostring(p.pet_name or ""),
      tostring(p.lv or p.base_lv or 0),
      tostring(p.rank or 0),
      tostring(p.grade or 0),
      tostring(raw_box),
      bname,
      tostring(p.is_lock == true),
      tostring(p.favor_lv or 0),
      tostring(p.favor_val or 0),
      tostring(p.hero_id or 0),
      tostring(p.roulette_pos or 0),
      tostring(p.mutation_times or 0),
      tostring(p.special or 0),
      tostring(p.color or 0),
      tostring(p.feature or 0),
      tostring(p.petTalentId or 0),
      tostring(p.work_status or 0),
      tostring(p.work_pause == true),
      tostring(p.capacity_id or 0),
      tostring(p.show_build_guid or 0),
      tostring(bi and bi.build_guid or 0),
      tostring(ri and ri.block_id or 0),
      tostring(ri and ri.role or ""),
      tostring(ri and ri.slot or 0),
      tostring(home_hub_set[guid] == true),
      comp_fp,
      gene_fp,
      skill_fp,
      labor_fp,
      talent_fp,
    }, "|")
  end

  local fps = {}
  for i = 1, #all_raw do
    local p = all_raw[i]
    local g = tostring(p.guid or "")
    if g ~= "" then fps[g] = pet_fp(p) end
  end

  local raw_pets = all_raw
  local reused_pets = {}
  local reused_json = {}
  local species_map = {}
  local cache = package.loaded["__kogyoku_pet_cache"]
  if type(cache) == "table" and owner ~= "" and cache.owner == owner and type(cache.fps) == "table" and type(cache.pets_by_guid) == "table" then
    if scope == "pets" then
      local same_all = (cache.header_fp == header_fp and cache.total == #all_raw)
      if same_all then
        for g, fp in pairs(fps) do
          if cache.fps[g] ~= fp or not cache.pets_by_guid[g] then
            same_all = false
            break
          end
        end
      end
      if same_all then
        return "unchanged"
      end
    end
    local cached_jsons = type(cache.pet_json_by_guid) == "table" and cache.pet_json_by_guid or {}
    raw_pets = {}
    for i = 1, #all_raw do
      local p = all_raw[i]
      local g = tostring(p.guid or "")
      local cached_pet = (g ~= "" and cache.fps[g] == fps[g]) and cache.pets_by_guid[g] or nil
      if cached_pet then
        local bidx = tonumber(cached_pet.box_index) or 0
        if bidx > 0 then
          box_used[bidx] = (box_used[bidx] or 0) + 1
          if box_names[bidx] then cached_pet.box_name = box_names[bidx] end
        end
        if cached_pet.in_home_hub and not home_hub_set[g] then
          home_hub_set[g] = true
          home_hub_guids[#home_hub_guids + 1] = g
        end
        reused_pets[#reused_pets + 1] = cached_pet
        if type(cached_jsons[g]) == "string" then
          reused_json[g] = cached_jsons[g]
        end
        local pid = tonumber(cached_pet.pet_id) or 0
        if pid > 0 then
          local sp = species_map[pid]
          if not sp then
            sp = { pet_id = pid, name = cached_pet.name or "", count = 0, flash_count = 0, color_count = 0, special_count = 0, box_set = {} }
            species_map[pid] = sp
          end
          sp.count = sp.count + 1
          if cached_pet.is_flash then sp.flash_count = sp.flash_count + 1 end
          if cached_pet.is_color then sp.color_count = sp.color_count + 1 end
          if cached_pet.is_special then sp.special_count = sp.special_count + 1 end
          if bidx > 0 then sp.box_set[bidx] = true end
        end
      else
        raw_pets[#raw_pets + 1] = p
      end
    end
  end

  package.loaded["__kogyoku_pet_plugin_ctx"] = {
    owner = owner,
    header_fp = header_fp,
    total_all = #all_raw,
    fps = fps,
    build_info = build_info,
    pet_to_build = pet_to_build,
    used_build_ids = used_build_ids,
    ranchs_list = ranchs_list,
    pet_to_ranch = pet_to_ranch,
    home_hub_guids = home_hub_guids,
    home_hub_set = home_hub_set,
    home_stationed_count = home_stationed_count,
    home_stationed_limit = home_stationed_limit,
    home_labor_base = home_labor_base,
    home_labor_limit = home_labor_limit,
    pasture_base = pasture_base,
    pasture_limit = pasture_limit,
    box_names = box_names,
    box_used = box_used,
    box_count = box_count,
    box_limit = box_limit,
    egg_count = egg_count,
    raw_pets = raw_pets,
    idx = 1,
    pets = reused_pets,
    pet_json_by_guid = reused_json,
    species_map = species_map
  }
  return "ready"
end
return "未找到奇波数据仓库"
]=],
  batch = [=[
local c = package.loaded["__kogyoku_pet_plugin_ctx"]
if type(c) ~= "table" then return "缺少奇波导出上下文" end
local raw_pets = c.raw_pets
local total = #raw_pets
if c.idx > total then return "done" end

local build_info = c.build_info
local pet_to_build = c.pet_to_build
local pet_to_ranch = c.pet_to_ranch
local home_hub_guids = c.home_hub_guids
local home_hub_set = c.home_hub_set
local box_names = c.box_names
local box_used = c.box_used
local pets = c.pets
local species_map = c.species_map

local clock_fn = type(os) == "table" and os.clock or nil
local batch_start = clock_fn and clock_fn() or 0
local limit = math.min(total, c.idx + 11)
local processed_until = c.idx - 1
for ri_idx = c.idx, limit do
  processed_until = ri_idx
  local p = raw_pets[ri_idx]
      if type(p) == "table" then
        local guid = tostring(p.guid or "")
        local pid = tonumber(p.petId or p.id) or 0
        local pname = tostring(p.pet_name or "")
        local lv = tonumber(p.lv or p.base_lv) or 0
        local rank = tonumber(p.rank) or 0
        local grade = tonumber(p.grade) or 0
        local box_raw = tonumber(p.box_id) or 0
        local box_idx = box_raw > 0 and math.floor(box_raw / 100) or 0
        local box_slot = box_raw > 0 and (box_raw % 100) or 0
        local box_name = (box_idx > 0 and box_names[box_idx]) or (box_idx > 0 and ("奇波小屋 " .. box_idx) or "")
        if box_idx > 0 then box_used[box_idx] = (box_used[box_idx] or 0) + 1 end

        local is_lock = p.is_lock == true
        local special_val = tonumber(p.special) or 0
        local color_val = tonumber(p.color) or 0
        local is_flash, is_color, is_special = false, false, false
        for _, arg in ipairs({ p.guid, p }) do
          if not is_flash then
            local okF, vf = pcall(function() return L_PetStore:getIsFlash(arg) end)
            if okF and vf == true then is_flash = true end
          end
          if not is_color then
            local okC, vc = pcall(function() return L_PetStore:getIsColor(arg) end)
            if okC and vc == true then is_color = true end
          end
          if not is_special then
            local okS, vs = pcall(function() return L_PetStore:getIsSpecial(arg) end)
            if okS and vs == true then is_special = true end
          end
        end
        if not is_flash and (special_val == 2 or special_val == 3) then is_flash = true end
        if not is_color and (color_val > 0 or special_val == 1 or special_val == 3) then is_color = true end
        if not is_special and (special_val > 0 or color_val > 0 or is_flash or is_color) then is_special = true end

        local work_guid, work_build_id, work_block_id = 0, 0, 0
        local bi = pet_to_build[guid]
        if bi then
          work_guid = bi.build_guid or 0
          work_build_id = bi.build_id or 0
          work_block_id = bi.block_id or 0
        else
          local okW, wg = pcall(function() return L_PetStore:getWorkBuildingGuid(p.guid) end)
          if not okW or type(wg) ~= "number" or wg == 0 then
            okW, wg = pcall(function() return L_PetStore:getWorkBuildingGuid(p) end)
          end
          if okW and type(wg) == "number" and wg > 0 then
            work_guid = wg
            local bi2 = build_info[work_guid]
            if bi2 then work_build_id = bi2.build_id or 0; work_block_id = bi2.block_id or 0 end
          end
        end

        local comp_raw = type(p.comprehension) == "table" and p.comprehension or nil
        if not comp_raw then
          local okCmp, cv = pcall(function() return L_PetStore:getPetComprehension(p) end)
          if okCmp and type(cv) == "table" then comp_raw = cv end
        end

        local labor_info = type(p.laborInfoList) == "table" and p.laborInfoList or nil
        if not labor_info then
          local okLb, lbv = pcall(function() return L_PetStore:getPetLaborInfoList(p) end)
          if okLb and type(lbv) == "table" then labor_info = lbv end
        end
        local genes = type(p.gene_infos) == "table" and p.gene_infos or nil
        local talent_ids = type(p.talent_id) == "table" and p.talent_id or nil
        if not talent_ids then
          local okTl, tlv = pcall(function() return L_PetStore:getPetTalentIdList(p) end)
          if okTl and type(tlv) == "table" then talent_ids = tlv end
        end
        local feature_id = tonumber(p.feature) or 0
        local pet_talent_id = tonumber(p.petTalentId) or 0
        local panel_attrs = nil
        local grade_rank = 0
        local function extract_nonzero_map(tbl)
          if type(tbl) ~= "table" then return nil end
          local m, ok_any = {}, false
          for _, aid in ipairs({ 1, 3, 5, 7, 229, 230 }) do
            local v = tbl[aid] or tbl[tostring(aid)]
            if type(v) == "number" and v > 0 then m[tostring(aid)] = v; ok_any = true end
          end
          return ok_any and m or nil
        end
        for _, fn_name in ipairs({ "getPetProperty", "getPetProperty_New", "getPetPropertyMap", "getPetOriginalProperty_New" }) do
          if (not panel_attrs or grade_rank == 0) and type(L_PetStore[fn_name]) == "function" then
            local ok1, r1 = pcall(L_PetStore[fn_name], L_PetStore, p)
            local got = ok1 and extract_nonzero_map(r1) or nil
            if not got and p.guid then
              ok1, r1 = pcall(L_PetStore[fn_name], L_PetStore, p.guid)
              got = ok1 and extract_nonzero_map(r1) or nil
            end
            if got and not panel_attrs then panel_attrs = got end
            if ok1 and type(r1) == "table" and grade_rank == 0 then
              local gr = tonumber(r1.gradeRank)
              if gr and gr > 0 then grade_rank = gr end
            end
          end
        end
        if not panel_attrs then
          local tmp, ok_any = {}, false
          for _, aid in ipairs({ 1, 3, 5, 7, 229, 230 }) do
            local okV, val = pcall(function() return L_PetStore:getPetAttFinalValue(p.guid, aid) end)
            if not okV or type(val) ~= "number" or val <= 0 then
              okV, val = pcall(function() return L_PetStore:getPetAttFinalValue(p, aid) end)
            end
            if okV and type(val) == "number" and val > 0 then tmp[tostring(aid)] = val; ok_any = true end
          end
          if ok_any then panel_attrs = tmp end
        end

        local skills = nil
        if type(p.skills) == "table" and next(p.skills) ~= nil then
          skills = p.skills
        elseif type(p.skillSlotInfo) == "table" and next(p.skillSlotInfo) ~= nil then
          skills = p.skillSlotInfo
        else
          local okSk, sk = pcall(function() return L_PetStore:getPetSkills(p.guid) end)
          if not okSk or type(sk) ~= "table" then okSk, sk = pcall(function() return L_PetStore:getPetSkills(p) end) end
          if okSk and type(sk) == "table" then skills = sk end
        end

        local ri = pet_to_ranch[guid]
        local ranch_block_id = ri and ri.block_id or 0
        local ranch_role = ri and ri.role or ""
        local ranch_slot = ri and ri.slot or 0

        local work_status = tonumber(p.work_status) or 0
        local work_pause = p.work_pause == true
        local capacity_id = tonumber(p.capacity_id) or 0
        local show_build_guid = tonumber(p.show_build_guid) or 0
        local in_home_hub = home_hub_set[guid] == true or work_status == 7
        if in_home_hub and not home_hub_set[guid] then
          home_hub_set[guid] = true
          home_hub_guids[#home_hub_guids + 1] = guid
        end

        local raw_speed = tonumber(p.speed) or 0
        local mount_speed = 0
        if type(L_MountManager) == "table" and type(L_MountManager.getMountSpeed) == "function" then
          local okMs, ms = pcall(function() return L_MountManager:getMountSpeed(p.guid) end)
          if (not okMs or type(ms) ~= "number" or ms <= 0) then
            okMs, ms = pcall(function() return L_MountManager:getMountSpeed(p) end)
          end
          if okMs and type(ms) == "number" and ms > 0 then
            mount_speed = ms
          end
        end
        local mount_roulette_pos = tonumber(p.roulette_pos) or 0
        local satiety = tonumber(p.satiety or p.satiety_val) or 0
        local favor_lv = tonumber(p.favor_lv) or 0
        local favor_val = tonumber(p.favor_val) or 0
        local hero_id = (p.hero_id ~= nil and tostring(p.hero_id) ~= "0") and tostring(p.hero_id) or "0"
        local catch_lv = tonumber(p.catchLevel) or 0
        local catch_item = tonumber(p.catch_item) or 0
        local mutation_times = tonumber(p.mutation_times) or 0
        local mutation_info = type(p.mutation_info) == "table" and p.mutation_info or nil

        pets[#pets + 1] = {
          guid = guid,
          pet_id = pid,
          name = pname,
          lv = lv,
          rank = rank,
          grade = grade,
          grade_rank = grade_rank,
          speed = raw_speed,
          mount_speed = mount_speed,
          mount_roulette_pos = mount_roulette_pos,
          satiety = satiety,
          favor_lv = favor_lv,
          favor_val = favor_val,
          hero_id = hero_id,
          catch_lv = catch_lv,
          catch_item = catch_item,
          mutation_times = mutation_times,
          mutation_info = mutation_info,
          special = special_val,
          color = color_val,
          is_flash = is_flash,
          is_color = is_color,
          is_special = is_special,
          is_lock = is_lock,
          box_index = box_idx,
          box_name = box_name,
          box_slot = box_slot,
          work_build_guid = work_guid,
          work_build_id = work_build_id,
          work_block_id = work_block_id,
          work_status = work_status,
          work_pause = work_pause,
          capacity_id = capacity_id,
          show_build_guid = show_build_guid,
          in_home_hub = in_home_hub,
          ranch_block_id = ranch_block_id,
          ranch_role = ranch_role,
          ranch_slot = ranch_slot,
          comprehension = comp_raw,
          panel_attrs = panel_attrs,
          labor_info = labor_info,
          talent_ids = talent_ids,
          pet_talent_id = pet_talent_id,
          feature_id = feature_id,
          skills = skills,
          genes = genes
        }

        if pid > 0 then
          local sp = species_map[pid]
          if not sp then
            sp = { pet_id = pid, name = pname, count = 0, flash_count = 0, color_count = 0, special_count = 0, box_set = {} }
            species_map[pid] = sp
          end
          sp.count = sp.count + 1
          if is_flash then sp.flash_count = sp.flash_count + 1 end
          if is_color then sp.color_count = sp.color_count + 1 end
          if is_special then sp.special_count = sp.special_count + 1 end
          if box_idx > 0 then sp.box_set[box_idx] = true end
        end
      end
  if clock_fn and (clock_fn() - batch_start) >= 0.0025 then
    break
  end
end
c.idx = processed_until + 1
return (c.idx > total) and "done" or "more"
]=],
  finish = [=[
local c = package.loaded["__kogyoku_pet_plugin_ctx"]
if type(c) ~= "table" or c.idx <= #c.raw_pets then
  package.loaded["__kogyoku_pet_plugin_ctx"] = nil
  return ""
end

local clock_fn = type(os) == "table" and os.clock or nil
local frame_start = clock_fn and clock_fn() or 0
local BUDGET = 0.0025
local function over_budget()
  return clock_fn ~= nil and (clock_fn() - frame_start) >= BUDGET
end

local function json_str(s)
  s = tostring(s or "")
  s = s:gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\r", "\\r"):gsub("\n", "\\n"):gsub("\t", "\\t")
  return '"' .. s .. '"'
end

-- 这些字段在 Go 端是切片：空表也必须输出 []，否则会变成 {}，
-- encoding/json 把 {} 解码进 []T 会直接报错，整包快照作废。
local array_fields = {
  ranchs = true, pet_catalog = true, home_hub_pet_guids = true,
  product_pets = true, star_colors = true, tasks = true,
  comprehension = true, labor_info = true, talent_ids = true,
  skills = true, genes = true,
}

local function json_val(v, depth, field)
  depth = depth or 0
  if depth > 4 then return "null" end
  local tv = type(v)
  if tv == "nil" then return "null"
  elseif tv == "boolean" then return v and "true" or "false"
  elseif tv == "number" then
    if v ~= v or v == math.huge or v == -math.huge then return "0" end
    if math.floor(v) == v and math.abs(v) < 9e15 then return string.format("%d", v) end
    return tostring(v)
  elseif tv == "string" then return json_str(v)
  elseif tv == "table" then
    if field and array_fields[field] then
      local items = {}
      for i = 1, #v do items[#items + 1] = json_val(v[i], depth + 1) end
      return "[" .. table.concat(items, ",") .. "]"
    end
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
      for i = 1, n do parts[#parts + 1] = json_val(v[i], depth + 1) end
      return "[" .. table.concat(parts, ",") .. "]"
    else
      local ks = {}
      for k in pairs(v) do
        if type(v[k]) ~= "function" and type(v[k]) ~= "userdata" then ks[#ks + 1] = k end
      end
      table.sort(ks, function(a, b) return tostring(a) < tostring(b) end)
      for i = 1, #ks do
        local k = ks[i]
        parts[#parts + 1] = json_str(tostring(k)) .. ":" .. json_val(v[k], depth + 1, k)
      end
      return "{" .. table.concat(parts, ",") .. "}"
    end
  end
  return json_str(tostring(v))
end

-- 配表字段（技能元素、天赋评级区间）类型不固定：数字、数字数组、甚至字符串都可能出现。
-- Go 端按 []int 解析，这里统一归一化成数字数组，无法识别时置 null。
local function num_array(v)
  if type(v) == "number" then return { math.floor(v) } end
  if type(v) ~= "table" then return nil end
  local out = {}
  for _, item in pairs(v) do
    local nv = tonumber(item)
    if nv ~= nil and nv == nv then out[#out + 1] = math.floor(nv) end
  end
  if #out == 0 then return nil end
  return out
end

local function format_pet_json(p)
  return string.format(
    '    {"guid": %s, "pet_id": %d, "name": %s, "lv": %d, "rank": %d, "grade": %d, "grade_rank": %d, "speed": %s, "mount_speed": %s, "mount_roulette_pos": %d, "satiety": %s, "favor_lv": %d, "favor_val": %s, "hero_id": %s, "catch_lv": %d, "catch_item": %d, "mutation_times": %d, "mutation_info": %s, "special": %d, "color": %d, "is_flash": %s, "is_color": %s, "is_special": %s, "is_lock": %s, "box_index": %d, "box_name": %s, "box_slot": %d, "work_build_guid": %s, "work_build_id": %d, "work_block_id": %d, "work_status": %d, "work_pause": %s, "capacity_id": %d, "show_build_guid": %s, "in_home_hub": %s, "ranch_block_id": %d, "ranch_role": %s, "ranch_slot": %d, "comprehension": %s, "panel_attrs": %s, "labor_info": %s, "talent_ids": %s, "pet_talent_id": %d, "feature_id": %d, "skills": %s, "genes": %s}',
    json_str(p.guid), math.floor(p.pet_id), json_str(p.name), math.floor(p.lv), math.floor(p.rank), math.floor(p.grade), math.floor(p.grade_rank),
    json_val(p.speed), json_val(p.mount_speed), math.floor(p.mount_roulette_pos), json_val(p.satiety),
    math.floor(p.favor_lv), json_val(p.favor_val), json_str(p.hero_id), math.floor(p.catch_lv), math.floor(p.catch_item), math.floor(p.mutation_times), json_val(p.mutation_info),
    math.floor(p.special), math.floor(p.color),
    p.is_flash and "true" or "false", p.is_color and "true" or "false", p.is_special and "true" or "false", p.is_lock and "true" or "false",
    math.floor(p.box_index), json_str(p.box_name), math.floor(p.box_slot), json_val(p.work_build_guid), math.floor(p.work_build_id), math.floor(p.work_block_id),
    math.floor(p.work_status), p.work_pause and "true" or "false", math.floor(p.capacity_id), json_val(p.show_build_guid), p.in_home_hub and "true" or "false",
    math.floor(p.ranch_block_id), json_str(p.ranch_role), math.floor(p.ranch_slot),
    json_val(p.comprehension, nil, "comprehension"), json_val(p.panel_attrs), json_val(p.labor_info, nil, "labor_info"),
    json_val(p.talent_ids, nil, "talent_ids"), math.floor(p.pet_talent_id), math.floor(p.feature_id), json_val(p.skills, nil, "skills"), json_val(p.genes, nil, "genes")
  )
end

local pets = c.pets
c.pet_json_by_guid = c.pet_json_by_guid or {}

-- 静态配表按 ID 缓存在内存中：同一次游戏进程内名称/描述/效率表不会变，仅对新出现的 ID 增量查表。
local tpl_cache = package.loaded["__kogyoku_tpl_cache"]
local owner_key = tostring(c.owner or "")
if type(tpl_cache) ~= "table" or (owner_key ~= "" and tpl_cache.owner ~= "" and tpl_cache.owner ~= owner_key) then
  tpl_cache = {
    owner = owner_key,
    labor_eff = {},
    six_dim_names = {},
    six_dim_loaded = false,
    labor_names = {},
    home_talents = {},
    skill_info = {},
    gene_names = {},
    gene_desc = {},
    feature_names = {},
    talent_grade_names = {},
    talent_grade_loaded = false,
    build_names = {},
    catch_item_names = {},
    hero_names = {},
  }
  package.loaded["__kogyoku_tpl_cache"] = tpl_cache
elseif owner_key ~= "" and tpl_cache.owner == "" then
  tpl_cache.owner = owner_key
end

local fin = c.fin
if type(fin) ~= "table" then
  table.sort(pets, function(a, b)
    if a.box_index ~= b.box_index then return a.box_index < b.box_index end
    if a.box_slot ~= b.box_slot then return a.box_slot < b.box_slot end
    return a.pet_id < b.pet_id
  end)

  local species = {}
  for _, sp in pairs(c.species_map) do species[#species + 1] = sp end
  table.sort(species, function(a, b)
    if a.count ~= b.count then return a.count > b.count end
    return a.pet_id < b.pet_id
  end)

  local labor_grades, used_labors, used_genes, used_talents = {}, {}, {}, {}
  local used_skills, used_features, used_grades, used_catch_items, used_heroes = {}, {}, {}, {}, {}
  for i = 1, #pets do
    local p = pets[i]
    if type(p.labor_info) == "table" then
      for _, lb in pairs(p.labor_info) do
        if type(lb) == "table" then
          local lid = tonumber(lb.laborId)
          if lid then used_labors[lid] = true end
          local g = tonumber(lb.laborGrade) or 0
          if g > 0 then labor_grades[g] = true end
        end
      end
    end
    if type(p.genes) == "table" then
      for _, gn in pairs(p.genes) do
        if type(gn) == "table" and tonumber(gn.gene_id) then used_genes[tonumber(gn.gene_id)] = true end
      end
    end
    if type(p.talent_ids) == "table" then
      for _, tid in pairs(p.talent_ids) do
        if tonumber(tid) and tonumber(tid) > 0 then used_talents[tonumber(tid)] = true end
      end
    end
    if type(p.skills) == "table" then
      for _, sk in pairs(p.skills) do
        if type(sk) == "number" and sk > 0 then
          used_skills[sk] = true
        elseif type(sk) == "table" then
          local sid = tonumber(sk.skill_id or sk.skillId or sk.id) or 0
          if sid > 0 then used_skills[sid] = true end
        end
      end
    end
    if p.feature_id and p.feature_id > 0 then used_features[p.feature_id] = true end
    if p.pet_talent_id and p.pet_talent_id > 0 then used_grades[p.pet_talent_id] = true end
    if p.catch_item and p.catch_item > 0 then used_catch_items[p.catch_item] = true end
    if p.hero_id and p.hero_id ~= "0" then used_heroes[p.hero_id] = true end
  end

  local function keys_of(set)
    local arr = {}
    for k in pairs(set) do arr[#arr + 1] = k end
    return arr
  end

  fin = {
    phase = 1,
    species = species,
    labor_grades = keys_of(labor_grades),
    used_labors = keys_of(used_labors),
    used_genes = keys_of(used_genes),
    used_talents = keys_of(used_talents),
    used_skills = keys_of(used_skills),
    used_features = keys_of(used_features),
    used_catch_items = keys_of(used_catch_items),
    used_heroes = keys_of(used_heroes),
    used_builds = keys_of(c.used_build_ids or {}),
    pet_catalog = {},
    labor_eff = {},
    six_dim_names = {},
    labor_names = {},
    gene_names = {},
    gene_desc = {},
    home_talents = {},
    skill_info = {},
    feature_names = {},
    talent_grade_names = {},
    comprehension_rank_names = {},
    build_names = {},
    catch_item_names = {},
    hero_names = {},
    idx = 1,
    pet_lines = {},
  }
  c.fin = fin
  if over_budget() then return "more" end
end

local function find_tpl_for_id(sample_id, preferred_names, validator)
  if not sample_id or type(L_GameTpl) ~= "table" then return nil, nil end
  if type(preferred_names) == "table" then
    for _, pname in ipairs(preferred_names) do
      local okFn, fn = pcall(function() return L_GameTpl[pname] end)
      if okFn and type(fn) == "function" then
        local okT, tpl = pcall(fn, L_GameTpl)
        if okT and type(tpl) == "table" and type(tpl.getTplById) == "function" then
          local okR, row = pcall(tpl.getTplById, tpl, sample_id)
          if okR and row ~= nil and (not validator or validator(tpl, row)) then
            return tpl, pname
          end
        end
      end
    end
  end
  local mt = getmetatable(L_GameTpl)
  local sources = { L_GameTpl }
  if type(mt) == "table" and type(mt.__index) == "table" then sources[#sources + 1] = mt.__index end
  local candidates = {}
  local seen = {}
  for _, src in ipairs(sources) do
    for k, fn in pairs(src) do
      if type(k) == "string" and type(fn) == "function" and not seen[k] and k:sub(1, 3) == "get" and k:sub(-3) == "Tpl" then
        local kl = k:lower()
        if not kl:find("duel") and (kl:find("talent") or kl:find("buff") or kl:find("skill") or kl:find("home") or kl:find("pet") or kl:find("gene") or kl:find("dna") or kl:find("labor")) then
          seen[k] = true
          candidates[#candidates + 1] = { name = k, fn = fn }
        end
      end
    end
  end
  table.sort(candidates, function(a, b) return a.name < b.name end)
  for _, cand in ipairs(candidates) do
    local okT, tpl = pcall(cand.fn, L_GameTpl)
    if okT and type(tpl) == "table" and type(tpl.getTplById) == "function" then
      local okR, row = pcall(tpl.getTplById, tpl, sample_id)
      if okR and row ~= nil and (not validator or validator(tpl, row)) then
        return tpl, cand.name
      end
    end
  end
  return nil, nil
end

local function read_tpl_text(tpl, row, fn_list)
  for _, fn in ipairs(fn_list) do
    if type(tpl[fn]) == "function" then
      local ok, v = pcall(tpl[fn], tpl, row)
      if ok and type(v) == "string" and #v > 0 then return v end
    end
  end
  return ""
end

local function lookup_skill_desc_cd(skillLvTpl, sid, slv)
  if not skillLvTpl then return "", 0 end
  local okR, lrow = pcall(function() return skillLvTpl:getTplById(sid, slv or 1) end)
  if (not okR or not lrow) then
    okR, lrow = pcall(function() return skillLvTpl:getTplById(sid) end)
  end
  if not okR or not lrow then return "", 0 end
  local desc = read_tpl_text(skillLvTpl, lrow, { "getSkillDescribe", "getSkillDesc", "getDescribe", "getDesc", "getDescription", "getDes" })
  local cd = 0
  for _, fn in ipairs({ "getCd", "getCoolDown", "getSkillCd", "getCooldown" }) do
    if type(skillLvTpl[fn]) == "function" then
      local okC, cv = pcall(skillLvTpl[fn], skillLvTpl, lrow)
      if okC and type(cv) == "number" then cd = cv; break end
    end
  end
  if cd == 0 and type(lrow) == "table" then
    cd = tonumber(lrow.cd or lrow.coolDown or lrow.skillCd) or 0
  end
  return desc, cd
end

-- Phase 1: 实时读取已解锁奇波图鉴 (L_CatalogStore:getAllCatalog)，绝不缓存。
if fin.phase == 1 then
  if type(L_CatalogStore) == "table" then
    local okC, allC = pcall(function() return L_CatalogStore:getAllCatalog() end)
    if okC and type(allC) == "table" then
      local cmap = type(allC.petCatalogMap) == "table" and allC.petCatalogMap or {}
      local cdetail = type(allC.petCatalog) == "table" and allC.petCatalog or {}
      local seen_cid = {}
      local function add_cat(pid_raw)
        local pid = tonumber(pid_raw)
        if not pid or pid <= 0 or seen_cid[pid] then return end
        seen_cid[pid] = true
        local st = tonumber(cmap[pid] or cmap[tostring(pid)]) or 0
        local dt = cdetail[pid] or cdetail[tostring(pid)]
        local entry = {
          pet_id = pid,
          status = st,
          lv = 0,
          exp = 0,
          rewarded_lv = 0,
          obtain_count = 0,
          report_reward_times = 0,
          star_colors = {},
          tasks = {}
        }
        if type(dt) == "table" then
          entry.lv = tonumber(dt.lv) or 0
          entry.exp = tonumber(dt.exp) or 0
          entry.rewarded_lv = tonumber(dt.rewardedLv) or 0
          entry.obtain_count = tonumber(dt.obtainCount) or 0
          entry.report_reward_times = tonumber(dt.reportRewardTimes) or 0
          if type(dt.starColors) == "table" then
            local sc = {}
            for _, v in pairs(dt.starColors) do
              local nv = tonumber(v)
              if nv and nv > 0 then sc[#sc + 1] = nv end
            end
            table.sort(sc)
            entry.star_colors = sc
          end
          if type(dt.tasks) == "table" then
            local ts = {}
            for _, t in pairs(dt.tasks) do
              if type(t) == "table" then
                ts[#ts + 1] = {
                  task_id = tonumber(t.task_id) or 0,
                  count = tonumber(t.count) or 0,
                  complete = t.complete == true
                }
              end
            end
            table.sort(ts, function(a, b) return a.task_id < b.task_id end)
            entry.tasks = ts
          end
        end
        local star_soul_limit = 5
        local remaining = star_soul_limit - entry.report_reward_times
        if remaining < 0 then remaining = 0 end
        entry.star_soul_remaining = remaining
        entry.star_soul_done = entry.report_reward_times >= star_soul_limit
        fin.pet_catalog[#fin.pet_catalog + 1] = entry
      end
      for k in pairs(cmap) do add_cat(k) end
      for k in pairs(cdetail) do add_cat(k) end
      table.sort(fin.pet_catalog, function(a, b) return a.pet_id < b.pet_id end)
    end
  end
  fin.phase = 2
  fin.idx = 1
  if over_budget() then return "more" end
end

-- Phase 2: 劳作效率 + 六维/工种/特性/评级/建筑/星结卡/角色名（均按 ID 增量缓存）。
if fin.phase == 2 then
  if type(L_GameTpl) == "table" then
    local missing_eff = {}
    for _, g in ipairs(fin.labor_grades) do
      local k = tostring(g)
      local cached = tpl_cache.labor_eff[k]
      if cached ~= nil then
        if cached ~= false then fin.labor_eff[k] = cached end
      else
        missing_eff[#missing_eff + 1] = g
      end
    end
    if #missing_eff > 0 then
      local okEff, eff_tpl = pcall(function() return L_GameTpl:getHomeLaborEfficiencyTpl() end)
      if okEff and eff_tpl ~= nil then
        for _, g in ipairs(missing_eff) do
          local k = tostring(g)
          local okRow, row = pcall(function() return eff_tpl:getTplById(g) end)
          local item = nil
          if okRow and row ~= nil then
            item = {}
            for _, fld in ipairs({ "GatherTimeReduct", "WaterTimeReduct", "SeedHarvest", "SeedRecycle",
              "PastureTimeReduct", "AccessoryTimeReduct", "EggTimeReduct", "TimeReduct" }) do
              local okv, v = pcall(function() return row[fld] end)
              if okv and type(v) == "number" then item[fld] = math.floor(v) end
            end
            if next(item) == nil then item = nil end
          end
          tpl_cache.labor_eff[k] = item or false
          if item then fin.labor_eff[k] = item end
        end
      end
    end

    if not tpl_cache.six_dim_loaded then
      local okB, btpl = pcall(function() return L_GameTpl:getBattleInfoTpl() end)
      if okB and btpl then
        for _, aid in ipairs({ 1, 3, 5, 7, 229, 230 }) do
          local okR, row = pcall(function() return btpl:getTplById(aid) end)
          if okR and row then
            local okN, nm = pcall(function() return btpl:getName(row) end)
            if okN and type(nm) == "string" and #nm > 0 then tpl_cache.six_dim_names[tostring(aid)] = nm end
          end
        end
        tpl_cache.six_dim_loaded = true
      end
    end
    for k, v in pairs(tpl_cache.six_dim_names) do fin.six_dim_names[k] = v end

    local missing_labors = {}
    for _, lid in ipairs(fin.used_labors) do
      local k = tostring(lid)
      local cached = tpl_cache.labor_names[k]
      if cached ~= nil then
        if cached ~= false then fin.labor_names[k] = cached end
      else
        missing_labors[#missing_labors + 1] = lid
      end
    end
    if #missing_labors > 0 then
      local laborTpl = nil
      for _, mname in ipairs({ "getHomeLaborTypeTpl", "getHomeLaborTpl", "getLaborTypeTpl", "getPetLaborTpl" }) do
        if type(L_GameTpl[mname]) == "function" then
          local okL, t = pcall(function() return L_GameTpl[mname](L_GameTpl) end)
          if okL and t then laborTpl = t; break end
        end
      end
      if laborTpl then
        for _, lid in ipairs(missing_labors) do
          local k = tostring(lid)
          local found = false
          local okR, row = pcall(function() return laborTpl:getTplById(lid) end)
          if okR and row then
            for _, fn in ipairs({ "getLaborName", "getName", "getTitle" }) do
              if type(laborTpl[fn]) == "function" then
                local okN, nm = pcall(function() return laborTpl[fn](laborTpl, row) end)
                if okN and type(nm) == "string" and #nm > 0 then found = nm; break end
              end
            end
          end
          tpl_cache.labor_names[k] = found
          if found then fin.labor_names[k] = found end
        end
      end
    end

    local missing_feat = {}
    for _, fid in ipairs(fin.used_features) do
      local k = tostring(fid)
      local cached = tpl_cache.feature_names[k]
      if cached ~= nil then
        if cached ~= false then fin.feature_names[k] = cached end
      else
        missing_feat[#missing_feat + 1] = fid
      end
    end
    if #missing_feat > 0 then
      local featTpl = nil
      for _, mname in ipairs({ "getPetFeatureTpl", "getFeatureTpl", "getPetPersonalityTpl" }) do
        if type(L_GameTpl[mname]) == "function" then
          local okT, t = pcall(function() return L_GameTpl[mname](L_GameTpl) end)
          if okT and t then featTpl = t; break end
        end
      end
      if featTpl then
        for _, fid in ipairs(missing_feat) do
          local k = tostring(fid)
          local okR, row = pcall(featTpl.getTplById, featTpl, fid)
          local val = false
          if okR and row ~= nil then
            val = { name = read_tpl_text(featTpl, row, { "getFeature", "getFeatureName", "getTitle" }) }
          end
          tpl_cache.feature_names[k] = val
          if val then fin.feature_names[k] = val end
        end
      end
    end

    if not tpl_cache.talent_grade_loaded then
      local gradeTpl = nil
      for _, mname in ipairs({ "getPetTalentGradeTpl", "getPetGradeTpl", "getPetTalentTpl" }) do
        if type(L_GameTpl[mname]) == "function" then
          local okT, t = pcall(function() return L_GameTpl[mname](L_GameTpl) end)
          if okT and t then gradeTpl = t; break end
        end
      end
      if gradeTpl then
        for gid = 1, 12 do
          local okR, row = pcall(gradeTpl.getTplById, gradeTpl, gid)
          if okR and type(row) == "table" then
            local gnm = tostring(row.name or "")
            if #gnm > 0 then
              tpl_cache.talent_grade_names[tostring(gid)] = { name = gnm, range = num_array(row.grade) }
            end
          end
        end
        tpl_cache.talent_grade_loaded = true
      end
    end
    for k, v in pairs(tpl_cache.talent_grade_names) do fin.talent_grade_names[k] = v end
    local fallback_ranks = { "F", "E", "D", "C", "B", "A", "S", "SS", "SSS" }
    for lv = 1, 9 do
      local k = tostring(lv)
      local from_tpl = fin.talent_grade_names[k] and fin.talent_grade_names[k].name or ""
      fin.comprehension_rank_names[k] = (#from_tpl > 0) and from_tpl or fallback_ranks[lv]
    end

    local missing_builds = {}
    for _, bid in ipairs(fin.used_builds) do
      local k = tostring(bid)
      local cached = tpl_cache.build_names[k]
      if cached ~= nil then
        if cached ~= false then fin.build_names[k] = cached end
      else
        missing_builds[#missing_builds + 1] = bid
      end
    end
    if #missing_builds > 0 then
      local bldTpl = nil
      for _, mname in ipairs({ "getHomeBuildingTpl", "getHomeBuildTpl" }) do
        if type(L_GameTpl[mname]) == "function" then
          local okT, t = pcall(function() return L_GameTpl[mname](L_GameTpl) end)
          if okT and t then bldTpl = t; break end
        end
      end
      if bldTpl then
        for _, bid in ipairs(missing_builds) do
          local k = tostring(bid)
          local okR, row = pcall(bldTpl.getTplById, bldTpl, bid)
          local val = false
          if okR and row ~= nil then
            local bnm = read_tpl_text(bldTpl, row, { "getName", "getBuildName", "getBuildingName", "getTitle" })
            if #bnm > 0 then val = bnm end
          end
          tpl_cache.build_names[k] = val
          if val then fin.build_names[k] = val end
        end
      end
    end

    local missing_ci = {}
    for _, cid in ipairs(fin.used_catch_items) do
      local k = tostring(cid)
      local cached = tpl_cache.catch_item_names[k]
      if cached ~= nil then
        if cached ~= false then fin.catch_item_names[k] = cached end
      else
        missing_ci[#missing_ci + 1] = cid
      end
    end
    if #missing_ci > 0 then
      local okCI, ciTpl = pcall(function() return L_GameTpl:getCommonItemTpl() end)
      if okCI and ciTpl then
        for _, cid in ipairs(missing_ci) do
          local k = tostring(cid)
          local okR, row = pcall(ciTpl.getTplById, ciTpl, cid)
          local val = false
          if okR and row ~= nil then
            local cnm = read_tpl_text(ciTpl, row, { "getName", "getItemName", "getTitle" })
            if #cnm > 0 then val = cnm end
          end
          tpl_cache.catch_item_names[k] = val
          if val then fin.catch_item_names[k] = val end
        end
      end
    end

    local missing_heroes = {}
    for _, hguid in ipairs(fin.used_heroes) do
      local cached = tpl_cache.hero_names[hguid]
      if cached ~= nil then
        fin.hero_names[hguid] = cached
      else
        missing_heroes[#missing_heroes + 1] = hguid
      end
    end
    if #missing_heroes > 0 then
      local heroTpl = nil
      for _, mname in ipairs({ "getHeroTpl", "getHeroInfoTpl", "getRoleTpl" }) do
        if type(L_GameTpl[mname]) == "function" then
          local okT, t = pcall(function() return L_GameTpl[mname](L_GameTpl) end)
          if okT and t then heroTpl = t; break end
        end
      end
      local hero_by_guid = {}
      local function record_hero(h, fallback_key)
        if h == nil then return end
        local hg = nil
        if type(L_HeroStore) == "table" and type(L_HeroStore.getHeroGuid) == "function" then
          local okG, gv = pcall(L_HeroStore.getHeroGuid, L_HeroStore, h)
          if okG and gv ~= nil and tostring(gv) ~= "0" then hg = tostring(gv) end
        end
        if not hg then
          local okF, fv = pcall(function() return h.guid or h.hero_id or h.id end)
          if okF and fv ~= nil and tostring(fv) ~= "0" then hg = tostring(fv) end
        end
        if not hg and fallback_key ~= nil and tostring(fallback_key) ~= "0" then
          hg = tostring(fallback_key)
        end
        if hg then hero_by_guid[hg] = h end
      end
      if type(L_HeroStore) == "table" and type(L_HeroStore.getAllHero) == "function" then
        local okH, hlist = pcall(L_HeroStore.getAllHero, L_HeroStore)
        if okH and hlist ~= nil then
          if type(hlist) == "table" then
            for k, h in pairs(hlist) do record_hero(h, k) end
          else
            local okE, e = pcall(function() return hlist:GetEnumerator() end)
            if okE and e ~= nil then
              while e:MoveNext() do
                local cur = e.Current
                local okKV, k, v = pcall(function() return cur.Key, cur.Value end)
                if okKV and v ~= nil then record_hero(v, k) else record_hero(cur, nil) end
              end
              pcall(function() e:Dispose() end)
            end
          end
        end
      end
      for _, hguid in ipairs(missing_heroes) do
        local h = hero_by_guid[hguid]
        if h == nil and type(L_HeroStore) == "table" and type(L_HeroStore.getHero) == "function" then
          local okH, hv = pcall(L_HeroStore.getHero, L_HeroStore, tonumber(hguid) or hguid)
          if okH and hv ~= nil then h = hv end
        end
        local cfg_id = 0
        if h ~= nil then
          if type(L_HeroStore) == "table" and type(L_HeroStore.getHeroConfigId) == "function" then
            local okC, cv = pcall(L_HeroStore.getHeroConfigId, L_HeroStore, h)
            if okC and type(cv) == "number" and cv > 0 then cfg_id = cv end
          end
          if cfg_id == 0 then
            local okF, fv = pcall(function() return h.configId or h.config_id or h.heroConfigId or h.hero_config_id or h.heroId or h.id end)
            if okF and type(fv) == "number" and fv > 0 then cfg_id = fv end
          end
        end
        local hname = ""
        if cfg_id > 0 and heroTpl then
          local okR, row = pcall(heroTpl.getTplById, heroTpl, cfg_id)
          if okR and row ~= nil then
            hname = read_tpl_text(heroTpl, row, { "getName", "getHeroName", "getTitle" })
          end
        end
        local val = { config_id = cfg_id, name = hname }
        tpl_cache.hero_names[hguid] = val
        fin.hero_names[hguid] = val
      end
    end
  end
  fin.phase = 3
  fin.idx = 1
  if over_budget() then return "more" end
end

-- Phase 3: 家园天赋 + 技能 + 基因（数量较多，按 ID 增量缓存并受 2ms 时间片分帧）。
if fin.phase == 3 then
  if fin.missing_talents == nil then
    fin.missing_talents = {}
    for _, tid in ipairs(fin.used_talents) do
      local k = tostring(tid)
      local cached = tpl_cache.home_talents[k]
      if cached ~= nil then
        if cached ~= false then fin.home_talents[k] = cached end
      else
        fin.missing_talents[#fin.missing_talents + 1] = tid
      end
    end
    fin.missing_skills = {}
    for _, sid in ipairs(fin.used_skills) do
      local k = tostring(sid)
      local cached = tpl_cache.skill_info[k]
      if cached ~= nil then
        if cached ~= false then fin.skill_info[k] = cached end
      else
        fin.missing_skills[#fin.missing_skills + 1] = sid
      end
    end
    fin.missing_genes = {}
    for _, gid in ipairs(fin.used_genes) do
      local k = tostring(gid)
      local c_name = tpl_cache.gene_names[k]
      local c_desc = tpl_cache.gene_desc[k]
      if c_name ~= nil and c_desc ~= nil then
        if c_name ~= false then fin.gene_names[k] = c_name end
        if c_desc ~= false then fin.gene_desc[k] = c_desc end
      else
        fin.missing_genes[#fin.missing_genes + 1] = gid
      end
    end
    fin.t_idx, fin.s_idx, fin.g_idx = 1, 1, 1
  end

  if #fin.missing_talents > 0 and fin.t_idx <= #fin.missing_talents then
    if fin.talentTpl == nil then
      fin.talentTpl = find_tpl_for_id(
        fin.missing_talents[1],
        { "getHomeTalentTpl", "getPetHomeTalentTpl", "getHomePetTalentTpl", "getTalentTpl" },
        function(tpl, row)
          local nm = read_tpl_text(tpl, row, { "getTalentName", "getName", "getBuffName", "getSkillName", "getTitle" })
          return #nm > 0 and not nm:match("^%d+$")
        end
      ) or false
    end
    if fin.talentTpl then
      local tpl = fin.talentTpl
      while fin.t_idx <= #fin.missing_talents do
        local tid = fin.missing_talents[fin.t_idx]
        fin.t_idx = fin.t_idx + 1
        local k = tostring(tid)
        local okR, row = pcall(tpl.getTplById, tpl, tid)
        local val = false
        if okR and row ~= nil then
          local tname = read_tpl_text(tpl, row, { "getTalentName", "getName", "getBuffName", "getSkillName", "getTitle" })
          local tdesc = read_tpl_text(tpl, row, { "getTalentDescription", "getBuffDescription", "getSkillDescription", "getDesc", "getDescription", "getBuffDes", "getDes" })
          local tlv = 0
          for _, fn in ipairs({ "getTalentLevel", "getLevel", "getBuffLevel", "getSkillLevel" }) do
            if type(tpl[fn]) == "function" then
              local okL, lv = pcall(tpl[fn], tpl, row)
              if okL and type(lv) == "number" then tlv = lv; break end
            end
          end
          val = { name = tname, desc = tdesc, level = tlv }
        end
        tpl_cache.home_talents[k] = val
        if val then fin.home_talents[k] = val end
        if over_budget() then return "more" end
      end
    else
      fin.t_idx = #fin.missing_talents + 1
    end
  end

  if fin.skillLvTpl == nil and (#fin.missing_skills > 0 or #fin.missing_genes > 0) then
    local sl = false
    if type(L_GameTpl) == "table" and type(L_GameTpl.getSkillLevelTpl) == "function" then
      local okSL, t = pcall(function() return L_GameTpl:getSkillLevelTpl() end)
      if okSL and type(t) == "table" then sl = t end
    end
    fin.skillLvTpl = sl
  end

  if #fin.missing_skills > 0 and fin.s_idx <= #fin.missing_skills then
    if fin.skillTpl == nil then
      fin.skillTpl = find_tpl_for_id(fin.missing_skills[1], { "getSkillTpl", "getPetSkillTpl" }) or false
    end
    if fin.skillTpl then
      local tpl = fin.skillTpl
      local slTpl = fin.skillLvTpl or nil
      while fin.s_idx <= #fin.missing_skills do
        local sid = fin.missing_skills[fin.s_idx]
        fin.s_idx = fin.s_idx + 1
        local k = tostring(sid)
        local okR, row = pcall(tpl.getTplById, tpl, sid)
        local val = false
        if okR and row ~= nil then
          local sname = read_tpl_text(tpl, row, { "getName", "getSkillName", "getTitle" })
          local sdesc, scd = lookup_skill_desc_cd(slTpl, sid, 1)
          local elem = type(row) == "table" and num_array(row.skillElement) or nil
          val = { name = sname, desc = sdesc, cd = scd, element = elem }
        end
        tpl_cache.skill_info[k] = val
        if val then fin.skill_info[k] = val end
        if over_budget() then return "more" end
      end
    else
      fin.s_idx = #fin.missing_skills + 1
    end
  end

  if #fin.missing_genes > 0 and fin.g_idx <= #fin.missing_genes then
    if fin.geneTpl == nil then
      fin.geneTpl = find_tpl_for_id(fin.missing_genes[1], { "getPetDna", "getPetDnaTpl", "getPetGeneTpl", "getGeneTpl" }) or false
    end
    local tpl = fin.geneTpl or nil
    local slTpl = fin.skillLvTpl or nil
    while fin.g_idx <= #fin.missing_genes do
      local gid = fin.missing_genes[fin.g_idx]
      fin.g_idx = fin.g_idx + 1
      local k = tostring(gid)
      local gname = false
      if type(L_PetStore) == "table" then
        local okG, nm = pcall(function() return L_PetStore:getGeneDisplayName(gid) end)
        if okG and type(nm) == "string" and #nm > 0 then gname = nm end
      end
      local gdesc_val = false
      if tpl then
        local okR, row = pcall(tpl.getTplById, tpl, gid)
        if okR and row ~= nil then
          if not gname then
            local nm = read_tpl_text(tpl, row, { "getName", "getGeneName", "getTitle" })
            if #nm > 0 then gname = nm end
          end
          local gdesc = ""
          if type(tpl.getSkill) == "function" then
            local okSk, gsid = pcall(tpl.getSkill, tpl, row)
            if okSk and type(gsid) == "number" and gsid > 0 then
              gdesc = lookup_skill_desc_cd(slTpl, gsid, 1)
            end
          end
          local rarity = type(row) == "table" and tonumber(row.rarity) or 0
          local score = type(row) == "table" and tonumber(row.gradeScore) or 0
          local gtype = type(row) == "table" and tonumber(row.type) or 0
          gdesc_val = { desc = gdesc, rarity = rarity or 0, score = score or 0, type = gtype or 0 }
        end
      end
      tpl_cache.gene_names[k] = gname
      tpl_cache.gene_desc[k] = gdesc_val
      if gname then fin.gene_names[k] = gname end
      if gdesc_val then fin.gene_desc[k] = gdesc_val end
      if over_budget() then return "more" end
    end
  end

  fin.phase = 4
  fin.idx = 1
  if over_budget() then return "more" end
end

-- Phase 4: 分帧序列化奇波 JSON（已缓存的奇波直接复用，仅对新/变更奇波做 json_val）。
if fin.phase == 4 then
  local n = #pets
  local pet_lines = fin.pet_lines
  local cached_json = c.pet_json_by_guid
  while fin.idx <= n do
    local i = fin.idx
    fin.idx = i + 1
    local p = pets[i]
    local g = tostring(p.guid or "")
    local line = (g ~= "") and cached_json[g] or nil
    if type(line) ~= "string" then
      line = format_pet_json(p)
      if g ~= "" then cached_json[g] = line end
      pet_lines[i] = (i < n) and (line .. ",") or line
      if over_budget() and fin.idx <= n then return "more" end
    else
      pet_lines[i] = (i < n) and (line .. ",") or line
    end
  end
  fin.phase = 5
  if over_budget() then return "more" end
end

-- Phase 5: 拼接最终 JSON 并回写跨采集缓存。
local player_uid, player_name, player_lv, home_lv = "", "", 0, 0
if type(L_PlayerStore) == "table" then
  local okU, u = pcall(function() return L_PlayerStore:getPlayerId() end)
  if okU and u ~= nil and tostring(u) ~= "0" then
    player_uid = tostring(u)
    if type(L_PlayerManager) == "table" and type(L_PlayerManager.EncodePlayerUid) == "function" then
      local okE, eu = pcall(function() return L_PlayerManager:EncodePlayerUid(u) end)
      if (not okE or eu == nil or tostring(eu) == "0" or tostring(eu) == "") then
        okE, eu = pcall(function() return L_PlayerManager:EncodePlayerUid() end)
      end
      if okE and eu ~= nil and tostring(eu) ~= "0" and tostring(eu) ~= "" then
        player_uid = tostring(eu)
      end
    end
  end
  local okN, n = pcall(function() return L_PlayerStore:getPlayerName() end)
  if okN and type(n) == "string" then player_name = n end
  local okL, lv = pcall(function() return L_PlayerStore:getLv() end)
  if okL and type(lv) == "number" then player_lv = math.floor(lv) end
  local okB, bi = pcall(function() return L_PlayerStore:getPlayerBaseInfo() end)
  if okB and type(bi) == "table" and type(bi.home_lv) == "number" then home_lv = math.floor(bi.home_lv) end
end

local box_names = c.box_names
local box_used = c.box_used
local box_count = c.box_count
local box_limit = c.box_limit
local species = fin.species

local out = {}
out[#out + 1] = "{"
out[#out + 1] = '  "schema": 2,'
out[#out + 1] = '  "player_uid": ' .. json_str(player_uid) .. ','
out[#out + 1] = '  "player_name": ' .. json_str(player_name) .. ','
out[#out + 1] = '  "player_lv": ' .. player_lv .. ','
out[#out + 1] = '  "home_lv": ' .. home_lv .. ','
out[#out + 1] = '  "six_dim_names": ' .. json_val(fin.six_dim_names) .. ','
out[#out + 1] = '  "labor_names": ' .. json_val(fin.labor_names) .. ','
out[#out + 1] = '  "labor_efficiency": ' .. json_val(fin.labor_eff) .. ','
out[#out + 1] = '  "home_talents": ' .. json_val(fin.home_talents) .. ','
out[#out + 1] = '  "skill_info": ' .. json_val(fin.skill_info) .. ','
out[#out + 1] = '  "gene_names": ' .. json_val(fin.gene_names) .. ','
out[#out + 1] = '  "gene_desc": ' .. json_val(fin.gene_desc) .. ','
out[#out + 1] = '  "feature_names": ' .. json_val(fin.feature_names) .. ','
out[#out + 1] = '  "talent_grade_names": ' .. json_val(fin.talent_grade_names) .. ','
out[#out + 1] = '  "comprehension_rank_names": ' .. json_val(fin.comprehension_rank_names or {}) .. ','
out[#out + 1] = '  "build_names": ' .. json_val(fin.build_names) .. ','
out[#out + 1] = '  "catch_item_names": ' .. json_val(fin.catch_item_names) .. ','
out[#out + 1] = '  "hero_names": ' .. json_val(fin.hero_names) .. ','
out[#out + 1] = '  "home_stationed_count": ' .. (c.home_stationed_count or 0) .. ','
out[#out + 1] = '  "home_stationed_limit": ' .. (c.home_stationed_limit or 0) .. ','
out[#out + 1] = '  "home_labor_base": ' .. (c.home_labor_base or 0) .. ','
out[#out + 1] = '  "home_labor_limit": ' .. (c.home_labor_limit or 0) .. ','
out[#out + 1] = '  "pasture_base": ' .. (c.pasture_base or 0) .. ','
out[#out + 1] = '  "pasture_limit": ' .. (c.pasture_limit or 0) .. ','
out[#out + 1] = '  "home_hub_pet_guids": ' .. json_val(c.home_hub_guids, nil, "home_hub_pet_guids") .. ','
out[#out + 1] = '  "pet_catalog_count": ' .. #fin.pet_catalog .. ','
out[#out + 1] = '  "pet_catalog": ' .. json_val(fin.pet_catalog, nil, "pet_catalog") .. ','
out[#out + 1] = '  "ranchs": ' .. json_val(c.ranchs_list, nil, "ranchs") .. ','
out[#out + 1] = '  "total_pets": ' .. #pets .. ','
out[#out + 1] = '  "unique_species": ' .. #species .. ','
out[#out + 1] = '  "box_count": ' .. box_count .. ','
out[#out + 1] = '  "box_limit": ' .. box_limit .. ','
out[#out + 1] = '  "egg_count": ' .. (c.egg_count or 0) .. ','

out[#out + 1] = '  "boxes": ['
for bi = 1, box_count do
  local comma = (bi < box_count) and "," or ""
  out[#out + 1] = string.format(
    '    {"index": %d, "name": %s, "count": %d, "limit": %d}%s',
    bi, json_str(box_names[bi] or ("奇波小屋 " .. bi)), box_used[bi] or 0, box_limit, comma
  )
end
out[#out + 1] = "  ],"

out[#out + 1] = '  "species_counts": ['
for i = 1, #species do
  local sp = species[i]
  local bl = {}
  for bi in pairs(sp.box_set) do bl[#bl + 1] = bi end
  table.sort(bl)
  local bstr = {}
  for j = 1, #bl do bstr[#bstr + 1] = tostring(bl[j]) end
  local comma = (i < #species) and "," or ""
  out[#out + 1] = string.format(
    '    {"pet_id": %d, "name": %s, "count": %d, "flash_count": %d, "color_count": %d, "special_count": %d, "boxes": [%s]}%s',
    sp.pet_id, json_str(sp.name), sp.count, sp.flash_count, sp.color_count, sp.special_count, table.concat(bstr, ", "), comma
  )
end
out[#out + 1] = "  ],"

out[#out + 1] = '  "pets": ['
for i = 1, #fin.pet_lines do
  out[#out + 1] = fin.pet_lines[i]
end
out[#out + 1] = "  ]"
out[#out + 1] = "}"

if type(L_PetStore) == "table" and type(c.fps) == "table" and tostring(c.owner or "") ~= "" then
  local by_guid = {}
  local json_by_guid = {}
  for i = 1, #pets do
    local p = pets[i]
    if type(p) == "table" and tostring(p.guid or "") ~= "" then
      local g = tostring(p.guid)
      by_guid[g] = p
      if type(c.pet_json_by_guid[g]) == "string" then
        json_by_guid[g] = c.pet_json_by_guid[g]
      end
    end
  end
  package.loaded["__kogyoku_pet_cache"] = {
    owner = c.owner,
    header_fp = c.header_fp,
    total = c.total_all or #pets,
    fps = c.fps,
    pets_by_guid = by_guid,
    pet_json_by_guid = json_by_guid,
  }
end

package.loaded["__kogyoku_pet_plugin_ctx"] = nil
return table.concat(out, "\n") .. "\n"
]=],
}
