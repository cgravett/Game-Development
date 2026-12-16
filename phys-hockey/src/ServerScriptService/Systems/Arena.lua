-- Build 58: one match ("arena") of the several a server runs at once. This is the Build 57 match
-- code from Main.server, moved here unchanged in its rules and made one copy per arena: its own
-- world, seats (TeamService.new), phases (MatchService.new), stats, waiting line and results.
-- Arena 1 is the pond arena: always a casual pond 3v3 on the shared pond's big rink, its bot
-- match always running so the pond sees it through the boards, and everyone not in another arena
-- (the menu, the pond) gets its state. Arenas 2.. are ranked, opened as players need them and
-- closed when empty. Rinks are built on each client, so every arena uses the same coordinates.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("GameConfig"))
local Sim = require(Shared:WaitForChild("Sim"))
local Protocol = require(Shared:WaitForChild("Protocol"))
local SeasonPass = require(Shared:WaitForChild("SeasonPass"))
local LateJoin = require(Shared:WaitForChild("LateJoin"))

local Systems = script.Parent
local TeamService = require(Systems:WaitForChild("TeamService"))
local MatchService = require(Systems:WaitForChild("MatchService"))
local BadgeService = require(Systems:WaitForChild("BadgeService"))
local Analytics = require(Systems:WaitForChild("Analytics"))
local PlayerData = require(script.Parent.Parent:WaitForChild("Data"):WaitForChild("PlayerData"))

local World = Sim.World
local SEC = Config.Security
local TICK = Config.Tick
local SNAPSHOT_EVERY = math.max(1, math.round(1 / (TICK * Config.SnapshotRate)))
local MAX_CUES_PER_TICK = 4
local CLOCK_REPUBLISH_SECONDS = 5
local MAP_ROTATION = { "Arena", "Night", "Timberline" } -- the pond rink only hosts the pond arena

local Arena = {}

type SlotStats = { goals: number, assists: number, shots: number, saves: number, points: number }

