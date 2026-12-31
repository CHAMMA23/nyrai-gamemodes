local utils = require '@core.modules.utils'
local config = require 'config.client'
local hopoutsClientConfig = require '@hopouts.config.client'
local metadata = require 'shared.metadata'
local gamemodeModes = require 'shared.modes'
local carFights = require 'client.car_fights'

local appearance = exports.appearance
local hopouts = exports.hopouts
local admin = exports.admin
local perks = exports.perks
local core = exports.core
local misc = exports.misc
local ui = exports.ui

local playerState = LocalPlayer.state

local currentPreviewInstanceId = nil
local currentPreviewMode = nil
local previousCoords = nil
local previewReturnsToSpawn = false
local currentCam = nil
local currentGame = nil
local podiumPeds = {}

---@param meta table
local function handleGunDelayedPull(meta)
    if meta.lastEquippedWeapon == 0 then
        return
    end

    local currentTime = GetGameTimer()
    if currentTime - meta.lastEquippedWeapon < hopoutsClientConfig.pullOutGunTimeMsec then
        DisablePlayerFiring(cache.playerId, true)
    else
        meta.lastEquippedWeapon = 0
    end
end

---@param meta table
local function handleMeleeSprint(meta)
    local meleeNameHash = meta.meleeNameHash or (meta.meleeName and joaat(meta.meleeName))
    if not meleeNameHash then
        return
    end

    if cache.weapon == meleeNameHash then
        if not meta.hasSprintModifier then
            SetRunSprintMultiplierForPlayer(cache.playerId, 1.2)
            meta.hasSprintModifier = true
        end
    elseif meta.hasSprintModifier then
        SetRunSprintMultiplierForPlayer(cache.playerId, 1.0)
        meta.hasSprintModifier = false
    end

    if IsPlayerBattleAware(cache.playerId) and GetConvarInt('ranked_disableBattleReset', 0) == 0 then
        SetPedUsingActionMode(cache.ped, false, -1, 'DEFAULT_ACTION')
    end
end

local healthPerTime = 4
local healthDelayInterval = hopoutsClientConfig.medKitTimeMsec
    * healthPerTime
    / hopoutsClientConfig.healthPerMedkit

---@type table<string, string>
local defaultItemKeybinds = {
    rifle = '1',
    axe = '3',
    vest = '4',
    medkit = '5',
    blunt = '6',
}

---@param key 'rifle' | 'axe' | 'vest' | 'medkit' | 'blunt'
---@return string
local function getItemKeybind(key)
    local currentKey = hopouts:GetItemKeybindKey(key)

    if currentKey and currentKey ~= '' then
        return currentKey
    end

    return defaultItemKeybinds[key] or ''
end

---@param currentAmmo integer?
---@param weaponName string
---@return integer
local function getClipAmmo(currentAmmo, weaponName)
    if not currentAmmo or currentAmmo == -1 then
        return GetMaxAmmoInClip(cache.ped, weaponName, false)
    end

    return currentAmmo
end

---@param meta table
---@return string?
local function getPrimaryWeaponName(meta)
    return meta.primaryName or meta.rifleName
end

---@param meta table
---@return integer
local function getPrimaryClipAmmo(meta)
    return meta.primaryClipAmmo or meta.rifleClipAmmo
end

---@param meta table
---@param clipAmmo integer
local function setPrimaryClipAmmo(meta, clipAmmo)
    meta.primaryClipAmmo = clipAmmo
    meta.rifleClipAmmo = clipAmmo
end

---@param game ClientGamemodeState
---@return 'rifle' | 'pistol'
local function getPrimaryHotbarIcon(game)
    return (game.mode == 'wingman_ffa' or game.mode == 'car_fights_ffa' or game.mode == 'pistol_ffa') and 'pistol'
        or 'rifle'
end

---@param game ClientGamemodeState
---@param meta table
local function updateHopoutStyleHotbar(game, meta)
    local primaryName = getPrimaryWeaponName(meta)
    local meleeName = meta.meleeName

    if not primaryName or not meleeName then
        return
    end

    local selectedWeapon = GetSelectedPedWeapon(cache.ped)
    local primaryHash = joaat(primaryName)
    local meleeHash = joaat(meleeName)

    local primaryValid, primaryAmmo = GetAmmoInClip(cache.ped, primaryName)
    if primaryValid then
        setPrimaryClipAmmo(meta, primaryAmmo)
    end

    local sendData = {
        primaryIcon = getPrimaryHotbarIcon(game),
        rifle = {
            selected = selectedWeapon == primaryHash,
            currentAmmo = getClipAmmo(getPrimaryClipAmmo(meta), primaryName),
            totalAmmo = GetAmmoInPedWeapon(cache.ped, primaryName),
            keybind = getItemKeybind('rifle'),
        },
        axe = {
            selected = selectedWeapon == meleeHash,
            count = 1,
            keybind = getItemKeybind('axe'),
        },
        blunt = {
            count = hopoutsClientConfig.numJoints - (meta.numJointsUsed or 0),
            keybind = getItemKeybind('blunt'),
        },
        medkit = {
            count = hopoutsClientConfig.numMedKitItems - (meta.numMedKitsUsed or 0),
            keybind = getItemKeybind('medkit'),
        },
        vest = {
            count = hopoutsClientConfig.numArmorItems - (meta.numArmorsUsed or 0),
            keybind = getItemKeybind('vest'),
        },
    }

    if lib.table.matches(game.lastSentHotbarData, sendData) then
        return
    end

    ui:setRifleFfaHotbarData(sendData)
    game.lastSentHotbarData = sendData
