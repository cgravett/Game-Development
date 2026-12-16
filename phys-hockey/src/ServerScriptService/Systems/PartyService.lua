--!strict
-- Build 44: parties of up to three friends in this server (a whole team). The lobby widget shows
-- the members' pictures and a + to invite; members see each other's skaters in the lobby, join
-- matches together and are put on the same team.
-- Two ways in (vault: "Friend Invites Referrals and Experience Invites", "Joining Friends
-- Parties and Private Servers"):
--   * a friend already in this server: Invite -> they get a card -> Accept (friends only,
--     checked here; invites expire after 60 s; rate limited by SecurityService.allowAction).
--   * a friend invited with Roblox's invite prompt: their launch data "v1|party|<userId>" is a
--     hint only; it is read with retries and honoured only if that player is here and a friend.
-- Nothing is saved: a party lasts while its members are in this server.

local Players = game:GetService("Players")
local SecurityService = require(script.Parent:WaitForChild("SecurityService"))

local PartyService = {}

PartyService.MAX = 3
local INVITE_SECONDS = 60

type Party = { leader: Player, members: { Player } }

local partyOf: { [Player]: Party } = {}
-- invites[target][from] = expiry (os.clock)
local invites: { [Player]: { [Player]: number } } = {}
local friendCache: { [string]: { ok: boolean, at: number } } = {}
local remote: RemoteEvent
local lookOf: (Player) -> any = function()
	return nil
end

local function areFriends(a: Player, b: Player): boolean
	local key = if a.UserId < b.UserId then `{a.UserId}:{b.UserId}` else `{b.UserId}:{a.UserId}`
	local hit = friendCache[key]
	if hit and os.clock() - hit.at < 120 then
		return hit.ok
	end
	local ok, result = pcall(function()
		return a:IsFriendsWith(b.UserId)
	end)
	local friends = ok and result == true
	friendCache[key] = { ok = friends, at = os.clock() }
	return friends
end

-- What each member's client draws: the members in order (leader first), with looks for the lobby.
local function payload(party: Party?): any
	if not party then
		return { members = {} }
	end
	local list = {}
	for _, p in party.members do
		table.insert(list, { userId = p.UserId, name = p.DisplayName, look = lookOf(p), leader = p == party.leader })
	end
	return { members = list }
end

local function push(party: Party?)
	if not party then
		return
	end
	local data = payload(party)
	for _, p in party.members do
		remote:FireClient(p, "State", data)
	end
end

local function leave(player: Player)
	local party = partyOf[player]
	if not party then
		return
	end
	partyOf[player] = nil
	local i = table.find(party.members, player)
	if i then
		table.remove(party.members, i)
	end
	if player.Parent then
		remote:FireClient(player, "State", payload(nil))
	end
	if #party.members == 1 then
		-- A party of one is no party.
		local last = party.members[1]
		partyOf[last] = nil
		remote:FireClient(last, "State", payload(nil))
		remote:FireClient(last, "Notice", `{player.DisplayName} left your party.`)
		return
	end
	if party.leader == player then
		party.leader = party.members[1]
	end
	push(party)
	for _, p in party.members do
		remote:FireClient(p, "Notice", `{player.DisplayName} left your party.`)
	end
end

-- Puts `guest` in `host`'s party (making one if needed). False if it is full.
local function join(host: Player, guest: Player): boolean
	if host == guest then
		return false
	end
	local party = partyOf[host]
	if party and partyOf[guest] == party then
		return true
	end
	if party and #party.members >= PartyService.MAX then
		return false
	end
	leave(guest)
	if not party then
		party = { leader = host, members = { host } }
		partyOf[host] = party
	end
	local p = party :: Party
	table.insert(p.members, guest)
	partyOf[guest] = p
	push(p)
	for _, member in p.members do
		if member ~= guest then
			remote:FireClient(member, "Notice", `{guest.DisplayName} joined your party!`)
		end
	end
	return true
end

function PartyService.init(r: RemoteEvent, looks: (Player) -> any)
	remote = r
	lookOf = looks
	remote.OnServerEvent:Connect(function(player: Player, verb: any, arg: any)
		if not SecurityService.allowAction(player) or typeof(verb) ~= "string" then
			return
		end
		if verb == "Invite" then
			local target = if type(arg) == "number" then Players:GetPlayerByUserId(arg) else nil
			if not target or target == player then
				return
			end
			local party = partyOf[player]
			if party and #party.members >= PartyService.MAX then
				remote:FireClient(player, "Notice", "Your party is full (3 players).")
				return
			end
			if party and partyOf[target] == party then
				return
			end
			if not areFriends(player, target) then
				remote:FireClient(player, "Notice", "You can only invite friends to a party.")
				return
			end
			invites[target] = invites[target] or {}
			local pending = invites[target] :: { [Player]: number }
			if pending[player] and pending[player] > os.clock() then
				return -- already asked; no spam
			end
			pending[player] = os.clock() + INVITE_SECONDS
			remote:FireClient(target, "Invite", { userId = player.UserId, name = player.DisplayName })
			remote:FireClient(player, "Notice", `Party invite sent to {target.DisplayName}.`)
		elseif verb == "Accept" or verb == "Decline" then
			local host = if type(arg) == "number" then Players:GetPlayerByUserId(arg) else nil
			local pending = invites[player]
			local expiry = host and pending and pending[host]
			if not host or not pending or not expiry then
				return
			end
			pending[host] = nil
			if verb == "Decline" then
				remote:FireClient(host, "Notice", `{player.DisplayName} can't join right now.`)
				return
			end
			if expiry < os.clock() then
				remote:FireClient(player, "Notice", "That invite ran out. Ask for a new one.")
				return
			end
			if not join(host, player) then
				remote:FireClient(player, "Notice", `{host.DisplayName}'s party is full.`)
			end
		elseif verb == "Leave" then
			leave(player)
		elseif verb == "Get" then
			remote:FireClient(player, "State", payload(partyOf[player]))
		end
	end)
	Players.PlayerRemoving:Connect(function(player: Player)
		leave(player)
		invites[player] = nil
		for _, pending in invites do
			pending[player] = nil
		end
	end)
	Players.PlayerAdded:Connect(function(player: Player)
		-- A friend arriving from a Roblox invite: launch data arrives late, so try for 10 s.
		task.spawn(function()
			for _ = 1, 10 do
				if not player.Parent then
					return
				end
				local ok, data = pcall(function()
					return player:GetJoinData()
				end)
				local launch = ok and type(data) == "table" and data.LaunchData
				if type(launch) == "string" and #launch <= 200 then
					local version, kind, id = string.match(launch, "^(v1)|(party)|(%d+)$")
					local host = version and kind and Players:GetPlayerByUserId(tonumber(id) or 0)
					if host and host ~= player and areFriends(host, player) then
						if not join(host, player) then
							remote:FireClient(player, "Notice", `{host.DisplayName}'s party is full.`)
						end
					end
					return
				end
				task.wait(1)
			end
		end)
	end)
end

-- The other members of this player's party (empty if none).
function PartyService.matesOf(player: Player): { Player }
	local party = partyOf[player]
	local out = {}
	if party then
		for _, p in party.members do
			if p ~= player then
				table.insert(out, p)
			end
		end
	end
	return out
end

-- A member's look changed (equip): redraw the lobby skaters for the party.
function PartyService.refresh(player: Player)
	push(partyOf[player])
end

-- Tells the other members to come along (their client joins if it is in the lobby).
function PartyService.follow(player: Player, action: string)
	for _, p in PartyService.matesOf(player) do
		remote:FireClient(p, "Follow", { action = action, name = player.DisplayName })
	end
end

return PartyService
