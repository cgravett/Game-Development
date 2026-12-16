--!strict
-- Headless acceptance tests for the pure model (Appendix J). No Play session needed.
-- SimTests.run(sharedFolder) returns a list of "PASS/FAIL name: detail" lines.

local SimTests = {}

function SimTests.run(shared: any): { string }
	local Config = require(shared.GameConfig)
	local Sim = require(shared.Sim)
	local Protocol = require(shared.Protocol)
	local BotBrain = require(shared.BotBrain)
	local World = Sim.World
	local TICK = Config.Tick

	local out: { string } = {}
	local function check(name: string, ok: boolean, detail: any?)
		table.insert(out, `{if ok then "PASS" else "FAIL"} {name}: {tostring(detail or "")}`)
	end

	-- Login rewards: the streak rule (Shared/LoginRewards).
	do
		local LR = require(shared.LoginRewards)
		local fresh = LR.evaluate(-1, 0, 100)
		check("login: new player claims day 1", fresh.canClaim and fresh.slot == 1, fresh.slot)
		local next = LR.evaluate(99, 3, 100)
		check("login: yesterday continues the streak", next.canClaim and next.slot == 4, next.slot)
		local same = LR.evaluate(100, 4, 100)
		check("login: no second claim the same day", not same.canClaim and same.slot == 4, same.slot)
		local missed = LR.evaluate(97, 5, 100)
		check("login: a missed day restarts at day 1", missed.canClaim and missed.slot == 1 and missed.streak == 0, missed.slot)
		local wrap = LR.evaluate(99, 7, 100)
		check("login: after day 7 it goes round to day 1", wrap.canClaim and wrap.slot == 1, wrap.slot)
		local skew = LR.evaluate(101, 2, 100)
		check("login: a save from a later day counts as claimed", not skew.canClaim, skew.slot)
		check("login: a day lasts until the next UTC midnight", LR.dayEnds(LR.dayIndex(86400 * 5 + 10)) == 86400 * 6, LR.dayEnds(5))
	end

	-- Build 53: joining a match under way (Shared/LateJoin). Every boundary the rules name.
	do
		local LJ = require(shared.LateJoin)
		local L = 300
		local function d(phase: string, ot: boolean, clock: number)
			return LJ.decide(phase, ot, clock, L)
		end
		local function prot(clock: number): boolean?
			local r = d("Live", false, clock)
			return r.admit and r.record ~= nil and r.record.protected
		end
		check("latejoin: Waiting admits a whole match", d("Waiting", false, L).admit and d("Waiting", false, L).record.protected == false, "")
		check("latejoin: Countdown admits a whole match", d("Countdown", false, L).admit and d("Countdown", false, L).record.whole, "")
		check("latejoin: 0:30.00 exactly is admitted", d("Live", false, 30).admit, "")
		check("latejoin: 0:30.01 is admitted", d("Live", false, 30.01).admit, "")
		check("latejoin: 0:29.99 is refused (tooLate)", not d("Live", false, 29.99).admit and d("Live", false, 29.99).reason == "tooLate", d("Live", false, 29.99).reason)
		check("latejoin: 0:00 is refused", not d("Live", false, 0).admit, "")
		check("latejoin: a NaN clock is refused", not d("Live", false, 0 / 0).admit, "")
		check("latejoin: Faceoff and GoalFrozen admit in regulation", d("Faceoff", false, 200).admit and d("GoalFrozen", false, 200).admit, "")
		check("latejoin: overtime is refused", not d("Faceoff", true, 0).admit and d("Faceoff", true, 0).reason == "overtime" and d("Overtime", true, 0).reason == "overtime", "")
		check("latejoin: overtime refused even with clock left", not d("Live", true, 120).admit, "")
		check("latejoin: Buzzer, Final, Cleanup refused (ended)", d("Buzzer", false, 0).reason == "ended" and d("Final", false, 0).reason == "ended" and d("Cleanup", false, L).reason == "ended", "")
		check("latejoin: 2:30.00 exactly is not protected", prot(150) == false, prot(150))
		check("latejoin: 2:30.01 is not protected", prot(150.01) == false, prot(150.01))
		check("latejoin: 2:29.99 is protected", prot(149.99) == true, prot(149.99))
		check("latejoin: 0:30 is protected", prot(30) == true, prot(30))
		local early = d("Live", false, L - 10).record
		check("latejoin: 10 s in counts as the whole match", early ~= nil and early.whole and early.full and not early.protected, "")
		local mid = d("Live", false, 200).record
		check("latejoin: joined before halfway counts for level, not whole", mid ~= nil and mid.full and not mid.whole, "")
		local late = d("Live", false, 100).record
		check("latejoin: joined after halfway is not a level game", late ~= nil and not late.full and late.protected, "")
		local o1 = LJ.outcome(late, false, true)
		check("latejoin: protected loss is not counted, team still lost", o1.counted and o1.lost and not o1.lossCounts and o1.lossForgiven, "")
		local o2 = LJ.outcome(late, true, false)
		check("latejoin: protected win is a normal win", o2.counted and o2.won and not o2.lossForgiven, "")
		local o3 = LJ.outcome(early, false, true)
		check("latejoin: unprotected loss counts", o3.lossCounts and not o3.lossForgiven, "")
		local o4 = LJ.outcome(nil, false, true)
		check("latejoin: no record = there from the start, loss counts", o4.lossCounts, "")
		local o5 = LJ.outcome({ protected = false, whole = true, full = true, clock = L, charged = true }, true, false)
		check("latejoin: a result a forfeit recorded is not recorded again", not o5.counted and not o5.won and not o5.lossCounts, "")
		local o6 = LJ.outcome(late, false, false)
		check("latejoin: a tie records neither", not o6.lossCounts and not o6.lossForgiven and not o6.won, "")
	end

	-- Build 34: the Mystery Box's odds (the shop shows the same table the server rolls).
	do
		local MB = require(shared.MysteryBox)
		local function sum(list)
			local t = 0
			for _, o in list do
				t += o.p
			end
			return t
		end
		local all = MB.odds({})
		check("box: odds add up to 100%", math.abs(sum(all) - 1) < 1e-9, sum(all))
		local tiers = MB.tierOdds({})
		check("box: tier odds as designed", math.abs(tiers.rink - 0.05) < 1e-9 and math.abs(tiers.outfit - 0.1) < 1e-9 and math.abs(tiers.hat - 0.2) < 1e-9 and math.abs(tiers.stick - 0.2) < 1e-9, `rink {tiers.rink}, outfit {tiers.outfit}`)
		check("box: every tier has items", #MB.Members.rink == 5 and #MB.Members.outfit == 3 and #MB.Members.hat > 0 and #MB.Members.stick > 0 and #MB.Members.bonus > 0, #MB.Members.rink)
		-- Own every rink: they leave the box and the rest still adds up to 100%.
		local owned = {}
		for _, id in MB.Members.rink do
			owned[id] = true
		end
		local left = MB.odds(owned)
		local rinkLeft = false
		for _, o in left do
			if o.tier == "rink" or owned[o.id] then
				rinkLeft = true
			end
		end
		check("box: owned items are taken out and the rest renormalised", not rinkLeft and math.abs(sum(left) - 1) < 1e-9, sum(left))
		-- The roll follows the table: 20,000 even draws land near the listed tier odds.
		local counts = {}
		for i = 0, 19999 do
			local id = MB.pick({}, (i + 0.5) / 20000)
			local item = id and require(shared.Catalog).ById[id]
			local tier = item and MB.tierOf(item)
			if tier then
				counts[tier] = (counts[tier] or 0) + 1
			end
		end
		check("box: rolls match the odds", math.abs((counts.rink or 0) / 20000 - 0.05) < 0.002 and math.abs((counts.hat or 0) / 20000 - 0.2) < 0.002, `rink {counts.rink}, hat {counts.hat}`)
		local everything = {}
		for _, list in MB.Members do
			for _, id in list do
				everything[id] = true
			end
		end
		check("box: nothing left to win means no box", #MB.odds(everything) == 0 and MB.pick(everything, 0.5) == nil, #MB.odds(everything))
		check("box: percentages never round a chance to 0", MB.percent(0.0000123) == "0.00123%" and MB.percent(1 / 3) == "33.333%", MB.percent(0.0000123))
	end

	local function emptyWorld()
		local w = World.new()
		w.controlsEnabled = true
		w.stickHits = true
		w.goalsEnabled = true
		return w
	end

	-- Build 35: on a breakaway the goalie comes out to cut the angle, even when the shooter has
	-- pushed the puck ahead on a dash; with nobody coming it stays home.
	do
		local GOAL = Config.Goal
		local function breakaway(puckAhead: number?, attackerX: number?): number
			local w = emptyWorld()
			local g = Sim.newSkater(6, 2)
			g.goalie = true
			g.pos = Vector3.new(GOAL.X - Config.Bots.GoalieArc, 0, 0)
			g.blade = Sim.bladeAt(g.pos, g.aimYaw, 1)
			g.bladePrev = g.blade
			w.skaters[6] = g
			local a = Sim.newSkater(1, 1)
			a.pos = Vector3.new(attackerX or (GOAL.X - 30), 0, 3)
			a.blade = Sim.bladeAt(a.pos, a.aimYaw, 1)
			a.bladePrev = a.blade
			w.skaters[1] = a
			w.puck.pos = if puckAhead then a.pos + Vector3.new(puckAhead, 0.3, 0) else Vector3.new(a.blade.X, 0.3, a.blade.Z)
			w.puck.vel = Vector3.zero
			local st = BotBrain.newState()
			st.easy = true
			-- Build 57: the attacker skates in at the net with the puck (a breakaway is a play
			-- coming at the goalie; a skater standing 30 out is not one).
			local most = 0
			for _ = 1, 90 do
				if not attackerX then
					a.input.moveX, a.input.moveZ = if GOAL.X - a.pos.X > 12 then 1 else 0, 0
					w.puck.pos = if puckAhead then a.pos + Vector3.new(puckAhead, 0.3, 0) else Vector3.new(a.blade.X, 0.3, a.blade.Z)
					w.puck.vel = Vector3.new(a.vel.X, 0, a.vel.Z)
				end
				BotBrain.think(w, g, "Goalie", st, TICK)
				World.step(w, TICK)
				most = math.max(most, GOAL.X - g.pos.X)
			end
			return most -- Build 57: how far it came out to meet the play
		end
		local carried = breakaway()
		check("goalie comes out on a breakaway", carried > 9, `{math.round(carried * 10) / 10} studs out`)
		local pushed = breakaway(4.5)
		check("goalie comes out on a dash-pushed puck", pushed > 9, `{math.round(pushed * 10) / 10} studs out`)
		local far = breakaway(nil, GOAL.X - 80)
		check("goalie stays home with nobody close", far < 8, `{math.round(far * 10) / 10} studs out`)

		-- Build 57: the goalie reads the play. A skater by the crease with the puck elsewhere, or
		-- an opponent behind the net by a loose puck there, keeps it home; a loose puck behind the
		-- net with nobody near is fetched and the goalie comes back; a goalie knocked out of its
		-- crease settles back on its spot.
		local function goalieRun(setup: (any, any) -> (), seconds: number): (any, any, number, number)
			local w = emptyWorld()
			-- Slots 1 and 2: the sim walks skaters 1..#skaters, so a gap would hide the goalie.
			local g = Sim.newSkater(2, 2)
			g.goalie = true
			w.skaters[2] = g
			World.placeSkater(g, Vector3.new(GOAL.X - Config.Bots.GoalieArc, 0, 0))
			local foe = Sim.newSkater(1, 1)
			w.skaters[1] = foe
			World.placeSkater(foe, Vector3.new(-60, 0, 30))
			setup(w, { g = g, foe = foe })
			local st = BotBrain.newState()
			local most, least = 0, math.huge
			for _ = 1, math.round(seconds / TICK) do
				BotBrain.think(w, g, "Goalie", st, TICK)
				World.step(w, TICK)
				World.drainEvents(w)
				most, least = math.max(most, GOAL.X - g.pos.X), math.min(least, GOAL.X - g.pos.X)
			end
			return w, g, most, least
		end
		local _, _, near = goalieRun(function(w, c)
			World.placeSkater(c.foe, Vector3.new(GOAL.X - 7, 0, 6))
			World.placePuck(w, Vector3.new(0, 0.3, 0), Vector3.zero)
		end, 3)
		check("goalie stays home with a skater by the crease and the puck elsewhere", near < 7, `{math.round(near * 10) / 10} studs out at most`)
		local _, _, _, guarded = goalieRun(function(w, c)
			World.placePuck(w, Vector3.new(GOAL.X + 10, 0.3, 3), Vector3.zero)
			World.placeSkater(c.foe, Vector3.new(GOAL.X + 7, 0, 12))
		end, 3)
		check("goalie holds the post with an opponent behind the net", guarded > 0.5, `deepest {math.round(guarded * 10) / 10} studs from the goal line`)
		local wr, gr, _, deepest = goalieRun(function(w)
			World.placePuck(w, Vector3.new(GOAL.X + 10, 0.3, 3), Vector3.zero)
		end, 6)
		local puckFreed = wr.puck.pos.X < GOAL.X or math.abs(wr.puck.pos.Z) > 14
		check("goalie fetches a loose puck behind the net and comes back", deepest < -3 and puckFreed and GOAL.X - gr.pos.X > 0, `went {math.round(-deepest * 10) / 10} behind, puck freed {puckFreed}, ends {math.round((GOAL.X - gr.pos.X) * 10) / 10} out`)
		local _, gb = goalieRun(function(w, c)
			World.placeSkater(c.g, Vector3.new(GOAL.X - 16, 0, -9))
			World.placePuck(w, Vector3.new(-50, 0.3, 0), Vector3.zero)
		end, 2.5)
		local back = (Vector3.new(gb.pos.X, 0, gb.pos.Z) - Vector3.new(GOAL.X - Config.Bots.GoalieArc, 0, 0)).Magnitude
		check("goalie recovers to its spot after leaving the crease", back < 1.5, `{math.round(back * 10) / 10} studs off its spot after 2.5 s`)
	end

	local function countEvents(w, kind: string): number
		local n = 0
		for _, e in World.drainEvents(w) do
			if e.kind == kind then
				n += 1
			end
		end
		return n
	end

	local function shootPuck(from: Vector3, vel: Vector3, seconds: number)
		local w = emptyWorld()
		World.placePuck(w, from, vel)
		local goals = 0
		for _ = 1, math.round(seconds / TICK) do
			World.step(w, TICK)
			goals += countEvents(w, "Goal")
		end
		return goals, w
	end

	-- Diagonal WASD is no faster than straight movement.
	do
		local a, b = Sim.newSkater(1, 1), Sim.newSkater(2, 1)
		local straight, diagonal = Sim.newInput(), Sim.newInput()
		straight.moveX = 1
		diagonal.moveX, diagonal.moveZ = 1, 1
		for _ = 1, 180 do
			a.pos, b.pos = Vector3.zero, Vector3.zero
			Sim.stepMotion(a, straight, TICK, true)
			Sim.stepMotion(b, diagonal, TICK, true)
		end
		check("diagonal not faster", b.vel.Magnitude <= a.vel.Magnitude + 1e-3, `{a.vel.Magnitude} vs {b.vel.Magnitude}`)
		check("top speed respected", a.vel.Magnitude <= Config.Skater.MaxSpeed + 1e-3, a.vel.Magnitude)
	end

	-- Skater glides with no key pressed and stops in a documented distance.
	do
		local s = Sim.newSkater(1, 1)
		s.vel = Vector3.new(Config.Skater.MaxSpeed, 0, 0)
		s.pos = Vector3.new(-40, 0, 0)
		local start = s.pos
		local input = Sim.newInput()
		local t = 0
		while s.vel.Magnitude > 0 and t < 10 do
			Sim.stepMotion(s, input, TICK, true)
			t += TICK
		end
		local d = (s.pos - start).Magnitude
		check("coast stops", t < 2.0 and d > 14 and d < 24, `{math.round(t * 100) / 100}s over {math.round(d)} studs`)
	end

	-- Mouse aim rotates the stick while the skater keeps its heading, within the rate limit.
	do
		local s = Sim.newSkater(1, 1)
		s.vel = Vector3.new(20, 0, 0)
		local input = Sim.newInput()
		input.moveX = 1
		input.aimX, input.aimZ = -1, 0
		local before = s.aimYaw
		Sim.stepMotion(s, input, TICK, true)
		Sim.stepStick(s, input, TICK)
		local turned = math.abs(s.aimYaw - before)
		check("aim rate limited", turned <= Config.Stick.MaxAimRadiansPerSecond * TICK + 1e-6, turned)
		check("aim leaves heading alone", s.vel.Unit:Dot(Vector3.xAxis) > 0.999, s.vel)
	end
	-- Build 60: a player's stick turns up to Stick.PlayerMaxAimRadiansPerSecond, a bot's (no aimRate)
	-- keeps MaxAimRadiansPerSecond, spun out is SpinLockedAimRate for both, and one tick stays under
	-- half a turn so a turn can never wrap the wrong way. Settings: mouse and stick speed 0.2-10.
	do
		local function turnOnce(rate: number?, locked: boolean?): number
			local s = Sim.newSkater(1, 1)
			s.aimRate = rate
			local input = Sim.newInput()
			input.aimX, input.aimZ = math.cos(s.aimYaw + 3), math.sin(s.aimYaw + 3) -- 3 rad away
			local before = s.aimYaw
			Sim.turnAim(s, input, TICK, locked)
			return math.abs((s.aimYaw - before + math.pi) % (2 * math.pi) - math.pi)
		end
		local playerRate = Config.Stick.PlayerMaxAimRadiansPerSecond
		local bot = turnOnce(nil)
		local player = turnOnce(playerRate)
		local locked = turnOnce(playerRate, true)
		check("bot stick keeps the 40 rad/s limit", math.abs(bot - Config.Stick.MaxAimRadiansPerSecond * TICK) < 1e-6, bot)
		check("player stick turns up to the player limit", math.abs(player - playerRate * TICK) < 1e-6, player)
		check("spun-out player stick stays slow", math.abs(locked - Config.Stick.SpinLockedAimRate * TICK) < 1e-6, locked)
		check("player limit stays under half a turn a tick", playerRate * TICK < math.pi and playerRate * TICK <= 2.4, playerRate * TICK)
		local Settings = require(shared.Settings)
		local high = Settings.sanitize({ sensitivity = 10, padSpin = 10, settingsVersion = 4 })
		local over = Settings.sanitize({ sensitivity = 11, padSpin = 0.1, settingsVersion = 4 })
		local kept = Settings.sanitize({ sensitivity = 2, padSpin = 1.5, settingsVersion = 4 })
		check("settings: mouse and stick speed reach 10", high.sensitivity == 10 and high.padSpin == 10, `{high.sensitivity} {high.padSpin}`)
		check("settings: speeds clamp to 0.2-10", over.sensitivity == 10 and over.padSpin == 0.2, `{over.sensitivity} {over.padSpin}`)
		check("settings: saved speeds are kept", kept.sensitivity == 2 and kept.padSpin == 1.5, `{kept.sensitivity} {kept.padSpin}`)
	end

	-- Fast stick sweep imparts a stronger impulse than a slow brush.
	do
		local function sweep(speedScale: number): number
			local w = emptyWorld()
			local s = Sim.newSkater(1, 1)
			w.skaters[1] = s
			s.pos = Vector3.new(-30, 0, 0)
			World.placeSkater(s, s.pos)
			s.aimYaw, s.aimRadius = -1.2, 1
			s.blade = Sim.bladeAt(s.pos, s.aimYaw, 1)
			s.bladePrev = s.blade
			World.placePuck(w, Sim.bladeAt(s.pos, 0, 1))
			local peak = 0
			local yaw = -1.2
			for _ = 1, 60 do
				yaw += 12 * TICK * speedScale
				s.input.aimX, s.input.aimZ = math.cos(yaw), math.sin(yaw)
				World.step(w, TICK)
				peak = math.max(peak, w.puck.vel.Magnitude)
			end
			return peak
		end
		local slow, fast = sweep(0.15), sweep(1)
		check("fast sweep stronger", fast > slow * 2, `slow {math.round(slow)} fast {math.round(fast)}`)
		check("sweep under puck cap", fast <= Config.Puck.MaxSpeed + 16, fast)
	end

	-- Goal rules.
	local GX = Config.Goal.X
	-- A shot deflected in off a defender is still the shooter's goal; with no touch from the
	-- scoring team it is an own goal.
	do
		local function creditFor(history: { number }, sticks: { number }?): (number?, boolean?, number?)
			local w = emptyWorld()
			w.skaters[1] = Sim.newSkater(1, 1)
			w.skaters[2] = Sim.newSkater(2, 1)
			w.skaters[3] = Sim.newSkater(3, 2)
			World.placeSkater(w.skaters[1], Vector3.new(-60, 0, 30))
			World.placeSkater(w.skaters[2], Vector3.new(-60, 0, -30))
			World.placeSkater(w.skaters[3], Vector3.new(-40, 0, 30))
			w.touchHistory = table.clone(history)
			w.touch1 = history[1]
			World.placePuck(w, Vector3.new(GX - 20, 0, 0), Vector3.new(120, 0, 0))
			if sticks then
				w.stickHistory = table.clone(sticks)
			end
			for _ = 1, 120 do
				World.step(w, TICK)
				for _, e in World.drainEvents(w) do
					if e.kind == "Goal" then
						return e.scorer, e.ownGoal, e.assist
					end
				end
			end
			return nil, nil, nil
		end
		local scorer, own, assist = creditFor({ 3, 1, 2 })
		check("deflection keeps the shooter's goal, no assist", scorer == 1 and own == false and assist == nil, `{scorer} {own} {assist}`)
		local s3, _, assist3 = creditFor({ 1, 2 })
		check("clean goal keeps its assist", s3 == 1 and assist3 == 2, `{s3} {assist3}`)
		local s2, own2 = creditFor({ 3 })
		check("no own goals: a defender's own touch credits nobody", s2 == nil and own2 == false, `{s2} {own2}`)
		-- Build 32: in off a teammate's body, the shooter's goal (body touches take no credit).
		local s4, _, assist4 = creditFor({ 2, 1 }, { 1 })
		check("off a teammate's body: shooter's goal", s4 == 1 and assist4 == nil, `{s4} {assist4}`)
	end
	do
		local goals = shootPuck(Vector3.new(GX - 20, 0, 0), Vector3.new(120, 0, 0), 2)
		check("centre shot scores exactly once", goals == 1, goals)
		local other = shootPuck(Vector3.new(-GX + 20, 0, 0), Vector3.new(-120, 0, 1), 2)
		check("other net scores exactly once", other == 1, other)
		local graze = shootPuck(Vector3.new(GX - 20, 0, Config.Goal.Width / 2 + 0.2), Vector3.new(120, 0, 0), 2)
		check("near-post graze no goal", graze == 0, graze)
		local wide = shootPuck(Vector3.new(GX - 20, 0, Config.Goal.Width / 2 + 3), Vector3.new(120, 0, 0), 2)
		check("wide shot no goal", wide == 0, wide)
		local behind = shootPuck(Vector3.new(GX + 8, 0, 0), Vector3.new(-120, 0, 0), 0.25)
		check("shot into back of net no goal", behind == 0, behind)
		local inside = Vector3.new(GX + 2, 0.3, 0)
		check("backward crossing no goal", not Sim.crossedGoal(inside, Vector3.new(GX - 3, 0.3, 0), 1))
		-- Build 36: still touching the painted line is no goal; all the way past it is.
		local edge = GX + Config.Goal.LineWidth / 2 + Config.Puck.Radius
		check("puck on the line no goal", not Sim.crossedGoal(Vector3.new(GX - 2, 0.3, 0), Vector3.new(edge - 0.05, 0.3, 0), 1))
		check("puck fully over the line goal", Sim.crossedGoal(Vector3.new(GX - 2, 0.3, 0), Vector3.new(edge + 0.05, 0.3, 0), 1))
		local overBar = Config.Goal.CrossbarHeight + 2
		local high = Sim.crossedGoal(Vector3.new(GX, overBar, 0), Vector3.new(GX + 2, overBar, 0), 1)
		check("above crossbar no goal", not high)
		local w = emptyWorld()
		World.placePuck(w, Vector3.new(GX - 2, 0, 0), Vector3.new(60, 0, 0))
		local fired = 0
		w.goalsEnabled = true
		for _ = 1, 120 do
			World.step(w, TICK)
			fired += countEvents(w, "Goal")
		end
		check("goal latch holds while puck rattles in net", fired == 1, fired)
	end

	-- Dashing with the puck on the forehand carries it along instead of batting it away.
	do
		local w = emptyWorld()
		w.goalsEnabled = false
		local s = Sim.newSkater(1, 1)
		w.skaters[1] = s
		World.placeSkater(s, Vector3.new(-70, 0, 0))
		-- Stick out to the side with the forehand face pushing the puck along the direction of travel.
		local yaw = math.pi / 2 - Config.Stick.BladeAngle
		s.aimYaw, s.aimYawPrev = yaw, yaw
		s.input.aimX, s.input.aimZ, s.input.moveX = math.cos(yaw), math.sin(yaw), 1
		s.vel = Vector3.new(20, 0, 0)
		s.blade = Sim.bladeAt(s.pos, yaw, 1)
		s.bladePrev = s.blade
		local by = Sim.bladeYaw(yaw)
		local forehand = Vector3.new(math.sin(by), 0, -math.cos(by))
		World.placePuck(w, s.blade + forehand * (Config.Puck.Radius + 0.15), Vector3.new(20, 0, 0))
		for _ = 1, 60 do
			World.step(w, TICK)
		end
		s.input.sprint = true
		local worst, fastest = 0, 0
		for i = 1, 120 do
			if i == 3 then
				s.input.sprint = false
			end
			World.step(w, TICK)
			worst = math.max(worst, (w.puck.pos - s.blade).Magnitude)
			fastest = math.max(fastest, Vector3.new(w.puck.vel.X, 0, w.puck.vel.Z).Magnitude)
		end
		check("dash keeps the puck on the stick", worst < 2.5 and fastest <= Config.Skater.MaxSpeed + 1, string.format("gap %.2f, puck %.1f", worst, fastest))
	end

	-- A skater can skate in through the mouth of the net, but not through its back.
	do
		local w = emptyWorld()
		local s = Sim.newSkater(1, 1)
		w.skaters[1] = s
		World.placeSkater(s, Vector3.new(GX - 6, 0, 0))
		s.input.moveX, s.input.aimX = 1, -1
		for _ = 1, 90 do
			World.step(w, TICK)
		end
		local inside = s.pos.X > GX + 1 and s.pos.X <= GX + Config.Goal.Depth - Config.Skater.CollisionRadius + 0.01
		check("skater fits in the net", inside, string.format("%.2f", s.pos.X - GX))
		local b = Sim.newSkater(2, 2)
		local w2 = emptyWorld()
		w2.skaters[1] = b
		World.placeSkater(b, Vector3.new(GX + Config.Goal.Depth + 5, 0, 0))
		b.input.moveX, b.input.aimX = -1, 1
		for _ = 1, 90 do
			World.step(w2, TICK)
		end
		check("net back is solid", b.pos.X >= GX + Config.Goal.Depth + Config.Skater.CollisionRadius - 0.01, string.format("%.2f", b.pos.X - GX))
	end

	-- A lofted quick shot gets up to about a skater's height; a puck dropped on the net stays on top.
	do
		local w = emptyWorld()
		w.goalsEnabled = false
		local s = Sim.newSkater(1, 1)
		w.skaters[1] = s
		World.placeSkater(s, Vector3.new(-30, 0, 0))
		s.aimYaw, s.aimYawPrev = 0, 0
		s.blade = Sim.bladeAt(s.pos, 0, 1)
		s.bladePrev = s.blade
		World.placePuck(w, s.blade + Vector3.new(0.4, 0, 0))
		s.input.aimX = 1
		s.input.loft = true
		s.input.charge = true
		local top = 0
		for i = 1, 90 do
			if i == 3 then
				s.input.charge = false
			end
			World.step(w, TICK)
			top = math.max(top, w.puck.pos.Y)
		end
		check("lofted shot rises to, never over, skater height", top >= 4.8 and top <= Config.Puck.BodyHeight, string.format("%.2f", top))

		local w3 = emptyWorld()
		w3.puck.pos = Vector3.new(GX + 1.2, Config.Goal.CrossbarHeight + 3, 0)
		w3.puck.vel = Vector3.zero
		local goals = 0
		for _ = 1, 60 do
			World.step(w3, TICK)
			goals += countEvents(w3, "Goal")
		end
		local y = w3.puck.pos.Y
		check("puck dropped on the net stays on top", goals == 0 and y >= Config.Goal.CrossbarHeight - 0.1, string.format("%d %.2f", goals, y))
	end

	-- No shot can be lifted over the net: lofted charged shots and lofted stick sweeps, with the
	-- puck met anywhere from the ice up to the top of the blade, all top out under the crossbar.
	do
		local highest, worst = 0, ""
		for _, startY in { 0.2, 0.6, 1.0, 1.4, 1.6 } do
			-- Charged lofted shots of every length.
			for _, hold in { 2, 10, 30, 55 } do
				local w = emptyWorld()
				w.goalsEnabled = false
				local s = Sim.newSkater(1, 1)
				w.skaters[1] = s
				World.placeSkater(s, Vector3.new(-30, 0, 0))
				s.aimYaw, s.aimYawPrev = 0, 0
				s.blade = Sim.bladeAt(s.pos, 0, 1)
				s.bladePrev = s.blade
				World.placePuck(w, s.blade + Vector3.new(0.4, 0, 0))
				w.puck.pos = Vector3.new(w.puck.pos.X, startY, w.puck.pos.Z)
				s.input.aimX = 1
				s.input.loft = true
				s.input.charge = true
				for i = 1, 150 do
					if i == hold then
						s.input.charge = false
					end
					World.step(w, TICK)
					if w.puck.pos.Y > highest then
						highest, worst = w.puck.pos.Y, `charged y{startY} hold{hold}`
					end
				end
			end
			-- Lofted sweeps: the stick whipped round through the puck at full turn rate.
			for _, dirSign in { 1, -1 } do
				local w = emptyWorld()
				w.goalsEnabled = false
				local s = Sim.newSkater(1, 1)
				w.skaters[1] = s
				World.placeSkater(s, Vector3.new(-30, 0, 0))
				local yaw0 = -dirSign * 1.4
				s.aimYaw, s.aimYawPrev = yaw0, yaw0
				s.blade = Sim.bladeAt(s.pos, yaw0, 1)
				s.bladePrev = s.blade
				World.placePuck(w, Sim.bladeAt(s.pos, 0, 1))
				w.puck.pos = Vector3.new(w.puck.pos.X, startY, w.puck.pos.Z)
				s.input.loft = true
				for i = 1, 150 do
					local yaw = if i < 20 then yaw0 + dirSign * i * 0.15 else yaw0 + dirSign * 2.8
					s.input.aimX, s.input.aimZ = math.cos(yaw), math.sin(yaw)
					World.step(w, TICK)
					if w.puck.pos.Y > highest then
						highest, worst = w.puck.pos.Y, `sweep y{startY} dir{dirSign}`
					end
				end
			end
		end
		local top = highest + Config.Puck.Thickness / 2
		check("no shot rises over the crossbar", top <= Config.Goal.CrossbarHeight - 0.5, string.format("puck top %.2f (bar %.1f) %s", top, Config.Goal.CrossbarHeight, worst))
	end

	-- Shots of every height, speed and angle into the net never leave through the netting (a
	-- high shot used to fly out through the sloped top, and one at crossbar height slipped in
	-- over the roof). Leaving means going from inside, under the roof, to outside, behind the line.
	do
		local leaks, shots = 0, 0
		local example = ""
		for _, h in { 0, 3, 6, 7.5, 8.3, 8.8 } do
			for _, sp in { 40, 75, 105 } do
				for _, ang in { -0.4, 0, 0.25 } do
					for _, vy in { -5, 0, 8, 14 } do
						shots += 1
						local w = emptyWorld()
						local dir = Vector3.new(math.cos(ang), 0, math.sin(ang))
						local start = Vector3.new(GX - 1.5, 0, 0) - dir * 4
						World.placePuck(w, start)
						w.puck.pos = Vector3.new(start.X, Config.Puck.Thickness / 2 + h, start.Z)
						w.puck.vel = dir * sp + Vector3.new(0, vy, 0)
						for _ = 1, 120 do
							local p0 = w.puck.pos
							World.step(w, TICK)
							World.drainEvents(w)
							local p = w.puck.pos
							local d0, d1 = p0.X - GX, p.X - GX
							local half = Config.Puck.Thickness / 2
							local in0 = Sim.insideNet(d0, p0.Z) and p0.Y - half < Sim.netRoofAt(d0) - 0.1
							local in1 = Sim.insideNet(d1, p.Z) and p.Y - half < Sim.netRoofAt(d1) + 0.05
							if in0 and not in1 and d1 > 0.3 then
								leaks += 1
								example = string.format(" (h %.1f, speed %d, angle %.2f, up %d)", h, sp, ang, vy)
								break
							end
						end
					end
				end
			end
		end
		check("shots never leave through the netting", leaks == 0, string.format("%d of %d%s", leaks, shots, example))
	end

	-- Puck never leaves the rink or the ice, from many fast random shots.
	do
		local rng = Random.new(42)
		local escaped = 0
		local underIce = 0
		local hx, hz = Config.Arena.Length / 2, Config.Arena.Width / 2
		for _ = 1, 400 do
			local w = emptyWorld()
			w.goalsEnabled = false
			local dir = rng:NextNumber() * 2 * math.pi
			World.placePuck(
				w,
				Vector3.new(rng:NextNumber(-60, 60), 0, rng:NextNumber(-30, 30)),
				Vector3.new(math.cos(dir), 0, math.sin(dir)) * Config.Puck.MaxSpeed
			)
			for _ = 1, 180 do
				World.step(w, TICK)
				local p = w.puck.pos
				if math.abs(p.X) > hx or math.abs(p.Z) > hz then
					escaped += 1
				end
				if p.Y < 0 then
					underIce += 1
				end
			end
			table.clear(w.events)
		end
		check("puck stays in rink at max speed", escaped == 0, escaped)
		check("puck stays above ice", underIce == 0, underIce)
	end

	-- A swing applies at most one impulse, and misses when the puck is out of reach.
	do
		local w = emptyWorld()
		local s = Sim.newSkater(1, 1)
		w.skaters[1] = s
		World.placeSkater(s, Vector3.new(-30, 0, 0))
		-- Stick already extended and steady, puck resting just off the blade face.
		s.aimYaw, s.aimRadius = 0, 1
		s.blade = Sim.bladeAt(s.pos, 0, 1)
		s.bladePrev = s.blade
		-- Just off the backhand face, by the heel.
		local by = Sim.bladeYaw(0)
		local face = Vector3.new(-math.sin(by), 0, math.cos(by))
		local heel = s.blade - Vector3.new(math.cos(by), 0, math.sin(by)) * (Config.Stick.BladeLength / 2 - 0.4)
		World.placePuck(w, heel + face * (Config.Puck.Radius + Config.Stick.BladeThickness + 0.05))
		s.input.aimX = 1
		s.input.charge = true
		local shots = 0
		for i = 1, 90 do
			if i == 45 then
				s.input.charge = false
			end
			World.step(w, TICK)
			shots += countEvents(w, "Shot")
		end
		check("swing token fires once", shots == 1, shots)
		check("charged shot moves puck", w.puck.pos.X > s.pos.X + 15, w.puck.pos.X)

		local far = emptyWorld()
		local t = Sim.newSkater(1, 1)
		far.skaters[1] = t
		World.placeSkater(t, Vector3.new(-30, 0, 0))
		World.placePuck(far, Vector3.new(20, 0, 20))
		t.input.aimX = 1
		t.input.charge = true
		local missed = 0
		for i = 1, 60 do
			if i == 20 then
				t.input.charge = false
			end
			World.step(far, TICK)
			missed += countEvents(far, "Shot")
		end
		check("click out of reach moves nothing", missed == 0 and far.puck.vel.Magnitude < 1, missed)
	end

	-- Protocol: forged or malformed packets never decode and never throw.
	do
		local good = Protocol.encodeInput(5, { { seq = 9, moveX = 0.6, moveZ = -0.6, aimX = 0.5, aimZ = 0.5, charge = true, sprint = false } }, 1, 1)
		local phaseId, frames = Protocol.decodeInput(good, 4)
		check("valid packet decodes", phaseId == 5 and frames ~= nil and frames[1].seq == 9 and frames[1].charge)

		local bad = 0
		local garbage: { any } = { nil, 1, "x", {}, Vector3.zero, buffer.create(0), buffer.create(3), buffer.create(500) }
		for i = 1, 8 do
			local ok, id = pcall(Protocol.decodeInput, garbage[i], 4)
			if not ok or id ~= nil then
				bad += 1
			end
		end
		check("garbage rejected without error", bad == 0, bad)

		local fast = buffer.create(15)
		buffer.writeu8(fast, 0, Protocol.VERSION)
		buffer.writeu8(fast, 3, 1)
		buffer.writei8(fast, 8, 127)
		buffer.writei8(fast, 9, 127)
		check("over-length move rejected", Protocol.decodeInput(fast, 4) == nil)

		local rng = Random.new(7)
		local thrown = 0
		for _ = 1, 2000 do
			local size = rng:NextInteger(0, 80)
			local b = buffer.create(size)
			for j = 0, size - 1 do
				buffer.writeu8(b, j, rng:NextInteger(0, 255))
			end
			if not pcall(Protocol.decodeInput, b, 4) then
				thrown += 1
			end
		end
		check("fuzz never throws", thrown == 0, thrown)

		local snap = buffer.create(Protocol.SNAPSHOT_BYTES)
		Protocol.writeSnapshotHeader(snap, 77, 1234.5, 10.5, 0.3, -20.25, 100, -50)
		Protocol.writeSnapshotSkater(snap, 6, 40, -12, 31, -31, 3, 0.5, 5, 0.25, 1, 4242)
		local read = Protocol.newSnapshot()
		local ok = Protocol.readSnapshot(snap, read)
		local s6 = read.skaters[6]
		check(
			"snapshot round trip",
			ok and read.tick == 77 and read.puckX == 10.5 and s6.x == 40 and s6.ack == 4242 and s6.charging and s6.sprinting,
			Protocol.SNAPSHOT_BYTES
		)
		check("snapshot under unreliable limit", Protocol.SNAPSHOT_BYTES < 900, Protocol.SNAPSHOT_BYTES)
	end

	-- Build 54: a player's Shoot (RT / SHOOT) is only a fast forehand turn of the stick. The puck
	-- moves only by blade contact: no launch along a line, so a puck the blade never reaches
	-- stays put, and a puck on the forehand is swept off by the blade itself.
	do
		local SPIN_TICKS = math.round(Config.Stick.SpinShotTime / TICK)
		local R = Config.Puck.Radius
		local function spinWorld(yaw: number, puckOffset: (Vector3) -> Vector3)
			local w = emptyWorld()
			w.goalsEnabled = false
			local s = Sim.newSkater(1, 1)
			w.skaters[1] = s
			World.placeSkater(s, Vector3.new(-30, 0, 0))
			s.aimYaw, s.aimYawPrev = yaw, yaw
			s.blade = Sim.bladeAt(s.pos, yaw, 1)
			s.bladePrev = s.blade
			local by = Sim.bladeYaw(yaw)
			World.placePuck(w, puckOffset(Vector3.new(math.sin(by), 0, -math.cos(by))) + s.blade, Vector3.zero)
			return w, s
		end
		-- The press as Controls plays it: spin -1 (forehand) on the press frame, then the aim follows the turn.
		local function spin(w: any, s: any): (number, number)
			local yaw0 = s.aimYaw
			local hits, shots = 0, 0
			for t = 0, SPIN_TICKS + 20 do
				local aim = yaw0 - 2 * math.pi * math.min(t, SPIN_TICKS) / SPIN_TICKS
				s.input.moveX, s.input.moveZ = 0, 0
				s.input.aimX, s.input.aimZ = math.cos(aim), math.sin(aim)
				s.input.spin = if t == 0 then -1 else nil
				World.step(w, TICK)
				for _, e in World.drainEvents(w) do
					if e.kind == "Hit" then hits += 1 end
					if e.kind == "Shot" then shots += 1 end
				end
			end
			return hits, shots
		end
		local moved, touched = 0, 0
		for i = 0, 7 do
			local yaw = -math.pi + i * math.pi / 4
			-- 12 studs out on the forehand side: past the blade's reach for the whole turn.
			local w, s = spinWorld(yaw, function(fh) return fh * 12 end)
			local p0 = w.puck.pos
			local hits, shots = spin(w, s)
			if (w.puck.pos - p0).Magnitude > 0.01 or w.puck.vel.Magnitude > 0.01 then moved += 1 end
			touched += hits + shots
		end
		check("spin: a puck the blade never reaches is not moved", moved == 0 and touched == 0, `{moved} of 8 moved, {touched} touches`)
		local swept, slowest, tokenShots = 0, math.huge, 0
		for i = 0, 7 do
			local yaw = -math.pi + i * math.pi / 4
			local w, s = spinWorld(yaw, function(fh) return fh * (R + 0.12) end)
			local _, shots = spin(w, s)
			tokenShots += shots
			local v = Vector3.new(w.puck.vel.X, 0, w.puck.vel.Z).Magnitude
			local d = (Vector3.new(w.puck.pos.X, 0, w.puck.pos.Z) - Vector3.new(s.pos.X, 0, s.pos.Z)).Magnitude
			if d > 8 or v > 20 then swept += 1 end
			slowest = math.min(slowest, v)
		end
		check("spin: a puck on the forehand is swept off by contact", swept == 8, `{swept} of 8, slowest {math.round(slowest)} studs/s`)
		check("spin: one Shot report per spin that hits", tokenShots == 8, `{tokenShots} Shot events for 8 spins`)
		-- The Builds 51-53 bug: from the backhand pocket the spin shoved the puck back past the body.
		-- Spinning the forehand way it must come round and leave forward of the body.
		local behind, worst, movedBH = 0, 0, 0
		for i = 0, 15 do
			local yaw = -math.pi + i * math.pi / 8
			local w, s = spinWorld(yaw, function(fh) return -fh * (R + 0.12) end)
			local p0 = w.puck.pos
			spin(w, s)
			local d = Vector3.new(w.puck.pos.X - p0.X, 0, w.puck.pos.Z - p0.Z)
			if d.Magnitude >= 0.5 then movedBH += 1 end
			local off = if d.Magnitude < 0.5 then 0 else math.deg(math.abs((math.atan2(d.Z, d.X) - yaw + math.pi) % (2 * math.pi) - math.pi))
			worst = math.max(worst, off)
			if off > 110 then behind += 1 end
		end
		check("spin: a backhand-pocket puck never goes back past the body", behind == 0 and movedBH >= 14, `{movedBH} of 16 moved, {behind} more than 110 deg off the stick, worst {math.round(worst)} deg`)
		-- A bot's face-off draw names its line (spinYaw) and keeps the Build 51 launch: one Shot, along it.
		local drawShots, drawOff = 0, 0
		for i = 0, 7 do
			local yaw = -math.pi + i * math.pi / 4
			local line = yaw + 0.6
			local w, s = spinWorld(yaw, function(fh) return fh * (R + 0.12) end)
			for t = 0, SPIN_TICKS + 20 do
				local aim = yaw - 2 * math.pi * math.min(t, SPIN_TICKS) / SPIN_TICKS
				s.input.moveX, s.input.moveZ = 0, 0
				s.input.aimX, s.input.aimZ = math.cos(aim), math.sin(aim)
				s.input.spin = if t == 0 then -1 else nil
				s.input.spinYaw = if t == 0 then line else nil
				World.step(w, TICK)
				for _, e in World.drainEvents(w) do
					if e.kind == "Shot" then
						drawShots += 1
						local v = e.launchVel
						drawOff = math.max(drawOff, math.deg(math.abs((math.atan2(v.Z, v.X) - line + math.pi) % (2 * math.pi) - math.pi)))
					end
				end
			end
		end
		check("spin: a bot draw fires one Shot along its line", drawShots == 8 and drawOff < 25, `{drawShots} Shots for 8 draws, worst {math.round(drawOff)} deg off the line`)

		-- Build 55: the touch SHOOT turns the way Sim.shotSpinDir picks (the blade's path at the puck
		-- heading up the screen). From every pose a phone player meets (puck on either face of the
		-- blade, loose by the body, mid-dribble), for both teams' screen up: every press makes
		-- contact, a puck in front never leaves more than 90 degrees off screen up, and each press
		-- reports one Shot. (Builds 51-54, always the forehand way: 14 of 55 front pucks went back.)
		local lastYaw0 = 0
		local lastSweepOff: number?, lastPressTick, lastUpBack = nil, false, false
		local lastTurnWay = true
		local SPIN_TIME = Config.Stick.SpinShotTime
		local function touchShoot(w: any, s: any, upYaw: number, mx: number?, mz: number?): (any, number)
			local dir = Sim.shotSpinDir(s.pos, w.puck.pos, upYaw)
			local bearing = math.atan2(w.puck.pos.Z - s.pos.Z, w.puck.pos.X - s.pos.X)
			local yaw0 = s.aimYaw
			lastYaw0 = yaw0
			local shot, shots = nil, 0
			lastSweepOff, lastPressTick, lastUpBack = nil, false, false
			for t = 0, SPIN_TICKS + 30 do
				local aim = yaw0 + dir * 2 * math.pi * math.min(t, SPIN_TICKS) / SPIN_TICKS
				s.input.moveX, s.input.moveZ = mx or 0, mz or 0
				s.input.aimX, s.input.aimZ = math.cos(aim), math.sin(aim)
				s.input.spin = if t == 0 then dir else nil
				World.step(w, TICK)
				for _, e in World.drainEvents(w) do
					if e.kind == "Shot" then
						shots += 1
						if not shot then
							shot = e
							-- Build 63: the puck leaves the way the blade moves where it meets it: the
							-- turn's sweep there (perpendicular to the body-to-puck line, the spin's
							-- way round) plus the skating.
							local lp = e.launchPos
							local rx, rz = lp.X - s.pos.X, lp.Z - s.pos.Z
							local om = dir * 2 * math.pi / SPIN_TIME
							local ex, ez = -rz * om + s.vel.X, rx * om + s.vel.Z
							local v = e.launchVel
							lastSweepOff = math.deg(math.abs((math.atan2(v.Z, v.X) - math.atan2(ez, ex) + math.pi) % (2 * math.pi) - math.pi))
							lastPressTick = t == 0
							-- more than 30 degrees back past sideways (a puck dead ahead of a spinning
							-- stick goes sideways, as a real sweep sends it)
							lastUpBack = math.cos(math.atan2(v.Z, v.X) - upYaw) < -0.5
							lastTurnWay = (rx * v.Z - rz * v.X) * dir > 0
						end
					end
				end
			end
			return shot, bearing, shots
		end
		local presses, missed, frontBack, frontN, extraShots, worstFront = 0, 0, 0, 0, 0, 0
		local pressTick, upFrontN, upBack, wrongWay = 0, 0, 0, 0
		local function score(shot: any, bearing: number, shots: number, upYaw: number)
			presses += 1
			extraShots += math.max(0, shots - 1)
			if not shot then
				missed += 1
				return
			end
			-- Build 63: the strike leaves the way the blade is moving where it meets the puck (Builds
			-- 57-62 sent it along the stick's line at the press, often backwards before the turn).
			local off = lastSweepOff or 180
			frontN += 1
			worstFront = math.max(worstFront, off)
			-- measured at the puck's centre (the sim uses the blade's contact point, nearer the heel
			-- or the toe, and the skating), so up to 60 degrees is the same sweep; and it must go
			-- round the body the way the stick turns
			if off > 60 then
				frontBack += 1
			end
			if not lastTurnWay then
				wrongWay += 1
			end
			if lastPressTick then
				pressTick += 1
			end
			-- A puck in front of the body (toward screen up) never goes back down the screen.
			if math.cos(bearing - upYaw) > 0.2 then
				upFrontN += 1
				if lastUpBack then
					upBack += 1
				end
			end
		end
		for _, upYaw in { 0, math.pi } do
			for i = 0, 15 do
				for _, side in { 1, -1 } do
					local yaw = -math.pi + i * math.pi / 8
					local w, s = spinWorld(yaw, function(fh) return fh * side * (R + 0.12) end)
					local shot, b, n = touchShoot(w, s, upYaw)
					score(shot, b, n, upYaw)
				end
			end
			for i = 0, 15 do
				for _, r in { 2.4, 3.0, 3.6 } do
					local b = -math.pi + i * math.pi / 8
					local w, s = spinWorld(b + math.pi / 2, function() return Vector3.zero end)
					World.placePuck(w, s.pos + Vector3.new(math.cos(b), 0, math.sin(b)) * r, Vector3.zero)
					local shot, b0, n = touchShoot(w, s, upYaw)
					score(shot, b0, n, upYaw)
				end
			end
			for i = 0, 7 do
				for _, lean in { -0.5, 0, 0.5 } do
					local h = -math.pi + i * math.pi / 4
					local mx, mz = math.cos(h), math.sin(h)
					local w, s = spinWorld(h + lean, function(fh) return fh * (R + 0.12) end)
					for _ = 1, 40 do
						s.input.moveX, s.input.moveZ = mx, mz
						s.input.aimX, s.input.aimZ = math.cos(h + lean), math.sin(h + lean)
						World.step(w, TICK)
						World.drainEvents(w)
					end
					local shot, b, n = touchShoot(w, s, upYaw, mx, mz)
					score(shot, b, n, upYaw)
				end
			end
		end
		check("touch shoot: every press reaches the puck", missed == 0, `{presses - missed} of {presses}`)
		check("touch shoot: every strike leaves the way the blade sweeps", frontBack == 0 and wrongWay == 0 and frontN >= 200, `{frontBack} of {frontN} over 60 deg off the blade's motion, {wrongWay} the wrong way round, worst {math.round(worstFront)} deg`)
		check("touch shoot: nothing fires before the stick turns", pressTick == 0, `{pressTick} Shots on the press tick`)
		check("touch shoot: a puck in front never goes back down the screen", upBack == 0 and upFrontN >= 50, `{upBack} of {upFrontN}`)
		check("touch shoot: one Shot per press", extraShots == 0, `{extraShots} extra Shot events`)
		-- Held or mashed: a press every tick for a second starts a new turn only once the stick is
		-- IDLE again, never on top of one, and still reports at most one Shot per turn.
		do
			local w, s = spinWorld(0, function(fh) return fh * (R + 0.12) end)
			local turns, shots, wasIdle = 0, 0, true
			for _ = 1, 60 do
				s.input.moveX, s.input.moveZ = 0, 0
				s.input.aimX, s.input.aimZ = math.cos(s.aimYaw), math.sin(s.aimYaw)
				s.input.spin = 1
				World.step(w, TICK)
				if s.spinShot and wasIdle then
					turns += 1
				end
				wasIdle = s.stickState == Sim.IDLE
				for _, e in World.drainEvents(w) do
					if e.kind == "Shot" then
						shots += 1
					end
				end
			end
			check("touch shoot: mashing never stacks turns", turns >= 1 and turns <= 3 and shots <= turns, `{turns} turns, {shots} Shots in 1 s of presses`)
		end
	end

	-- Build 56: dribbling without hidden holds. The puck is moved by contact; the pocket, the heel
	-- slide and the catch only settle a puck the skater is actually carrying.
	do
		local BA = Config.Stick.BladeAngle
		local TOUCH = Config.Puck.Radius + Config.Stick.BladeThickness
		local function dribWorld()
			local w = emptyWorld()
			w.goalsEnabled = false
			local s = Sim.newSkater(1, 1)
			w.skaters[1] = s
			World.placeSkater(s, Vector3.zero)
			return w, s
		end
		local function frameOf(s)
			local y = s.aimYaw + BA
			local px, pz = math.cos(y), math.sin(y)
			return px, pz, -pz, px
		end
		local function put(w, s, along, side)
			local px, pz, rx, rz = frameOf(s)
			local off = (TOUCH + 0.005) * side
			World.placePuck(w, Vector3.new(s.blade.X + px * along + rx * off, Config.Puck.Thickness / 2, s.blade.Z + pz * along + rz * off), Vector3.zero)
		end
		local function flat(v: Vector3) return Vector3.new(v.X, 0, v.Z) end
		-- Skating straight away from a puck resting on the outer face (the body is on the other side
		-- of the blade, so nothing touches it): it should stay where it was. Build 55: up to 0.58 studs.
		local worstTow = 0
		for _, along in { -1.0, -0.3, 0.4, 1.1 } do
			local w, s = dribWorld()
			local _, _, rx, rz = frameOf(s)
			local side = if (s.pos.X - s.blade.X) * rx + (s.pos.Z - s.blade.Z) * rz > 0 then -1 else 1
			put(w, s, along, side)
			local start = w.puck.pos
			for _ = 1, 30 do
				s.input.moveX, s.input.moveZ = -rx * side, -rz * side
				s.input.aimX, s.input.aimZ = math.cos(s.aimYaw), math.sin(s.aimYaw)
				World.step(w, TICK)
			end
			worstTow = math.max(worstTow, flat(w.puck.pos - start).Magnitude)
		end
		-- Build 57: Build 46's pocket is back (the user's call: restore Build 46 puck physics), so a
		-- puck in the pocket comes along with a skater pulling away again. Reported, not checked.
		check("dribble: skating away with the puck in the pocket (Build 46 pocket, report only)", true, `worst {math.round(worstTow * 100) / 100} studs`)
		-- Turning the backhand into a resting puck: the exit speed grows with the turn, no jump.
		local speeds = {}
		for i = 0, 12 do
			local rate = 4 + i * 0.5
			local total = 0
			for _, along in { -0.6, 0.2, 0.9 } do
				local w, s = dribWorld()
				put(w, s, along, 1)
				local _, _, rx, rz = frameOf(s)
				local qx, qz = w.puck.pos.X - s.pos.X, w.puck.pos.Z - s.pos.Z
				local dir = if (-qz * rx + qx * rz) > 0 then 1 else -1
				local y = s.aimYaw
				for _ = 1, 9 do
					y += dir * rate * TICK
					s.input.aimX, s.input.aimZ = math.cos(y), math.sin(y)
					World.step(w, TICK)
				end
				s.input.aimX, s.input.aimZ = math.cos(s.aimYaw), math.sin(s.aimYaw)
				for _ = 1, 15 do World.step(w, TICK) end
				total += flat(w.puck.vel).Magnitude
			end
			table.insert(speeds, total / 3)
		end
		local worstJump = 0
		for i = 2, #speeds do
			worstJump = math.max(worstJump, speeds[i] - speeds[i - 1])
		end
		check("dribble: a harder backhand flick is a harder release, never a jump", worstJump < 6, `biggest step {math.round(worstJump * 10) / 10} studs/s per 0.5 rad/s ({math.round(speeds[1])} to {math.round(speeds[#speeds])})`)
		-- A pass glancing along a still blade slides on along the face instead of dying on it.
		local dead, n = 0, 0
		for _, speed in { 20, 35 } do
			for _, along in { -0.5, 0.3, 1.0 } do
				local w, s = dribWorld()
				local px, pz, rx, rz = frameOf(s)
				local a = math.rad(20)
				local dirx, dirz = rx * math.sin(a) + px * math.cos(a), rz * math.sin(a) + pz * math.cos(a)
				local hx, hz = s.blade.X + px * along - rx * (TOUCH + 0.02), s.blade.Z + pz * along - rz * (TOUCH + 0.02)
				World.placePuck(w, Vector3.new(hx - dirx * 3, Config.Puck.Thickness / 2, hz - dirz * 3), Vector3.new(dirx * speed, 0, dirz * speed))
				for _ = 1, 30 do
					s.input.aimX, s.input.aimZ = math.cos(s.aimYaw), math.sin(s.aimYaw)
					World.step(w, TICK)
				end
				n += 1
				if flat(w.puck.vel).Magnitude < 3 then
					dead += 1
				end
			end
		end
		-- Build 57: Build 46's catch (CatchFriction 0.85 of the slide) is back. Reported, not checked.
		check("dribble: a glancing pass on a still blade (Build 46 catch, report only)", true, `{dead} of {n} stopped on the blade`)
	end

	-- Full bot match: no errors, goals happen, nobody leaves the rink.
	do
		local w = emptyWorld()
		local brains = {}
		for slot = 1, 6 do
			local s = Sim.newSkater(slot, if slot <= 3 then 1 else 2)
			s.goalie = slot == 3 or slot == 6
			w.skaters[slot] = s
			brains[slot] = BotBrain.newState()
		end
		World.resetForFaceoff(w)
		local goals, shots, resets, outside = 0, 0, 0, 0
		local topSpeed = 0
		local pinTicks, longestPin = 0, 0
		local started = os.clock()
		local waited = 0 -- time spent yielding (so a Play-start run never hits the script timeout)
		local MINUTES = 10
		for tick = 1, 60 * 60 * MINUTES do
			if tick % 900 == 0 then
				local before = os.clock()
				task.wait()
				waited += os.clock() - before
			end
			for slot, s in w.skaters do
				BotBrain.think(w, s, if s.goalie then "Goalie" else "Field", brains[slot], TICK)
			end
			World.step(w, TICK)
			topSpeed = math.max(topSpeed, w.puck.vel.Magnitude)
			-- A slow puck right on the boards counts as pinned.
			if Sim.boardGap(w.puck.pos.X, w.puck.pos.Z) < 3 and w.puck.vel.Magnitude < 8 then
				pinTicks += 1
				longestPin = math.max(longestPin, pinTicks)
			else
				pinTicks = 0
			end
			for _, e in World.drainEvents(w) do
				if e.kind == "Goal" then
					goals += 1
					World.resetForFaceoff(w)
				elseif e.kind == "Shot" then
					shots += 1
				elseif e.kind == "Stuck" then
					resets += 1
					World.resetForFaceoff(w)
				end
			end
			for _, s in w.skaters do
				if math.abs(s.pos.X) > Config.Arena.Length / 2 or math.abs(s.pos.Z) > Config.Arena.Width / 2 then
					outside += 1
				end
			end
		end
		local msPerTick = (os.clock() - started - waited) / (60 * 60 * MINUTES) * 1000
		-- Bots only shoot with a clear lane and keep their sticks on the ice (no lifting the blade
		-- across the puck), so the count is lower than a spray-at-the-net bot would give, but
		-- every shot is a real chance.
		check(`bots shoot in {MINUTES} simulated minutes`, shots >= 5, `{shots} shots`)
		check("bots score a believable amount", goals >= 1 and goals <= 60, `{goals} goals, {resets} idle resets`)
		check("bots never pin the puck on the boards", longestPin < 60 * 10, `longest {math.round(longestPin / 6) / 10}s`)
		check("bots stay in rink", outside == 0, outside)
		check("server tick cost under 2ms", msPerTick < 2, `{math.round(msPerTick * 1000) / 1000}ms, top puck speed {math.round(topSpeed)}`)
	end


	-- Build 55: face-offs against a player's centre (slot 1, scripted: waits react seconds after the
	-- drop, skates straight at the puck, optionally dashing off the mark, and sweeps it back). The
	-- bot centre never moves before the drop, beats a slow player to it, still loses some to a
	-- quick one, and keeps on a player who won it until a bot has the puck again.
	-- Build 56: the centres stand 3.5 from the dot, with the puck already in reach of both sticks,
	-- so a quick player no longer races the bot there: they watch the puck fall and swipe the
	-- stick through it as it lands (`swipe`, the turn that sweeps the blade into the puck, started
	-- 0.05 s before it is down). Measured: at the landing they win about half, 0.1 s late none.
	do
		local CARRY = Config.Stick.BladeLength / 2 + Config.Puck.Radius + 1.2
		local function flat(v: Vector3): Vector3
			return Vector3.new(v.X, 0, v.Z)
		end
		local function faceoff(react: number, dash: boolean, swipe: boolean?): (string?, number, boolean, boolean)
			local w = World.new()
			w.controlsEnabled, w.stickHits, w.goalsEnabled = true, true, true
			local brains = {}
			for slot = 1, 6 do
				local s = Sim.newSkater(slot, if slot <= 3 then 1 else 2)
				s.goalie = slot == 3 or slot == 6
				w.skaters[slot] = s
				brains[slot] = BotBrain.newState()
				;(brains[slot] :: any).humans = { [1] = true }
			end
			World.resetForFaceoff(w)
			local human, bot = w.skaters[1], w.skaters[4]
			local start = flat(bot.pos)
			local first: string?, pre, humanHad, regained = nil, 0, false, false
			local sweeping, sweepT, sweepDir = false, 0, 0
			local swipeDir: number? = nil
			w.puckHeld = true
			for t = 1, 60 + 60 * 5 do
				if t == 60 then
					w.puckHeld = false
				end
				-- As MatchService: nobody skates during the count.
				w.controlsEnabled = not w.puckHeld
				local since = (t - 60) * TICK
				local hi = human.input
				hi.spin, hi.spinYaw, hi.lift, hi.loft, hi.charge, hi.brake, hi.sprint = nil, nil, false, false, false, false, false
				hi.moveX, hi.moveZ = 0, 0
				hi.aimX, hi.aimZ = math.cos(human.aimYaw), math.sin(human.aimYaw)
				if swipe and since >= 0 then
					-- Build 57: the centres start a puck's width apart with sticks pointed in, so a
					-- stick swung from standing never reaches the dot: the quick player skates in
					-- from the drop and swipes as the puck lands.
					local to = flat(w.puck.pos) - flat(human.pos)
					if to.Magnitude > 2.6 then
						hi.moveX, hi.moveZ = to.Unit.X, to.Unit.Z
					end
					local p = w.puck.pos
					local down = p.Y - Config.Puck.Thickness / 2
					if not swipeDir and (down <= 0.05 or (p.Y > 0 and w.puck.vel.Y < 0 and down / -w.puck.vel.Y <= 0.05)) then
						-- turn the way that moves the blade into the puck
						local bx, bz = human.blade.X - human.pos.X, human.blade.Z - human.pos.Z
						swipeDir = if -bz * (p.X - human.blade.X) + bx * (p.Z - human.blade.Z) > 0 then 1 else -1
						sweepT = 0
					end
					if swipeDir and sweepT < 0.25 then
						sweepT += TICK
						local yaw = human.aimYaw + swipeDir * 20 * TICK
						hi.aimX, hi.aimZ = math.cos(yaw), math.sin(yaw)
					end
				elseif since >= react then
					local to = flat(w.puck.pos) - flat(human.pos)
					if to.Magnitude > 2.6 then
						hi.moveX, hi.moveZ = to.Unit.X, to.Unit.Z
					end
					hi.sprint = dash and since < react + 0.1
					if not sweeping and (flat(w.puck.pos) - flat(human.blade)).Magnitude < 2 and w.puck.pos.Y < 1.2 then
						sweeping, sweepT = true, 0
						local b = math.atan2(w.puck.pos.Z - human.pos.Z, w.puck.pos.X - human.pos.X)
						sweepDir = if math.sin(math.pi - b) >= 0 then 1 else -1
					end
					local yaw = human.aimYaw
					if sweeping and sweepT < 0.25 then
						sweepT += TICK
						yaw += sweepDir * 20 * TICK
					elseif to.Magnitude > 0.1 then
						yaw = math.atan2(to.Z, to.X)
					end
					hi.aimX, hi.aimZ = math.cos(yaw), math.sin(yaw)
				end
				for slot = 2, 6 do
					local s = w.skaters[slot]
					BotBrain.think(w, s, if s.goalie then "Goalie" else "Field", brains[slot], TICK)
				end
				World.step(w, TICK)
				World.drainEvents(w)
				if t < 60 then
					pre = math.max(pre, (flat(bot.pos) - start).Magnitude)
				else
					if not first and w.touch1 then
						first = if w.touch1 <= 3 then "player" else "bots"
					end
					local best, bestD = nil, CARRY
					for _, s in w.skaters do
						local d = (flat(w.puck.pos) - flat(s.blade)).Magnitude
						if d < bestD then
							best, bestD = s, d
						end
					end
					if best and best.team == 1 then
						humanHad = true
					elseif best and humanHad then
						regained = true
					end
				end
			end
			return first, pre, humanHad, regained
		end
		local slowWins, quickWins, pre, had, back = 0, 0, 0, 0, 0
		for _ = 1, 8 do
			local f1, p1 = faceoff(0.4, false)
			local f2, p2, h2, r2 = faceoff(0, false, true)
			if f1 == "bots" then
				slowWins += 1
			end
			if f2 == "bots" then
				quickWins += 1
			end
			if f2 == "player" and h2 then
				had += 1
				if r2 then
					back += 1
				end
			end
			pre = math.max(pre, p1, p2)
			task.wait()
		end
		check("face-off: the bot centre stays put until the drop", pre < 0.05, `moved {math.round(pre * 100) / 100} studs during the count`)
		check("face-off: the bot beats a slow player to the puck", slowWins >= 6, `{slowWins} of 8 (player 0.4 s, no dash)`)
		check("face-off: a quick player can still win it", quickWins <= 4, `bot first {quickWins} of 8 (player swipes as the puck lands)`)
		check("face-off: bots get the puck back off a player who won it", had == 0 or back >= math.ceil(had / 2), `{back} of {had} within 5 s`)
	end

	-- Build 55: a full pond (16 skaters, 40 pucks, each puck its own world sharing the skaters, as
	-- PondService steps it) fits well inside a 60 Hz tick. Every puck world used to test every
	-- skater's stick four times a tick: 14.3 ms a tick (budget 16.7); now only skaters in reach.
	do
		local PL = require(shared.PondLayout)
		local L = PL.LAYOUT
		local w = World.new()
		w.layout = L
		w.controlsEnabled, w.stickHits, w.goalsEnabled = true, true, true
		local outer = Sim.useLayout(L)
		for i = 1, 16 do
			local s = Sim.newSkater(i, 1)
			World.placeSkater(s, PL.SPAWN + Vector3.new(math.cos(i * 2.4) * 40, 0, math.sin(i * 2.4) * 30))
			w.skaters[i] = s
		end
		local worlds = { w }
		World.placePuck(w, PL.OPEN_PUCK)
		for k = 2, 40 do
			local pw = World.new()
			pw.layout = L
			pw.skaters = w.skaters
			pw.controlsEnabled, pw.stickHits, pw.goalsEnabled = true, true, true
			World.placePuck(pw, PL.SPAWN + Vector3.new(math.cos(k * 1.3) * 45, 0, math.sin(k * 1.3) * 35))
			pw.puck.vel = Vector3.new(math.cos(k) * 20, 0, math.sin(k) * 20)
			worlds[k] = pw
		end
		Sim.useLayout(outer)
		local started = os.clock()
		local TICKS = 120
		for t = 1, TICKS do
			for i, s in w.skaters do
				local a = t * 0.02 + i
				s.input.moveX, s.input.moveZ = math.cos(a), math.sin(a)
				s.input.aimX, s.input.aimZ = math.cos(a * 3), math.sin(a * 3)
			end
			World.step(w, TICK)
			for k = 2, #worlds do
				local pw = worlds[k]
				pw.tick += 1
				pw.time += TICK
				World.stepPuck(pw, TICK)
			end
			local o = Sim.useLayout(L)
			World.collidePucks(worlds)
			Sim.useLayout(o)
			for _, pw in worlds do
				World.drainEvents(pw)
			end
		end
		local ms = (os.clock() - started) / TICKS * 1000
		check("pond: a full pond steps well inside a tick", ms < 6, `{math.round(ms * 100) / 100} ms a tick for 16 skaters and 40 pucks (budget 16.7)`)
	end
	return out
end

return SimTests
