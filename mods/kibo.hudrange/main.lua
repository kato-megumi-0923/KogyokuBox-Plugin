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
  local cx, _, cz, fx, fz = camera_pose(g)
  if not cx then
    return list[1].kind
  end
  local best, best_d
  for _, item in ipairs(list) do
    if item.x and item.z then
      local dx, dz = item.x - cx, item.z - cz
      local d = math.sqrt(dx * dx + dz * dz)
      if not best_d or d < best_d then
        best_d = d
        best = { kind = item.kind, dx = dx, dz = dz, dist = d }
      end
    end
  end
  if not best then
    return list[1].kind
  end
  local meters = math.floor(best.dist + 0.5)
  local dir = relative_dir_label(best.dx, best.dz, fx, fz)
  if dir then
    return string.format("%s · %s %dm", best.kind, dir, meters)
  end
  return string.format("%s · %dm", best.kind, meters)
end

local function collection_count(g, value)
  if value == nil then
    return nil
  end
  if type(value) == "userdata" then
    local ok, count = pcall(g.invoke, value, "get_Count", {})
    if ok and type(count) == "number" then
      return count
    end
    ok, count = pcall(g.invoke, value, "get_Length", {})
    if ok and type(count) == "number" then
      return count
    end
    return nil
  end
  local ok, count = pcall(function() return value.Count end)
  if ok and type(count) == "number" then
    return count
  end
  ok, count = pcall(function() return value.Length end)
  if ok and type(count) == "number" then
    return count
  end
end

local function hud_target_count(g, manager)
  local best
  for _, field in ipairs({
    "m_MainScreenTipsTargets",
    "inRangeMonsterSet",
    "m_worldMap2AreaUid",
    "m_SpecialMonsterHudDataList",
  }) do
    local ok, value = pcall(g.get, manager, field)
    if ok and value ~= nil then
      local count = collection_count(g, value)
      if type(count) == "number" and (not best or count > best) then
        best = count
      end
    end
  end
  return best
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
            map[wid] = { x = x, y = y, z = z }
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

local function save_known_state(ctx, wid, known)
  if not ctx or not ctx.write_state then
    return
  end
  local lines = { "worldId=" .. tostring(wid) }
  for oid, e in pairs(known) do
    lines[#lines + 1] = string.format("oid=%s kind=%s pos=(%.1f,%.1f,%.1f)",
      tostring(oid), tostring(e.kind), e.x or 0, e.y or 0, e.z or 0)
  end
  pcall(ctx.write_state, "known_targets.txt", table.concat(lines, "\n"))
end

local function lookup_server_kind(g, world_cls, oid)
  local oks, svc = pcall(g.invoke, world_cls, "get_service", {})
  if not oks or not svc then return nil end
  local okm, map_svc = pcall(g.get, svc, "map")
  if not okm or not map_svc then return nil end
  local oksm, srv = pcall(g.get, map_svc, "m_Server")
  if not oksm or not srv then return nil end
  local okd, dict = pcall(g.get, srv, "m_ObjectServerDatas")
  if not okd or not dict then return nil end
  local oki, obj = pcall(g.invoke, dict, "get_Item", { "System.Int32" }, oid)
  if not oki or not obj then return nil end
  local oksd, sd = pcall(g.get, obj, "_syncData")
  if not oksd or not sd then return nil end
  local st = number_at(g, sd, "<SpecialType>k__BackingField") or 0
  local sv = number_at(g, sd, "<SpecialValue>k__BackingField") or 0
  local ci = number_at(g, sd, "<ColorfulId>k__BackingField") or 0
  if st ~= 0 or sv ~= 0 or ci ~= 0 then
    return special_kind_label(st, ci)
  end
  return nil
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
        if entry.kind == "特殊" then
          local k = lookup_server_kind(g, world_cls, oid)
          if k then entry.kind = k end
        end
      else
        local kind = lookup_server_kind(g, world_cls, oid) or "特殊"
        known[oid] = { id = oid, kind = kind, x = pos.x, y = pos.y, z = pos.z }
        added = true
        if ctx and ctx.log then
          ctx.log(string.format("cached HUD target world=%d oid=%s kind=%s pos=(%.1f,%.1f,%.1f)", wid, tostring(oid), kind, pos.x, pos.y, pos.z))
        end
      end
    end
  end
  if added then
    save_known_state(ctx, wid, known)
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

  local dirty = false
  local hud_pos = hud_target_positions(g, manager)
  for oid, pos in pairs(hud_pos) do
    local okhv, hv = pcall(g.invoke, manager, "hadVaildSpecialMon", { "System.Int32", "System.Boolean" }, oid, false)
    if not (okhv and hv == false) then
      local entry = known[oid]
      if entry then
        entry.x, entry.y, entry.z = pos.x, pos.y, pos.z
      else
        local kind = lookup_server_kind(g, world_cls, oid) or "特殊"
        known[oid] = { id = oid, kind = kind, x = pos.x, y = pos.y, z = pos.z }
        dirty = true
        if ctx and ctx.log then
          ctx.log(string.format("cached HUD target world=%d oid=%s kind=%s pos=(%.1f,%.1f,%.1f)", wid, tostring(oid), kind, pos.x, pos.y, pos.z))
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
              dirty = true
              if ctx and ctx.log then
                ctx.log(string.format("removed target world=%d oid=%s reason=invalid", wid, tostring(oid)))
              end
            end
          elseif oid then
            local is_new = known[oid] == nil
            local entry = known[oid] or { id = oid }
            entry.kind = special_kind_label(st, ci)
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
              dirty = true
              if ctx and ctx.log then
                ctx.log(string.format("cached SRV target world=%d oid=%s kind=%s pos=(%.1f,%.1f,%.1f)",
                  wid, tostring(oid), tostring(entry.kind), entry.x or 0, entry.y or 0, entry.z or 0))
              end
            end
          end
        elseif oid and known[oid] and not hud_pos[oid] then
          known[oid] = nil
          dirty = true
          if ctx and ctx.log then
            ctx.log(string.format("removed target world=%d oid=%s reason=normal", wid, tostring(oid)))
          end
        end
      end
    end
  end

  if dirty then
    save_known_state(ctx, wid, known)
  end

  local list = {}
  for _, entry in pairs(known) do
    list[#list + 1] = entry
  end
  return #list, list
end

local function special_count(ctx, g, manager, world_cls)
  local srv_cnt, list = scan_server_specials(ctx, g, manager, world_cls)
  local hud_cnt = hud_target_count(g, manager)
  if type(srv_cnt) == "number" and type(hud_cnt) == "number" then
    return math.max(srv_cnt, hud_cnt), list
  end
  if type(srv_cnt) == "number" then
    return srv_cnt, list
  end
  return hud_cnt, list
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
