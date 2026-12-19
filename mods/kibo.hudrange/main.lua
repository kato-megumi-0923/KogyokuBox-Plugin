-- 特殊奇波超视距雷达 · 安全脉冲版
-- 平时保持游戏原值（外圈 1225，即 35 米，零写入）；按 V 短暂拉远并自动还原，
-- 按 F9 在「安全脉冲」与「常驻」之间切换；离开世界或停用模组时立即还原。

local mod = { manages_status = true }

local KEY_SCAN, KEY_PIN = 0x56, 0x78 -- V / F9
local BASE_OUTER, BASE_HUD = 1225, 100
local AUTO_SCAN_SEC = 3.0
local SAMPLE_GAP = 0.25
local COUNT_GAP = 1.0

local world_type -- AzurWorld 类型，查一次后复用
local target -- 当前 HUD 管理器
local target_tag -- 管理器标识，换图/换角色时会变
local baseline -- 接管前的原值
local pulse_left = 0
local pinned = false
local scan_blocked = true -- 新图需要先扫一次
local scene_seen
local scan_key, pin_key = false, false
local since_sample = 0
local since_count, special_now = 0, nil
local special_list, target_hint = {}, nil
local seen_ids, prev_count = {}, nil
local known_by_world = {}
local camera_type
local lua_mgr_type
local last_cmd = ""

local function number_at(g, obj, field)
  local ok, value = pcall(g.get, obj, field)
  if ok and type(value) == "number" then
    return value
  end
end

local function special_kind_label(st, ci)
  if st == 1 then return "异色" end
  if st == 2 then return "闪光" end
  if st == 3 then return "闪光异色" end
  if st == 4 then return "星彩" end
  if st == 5 then return "闪光星彩" end
  if ci and ci ~= 0 then return "星彩" end
  return "特殊"
end

local function relative_dir_label(dx, dz, fx, fz)
  local flen = fx * fx + fz * fz
  local dlen = dx * dx + dz * dz
  if flen < 1e-6 or dlen < 1e-6 then
    return nil
  end
  local dot_fwd = dx * fx + dz * fz
  local dot_right = dx * fz - dz * fx
  local deg = math.deg(math.atan(dot_right, dot_fwd))
  if deg >= -22.5 and deg < 22.5 then return "正前" end
  if deg >= 22.5 and deg < 67.5 then return "右前" end
  if deg >= 67.5 and deg < 112.5 then return "右侧" end
  if deg >= 112.5 and deg < 157.5 then return "右后" end
  if deg >= 157.5 or deg < -157.5 then return "后方" end
  if deg >= -157.5 and deg < -112.5 then return "左后" end
  if deg >= -112.5 and deg < -67.5 then return "左侧" end
  return "左前"
end

local function camera_pose(g)
  camera_type = camera_type or g.find("UnityEngine", "Camera")
  if not camera_type then
    return nil
  end
  local okc, cam = pcall(g.invoke, camera_type, "get_main", {})
  if not okc or not cam then
    return nil
  end
  local okt, tr = pcall(g.invoke, cam, "get_transform", {})
  if not okt or not tr then
    return nil
  end
  local okp, pos = pcall(g.invoke, tr, "get_position", {})
  if not okp or not pos then
    return nil
  end
  local cx = number_at(g, pos, "x")
  local cy = number_at(g, pos, "y")
  local cz = number_at(g, pos, "z")
  if not cx or not cy or not cz then
    return nil
  end
  local fx, fz = 0, 0
  local okf, fwd = pcall(g.invoke, tr, "get_forward", {})
  if okf and fwd then
    fx = number_at(g, fwd, "x") or 0
    fz = number_at(g, fwd, "z") or 0
  end
  return cx, cy, cz, fx, fz
end