end

---@param meta table
local function resetHopoutStyleConsumables(meta)
    meta.lastUsedBlunt = 0
    meta.numJointsUsed = 0
    meta.lastUsedArmor = 0
    meta.numArmorsUsed = 0
    meta.numMedKitsUsed = 0
    meta.healthToGive = 0
    meta.lastGaveHealth = 0
end

---@param meta table
local function refillPrimaryClip(meta)
    setPrimaryClipAmmo(meta, -1)

    local primaryName = getPrimaryWeaponName(meta)
    if not primaryName then
        return
    end

    local primaryHash = joaat(primaryName)
    if not HasPedGotWeapon(cache.ped, primaryHash, false) then
        return
    end

    SetAmmoInClip(cache.ped, primaryHash, GetMaxAmmoInClip(cache.ped, primaryHash, true))
end

---@param game ClientGamemodeState
---@param meta table
local function handleItemKeyBinds(game, meta)
    if IsPedShooting(cache.ped) or IsPedReloading(cache.ped) then
        updateHopoutStyleHotbar(game, meta)
    end
end

---@param meta table
local function handleMedKit(meta)
    local currentTime = GetGameTimer()
    if currentTime - meta.lastGaveHealth < healthDelayInterval then
        return
    end

    local healthToGive = math.min(meta.healthToGive, healthPerTime)
    local currentHealth = GetEntityHealth(cache.ped)

    if currentHealth < 200 then
        SetEntityHealth(cache.ped, currentHealth + healthToGive)
    end

    meta.healthToGive -= healthToGive
    meta.lastGaveHealth = currentTime
end

---@param meta table
local function handleItemDurationEffects(meta)
    if meta.healthToGive ~= 0 then
        handleMedKit(meta)
    end
end

---@param meta table
local function handleFirstPersonShooting(meta)
    if currentGame?.mode == 'car_fights_ffa' then
        return
    end

    local isVehicleAiming = cache.vehicle
        and (IsDisabledControlPressed(0, 24) or IsDisabledControlPressed(0, 25))

    if meta.forceFirstPersonNextFrame then
        if isVehicleAiming then
            if not meta.previousVehicleViewMode then
                meta.previousVehicleViewMode = GetFollowVehicleCamViewMode()
            end

            SetFollowVehicleCamViewMode(4)
        end

        meta.forceFirstPersonNextFrame = false
    end

    if isVehicleAiming then
        if not meta.previousVehicleViewMode then
            DisableControlAction(0, 25, true)
            DisableControlAction(0, 50, true)
            DisableControlAction(0, 68, true)
            DisableControlAction(0, 70, true)
            DisableAimCamThisUpdate()
            meta.forceFirstPersonNextFrame = true
        end
    elseif meta.previousVehicleViewMode then
        SetFollowVehicleCamViewMode(meta.previousVehicleViewMode)
        meta.previousVehicleViewMode = nil
    end
end

---@param weaponName string
---@param meta table
---@param instant boolean
---@param allowVehicle boolean
---@param clipAmmo integer?
local function tryEquipWeapon(weaponName, meta, instant, allowVehicle, clipAmmo)
    if cache.vehicle and not allowVehicle then
        return
    end

    local weaponHash = joaat(weaponName)
    local hasWeapon, currentWeaponHash = GetCurrentPedWeapon(cache.ped)

    if hasWeapon and currentWeaponHash == weaponHash then
        SetCurrentPedWeapon(cache.ped, `WEAPON_UNARMED`, true)
        return
    end

    if not HasPedGotWeapon(cache.ped, weaponHash, false) then
        return
    end

    SetCurrentPedWeapon(cache.ped, weaponHash, true)

    if clipAmmo and clipAmmo >= 0 then
        local ammoBefore = GetAmmoInPedWeapon(cache.ped, weaponHash)
        SetAmmoInClip(cache.ped, weaponHash, clipAmmo)
        SetPedAmmo(cache.ped, weaponHash, ammoBefore)
    end

    if instant then
        return
    end

    lib.requestAnimDict('reaction@intimidation@1h')
    TaskPlayAnim(
        cache.ped,
        'reaction@intimidation@1h',
        'intro',
        8.0,
        8.0,
        hopoutsClientConfig.pullOutGunTimeMsec // 1.2,
        48,
        0.0,
        false,
        false,
        false
    )
    RemoveAnimDict('reaction@intimidation@1h')

    meta.lastEquippedWeapon = GetGameTimer()
end

---@param meta table
local function ensurePrimaryWeaponSelected(meta)
    local primaryName = getPrimaryWeaponName(meta)
    if not primaryName then
        return
    end

    local allowVehicle = currentGame?.mode == 'car_fights_ffa'
    tryEquipWeapon(primaryName, meta, true, allowVehicle, getPrimaryClipAmmo(meta))
end

---@param game ClientGamemodeState
local function initHopoutStyleHotbar(game)
    local meta = game.metadata

    game.lastSentHotbarData = nil
    ensurePrimaryWeaponSelected(meta)
    updateHopoutStyleHotbar(game, meta)
end

AddEventHandler('gamemodes:carFights:vehicleReady', function()
    if not currentGame or currentGame.mode ~= 'car_fights_ffa' then
        return
    end

    initHopoutStyleHotbar(currentGame)
end)

