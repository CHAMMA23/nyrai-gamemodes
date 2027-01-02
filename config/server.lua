return {
    durationMsec = 300000,
    countdownMsec = 5000,
    podiumMsec = 10000,
    voteMsec = 15000,
    respawnMsec = 2500,
    maxPlayers = 64,
    maxParticipants = 256,
    maxInstancesPerMode = 20,
    reconnectGraceMsec = 90000,
    -- Pistol/rifle: body 25-45, head 45-50. interval = minimum ms between counted hits (anti-spam).
    damage = {
        pistol_ffa = { body = 28, head = 45, interval = 85 }, -- AP pistol fires fast
        rifle_ffa = { body = 30, head = 45, interval = 110 },
        wingman_ffa = { body = 35, head = 50, interval = 300 },
        mosin_ffa = { body = 100, head = 200, interval = 900 },
        car_fights_ffa = { body = 35, head = 50, interval = 300 },
    },
    -- Modes without a damage entry (gun game): pistols and rifles use these; other weapons stay native.
    damageByType = {
        pistol = { body = 35, head = 50, interval = 85 },
        rifle = { body = 30, head = 45, interval = 110 },
    },
    killsToWin = 30,
    modes = {
        pistol_ffa = 'WEAPON_NVMAPPISTOL',
        rifle_ffa = 'WEAPON_NVMCARBINERIFLE',
        wingman_ffa = 'WEAPON_NVMCOMBATPISTOL',
        mosin_ffa = 'WEAPON_MOSIN',
        car_fights_ffa = 'WEAPON_NVMCOMBATPISTOL',
        gungame = 'WEAPON_PISTOL',
    },
    ladder = {
        'WEAPON_PISTOL',
        'WEAPON_COMBATPISTOL',
        'WEAPON_APPISTOL',
        'WEAPON_SMG',
        'WEAPON_CARBINERIFLE',
        'WEAPON_PUMPSHOTGUN',
        'WEAPON_SNIPERRIFLE',
        'WEAPON_KNIFE',
    },
}
