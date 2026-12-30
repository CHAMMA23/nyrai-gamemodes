fx_version 'cerulean'
game 'gta5'

name 'gamemodes'
description 'NYRA-I gamemodes'
version '1.0.0'

dependencies {
    'ox_lib',
    'core',
}

shared_scripts {
    '@ox_lib/init.lua',
}

server_scripts {
    '@oxmysql/lib/MySQL.lua',
    'server/main.lua',
    'server/results.lua',
}

client_scripts {
    '@core/client/init.lua',
    'client/car_fights.lua',
    'client/main.lua',
    'client/integration.lua',
}

files {
    'config/**/*.lua',
    'data/**/*.lua',
    'shared/*.lua',
}

lua54 'yes'
use_experimental_fxv2_oal 'yes'