local function disableWeaponWheelThread()
    CreateThread(function()
        while currentGame and gamemodeModes.isHopoutStyleMode(currentGame.mode) do
            HudWeaponWheelIgnoreSelection()
            DisableControlAction(0, 37, true)

            local meta = currentGame.metadata

            handleGunDelayedPull(meta)
            handleMeleeSprint(meta)
            handleItemDurationEffects(meta)
            handleFirstPersonShooting(meta)
            handleItemKeyBinds(currentGame, meta)

            Wait(0)
        end
    end)
end

---@param serverEndTime number
---@param serverNow number?
---@return number
local function localEndTimeFromServer(serverEndTime, serverNow)
    if type(serverNow) ~= 'number' then
        return serverEndTime
    end

    return GetNetworkTime() + math.max(0, serverEndTime - serverNow)
end

---@param enabled boolean
local function setCayoPericoEnabled(enabled)
    misc:ToggleCayoPerico(enabled)
end

local function destroyCurrentCam()
    if not currentCam then
        return
    end

    if DoesCamExist(currentCam) then
        SetCamActive(currentCam, false)
        DestroyCam(currentCam, true)
    end

    ClearFocus()
    RenderScriptCams(false, false, 0, false, false)

    currentCam = nil
end

---@param hash string | integer
---@param coords vector4
---@param outfit? table
---@param emoteId? string
---@param anim? { dict: string; name: string }
local function createPodiumPed(hash, coords, outfit, emoteId, anim)
    local model = lib.requestModel(hash)
    local entity = CreatePed(1, model, coords.x, coords.y, coords.z, coords.w, false, true)
    SetModelAsNoLongerNeeded(model)

    lib.waitFor(function()
        if DoesEntityExist(entity) then
            return true
        end
    end)

    SetBlockingOfNonTemporaryEvents(entity, true)
    FreezeEntityPosition(entity, true)
    SetEntityInvincible(entity, true)

    if outfit then
        appearance:setPedAppearance(entity, outfit)
    else
        SetPedDefaultComponentVariation(entity)
    end

    if anim then
        if emoteId then
            local emoteData = core:GetEmoteItem(emoteId)
            if emoteData then
                anim = {
                    dict = emoteData.dict,
                    name = emoteData.anim,
                }
            end
        end
        lib.playAnim(entity, anim.dict, anim.name, 8.0, -8.0, -1, 0, 0, false, 0, false)
    end

    return entity
end

local function cleanupPodiumPeds()
    for _, v in pairs(podiumPeds) do
        utils.deleteEntity(v)
    end

    podiumPeds = {}
end

local function suppressGamemodeRoundUi()
    ui:setRifleFfaHotbarVisible(false)
    ui:setFfaMapSelectVisible(false)
    ui:setFfaWinnersVisible(false)
    ui:setFfaStatsVisible(false)
    ui:setCountdownValue(0)
end

---@param visible boolean
---@param hopoutStyleMode? boolean
local function setFfaLiveRoundUiVisible(visible, hopoutStyleMode)
    ui:setFfaStatsVisible(visible)

    if visible then
        local showHotbar = hopoutStyleMode

        if showHotbar == nil and currentGame then
            showHotbar = gamemodeModes.isHopoutStyleMode(currentGame.mode)
        end

        if showHotbar then
            ui:setRifleFfaHotbarVisible(true)
        end
    else
        ui:setRifleFfaHotbarVisible(false)
    end
end

local function restoreAfterLeaveMidFlow()
    suppressGamemodeRoundUi()
    cleanupPodiumPeds()
    destroyCurrentCam()
    setCayoPericoEnabled(false)

    if IsScreenFadedOut() then
        DoScreenFadeIn(500)
    end
end

---@param visible boolean
local function toggleUisVisibility(visible)
    ui:setVitalsVisible(visible)
    ui:setWatermarkMicVisible(visible)
end

---@param disabled boolean
local function toggleUisDisabled(disabled)
    if disabled then
        ui:disableMenu()
    else
        ui:enableMenu()
    end

    -- should only disable during camera phases
    -- ui:disablePauseMenu(disabled)
end

