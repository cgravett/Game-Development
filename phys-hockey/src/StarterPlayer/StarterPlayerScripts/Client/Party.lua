--!strict
-- Build 44: the lobby party widget and the party's skaters in the lobby.
-- Bottom corner of the lobby: a rounded bar of squares, your picture first, then each party
-- member's, then a + while there is room (a party is three, a whole team). The + opens the
-- party panel: INVITE FRIENDS (Roblox's invite prompt; they arrive in your party) and your
-- friends already in this server, each with INVITE. An invite to you shows a card with JOIN.
-- Party members stand beside and a step behind your skater in the lobby; on their screens they
-- are in front and you are behind. The server (PartyService) owns the party; this only draws it.

local Players = game:GetService("Players")
local SocialService = game:GetService("SocialService")
local TweenService = game:GetService("TweenService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Shared = ReplicatedStorage:WaitForChild("Shared")
local Catalog = require(Shared:WaitForChild("Catalog"))
local Looks = require(Shared:WaitForChild("Looks"))
local Protocol = require(Shared:WaitForChild("Protocol"))
local Ui = require(script.Parent.Ui)

local Party = {}

local MAX = 3
local SQUARE = 62
local player = Players.LocalPlayer

type Member = { userId: number, name: string, look: any, leader: boolean }
local members: { Member } = {}
local remote: RemoteEvent? = nil
local toast: (string, boolean?) -> () = function() end
local onFollow: (string) -> () = function() end
local inLobby: () -> boolean = function()
	return false
end

local bar: Frame? = nil
local panel: Frame? = nil
local inviteCard: Frame? = nil
-- Build 52: where a controller lands on the panel and on an invite (Party.focusLayer).
local panelFocus: GuiObject? = nil
local inviteFocus: GuiObject? = nil
local screenGui: ScreenGui? = nil
local thumbs: { [number]: string } = {}

local WHITE = Color3.new(1, 1, 1)
local PANEL = Color3.fromRGB(16, 22, 40)
local ACCENT = Color3.fromRGB(0, 200, 255)
local FONT = Enum.Font.GothamBlack

local function corner(parent: Instance, r: number)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, r)
	c.Parent = parent
end

local function stroke(parent: Instance, color: Color3, thickness: number, transparency: number?)
	local s = Instance.new("UIStroke")
	s.Color = color
	s.Thickness = thickness
	s.Transparency = transparency or 0
	s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	s.Parent = parent
end

local function label(parent: Instance, text: string, size: number, color: Color3?): TextLabel
	local l = Instance.new("TextLabel")
	l.BackgroundTransparency = 1
	l.Text = text
	l.Font = FONT
	l.TextSize = size
	l.TextColor3 = color or WHITE
	l.Parent = parent
	return l
end

local function button(parent: Instance, text: string, color: Color3, size: UDim2, run: () -> ()): TextButton
	local b = Instance.new("TextButton")
	b.Text = text
	b.Font = FONT
	b.TextSize = 18
	b.TextColor3 = WHITE
	b.BackgroundColor3 = color
	b.AutoButtonColor = true
	b.Size = size
	b.Parent = parent
	corner(b, 10)
	b.SelectionImageObject = Ui.SelectionRing -- Build 52: the same gold controller ring as the menu
	b.Activated:Connect(run)
	return b
end

-- A head shot, fetched once per user (a blank square until it arrives).
local function thumbInto(img: any, userId: number)
	local cached = thumbs[userId]
	if cached then
		img.Image = cached
		return
	end
	task.spawn(function()
		local ok, url = pcall(function()
			return Players:GetUserThumbnailAsync(userId, Enum.ThumbnailType.HeadShot, Enum.ThumbnailSize.Size150x150)
		end)
		if ok and type(url) == "string" then
			thumbs[userId] = url
			if img.Parent then
				img.Image = url
			end
		end
	end)
end

local function send(verb: string, arg: any?)
	local r = remote
	if r then
		r:FireServer(verb, arg)
	end
end

---------------------------------------------------------------------------------------------
-- The bar
---------------------------------------------------------------------------------------------

local openPanel: () -> ()

local function redrawBar()
	local b = bar
	if not b then
		return
	end
	for _, child in b:GetChildren() do
		if child:IsA("GuiObject") then
			child:Destroy()
		end
	end
	-- You first, then the others in party order; you alone when there is no party.
	local ids = { player.UserId }
	for _, m in members do
		if m.userId ~= player.UserId then
			table.insert(ids, m.userId)
		end
	end
	for i, userId in ids do
		local sq = Instance.new("ImageButton")
		sq.LayoutOrder = i
		sq.Size = UDim2.fromOffset(SQUARE, SQUARE)
		sq.BackgroundColor3 = Color3.fromRGB(40, 54, 90)
		sq.AutoButtonColor = false
		sq.ScaleType = Enum.ScaleType.Crop
		sq.Parent = b
		corner(sq, 12)
		stroke(sq, if i == 1 then ACCENT else WHITE, 2, if i == 1 then 0 else 0.4)
		thumbInto(sq, userId)
		sq.Activated:Connect(function()
			openPanel()
		end)
		if i > 1 then
			-- A pop as a friend arrives.
			local scale = Instance.new("UIScale")
			scale.Scale = 0.4
			scale.Parent = sq
			TweenService:Create(scale, TweenInfo.new(0.35, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = 1 }):Play()
		end
	end
	if #ids < MAX then
		local plus = Instance.new("TextButton")
		plus.Name = "Invite"
		plus.LayoutOrder = 10
		plus.Size = UDim2.fromOffset(SQUARE, SQUARE)
		plus.Text = "+"
		plus.Font = FONT
		plus.TextSize = 40
		plus.TextColor3 = WHITE
		plus.BackgroundColor3 = Color3.fromRGB(30, 150, 90)
		plus.Parent = b
		corner(plus, 12)
		stroke(plus, WHITE, 2, 0.3)
		plus.Activated:Connect(function()
			openPanel()
		end)
	end
end

---------------------------------------------------------------------------------------------
-- The party panel
---------------------------------------------------------------------------------------------

local function closePanel()
	if panel then
		panel:Destroy()
		panel = nil
	end
end

local friendCache: { [number]: boolean } = {}
local function isFriend(userId: number): boolean
	local hit = friendCache[userId]
	if hit ~= nil then
		return hit
	end
	local ok, result = pcall(function()
		return player:IsFriendsWith(userId)
	end)
	friendCache[userId] = ok and result == true
	return friendCache[userId]
end

local function inviteFriends()
	-- Roblox's own invite sheet; a friend who joins from it lands in this server and this party.
	local ok, can = pcall(function()
		return SocialService:CanSendGameInviteAsync(player)
	end)
	if not (ok and can) then
		toast("Invites aren't available on this device.", false)
		return
	end
	local options = Instance.new("ExperienceInviteOptions")
	options.PromptMessage = "Invite friends to your party!"
	options.LaunchData = `v1|party|{player.UserId}`
	pcall(function()
		SocialService:PromptGameInvite(player, options)
	end)
end

openPanel = function()
	local screen = screenGui
	if panel or not screen then
		return
	end
	local overlay = Instance.new("TextButton")
	overlay.Name = "PartyPanel"
	overlay.Text = ""
	overlay.AutoButtonColor = false
	overlay.Size = UDim2.fromScale(1, 1)
	overlay.BackgroundColor3 = Color3.new(0, 0, 0)
	overlay.BackgroundTransparency = 0.4
	overlay.ZIndex = 80
	overlay.Parent = screen
	overlay.Activated:Connect(closePanel)
	-- (The full-screen tap catcher must not take the controller's selection: vault "Gamepad and
	-- Console UX", hidden helpers.)
	overlay.Selectable = false
	local card = Instance.new("Frame")
	card.AnchorPoint = Vector2.new(0.5, 0.5)
	card.Position = UDim2.fromScale(0.5, 0.5)
	card.Size = UDim2.fromOffset(460, 420)
	card.BackgroundColor3 = PANEL
	card.Active = true
	card.ZIndex = 81
	card.Parent = overlay
	corner(card, 16)
	stroke(card, ACCENT, 3)
	local size = Instance.new("UISizeConstraint")
	size.MaxSize = Vector2.new(460, 420)
	size.Parent = card
	local fit = Instance.new("UIScale")
	fit.Parent = card
	local cam = workspace.CurrentCamera
	if cam then
		fit.Scale = math.min(1, (cam.ViewportSize.Y - 40) / 420, (cam.ViewportSize.X - 24) / 460)
	end
	panel = overlay :: any

	local count = math.max(1, #members)
	local title = label(card, `PARTY  {count}/{MAX}`, 30)
	title.Position = UDim2.fromOffset(0, 14)
	title.Size = UDim2.new(1, 0, 0, 34)
	title.ZIndex = 82
	local sub = label(card, "Play together on the same team.", 15, Color3.fromRGB(190, 205, 235))
	sub.Font = Enum.Font.GothamMedium
	sub.Position = UDim2.fromOffset(0, 48)
	sub.Size = UDim2.new(1, 0, 0, 20)
	sub.ZIndex = 82

	local invite = button(card, "INVITE FRIENDS", Color3.fromRGB(30, 150, 90), UDim2.new(1, -48, 0, 54), inviteFriends)
	invite.Position = UDim2.fromOffset(24, 80)
	panelFocus = invite
	invite.TextSize = 22
	invite.ZIndex = 82
	invite.Visible = count < MAX

	local head = label(card, "FRIENDS IN THIS SERVER", 15, ACCENT)
	head.Position = UDim2.fromOffset(24, 146)
	head.Size = UDim2.new(1, -48, 0, 20)
	head.TextXAlignment = Enum.TextXAlignment.Left
	head.ZIndex = 82
	local list = Instance.new("ScrollingFrame")
	list.Position = UDim2.fromOffset(24, 172)
	list.Size = UDim2.new(1, -48, 0, 160)
	list.BackgroundTransparency = 1
	list.BorderSizePixel = 0
	list.ScrollBarThickness = 6
	list.AutomaticCanvasSize = Enum.AutomaticSize.Y
	list.CanvasSize = UDim2.new()
	list.ZIndex = 82
	list.Parent = card
	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 6)
	layout.Parent = list
	local inParty: { [number]: boolean } = {}
	for _, m in members do
		inParty[m.userId] = true
	end
	local found = false
	for _, other in Players:GetPlayers() do
		if other ~= player and isFriend(other.UserId) then
			found = true
			local row = Instance.new("Frame")
			row.Size = UDim2.new(1, -8, 0, 48)
			row.BackgroundColor3 = Color3.fromRGB(30, 40, 66)
			row.ZIndex = 82
			row.Parent = list
			corner(row, 10)
			local pic = Instance.new("ImageLabel")
			pic.Position = UDim2.fromOffset(6, 6)
			pic.Size = UDim2.fromOffset(36, 36)
			pic.BackgroundColor3 = Color3.fromRGB(50, 64, 100)
			pic.ZIndex = 83
			pic.Parent = row
			corner(pic, 8)
			thumbInto(pic, other.UserId)
			local name = label(row, other.DisplayName, 17)
			name.Position = UDim2.fromOffset(52, 0)
			name.Size = UDim2.new(1, -170, 1, 0)
			name.TextXAlignment = Enum.TextXAlignment.Left
			name.TextTruncate = Enum.TextTruncate.AtEnd
			name.ZIndex = 83
			if inParty[other.UserId] then
				local tag = label(row, "IN PARTY", 15, ACCENT)
				tag.AnchorPoint = Vector2.new(1, 0.5)
				tag.Position = UDim2.new(1, -12, 0.5, 0)
				tag.Size = UDim2.fromOffset(100, 30)
				tag.ZIndex = 83
			elseif count < MAX then
				local go: TextButton
				go = button(row, "INVITE", ACCENT, UDim2.fromOffset(100, 36), function()
					send("Invite", other.UserId)
					go.Text = "SENT"
					go.Active = false
					go.AutoButtonColor = false
					go.BackgroundColor3 = Color3.fromRGB(70, 76, 104)
				end)
				go.AnchorPoint = Vector2.new(1, 0.5)
				go.Position = UDim2.new(1, -6, 0.5, 0)
				go.ZIndex = 83
			end
		end
	end
	if not found then
		local none = label(list, "No friends here yet. Use INVITE FRIENDS!", 15, Color3.fromRGB(170, 185, 215))
		none.Font = Enum.Font.GothamMedium
		none.Size = UDim2.new(1, -8, 0, 40)
		none.TextWrapped = true
		none.ZIndex = 82
	end

	local close = button(card, "CLOSE", Color3.fromRGB(70, 76, 104), UDim2.fromOffset(150, 46), closePanel)
	close.AnchorPoint = Vector2.new(1, 1)
	close.Position = UDim2.new(1, -24, 1, -18)
	close.ZIndex = 82
	if #members > 1 then
		local leave = button(card, "LEAVE PARTY", Color3.fromRGB(170, 60, 60), UDim2.fromOffset(190, 46), function()
			send("Leave")
			closePanel()
		end)
		leave.AnchorPoint = Vector2.new(0, 1)
		leave.Position = UDim2.new(0, 24, 1, -18)
		leave.ZIndex = 82
	end
end

-- An invite to you: a card at the top with JOIN and NO (gone after 60 s).
local function showInvite(fromId: number, name: string)
	local screen = screenGui
	if not screen then
		return
	end
	if inviteCard then
		inviteCard:Destroy()
	end
	local card = Instance.new("Frame")
	card.Name = "PartyInvite"
	card.AnchorPoint = Vector2.new(0.5, 0)
	card.Position = UDim2.new(0.5, 0, 0, -120)
	card.Size = UDim2.fromOffset(420, 96)
	card.BackgroundColor3 = PANEL
	card.ZIndex = 90
	card.Parent = screen
	corner(card, 14)
	stroke(card, ACCENT, 3)
	inviteCard = card
	TweenService:Create(card, TweenInfo.new(0.35, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Position = UDim2.new(0.5, 0, 0, 70) }):Play()
	local pic = Instance.new("ImageLabel")
	pic.Position = UDim2.fromOffset(12, 12)
	pic.Size = UDim2.fromOffset(72, 72)
	pic.BackgroundColor3 = Color3.fromRGB(50, 64, 100)
	pic.ZIndex = 91
	pic.Parent = card
	corner(pic, 12)
	thumbInto(pic, fromId)
	local text = label(card, `{name} invited you to their party!`, 17)
	text.Position = UDim2.fromOffset(96, 8)
	text.Size = UDim2.new(1, -108, 0, 40)
	text.TextWrapped = true
	text.TextXAlignment = Enum.TextXAlignment.Left
	text.ZIndex = 91
	local function done()
		if inviteCard == card then
			inviteCard = nil
		end
		card:Destroy()
	end
	local join = button(card, "JOIN", Color3.fromRGB(30, 150, 90), UDim2.fromOffset(140, 36), function()
		send("Accept", fromId)
		done()
	end)
	join.Position = UDim2.fromOffset(96, 50)
	inviteFocus = join
	join.ZIndex = 91
	local no = button(card, "NO", Color3.fromRGB(70, 76, 104), UDim2.fromOffset(100, 36), function()
		send("Decline", fromId)
		done()
	end)
	no.Position = UDim2.fromOffset(246, 50)
	no.ZIndex = 91
	task.delay(60, function()
		if card.Parent then
			done()
		end
	end)
end

---------------------------------------------------------------------------------------------
-- Lobby skaters for the other members
---------------------------------------------------------------------------------------------

type Shown = { rig: any, key: string }
local shown: { [number]: Shown } = {}
-- Beside you and a step behind (the stand's own space: +Z is behind the skater).
local SPOTS = { CFrame.new(-4.8, 0, 3.4), CFrame.new(4.8, 0, 3.4) }

local function lookKey(look: any): string
	local key = `{look.skin}|{look.hairColor}`
	for _, kind in Catalog.Kinds do
		key ..= "|" .. tostring(look[kind])
	end
	return key
end

local function syncRigs()
	local keep: { [number]: boolean } = {}
	for _, m in members do
		if m.userId ~= player.UserId then
			keep[m.userId] = true
			local look = Catalog.sanitizeLook(m.look or Catalog.DefaultLook)
			local key = lookKey(look)
			local have = shown[m.userId]
			if not have or have.key ~= key then
				if have then
					have.rig.model:Destroy()
				end
				local ok, rig = pcall(Looks.build, workspace, look, 0)
				if ok and rig then
					rig.model.Name = "PartySkater"
					for _, p in rig.ring do
						p.Transparency = 1
					end
					shown[m.userId] = { rig = rig, key = key }
				else
					shown[m.userId] = nil
				end
			end
		end
	end
	for userId, s in shown do
		if not keep[userId] then
			s.rig.model:Destroy()
			shown[userId] = nil
		end
	end
end

-- Every frame while in the lobby: poses the party's skaters round yours (or hides them).
function Party.updateLobby(stand: CFrame?, clock: number)
	local order = 0
	for _, m in members do
		local s = shown[m.userId]
		if s then
			order += 1
			local spot = SPOTS[order]
			if stand and spot then
				s.rig.model.Parent = workspace
				local bob = math.sin(clock * 2 + order * 1.7) * 0.06
				pcall(Looks.pose, s.rig, stand * spot * CFrame.new(0, bob, 0) * CFrame.Angles(0, (if order == 1 then 0.18 else -0.18) + math.sin(clock * 0.6 + order) * 0.06, 0), -1)
			else
				s.rig.model.Parent = nil
			end
		end
	end
end

---------------------------------------------------------------------------------------------

-- Set by Main.client: true while the lobby shows its home screen (no panel open).
Party.home = true

function Party.setVisible(on: boolean)
	if bar then
		bar.Visible = on
	end
	if not on then
		closePanel()
	end
end

-- Build 52: the open party panel and its main button, for the menu's controller focus (nil when
-- closed); and a party invite showing, which the controller may also move into.
function Party.focusLayer(): (GuiObject?, GuiObject?)
	if panel and panel.Parent then
		return panel, panelFocus
	end
	return nil, nil
end

function Party.inviteLayer(): GuiObject?
	return if inviteCard and inviteCard.Parent then inviteCard else nil
end

function Party.size(): number
	return math.max(1, #members)
end

function Party.init(screen: ScreenGui, deps: { toast: (string, boolean?) -> (), onFollow: (string) -> (), inLobby: () -> boolean })
	screenGui = screen
	toast = deps.toast
	onFollow = deps.onFollow
	inLobby = deps.inLobby
	local remotes = ReplicatedStorage:WaitForChild("Remotes")
	remote = remotes:WaitForChild(Protocol.Remotes.Party, 30) :: RemoteEvent?
	local b = Instance.new("Frame")
	b.Name = "PartyBar"
	b.AnchorPoint = Vector2.new(1, 1)
	b.Position = UDim2.new(1, -16, 1, -16)
	b.AutomaticSize = Enum.AutomaticSize.XY
	b.Size = UDim2.fromOffset(0, 0)
	b.BackgroundColor3 = PANEL
	b.BackgroundTransparency = 0.15
	b.Visible = false
	b.ZIndex = 5
	b.Parent = screen
	corner(b, 18)
	stroke(b, WHITE, 2, 0.5)
	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 8)
	pad.PaddingRight = UDim.new(0, 8)
	pad.PaddingTop = UDim.new(0, 8)
	pad.PaddingBottom = UDim.new(0, 8)
	pad.Parent = b
	local list = Instance.new("UIListLayout")
	list.FillDirection = Enum.FillDirection.Horizontal
	list.Padding = UDim.new(0, 8)
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.VerticalAlignment = Enum.VerticalAlignment.Center
	list.Parent = b
	bar = b
	redrawBar()
	local r = remote
	if not r then
		return
	end
	r.OnClientEvent:Connect(function(verb: any, data: any)
		if verb == "State" and type(data) == "table" and type(data.members) == "table" then
			local list2: { Member } = {}
			for _, m in data.members do
				if type(m) == "table" and type(m.userId) == "number" then
					table.insert(list2, { userId = m.userId, name = tostring(m.name or ""), look = m.look, leader = m.leader == true })
				end
			end
			members = list2
			redrawBar()
			syncRigs()
			if panel then
				closePanel()
				openPanel()
			end
		elseif verb == "Invite" and type(data) == "table" and type(data.userId) == "number" then
			showInvite(data.userId, tostring(data.name or "A friend"))
		elseif verb == "Notice" and type(data) == "string" then
			toast(data, true)
		elseif verb == "Follow" and type(data) == "table" and type(data.action) == "string" then
			if inLobby() and (data.action == "Play" or data.action == "PlayPond") then
				toast(`Joining {tostring(data.name or "your party")}'s match!`, true)
				onFollow(data.action)
			end
		end
	end)
	r:FireServer("Get")
end

return Party
