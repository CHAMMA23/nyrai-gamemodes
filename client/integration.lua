local carFights = require 'client.car_fights'
RegisterNetEvent('gamemodes:applyDamage', function(damage, headshot)
    if
        LocalPlayer.state.activityOwner ~= 'gamemodes'
        or LocalPlayer.state.isDead
        or type(damage) ~= 'number'
    then
        return
    end
    -- The server cancels native damage and authorizes this hit. Apply it once,
    -- including armour, without multiplying it by the almost-zero native tune.
    local amount = math.floor(math.clamp(damage, 0, 200))
    local armour = GetPedArmour(cache.ped)
    local absorbed = math.min(armour, amount)
    SetPedArmour(cache.ped, armour - absorbed)
    local health = GetEntityHealth(cache.ped) - (amount - absorbed)
    SetEntityHealth(cache.ped, health <= 100 and 0 or health)
    exports.ui:playAudio(headshot and 'headshot' or 'hitmarker', headshot and 0.4 or 0.5, false)
end)
RegisterNetEvent('gamemodes:privateStarting', function()
    exports.ui:closeMenu()
    DoScreenFadeOut(250)
end)
RegisterNetEvent('gamemodes:respawnVehicle', function(id)
    carFights.stop()
    carFights.start(id)
end)
-- Server-initiated entry (ranked lobby FFA queue).
RegisterNetEvent('gamemodes:client:enterMode', function(mode)
    if type(mode) ~= 'string' then return end
    exports.gamemodes:enterMode(mode, { returnToSpawn = true })
end)