---@param instanceIdOrMode string
local function enterMode(instanceIdOrMode, options)
    if currentPreviewInstanceId or currentPreviewMode or currentGame then
        return
    end

    currentPreviewInstanceId = instanceIdOrMode
    previewReturnsToSpawn = options and options.returnToSpawn == true or false

    CreateThread(function()
        while currentPreviewInstanceId do
            DisableAllControlActions(0)
            DisablePlayerFiring(cache.playerId, true)

            Wait(0)
        end
    end)

    toggleUisVisibility(false)
    toggleUisDisabled(true)
    DoScreenFadeOut(0)
    Wait(500)

    local previewData, err = lib.callback.await('gamemodes:server:enterPreview', false, instanceIdOrMode)

    if not previewData then
        lib.print.error(('Unable to enter preview for gamemode: %s. Error: %s'):format(instanceIdOrMode, err))

        currentPreviewInstanceId = nil
        currentPreviewMode = nil

        DoScreenFadeIn(0)
        toggleUisDisabled(false)
        toggleUisVisibility(true)

        ui:notify({ type = 'error', text = err, duration = 5000 })

        TriggerEvent('gamemodes:exitPreview')
        return
    end

    local mode = previewData.mode
    local previewCoords = previewData.coords

    currentPreviewMode = mode
    currentPreviewInstanceId = previewData.instanceId or instanceIdOrMode

    setCayoPericoEnabled(previewData.isCayoIsland)

    local coords, heading = GetEntityCoords(cache.ped), GetEntityHeading(cache.ped)
    previousCoords = vec4(coords.x, coords.y, coords.z, heading)

    SetEntityInvincible(cache.ped, true)
    SetEntityVisible(cache.ped, false, false)

    core:TeleportToCoords(previewCoords, false, { cameraOnly = true })

    if not IsEntityPositionFrozen(cache.ped) then
        FreezeEntityPosition(cache.ped, true)
    end

    destroyCurrentCam()

    currentCam = CreateCam('DEFAULT_SCRIPTED_CAMERA', true)

    local cx, cy, cz = previewCoords.x, previewCoords.y, previewCoords.z
    SetCamCoord(currentCam, cx, cy, cz)

    local rad = math.rad(previewCoords.w)
    local lookAhead = 40.0
    PointCamAtCoord(currentCam, cx - math.sin(rad) * lookAhead, cy + math.cos(rad) * lookAhead, cz - 45.0)

    RenderScriptCams(true, false, 0, true, false)

    SetFocusPosAndVel(previewCoords.x, previewCoords.y, previewCoords.z, 0.0, 0.0, 0.0)

    ui:setGamemodePreviewData(config.previewData[mode])
    ui:setGamemodePreviewVisible(true)

    DoScreenFadeIn(500)
end

exports('enterMode', enterMode)

---@param data EnterGameData
---@param isExistingPlayer? boolean
local function enterGame(data, isExistingPlayer)
    if NetworkIsInTutorialSession() then
        NetworkEndTutorialSession()
    end

    local isHopoutStyleMode = gamemodeModes.isHopoutStyleMode(data.mode)

    currentGame = {
        gameEndTime = (type(data.gameEndTime) == 'number' and type(data.gameEndServerNow) == 'number')
                and localEndTimeFromServer(data.gameEndTime, data.gameEndServerNow)
            or data.gameEndTime,
        phase = isExistingPlayer and 'starting' or 'in_game',
        mode = data.mode,
        metadata = isHopoutStyleMode and metadata.newClient(data.metadata) or {},
    }

    -- Server-scripted damage owns headshots in every mode; prevent instant native/scripted kills.
    playerState.criticalHits = false
    playerState.useNativeHeadDamage = true
    GlobalState.disableKillfeed = true

    perks:setReviveDisabled(true)
    admin:setNoClipDisabled(true)
    ui:setPauseMenuDisablePreview(true)
    ui:setPauseMenuDisableProfile(true)

    if isHopoutStyleMode then
        hopouts:SetupDamageModifiers(false)

        misc:setDamageTextVisible(true)
        misc:DisableBlindFiring(true)
        misc:SetCanCrouch(true)

        perks:setHealthDisabled(true)
        perks:setArmorDisabled(true)

        disableWeaponWheelThread()
    end

    previousCoords = nil

    if not isExistingPlayer then
        DoScreenFadeOut(0)
        ui:setGamemodePreviewVisible(false)
    end

    setCayoPericoEnabled(data.isCayoIsland == true)

    destroyCurrentCam()

    -- Release the preview's freeze before travel, which preserves its caller's state.
    currentPreviewInstanceId = nil
    currentPreviewMode = nil
    previewReturnsToSpawn = false
    FreezeEntityPosition(cache.ped, false)
    if data.spawnCoords and not core:TeleportToCoords(data.spawnCoords) then
        return
    end

    if isHopoutStyleMode and data.mode == 'car_fights_ffa' then
        carFights.start(data.vehicleNetId)
    end

    if isExistingPlayer and type(data.countdownRemainingMs) == 'number' then
        SetEntityInvincible(cache.ped, true)
        SetEntityVisible(cache.ped, false, false)

        local freezeForCountdown = data.freezeDuringCountdown ~= false
        if freezeForCountdown then
            FreezeEntityPosition(cache.ped, true)
        end

        currentGame.pendingRoundLiveRelease = {
            freezeDuringCountdown = freezeForCountdown,
        }

        DoScreenFadeIn(1000)

        toggleUisVisibility(true)
        SetEntityVisible(cache.ped, true, true)

        CreateThread(function()
            Wait(500)

            SetGameplayCamRelativePitch(0.0, 1.0)
            SetGameplayCamRelativeHeading(0.0)
        end)

        local countdownEndsAt = GetNetworkTime() + math.max(0, data.countdownRemainingMs)

        CreateThread(function()
            while currentGame and currentGame.phase == 'starting' and GetNetworkTime() < countdownEndsAt do
                local remainingMs = countdownEndsAt - GetNetworkTime()
                local sec = math.max(0, math.ceil(remainingMs / 1000))

                ui:setCountdownValue(sec)
                Wait(100)
            end

            if currentGame and currentGame.phase == 'starting' then
                ui:setCountdownValue(0)
            end
        end)

        CreateThread(function()
            while currentGame and currentGame.phase == 'starting' do
                DisableAllControlActions(0)
                DisablePlayerFiring(cache.playerId, true)

                if freezeForCountdown and not IsEntityPositionFrozen(cache.ped) then
                    FreezeEntityPosition(cache.ped, true)
                end

                if
                    currentGame.mode == 'car_fights_ffa'
                    and cache.vehicle
                    and not IsEntityPositionFrozen(cache.vehicle)
                then
                    FreezeEntityPosition(cache.vehicle, true)
                end

                Wait(0)
            end
        end)
    else
        SetEntityVisible(cache.ped, true, true)
        SetPlayerInvincible(cache.playerId, false)
        SetEntityInvincible(cache.ped, false)
        SetEntityCanBeDamaged(cache.ped, true)
        SetLocalPlayerAsGhost(false)
        NetworkSetFriendlyFireOption(true)
        SetCanAttackFriendly(cache.ped, true, false)
        DoScreenFadeIn(1000)
    end

    if not currentGame then
        return
    end

    if data.statsValue and data.statsMaxValue then
        ui:setFfaStatsValue(data.statsValue)
        ui:setFfaStatsMaxValue(data.statsMaxValue)
    end

    ui:setFfaStatsPlayers(data.top3 or {})

    CreateThread(function()
        while currentGame do
            if currentGame.gameEndTime then
                local remainingMs = currentGame.gameEndTime - GetNetworkTime()
                local remainingSec = math.max(0, math.floor(remainingMs / 1000))

                ui:setFfaStatsTime(remainingSec)
            end

            Wait(500)
        end
    end)

    setFfaLiveRoundUiVisible(true, isHopoutStyleMode)

    if not isExistingPlayer then
        toggleUisVisibility(true)
    end

    if isHopoutStyleMode then
        CreateThread(function()
            lib.waitFor(function()
                if not currentGame then
                    return true
                end

                local primaryName = getPrimaryWeaponName(currentGame.metadata)

                if not primaryName then
                    return false
                end

                return HasPedGotWeapon(cache.ped, joaat(primaryName), false)
            end, 'hopout style weapons', 5000)

            if currentGame and gamemodeModes.isHopoutStyleMode(currentGame.mode) then
                initHopoutStyleHotbar(currentGame)
            end
        end)
    end
