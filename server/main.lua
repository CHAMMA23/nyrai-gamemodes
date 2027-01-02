-- NYRA-I Gamemodes server: FFA, wingman/rifle/car-fight FFAs and Gun Game.
-- Instances run continuously: live round -> podium -> map vote -> next round.
local config = require 'config.server'
local locationPools = require 'shared.location_pools'
local gamemodeModes = require 'shared.modes'
local Guard = require '@core.modules.guard'
local core = exports.core

Gamemodes = Gamemodes or {}
Gamemodes.Instances = {}
Gamemodes.Previews = {}

local MELEE = 'WEAPON_NVMSTONEHATCHET'
local KNIFE = 'WEAPON_KNIFE'
local CAR_MODEL = `issi7`
local KILL_CREDIT_MS = 10000

local MODE_ALIASES = {
    mosin = 'mosin_ffa', cars = 'car_fights_ffa', car_fights = 'car_fights_ffa',
    rifle = 'rifle_ffa', wingman = 'wingman_ffa', pistol = 'pistol_ffa',
}

local instances = Gamemodes.Instances
local instanceOf = {} -- [src] = instance id
local lastHit = {}    -- [victimSrc] = { src, at, headshot }
local lastShot = {}   -- [attackerSrc] = time
local nextInstanceId = 1

local function online(src) return src and src > 0 and GetPlayerPing(src) > 0 end

local function normalizeMode(value)
    if type(value) ~= 'string' then return nil end
    local mode = value:gsub('_%d+$', '')
    mode = MODE_ALIASES[mode] or mode
    return config.modes[mode] and mode or nil
end

local function mapPool(mode)
    local pool = locationPools.get(mode)
    local list = {}
    for name, map in pairs(pool) do
        if map.spawns and #map.spawns > 0 then list[#list + 1] = name end
    end
    table.sort(list)
    return pool, list
end

local function isGungame(mode) return mode == 'gungame' end

local function maxValue(mode)
    return isGungame(mode) and #config.ladder or (config.killsToWin or 30)
end

