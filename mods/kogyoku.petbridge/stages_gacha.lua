-- 抽卡记录只读采集阶段：复用游戏客户端 C_GachaMgr 分帧拉取各卡池历史与实时保底计数。
-- 仅在用户主动点击「同步抽卡记录」时执行，每次分页间有温柔节流，绝不后台轮询。
return {
  init = [=[
package.loaded["__kogyoku_gacha_ctx"] = nil
if C_GachaMgr == nil then
  error("当前游戏抽卡模块未就绪")
end

local ctx = {
  player_uid = "",
  player_name = "",
  pools = {},
  records = {},
  seen_record = {},
  types = { 1, 2, 8, 9, 10 },
  type_idx = 1,
  cursor = 0,
  cursor_is_first = true,
  seen_cursor = {},
  phase = "send", -- send | wait | cooldown
  wait_ticks = 0,
  cooldown_ticks = 0,
  prev_rsp = nil,
  prev_rsp_tag = "",
  prev_count = 0,
  pages_in_type = 0,
  warnings = {},
}
package.loaded["__kogyoku_gacha_ctx"] = ctx

-- 读取玩家 UID（经 EncodePlayerUid 编码为游戏内展示 UID）与昵称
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
end

-- 读取服务端已下发的活跃卡池与实时保底计数（不发网络请求）
local okInfo, info = pcall(function() return C_GachaMgr:GetGachaInfo() end)
if okInfo and info ~= nil then
  local okPools, pools = pcall(function() return info.gachaPools end)
  if okPools and pools ~= nil then
    local cnt = 0
    pcall(function() cnt = tonumber(pools.Count) or 0 end)
    for i = 0, cnt - 1 do
      local okItem, pi = pcall(function() return pools[i] end)
      if okItem and pi ~= nil then
        local gp = nil
        pcall(function() gp = pi.gachaPool end)
        if gp ~= nil then
          local pool_id, draw_count, last_time, up_count = 0, 0, 0, 0
          pcall(function() pool_id = math.floor(tonumber(gp.poolId) or 0) end)
          pcall(function() draw_count = math.floor(tonumber(gp.poolDrawCount) or 0) end)
          pcall(function() last_time = math.floor(tonumber(gp.lastGachaTime) or 0) end)
          pcall(function() up_count = math.floor(tonumber(gp.drawUpHeroCount) or 0) end)
          local pities = {}
          local okP, plist = pcall(function() return pi.pities end)
          if okP and plist ~= nil then
            local pcnt = 0
            pcall(function() pcnt = tonumber(plist.Count) or 0 end)
            for j = 0, pcnt - 1 do
              local okPy, py = pcall(function() return plist[j] end)
              if okPy and py ~= nil then
                local pid, pnum, comp = 0, 0, false
                pcall(function() pid = math.floor(tonumber(py.pityId) or 0) end)
                pcall(function() pnum = math.floor(tonumber(py.pityCount) or 0) end)
                pcall(function() comp = (py.isCompleted == true) end)
                if pid > 0 then
                  pities[#pities + 1] = { pity_id = pid, pity_count = pnum, is_completed = comp }
                end
              end
            end
          end
          if pool_id > 0 then
            ctx.pools[#ctx.pools + 1] = {
              pool_id = pool_id,
              draw_count = draw_count,
              last_gacha_time = last_time,
              up_count = up_count,
              pities = pities,
            }
          end
        end
      end
    end
  end
end

return "ready"
]=],

  step = [=[
local ctx = package.loaded["__kogyoku_gacha_ctx"]
if type(ctx) ~= "table" then error("抽卡采集上下文丢失") end
if C_GachaMgr == nil then error("抽卡模块不可用") end

if ctx.type_idx > #ctx.types then
  -- 5 大卡池历史拉取完毕后，顺手异步加载并导出本次涉及的 5★ 角色/灵子 96x96 原版图标
  if not ctx.icon_phase then
    ctx.icon_phase = "done"
    ctx.icon_png = {}
    ctx.icon_jobs = {}
    ctx.icon_ticks = 0
    local okCls, limage_cls = pcall(function()
      return C_LImage or (CS.Lens and CS.Lens.Framework and CS.Lens.Framework.UI and CS.Lens.Framework.UI.LImage)
    end)
    if okCls and limage_cls ~= nil and type(L_ItemTplManager) == "table" and type(L_ItemTplManager.getItemConfig) == "function" then
      -- 工具箱已内置静态图标的角色与 4★/5★ 灵子 ID：直接跳过，仅对未来新版本未知卡兜底抓图
      local known_heroes = {
        [101003]=true,[101007]=true,[101008]=true,[101010]=true,[101014]=true,[102001]=true,
        [103002]=true,[104001]=true,[107001]=true,[107002]=true,[107003]=true,[108001]=true,
        [108002]=true,[108003]=true,[108005]=true,[109001]=true,[109002]=true,[111001]=true,
        [112001]=true,[112002]=true,[199001]=true,[199002]=true,[199003]=true,[199008]=true,
      }
      local known_souls = {
        [10001]=true,[10002]=true,[10008]=true,[10011]=true,[10018]=true,[10021]=true,[10032]=true,[10033]=true,[10037]=true,[10043]=true,
        [10044]=true,[10071]=true,[10076]=true,[10078]=true,[10083]=true,[10084]=true,[10093]=true,[10094]=true,[10095]=true,[10097]=true,
        [10098]=true,[10101]=true,[10107]=true,[10120]=true,[10121]=true,[10122]=true,[10123]=true,[10124]=true,[10125]=true,[10130]=true,
        [10131]=true,[10132]=true,[10133]=true,[10136]=true,[10146]=true,[10147]=true,[10149]=true,[10150]=true,[10151]=true,[10152]=true,
        [10154]=true,[10155]=true,[10156]=true,[10164]=true,[10169]=true,[10170]=true,[10175]=true,[10176]=true,[10196]=true,[10197]=true,
        [10198]=true,[10200]=true,[10216]=true,[10217]=true,[10218]=true,[10219]=true,[10220]=true,[10221]=true,[10222]=true,[10223]=true,
        [10224]=true,[10225]=true,[10237]=true,[10238]=true,[10239]=true,[10240]=true,[10241]=true,[10248]=true,[10252]=true,[10253]=true,
        [10255]=true,
      }
      local seen5 = {}
      for i = 1, #ctx.records do
        local r = ctx.records[i]
        local already_bundled = (r.item_type == 1 and known_heroes[r.item_id]) or (r.item_type ~= 1 and known_souls[r.item_id])
        local ik = tostring(r.item_type) .. ":" .. tostring(r.item_id)
        if not already_bundled and not seen5[ik] then
          seen5[ik] = true
          local okC, conf = pcall(function() return L_ItemTplManager:getItemConfig(r.item_type, r.item_id) end)
          if okC and type(conf) == "table" then
            local q = tonumber(conf.quality)
            if q ~= nil and math.floor(q) + 1 >= 4 then
              local path = ""
              if r.item_type == 1 then
                path = tostring(conf.icon_small or conf.icon_mid or conf.icon or "")
              else
                path = tostring(conf.icon or "")
                -- 灵子优先使用带拍立得相框的 SoulEssenceS 小图标，与其他灵子图标风格保持一致
                path = path:gsub("SoulEssenceB/", "SoulEssenceS/"):gsub("tex_icon_soulessenceb_", "tex_icon_soulessences_")
              end
              if path ~= "" and #ctx.icon_jobs < 80 then
                local okJ, go, img = pcall(function()
                  local g = CS.UnityEngine.GameObject("__kogyoku_gacha_icon")
                  local im = g:AddComponent(typeof(limage_cls))
                  im:LoadSprite(path)
                  return g, im
                end)
                if okJ and go ~= nil and img ~= nil then
                  ctx.icon_jobs[#ctx.icon_jobs + 1] = { key = ik, go = go, img = img }
                elseif okJ and go ~= nil then
                  pcall(function() CS.UnityEngine.Object.Destroy(go) end)
                end
              end
            end
          end
        end
      end
      if #ctx.icon_jobs > 0 then
        ctx.icon_phase = "wait"
        return "more"
      end
    end
    return "done"
  end

  if ctx.icon_phase == "wait" then
    ctx.icon_ticks = (ctx.icon_ticks or 0) + 1
    local all_ready = true
    for i = 1, #ctx.icon_jobs do
      local job = ctx.icon_jobs[i]
      if not job.ready then
        local okSp, sp = pcall(function() return job.img.sprite end)
        if okSp and sp ~= nil then
          job.ready = true
          job.sprite = sp
        else
          all_ready = false
        end
      end
    end
    if not all_ready and ctx.icon_ticks < 45 then
      return "more"
    end
    ctx.icon_phase = "encode"
    ctx.icon_encode_idx = 1
    return "more"
  end

  if ctx.icon_phase == "encode" then
    -- 每帧仅编码 1 张 96x96 图标，严格控制在 AzurLuaHost 100ms 单帧预算内，避免掉帧或超时
    local idx = ctx.icon_encode_idx or 1
    if not ctx.icon_jobs or idx > #ctx.icon_jobs then
      ctx.icon_jobs = nil
      ctx.icon_phase = "done"
      return "done"
    end
    local job = ctx.icon_jobs[idx]
    ctx.icon_encode_idx = idx + 1
    if job and job.sprite ~= nil then
      pcall(function()
        local tex = job.sprite.texture
        if tex == nil then return end
        local tw, th = tex.width, tex.height
        if tw <= 0 or th <= 0 then return end
        local rx, ry, rw, rh = 0, 0, tw, th
        local okR, rect = pcall(function() return job.sprite.textureRect end)
        if okR and rect ~= nil and rect.width > 0 and rect.height > 0 then
          rx = math.floor(rect.x)
          ry = math.floor(rect.y)
          rw = math.floor(rect.width)
          rh = math.floor(rect.height)
        end
        local prev = CS.UnityEngine.RenderTexture.active
        local rt = CS.UnityEngine.RenderTexture.GetTemporary(tw, th, 0, CS.UnityEngine.RenderTextureFormat.ARGB32)
        CS.UnityEngine.Graphics.Blit(tex, rt)
        CS.UnityEngine.RenderTexture.active = rt
        local fullTex = CS.UnityEngine.Texture2D(rw, rh, CS.UnityEngine.TextureFormat.RGBA32, false)
        fullTex:ReadPixels(CS.UnityEngine.Rect(rx, ry, rw, rh), 0, 0)
        fullTex:Apply()
        CS.UnityEngine.RenderTexture.active = prev
        CS.UnityEngine.RenderTexture.ReleaseTemporary(rt)

        local rt2 = CS.UnityEngine.RenderTexture.GetTemporary(96, 96, 0, CS.UnityEngine.RenderTextureFormat.ARGB32)
        CS.UnityEngine.Graphics.Blit(fullTex, rt2)
        CS.UnityEngine.RenderTexture.active = rt2
        local outTex = CS.UnityEngine.Texture2D(96, 96, CS.UnityEngine.TextureFormat.RGBA32, false)
        outTex:ReadPixels(CS.UnityEngine.Rect(0, 0, 96, 96), 0, 0)
        outTex:Apply()
        CS.UnityEngine.RenderTexture.active = prev
        CS.UnityEngine.RenderTexture.ReleaseTemporary(rt2)

        local bytes = CS.UnityEngine.ImageConversion.EncodeToPNG(outTex)
        CS.UnityEngine.Object.Destroy(fullTex)
        CS.UnityEngine.Object.Destroy(outTex)
        if bytes ~= nil then
          local b64 = CS.System.Convert.ToBase64String(bytes)
          if type(b64) == "string" and #b64 > 0 then
            ctx.icon_png[job.key] = b64
          end
        end
      end)
    end
    if job and job.go ~= nil then
      pcall(function() CS.UnityEngine.Object.Destroy(job.go) end)
      job.go = nil
    end
    if ctx.icon_encode_idx > #ctx.icon_jobs then
      ctx.icon_jobs = nil
      ctx.icon_phase = "done"
      return "done"
    end
    return "more"
  end

  return "done"
end

local function collect_current_list(gacha_type)
  local okL, hlist = pcall(function() return C_GachaMgr:GetGachaHistoryList() end)
  if not okL or hlist == nil then return 0 end
  local cnt = 0
  pcall(function() cnt = tonumber(hlist.Count) or 0 end)
  -- C_GachaMgr 的列表按时间从新到旧排列（十连内部同样从新到旧）；
  -- 逆序遍历使 sub_index=0 对应十连的第 1 抽、sub_index=9 对应第 10 抽，与官方保底计数完全对齐。
  local sub_counter = {}
  for i = cnt - 1, 0, -1 do
    local okI, item = pcall(function() return hlist[i] end)
    if okI and item ~= nil then
      local rid, pid, itype, iid, inum, gtime = 0, 0, 0, 0, 1, 0
      pcall(function() rid = math.floor(tonumber(item.recordId) or 0) end)
      pcall(function() pid = math.floor(tonumber(item.poolId) or 0) end)
      pcall(function() itype = math.floor(tonumber(item.itemType) or 0) end)
      pcall(function() iid = math.floor(tonumber(item.itemId) or 0) end)
      pcall(function() inum = math.floor(tonumber(item.itemNum) or 0) end)
      pcall(function() gtime = math.floor(tonumber(item.gachaTime) or 0) end)
      if inum <= 0 then inum = 1 end
      if iid > 0 then
        local batch_key = (rid ~= 0) and tostring(rid) or ("t" .. tostring(gtime))
        local sidx = sub_counter[batch_key] or 0
        sub_counter[batch_key] = sidx + 1
        local key = tostring(gacha_type) .. ":" .. batch_key .. ":" .. tostring(sidx)
        if not ctx.seen_record[key] then
          ctx.seen_record[key] = true
          ctx.records[#ctx.records + 1] = {
            record_id = rid,
            sub_index = sidx,
            pool_id = pid,
            gacha_type = gacha_type,
            item_type = itype,
            item_id = iid,
            item_num = inum,
            gacha_time = gtime,
          }
        end
      end
    end
  end
  return cnt
end

local gacha_type = ctx.types[ctx.type_idx]

if ctx.phase == "cooldown" then
  ctx.cooldown_ticks = ctx.cooldown_ticks - 1
  if ctx.cooldown_ticks <= 0 then
    ctx.phase = "send"
  end
  return "more"
end

if ctx.phase == "send" then
  if ctx.cursor_is_first then
    pcall(function() C_GachaMgr:ClearGachaHistory() end)
    ctx.seen_cursor = {}
    ctx.pages_in_type = 0
  end
  local prev_rsp = nil
  pcall(function() prev_rsp = C_GachaMgr:GetGachaHistory() end)
  ctx.prev_rsp = prev_rsp
  ctx.prev_rsp_tag = tostring(prev_rsp)
  local prev_cnt = 0
  pcall(function()
    local hl = C_GachaMgr:GetGachaHistoryList()
    if hl ~= nil then prev_cnt = tonumber(hl.Count) or 0 end
  end)
  ctx.prev_count = prev_cnt
  ctx.wait_ticks = 0

  local okReq, errReq = pcall(function()
    C_GachaMgr:ReqGachaHistory(gacha_type, ctx.cursor, 20)
  end)
  if not okReq then
    ctx.warnings[#ctx.warnings + 1] = "type=" .. tostring(gacha_type) .. " req failed: " .. tostring(errReq)
    ctx.type_idx = ctx.type_idx + 1
    ctx.cursor = 0
    ctx.cursor_is_first = true
    ctx.phase = "cooldown"
    ctx.cooldown_ticks = 8
    return "more"
  end
  ctx.phase = "wait"
  return "more"
end

-- phase == "wait"
ctx.wait_ticks = ctx.wait_ticks + 1
local cur_rsp = nil
pcall(function() cur_rsp = C_GachaMgr:GetGachaHistory() end)
local cur_tag = tostring(cur_rsp)
local cur_cnt = 0
pcall(function()
  local hl = C_GachaMgr:GetGachaHistoryList()
  if hl ~= nil then cur_cnt = tonumber(hl.Count) or 0 end
end)

local arrived = (cur_rsp ~= nil and cur_tag ~= ctx.prev_rsp_tag) or (cur_cnt > ctx.prev_count)
local timed_out = ctx.wait_ticks >= 180

if not arrived and not timed_out then
  return "more"
end

if arrived then
  ctx.pages_in_type = ctx.pages_in_type + 1
  local has_more = false
  local raw_next_cursor = nil
  local next_cursor_str = ""
  pcall(function() has_more = (cur_rsp.hasMore == true) end)
  pcall(function()
    raw_next_cursor = cur_rsp.nextCursor
    if raw_next_cursor ~= nil then next_cursor_str = tostring(raw_next_cursor) end
  end)
  -- 原样保留 C# UInt64 游标对象，避免 Lua number 浮点转换在 >2^53 时丢精度
  if has_more and raw_next_cursor ~= nil and next_cursor_str ~= "" and next_cursor_str ~= "0"
     and not ctx.seen_cursor[next_cursor_str] and ctx.pages_in_type < 250 then
    ctx.seen_cursor[next_cursor_str] = true
    ctx.cursor = raw_next_cursor
    ctx.cursor_is_first = false
    ctx.phase = "cooldown"
    ctx.cooldown_ticks = 10
    return "more"
  end
  collect_current_list(gacha_type)
else
  collect_current_list(gacha_type)
  ctx.warnings[#ctx.warnings + 1] = "type=" .. tostring(gacha_type) .. " cursor=" .. tostring(ctx.cursor) .. " timeout"
end

-- 当前卡池大类完成，切下一类
ctx.type_idx = ctx.type_idx + 1
ctx.cursor = 0
ctx.cursor_is_first = true
ctx.phase = "cooldown"
ctx.cooldown_ticks = 10
return "more"
]=],

  finish = [=[
local ctx = package.loaded["__kogyoku_gacha_ctx"]
package.loaded["__kogyoku_gacha_ctx"] = nil
if type(ctx) ~= "table" then error("抽卡采集上下文丢失") end

local function json_str(s)
  s = tostring(s or "")
  s = s:gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", "\\n"):gsub("\r", "\\r"):gsub("\t", "\\t")
  return '"' .. s .. '"'
end

table.sort(ctx.records, function(a, b)
  if a.gacha_time ~= b.gacha_time then return a.gacha_time < b.gacha_time end
  if a.record_id ~= b.record_id then return a.record_id < b.record_id end
  return (a.sub_index or 0) < (b.sub_index or 0)
end)

local out = {}
out[#out + 1] = "{"
out[#out + 1] = '"schema":1,'
out[#out + 1] = '"player_uid":' .. json_str(ctx.player_uid) .. ','
out[#out + 1] = '"player_name":' .. json_str(ctx.player_name) .. ','

-- pools
local pparts = {}
for i = 1, #ctx.pools do
  local p = ctx.pools[i]
  local py_parts = {}
  for j = 1, #p.pities do
    local py = p.pities[j]
    py_parts[#py_parts + 1] = string.format('{"pity_id":%d,"pity_count":%d,"is_completed":%s}',
      py.pity_id, py.pity_count, py.is_completed and "true" or "false")
  end
  pparts[#pparts + 1] = string.format('{"pool_id":%d,"draw_count":%d,"last_gacha_time":%d,"up_count":%d,"pities":[%s]}',
    p.pool_id, p.draw_count, p.last_gacha_time, p.up_count, table.concat(py_parts, ","))
end
out[#out + 1] = '"pools":[' .. table.concat(pparts, ",") .. '],'

-- records
local rparts = {}
local item_keys = {}
local seen_item = {}
for i = 1, #ctx.records do
  local r = ctx.records[i]
  rparts[#rparts + 1] = string.format('{"record_id":%d,"sub_index":%d,"pool_id":%d,"gacha_type":%d,"item_type":%d,"item_id":%d,"item_num":%d,"gacha_time":%d}',
    r.record_id, r.sub_index or 0, r.pool_id, r.gacha_type, r.item_type, r.item_id, r.item_num, r.gacha_time)
  local ik = tostring(r.item_type) .. ":" .. tostring(r.item_id)
  if not seen_item[ik] then
    seen_item[ik] = true
    item_keys[#item_keys + 1] = { key = ik, item_type = r.item_type, item_id = r.item_id }
  end
end
out[#out + 1] = '"records":[' .. table.concat(rparts, ",") .. ']'

-- 顺手从游戏运行时配表导出本次记录涉及物品的实时名称与星级，防止未来版本新角色/新灵子漏判
local mparts = {}
if type(L_ItemTplManager) == "table" and type(L_ItemTplManager.getItemConfig) == "function" then
  for i = 1, #item_keys do
    local entry = item_keys[i]
    local okC, conf = pcall(function() return L_ItemTplManager:getItemConfig(entry.item_type, entry.item_id) end)
    if okC and type(conf) == "table" then
      local name = tostring(conf.name or "")
      local q = tonumber(conf.quality)
      if name ~= "" and q ~= nil then
        local stars = math.floor(q) + 1
        local kind = (entry.item_type == 1) and "hero" or "soul"
        local icon_field = ""
        if type(ctx.icon_png) == "table" and type(ctx.icon_png[entry.key]) == "string" and ctx.icon_png[entry.key] ~= "" then
          icon_field = ',"icon_png":' .. json_str(ctx.icon_png[entry.key])
        end
        mparts[#mparts + 1] = json_str(entry.key) .. ':{"name":' .. json_str(name) .. ',"stars":' .. tostring(stars) .. ',"kind":' .. json_str(kind) .. icon_field .. '}'
      end
    end
  end
end
if #mparts > 0 then
  out[#out + 1] = ',"item_meta":{' .. table.concat(mparts, ",") .. '}'
end

if #ctx.warnings > 0 then
  local wparts = {}
  for i = 1, #ctx.warnings do wparts[#wparts + 1] = json_str(ctx.warnings[i]) end
  out[#out + 1] = ',"warnings":[' .. table.concat(wparts, ",") .. ']'
end

out[#out + 1] = "}"
return table.concat(out)
]=],
}