end

AddEventHandler('uis:enterGamemode', function()
    if not currentPreviewInstanceId then
        return
    end

    local data, err = lib.callback.await('gamemodes:server:enterMode', false, currentPreviewInstanceId)

    if not data then
        lib.print.error(('Unable to enter gamemode: %s. Error: %s'):format(currentPreviewInstanceId, err))
        ui:notify({ type = 'error', text = err, duration = 5000 })

        return
    end

    enterGame(data)

    currentPreviewInstanceId = nil
    currentPreviewMode = nil
end)

AddEventHandler('uis:closeGamemodePreview', function()
    if not currentPreviewInstanceId then
        return
    end

    DoScreenFadeOut(500)
    Wait(500)

    destroyCurrentCam()

    ui:setGamemodePreviewVisible(false)

    setCayoPericoEnabled(false)

    currentPreviewInstanceId = nil
    currentPreviewMode = nil
    FreezeEntityPosition(cache.ped, false)
    if previewReturnsToSpawn then
        TriggerEvent('core:client:teleportToSpawn')
    elseif previousCoords then
        core:TeleportToCoords(previousCoords)
    end
    previousCoords = nil
    previewReturnsToSpawn = false

    SetEntityVisible(cache.ped, true, true)
    SetEntityInvincible(cache.ped, false)

    TriggerEvent('gamemodes:exitPreview')
    TriggerServerEvent('gamemodes:server:exitPreview')

    DoScreenFadeIn(500)

    toggleUisVisibility(true)
    toggleUisDisabled(false)

    currentPreviewInstanceId = nil
    currentPreviewMode = nil
end)

---@param maxArmor? integer
RegisterNetEvent('gamemodes:applyKillSiphon', function(maxArmor)
    if not currentGame or currentGame.phase ~= 'in_game' then
        return
    end

    maxArmor = maxArmor or 100

    local health = GetEntityHealth(cache.ped)
    local maxHealth = GetEntityMaxHealth(cache.ped)
    local armor = GetPedArmour(cache.ped)
    local siphon = 50

    local roomForHealth = maxHealth - health
    local toHealth = math.min(siphon, math.max(0, roomForHealth))
    local toArmor = siphon - toHealth

    if toHealth > 0 then
        SetEntityHealth(cache.ped, health + toHealth)
    end

    if toArmor > 0 then
        SetPedArmour(cache.ped, math.min(maxArmor, armor + toArmor))
    end

    if cache.weapon then
        SetAmmoInClip(cache.ped, cache.weapon, GetMaxAmmoInClip(cache.ped, cache.weapon, true))
    end
end)

---@param value string
---@param maxValue string
RegisterNetEvent('gamemodes:statsUpdated', function(value, maxValue)
    if not currentGame or currentGame.phase ~= 'in_game' then
        return
    end

    ui:setFfaStatsValue(value)
    ui:setFfaStatsMaxValue(maxValue)
end)

---@param top3 table
RegisterNetEvent('gamemodes:top3Updated', function(top3)
    if currentGame?.phase ~= 'in_game' then
        return
    end

    ui:setFfaStatsPlayers(top3)
end)

