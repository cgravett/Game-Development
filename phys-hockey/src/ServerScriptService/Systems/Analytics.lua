--!strict
-- Build 51: the game's analytics (vault "Analytics and Funnels" and "Measuring Onboarding -
-- Funnels, Drop-off and A-B Tests"). Server only. Every call is wrapped, so analytics can never
-- break play. Results show in Creator Hub > Analytics for the PUBLISHED game, a day or so later;
-- Studio sends nothing (set the workspace attribute AnalyticsDebug = true in Studio to print each
-- event instead).
--
-- What it logs:
--   Onboarding funnel (one-time; brand-new players only = no matches and no tutorial at load):
--     1 Loaded, 2 ClientReady, 3 FirstPlay (tutorial, practice queue, match or pond),
--     4 FirstMatchJoined, 5 FirstMatchFinished
--   "Tutorial" funnel (one-time; the first run of the drills only):
--     1 Started, 2-6 a drill done (Skate, Dash, Swing, Dribble, Pass), 7 Finished (Shoot done,
--     reward paid on the server)
--   "Shop" funnel (recurring; a new session id per shop visit):
--     1 Opened, 2 BuyTapped, 3 Bought (fields: currency Coins/Robux, item kind)
--   Economy: every coin change (PlayerData's coin logger), currency "Coins"
--   "NewPlayerMatch" funnel (Build 52; one-time; brand-new players only, from the server's own
--     match sim): 1 Joined, 2 PuckTouch, 3 Shot, 4 Goal. Each step implies the one before (a
--     goal is a shot, a shot is a touch), so a later step logs any earlier ones first.
--   Custom (counted per player, sent once a minute): MatchFinished (Win/Loss/Tie),
--     NewPlayerMinute10 (a brand-new player still here 10 minutes after loading),
--     TutorialSkipped (field: the last tutorial step reached),
--     Build 52: SessionStart (New/Returning), NewPlayerFirstMode (the first thing a brand-new
--     player picked: Tutorial, Match, PondMatch or Pond; the paths branch, so a custom event,
--     not a funnel). Practice runs on the client only, so the server can't log it.
--
-- Rules kept: no user ids, timestamps or free text in custom fields (only small fixed sets);
-- steps only move forward; client-reported steps are checked here (in order, after a start).
-- Never rename a step: a renamed step splits the dashboard. Add a new funnel name instead.

local AnalyticsService = game:GetService("AnalyticsService")
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

assert(RunService:IsServer(), "Analytics is server-only")

local Analytics = {}

local IS_STUDIO = RunService:IsStudio()
local ONBOARDING = { "Loaded", "ClientReady", "FirstPlay", "FirstMatchJoined", "FirstMatchFinished" }
local TUTORIAL = { "Started", "Skate", "Dash", "Swing", "Dribble", "Pass", "Finished" }
local SHOP = { "Opened", "BuyTapped", "Bought" }
local NEW_MATCH = { "Joined", "PuckTouch", "Shot", "Goal" } -- Build 52
local MINUTE10 = 600
local SHOP_VISIT_GAP = 3 -- the shop reopened within this many seconds is the same visit
local SHOP_SESSION_IDLE = 600 -- a buy this long after the last shop open starts a new visit
local FLUSH_SECONDS = 60

local FIELD_KEYS = {
	Enum.AnalyticsCustomFieldKeys.CustomField01.Name,
	Enum.AnalyticsCustomFieldKeys.CustomField02.Name,
	Enum.AnalyticsCustomFieldKeys.CustomField03.Name,
}

type State = {
	isNew: boolean?, -- nil until the profile has loaded
	ready: boolean, -- the client said Hello
	onboard: number, -- last onboarding step logged
	tutorialOn: boolean, -- a first run of the drills is under way
	tutorial: number, -- last tutorial step logged
	shop: string?, -- this shop visit's session id
	shopAt: number, -- os.clock of the last shop open
	newMatch: number, -- Build 52: last NewPlayerMatch step logged
	mode: boolean, -- Build 52: the first mode has been logged
	counts: { [string]: { name: string, value: number, fields: { string }? } },
}

local states: { [Player]: State } = {}

local function debugOn(): boolean
	return IS_STUDIO and workspace:GetAttribute("AnalyticsDebug") == true
end

local function safe(what: string, fn: () -> ())
	if IS_STUDIO then
		if debugOn() then
			print("[Analytics]", what)
		end
		return -- Studio sends nothing; keep the output clean
	end
	local ok, err = pcall(fn)
	if not ok then
		warn("[Analytics]", what, err)
	end
end

local function toFields(values: { string }?): { [string]: string }?
	if not values then
		return nil
	end
	local out = {}
	for i = 1, math.min(#values, 3) do
		out[FIELD_KEYS[i]] = tostring(values[i])
	end
	return out
end

local function state(player: Player): State
	local s = states[player]
	if not s then
		s = { isNew = nil, ready = false, onboard = 0, tutorialOn = false, tutorial = 0, shop = nil, shopAt = -math.huge, newMatch = 0, mode = false, counts = {} }
		-- A player who has left (a receipt finishing late) gets a throwaway state: storing it
		-- would keep the Player alive and flush counts for someone gone.
		if player.Parent then
			states[player] = s
		end
	end
	return s
end

local function onboard(player: Player, step: number)
	local s = state(player)
	if s.isNew ~= true or step <= s.onboard or not ONBOARDING[step] then
		return
	end
	s.onboard = step
	safe(`onboarding {step} {ONBOARDING[step]} ({player.Name})`, function()
		AnalyticsService:LogOnboardingFunnelStepEvent(player, step, ONBOARDING[step])
	end)
end

local function count(player: Player, name: string, fields: { string }?)
	local s = state(player)
	local key = name .. "|" .. table.concat(fields or {}, "|")
	local entry = s.counts[key]
	if entry then
		entry.value += 1
	else
		s.counts[key] = { name = name, value = 1, fields = fields }
	end
end

local function flush(player: Player)
	local s = states[player]
	if not s then
		return
	end
	local counts = s.counts
	s.counts = {}
	for _, e in counts do
		safe(`custom {e.name} x{e.value} ({player.Name})`, function()
			AnalyticsService:LogCustomEvent(player, e.name, e.value, toFields(e.fields))
		end)
	end
end

-- The profile has loaded. `data` is PlayerData.peek's read-only table.
function Analytics.loaded(player: Player, data: { [string]: any }?)
	local s = state(player)
	if s.isNew ~= nil or not data then
		return
	end
	local stats = data.stats
	local matches = if type(stats) == "table" then stats.matches or 0 else 0
	s.isNew = matches == 0 and data.tutorialDone ~= true
	count(player, "SessionStart", { if s.isNew then "New" else "Returning" })
	if not s.isNew then
		return
	end
	onboard(player, 1)
	if s.ready then
		onboard(player, 2)
	end
	task.delay(MINUTE10, function()
		if player.Parent and states[player] then
			count(player, "NewPlayerMinute10")
		end
	end)
end

-- The client finished loading (its "Hello").
function Analytics.clientReady(player: Player)
	local s = state(player)
	s.ready = true
	onboard(player, 2)
end

-- Any first step onto the ice: the drills, a match, practice or the pond.
function Analytics.played(player: Player)
	onboard(player, 3)
end

-- Build 52: NewPlayerMatch step `step` (1-4), logging any earlier steps first. Brand-new players
-- only; cheap (no web call) once logged or for anyone else, so it can be called per touch.
function Analytics.newMatchStep(player: Player, step: number)
	local s = states[player]
	if not s or s.isNew ~= true or step <= s.newMatch or not NEW_MATCH[step] then
		return
	end
	for st = s.newMatch + 1, step do
		s.newMatch = st
		safe(`newmatch {st} {NEW_MATCH[st]} ({player.Name})`, function()
			AnalyticsService:LogFunnelStepEvent(player, "NewPlayerMatch", nil, st, NEW_MATCH[st])
		end)
	end
end

-- Build 52: the first mode a brand-new player picked (Tutorial, Match, PondMatch or Pond).
function Analytics.firstMode(player: Player, mode: string)
	local s = state(player)
	if s.isNew ~= true or s.mode then
		return
	end
	s.mode = true
	count(player, "NewPlayerFirstMode", { mode })
end

-- Joined a match (took a seat on a team).
function Analytics.matchJoined(player: Player)
	onboard(player, 3)
	onboard(player, 4)
	Analytics.newMatchStep(player, 1)
end

-- A match ended with this player on the ice. `outcome`: "Win", "Loss" or "Tie".
function Analytics.matchFinished(player: Player, outcome: string)
	onboard(player, 5)
	count(player, "MatchFinished", { outcome })
end

-- The drills started. `firstRun`: the tutorial reward hasn't been paid yet.
function Analytics.tutorialStarted(player: Player, firstRun: boolean)
	onboard(player, 3)
	local s = state(player)
	if not firstRun or s.tutorial > 0 then
		return
	end
	s.tutorialOn = true
	s.tutorial = 1
	safe(`tutorial 1 Started ({player.Name})`, function()
		AnalyticsService:LogFunnelStepEvent(player, "Tutorial", nil, 1, TUTORIAL[1])
	end)
end

-- The client finished drill `drill` (1-5). Only the next drill in order counts.
function Analytics.tutorialDrill(player: Player, drill: number)
	local s = state(player)
	local step = drill + 1
	if not s.tutorialOn or step ~= s.tutorial + 1 or step < 2 or step > 6 then
		return
	end
	s.tutorial = step
	safe(`tutorial {step} {TUTORIAL[step]} ({player.Name})`, function()
		AnalyticsService:LogFunnelStepEvent(player, "Tutorial", nil, step, TUTORIAL[step])
	end)
end

-- The server accepted the finish and paid the reward.
function Analytics.tutorialFinished(player: Player)
	local s = state(player)
	if not s.tutorialOn then
		return
	end
	s.tutorialOn = false
	s.tutorial = 7
	safe(`tutorial 7 Finished ({player.Name})`, function()
		AnalyticsService:LogFunnelStepEvent(player, "Tutorial", nil, 7, TUTORIAL[7])
	end)
end

-- The player pressed SKIP on the drill card: a custom event naming the last step reached, so
-- the dashboard shows where the drills lose people. Ends this run's funnel steps.
function Analytics.tutorialSkipped(player: Player)
	local s = state(player)
	if not s.tutorialOn then
		return
	end
	s.tutorialOn = false
	count(player, "TutorialSkipped", { TUTORIAL[s.tutorial] or "Started" })
end

local function shopSession(player: Player): string
	local s = state(player)
	local id = s.shop
	if not id then
		id = HttpService:GenerateGUID(false)
		s.shop = id
		s.shopAt = os.clock()
	end
	return id
end

-- The Shop panel opened (client report; a reopen within SHOP_VISIT_GAP is the same visit).
function Analytics.shopOpened(player: Player)
	local s = state(player)
	local t = os.clock()
	if s.shop and t - s.shopAt < SHOP_VISIT_GAP then
		s.shopAt = t
		return
	end
	s.shop = nil
	local id = shopSession(player)
	s.shopAt = t
	safe(`shop 1 Opened ({player.Name})`, function()
		AnalyticsService:LogFunnelStepEvent(player, "Shop", id, 1, SHOP[1])
	end)
end

-- step 2 (a buy button reached the server) or 3 (bought). currency: "Coins" or "Robux";
-- kind: a Catalog kind, "box" or "coins".
function Analytics.shopStep(player: Player, step: number, currency: string, kind: string)
	if step ~= 2 and step ~= 3 then
		return
	end
	local s = state(player)
	if s.shop and os.clock() - s.shopAt > SHOP_SESSION_IDLE then
		s.shop = nil -- a buy long after the last shop open (a Robux prompt elsewhere) is a new visit
	end
	local id = shopSession(player)
	safe(`shop {step} {SHOP[step]} {currency} {kind} ({player.Name})`, function()
		AnalyticsService:LogFunnelStepEvent(player, "Shop", id, step, SHOP[step], toFields({ currency, kind }))
	end)
end

-- PlayerData's coin logger: every change of the coin balance. tx is an
-- Enum.AnalyticsEconomyTransactionType name (IAP, Shop, Gameplay, TimedReward, Onboarding).
function Analytics.coins(player: Player, delta: number, balance: number, tx: string, sku: string)
	if delta == 0 then -- (logged even while leaving: forfeits and the last save land then)
		return
	end
	local flow = if delta > 0 then Enum.AnalyticsEconomyFlowType.Source else Enum.AnalyticsEconomyFlowType.Sink
	safe(`economy {flow.Name} {math.abs(delta)} coins -> {balance} {tx} {sku} ({player.Name})`, function()
		AnalyticsService:LogEconomyEvent(player, flow, "Coins", math.abs(delta), balance, tx, sku)
	end)
end

task.spawn(function()
	while true do
		task.wait(FLUSH_SECONDS)
		for player in states do
			flush(player)
		end
	end
end)

Players.PlayerRemoving:Connect(function(player: Player)
	flush(player)
	states[player] = nil
end)

game:BindToClose(function()
	for player in states do
		flush(player)
	end
end)

return Analytics