local function compute_target_hint(g, list)
  if type(list) ~= "table" or #list == 0 then
    return nil
  end
  local function format_head(kind, name)
    if type(name) == "string" and name ~= "" then
      return kind .. "·" .. name
    end
    return kind
  end
  local cx, _, cz, fx, fz = camera_pose(g)
  if not cx then
    return format_head(list[1].kind, list[1].name)
  end
  local best, best_d
  for _, item in ipairs(list) do
    if item.x and item.z then
      local dx, dz = item.x - cx, item.z - cz
      local d = math.sqrt(dx * dx + dz * dz)
      if not best_d or d < best_d then
        best_d = d
        best = { kind = item.kind, name = item.name, dx = dx, dz = dz, dist = d }
      end
    end
  end
  if not best then
    return format_head(list[1].kind, list[1].name)
  end
  local meters = math.floor(best.dist + 0.5)
  local dir = relative_dir_label(best.dx, best.dz, fx, fz)
  local head = format_head(best.kind, best.name)
  if dir then
    return string.format("%s · %s %dm", head, dir, meters)
  end
  return string.format("%s · %dm", head, meters)
end

local function read_vec3(g, v)
  if not v then
    return nil
  end
  local x = number_at(g, v, "x")
  local y = number_at(g, v, "y")
  local z = number_at(g, v, "z")
  if x and y and z then
    return x, y, z
  end
end

local function hud_target_positions(g, manager)
  local map = {}
  local ok, dict = pcall(g.get, manager, "m_MainScreenTipsTargets")
  if not ok or not dict then
    return map
  end
  local okv, vals = pcall(g.invoke, dict, "get_Values", {})
  if not okv or not vals then
    return map
  end
  local oke, en = pcall(g.invoke, vals, "GetEnumerator", {})
  if not oke or not en then
    return map
  end
  while true do
    local okm, more = pcall(g.invoke, en, "MoveNext", {})
    if not okm or more ~= true then
      break
    end
    local okcur, t = pcall(g.invoke, en, "get_Current", {})
    if okcur and t then
      local wid = number_at(g, t, "WorldMapId")
      local okhp, hp = pcall(g.get, t, "HasRefreshPosition")
      if wid and okhp and hp == true then
        local okp, pos = pcall(g.get, t, "RefreshPosition")
        if okp and pos then
          local x, y, z = read_vec3(g, pos)
          if x and (x ~= 0 or y ~= 0 or z ~= 0) then
            local cid = 0
            local okeh, eh = pcall(g.get, t, "EntityHandle")
            if okeh and eh then
              local oken, ent = pcall(g.get, eh, "<entity>k__BackingField")
              if oken and ent then
                local okdt, dt = pcall(g.get, ent, "data")
                if okdt and dt then
                  local okci, c = pcall(g.invoke, dt, "get_configId", {})
                  if okci and type(c) == "number" and c > 0 then
                    cid = c
                  end
                end
              end
            end
            map[wid] = { x = x, y = y, z = z, cid = cid }
          end
        end
      end
    end
  end
  return map
end

local function current_world_id(g, world_cls)
  local okp, pc = pcall(g.invoke, world_cls, "get_proxyCenter", {})
  if okp and pc then
    local okcp, cp = pcall(g.get, pc, "curProxy")
    if okcp and cp then
      local wid = number_at(g, cp, "<worldId>k__BackingField")
      if wid and wid ~= 0 then
        return wid
      end
    end
  end
  return 0
end

local function clean_lang_name(raw)
  if raw == nil then return nil end
  local s = tostring(raw):gsub(":%s*%-?%d+%s*$", ""):gsub("^%s*(.-)%s*$", "%1")
  if s == "" or s == "nil" or s:sub(1, 1) == ":" or s:match("^%d+$") then
    return nil
  end
  return s
end

