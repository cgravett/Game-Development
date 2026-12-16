--!strict
-- Six fixed slots: 1-3 are team 1, 4-6 are team 2. A slot is run by a player or a bot, so a
-- join or leave swaps the controller without touching simulation state. Slots 3 and 6 are the
-- bot goalie's seat, filled by humans last.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Config = require(ReplicatedStorage.Shared.GameConfig)
local Sim = require(ReplicatedStorage.Shared.Sim)
local BotBrain = require(ReplicatedStorage.Shared.BotBrain)
local Catalog = require(ReplicatedStorage.Shared.Catalog)

local TeamService = {}

local FILL_ORDER = { { 1, 2, 3 }, { 4, 5, 6 } }

local lookOf: (Player) -> any = function()
	return nil
end

-- Build 42: whole matches a player has played (math.huge while their save isn't loaded).
local matchesOf: (Player) -> number = function()
	return math.huge
end
function TeamService.setMatchesProvider(fn: (Player) -> number)
	matchesOf = fn
end

-- Build 44: party mates (PartyService) go on the same team when there is room.
local matesOf: (Player) -> { Player } = function()
	return {}
end
function TeamService.setMatesProvider(fn: (Player) -> { Player })
	matesOf = fn
end

function TeamService.setLookProvider(fn: (Player) -> any)
	lookOf = fn
end

-- Build 58: one TeamService per arena; the providers above are shared by all of them.
function TeamService.new()
	local M = {}
	local world: Sim.World
	local slotPlayer: { [number]: Player? } = {}
	local playerSlot: { [Player]: number } = {}
	local botStates: { [number]: BotBrain.BotState } = {}
	local botNames: { [number]: string } = {}
	local botLooks: { [number]: number } = {}

	local function goalieSeat(slot: number): boolean
		return slot == 3 or slot == 6
	end

	local function refreshGoalie(slot: number)
		world.skaters[slot].goalie = goalieSeat(slot) and slotPlayer[slot] == nil
	end

	function M.init(w: Sim.World)
		world = w
		for slot = 1, 6 do
			local team = if slot <= 3 then 1 else 2
			world.skaters[slot] = Sim.newSkater(slot, team)
			botStates[slot] = BotBrain.newState()
			botNames[slot] = Config.Bots.Names[slot]
			botLooks[slot] = slot + 3
			refreshGoalie(slot)
		end
	end

	-- Build 58 review: each match draws its bots' names and looks from the whole pool, so the same
	-- name isn't in the same seat of every match on the server.
	local rng = Random.new()
	function M.shuffleBots()
		local pool = {}
		for _, name in Config.Bots.Names do
			table.insert(pool, name) -- a plain list (Config tables are frozen)
		end
		for slot = 1, 6 do
			botNames[slot] = table.remove(pool, rng:NextInteger(1, #pool))
			botLooks[slot] = rng:NextInteger(1, 60)
		end
	end

	function M.humansOnIce(): number
		local count = 0
		for _ in playerSlot do
			count += 1
		end
		return count
	end

	local function humansOnTeam(team: number): number
		local count = 0
		for _, slot in FILL_ORDER[team] do
			if slotPlayer[slot] then
				count += 1
			end
		end
		return count
	end

	-- Returns the slot, or nil if the ice is full and the player stays a spectator.
	function M.assign(player: Player): number?
		local existing = playerSlot[player]
		if existing then
			return existing
		end
		local first = if humansOnTeam(1) <= humansOnTeam(2) then 1 else 2
		for _, mate in matesOf(player) do
			local at = playerSlot[mate]
			if at then
				local team = if at <= 3 then 1 else 2
				if humansOnTeam(team) < 3 then
					first = team
				end
				break
			end
		end
		for _, team in { first, 3 - first } do
			for _, slot in FILL_ORDER[team] do
				if not slotPlayer[slot] then
					slotPlayer[slot] = player
					playerSlot[player] = slot
					local s = world.skaters[slot]
					s.input = Sim.newInput()
					refreshGoalie(slot)
					return slot
				end
			end
		end
		return nil
	end

	function M.release(player: Player)
		local slot = playerSlot[player]
		if not slot then
			return
		end
		playerSlot[player] = nil
		slotPlayer[slot] = nil
		world.skaters[slot].input = Sim.newInput()
		botStates[slot] = BotBrain.newState()
		refreshGoalie(slot)
	end

	function M.slotOf(player: Player): number?
		return playerSlot[player]
	end

	function M.playerIn(slot: number): Player?
		return slotPlayer[slot]
	end

	function M.stepBots(dt: number)
		-- One player alone against bots: the bot goalie they shoot at is easier to beat.
		local solo = M.humansOnIce() == 1
		-- Build 42: everyone on the ice is new (fewer than NewcomerMatches whole matches) gets the
		-- same easier bot goalies as a lone player.
		local newcomers = next(playerSlot) ~= nil
		for player in playerSlot do
			if matchesOf(player) >= Config.Bots.NewcomerMatches then
				newcomers = false
				break
			end
		end
		-- Build 49, Studio only: the workspace attribute DebugAutopilot = true lets the bot brain play
		-- the players' skaters too (hands-free gameplay capture). Live servers never read it.
		local autopilot = game:GetService("RunService"):IsStudio() and workspace:GetAttribute("DebugAutopilot") == true
		for slot, s in world.skaters do
			if autopilot and slotPlayer[slot] and not botStates[slot] then
				botStates[slot] = BotBrain.newState()
			end
			if not slotPlayer[slot] or autopilot then
				botStates[slot].easy = (solo or newcomers) and s.goalie and humansOnTeam(s.team) == 0
				-- Build 39: which slots players hold (a bot centre only holds back against a player's).
				;(botStates[slot] :: any).humans = slotPlayer
				BotBrain.think(world, s, if s.goalie then "Goalie" else "Field", botStates[slot], dt)
			end
		end
	end

	-- Roster published to clients. Display names only come from the Player object.
	function M.roster(): { any }
		local roster = table.create(6)
		for slot = 1, 6 do
			local player = slotPlayer[slot]
			roster[slot] = {
				name = if player then player.DisplayName else botNames[slot],
				userId = if player then player.UserId else 0,
				bot = player == nil,
				look = if player then lookOf(player) else Catalog.botLook(botLooks[slot]),
			}
		end
		return roster
	end
	return M
end

return TeamService