local function statLabel(mode, value)
    if isGungame(mode) then return tostring(value), ('/%s'):format(#config.ladder) end
    return tostring(value), ('/%s'):format(config.killsToWin or 30)
end

local function each(instance, fn)
    for src, p in pairs(instance.players) do
        if online(src) then fn(src, p) end
    end
end

local function playerCount(instance)
    local n = 0
    for _ in pairs(instance.players) do n = n + 1 end
    return n
end

---------------------------------------------------------------------------
-- Weapons, spawns, vehicles
---------------------------------------------------------------------------

local function primaryWeapon(instance, p)
    if isGungame(instance.mode) then return config.ladder[p.tier] or config.ladder[1] end
    return config.modes[instance.mode]
end

-- The player's equipped locker skin for a base weapon (shop decides ownership), else the base.
local function skinFor(src, name)
    if GetResourceState('shop') ~= 'started' then return name end
    local ok, resolved = pcall(function() return exports.shop:ResolveWeaponSkin(src, name) end)
    return ok and type(resolved) == 'string' and resolved or name
end

local function clientMetadata(instance, p)
    if not gamemodeModes.isHopoutStyleMode(instance.mode) then return nil end
    -- giveLoadout runs first and records the skinned names the client must bind to.
    local primary = p.primaryName or primaryWeapon(instance, p)
    local melee = p.meleeName or MELEE
    return { rifleName = primary, primaryName = primary, meleeName = melee, meleeNameHash = joaat(melee) }
end

local function giveLoadout(src, instance, p)
    local primary = skinFor(src, primaryWeapon(instance, p))
    local melee = skinFor(src, MELEE)
    p.primaryName, p.meleeName = primary, melee
    local loadout = { [primary] = 250 }
    if gamemodeModes.isHopoutStyleMode(instance.mode) then
        loadout[melee] = 1
    elseif isGungame(instance.mode) then
        loadout[KNIFE] = 1
    else
        loadout[melee], loadout[KNIFE] = 1, 1
    end
    core:RemoveAllWeapons(src)
    for weapon, ammo in pairs(loadout) do core:GiveWeapon(src, weapon, ammo) end
    TriggerClientEvent('core:client:activityWeapons', src, loadout)
    TriggerClientEvent('uis:equipGrantedWeapon', src, primary)
end

local function pickSpawn(instance)
    local spawns = instance.map.spawns
    local best, bestDistance
    for _ = 1, math.min(6, #spawns) do
        local point = spawns[math.random(#spawns)]
        local nearest = math.huge
        each(instance, function(src)
            local ped = GetPlayerPed(src)
            if ped ~= 0 then
                local d = #(GetEntityCoords(ped) - vec3(point.x, point.y, point.z))
                if d < nearest then nearest = d end
            end
        end)
        if not bestDistance or nearest > bestDistance then best, bestDistance = point, nearest end
    end
    return vec4(best.x, best.y, best.z, best.w or 0.0)
end

local function removeVehicle(p, src)
    if p.vehicle and DoesEntityExist(p.vehicle) then DeleteEntity(p.vehicle) end
    p.vehicle = nil
    if src and online(src) then TriggerClientEvent('gamemodes:carFights:vehicleRemoved', src) end
end

local function spawnVehicle(instance, p, coords)
    if instance.mode ~= 'car_fights_ffa' then return nil end
    removeVehicle(p)
    local vehicle = CreateVehicleServerSetter(CAR_MODEL, 'automobile', coords.x, coords.y, coords.z, coords.w)
    local timeout = GetGameTimer() + 3000
    while (not DoesEntityExist(vehicle)) and GetGameTimer() < timeout do Wait(0) end
    if not DoesEntityExist(vehicle) then return nil end
    SetEntityRoutingBucket(vehicle, instance.bucket)
    p.vehicle = vehicle
    return NetworkGetNetworkIdFromEntity(vehicle)
end

---------------------------------------------------------------------------
-- Scoreboard
---------------------------------------------------------------------------

local function ranking(instance)
    local list = {}
    for src, p in pairs(instance.players) do list[#list + 1] = { src = src, p = p } end
    table.sort(list, function(a, b)
        if a.p.score ~= b.p.score then return a.p.score > b.p.score end
        if a.p.kills ~= b.p.kills then return a.p.kills > b.p.kills end
        return a.p.deaths < b.p.deaths
    end)
    return list
end

local function pushTop3(instance)
    local top = {}
    for i, entry in ipairs(ranking(instance)) do
        if i > 3 then break end
        local value, max = statLabel(instance.mode, entry.p.score)
        top[#top + 1] = { username = entry.p.username, value = value, maxValue = isGungame(instance.mode) and max or ' KILLS' }
    end
    instance.top3 = top
    each(instance, function(src) TriggerClientEvent('gamemodes:top3Updated', src, top) end)
end

local function pushStats(src, instance, p)
    local value, max = statLabel(instance.mode, p.score)
    TriggerClientEvent('gamemodes:statsUpdated', src, value, max)
end

---------------------------------------------------------------------------
-- Round lifecycle
---------------------------------------------------------------------------

local startVote

local function winnerData(instance, entry)
    if not entry then return nil end
    local player = core:GetPlayer(entry.src)
    local meta = player and player.metadata or {}
    local gang = Player(entry.src).state.gang
    local stats = player and core:GetModeStats(player.identifier, instance.mode) or {}
    local card = meta.calling_card or meta.callingCard
    return {
        id = entry.p.userId,
        username = entry.p.username,
        avatar = entry.p.avatar,
        kills = entry.p.kills,
        deaths = entry.p.deaths,
        wins = (stats.wins or 0),
        gang = gang and { label = gang.label or gang.tag, color = gang.color } or nil,
        plateImage = type(card) == 'string' and card ~= '' and (card:find('%.') and card or card .. '.webp') or 'default_red.webp',
        outfit = player and player.appearance or nil,
        emoteId = meta.victoryEmote or meta.victory_emote,
    }
end

local function endRound(instance)
    if instance.phase ~= 'live' then return end
    instance.phase = 'podium'
    local order = ranking(instance)
    local winners = { first = winnerData(instance, order[1]), second = winnerData(instance, order[2]), third = winnerData(instance, order[3]) }

    for index, entry in ipairs(order) do
        local player = core:GetPlayer(entry.src)
        if player then
            local won = index == 1 and entry.p.score > 0
            core:AddModeStats(player.identifier, instance.mode, {
                kills = entry.p.kills, deaths = entry.p.deaths, headshots = entry.p.headshots,
                matches = 1, wins = won and 1 or 0, losses = won and 0 or 1,
            })
            if GetResourceState('battlepass') == 'started' then
                local src, kills = entry.src, entry.p.kills
                CreateThread(function() pcall(function() exports.battlepass:AddMatchProgress(src, { kills = kills, won = won }) end) end)
            end
        end
    end
    if order[1] and order[1].p.score > 0 then Gamemodes.RecordMatchResult(instance.mode, order[1].src) end

    each(instance, function(src, p)
        removeVehicle(p, src)
        TriggerClientEvent('gamemodes:matchEnded', src, winners)
    end)
    SetTimeout(config.podiumMsec or 10000, function()
        if instances[instance.id] ~= instance then return end
        if instance.private then return Gamemodes.FinishPrivate(instance) end
        startVote(instance)
    end)
end

local function startRound(instance)
    if instances[instance.id] ~= instance then return end
    instance.phase = 'countdown'
    instance.endTime = nil
    local countdown = config.countdownMsec or 5000
    each(instance, function(src, p)
        p.kills, p.deaths, p.headshots, p.score, p.tier = 0, 0, 0, 0, 1
        Player(src).state:set('isDead', false, true)
        local spawn = pickSpawn(instance)
        giveLoadout(src, instance, p)
        local netId = spawnVehicle(instance, p, spawn)
        local value, max = statLabel(instance.mode, 0)
        TriggerClientEvent('gamemodes:roundStarting', src, spawn, countdown, instance.mode, value, max, false, clientMetadata(instance, p), netId)
    end)
    pushTop3(instance)
    SetTimeout(countdown, function()
        if instances[instance.id] ~= instance then return end
        local now = GetGameTimer()
        instance.phase = 'live'
        instance.endTime = now + (config.durationMsec or 300000)
        each(instance, function(src) TriggerClientEvent('gamemodes:roundLive', src, instance.endTime, now) end)
    end)
end

startVote = function(instance)
    if instances[instance.id] ~= instance then return end
    if playerCount(instance) == 0 then
        instances[instance.id] = nil
        return
    end
    instance.phase = 'voting'
    instance.votes, instance.voted = {}, {}
    local pool, names = mapPool(instance.mode)
    local candidates, used = {}, {}
    while #candidates < math.min(3, #names) do
        local name = names[math.random(#names)]
        if not used[name] then
            used[name] = true
            local map = pool[name]
            candidates[#candidates + 1] = { name = name, label = map.label or name, desc = 'FFA', votes = 0, imageKey = map.image or ('locations/%s.webp'):format(name:lower():gsub('%s+', '_')) }
            instance.votes[name] = 0
        end
    end
    local now = GetGameTimer()
    local duration = config.voteMsec or 15000
    each(instance, function(src) TriggerClientEvent('gamemodes:voteStarted', src, { candidates = candidates, endTime = now + duration, endServerNow = now }) end)
    SetTimeout(duration, function()
        if instances[instance.id] ~= instance or instance.phase ~= 'voting' then return end
        local selected, best = instance.mapName, -1
        for name, votes in pairs(instance.votes) do
            if votes > best or (votes == best and math.random() < 0.5) then selected, best = name, votes end
        end
        instance.mapName, instance.map = selected, pool[selected] or instance.map
        instance.phase = 'transition'
        each(instance, function(src) TriggerClientEvent('gamemodes:voteEnded', src) end)
        SetTimeout(2500, function() startRound(instance) end)
    end)
end

local function createInstance(mode, forcedMap)
    local pool, names = mapPool(mode)
    if #names == 0 then return nil, 'No maps are available for this mode.' end
    local mapName = (forcedMap and pool[forcedMap]) and forcedMap or names[math.random(#names)]
    local id = nextInstanceId
    nextInstanceId = nextInstanceId + 1
    local now = GetGameTimer()
    local instance = {
        id = id, key = ('%s_%s'):format(mode, id), mode = mode, bucket = 5000 + id,
        mapName = mapName, map = pool[mapName], players = {}, top3 = {},
        phase = 'live', endTime = now + (config.durationMsec or 300000),
    }
    SetRoutingBucketPopulationEnabled(instance.bucket, false)
    SetRoutingBucketEntityLockdownMode(instance.bucket, 'relaxed')
    instances[id] = instance
    return instance
end

local function findInstance(mode, preferredKey)
    local count = 0
    for _, instance in pairs(instances) do
        if instance.mode == mode and not instance.private then
            count = count + 1
            if not instance.private and (not preferredKey or instance.key == preferredKey) and (instance.phase == 'live' or instance.phase == 'countdown')
                and playerCount(instance) < (config.maxPlayers or 64) then
                return instance
            end
        end
    end
    if preferredKey then return findInstance(mode) end
    if count >= (config.maxInstancesPerMode or 20) then return nil, 'All lobbies for this mode are full. Try again shortly.' end
    return createInstance(mode)
end

---------------------------------------------------------------------------
-- Joining / leaving
---------------------------------------------------------------------------

local function resetState(src, inGame)
    local state = Player(src).state
    state:set('adminFrozen', false, true)
    state:set('activityOwner', inGame and 'gamemodes' or nil, true)
    state:set('inSafezone', not inGame, true)
    state:set('pvpAllowed', inGame, true)
    state:set('isDead', false, true)
end

function Gamemodes.Leave(src, silent)
    Gamemodes.Previews[src] = nil
    local instance = instances[instanceOf[src] or -1]
    instanceOf[src] = nil
    lastHit[src], lastShot[src] = nil, nil
    if not instance then return false end
    local p = instance.players[src]
    instance.players[src] = nil
    if p then removeVehicle(p, not silent and src or nil) end
    if playerCount(instance) == 0 and instance.phase == 'live' then
        instances[instance.id] = nil
    else
        pushTop3(instance)
    end
    return true
end

lib.callback.register('gamemodes:server:enterPreview', function(source, instanceIdOrMode)
    if not Guard.rateLimit(source, 'gmPreview', 3, 3000) then return false, 'Please wait a moment.' end
    local player = core:GetPlayer(source)
    if not player then return false, 'Player not found' end
    local mode = normalizeMode(instanceIdOrMode)
    if not mode then return false, 'Unknown game mode.' end
    local activity = Player(source).state.activityOwner
    if activity and activity ~= 'gamemodes' then return false, 'Leave your current activity first (/leave).' end
    if instanceOf[source] then return false, 'You are already in a game.' end

    local instance = findInstance(mode)
    local map = instance and instance.map
    if not map then
        local pool, names = mapPool(mode)
        map = pool[names[1] or '']
    end
    if not map then return false, 'No maps are available for this mode.' end
    Gamemodes.Previews[source] = { mode = mode, key = instance and instance.key or nil }
    return { mode = mode, instanceId = instance and instance.key or mode, coords = map.coords, isCayoIsland = false }
end)

lib.callback.register('gamemodes:server:enterMode', function(source, instanceIdOrMode)
    if not Guard.rateLimit(source, 'gmEnter', 3, 3000) then return false, 'Please wait a moment.' end
    local player = core:GetPlayer(source)
    if not player then return false, 'Player not found' end
    local preview = Gamemodes.Previews[source]
    local mode = (preview and preview.mode) or normalizeMode(instanceIdOrMode)
    if not mode then return false, 'Unknown game mode.' end
    local activity = Player(source).state.activityOwner
    if activity and activity ~= 'gamemodes' then return false, 'Leave your current activity first (/leave).' end
    if instanceOf[source] then return false, 'You are already in a game.' end

    local instance, err = findInstance(mode, preview and preview.key)
    if not instance then return false, err end
    Gamemodes.Previews[source] = nil

    local p = {
        userId = player.userId, username = player.username, avatar = core:GetAvatar(player),
        kills = 0, deaths = 0, headshots = 0, score = 0, tier = 1,
    }
    instance.players[source] = p
    instanceOf[source] = instance.id
    core:SetPlayerRoutingBucket(source, instance.bucket)
    resetState(source, true)

    local spawn = pickSpawn(instance)
    giveLoadout(source, instance, p)
    local netId = spawnVehicle(instance, p, spawn)
    pushTop3(instance)
    core:Log('INFO', ('%s joined %s (instance %s, %s)'):format(player.username, mode, instance.key, instance.mapName), source)

    local now = GetGameTimer()
    return {
        mode = mode,
        spawnCoords = spawn,
        gameEndTime = instance.endTime or (now + (config.durationMsec or 300000)),
        gameEndServerNow = now,
        statsValue = select(1, statLabel(mode, 0)),
        statsMaxValue = select(2, statLabel(mode, 0)),
        top3 = instance.top3,
        isCayoIsland = false,
        metadata = clientMetadata(instance, p),
        vehicleNetId = netId,
    }
end)

RegisterNetEvent('gamemodes:server:exitPreview', function()
    local src = source
    Gamemodes.Previews[src] = nil
end)

RegisterNetEvent('gamemodes:server:leave', function()
    local src = source
    if not instanceOf[src] and not Gamemodes.Previews[src] then return end
    core:LeaveActivity(src)
end)

lib.callback.register('gamemodes:server:submitMapVote', function(source, mapName)
    local instance = instances[instanceOf[source] or -1]
    if not instance or instance.phase ~= 'voting' or instance.voted[source] then return false end
    if type(mapName) ~= 'string' or instance.votes[mapName] == nil then return false end
    instance.voted[source] = true
    instance.votes[mapName] = instance.votes[mapName] + 1
    each(instance, function(src) TriggerClientEvent('gamemodes:voteUpdated', src, { map = mapName, votes = instance.votes[mapName] }) end)
    return true
end)

lib.callback.register('gamemodes:server:getActiveModes', function()
    local list = {}
    for mode in pairs(config.modes) do
        local players = 0
        for _, instance in pairs(instances) do
            if instance.mode == mode then players = players + playerCount(instance) end
        end
        list[#list + 1] = { id = mode, players = players }
    end
    table.sort(list, function(a, b) return a.id < b.id end)
    return list
end)

---------------------------------------------------------------------------
-- Damage and kills
---------------------------------------------------------------------------

AddEventHandler('weaponDamageEvent', function(sender, data)
    sender = tonumber(sender) -- FiveM passes the sender's net id as a string
    if not sender then return end
    local instance = instances[instanceOf[sender] or -1]
    if not instance then return end
    local weapon = core:GetWeaponByHash(data.weaponType)
    if not weapon or weapon.type == 'melee' then return end
    -- Gun game has no mode entry: scripted pistol/rifle damage, everything else native.
    local tune = config.damage[instance.mode] or (config.damageByType or {})[weapon.type]
    if not tune then return end
    CancelEvent()
    if instance.phase ~= 'live' then return end

    local netId = data.hitGlobalId or (data.hitGlobalIds and data.hitGlobalIds[1])
    local entity = netId and NetworkGetEntityFromNetworkId(netId) or 0
    if entity == 0 or not DoesEntityExist(entity) or GetEntityType(entity) ~= 1 then return end
    local victimSrc = NetworkGetEntityOwner(entity)
    if not victimSrc or victimSrc == sender or GetPlayerPed(victimSrc) ~= entity then return end
    if instanceOf[victimSrc] ~= instance.id then return end
    if Player(sender).state.isDead or Player(victimSrc).state.isDead then return end

    local now = GetGameTimer()
    if lastShot[sender] and now - lastShot[sender] < tune.interval * 0.6 then return end
    lastShot[sender] = now
    local headshot = data.hitComponent == 20
    local damage = headshot and tune.head or tune.body
    lastHit[victimSrc] = { src = sender, at = now, headshot = headshot }
    TriggerClientEvent('gamemodes:applyDamage', victimSrc, damage, headshot)
end)

AddEventHandler('core:server:playerKilled', function(victimSrc, killerSrc)
    local instance = instances[instanceOf[victimSrc] or -1]
    if not instance then return end
    local victim = instance.players[victimSrc]
    if not victim then return end

    local hit = lastHit[victimSrc]
    lastHit[victimSrc] = nil
    if (not killerSrc or killerSrc == victimSrc) and hit and GetGameTimer() - hit.at < KILL_CREDIT_MS then killerSrc = hit.src end
    local killer = killerSrc and killerSrc ~= victimSrc and instanceOf[killerSrc] == instance.id and instance.players[killerSrc]

    if instance.phase == 'live' then
        victim.deaths = victim.deaths + 1
        if killer then
            killer.kills = killer.kills + 1
            if hit and hit.src == killerSrc and hit.headshot then killer.headshots = killer.headshots + 1 end
            if isGungame(instance.mode) then
                local finalWeapon = killer.tier >= #config.ladder
                killer.tier = math.min(#config.ladder, killer.tier + 1)
                killer.score = killer.tier - 1
                local victimWeapon = GetSelectedPedWeapon(GetPlayerPed(killerSrc))
                if victimWeapon == joaat(KNIFE) and victim.tier > 1 then
                    victim.tier = victim.tier - 1
                    victim.score = victim.tier - 1
                end
                if finalWeapon then
                    killer.score = #config.ladder
                    pushStats(killerSrc, instance, killer)
                    pushTop3(instance)
                    return endRound(instance)
                end
                giveLoadout(killerSrc, instance, killer)
            else
                killer.score = killer.kills
            end
            if gamemodeModes.isHopoutStyleMode(instance.mode) then
                TriggerClientEvent('gamemodes:applyKillSiphon', killerSrc, 100)
            end
            pushStats(killerSrc, instance, killer)
            if not isGungame(instance.mode) and killer.score >= (config.killsToWin or 30) then
                pushTop3(instance)
                return endRound(instance)
            end
        end
        pushStats(victimSrc, instance, victim)
        pushTop3(instance)
    end

    SetTimeout(config.respawnMsec or 2500, function()
        if instanceOf[victimSrc] ~= instance.id or not online(victimSrc) then return end
        if instance.phase ~= 'live' and instance.phase ~= 'countdown' then return end
        local spawn = pickSpawn(instance)
        Player(victimSrc).state:set('isDead', false, true)
        TriggerClientEvent('core:client:recover', victimSrc, 'respawn', spawn)
        SetTimeout(600, function()
            if instanceOf[victimSrc] ~= instance.id then return end
            giveLoadout(victimSrc, instance, victim)
            local netId = spawnVehicle(instance, victim, spawn)
            if netId then TriggerClientEvent('gamemodes:respawnVehicle', victimSrc, netId) end
        end)
    end)
end)

-- Round timer
CreateThread(function()
    while true do
        Wait(1000)
        local now = GetGameTimer()
        for id, instance in pairs(instances) do
            for src in pairs(instance.players) do
                if not online(src) then Gamemodes.Leave(src, true) end
            end
            if instances[id] and instance.phase == 'live' and instance.endTime and now >= instance.endTime then
                endRound(instance)
            end
        end
    end
end)

AddEventHandler('playerDropped', function()
    Gamemodes.Leave(source, true)
end)

AddEventHandler('onResourceStop', function(resource)
    if resource ~= GetCurrentResourceName() then return end
    for _, instance in pairs(instances) do
        for _, p in pairs(instance.players) do removeVehicle(p) end
    end
end)

---------------------------------------------------------------------------
-- Exports
---------------------------------------------------------------------------

exports('ExitPreview', function(src) Gamemodes.Previews[src] = nil end)
exports('LeaveMode', function(src) return Gamemodes.Leave(src, false) end)
exports('JoinMode', function(src, mode)
    mode = normalizeMode(mode)
    if not mode or not online(src) then return false end
    TriggerClientEvent('gamemodes:client:enterMode', src, mode)
    return true
end)
exports('IsInGame', function(src) return instanceOf[src] ~= nil end)
exports('GetPlayerMatchChat', function(src)
    local instance = instances[instanceOf[src] or -1]
    if not instance then return nil end
    local members = {}
    for memberSrc in pairs(instance.players) do members[#members + 1] = memberSrc end
    return { matchId = 'gm:' .. instance.key, team = nil, teamMembers = members, members = members }
end)
exports('GetInstances', function()
    local list = {}
    for _, instance in pairs(instances) do
        local players = {}
        for src, p in pairs(instance.players) do players[#players + 1] = { id = src, userId = p.userId, username = p.username, avatar = p.avatar } end
        list[#list + 1] = { id = 'gm:' .. instance.id, mode = instance.mode, map = instance.mapName, phase = instance.phase, bucket = instance.bucket, players = players }
    end
    return list
end)

---------------------------------------------------------------------------
-- Private instances (custom lobbies)
---------------------------------------------------------------------------

function Gamemodes.FinishPrivate(instance)
    local members = {}
    for src in pairs(instance.players) do members[#members + 1] = src end
    for _, src in ipairs(members) do
        Gamemodes.Leave(src, true)
        if online(src) then
            core:RemoveAllWeapons(src)
            TriggerClientEvent('core:onRemoveAllWeapons', src)
            TriggerClientEvent('gamemodes:cleanup', src, false)
        end
    end
    instances[instance.id] = nil
    TriggerEvent('gamemodes:privateEnded', instance.lobbyId, members)
end

--- Starts a one-round private instance for a custom lobby.
---@return integer? instanceId, string? error
exports('StartPrivate', function(mode, sources, mapName, lobbyId)
    mode = normalizeMode(mode)
    if not mode then return nil, 'Unknown game mode.' end
    local instance, err = createInstance(mode, mapName)
    if not instance then return nil, err end
    instance.private, instance.lobbyId = true, lobbyId
    instance.phase = 'transition'
    for _, src in ipairs(sources or {}) do
        local player = online(src) and core:GetPlayer(src)
        if player and not instanceOf[src] then
            instance.players[src] = { userId = player.userId, username = player.username, avatar = core:GetAvatar(player), kills = 0, deaths = 0, headshots = 0, score = 0, tier = 1 }
            instanceOf[src] = instance.id
            core:SetPlayerRoutingBucket(src, instance.bucket)
            resetState(src, true)
            TriggerClientEvent('gamemodes:privateStarting', src)
        end
    end
    if playerCount(instance) < 2 then
        for src in pairs(instance.players) do Gamemodes.Leave(src, true) end
        instances[instance.id] = nil
        return nil, 'At least two players are required.'
    end
    SetTimeout(600, function() startRound(instance) end)
    return instance.id
end)
exports('GetMapList', function(mode)
    mode = normalizeMode(mode)
    if not mode then return {} end
    local pool, names = mapPool(mode)
    local list = {}
    for index, name in ipairs(names) do
        local map = pool[name]
        list[#list + 1] = { id = name, label = map.label or name, image = map.image or ('locations/%s.webp'):format(name:lower():gsub('%s+', '_')), locationIndex = index }
    end
    return list
end)