-- 返回 name, exact：
-- 1. 优先读运行时已加载实体（SpecialMonsterHudManager.EntityHandle 或 EnemyGroupMgr.EnemyGroupUnit），100% 精准；
-- 2. 远距离未进 AOI 时按 spawner.objectType 区分固定组(50 -> TDWorldEnemyGroupTable)与随机组(51 -> TDWorldEnemyGroupRandomTable)，
--    严禁把 RandomEnemies(51) 的 expandId 误当成 TDWorldEnemyGroupTable ID（否则 4001 会撞车小芽狐）；
-- 3. 远距离随机池有多种候选怪时标记 exact=false，待玩家走近进 AOI 后自动升级为精准名称。
local function lookup_enemy_name(g, wid, oid, sd, tip_cid)
  if not oid or oid <= 0 then return nil, false end
  lua_mgr_type = lua_mgr_type or g.find("Lens.Framework.Managers", "LuaManager")
  if not lua_mgr_type then return nil, false end
  local ok_started, started = pcall(g.invoke, lua_mgr_type, "IsLuaStarted", {})
  if not ok_started or started ~= true then return nil, false end
  local sidx = (sd and number_at(g, sd, "<SpecialIndex>k__BackingField")) or 0
  local code = string.format([[
    local wid, oid, sidx, tip_cid = %d, %d, %d, %d
    local T = CS.Azur.Gameplay.Table
    local AW = CS.Lens.Gameplay.Modules.Azur.AzurWorld
    local function clean(v)
      if v == nil then return nil end
      local s = tostring(v):gsub(":%%s*%%-?%%d+%%s*$", ""):gsub("^%%s*(.-)%%s*$", "%%1")
      if s == "" or s == "nil" or s:sub(1, 1) == ":" or s:match("^%%d+$") then return nil end
      return s
    end
    local function name_from_enemy_id(eid)
      if not eid or eid <= 0 then return nil end
      local oke, en = pcall(function() return T.TDEnemyTable.GetData(eid) end)
      if oke and en then return clean(en.name) end
      return nil
    end
    local function name_from_group(gid)
      if not gid or gid <= 0 then return nil end
      local okg, grp = pcall(function() return T.TDWorldEnemyGroupTable.GetData(gid) end)
      if not okg or not grp or grp.enemyList == nil then return nil end
      local el = grp.enemyList
      local eid = 0
      if type(el) == "string" then
        local ids = {}
        for tok in el:gmatch("%%d+") do ids[#ids + 1] = tonumber(tok) end
        eid = ids[sidx + 1] or ids[1] or 0
      else
        local okc, n = pcall(function() return el.Length or el.Count end)
        if okc and type(n) == "number" and n > 0 then
          local pick = (sidx >= 0 and sidx < n) and sidx or 0
          local oki, v = pcall(function() return el[pick] end)
          if oki and type(v) == "number" then eid = v end
        end
      end
      return name_from_enemy_id(eid)
    end

    -- 1A. 优先读取 HUD 指引已绑定的真实实体 configId（近距离进 AOI 后最准）
    if tip_cid > 0 then
      local nm = name_from_enemy_id(tip_cid)
      if nm then return "E:" .. nm end
    end

    -- 1B. 其次读取已创建的运行时 EnemyGroupUnit（随机池此时已确定真实 GroupID）
    local oku, unitName = pcall(function()
      local egm = AW.EnemyGroupMgr
      local units = egm and egm:GetAllCreateEnemyGroupUnits()
      if not units then return nil end
      local en = units:GetEnumerator()
      while en:MoveNext() do
        local u = en.Current
        if u and u.ObjID == oid and u.GroupID and u.GroupID > 0 then
          local nm = name_from_group(u.GroupID)
          if nm then return nm end
        end
      end
      return nil
    end)
    if oku and unitName then return "E:" .. unitName end

    -- 2. 远距离未进 AOI 时查静态配置表
    local sid, expandId = 0, 0
    local ok1, svc = pcall(function() return AW.service.map end)
    if ok1 and svc then
      local okd, d = pcall(function() return svc:GetDynamicData(oid) end)
      if okd and d then
        if d.spawnerId and d.spawnerId > 0 then sid = d.spawnerId end
        if d.expandId and d.expandId > 0 then expandId = d.expandId end
      end
    end
    if type(L_GameTpl) == "table" and (sid <= 0 or expandId <= 0) then
      local okw, wt = pcall(function() return L_GameTpl:getWorldMapTpl() end)
      if okw and wt then
        local okr, row = pcall(function() return wt:getTplById(wid, oid) end)
        if okr and row then
          if sid <= 0 then
            local oks, v = pcall(function() return wt:getSpawnerId(row) end)
            if oks and type(v) == "number" and v > 0 then sid = v
            elseif row.spawnerId and row.spawnerId > 0 then sid = row.spawnerId end
          end
          if expandId <= 0 then
            local oke, ev = pcall(function() return wt:getExpandId(row) end)
            if oke and type(ev) == "number" and ev > 0 then expandId = ev
            elseif row.expandId and row.expandId > 0 then expandId = row.expandId end
          end
        end
      end
    end

    local sp, objType = nil, 0
    if sid > 0 then
      local oksp, spRow = pcall(function() return T.TDWorldSpawnerTable.GetData(sid) end)
      if oksp and spRow then
        sp = spRow
        objType = tonumber(sp.objectType) or 0
      end
    end

    -- objectType=51 为 RandomEnemies：expandId 指向 TDWorldEnemyGroupRandomTable，而非 TDWorldEnemyGroupTable
    if objType == 51 then
      if expandId > 0 and type(L_GameTpl) == "table" then
        local okrt, rt = pcall(function() return L_GameTpl:getWorldEnemyGroupRandomTpl() end)
        local okrr, rrow = okrt and rt and pcall(function() return rt:getTplById(expandId) end)
        if okrr and rrow and type(rrow.enemyGroupRandom) == "table" then
          local cands, seen = {}, {}
          for k, item in pairs(rrow.enemyGroupRandom) do
            local gid = 0
            if type(item) == "string" then
              gid = tonumber(item:match("^%%s*(%%d+)")) or 0
            elseif type(item) == "table" then
              gid = tonumber(item[1]) or 0
            elseif type(k) == "number" and k %% 2 == 1 then
              gid = tonumber(item) or 0
            end
            local nm = name_from_group(gid)
            if nm and not seen[nm] then
              seen[nm] = true
              cands[#cands + 1] = nm
            end
          end
          if #cands == 1 then return "E:" .. cands[1] end
          if #cands == 2 then return "R:" .. cands[1] .. "/" .. cands[2] end
        end
      end
      return ""
    end

    -- 通用固定刷怪点（如 objectType=50, spawnerId=99010）会把具体怪物组写在 TDWorldmap.expandId 上
    if expandId > 0 then
      local nm = name_from_group(expandId)
      if nm then return "E:" .. nm end
    end
    if not sp or objType == 50 then return "" end
    local spName = clean(sp.name)
    local resId = tonumber(sp.resourceId) or 0
    if resId > 0 then
      local nm = name_from_group(resId)
      if nm then return "E:" .. nm end
    end
    if spName then return "E:" .. spName end
    if resId > 0 then
      local nm = name_from_enemy_id(resId)
      if nm then return "E:" .. nm end
    end
    return ""
  ]], wid or 0, oid, sidx, tip_cid or 0)
  local okr, arr = pcall(g.invoke, lua_mgr_type, "DoString", { "System.String" }, code)
  if not okr or not arr then return nil, false end
  local okv, val = pcall(g.invoke, arr, "GetValue", { "System.Int32" }, 0)
  if not okv or type(val) ~= "string" or val == "" then return nil, false end
  local exact = true
  if val:sub(1, 2) == "E:" then
    val = val:sub(3)
    exact = true
  elseif val:sub(1, 2) == "R:" then
    val = val:sub(3)
    exact = false
  end
  local cleaned = clean_lang_name(val)
  return cleaned, (cleaned ~= nil and exact)
end

local function lookup_server_kind(g, world_cls, wid, oid, tip_cid)
  local oks, svc = pcall(g.invoke, world_cls, "get_service", {})
  if not oks or not svc then return nil, nil, false end
  local okm, map_svc = pcall(g.get, svc, "map")
  if not okm or not map_svc then return nil, nil, false end
  local oksm, srv = pcall(g.get, map_svc, "m_Server")
  if not oksm or not srv then return nil, nil, false end
  local okd, dict = pcall(g.get, srv, "m_ObjectServerDatas")
  if not okd or not dict then return nil, nil, false end
  local oki, obj = pcall(g.invoke, dict, "get_Item", { "System.Int32" }, oid)
  if not oki or not obj then return nil, nil, false end
  local oksd, sd = pcall(g.get, obj, "_syncData")
  if not oksd or not sd then return nil, nil, false end
  local st = number_at(g, sd, "<SpecialType>k__BackingField") or 0
  local sv = number_at(g, sd, "<SpecialValue>k__BackingField") or 0
  local ci = number_at(g, sd, "<ColorfulId>k__BackingField") or 0
  if st ~= 0 or sv ~= 0 or ci ~= 0 then
    local name, exact = lookup_enemy_name(g, wid, oid, sd, tip_cid)
    return special_kind_label(st, ci), name, exact
  end
  return nil, nil, false
end

-- 每 0.25s 捕获一次 SpecialMonsterHudManager.m_MainScreenTipsTargets 的瞬时坐标，
-- 防止传送/回主城时游戏只闪一下指引就清空导致 1 秒轮询漏抓；
-- 同时校验 hadVaildSpecialMon 过滤切图瞬间残留的旧图目标，并立刻查出真实类型（星彩/闪光/异色）。
local function capture_hud_targets(ctx, g, manager, world_cls)
  local hud_pos = hud_target_positions(g, manager)
  local has_any = false
  for _ in pairs(hud_pos) do
    has_any = true
    break
  end
  if not has_any then
    return false
  end
  local wid = current_world_id(g, world_cls)
  local known = known_by_world[wid]
  if not known then
    known = {}
    known_by_world[wid] = known
  end
  local added = false
  for oid, pos in pairs(hud_pos) do
    local okhv, hv = pcall(g.invoke, manager, "hadVaildSpecialMon", { "System.Int32", "System.Boolean" }, oid, false)
    if not (okhv and hv == false) then
      local entry = known[oid]
      if entry then
        entry.x, entry.y, entry.z = pos.x, pos.y, pos.z
      else
        local kind, name, exact = lookup_server_kind(g, world_cls, wid, oid, pos.cid)
        if kind then
          known[oid] = { id = oid, kind = kind, name = name, name_ver = 4, name_exact = exact, x = pos.x, y = pos.y, z = pos.z }
          added = true
          if ctx and ctx.log then
            ctx.log(string.format("cached HUD target world=%d oid=%s kind=%s name=%s exact=%s pos=(%.1f,%.1f,%.1f)", wid, tostring(oid), kind, tostring(name or ""), tostring(exact), pos.x, pos.y, pos.z))
          end
        end
      end
    end
  end
  return added
end

-- 扫描当前地图 ServerMap.m_ObjectServerDatas 中所有未完成的特殊奇波（异色/闪光/星彩），
-- 并按 worldId 缓存初次下发的精确坐标（RefreshPosition / bornPosition）：
-- 1. 游戏后续清空指引表或区块卸载时仍保留坐标与方位；
-- 2. 一旦 ServerMap 标为 complete=true 或 hadVaildSpecialMon=false（已抓/已打死）立即核销。
local function scan_server_specials(ctx, g, manager, world_cls)
  local oks, svc = pcall(g.invoke, world_cls, "get_service", {})
  if not oks or not svc then
    return nil, {}
  end
  local okm, map_svc = pcall(g.get, svc, "map")
  if not okm or not map_svc then
    return nil, {}
  end
  local oksm, srv = pcall(g.get, map_svc, "m_Server")
  if not oksm or not srv then
    return nil, {}
  end
  local okd, dict = pcall(g.get, srv, "m_ObjectServerDatas")
  if not okd or not dict then
    return nil, {}
  end
  local okv, vals = pcall(g.invoke, dict, "get_Values", {})
  if not okv or not vals then
    return nil, {}
  end
  local oke, en = pcall(g.invoke, vals, "GetEnumerator", {})
  if not oke or not en then
    return nil, {}
  end

  local wid = current_world_id(g, world_cls)
  local known = known_by_world[wid]
  if not known then
    known = {}
    known_by_world[wid] = known
  end

  local hud_pos = hud_target_positions(g, manager)
  for oid, pos in pairs(hud_pos) do
    local okhv, hv = pcall(g.invoke, manager, "hadVaildSpecialMon", { "System.Int32", "System.Boolean" }, oid, false)
    if not (okhv and hv == false) then
      local entry = known[oid]
      if entry then
        entry.x, entry.y, entry.z = pos.x, pos.y, pos.z
      else
        local kind, name, exact = lookup_server_kind(g, world_cls, wid, oid, pos.cid)
        if kind then
          known[oid] = { id = oid, kind = kind, name = name, name_ver = 4, name_exact = exact, x = pos.x, y = pos.y, z = pos.z }
          if ctx and ctx.log then
            ctx.log(string.format("cached HUD target world=%d oid=%s kind=%s name=%s exact=%s pos=(%.1f,%.1f,%.1f)", wid, tostring(oid), kind, tostring(name or ""), tostring(exact), pos.x, pos.y, pos.z))
          end
        end
      end
    end
  end

  while true do
    local okmn, more = pcall(g.invoke, en, "MoveNext", {})
    if not okmn or more ~= true then
      break
    end
    local okcur, obj = pcall(g.invoke, en, "get_Current", {})
    if okcur and obj then
      local oid = number_at(g, obj, "objectId")
      local oksd, sd = pcall(g.get, obj, "_syncData")
      if oksd and sd ~= nil then
        local st = number_at(g, sd, "<SpecialType>k__BackingField") or 0
        local sv = number_at(g, sd, "<SpecialValue>k__BackingField") or 0
        local ci = number_at(g, sd, "<ColorfulId>k__BackingField") or 0
        if st ~= 0 or sv ~= 0 or ci ~= 0 then
          local valid = true
          if oid then
            local okhv, hv = pcall(g.invoke, manager, "hadVaildSpecialMon", { "System.Int32", "System.Boolean" }, oid, false)
            if okhv and type(hv) == "boolean" then
              valid = hv
            end
          else
            local okcomp, comp = pcall(g.get, obj, "complete")
            if okcomp and comp == true then
              valid = false
            end
          end
          if not valid then
            if oid and known[oid] then
              known[oid] = nil
              if ctx and ctx.log then
                ctx.log(string.format("removed target world=%d oid=%s reason=invalid", wid, tostring(oid)))
              end
            end
          elseif oid then
            local is_new = known[oid] == nil
            local entry = known[oid] or { id = oid }
            entry.kind = special_kind_label(st, ci)
            if entry.name_ver ~= 4 or not entry.name_exact then
              local tip_cid = hud_pos[oid] and hud_pos[oid].cid or 0
              local name, exact = lookup_enemy_name(g, wid, oid, sd, tip_cid)
              if name or entry.name_ver ~= 4 then
                entry.name = name
              end
              entry.name_exact = exact
              entry.name_ver = 4
            end
            if hud_pos[oid] then
              entry.x, entry.y, entry.z = hud_pos[oid].x, hud_pos[oid].y, hud_pos[oid].z
            else
              local okhb, has_bp = pcall(g.get, obj, "hasBornPositionSet")
              local okbp, bp = pcall(g.get, obj, "bornPosition")
              if okbp and bp then
                local bx, by, bz = read_vec3(g, bp)
                if bx and ((okhb and has_bp == true) or (bx ~= 0 or by ~= 0 or bz ~= 0)) then
                  entry.x, entry.y, entry.z = bx, by, bz
                end
              end
            end
            known[oid] = entry
            if is_new then
              if ctx and ctx.log then
                ctx.log(string.format("cached SRV target world=%d oid=%s kind=%s pos=(%.1f,%.1f,%.1f)",
                  wid, tostring(oid), tostring(entry.kind), entry.x or 0, entry.y or 0, entry.z or 0))
              end
            end
          end
        elseif oid and known[oid] then
          known[oid] = nil
          if ctx and ctx.log then
            ctx.log(string.format("removed target world=%d oid=%s reason=normal", wid, tostring(oid)))
          end
        end
      end
    end
  end

  local list = {}
  for _, entry in pairs(known) do
    list[#list + 1] = entry
  end
  return #list, list
end

local function special_count(ctx, g, manager, world_cls)
  return scan_server_specials(ctx, g, manager, world_cls)
end

local function status_with_count(text, count, hint)
  if type(count) == "number" then
    if count > 0 and type(hint) == "string" and hint ~= "" then
      return text .. "（发现=" .. tostring(count) .. "，目标=" .. hint .. "）"
    end
    return text .. "（发现=" .. tostring(count) .. "）"
  end
  return text
end

local function stamp_of(g, obj)
  local ok, hash = pcall(g.invoke, obj, "GetHashCode", {})
  if ok and type(hash) == "number" then
    return hash
  end
end

local function scene_stamp(g)
  local field = "<service>k__BackingField"
  local ok, scene = pcall(g.get, world_type, field)
  if not ok or not scene then
    local ready, world = pcall(g.invoke, world_type, "get_Instance", {})
    if not ready or not world then
      return nil
    end
    ok, scene = pcall(g.get, world, field)
  end
  if ok and scene then
    return stamp_of(g, scene)
  end
end

local function configured_sq(ctx)
  local meters = ctx.setting("range_m", 5000)
  if type(meters) ~= "number" or meters < 50 then
    meters = 5000
  end
  return meters * meters, meters
end

local function configured_pulse(ctx)
  local seconds = ctx.setting("pulse_sec", 5)
  if type(seconds) ~= "number" or seconds < 1 then
    seconds = 5
  end
  return seconds
end

-- 把管理器上的两个距离字段恢复到接管前的值；只在不一致时写一次。
local function release(g)
  if not baseline then
    return
  end
  local outer = number_at(g, baseline.obj, "m_MainScreenOuterDistanceSqr")
  if outer and outer ~= baseline.outer then
    pcall(g.set, baseline.obj, "m_MainScreenOuterDistanceSqr", baseline.outer)
  end
  local hud = number_at(g, baseline.obj, "m_MainScreenHudDistanceSqr")
  if hud and hud > 1e10 then
    pcall(g.set, baseline.obj, "m_MainScreenHudDistanceSqr", baseline.hud)
  end
end

local function drop_target()
  target, target_tag, baseline = nil, nil, nil
  pulse_left, since_sample = 0, 0
  since_count, special_now = 0, nil
  special_list, target_hint = {}, nil
  seen_ids, prev_count = {}, nil
  scan_blocked = true
end

function mod.on_start(ctx)
  world_type, camera_type, target, target_tag, baseline, scene_seen = nil, nil, nil, nil, nil, nil
  pulse_left, since_sample = 0, 0
  since_count, special_now = 0, nil
  special_list, target_hint = {}, nil
  seen_ids, prev_count = {}, nil
  if ctx and type(ctx.session) == "table" then
    ctx.session.known_by_world = ctx.session.known_by_world or {}
    known_by_world = ctx.session.known_by_world
  else
    known_by_world = {}
  end
  pinned = ctx.setting("always_on", false) == true
  -- 工具箱点开关时会写一个带序号的 command，运行时按它切换常驻；
  -- F9 仍然只在游戏内切换，不会去改配置文件。
  last_cmd = tostring(ctx.setting("command", ""))
  scan_key, pin_key = false, false
  scan_blocked = true
end

function mod.on_tick(ctx, dt)
  if not ctx.world_ready() then
    if baseline then
      release(ctx.game)
    end
    drop_target()
    scene_seen = nil
    return
  end

  local step = math.min(math.max(dt or 0, 0), 0.5)

  -- 工具箱开关写入 command（on/off + 序号）后立即应用；F9 只切内存，
  -- 不回写配置，所以下一个命令序号变化前不会被覆盖。
  local cmd = tostring(ctx.setting("command", "") or "")
  if cmd ~= "" and cmd ~= last_cmd then
    last_cmd = cmd
    pinned = cmd:sub(1, 2) == "on"
    if not pinned then
      pulse_left = 0
    end
  end

  local v_now, f9_now = false, false
  if ctx.key_down then
    local ok1, pressed = pcall(ctx.key_down, KEY_SCAN)
    v_now = ok1 and pressed == true
    local ok2, held = pcall(ctx.key_down, KEY_PIN)
    f9_now = ok2 and held == true
  end
  if v_now and not scan_key then
    pulse_left = configured_pulse(ctx)
  end
  scan_key = v_now
  if f9_now and not pin_key then
    pinned = not pinned
    if not pinned then
      pulse_left = 0
    end
  end
  pin_key = f9_now
  if pulse_left > 0 then
    pulse_left = math.max(0, pulse_left - step)
  end

  since_sample = since_sample + step
  since_count = since_count + step
  if since_sample < SAMPLE_GAP then
    return
  end
  since_sample = 0

  local g = ctx.game
  world_type = world_type or g.find("Lens.Gameplay.Modules.Azur", "AzurWorld")
  if not world_type then
    return
  end

  -- 切图后 HUD 管理器会被复用，靠场景标识判断要不要重新扫一遍。
  local scene = scene_stamp(g)
  if scene then
    if scene_seen and scene ~= scene_seen then
      scan_blocked = true
      special_now = nil
      seen_ids, prev_count = {}, nil
      since_count = COUNT_GAP
    end
    scene_seen = scene
  end

  local ok, manager = pcall(g.invoke, world_type, "get_SpecialMonsterHudManager", {})
  if not ok or not manager then
    scan_blocked = true
    return
  end

  local tag = stamp_of(g, manager)
  if not tag then
    return
  end
  if baseline and tag ~= target_tag then
    release(g)
    baseline = nil
    scan_blocked = true
    special_now = nil
    seen_ids, prev_count = {}, nil
    since_count = COUNT_GAP
  end
  target, target_tag = manager, tag

  if capture_hud_targets(ctx, g, manager, world_type) then
    since_count = COUNT_GAP
  end

  if special_now == nil or since_count >= COUNT_GAP then
    since_count = 0
    special_now, special_list = special_count(ctx, g, manager, world_type)
    local has_new = false
    local next_seen = {}
    for _, item in ipairs(special_list) do
      if item.id ~= nil then
        next_seen[item.id] = true
        if prev_count ~= nil and not seen_ids[item.id] then
          has_new = true
        end
      end
    end
    if not has_new and prev_count ~= nil and type(special_now) == "number" and special_now > prev_count then
      has_new = true
    end
    seen_ids = next_seen
    if type(special_now) == "number" then
      prev_count = special_now
    end
    if has_new and not pinned then
      pulse_left = math.max(pulse_left, configured_pulse(ctx))
    end
  end
  if #special_list > 0 then
    target_hint = compute_target_hint(g, special_list)
  else
    target_hint = nil
  end


  local outer_now = number_at(g, manager, "m_MainScreenOuterDistanceSqr")
  if not outer_now then
    scan_blocked = true
    return
  end
  if not baseline then
    local outer, hud = outer_now, number_at(g, manager, "m_MainScreenHudDistanceSqr")
    if outer > 1e10 or outer == configured_sq(ctx) then
      outer = BASE_OUTER
    end
    if not hud or hud > 1e10 then
      hud = BASE_HUD
    end
    baseline = { obj = manager, outer = outer, hud = hud }
  end

  local sq, meters = configured_sq(ctx)
  local want_scan = scan_blocked and not pinned
  local should_pull = pinned or want_scan or pulse_left > 0
  local outer_goal = should_pull and sq or baseline.outer

  if outer_now ~= outer_goal then
    pcall(g.set, manager, "m_MainScreenOuterDistanceSqr", outer_goal)
  end
  local hud_now = number_at(g, manager, "m_MainScreenHudDistanceSqr")
  if hud_now and hud_now > 1e10 then
    pcall(g.set, manager, "m_MainScreenHudDistanceSqr", baseline.hud)
  end

  local actual = number_at(g, manager, "m_MainScreenOuterDistanceSqr")
  if actual == outer_goal then
    if want_scan then
      pulse_left = math.max(pulse_left, AUTO_SCAN_SEC)
    end
    scan_blocked = false
  end

  if pinned then
    ctx.report("active", status_with_count("常驻：特殊奇波 " .. meters .. "m（内存=" .. tostring(actual) .. "，按 F9 回安全脉冲）", special_now, target_hint))
  elseif pulse_left > 0 then
    ctx.report("active", status_with_count(string.format("脉冲扫描中：%.1fs 后还原 %d（内存=%s）", pulse_left, BASE_OUTER, tostring(actual)), special_now, target_hint))
  else
    ctx.report("active", status_with_count("待机：已还原 " .. BASE_OUTER .. "（内存=" .. tostring(actual) .. "，按 V 扫 " .. configured_pulse(ctx) .. " 秒 / F9 常驻）", special_now, target_hint))
  end
end

function mod.on_stop(ctx)
  if baseline then
    release(ctx.game)
  end
  world_type, camera_type, target, target_tag, baseline, scene_seen = nil, nil, nil, nil, nil, nil
  special_list, target_hint = {}, nil
  seen_ids, prev_count = {}, nil
  pulse_left, scan_blocked = 0, true
  return true
end

return mod
