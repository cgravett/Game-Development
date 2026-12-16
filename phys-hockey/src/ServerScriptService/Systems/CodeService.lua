--!strict
-- Build 46: redeem codes (Settings -> CODES). Vault: "Codes Redemption System End to End".
--
-- The code list lives here, server-only, so nobody can read unreleased codes from the client.
-- Input is normalised (spaces and case don't matter), each player gets one try every 2 s, and 5
-- wrong codes in a row lock the box for a minute so it can't be used to guess codes. Unknown,
-- expired and not-yet-live codes all get the same message. The reward and the "used" mark are
-- saved together (PlayerData.redeemCode), so a code pays exactly once per player.

local PlayerData = require(script.Parent.Parent.Data.PlayerData)

local CodeService = {}

type Code = {
	coins: number,
	premium: string?, -- a season id: that season's premium pass, free
	startsAt: number?, -- UTC seconds; nil = live now
	endsAt: number?, -- UTC seconds; nil = no end
	message: string,
}

-- The live codes are kept out of this public copy of the source.
local CODES: { [string]: Code } = {}

-- Build 52: a code that exists only in Studio (never on live servers), worth 1 coin, so the
-- REDEEM tab's valid / already-used answers can be tested without spending a real code.
if game:GetService("RunService"):IsStudio() then
	CODES.STUDIOTEST = { coins = 1, message = "Studio test code accepted: +1 coin." }
end

local TRY_GAP = 2 -- seconds between tries
local MAX_WRONG = 5 -- wrong codes in a row before the lock
local LOCK = 60 -- seconds locked

local state: { [Player]: { last: number, wrong: number, lockedUntil: number } } = {}

local INVALID = "That code isn't valid."

-- Upper case, letters and digits only, at most 24 characters (nil for anything else).
function CodeService.normalise(raw: any): string?
	if type(raw) ~= "string" or #raw > 64 then
		return nil
	end
	local s = string.upper((string.gsub(raw, "[%s%-_]", "")))
	if s == "" or #s > 24 or string.find(s, "[^A-Z0-9]") then
		return nil
	end
	return s
end

-- Returns ok and the message to show the player.
function CodeService.redeem(player: Player, raw: any): (boolean, string)
	local now = os.clock()
	local st = state[player]
	if not st then
		st = { last = -math.huge, wrong = 0, lockedUntil = 0 }
		state[player] = st
	end
	if now < st.lockedUntil then
		return false, "Too many tries. Wait a minute and try again."
	end
	if now - st.last < TRY_GAP then
		return false, "Slow down a little and try again."
	end
	st.last = now
	local code = CodeService.normalise(raw)
	local entry = code and CODES[code]
	local t = os.time()
	if not code or not entry or (entry.startsAt and t < entry.startsAt) or (entry.endsAt and t >= entry.endsAt) then
		st.wrong += 1
		if st.wrong >= MAX_WRONG then
			st.wrong = 0
			st.lockedUntil = now + LOCK
		end
		return false, INVALID
	end
	st.wrong = 0
	local result = PlayerData.redeemCode(player, code :: string, entry.coins, entry.premium)
	if result == "used" then
		return false, "You've already used that code."
	elseif result ~= "ok" then
		return false, "Your data is still loading. Try again in a moment."
	end
	print(`[Codes] {player.UserId} redeemed {code}`)
	return true, entry.message
end

function CodeService.forget(player: Player)
	state[player] = nil
end

return CodeService
