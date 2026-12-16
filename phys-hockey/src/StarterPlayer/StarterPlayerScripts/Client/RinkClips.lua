--!strict
-- Build 45: a real in-game clip of each rink's goal show, on the rink's item page only (the user
-- didn't want clips on the shop cards, and wanted real footage, not drawn effects). Each clip was
-- recorded in Studio Play: an empty rink, your skater on the attacking blue line, a snap shot into
-- the net, then the rink's own goal show from Fx. It plays as a flipbook: 45 frames at 12 fps
-- (3.75 s). Build 45b: re-shot at Studio's top render quality (Level21) and bigger, 504 x 284
-- each, packed 2 x 3 into eight 1024 sheets per rink (assets/rinkclips/clip45b_<Rink>_<n>.png). Vault: "Sprite Sheets and Frame Animation with
-- ImageRectOffset" (labels per sheet, all loaded and always drawn, so a frame change never swaps Image).
-- Build 46: the next frame cross-fades in, and nothing shows until every sheet IsLoaded.
-- The rink's photo stays underneath until the sheets have loaded.

local ContentProvider = game:GetService("ContentProvider")
local RunService = game:GetService("RunService")

local RinkClips = {}

local FPS = 12
local FRAMES = 45
local PER_SHEET = 6
local COLS = 2
local FW, FH = 504, 284
local STEP_X, STEP_Y = 512, 292
local FADE = 0.22 -- seconds of dip to black at the loop point

local SHEETS: { [string]: { string } } = {
	Arena = {
		"rbxassetid://90785453619135",
		"rbxassetid://85657698937587",
		"rbxassetid://96423469803632",
		"rbxassetid://130882142154359",
		"rbxassetid://75914708668008",
		"rbxassetid://106654693714271",
		"rbxassetid://116335458043841",
		"rbxassetid://119669750466356",
	},
	MoonBase = {
		"rbxassetid://128526178707558",
		"rbxassetid://108178723736064",
		"rbxassetid://83793890599194",
		"rbxassetid://139287994557727",
		"rbxassetid://108385008938389",
		"rbxassetid://138769259974447",
		"rbxassetid://84813529352920",
		"rbxassetid://82277667743503",
	},
	CandyLand = {
		"rbxassetid://100520635625838",
		"rbxassetid://132126300209233",
		"rbxassetid://135936671058627",
		"rbxassetid://96653700539469",
		"rbxassetid://123646874603592",
		"rbxassetid://126996030660327",
		"rbxassetid://85718773943183",
		"rbxassetid://139596081182328",
	},
	TropicalBeach = {
		"rbxassetid://139774822343699",
		"rbxassetid://130555676626228",
		"rbxassetid://93341972963735",
		"rbxassetid://73856153589240",
		"rbxassetid://105114624013140",
		"rbxassetid://105228262499856",
		"rbxassetid://106269465151238",
		"rbxassetid://114046725310720",
	},
	Volcano = {
		"rbxassetid://121704052542774",
		"rbxassetid://94724363025611",
		"rbxassetid://73667781277681",
		"rbxassetid://102041553685741",
		"rbxassetid://84419037680984",
		"rbxassetid://132237171829811",
		"rbxassetid://121401351177905",
		"rbxassetid://113040694859964",
	},
	NeonArcade = {
		"rbxassetid://114189926880471",
		"rbxassetid://74791162758282",
		"rbxassetid://103391686568860",
		"rbxassetid://102642011417270",
		"rbxassetid://91598883314634",
		"rbxassetid://130156049666982",
		"rbxassetid://73703218197367",
		"rbxassetid://89453068405676",
	},
	FrozenLake = {
		"rbxassetid://132408709738569",
		"rbxassetid://76102121828837",
		"rbxassetid://140583304967289",
		"rbxassetid://105295242028703",
		"rbxassetid://72977596014619",
		"rbxassetid://71951639897288",
		"rbxassetid://139776545328378",
		"rbxassetid://111381550135831",
	},
	Night = {
		"rbxassetid://97821661445059",
		"rbxassetid://86233575591318",
		"rbxassetid://109629578308878",
		"rbxassetid://88960207056107",
		"rbxassetid://82957555324306",
		"rbxassetid://104624107287758",
		"rbxassetid://131429650664750",
		"rbxassetid://116281336350218",
	},
	Timberline = {
		"rbxassetid://107778182006983",
		"rbxassetid://137225325063432",
		"rbxassetid://81009422108551",
		"rbxassetid://101062920248246",
		"rbxassetid://120548042262371",
		"rbxassetid://71448929149083",
		"rbxassetid://84421749697662",
		"rbxassetid://128720111488362",
	},
}
RinkClips.Sheets = SHEETS

function RinkClips.has(style: string?): boolean
	return style ~= nil and SHEETS[style] ~= nil
end

-- Plays the rink's clip on a loop over `holder` (it fills it) until `holder` leaves the screen.
function RinkClips.play(holder: GuiObject, style: string?)
	local ids = style and SHEETS[style]
	if not ids then
		return
	end
	local root = Instance.new("Frame")
	root.Name = "GoalClip"
	root.Size = UDim2.fromScale(1, 1)
	root.BackgroundTransparency = 1
	root.ClipsDescendants = true
	-- Build 46: visible from the start. An ImageLabel only loads (IsLoaded) once it is drawn, so
	-- the sheets must be on screen to load; an unloaded sheet is just see-through, so the photo or
	-- frame 1 shows until every sheet is in, and only then does the clip roll.
	root.Visible = true
	root.ZIndex = 2
	root.Parent = holder
	-- Build 46: two labels per sheet, and every one of them stays Visible the whole time.
	-- `base` labels are stacked opaque (the current frame's sheet is raised to the top), so each
	-- sheet's texture is drawn every frame and never has to come in fresh; a label switched on
	-- for its first frame showed nothing for a frame, and the rink photo flashed through (the
	-- user: "one frame cuts to like a random thing"). `blend` labels lay the NEXT frame over the
	-- current one with growing opacity, a cross-fade that turns 12 fps into smooth motion.
	local base: { ImageLabel } = {}
	local blend: { ImageLabel } = {}
	local function sheetLabel(name: string, id: string, z: number, transparency: number): ImageLabel
		local l = Instance.new("ImageLabel")
		l.Name = name
		l.Size = UDim2.fromScale(1, 1)
		l.BackgroundTransparency = 1
		l.Image = id
		l.ImageRectSize = Vector2.new(FW, FH)
		l.ScaleType = Enum.ScaleType.Crop
		l.ImageTransparency = transparency
		l.ZIndex = z
		l.Parent = root
		return l
	end
	for i, id in ids do
		base[i] = sheetLabel("Sheet" .. i, id, 2, 0)
		blend[i] = sheetLabel("Blend" .. i, id, 4, 1)
	end
	local dip = Instance.new("Frame")
	dip.Name = "Dip"
	dip.Size = UDim2.fromScale(1, 1)
	dip.BackgroundColor3 = Color3.new(0, 0, 0)
	dip.BackgroundTransparency = 1
	dip.BorderSizePixel = 0
	dip.ZIndex = 5
	dip.Parent = root
	-- A small "in-game clip" tag, top right (Build 45b: the item's description bar covers the
	-- bottom of the picture, and the slot tag sits top left).
	local tag = Instance.new("TextLabel")
	tag.Name = "ClipTag"
	tag.AnchorPoint = Vector2.new(1, 0)
	tag.Position = UDim2.new(1, -10, 0, 10)
	tag.Size = UDim2.fromOffset(0, 20)
	tag.AutomaticSize = Enum.AutomaticSize.X
	tag.BackgroundColor3 = Color3.new(0, 0, 0)
	tag.BackgroundTransparency = 0.45
	tag.Font = Enum.Font.GothamBlack
	tag.TextSize = 12
	tag.TextColor3 = Color3.new(1, 1, 1)
	tag.Text = "  ▶ GOAL SHOW  "
	tag.ZIndex = 6
	tag.Parent = root
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 4)
	corner.Parent = tag

	local function offsetOf(frame: number): (number, Vector2)
		local j = (frame - 1) % PER_SHEET
		return (frame - 1) // PER_SHEET + 1, Vector2.new((j % COLS) * STEP_X, (j // COLS) * STEP_Y)
	end
	local top, over = 1, 1
	local function show(frame: number, nextFrame: number, mix: number)
		local s, at = offsetOf(frame)
		if s ~= top then
			base[top].ZIndex = 2
			base[s].ZIndex = 3
			top = s
		end
		base[s].ImageRectOffset = at
		local s2, at2 = offsetOf(nextFrame)
		if s2 ~= over then
			blend[over].ImageTransparency = 1
			over = s2
		end
		blend[s2].ImageRectOffset = at2
		blend[s2].ImageTransparency = 1 - mix
	end
	base[1].ZIndex = 3
	show(1, 2, 0)

	task.spawn(function()
		-- Only roll once every sheet is really loaded (IsLoaded), so no frame is ever blank; the
		-- still frame 1 (or the photo) shows meanwhile. Gives up after 15 s and leaves the photo.
		task.spawn(function()
			pcall(function()
				ContentProvider:PreloadAsync(base)
			end)
		end)
		local giveUp = os.clock() + 15
		while root:IsDescendantOf(game) do
			local all = true
			for _, l in base do
				if not l.IsLoaded then
					all = false
					break
				end
			end
			if all then
				break
			end
			if os.clock() > giveUp then
				root:Destroy()
				return
			end
			task.wait(0.1)
		end
		if not root:IsDescendantOf(game) then
			return
		end
		root.Visible = true
		local start = os.clock()
		local len = FRAMES / FPS
		local conn: RBXScriptConnection? = nil
		conn = RunService.RenderStepped:Connect(function()
			if not root:IsDescendantOf(game) then
				if conn then
					conn:Disconnect()
				end
				return
			end
			local t = (os.clock() - start) % len
			local f = t * FPS
			local frame = math.clamp(math.floor(f) + 1, 1, FRAMES)
			-- No blend across the loop point (the dip to black covers it).
			local nextFrame = if frame < FRAMES then frame + 1 else frame
			show(frame, nextFrame, f - math.floor(f))
			-- Dip to black over the loop point: out over the last FADE, back in over the first.
			local a = if t > len - FADE then (t - (len - FADE)) / FADE elseif t < FADE then 1 - t / FADE else 0
			dip.BackgroundTransparency = 1 - 0.85 * a
		end)
	end)
end

return RinkClips
