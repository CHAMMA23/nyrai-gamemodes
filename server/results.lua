-- NYRA-I Gamemodes results & rewards
local config = require 'config.server'

function Gamemodes.RecordMatchResult(mode, winnerSrc)
    if winnerSrc and winnerSrc > 0 and GetPlayerPing(winnerSrc) > 0 then
        exports.core:AddCoins(winnerSrc, config.winCoins or 50, ('%s Victory'):format(mode))
    end
end