---@param winners table
RegisterNetEvent('gamemodes:matchEnded', function(winners)
    if not currentGame or currentGame.phase ~= 'in_game' then
        return
    end

    carFights.stop()

    currentGame = {
        phase = 'podium',
    }

    CreateThread(function()
        while currentGame and currentGame.phase ~= 'in_game' do
            DisableAllControlActions(0)
            Wait(0)
        end
    end)

    toggleUisVisibility(false)
    setFfaLiveRoundUiVisible(false)

    DoScreenFadeOut(1500)
    Wait(1500)

    setCayoPericoEnabled(false)

    if not currentGame then
        restoreAfterLeaveMidFlow()
        return
    end
    if currentGame.phase ~= 'podium' then
        return
    end

    if not NetworkIsInTutorialSession() then
        NetworkStartSoloTutorialSession()
    end

    while not NetworkIsInTutorialSession() do
        Wait(0)
        if not currentGame then
            restoreAfterLeaveMidFlow()
            return
        end
        if currentGame.phase ~= 'podium' then
            return
        end
    end

    if not currentGame then
        restoreAfterLeaveMidFlow()
        return
    end
    if currentGame.phase ~= 'podium' then
        return
    end

    SetEntityVisible(cache.ped, false, false)
    SetEntityInvincible(cache.ped, true)

    core:TeleportToCoords(
        vec4(
            config.winnersPodiumCam.x,
            config.winnersPodiumCam.y,
            config.winnersPodiumCam.z + 15.0,
            config.winnersPodiumCam.w
        ),
        false,
        { cameraOnly = true }
    )

    if not IsEntityPositionFrozen(cache.ped) then
        FreezeEntityPosition(cache.ped, true)
    end

    destroyCurrentCam()

    currentCam = CreateCamWithParams(
        'DEFAULT_SCRIPTED_CAMERA',
        config.winnersPodiumCam.x,
        config.winnersPodiumCam.y,
        config.winnersPodiumCam.z,
        0.0,
        0.0,
        config.winnersPodiumCam.w,
        70.0,
        true,
        0
    )

    RenderScriptCams(true, false, 0, true, false)

    SetFocusPosAndVel(
        config.winnersPodiumCam.x,
        config.winnersPodiumCam.y,
        config.winnersPodiumCam.z,
        0.0,
        0.0,
        0.0
    )

    local fallbackModel = 'mp_m_freemode_01'

    if winners.first then
        podiumPeds.first = createPodiumPed(
            winners.first.outfit?.model or fallbackModel,
            config.winnersPositions.first,
            winners.first.outfit,
            winners.first.emoteId,
            { dict = 'amb@world_human_cheering@male_a', name = 'base' }
        )
    end

    if winners.second then
        podiumPeds.second = createPodiumPed(
            winners.second.outfit?.model or fallbackModel,
            config.winnersPositions.second,
            winners.second.outfit,
            winners.second.emoteId,
            { dict = 'amb@world_human_strip_watch_stand@male_a@idle_a', name = 'idle_a' }
        )
    end

    if winners.third then
        podiumPeds.third = createPodiumPed(
            winners.third.outfit?.model or fallbackModel,
            config.winnersPositions.third,
            winners.third.outfit,
            winners.third.emoteId,
            { dict = 'anim@mp_player_intupperslow_clap', name = 'idle_a' }
        )
    end

    if not currentGame then
        restoreAfterLeaveMidFlow()
        return
    end
    if currentGame.phase ~= 'podium' then
        return
    end

    ui:setFfaWinnersData(winners)
    ui:setFfaWinnersVisible(true)

    DoScreenFadeIn(1500)
end)

---@param data { candidates: table[], endTime: number, endServerNow: number? }
RegisterNetEvent('gamemodes:voteStarted', function(data)
    if not currentGame or currentGame.phase ~= 'podium' then
        return
    end

    setCayoPericoEnabled(false)

    currentGame = {
        phase = 'voting',
        voteEndTime = localEndTimeFromServer(data.endTime, data.endServerNow),
    }

    DoScreenFadeOut(1500)
    Wait(1500)

    if not currentGame then
        restoreAfterLeaveMidFlow()
        return
    end
    if currentGame.phase ~= 'voting' then
        suppressGamemodeRoundUi()
        return
    end

    cleanupPodiumPeds()
    ui:setFfaWinnersVisible(false)

    Wait(1500)

    if not currentGame then
        restoreAfterLeaveMidFlow()
        return
    end
    if currentGame.phase ~= 'voting' then
        suppressGamemodeRoundUi()
        return
    end

    DoScreenFadeIn(1500)

    if not currentGame then
        restoreAfterLeaveMidFlow()
        return
    end
    if currentGame.phase ~= 'voting' then
        suppressGamemodeRoundUi()
        return
    end

    ui:setFfaMapSelectMaps(data.candidates)

    CreateThread(function()
        while currentGame and currentGame.voteEndTime do
            local remainingMs = currentGame.voteEndTime - GetNetworkTime()
            local remainingSec = math.max(0, math.floor(remainingMs / 1000))

            ui:setFfaMapSelectTime(remainingSec)

            if remainingSec <= 0 then
                break
            end

            Wait(500)
        end
    end)

    if not currentGame then
        restoreAfterLeaveMidFlow()
        return
    end
    if currentGame.phase ~= 'voting' then
        suppressGamemodeRoundUi()
        return
    end

    ui:setFfaMapSelectVisible(true)
end)

---@param voteData { map: string, votes: number }
RegisterNetEvent('gamemodes:voteUpdated', function(voteData)
    if not currentGame or currentGame.phase ~= 'voting' then
        return
    end

    ui:setFfaMapSelectVotes(voteData)
end)

RegisterNetEvent('gamemodes:voteEnded', function()
    if not currentGame or (currentGame.phase ~= 'voting' and currentGame.phase ~= 'podium') then
        return
    end

    currentGame = {
        phase = 'transition',
    }

    DoScreenFadeOut(2500)
    ui:setFfaMapSelectVisible(false)
    ui:setFfaWinnersVisible(false)
    cleanupPodiumPeds()
end)

