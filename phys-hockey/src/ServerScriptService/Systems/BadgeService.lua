--!strict
-- Build 45: Roblox badges for milestones. Vault: "Badges and Achievement Design" (ledger first,
-- badges as its mirror) and "BadgeService - Engine Reference Card".
--
-- The save's `badges` ledger is the truth: a badge is "earned" the moment the player qualifies
-- (worked out from the save, or reported by the match for event badges), then awarded with
-- BadgeService:AwardBadgeAsync on the server and marked "done" once Roblox confirms it. A "done"
-- badge is never awarded again (a player who deletes it from their profile keeps it deleted).
-- An "earned" badge whose award failed (Roblox busy, the badge not created yet) is retried on
-- the next check, so nothing is lost.
--
-- Ids are 0 until the badge exists on Roblox (created over several days: 5 a day are free);
-- players who qualify before then keep "earned" and get the badge once its id is filled in.
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local BadgeServiceApi = game:GetService("BadgeService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Catalog = require(ReplicatedStorage.Shared.Catalog)
local SeasonPass = require(ReplicatedStorage.Shared.SeasonPass)
local PlayerData = require(script.Parent.Parent:WaitForChild("Data"):WaitForChild("PlayerData"))

local BadgeService = {}

export type Badge = { key: string, id: number, name: string, desc: string }

-- In the order they show on the game page (the order they are created in).
BadgeService.List = {
	{ key = "tutorial", id = 4116707408032364, name = "Rookie Camp", desc = "Finish the tutorial." },
	{ key = "firstgame", id = 4215989922294215, name = "Puck Drop", desc = "Play your first match." },
	{ key = "firstgoal", id = 4281195227940037, name = "First Goal", desc = "Score your first goal." },
	{ key = "firstassist", id = 1016145376210310, name = "Playmaker", desc = "Get your first assist." },
	{ key = "firstwin", id = 2423119954795734, name = "First Win", desc = "Win your first match." },
	{ key = "shop", id = 1444873682727422, name = "Fresh Fit", desc = "Buy something from the shop." },
	{ key = "pass", id = 2512752121427190, name = "Premium Pass", desc = "Get the premium season pass." },
	{ key = "games10", id = 3087269000006750, name = "Regular", desc = "Play 10 matches." },
	{ key = "goals10", id = 1386082057856667, name = "Sniper", desc = "Score 10 goals." },
	{ key = "assists10", id = 3471257473298329, name = "Setup Artist", desc = "Get 10 assists." },
	{ key = "wins10", id = 0, name = "Winner", desc = "Win 10 matches." },
	{ key = "games100", id = 0, name = "Veteran", desc = "Play 100 matches." },
	{ key = "goals100", id = 0, name = "Goal Machine", desc = "Score 100 goals." },
	{ key = "assists100", id = 0, name = "Dime Dealer", desc = "Get 100 assists." },
	{ key = "wins100", id = 0, name = "Champion", desc = "Win 100 matches." },
	{ key = "passdone", id = 0, name = "Pass Master", desc = "Reach the last tier of a season pass." },
	{ key = "weekly", id = 0, name = "Top of the Week", desc = "Be number 1 on the weekly points leaderboard." },
	{ key = "monthly", id = 0, name = "Top of the Month", desc = "Be number 1 on the monthly points leaderboard." },
	{ key = "alltime", id = 0, name = "Legend", desc = "Be number 1 on the all-time points leaderboard." },
	-- The secret one: a game-winning goal (the last goal, in the last minute of regulation or in
	-- overtime, the winner's deciding goal) shot in off a defender. Its page only says this:
	{ key = "secret", id = 0, name = "???", desc = "Secret achievement." },
	-- Build 52: five one-match feats, judged at the final horn (BadgeService.matchFeats).
	{ key = "hattrick", id = 4351661773303234, name = "Hat Trick", desc = "Score 3 goals in one match." },
	{ key = "shutout", id = 1135487688847486, name = "Shutout", desc = "Play a whole match and win it without letting in a goal." },
	{ key = "othero", id = 287413378925607, name = "Overtime Hero", desc = "Score the winning goal in overtime." },
	{ key = "wall", id = 4137221301056, name = "Brick Wall", desc = "Make 5 saves in one match." },
	{ key = "comeback", id = 405383148646410, name = "Comeback Kid", desc = "Play a whole match and win it after being 2 goals down." },
} :: { Badge }
BadgeService.ByKey = {} :: { [string]: Badge }
for _, b in BadgeService.List do
	BadgeService.ByKey[b.key] = b
end

-- Career-stat thresholds: key -> { stat, at least }.
local STAT_BADGES = {
	firstgame = { "matches", 1 },
	games10 = { "matches", 10 },
	games100 = { "matches", 100 },
	firstwin = { "wins", 1 },
	wins10 = { "wins", 10 },
	wins100 = { "wins", 100 },
	firstgoal = { "goals", 1 },
	goals10 = { "goals", 10 },
	goals100 = { "goals", 100 },
	firstassist = { "assists", 1 },
	assists10 = { "assists", 10 },
	assists100 = { "assists", 100 },
}

local IS_STUDIO = RunService:IsStudio()
local enabledCache: { [number]: boolean } = {}
local busy: { [Player]: { [string]: boolean } } = {}
local tries: { [Player]: { [string]: number } } = {}
local MAX_TRIES = 3 -- per badge per session; the next session tries again

-- Whether badge `id` is enabled (fetched once per server; a failed fetch is retried next time).
local function isEnabled(id: number): boolean
	local cached = enabledCache[id]
	if cached ~= nil then
		return cached
	end
	local ok, info = pcall(function()
		return BadgeServiceApi:GetBadgeInfoAsync(id)
	end)
	if not ok or type(info) ~= "table" then
		return false
	end
	enabledCache[id] = info.IsEnabled == true
	return enabledCache[id]
end

-- What the save says the player has done (badges that follow from it).
local function qualifies(data: any, key: string): boolean
	local stat = STAT_BADGES[key]
	if stat then
		local stats = data.stats
		return type(stats) == "table" and (tonumber(stats[stat[1]]) or 0) >= stat[2]
	end
	if key == "tutorial" then
		return data.tutorialDone == true
	elseif key == "shop" then
		-- Anything bought in the store: an item sold for coins or Robux (even since retired) or
		-- a Mystery Box prize. Starter, pass and reward items don't count.
		for id, has in data.owned or {} do
			local item = has and Catalog.ById[id]
			if item and item.pass == nil and item.reward == nil and (item.price > 0 or item.box) then
				return true
			end
		end
		return false
	elseif key == "pass" or key == "passdone" then
		for id, s in data.seasons or {} do
			local season = SeasonPass.ById[id]
			if type(s) == "table" and season then
				if key == "pass" and s.premium == true then
					return true
				end
				local last = season.tiers[#season.tiers]
				if key == "passdone" and last and (tonumber(s.xp) or 0) >= last.xp then
					return true
				end
			end
		end
		return false
	end
	return false -- event badges (leaderboards, secret) are only ever reported
end

-- Awards one earned badge (in its own thread). Marks it done once Roblox confirms it.
local function award(player: Player, badge: Badge)
	if badge.id <= 0 then
		return -- not created yet: stays "earned" until it is
	end
	local mine = busy[player]
	local count = tries[player]
	if not mine or not count or mine[badge.key] or (count[badge.key] or 0) >= MAX_TRIES then
		return
	end
	mine[badge.key] = true
	count[badge.key] = (count[badge.key] or 0) + 1
	task.spawn(function()
		if IS_STUDIO then
			-- Studio test saves never touch the real badges; the ledger still records it.
			print(`[Badges] {player.Name} would get "{badge.name}" ({badge.id})`)
			PlayerData.markBadge(player, badge.key, "done")
		elseif isEnabled(badge.id) then
			local ok, given = pcall(function()
				return BadgeServiceApi:AwardBadgeAsync(player.UserId, badge.id)
			end)
			local done = ok and given == true
			if not done and player.Parent then
				-- Already owned (or awarded by an earlier server that couldn't save) also counts.
				local okHas, has = pcall(function()
					return BadgeServiceApi:UserHasBadgeAsync(player.UserId, badge.id)
				end)
				done = okHas and has == true
			end
			if done then
				PlayerData.markBadge(player, badge.key, "done")
			end
		end
		if busy[player] then
			busy[player][badge.key] = nil
		end
	end)
end

-- Works out every badge the save qualifies for, records the new ones and awards whatever is
-- earned but not yet confirmed. Cheap when nothing changed (no web calls).
function BadgeService.check(player: Player)
	local data = PlayerData.peek(player)
	if not data or not busy[player] then
		return
	end
	local ledger = data.badges or {}
	for _, badge in BadgeService.List do
		local state = ledger[badge.key]
		if state == nil and qualifies(data, badge.key) then
			PlayerData.markBadge(player, badge.key, "earned")
			state = "earned"
		end
		if state == "earned" then
			award(player, badge)
		end
	end
end

export type MatchRecord = {
	player: Player?,
	team: number, -- 1 or 2
	goals: number, -- this player's goals this match
	saves: number, -- this player's saves this match
	winner: number, -- 0 = no winner
	scores: { number },
	timeline: { { team: number, player: Player?, ot: boolean?, own: boolean? } }, -- goals, oldest first
	wholeMatch: boolean, -- false for a late joiner
}

-- Build 52: which one-match feat badges a player earned in a finished match. Pure (no saves, no
-- web calls), so it can be tested on its own; Main earns each key it returns. Team feats
-- (shutout, comeback) need the whole match: a late joiner didn't play the part that counts.
function BadgeService.matchFeats(r: MatchRecord): { string }
	local out = {}
	local won = r.winner ~= 0 and r.winner == r.team
	local other = if r.team == 1 then 2 else 1
	if r.goals >= 3 then
		table.insert(out, "hattrick")
	end
	if r.saves >= 5 then
		table.insert(out, "wall")
	end
	if won and r.wholeMatch and (r.scores[other] or 0) == 0 then
		table.insert(out, "shutout")
	end
	local last = r.timeline[#r.timeline]
	if won and last and last.ot and not last.own and last.team == r.team and r.player ~= nil and last.player == r.player then
		table.insert(out, "othero")
	end
	if won and r.wholeMatch then
		-- Replay the score: was this team ever 2 or more goals behind?
		local mine, theirs, worst = 0, 0, 0
		for _, g in r.timeline do
			if g.team == r.team then
				mine += 1
			else
				theirs += 1
			end
			worst = math.min(worst, mine - theirs)
		end
		if worst <= -2 then
			table.insert(out, "comeback")
		end
	end
	return out
end

-- An event badge (leaderboard number 1, the secret goal): earned now, awarded straight away.
function BadgeService.earn(player: Player, key: string)
	local badge = BadgeService.ByKey[key]
	local data = PlayerData.peek(player)
	if not badge or not data then
		return
	end
	local state = (data.badges or {})[key]
	if state == "done" then
		return
	end
	if state == nil then
		PlayerData.markBadge(player, key, "earned")
	end
	award(player, badge)
end

function BadgeService.init()
	local function joined(player: Player)
		busy[player] = {}
		tries[player] = {}
	end
	for _, player in Players:GetPlayers() do
		joined(player)
	end
	Players.PlayerAdded:Connect(joined)
	Players.PlayerRemoving:Connect(function(player: Player)
		busy[player] = nil
		tries[player] = nil
	end)
	-- A sweep every 20 s catches whatever changed (a match, a purchase, the tutorial, a pass
	-- tier) without hooking every one of them; matches also check straight away (Main.server).
	task.spawn(function()
		while true do
			task.wait(20)
			for _, player in Players:GetPlayers() do
				BadgeService.check(player)
			end
		end
	end)
end

return BadgeService
