--!strict
-- Server entry: owns the arenas (Build 58: several matches at once, Systems/Arena), runs the
-- fixed-step loop, validates input, routes each player to one arena.
-- A client can only ever influence the game by sending stick and skate intent.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

Players.CharacterAutoLoads = false

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("GameConfig"))
local Protocol = require(Shared:WaitForChild("Protocol"))

local Systems = script.Parent:WaitForChild("Systems")
local SecurityService = require(Systems:WaitForChild("SecurityService"))
local StoreService = require(Systems:WaitForChild("StoreService"))
local TeamService = require(Systems:WaitForChild("TeamService"))
local Arena = require(Systems:WaitForChild("Arena")) -- Build 58: several matches per server
local PlayerData = require(script.Parent:WaitForChild("Data"):WaitForChild("PlayerData"))
local RankingService = require(Systems:WaitForChild("RankingService"))
local BadgeService = require(Systems:WaitForChild("BadgeService"))
local CodeService = require(Systems:WaitForChild("CodeService")) -- Build 46: redeem codes
local PondService = require(Systems:WaitForChild("PondService"))
local SeasonService = require(Systems:WaitForChild("SeasonService"))
local PartyService = require(Systems:WaitForChild("PartyService"))
local Analytics = require(Systems:WaitForChild("Analytics")) -- Build 51: funnels and economy
local Catalog = require(Shared:WaitForChild("Catalog"))

local SEC = Config.Security
local TICK = Config.Tick
local MAX_STEPS_PER_FRAME = 4

local remotes = Instance.new("Folder")
remotes.Name = "Remotes"
local function makeRemote(name: string, class: string): any
	local remote = Instance.new(class)
	remote.Name = name
	remote.Parent = remotes
	return remote
end
local InputRemote = makeRemote(Protocol.Remotes.Input, "UnreliableRemoteEvent")
local SnapshotRemote = makeRemote(Protocol.Remotes.Snapshot, "UnreliableRemoteEvent")
local CueRemote = makeRemote(Protocol.Remotes.Cue, "UnreliableRemoteEvent")
local StateRemote = makeRemote(Protocol.Remotes.State, "RemoteEvent")
local GoalRemote = makeRemote(Protocol.Remotes.Goal, "RemoteEvent")
local ActionRemote = makeRemote(Protocol.Remotes.Action, "RemoteEvent")
local ProfileRemote = makeRemote(Protocol.Remotes.Profile, "RemoteEvent")
local ShopRemote = makeRemote(Protocol.Remotes.Shop, "RemoteEvent")
local RewardRemote = makeRemote(Protocol.Remotes.Reward, "RemoteEvent")
local NoticeRemote = makeRemote(Protocol.Remotes.Notice, "RemoteEvent")
local RankingsRemote = makeRemote(Protocol.Remotes.Rankings, "RemoteEvent")
local PondSnapshotRemote = makeRemote(Protocol.Remotes.PondSnapshot, "UnreliableRemoteEvent")
local PondCueRemote = makeRemote(Protocol.Remotes.PondCue, "UnreliableRemoteEvent")
local PondEventRemote = makeRemote(Protocol.Remotes.PondEvent, "RemoteEvent")
local IdleRemote = makeRemote(Protocol.Remotes.Idle, "RemoteEvent")
local PartyRemote = makeRemote(Protocol.Remotes.Party, "RemoteEvent")
remotes.Parent = ReplicatedStorage

