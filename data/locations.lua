local maps = require '@hopouts.config.shared'
local result = {}
local citySpawns = require 'data.city-spawns'
local names = {
    'Little Seoul',
    'Morningwood',
    'Mirror Park',
    'Sandy Shores',
    'Southside',
    'Paleto Bay',
    'La Puerta',
    'Barrios',
}
for name in pairs(require '@core.data.custom-arenas') do
    names[#names + 1] = name
end
for _, name in ipairs(names) do
    local map = maps.maps[name]
    local spawns = citySpawns[name] or {}
    for _, team in ipairs(citySpawns[name] and {} or map.teamSpawns) do
        for _, coords in ipairs(team.players) do
            spawns[#spawns + 1] = coords
        end
    end
    -- A preview is a separate elevated camera, not a player's ground-level spawn.
    local x, y, z = 0, 0, 0
    for _, point in ipairs(spawns) do x, y, z = x + point.x, y + point.y, z + point.z end
    local preview = vec4(x / #spawns, y / #spawns - 40.0, z / #spawns + 45.0, 0.0)
    result[name] =
        { label = map.label or name, name = name, image = map.image, coords = preview, spawns = spawns }
end
return result