---@param spawnCoords vector4
---@param countdownRemainingMs number
---@param mode? GameMode
---@param statsValue? string
---@param statsMaxValue? string
---@param isCayoIsland? boolean
---@param clientMetadata? table
---@param vehicleNetId? integer
RegisterNetEvent(
    'gamemodes:roundStarting',
    function(
        spawnCoords,
        countdownRemainingMs,
        mode,
        statsValue,
        statsMaxValue,
        isCayoIsland,
        clientMetadata,
        vehicleNetId
    )
        if currentGame then
            local phase = currentGame.phase

            if phase == 'podium' or phase == 'starting' then
                return
            end

            if phase ~= 'transition' and phase ~= 'voting' and phase ~= 'in_game' then
                return
            end
        end

        enterGame({
            spawnCoords = spawnCoords,
            countdownRemainingMs = countdownRemainingMs,
            mode = mode,
            statsValue = statsValue,
            statsMaxValue = statsMaxValue,
            isCayoIsland = isCayoIsland,
            metadata = clientMetadata,
            freezeDuringCountdown = true,
            vehicleNetId = vehicleNetId,
        }, true)
    end
)

---@param gameEndTime number
---@param serverTimeAtSend number?
RegisterNetEvent('gamemodes:roundLive', function(gameEndTime, serverTimeAtSend)
    if not currentGame then
        return
    end

    if currentGame.phase == 'in_game' then
        currentGame.gameEndTime = localEndTimeFromServer(gameEndTime, serverTimeAtSend)
        return
    end

    if currentGame.phase ~= 'starting' then
        return
    end

    local pending = currentGame.pendingRoundLiveRelease
    if pending and pending.freezeDuringCountdown then
        FreezeEntityPosition(cache.ped, false)

        if currentGame.mode == 'car_fights_ffa' and cache.vehicle then
            FreezeEntityPosition(cache.vehicle, false)
        end
    end

    currentGame.pendingRoundLiveRelease = nil
    SetPlayerInvincible(cache.playerId, false)
    SetEntityInvincible(cache.ped, false)
    SetEntityCanBeDamaged(cache.ped, true)
    SetLocalPlayerAsGhost(false)
    ui:setCountdownValue(0)

    currentGame.phase = 'in_game'
    currentGame.gameEndTime = localEndTimeFromServer(gameEndTime, serverTimeAtSend)

    if gamemodeModes.isHopoutStyleMode(currentGame.mode) then
        initHopoutStyleHotbar(currentGame)
    end
end)

RegisterNetEvent('core:client:revive', function()
    if not playerState.isDead then
        return
    end

    if
        not currentGame
        or currentGame.phase ~= 'in_game'
        or not gamemodeModes.isHopoutStyleMode(currentGame.mode)
    then
        return
    end

    if ui:progressActive() then
        ui:cancelProgress()
    end

    local game = currentGame
    local meta = game.metadata
    resetHopoutStyleConsumables(meta)

    CreateThread(function()
        Wait(0)

        if currentGame ~= game or game.phase ~= 'in_game' then
            return
        end

        refillPrimaryClip(meta)
        updateHopoutStyleHotbar(game, meta)
    end)
end)

---@param returnToSpawn? boolean
RegisterNetEvent('gamemodes:cleanup', function(returnToSpawn)
    if not currentGame then
        return
    end

    suppressGamemodeRoundUi()

    if ui:progressActive() then
        ui:cancelProgress()
    end

    ui:setPauseMenuDisablePreview(false)
    ui:setPauseMenuDisableProfile(false)

    local meta = currentGame.metadata
    local mode = currentGame.mode

    if meta?.hasSprintModifier then
        SetRunSprintMultiplierForPlayer(cache.playerId, 1.0)
    end

    if meta?.previousVehicleViewMode and mode ~= 'car_fights_ffa' then
        SetFollowVehicleCamViewMode(meta.previousVehicleViewMode)
    end

    hopouts:SetupDamageModifiers(true)

    carFights.stop()

    previousCoords = nil
    currentGame = nil

    playerState.criticalHits = true
    playerState.useNativeHeadDamage = false
    GlobalState.disableKillfeed = false

    misc:setDamageTextVisible(false)
    misc:DisableBlindFiring(false)
    misc:SetCanCrouch(false)
    misc:ToggleRecoil(true)

    setCayoPericoEnabled(false)

    FreezeEntityPosition(cache.ped, false)
    if returnToSpawn then
        TriggerEvent('core:client:teleportToSpawn', true)
    end

    if NetworkIsInTutorialSession() then
        NetworkEndTutorialSession()
    end

    destroyCurrentCam()
    cleanupPodiumPeds()

    SetEntityHealth(cache.ped, GetEntityMaxHealth(cache.ped))
    SetPedArmour(cache.ped, 0)

    SetEntityInvincible(cache.ped, false)
    SetEntityVisible(cache.ped, true, true)

    core:reviveSelf(nil, false)

    perks:setHealthDisabled(false)
    perks:setArmorDisabled(false)
    perks:setReviveDisabled(false)

    admin:setNoClipDisabled(false)

    toggleUisVisibility(true)
    toggleUisDisabled(false)
end)

