local host, game = __AZML_HOST, __AZML_GAME
local invoke = host.invoke or pcall
local active, order, latest, elapsed, faults, sessions = {}, {}, {}, 1, {}, {}
local base = { assert=assert, error=error, ipairs=ipairs, next=next, pairs=pairs,
    pcall=pcall, select=select, tonumber=tonumber, tostring=tostring, type=type,
    xpcall=xpcall, rawequal=rawequal, rawget=rawget, rawset=rawset,
    setmetatable=setmetatable, getmetatable=getmetatable,
    math=math, string=string, table=table, utf8=utf8, coroutine=coroutine, _VERSION=_VERSION }
local function report(id, state, message) host.report(id,state,tostring(message or "")) end
local function resolve(registry)
    local map, marks, sorted, failures = {}, {}, {}, {}
    for _, item in ipairs(registry) do map[item.id]=item end
    local function visit(id)
        if marks[id]==2 then return true end
        if marks[id]==1 then failures[id]="循环依赖："..id; return false end
        local item=map[id]
        if not item or not item.enabled then return false end
        marks[id]=1
        for _,dep in ipairs(item.depends) do
            if not visit(dep) then failures[id]=failures[id] or ("依赖未就绪："..dep); marks[id]=3; return false end
        end
        marks[id]=2; sorted[#sorted+1]=item; return true
    end
    for _,item in ipairs(registry) do if item.enabled then visit(item.id) end end
    return sorted, failures, map
end
local function start(item)
    local env, cache, loading = {}, {}, {}
    for key,value in pairs(base) do
        if type(value)=="table" then local copy={};for k,v in pairs(value) do copy[k]=v end;env[key]=copy else env[key]=value end
    end
    env._G=env
    local game_api={};for key,value in pairs(game) do game_api[key]=value end
    sessions[item.id]=sessions[item.id] or {}
    local ctx={id=item.id,game=game_api,session=sessions[item.id]}
    local world_type
    -- These are native read-only state checks. Never obtain the game's Lua
    -- PlayerManager during loading: its lazy getter can precede player creation.
    function ctx.world_ready()
        local ok,value=pcall(function()
            local g=ctx.game
            world_type=world_type or g.find('Lens.Gameplay.Modules.Azur','AzurWorld')
            if not world_type or not g.invoke(world_type,'get_WorldCreated',{}) then return false end
            local world=g.invoke(world_type,'get_Instance',{})
            if not world or not g.invoke(world,'get_inGame',{}) then return false end
            local manager=g.invoke(world_type,'get_playerMgr',{})
            if not manager or not g.invoke(manager,'get_myPlayerUnit',{}) then return false end
            local player=g.invoke(manager,'get_myPlayerData',{})
            if not player then return false end
            local entity=g.invoke(player,'get_mainControlEntityId',{})
            return type(entity)=='number' and entity>0
        end)
        return ok and value==true
    end
    function ctx.log(message) host.log(item.id,tostring(message)) end
    function ctx.report(state,message) report(item.id,state,message) end
    function ctx.setting(key,default)
        local value=host.config(item.id,key,tostring(default or ""))
        if type(default)=="number" then return tonumber(value) or default end
        if type(default)=="boolean" then return value=="true" or value=="1" end
        return value
    end
    function ctx.write_state(name,text) host.write_state(item.id,name,tostring(text)) end
    function ctx.key_down(vk) return host.key_down(vk) end
    if item.id == "kogyoku.petbridge" and host.pet_take and host.pet_publish then
        ctx.pet_bridge = { take = host.pet_take, publish = host.pet_publish }
    end
    function ctx.import(id)
        local allowed=false;for _,dep in ipairs(item.depends) do if dep==id then allowed=true end end
        assert(allowed,"模块未声明依赖："..id);assert(active[id] and not active[id].failed_start and not faults[id],"依赖未启动或已失败："..id);return active[id].exports
    end
    local function module(relative)
        assert(type(relative)=="string" and #relative<512,"无效的模块路径")
        if cache[relative]~=nil then return cache[relative] end
        assert(not loading[relative],"循环 require："..relative);loading[relative]=true
        local ok,result=pcall(function()
            local source=host.read(item.id,relative)
            local fn,err=load(source,"@"..item.id.."/"..relative,"t",env);assert(fn,err)
            return fn()
        end)
        loading[relative]=nil
        if not ok then error(result,0) end
        if result==nil then result=true end;cache[relative]=result;return result
    end
    function env.require(name)
        assert(type(name)=="string" and name:match("^[%w_./%-]+$") and not name:find("..",1,true),"无效 require 模块名")
        return module(name:gsub("%.","/")..".lua")
    end
    env.azml=ctx;env.print=ctx.log
    local exports=module(item.entry);assert(type(exports)=="table","Lua 入口必须返回生命周期表")
    if exports.on_start then
        local ok,err=invoke(function() assert(exports.on_start(ctx)~=false,"on_start 拒绝启动") end)
        if not ok then
            if exports.on_stop then
                local restored,restore_error=invoke(exports.on_stop,ctx)
                if not restored or restore_error==false then
                    active[item.id]={exports=exports,ctx=ctx,item=item,failed_start=true}
                    order[#order+1]=item.id
                    error(tostring(err).."；启动失败后的还原也失败："..tostring(restore_error))
                end
            end
            error(err)
        end
    end
    return {exports=exports,ctx=ctx,item=item}
end
local function sync()
    local ok, registry=pcall(host.registry)
    if not ok then host.log("registry",registry);return end
    local sorted, failures, map=resolve(registry); latest=map
    for id in pairs(faults) do if not map[id] or not map[id].enabled then faults[id]=nil end end
    local wanted={}
    for _,item in ipairs(sorted) do
        local ready=not faults[item.id]
        for _,dep in ipairs(item.depends) do if not wanted[dep] then ready=false end end
        if ready then wanted[item.id]=true end
    end
    for i=#order,1,-1 do
        local id=order[i];local running=active[id]
        if running and not wanted[id] then
            local success,err=invoke(function() if running.exports.on_stop then assert(running.exports.on_stop(running.ctx)~=false,"on_stop 拒绝停止") end end)
            if success then active[id]=nil;table.remove(order,i);report(id,faults[id] and "failed" or "disabled",faults[id] or "")
            else
                report(id,"stop_failed",err);host.log(id,err)
                -- A dependent that could not stop still needs its providers.
                local function retain(dependent)
                    for _,dep in ipairs(dependent.item.depends) do
                        wanted[dep]=true;if active[dep] then retain(active[dep]) end
                    end
                end
                retain(running)
            end
        end
    end
    for _,item in ipairs(registry) do
        if not active[item.id] and not faults[item.id] then
            if failures[item.id] then report(item.id,"blocked",failures[item.id])
            elseif not item.enabled then report(item.id,"disabled","") end
        end
    end
    for _,item in ipairs(sorted) do
        if not active[item.id] and not faults[item.id] then
            local ready=true;for _,dep in ipairs(item.depends) do if not active[dep] or active[dep].failed_start or faults[dep] then ready=false;report(item.id,"blocked","依赖启动失败："..dep) end end
            if ready then
                report(item.id,"starting","");local success,value=invoke(start,item)
                if success then active[item.id]=value;order[#order+1]=item.id
                    -- Preserve an explicit capability/status reported by the module.
                    if not value.exports.manages_status then report(item.id,"running","") end
                    host.log(item.id,"STARTED")
                else faults[item.id]=tostring(value);report(item.id,"failed",value);host.log(item.id,value) end
            end
        end
    end
end
local function tick(dt)
    elapsed=elapsed+math.min(math.max(dt,0),1)
    if elapsed>=0.5 then elapsed=0;sync() end
    for _,id in ipairs(order) do
        local running=active[id]
        if running and not running.failed_start and running.exports.on_tick then
            local ok,err=invoke(running.exports.on_tick,running.ctx,dt)
            if not ok then
                report(id,"failed",err);host.log(id,err)
                faults[id]=tostring(err)
                -- Stop future callbacks; on_stop is still required to restore state.
                running.exports.on_tick=nil
            end
        end
    end
end
__AZML_TICK=tick
sync()