-- Build 58: the server runs several matches at once ("arenas", Systems/Arena). Arena 1 is the
-- pond arena (the casual pond 3v3 on the shared pond's big rink, its bot match always running);
-- up to Config.Match.MaxRankedArenas ranked arenas open as players need them and close when empty.
-- arenaOf: the arena each player plays in or waits for; nobody listed watches arena 1 (the menu
-- and the pond see the pond arena's match through its boards, as before Build 58).
local nets: { [Player]: any } = {}
local helloed: { [Player]: boolean } = {}
local tutorialStarted: { [Player]: number } = {}
local arenas: { any } = {}
local arenaOf: { [Player]: any } = {}
local nextArenaId = 1

local function homeArena(): any
	return arenas[1]
end

local function audience(arena: any): { Player }
	local list = {}
	local home = arena == arenas[1]
	for _, player in Players:GetPlayers() do
		local at = arenaOf[player]
		if at == arena or (home and at == nil) then
			table.insert(list, player)
		end
	end
	return list
end

local deps = {
	remotes = {
		State = StateRemote,
		Snapshot = SnapshotRemote,
		Goal = GoalRemote,
		Cue = CueRemote,
		Notice = NoticeRemote,
		Reward = RewardRemote,
		Idle = IdleRemote,
	},
	nets = nets,
	helloed = helloed,
	audience = audience,
	onLobby = function(player: Player, arena: any)
		if arenaOf[player] == arena then
			arenaOf[player] = nil
			-- Back on the pond arena's feed, which the menu shows.
			StateRemote:FireClient(player, homeArena().statePayload())
		end
	end,
}

local function openArena(kind: string): any
	local startTick = if arenas[1] then arenas[1].world.tick else 0
	local arena = Arena.new(nextArenaId, kind, deps, startTick)
	nextArenaId += 1
	table.insert(arenas, arena)
	return arena
end
openArena("Pond")

-- Out of whatever arena they were in (a loss mid-match, as LEAVE always was).
local function leaveArena(player: Player, moving: boolean?)
	local arena = arenaOf[player]
	if arena then
		arenaOf[player] = nil
		arena.leave(player)
		-- Back on the pond arena's feed (the menu, the pond); not when going straight to another arena.
		if not moving then
			StateRemote:FireClient(player, homeArena().statePayload())
		end
	end
end

-- Build 58: where a ranked PLAY goes. The fullest ranked match with a free seat (players play
-- together instead of spreading out over bot games); else a new arena, if the server has room for
-- one (it waits Config.Match.QueueSeconds for others before the face-off); else the line of the
-- match that ends soonest.
local function rankedArenaFor(player: Player): any
	local current = arenaOf[player]
	if current and current.kind == "Ranked" then
		return current
	end
	-- Build 58 review: party mates play together: the arena a mate is in (its line, if it is full).
	for _, mate in PartyService.matesOf(player) do
		local at = arenaOf[mate]
		if at and at.kind == "Ranked" then
			return at
		end
	end
	local best, bestHumans = nil, -1
	local ranked = 0
	for _, arena in arenas do
		if arena.kind == "Ranked" then
			ranked += 1
			if arena.hasRoom() and arena.humans() > bestHumans then
				best, bestHumans = arena, arena.humans()
			end
		end
	end
	if best then
		return best
	end
	if ranked < Config.Match.MaxRankedArenas then
		return openArena("Ranked")
	end
	local soonest, left = nil, math.huge
	for _, arena in arenas do
		if arena.kind == "Ranked" and arena.secondsLeft() < left then
			soonest, left = arena, arena.secondsLeft()
		end
	end
	return soonest
end

local function forfeitAnywhere(player: Player)
	for _, arena in arenas do
		arena.forfeit(player)
	end
end

local function publishFor(player: Player)
	local arena = arenaOf[player]
	if arena then
		arena.publish()
	end
end

TeamService.setLookProvider(PlayerData.look)
PartyService.init(PartyRemote, PlayerData.look)
TeamService.setMatesProvider(PartyService.matesOf)
TeamService.setMatchesProvider(function(player: Player): number
	local stats = PlayerData.stats(player)
	return if stats then stats.matches or 0 else math.huge
end)
PondService.init({ snapshot = PondSnapshotRemote, cue = PondCueRemote, event = PondEventRemote }, PlayerData.look)
RankingService.init(RankingsRemote)

SeasonService.init()
StoreService.init(function(player: Player, item: string, coins: number)
	Analytics.shopStep(player, 3, "Robux", "box")
	if player.Parent then
		RewardRemote:FireClient(player, { box = true, item = if item ~= "" then item else nil, coins = coins })
		publishFor(player)
	end
end, function(player: Player, coins: number)
	Analytics.shopStep(player, 3, "Robux", "coins")
	if player.Parent then
		RewardRemote:FireClient(player, { coinPack = true, coins = coins })
	end
end, function(player: Player, itemId: string, refund: number)
	local bought = Catalog.ById[itemId]
	Analytics.shopStep(player, 3, "Robux", if bought then bought.kind else "item")
	if player.Parent then
		local item = Catalog.ById[itemId]
		local name = if item then item.name else "item"
		NoticeRemote:FireClient(player, if refund > 0 then `You already had {name}, so you got {refund} coins instead.` else `Bought {name}!`, true)
		publishFor(player)
		PondService.refreshRoster()
	end
end, function(player: Player, given: { string }, refund: number)
	-- Build 64: the Starter Pack (coins, plus its items worn straight away).
	Analytics.shopStep(player, 3, "Robux", "starter")
	if player.Parent then
		RewardRemote:FireClient(player, { coinPack = true, coins = Config.StarterPack.Coins + refund })
		NoticeRemote:FireClient(player, if refund > 0
			then `Starter Pack unlocked! You already had some of it, so you got {refund} more coins.`
			else "Starter Pack unlocked! Your new gear is on.", true)
		publishFor(player)
		PondService.refreshRoster()
	end
end)
BadgeService.init()
PlayerData.setCoinLogger(Analytics.coins)
PlayerData.init(ProfileRemote, function(player: Player)
	Analytics.loaded(player, PlayerData.peek(player))
	SeasonService.onLoaded(player)
	BadgeService.check(player)
	local arena = arenaOf[player] or homeArena()
	arena.publish()
end)
PlayerData.setBeforeLeave(forfeitAnywhere)

ShopRemote.OnServerEvent:Connect(function(player: Player, verb: any, a: any, b: any)
	if not SecurityService.allowAction(player) then
		return
	end
	if typeof(verb) ~= "string" then
		SecurityService.violation(player)
		return
	end
	if verb == "Buy" then
		local item = if type(a) == "string" then Catalog.ById[a] else nil
		local kind = if item then item.kind else "item"
		if item then -- junk ids don't count as a tap on a real item
			Analytics.shopStep(player, 2, "Coins", kind)
		end
		local ok, message = PlayerData.buy(player, a)
		if ok then
			Analytics.shopStep(player, 3, "Coins", kind)
		end
		NoticeRemote:FireClient(player, message, ok)
		if ok then
			publishFor(player)
		end
	elseif verb == "Equip" then
		if (a == "skin" or a == "hairColor" or (type(a) == "string" and table.find(Catalog.Kinds, a) ~= nil)) and PlayerData.equip(player, a, b) then
			publishFor(player)
			PondService.refreshRoster()
			PartyService.refresh(player)
		end
	elseif verb == "Settings" then
		PlayerData.setSettings(player, a)
	elseif verb == "ClaimChallenge" then
		-- Build 32: a finished daily challenge is collected from the menu (validated and paid
		-- once in PlayerData); the reply drives the "+200" pop on the card.
		local ok, amount, unit = PlayerData.claimChallenge(player, a)
		RewardRemote:FireClient(player, { challenge = true, ok = ok, id = if type(a) == "string" then a else nil, amount = amount, unit = unit })
	elseif verb == "SkipTier" then
		-- Build 60: a season-pass tier for coins (PlayerData.skipTier checks the season, tier and coins).
		local ok, message = PlayerData.skipTier(player)
		NoticeRemote:FireClient(player, message, ok)
		if ok then
			publishFor(player)
			PondService.refreshRoster()
			BadgeService.check(player)
		end
	elseif verb == "Redeem" then
		-- Build 46: a code from Settings -> REDEEM (CodeService validates, rate-limits and pays).
		-- Build 52: tagged "redeem" so the answer shows on that tab.
		local ok, message = CodeService.redeem(player, a)
		NoticeRemote:FireClient(player, message, ok, "redeem")
		if ok then
			RewardRemote:FireClient(player, { code = true })
			BadgeService.check(player)
		end
	elseif verb == "OpenBox" then
		-- Build 34: the server decides whether the Robux prompt may open (StoreService).
		local ok, message = StoreService.promptBox(player)
		if ok then
			Analytics.shopStep(player, 2, "Robux", "box")
		end
		if not ok and message ~= "" then
			NoticeRemote:FireClient(player, message, false)
		end
	elseif verb == "BuyCoins" then
		-- Build 35: a coin pack (a Config.CoinPacks key); StoreService validates it.
		local ok, message = StoreService.promptCoins(player, if type(a) == "string" and #a <= 16 then a else nil)
		if ok then
			Analytics.shopStep(player, 2, "Robux", "coins")
		end
		if not ok and message ~= "" then
			NoticeRemote:FireClient(player, message, false)
		end
	elseif verb == "BuyStarter" then
		-- Build 64: the one-time Starter Pack; StoreService and PlayerData decide.
		local ok, message = StoreService.promptStarter(player)
		if ok then
			Analytics.shopStep(player, 2, "Robux", "starter")
		end
		if not ok and message ~= "" then
			NoticeRemote:FireClient(player, message, false)
		end
	elseif verb == "BuyRobux" then
		-- Build 43: a shop item for Robux (an item id); StoreService validates it.
		local ok, message = StoreService.promptItem(player, if type(a) == "string" and #a <= 32 then a else nil)
		if ok then
			local item = Catalog.ById[a]
			Analytics.shopStep(player, 2, "Robux", if item then item.kind else "item")
		end
		if not ok and message ~= "" then
			NoticeRemote:FireClient(player, message, false)
		end
	else
		SecurityService.violation(player)
	end
end)

InputRemote.OnServerEvent:Connect(function(player: Player, packet: any)
	if not SecurityService.allowPacket(player) then
		return
	end
	if not nets[player] then
		return
	end
	local phaseId, frames = Protocol.decodeInput(packet, SEC.MaxFramesPerPacket)
	if not phaseId or not frames then
		SecurityService.violation(player)
		return
	end
	if PondService.has(player) then
		PondService.queueFrames(player, frames)
		return
	end
	local arena = arenaOf[player]
	if arena then
		arena.queueFrames(player, phaseId, frames)
	end
end)

ActionRemote.OnServerEvent:Connect(function(player: Player, action: any)
	if not SecurityService.allowAction(player) then
		return
	end
	if typeof(action) ~= "string" or not Protocol.Actions[action] then
		SecurityService.violation(player)
		return
	end
	if action == "Hello" then
		helloed[player] = true
		Analytics.clientReady(player)
		StateRemote:FireClient(player, (arenaOf[player] or homeArena()).statePayload())
		PlayerData.push(player)
	elseif action == "Play" or action == "PlayPond" then
		PondService.leave(player)
		-- Build 58: the pond's queue ring plays the pond arena; PLAY a ranked arena.
		local target = if action == "PlayPond" then homeArena() else rankedArenaFor(player)
		local current = arenaOf[player]
		if current and current ~= target then
			leaveArena(player, true)
		end
		local wasIn = arenaOf[player] == target and target.has(player)
		arenaOf[player] = target
		target.play(player, action)
		if not wasIn then
			PartyService.follow(player, action)
		end
	elseif action == "Leave" then
		leaveArena(player)
	elseif action == "TutorialStart" then
		tutorialStarted[player] = os.clock()
		local data = PlayerData.peek(player)
		Analytics.firstMode(player, "Tutorial")
		Analytics.tutorialStarted(player, data ~= nil and data.tutorialDone ~= true)
	elseif action == "TutorialDone" then
		local started = tutorialStarted[player]
		if started and os.clock() - started >= Config.Tutorial.MinSeconds then
			tutorialStarted[player] = nil
			local paid, coins = PlayerData.finishTutorial(player)
			if paid then
				Analytics.tutorialFinished(player)
				RewardRemote:FireClient(player, { tutorial = true, item = Config.Tutorial.RewardItem, coins = coins })
				PondService.refreshRoster()
			end
		end
	elseif action == "ClaimLogin" then
		local ok, coins, day, reason = PlayerData.claimLogin(player)
		RewardRemote:FireClient(player, { login = true, ok = ok, coins = coins, day = day, reason = if ok then nil else reason })
	elseif action == "StillHere" then
		local net = nets[player]
		if net then
			net.active = true
		end
	elseif action == "Again" then
		local arena = arenaOf[player]
		if arena then
			arena.again(player)
		end
	elseif action == "SkipReplay" then
		local arena = arenaOf[player]
		if arena then
			arena.skipReplay(player)
		end
	elseif action == "Pond" then
		leaveArena(player)
		PondService.join(player)
		Analytics.firstMode(player, "Pond")
		Analytics.played(player)
	elseif action == "LeavePond" then
		PondService.leave(player)
	elseif action == "PondPuck" then
		PondService.addPuck(player)
	elseif action == "ShopOpen" then
		Analytics.shopOpened(player)
	elseif action == "TutorialSkip" then
		tutorialStarted[player] = nil
		Analytics.tutorialSkipped(player)
	elseif string.sub(action, 1, 12) == "TutorialStep" then
		Analytics.tutorialDrill(player, tonumber(string.sub(action, 13)) or 0)
	end
end)

local function onPlayerAdded(player: Player)
	SecurityService.add(player)
	nets[player] = { queue = {}, lastSeq = 0, ack = 0, repeated = 0, active = false, idle = 0, warned = 0 }
end
Players.PlayerAdded:Connect(onPlayerAdded)
for _, player in Players:GetPlayers() do
	onPlayerAdded(player)
end

Players.PlayerRemoving:Connect(function(player: Player)
	local arena = arenaOf[player]
	arenaOf[player] = nil
	if arena then
		arena.leave(player)
	end
	for _, other in arenas do
		other.forget(player)
	end
	SecurityService.remove(player)
	CodeService.forget(player)
	nets[player] = nil
	helloed[player] = nil
	tutorialStarted[player] = nil
end)

local accumulator = 0
local stateTime = 0
local IS_STUDIO = RunService:IsStudio()

-- Studio only: the debug attributes act on every arena someone plays in (or the pond arena).
local function studioDebug()
	local targets = {}
	for _, arena in arenas do
		if arena.humans() > 0 then
			table.insert(targets, arena)
		end
	end
	if #targets == 0 then
		targets = { homeArena() }
	end
	local slot = workspace:GetAttribute("DebugGoal")
	if type(slot) == "number" then
		workspace:SetAttribute("DebugGoal", nil)
		for _, arena in targets do
			arena.debugGoal(slot)
		end
	end
	local clock = workspace:GetAttribute("DebugClock")
	if type(clock) == "number" then
		workspace:SetAttribute("DebugClock", nil)
		for _, arena in targets do
			arena.debugClock(clock)
		end
	end
	if workspace:GetAttribute("DebugProbe") then
		workspace:SetAttribute("DebugProbe", nil)
		local list, recs = {}, {}
		for _, arena in arenas do
			table.insert(list, arena.probe())
		end
		for _, p in Players:GetPlayers() do
			local st = PlayerData.stats(p)
			local data = PlayerData.peek(p)
			local at = arenaOf[p]
			recs[p.Name] = {
				arena = if at then at.id else nil,
				slot = if at then at.slotOf(p) else nil,
				rec = if at then at.participation(p.UserId) else nil,
				stats = if st then { m = st.matches, w = st.wins, l = st.losses } else nil,
				elo = if data then data.elo else nil,
				queued = nets[p] and nets[p].queued,
				playedTicks = nets[p] and nets[p].playedTicks,
			}
		end
		workspace:SetAttribute("DebugProbeOut", game:GetService("HttpService"):JSONEncode({ arenas = list, players = recs }))
	end
end

local function fixedStep()
	if IS_STUDIO then
		studioDebug()
	end
	for _, arena in arenas do
		arena.step(stateTime)
	end
	if IS_STUDIO then
		local hold = workspace:GetAttribute("DebugHoldClock")
		if type(hold) == "number" then
			for _, arena in arenas do
				if arena.humans() > 0 then
					arena.debugClock(hold, true)
				end
			end
		end
	end
	-- Build 58 review: a player in a ranked match's line moves to a free seat in another ranked match
	-- (or a new one) as soon as there is one, instead of watching until their match ends.
	if arenas[1].world.tick % 30 == 0 then
		for _, arena in table.clone(arenas) do
			if arena.kind == "Ranked" then
				for _, player in arena.waitingPlayers() do
					if not player.Parent then
						continue
					end
					-- A party mate already plays here: keep waiting with them, not in another match.
					local withMate = false
					for _, mate in PartyService.matesOf(player) do
						if arena.slotOf(mate) then
							withMate = true
						end
					end
					if withMate then
						continue
					end
					local target, ranked = nil, 0
					for _, other in arenas do
						if other.kind == "Ranked" then
							ranked += 1
							if other ~= arena and other.hasRoom() and (target == nil or other.humans() > target.humans()) then
								target = other
							end
						end
					end
					if not target and ranked < Config.Match.MaxRankedArenas then
						target = openArena("Ranked")
					end
					if not target then
						break
					end
					leaveArena(player, true)
					arenaOf[player] = target
					if target.play(player, "Play") then
						target.seatedFromLine(player)
					end
				end
			end
		end
	end
	-- Build 58: a ranked arena nobody is in closes (the pond arena always stays).
	for i = #arenas, 2, -1 do
		local arena = arenas[i]
		if arena.empty() then
			local used = false
			for _, at in arenaOf do
				if at == arena then
					used = true
					break
				end
			end
			if not used then
				table.remove(arenas, i)
			end
		end
	end
	local home = homeArena()
	-- Build 57: the pond game's players keep seeing the pond round the big rink (PondService watchers).
	if home.world.tick % 30 == 0 then
		local watch = {}
		for slot = 1, Protocol.SLOTS do
			local p = home.team.playerIn(slot)
			if p then
				table.insert(watch, p)
			end
		end
		PondService.setWatchers(watch)
	end
	PondService.step(stateTime)
end

RunService.Heartbeat:Connect(function(dt: number)
	accumulator = math.min(accumulator + dt, TICK * MAX_STEPS_PER_FRAME)
	local now = workspace:GetServerTimeNow()
	while accumulator >= TICK do
		accumulator -= TICK
		stateTime = now - accumulator
		fixedStep()
	end
end)

print(`[PuckPals] server {Config.Version} build {Config.Build} ready`)