---@param resource string
AddEventHandler('onResourceStop', function(resource)
    if resource ~= cache.resource then
        return
    end

    TriggerEvent('gamemodes:cleanup', true)
end)

---@param game ClientGamemodeState
---@return boolean
local function isGameStillValid(game)
    return currentGame == game and game.phase == 'in_game'
end

---@param game ClientGamemodeState
local function isLocalPlayerBusy(game)
    return game.metadata.lastUsedBlunt ~= 0 or game.metadata.lastUsedArmor ~= 0
end

---@param game ClientGamemodeState
local function useBlunt(game)
    if isLocalPlayerBusy(game) then
        return
    end

    local meta = game.metadata
    local currentArmor = GetPedArmour(cache.ped)

    if
        currentArmor >= 100
        or meta.lastUsedBlunt ~= 0
        or meta.numJointsUsed >= hopoutsClientConfig.numJoints
    then
        return
    end

    if IsPedRagdoll(cache.ped) then
        return
    end

    meta.lastUsedBlunt = GetGameTimer()

    local finished = ui:progressBar({
        duration = hopoutsClientConfig.bluntTimeMsec,
        label = 'Smoking',
        useWhileDead = false,
        canCancel = true,
        allowFalling = true,
        disable = {
            combat = true,
        },
        anim = {
            dict = 'amb@world_human_smoking@male@male_a@enter',
            clip = 'enter',
            flag = 51,
        },
        prop = {
            model = `p_cs_joint_01`,
            bone = 47419,
            pos = vec3(0.015, -0.009, 0.003),
            rot = vec3(55.0, 0.0, 110.0),
        },
    })

    if not isGameStillValid(game) then
        return
    end

    if not finished then
        meta.lastUsedBlunt = 0
        return
    end

    SetPedArmour(cache.ped, math.min(GetPedArmour(cache.ped) + 25, 100))
    meta.lastUsedBlunt = 0
    meta.numJointsUsed += 1
    updateHopoutStyleHotbar(game, meta)
end

---@param game ClientGamemodeState
local function useMedKit(game)
    if isLocalPlayerBusy(game) then
        return
    end

    local meta = game.metadata
    local currentHealth = GetEntityHealth(cache.ped)
    if
        currentHealth >= 200
        or meta.healthToGive > 0
        or meta.numMedKitsUsed >= hopoutsClientConfig.numMedKitItems
    then
        return
    end

    lib.requestAnimDict('mp_suicide')
    TaskPlayAnim(cache.ped, 'mp_suicide', 'pill', 2.0, 2.0, 3200, 51, 0, false, false, false)
    RemoveAnimDict('mp_suicide')

    meta.lastGaveHealth = 0
    meta.healthToGive = hopoutsClientConfig.healthPerMedkit
    meta.numMedKitsUsed += 1
    updateHopoutStyleHotbar(game, meta)
end

---@param game ClientGamemodeState
local function useArmor(game)
    if isLocalPlayerBusy(game) then
        return
    end

    local meta = game.metadata
    local currentArmor = GetPedArmour(cache.ped)

    if not meta.numArmorsUsed then
        meta.numArmorsUsed = 0
    end

    if
        currentArmor >= 100
        or meta.lastUsedArmor ~= 0
        or meta.numArmorsUsed >= hopoutsClientConfig.numArmorItems
    then
        return
    end

    if IsPedRagdoll(cache.ped) then
        return
    end

    meta.lastUsedArmor = GetGameTimer()

    local finished = ui:progressBar({
        duration = hopoutsClientConfig.armorTimeMsec,
        label = 'Applying Armor',
        useWhileDead = false,
        canCancel = true,
        allowFalling = true,
        disable = {
            combat = true,
        },
        anim = {
            dict = 'missmic4',
            clip = 'michael_tux_fidget',
            flag = 51,
        },
    })

    if not isGameStillValid(game) then
        return
    end

    if not finished then
        meta.lastUsedArmor = 0
        return
    end

    SetPedArmour(cache.ped, 100)
    meta.lastUsedArmor = 0
    meta.numArmorsUsed += 1
    updateHopoutStyleHotbar(game, meta)
end

---@param itemName string
AddEventHandler('hopouts:itemBindPressed', function(itemName)
    if not currentGame or not gamemodeModes.isHopoutStyleMode(currentGame.mode) then
        return
    end

    if playerState.isDead then
        return
    end

    local meta = currentGame.metadata

    -- Pistol modes: both the rifle (1) and pistol (2) binds equip the primary weapon.
    if itemName == 'rifle' or (itemName == 'pistol' and getPrimaryHotbarIcon(currentGame) == 'pistol') then
        local primaryName = getPrimaryWeaponName(meta)
        if primaryName then
            local allowVehicle = currentGame.mode == 'car_fights_ffa'
            tryEquipWeapon(primaryName, meta, true, allowVehicle, getPrimaryClipAmmo(meta))
        end
    elseif itemName == 'melee' then
        tryEquipWeapon(meta.meleeName, meta, true, false)
    elseif itemName == 'blunt' then
        useBlunt(currentGame)
    elseif itemName == 'armor' then
        useArmor(currentGame)
    elseif itemName == 'medkit' then
        useMedKit(currentGame)
    end

    updateHopoutStyleHotbar(currentGame, meta)
end)

---@param amount integer
RegisterNetEvent('gamemodes:applyArmor', function(amount)
    if not currentGame or type(amount) ~= 'number' then
        return
    end

    SetPedArmour(cache.ped, amount)
end)