-- deps: remotes (State, Snapshot, Goal, Cue, Notice, Reward, Idle), nets and helloed (Main's,
-- shared), audience(arena) -> { Player } (who receives this arena's state and snapshots),
-- onLobby(player) (the player went back to the menu from this arena: idled out).
function Arena.new(id: number, kind: string, deps: any, startTick: number)
	local A: any = { id = id, kind = kind }
	local KIND = kind
	local R = deps.remotes
	local StateRemote, SnapshotRemote, GoalRemote, CueRemote = R.State, R.Snapshot, R.Goal, R.Cue
	local NoticeRemote, RewardRemote, IdleRemote = R.Notice, R.Reward, R.Idle
	local nets = deps.nets
	local helloed = deps.helloed

	local world = World.new()
	world.tick = startTick -- every arena steps in lockstep, so a client's snapshot ticks stay in order
	A.world = world
	local seats = TeamService.new()
	local match = MatchService.new()
	A.team, A.match = seats, match

	local againVotes: { [Player]: boolean } = {}
	local participation: { [number]: LateJoin.Record } = {}
	local waiting: { Player } = {}
	local skipVotes: { [Player]: boolean } = {}
	local skipDone = false
	local function skipNeeded(): number
		return math.max(1, math.ceil(seats.humansOnIce() * 2 / 3))
	end
	local stats: { SlotStats } = {}
	local snapshotBuffer = buffer.create(Protocol.SNAPSHOT_BYTES)
	local lastPublishedPhaseId = 0
	local mapIndex = (id - 2) % #MAP_ROTATION + 1 -- ranked arenas start on different rinks
	local rotateMap = false
	local currentMap = if KIND == "Pond" then "Pond" else MAP_ROTATION[mapIndex]
	local SAVE_RANGE = 26
	local pendingSave: { team: number, shooter: number, expires: number }? = nil
	local lastTouch: number? = nil
	local lastLaunch: { slot: number, pos: Vector3, vel: Vector3, at: number }? = nil
	local matchGoals: { { team: number, player: Player?, deflected: boolean, late: boolean, ot: boolean, own: boolean } } = {}
	local SECRET_SHOT_SECONDS = 3
	local sinceClockPublish = 0
	local stateTime = 0

	local function resetStats()
		table.clear(participation)
		table.clear(matchGoals)
		for slot = 1, Protocol.SLOTS do
			stats[slot] = { goals = 0, assists = 0, shots = 0, saves = 0, points = 0 }
		end
		pendingSave = nil
	end
	local function refreshPoints(slot: number)
		local s = stats[slot]
		s.points = s.goals * 100 + s.assists * 50 + s.shots * 10 + s.saves * 25
	end
	resetStats()

	local function broadcast(remote: any, ...)
		for _, player in deps.audience(A) do
			remote:FireClient(player, ...)
		end
	end

	local function queuePayload(): { { any } }
		local q = {}
		for _, p in waiting do
			table.insert(q, { p.UserId, KIND })
		end
		return q
	end

	function A.statePayload(): any
		local m = match.get()
		return {
			phase = m.phase,
			phaseId = m.phaseId,
			revision = m.revision,
			matchId = m.matchId,
			endsAt = m.phaseEndsAt,
			clock = m.clock,
			scores = m.scores,
			overtime = m.inOvertime,
			winner = m.winner,
			roster = seats.roster(),
			stats = stats,
			map = currentMap,
			kind = KIND,
			queue = queuePayload(),
			arena = id, -- Build 58
		}
	end

	local function publish()
		local phaseId = match.phaseId()
		if phaseId ~= lastPublishedPhaseId then
			lastPublishedPhaseId = phaseId
			for slot = 1, Protocol.SLOTS do
				local p = seats.playerIn(slot)
				local net = p and nets[p]
				if net then
					table.clear(net.queue)
					net.repeated = 0
				end
			end
		end
		broadcast(StateRemote, A.statePayload())
	end
	A.publish = publish

	-- Build 36: a player leaving a match under way (quitting, LEAVE, the pond, idling out) takes a
	-- loss: a game played and lost and the ELO a loss costs. Not before the opening face-off or once
	-- the final buzzer has gone, and not for a late joiner (they were promised a loss won't count).
	-- Safe to call twice: it only acts while they still hold a seat, and the callers free it.
	-- Build 41: either way they keep the pass XP their score had earned (a late joiner keeps the XP
	-- and still takes no loss).
	local forfeited: { [Player]: number } = {}
	local function forfeit(player: Player)
		local slot = seats.slotOf(player)
		if not slot then
			return
		end
		local m = match.get()
		if m.phase == "Waiting" or m.phase == "Countdown" or m.phase == "Final" or m.phase == "Cleanup" then
			return
		end
		if forfeited[player] == match.phaseId() then
			return
		end
		forfeited[player] = match.phaseId()
		-- Build 53: a protected late joiner was promised a loss won't count, so leaving costs them none
		-- either (the Build 36 rule, now tied to protection). Anyone else takes the loss once: the
		-- record keeps it, so coming back into this match can't count it again (LateJoin.outcome).
		local rec = participation[player.UserId]
		if not rec then
			rec = LateJoin.fresh(Config.Match.LengthSeconds)
			participation[player.UserId] = rec
		end
		local late = rec.protected or rec.charged
		local points = if stats[slot] then stats[slot].points else 0
		-- Build 56: leaving a pond game still counts as a lost game in the stats, never in ELO.
		local ranked = KIND == "Ranked"
		local before, after, xp, recorded = PlayerData.recordForfeit(player, points, not late, ranked)
		-- Build 53 review: only a loss that was actually saved settles this match for them (a profile
		-- still loading saves nothing, so their result would otherwise be lost twice over).
		if recorded then
			rec.charged = true
		end
		if player.Parent and recorded then
			local kept = if xp > 0 then `, +{xp} PASS XP KEPT` else ""
			local cost = if ranked then `{after - before} ELO` else "POND GAME: NO ELO"
			NoticeRemote:FireClient(player, `LEFT MID-MATCH: COUNTED AS A LOSS ({cost}{kept})`, false, "corner")
		elseif player.Parent and xp > 0 then
			NoticeRemote:FireClient(player, `LEFT MID-MATCH: +{xp} PASS XP KEPT`, false, "corner")
		end
	end
	A.forfeit = forfeit

	-- Build 53: taking a seat. The rules (LateJoin) are checked against the server's own match state
	-- at the moment the seat is committed, and the check and the seat are one synchronous step (no
	-- yield between), so two arrivals can never take the same seat or overfill a team. `starting`:
	-- the match is about to (re)start, so this is a normal whole-match place. Returns the slot, or
	-- nil and why not ("tooLate", "overtime", "ended", "full").
	local function admit(player: Player, starting: boolean): (number?, string?)
		local existing = seats.slotOf(player)
		if existing then
			return existing, nil
		end
		-- Build 53 review: the same account on a second device waits until the first one has gone
		-- (one account, one seat; their record is shared).
		for slot = 1, Protocol.SLOTS do
			local other = seats.playerIn(slot)
			if other and other ~= player and other.UserId == player.UserId then
				return nil, "elsewhere"
			end
		end
		local m = match.get()
		local length = Config.Match.LengthSeconds
		local decision = if starting then { admit = true, record = LateJoin.fresh(length), reason = nil }
			else LateJoin.decide(m.phase, m.inOvertime, m.clock, length)
		if not decision.admit then
			return nil, decision.reason
		end
		local slot = seats.assign(player)
		if not slot then
			return nil, "full"
		end
		-- Build 52 review: the seat's numbers so far were its bot's (or the last player's).
		stats[slot] = { goals = 0, assists = 0, shots = 0, saves = 0, points = 0 }
		-- The first admission to this match decides; a rejoin keeps that record.
		local rec = participation[player.UserId]
		if not rec then
			rec = decision.record :: LateJoin.Record
			participation[player.UserId] = rec
		end
		if rec.protected and not rec.charged then
			NoticeRemote:FireClient(player, "LATE JOIN: A LOSS WON'T COUNT", true, "corner")
		end
		return slot, nil
	end

	local WAIT_TEXT: { [string]: string } = {
		tooLate = `UNDER {Config.Match.LateJoinCutoffSeconds} SECONDS LEFT: YOU'RE IN THE NEXT MATCH`,
		overtime = "OVERTIME: YOU'RE IN THE NEXT MATCH",
		ended = "THIS MATCH IS OVER: YOU'RE IN THE NEXT ONE",
		full = "THE ICE IS FULL: YOU'RE NEXT IN LINE",
		elsewhere = "YOU'RE ALREADY ON THE ICE ON ANOTHER DEVICE",
	}

	local function stopWaiting(player: Player)
		local i = table.find(waiting, player)
		if i then
			table.remove(waiting, i)
		end
	end

	local function admitWaiting(starting: boolean)
		if not starting and #waiting > 0 and seats.humansOnIce() == 0 then
			local phase = match.get().phase
			if phase ~= "Final" and phase ~= "Cleanup" then
				match.restart()
				return
			end
		end
		local any = false
		local i = 1
		while i <= #waiting do
			local player = waiting[i]
			if not player.Parent then
				table.remove(waiting, i)
			else
				local slot, why = admit(player, starting)
				if not slot then
					if why ~= "elsewhere" then
						break
					end
					i += 1
					continue
				end
				table.remove(waiting, i)
				any = true
				local net = nets[player]
				if net then
					net.queued, net.playedTicks = true, 0
				end
				Analytics.matchJoined(player)
				NoticeRemote:FireClient(player, "A SPOT OPENED: YOU'RE IN!", true, "corner")
			end
		end
		if any and not starting then
			publish()
		end
	end

	local finalizedMatch = 0

	seats.init(world)
	match.init(world, publish, {
		humanCount = function(): number
			-- The pond arena's bot match runs whenever anyone is on the server (the pond sees it);
			-- a ranked arena only for the people in it.
			if KIND == "Pond" then
				return #Players:GetPlayers()
			end
			local n = seats.humansOnIce()
			for _, p in waiting do
				if p.Parent then
					n += 1
				end
			end
			return n
		end,
		onMatchReset = function()
			resetStats()
			seats.shuffleBots() -- Build 58 review
			for slot = 1, Protocol.SLOTS do
				local p = seats.playerIn(slot)
				if p then
					participation[p.UserId] = LateJoin.fresh(Config.Match.LengthSeconds)
				end
			end
			admitWaiting(true)
			if KIND == "Pond" then
				rotateMap = false
				currentMap = "Pond"
			else
				if rotateMap then
					rotateMap = false
					mapIndex = mapIndex % #MAP_ROTATION + 1
				end
				currentMap = MAP_ROTATION[mapIndex]
			end
		end,
		readyForNext = function(waited: number): boolean
			if seats.humansOnIce() == 0 then
				return waited >= Config.Match.FinalSeconds
			end
			for slot = 1, Protocol.SLOTS do
				local player = seats.playerIn(slot)
				if player and not againVotes[player] then
					return false
				end
			end
			return true
		end,
		onFinal = function(winner: number)
			local matchId = match.get().matchId
			if finalizedMatch == matchId then
				return
			end
			finalizedMatch = matchId
			table.clear(againVotes)
			rotateMap = true
			-- Build 56: a pond game's result never moves ELO (PlayerData.grantMatch: ranked).
			local ranked = KIND == "Ranked"
			-- Build 45: the secret badge. The game's last goal won it (the winner's deciding goal: one
			-- ahead at the end), came in the last minute of regulation or in overtime, and was a shot
			-- in off a defender.
			local last = matchGoals[#matchGoals]
			local scores = match.get().scores
			if last and last.player and last.deflected and last.late and winner ~= 0 and last.team == winner
				and math.abs((scores[1] or 0) - (scores[2] or 0)) == 1 then
				BadgeService.earn(last.player, "secret")
			end
			for slot = 1, Protocol.SLOTS do
				local player = seats.playerIn(slot)
				if player then
					local team = if slot <= 3 then 1 else 2
					local s = stats[slot]
					-- Build 53: the player's own record decides what this result counts for them: a
					-- protected late joiner's loss isn't recorded (the team still lost), and a result a
					-- forfeit already recorded isn't recorded again (LateJoin.outcome).
					local rec = participation[player.UserId]
					local out = LateJoin.outcome(rec, winner == team, winner ~= 0 and winner ~= team)
					local coins, games, leveled, result = PlayerData.grantMatch(player, {
						won = out.won,
						lost = out.lost,
						goals = s.goals,
						assists = s.assists,
						shots = s.shots,
						saves = s.saves,
						points = s.points,
						late = not out.lossCounts,
						full = rec == nil or rec.full,
						counted = out.counted,
						ranked = ranked, -- Build 56
					})
					-- Season pass XP for the match plus any challenge it completed (rewards for any
					-- tier reached are granted inside).
					-- Build 35: the score pays pass XP 1:1 and half of it in coins (granted in grantMatch).
					local matchXp = SeasonPass.matchXp(s.points)
					local passXp, tierBefore, tierAfter = PlayerData.addSeasonXp(player, matchXp + result.challengeXp)
					RewardRemote:FireClient(player, {
						coins = coins + result.challengeCoins + result.scoreCoins,
						scoreCoins = result.scoreCoins,
						score = s.points,
						levelCoins = coins,
						games = games,
						late = out.lossForgiven, -- "LATE JOIN: LOSS NOT COUNTED" on the results screen
						challengeXp = result.challengeXp,
						xp = games,
						leveled = leveled,
						passXp = passXp,
						tierBefore = tierBefore,
						tierAfter = tierAfter,
						eloBefore = result.eloBefore,
						eloAfter = result.eloAfter,
						challengesDone = result.challengesDone,
						challengeCoins = result.challengeCoins,
						firstGame = result.firstGame, -- Build 40: the Nova set, on a first whole match
						casual = not ranked, -- Build 56: "POND GAME: NO ELO" on the results screen
					})
					-- Build 52: the one-match feats (hat trick, shutout, overtime winner, 5 saves,
					-- comeback), judged here from the server's own match record.
					for _, key in BadgeService.matchFeats({
						player = player,
						team = team,
						goals = s.goals,
						saves = s.saves,
						winner = winner,
						scores = scores,
						timeline = matchGoals,
						wholeMatch = rec == nil or (rec.whole and not rec.charged),
					}) do
						BadgeService.earn(player, key)
					end
					BadgeService.check(player) -- Build 45: milestone badges straight after the match
					if out.counted then -- Build 53 review: a forfeit already reported this player's match
						Analytics.matchFinished(player, if winner == team then "Win" elseif winner == 0 then "Tie" else "Loss")
					end
				end
			end
		end,
	})

	-- Main decides which arena a player plays in; this seats them here or puts them in line.
	-- Returns true if seated.
	function A.play(player: Player, action: string): (boolean, boolean)
		local fresh = nets[player]
		if fresh then
			fresh.idle, fresh.warned, fresh.last = 0, 0, nil
			fresh.queued = nil
			-- Build 58 review: frames sent for another arena's match never play here.
			table.clear(fresh.queue)
			fresh.repeated = 0
		end
		local wasEmpty = seats.humansOnIce() == 0
		local wasOn = seats.slotOf(player) ~= nil
		local slot, why = admit(player, wasEmpty)
		if slot then
			stopWaiting(player)
		elseif not table.find(waiting, player) then
			table.insert(waiting, player)
			NoticeRemote:FireClient(player, WAIT_TEXT[why or "full"] or WAIT_TEXT.full, false, "corner")
		end
		if slot and wasEmpty then
			match.restart()
		end
		if not wasOn then
			Analytics.firstMode(player, if action == "PlayPond" then "PondMatch" else "Match")
			if slot then
				Analytics.matchJoined(player)
			end
		end
		publish()
		return slot ~= nil, wasOn
	end

	-- Off this arena (LEAVE, the pond, another arena, quitting): a loss mid-match, the seat to the line.
	function A.leave(player: Player)
		local had = seats.slotOf(player) ~= nil or table.find(waiting, player) ~= nil
		stopWaiting(player)
		forfeit(player)
		seats.release(player)
		againVotes[player] = nil
		skipVotes[player] = nil
		forfeited[player] = nil
		local net = nets[player]
		if net then
			table.clear(net.queue)
			net.repeated = 0
		end
		admitWaiting(false)
		if had then
			publish()
		end
	end

	-- Build 58 review: a player gone from the server leaves nothing behind in any arena.
	function A.forget(player: Player)
		againVotes[player] = nil
		skipVotes[player] = nil
		forfeited[player] = nil
		stopWaiting(player)
	end

	-- Build 58 review: a player Main moved here from another match's line is seated as the line seats
	-- people (Build 53): idle until they touch something, they go back to the menu with no loss.
	function A.seatedFromLine(player: Player)
		local net = nets[player]
		if net then
			net.queued, net.playedTicks = true, 0
		end
		NoticeRemote:FireClient(player, "A SPOT OPENED: YOU'RE IN!", true, "corner")
	end

	-- The players in this arena's line, oldest first (Main moves them to a free seat elsewhere).
	function A.waitingPlayers(): { Player }
		return table.clone(waiting)
	end

	function A.has(player: Player): boolean
		return seats.slotOf(player) ~= nil or table.find(waiting, player) ~= nil
	end
	function A.slotOf(player: Player): number?
		return seats.slotOf(player)
	end
	function A.humans(): number
		return seats.humansOnIce()
	end
	function A.waitingCount(): number
		return #waiting
	end
	function A.phase(): string
		return match.get().phase
	end
	-- Would a new player get a seat here right now (a bot's seat under the late-join rules, or a
	-- match about to start)? Nobody may jump this arena's own line.
	function A.hasRoom(): boolean
		if #waiting > 0 or seats.humansOnIce() >= Protocol.SLOTS then
			return false
		end
		if seats.humansOnIce() == 0 then
			return match.get().phase ~= "Final"
		end
		local m = match.get()
		return LateJoin.decide(m.phase, m.inOvertime, m.clock, Config.Match.LengthSeconds).admit
	end
	-- Seconds until this match is over (for choosing a line when every arena is full).
	function A.secondsLeft(): number
		local m = match.get()
		if m.phase == "Final" or m.phase == "Cleanup" or m.phase == "Waiting" then
			return 0
		end
		return m.clock + (if m.inOvertime then 60 else 0)
	end
	-- Closed when nobody is in it and its match has stopped (ranked arenas only).
	function A.empty(): boolean
		return seats.humansOnIce() == 0 and #waiting == 0 and match.get().phase == "Waiting"
	end

	function A.again(player: Player)
		if match.get().phase == "Final" and seats.slotOf(player) then
			againVotes[player] = true
		end
	end

	function A.skipReplay(player: Player)
		if match.get().phase == "GoalFrozen" and seats.slotOf(player) and not skipDone then
			skipVotes[player] = true
			local votes = 0
			for voter in skipVotes do
				if voter.Parent and seats.slotOf(voter) then
					votes += 1
				end
			end
			local need = skipNeeded()
			if votes >= need then
				skipDone = true
				match.skipReplay()
			end
			broadcast(GoalRemote, { kind = "SkipVote", votes = votes, need = need, skip = skipDone })
		end
	end

	-- The player's input frames for this arena's match (Main checked the packet).
	function A.queueFrames(player: Player, phaseId: number, frames: { any })
		local net = nets[player]
		if not net or phaseId ~= match.phaseId() or not seats.slotOf(player) then
			return
		end
		-- One frame is consumed per tick, whatever arrives, so sending faster gains no speed.
		for _, frame in frames do
			if frame.seq > net.lastSeq then
				net.lastSeq = frame.seq
				table.insert(net.queue, frame)
			end
		end
		if #net.queue > SEC.MaxQueuedFrames then
			local excess = #net.queue - SEC.TrimQueueTo
			-- Build 51: a spin-shot press in a dropped frame moves onto the first kept one, so a
			-- trimmed queue never loses the press the client has already played.
			-- Its aim comes too: that aim is where the stick was at the press, and the spin's line.
			local press = nil
			for i = 1, excess do
				if net.queue[i].spin then
					press = net.queue[i]
				end
			end
			local kept = net.queue[excess + 1]
			if press and not kept.spin then
				kept.spin, kept.aimX, kept.aimZ = press.spin, press.aimX, press.aimZ
			end
			table.move(net.queue, excess + 1, #net.queue, 1)
			for i = #net.queue, #net.queue - excess + 1, -1 do
				net.queue[i] = nil
			end
		end
	end

	local function consumeInputs()
		-- Build 49, Studio only: under DebugAutopilot (seats.stepBots) the bot brain drives the
		-- players' skaters. Their packets are still read so acks and idle tracking carry on.
		local autopilot = RunService:IsStudio() and workspace:GetAttribute("DebugAutopilot") == true
		-- Build 60: a seated player's stick turns up to Stick.PlayerMaxAimRadiansPerSecond (their Settings
		-- speed); a bot's keeps the sim's default, so bot play and face-offs are unchanged.
		for slot = 1, Protocol.SLOTS do
			local sk = world.skaters[slot]
			if sk then
				local p = seats.playerIn(slot)
				sk.aimRate = if p and nets[p] and not autopilot then Config.Stick.PlayerMaxAimRadiansPerSecond else nil
			end
		end
		for slot = 1, Protocol.SLOTS do
			local player = seats.playerIn(slot)
			local net = player and nets[player]
			if net then
				local input = world.skaters[slot].input
				local frame = table.remove(net.queue, 1)
				if frame then
					-- Any change in skate input is activity; the same input held is not. The aim counts
					-- only when it points away from where the stick already is: the client re-syncs its
					-- aim to the stick each tick, so a stick knocked about by a bot isn't the player.
					local last = net.last
					local skater = world.skaters[slot]
					local aimYaw = math.atan2(frame.aimZ, frame.aimX)
					local aimOff = math.abs((aimYaw - skater.aimYaw + math.pi) % (2 * math.pi) - math.pi)
					-- (A faceoff turns the stick under an unchanged aim; that isn't the player either.)
					local aimMoved = last ~= nil and (math.abs(frame.aimX - last.aimX) > 0.02 or math.abs(frame.aimZ - last.aimZ) > 0.02)
					if
						last == nil
						or math.abs(frame.moveX - last.moveX) > 0.05
						or math.abs(frame.moveZ - last.moveZ) > 0.05
						or (aimMoved and aimOff > 0.15)
						or frame.sprint ~= last.sprint
						or frame.lift ~= last.lift
						or frame.loft ~= last.loft
						or frame.brake ~= last.brake
						or frame.spin ~= nil
					then
						net.active = true
					end
					net.last = frame
					net.ack = frame.seq
					net.repeated = 0
					if autopilot then
						net.active = true
					else
						input.moveX, input.moveZ = frame.moveX, frame.moveZ
						input.aimX, input.aimZ = frame.aimX, frame.aimZ
						input.charge, input.sprint = frame.charge, frame.sprint
						input.lift, input.loft, input.brake = frame.lift, frame.loft, frame.brake
						-- Build 51: the spin shot press, this frame only. Build 55: the client picks which way
						-- round (Sim.shotSpinDir), so only its sign is kept; the turn's speed and length stay the
						-- sim's (SpinShotTime), and the puck moves only by contact, so neither way is an edge.
						input.spin = if frame.spin == nil then nil elseif frame.spin > 0 then 1 else -1
					end
				elseif not autopilot then
					-- Briefly hold the last input through jitter, then let the skater coast.
					input.spin = nil -- a held-over input never repeats a press
					net.repeated += 1
					if net.repeated > SEC.MaxRepeatedTicks then
						input.moveX, input.moveZ = 0, 0
						input.charge, input.sprint = false, false
						input.lift, input.loft, input.brake = false, false, false
					end
				end
			end
		end
	end

	-- Idle players (Config.Idle): only live play counts. A warning goes out at WarnSeconds and
	-- then once a second with the seconds left; at KickSeconds the player is sent back to the
	-- lobby (a bot takes the slot). Activity at any point clears it.
	local QUEUED_PLAY_TICKS = 20 -- Build 53 review: live ticks with fresh input that mean "they're playing"
	local function sendToLobby(player: Player)
		-- Build 36: idling out of a match is a loss. Build 53 review: not for a player the waiting
		-- line seated who hasn't touched anything since (they may have queued and walked away).
		local net = nets[player]
		if net and net.queued then
			net.queued = nil -- used once: back at the menu, the next seat is a fresh choice
			NoticeRemote:FireClient(player, "YOU WERE AWAY: BACK TO THE MENU, NO LOSS", false, "corner")
		else
			forfeit(player)
		end
		seats.release(player)
		againVotes[player] = nil
		skipVotes[player] = nil
		forfeited[player] = nil
		admitWaiting(false) -- Build 53
		IdleRemote:FireClient(player, 0)
		deps.onLobby(player, A) -- Build 58: back to the menu, out of this arena
		publish()
	end

	local function trackIdle(dt: number)
		-- Build 44, Studio only: the workspace attribute NoIdleKick stops the idle kick (trailer capture).
		if RunService:IsStudio() and workspace:GetAttribute("NoIdleKick") then
			return
		end
		local phase = match.get().phase
		local counting = phase == "Live" or phase == "Overtime"
		for slot = 1, Protocol.SLOTS do
			local player = seats.playerIn(slot)
			local net = player and nets[player]
			if player and net then
				if net.active then
					net.idle = 0
					-- Build 53 review: they're playing now. Only live play counts, and a handful of ticks:
					-- a freshly seated client's first frames differ anyway (aim and camera settle at the
					-- face-off), which Studio's multi-client test showed clearing a single-tick check.
					if net.queued and counting then
						net.playedTicks = (net.playedTicks or 0) + 1
						if net.playedTicks >= QUEUED_PLAY_TICKS then
							net.queued = nil
						end
					end
					if net.warned > 0 then
						net.warned = 0
						IdleRemote:FireClient(player, -1)
					end
				elseif counting then
					net.idle += dt
					if net.idle >= Config.Idle.KickSeconds then
						net.idle, net.warned = 0, 0
						sendToLobby(player)
					elseif net.idle >= Config.Idle.WarnSeconds then
						local left = math.ceil(Config.Idle.KickSeconds - net.idle)
						if left ~= net.warned then
							net.warned = left
							IdleRemote:FireClient(player, left)
						end
					end
				end
				net.active = false
			end
		end
	end

	local function processEvents()
		local cues = 0
		for _, event in World.drainEvents(world) do
			local kind = event.kind
			if kind == "Goal" then
				local team = event.team :: number
				local before = match.get()
				local overtime = before.phase == "Overtime"
				local lastMinute = before.phase == "Live" and before.clock <= 60
				local goalId = match.awardGoal(team)
				if goalId then
					local scorer = event.scorer
					-- Build 45: remember it for the secret badge (decided at the final horn).
					local shot = lastLaunch
					table.insert(matchGoals, {
						team = team,
						player = if scorer then seats.playerIn(scorer) else nil,
						deflected = event.deflected == true and shot ~= nil and shot.slot == scorer
							and world.time - shot.at <= SECRET_SHOT_SECONDS,
						late = overtime or lastMinute,
						ot = overtime, -- Build 52: for the Overtime Hero badge
						own = event.ownGoal == true,
					})
					if scorer and not event.ownGoal then
						local who = seats.playerIn(scorer)
						if who then
							pcall(Analytics.newMatchStep, who, 4) -- Build 52
						end
						stats[scorer].goals += 1
						-- Every goal is a shot that went in.
						stats[scorer].shots += 1
						refreshPoints(scorer)
					end
					if event.assist then
						stats[event.assist].assists += 1
						refreshPoints(event.assist)
					end
					pendingSave = nil
					table.clear(skipVotes)
					skipDone = false
					broadcast(GoalRemote, {
						goalId = goalId,
						skipNeed = skipNeeded(),
						team = team,
						scorer = scorer,
						assist = event.assist,
						ownGoal = event.ownGoal,
						-- The scorer's goals this match, so clients can mark a hat trick.
						scorerGoals = if scorer and not event.ownGoal then stats[scorer].goals else 0,
						x = event.x,
						z = event.z,
						speed = event.strength,
					})
					publish()
				end
			elseif kind == "Stuck" then
				match.puckStuck()
			else
				if kind == "Shot" and event.slot and event.launchPos and event.launchVel then
					lastLaunch = { slot = event.slot, pos = event.launchPos, vel = event.launchVel, at = world.time }
					local shooter = seats.playerIn(event.slot)
					if shooter then
						pcall(Analytics.newMatchStep, shooter, 3) -- Build 52
					end
				end
				local cueKind = Protocol.CueKinds[kind]
				if cueKind and cues < MAX_CUES_PER_TICK then
					cues += 1
					broadcast(CueRemote, cueKind, event.x, event.z, event.strength)
				end
			end
		end
	end

	-- Build 31: a shot is any puck that leaves a stick (a swing, a sweep, a flick, a tip) on course
	-- for the net, released in the half of the ice the shooter attacks. Its flight is played forward
	-- with the ice's own slow-down and gravity; if it crosses the goal line inside the posts and
	-- under the bar it is on target. A clear from your own half never counts, even on target (one
	-- that goes in is still a goal, and every goal is a shot).
	local RELEASE_TICKS = 2 -- the puck is "off the stick" after this many ticks without a touch
	local AIM_WINDOW = 0.35 -- seconds after release the flight is checked (sweeps finish over a few ticks)
	-- Build 32: the puck's whole speed, as long as it is heading up the ice toward the net (the
	-- speed straight down the ice alone missed every shot from an angle, and most wrist shots).
	local MIN_SHOT_SPEED = 10 -- studs/s; slower is a pass or a dribble
	local release: { shooter: number, x: number, at: number, done: boolean }? = nil

	-- Build 38: the puck as the previous tick left it, so a shot a defender reaches before it was
	-- checked can still be judged on the flight it had (see trackSaves).
	local prevPuckPos: Vector3? = nil
	local prevPuckVel: Vector3? = nil

	-- Seconds until the puck crosses the goal line at goalX on target, or nil. pos and vel default
	-- to the puck now.
	local function onTarget(goalX: number, pos: Vector3?, vel: Vector3?): number?
		local P = Config.Puck
		local puck = world.puck
		local p, v = pos or puck.pos, vel or puck.vel
		local x, y, z = p.X, p.Y, p.Z
		local vx, vy, vz = v.X, v.Y, v.Z
		local dt = 1 / 60
		local rest = P.Thickness / 2
		for i = 1, 150 do
			local airborne = y > rest + 1e-3 or vy > 0
			if airborne then
				vy -= P.Gravity * dt
				y += vy * dt
				if y <= rest then
					y, vy = rest, 0
				end
			else
				local speed = math.sqrt(vx * vx + vz * vz)
				if speed <= 0 then
					return nil
				end
				local slowed = speed - (P.IceDeceleration + speed * P.IceDragPerSecond) * dt
				if slowed <= 0 then
					return nil
				end
				vx, vz = vx / speed * slowed, vz / speed * slowed
			end
			local nx = x + vx * dt
			if (nx - goalX) * (x - goalX) <= 0 then
				local f = if nx ~= x then (goalX - x) / (nx - x) else 0
				local zc = z + vz * dt * f
				local inside = math.abs(zc) < Config.Goal.Width / 2
				local under = y < Config.Goal.CrossbarHeight - P.Thickness
				return if inside and under then i * dt else nil
			end
			x, z = nx, z + vz * dt
			if math.abs(z) > 60 then
				return nil
			end
		end
		return nil
	end

	local function trackShots()
		local touch = world.touch1
		if not touch or world.puckHeld then
			release = nil
			return
		end
		-- Build 32: the shooter is the last stick on the puck. A bounce off a teammate's body (or
		-- the shooter's own) keeps it their shot; an opponent's touch is theirs.
		local shooter = touch
		local lastStick = world.stickHistory[1]
		if lastStick and lastStick ~= touch and (lastStick <= 3) == (touch <= 3) then
			shooter = lastStick
		end
		if world.idle < RELEASE_TICKS * TICK - 1e-6 then
			-- Still on (or just touched by) a stick or body: the release is wherever it leaves from.
			release = { shooter = shooter, x = world.puck.pos.X, at = world.time, done = false }
			return
		end
		local r = release
		if not r or r.done or r.shooter ~= shooter then
			return
		end
		if world.time - r.at > AIM_WINDOW then
			r.done = true
			return
		end
		local team = if shooter <= 3 then 1 else 2
		local dir = if team == 1 then 1 else -1
		-- Only from the half of the ice this skater attacks.
		if r.x * dir <= 0 then
			r.done = true
			return
		end
		local vx, vz = world.puck.vel.X, world.puck.vel.Z
		if vx * dir <= 0 or vx * vx + vz * vz < MIN_SHOT_SPEED * MIN_SHOT_SPEED then
			return
		end
		local t = onTarget(dir * Config.Goal.X)
		if t then
			r.done = true
			pendingSave = { team = team, shooter = shooter, expires = world.time + t + 0.3 }
		end
	end

	local function countSave(saver: number, shooter: number)
		stats[saver].saves += 1
		refreshPoints(saver)
		stats[shooter].shots += 1
		refreshPoints(shooter)
		-- The crowd reacts to the save (everyone hears it).
		broadcast(CueRemote, Protocol.CueKinds.Save, world.puck.pos.X, world.puck.pos.Z, 1)
	end

	local function trackSaves()
		-- The shot as it stood before this tick: trackShots replaces it once someone else touches it.
		local shotBefore = release
		trackShots()
		local touch = world.touch1
		if touch ~= lastTouch then
			lastTouch = touch
			-- Build 52: a brand-new player's first puck touch (NewPlayerMatch funnel; pcall: analytics
			-- must never stop the tick).
			local toucher = if touch then seats.playerIn(touch) else nil
			if toucher then
				pcall(Analytics.newMatchStep, toucher, 2)
			end
			local pending = pendingSave
			if pending and touch then
				local team = if touch <= 3 then 1 else 2
				-- The shooter's own touch (same tick) or a teammate's tip keeps the shot live.
				if team ~= pending.team then
					-- A save is made near the net: the puck is stopped within SAVE_RANGE of the goal
					-- line it was heading for.
					local goalX = if pending.team == 1 then Config.Goal.X else -Config.Goal.X
					local near = math.abs(goalX - world.puck.pos.X) <= SAVE_RANGE
					if world.time <= pending.expires and near then
						countSave(touch, pending.shooter)
					end
					pendingSave = nil
				end
			elseif touch and shotBefore and not shotBefore.done and prevPuckPos and prevPuckVel then
				-- Build 38: a defender got to the puck before the shot was checked (it is checked a
				-- couple of ticks after it leaves the stick, so a sweep can finish). Close in, or with
				-- the goalie coming out to meet it, that is most saves; none of them counted. Judge it
				-- on the flight it had the tick before the touch, by the same rules, or, for a swing
				-- the goalie smothered in the very tick it was taken, on how it left the stick.
				local team = if touch <= 3 then 1 else 2
				local shooterTeam = if shotBefore.shooter <= 3 then 1 else 2
				if team ~= shooterTeam then
					shotBefore.done = true
					local fromPos, fromVel = prevPuckPos, prevPuckVel
					local launch = lastLaunch
					if launch and launch.slot == shotBefore.shooter and world.time - launch.at <= RELEASE_TICKS * TICK + 1e-6 then
						fromPos, fromVel = launch.pos, launch.vel
					end
					local dir = if shooterTeam == 1 then 1 else -1
					local vx, vz = fromVel.X, fromVel.Z
					local goalX = dir * Config.Goal.X
					if
						shotBefore.x * dir > 0
						and vx * dir > 0
						and vx * vx + vz * vz >= MIN_SHOT_SPEED * MIN_SHOT_SPEED
						and math.abs(goalX - world.puck.pos.X) <= SAVE_RANGE
						and onTarget(goalX, fromPos, fromVel)
					then
						countSave(touch, shotBefore.shooter)
					end
				end
			end
		end
		if pendingSave and world.time > pendingSave.expires then
			pendingSave = nil
		end
		prevPuckPos, prevPuckVel = world.puck.pos, world.puck.vel
	end

	local function sendSnapshot()
		local puck = world.puck
		Protocol.writeSnapshotHeader(
			snapshotBuffer,
			world.tick,
			stateTime,
			puck.pos.X,
			puck.pos.Y,
			puck.pos.Z,
			puck.vel.X,
			puck.vel.Z,
			puck.vel.Y
		)
		for slot = 1, Protocol.SLOTS do
			local s = world.skaters[slot]
			local player = seats.playerIn(slot)
			local net = player and nets[player]
			local flags = (if s.stickState == Sim.WINDING then 1 else 0)
				+ (if s.stickState == Sim.ACTIVE then 2 else 0)
				+ (if s.sprinting then 4 else 0)
				+ (if s.stun > 0 then 8 else 0)
				+ (if s.lifted then 16 else 0)
				+ (if s.lofting then 32 else 0)
				+ (if s.spinLock > 0 then 64 else 0)
			Protocol.writeSnapshotSkater(
				snapshotBuffer,
				slot,
				s.pos.X,
				s.pos.Z,
				s.vel.X,
				s.vel.Z,
				s.aimYaw,
				s.aimRadius,
				flags,
				s.charge,
				s.stamina,
				if net then net.ack else 0,
				s.spin
			)
		end
		-- Only clients that said Hello have their listener connected; firing earlier just drops.
		for _, player in deps.audience(A) do
			if helloed[player] then
				SnapshotRemote:FireClient(player, snapshotBuffer)
			end
		end
	end

	-- Studio tests (Main's debug attributes, applied to the arenas people play in).
	function A.debugGoal(slot: number)
		if world.skaters[slot] then
			local side = if world.skaters[slot].team == 1 then 1 else -1
			World.placePuck(world, Vector3.new(side * (Config.Goal.X - 3), 0, 0), Vector3.new(side * 40, 0, 0))
			world.touch1 = slot
			table.insert(world.touchHistory, 1, slot)
		end
	end
	function A.debugClock(seconds: number, quiet: boolean?)
		match.debugClock(seconds)
		if not quiet then
			publish()
		end
	end
	function A.probe(): any
		local m = match.get()
		local seatNames = {}
		for slot = 1, Protocol.SLOTS do
			local p = seats.playerIn(slot)
			seatNames[slot] = if p then p.Name else "bot"
		end
		local names = {}
		for _, p in waiting do
			table.insert(names, p.Name)
		end
		local recs = {}
		for slot = 1, Protocol.SLOTS do
			local p = seats.playerIn(slot)
			if p then
				recs[p.Name] = participation[p.UserId]
			end
		end
		return { arena = id, kind = KIND, map = currentMap, phase = m.phase, clock = m.clock, ot = m.inOvertime,
			matchId = m.matchId, scores = m.scores, winner = m.winner, seats = seatNames, waiting = names, recs = recs }
	end
	function A.participation(userId: number): any
		return participation[userId]
	end

	-- One fixed tick of this arena's match.
	function A.step(now: number)
		stateTime = now
		-- Build 58 review: the pond arena's bot match is only for its watchers (the menu, the pond);
		-- with everyone in other arenas it rests. Its tick still counts, so arenas stay in lockstep.
		if KIND == "Pond" and seats.humansOnIce() == 0 and #deps.audience(A) == 0 then
			world.tick += 1
			return
		end
		Sim.useLayout(nil)
		consumeInputs()
		trackIdle(TICK)
		seats.stepBots(TICK)
		World.step(world, TICK)
		processEvents()
		trackSaves()
		match.step(TICK)
		if world.tick % SNAPSHOT_EVERY == 0 then
			sendSnapshot()
		end
		sinceClockPublish += TICK
		if sinceClockPublish >= CLOCK_REPUBLISH_SECONDS then
			sinceClockPublish = 0
			if match.get().phase == "Live" then
				publish()
			end
		end
	end

	return A
end

return Arena
