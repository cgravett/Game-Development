--!strict
-- Build 53: joining a match already under way, and late-join loss protection. Pure rules: the
-- server (Main) calls them with its own authoritative match state, at the moment it commits a
-- seat, and keeps the record it returns. Nothing here trusts or reads a client.
--
-- Admission (a new participant taking a seat in the running match):
--   * before the opening face-off (Waiting, Countdown): yes, a normal whole match;
--   * in regulation (Faceoff, Live, GoalFrozen) with at least CUTOFF seconds left on the real
--     clock (exactly 0:30 is in): yes;
--   * under CUTOFF, in overtime, at the horn (Buzzer) or after it (Final, Cleanup): no. The
--     player waits for the next match instead (Main's waiting line).
-- Protection: admitted with strictly less than PROTECT seconds left (2:29.9 yes, 2:30 exactly
-- no), a loss doesn't count for that player. It is fixed at their first admission to the match:
-- the clock passing 2:30 later, overtime, or leaving and coming back never changes it.

local Config = require(script.Parent:WaitForChild("GameConfig"))

local LateJoin = {}

-- The numbers live in GameConfig.Match (LateJoin*Seconds).
LateJoin.CUTOFF = Config.Match.LateJoinCutoffSeconds -- regulation seconds left: fewer and nobody new joins
LateJoin.PROTECT = Config.Match.LateJoinProtectSeconds -- admitted with fewer left, a loss doesn't count
LateJoin.GRACE = Config.Match.LateJoinGraceSeconds -- seconds of play: a join this early is the whole match

export type Record = {
	protected: boolean, -- a loss in this match doesn't count for this player
	whole: boolean, -- here from (about) the start: team badges (shutout, comeback) can count
	full: boolean, -- joined before halfway: the match counts toward their level
	clock: number, -- regulation seconds left when they were admitted (for logs and tests)
	charged: boolean, -- a forfeit already recorded this match's result for them
}

export type Decision = { admit: boolean, reason: string?, record: Record? }

-- A record for someone on the ice when a match starts.
function LateJoin.fresh(length: number): Record
	return { protected = false, whole = true, full = true, clock = length, charged = false }
end

-- May a new participant take a seat now? `clock` is the server's regulation clock (seconds
-- left, unrounded); `length` the regulation length. Returns the record to keep if admitted.
function LateJoin.decide(phase: string, inOvertime: boolean, clock: number, length: number): Decision
	if phase == "Waiting" or phase == "Countdown" then
		return { admit = true, record = LateJoin.fresh(length) }
	end
	if phase == "Buzzer" or phase == "Final" or phase == "Cleanup" then
		return { admit = false, reason = "ended" }
	end
	if inOvertime or phase == "Overtime" then
		return { admit = false, reason = "overtime" }
	end
	if phase ~= "Faceoff" and phase ~= "Live" and phase ~= "GoalFrozen" then
		return { admit = false, reason = "ended" }
	end
	-- Written so a NaN clock is refused, never admitted.
	if not (clock >= LateJoin.CUTOFF) then
		return { admit = false, reason = "tooLate" }
	end
	local played = length - clock
	return {
		admit = true,
		record = {
			protected = clock < LateJoin.PROTECT,
			whole = played <= LateJoin.GRACE,
			full = played <= length / 2,
			clock = clock,
			charged = false,
		},
	}
end

export type Outcome = {
	counted: boolean, -- false: the result was already recorded (a forfeit), record no win or loss
	won: boolean,
	lost: boolean, -- the team lost (the team's real result, for the results screen)
	lossCounts: boolean, -- the loss is recorded for this player (stats, ELO)
	lossForgiven: boolean, -- a protected late joiner's loss, not recorded
}

-- What a finished match records for one player on the ice at the end. `rec` is nil for anyone
-- who has no record (treated as there from the start).
function LateJoin.outcome(rec: Record?, won: boolean, lost: boolean): Outcome
	if rec and rec.charged then
		return { counted = false, won = false, lost = lost, lossCounts = false, lossForgiven = false }
	end
	local protected = rec ~= nil and rec.protected
	return {
		counted = true,
		won = won,
		lost = lost,
		lossCounts = lost and not protected,
		lossForgiven = lost and protected,
	}
end

return LateJoin
