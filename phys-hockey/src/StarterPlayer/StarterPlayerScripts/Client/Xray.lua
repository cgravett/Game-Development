--!strict
-- See-through puck and stick: exactly the part of them that something hides is drawn in clean
-- yellow on top, with a thin darker rim, and nothing else.
--
-- How it draws: two full-screen ViewportFrames whose cameras copy the game camera every frame.
-- The lower one holds the rim (every piece a little fatter, in a darker shade), the upper one the
-- fill, so the rim only shows round the outside of the yellow shape. A ViewportFrame draws over
-- the 3D world, so a piece shows through anything, in the right place and in perspective. It is
-- plain GUI rendering, so it works the same in Studio and the live player (Highlight instances
-- drew in Studio but not in the Roblox Player).
--
-- Build 42: the stick's x-ray is the shape of the stick you hold, not the classic one. A
-- modelled stick's blade comes from StickOutlines (its meshes sliced into thin boxes in Blender);
-- a classic stick's from its own box parts; the shaft from its own shaft part. The hitbox is
-- unchanged (every stick plays like the classic one); this is only what is drawn.
--
-- What is hidden is worked out along the line to the camera against every skater (a drum for the
-- body and a ball for the head, solved exactly), the boards and the nets. Each piece is cut at
-- the exact points where it goes behind something, so only the blocked stretch is yellow. The
-- puck is cut the same way in thin strips, so a puck half behind a skater is half yellow.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("GameConfig"))
local Sim = require(Shared:WaitForChild("Sim"))
local Looks = require(Shared:WaitForChild("Looks"))
local Catalog = require(Shared:WaitForChild("Catalog"))
local StickOutlines = require(Shared:WaitForChild("StickOutlines"))

local Xray = {}

local DEFAULT = Color3.fromRGB(255, 228, 30)
local PUCK = Config.Puck
local ARENA = Config.Arena
local GOAL = Config.Goal
local EDGE = 0.07 -- the rim: every rim piece is this much fatter on each side than its fill
local SHAFT_SHOWN = 0.7 -- share of the shaft (from the blade up) that can glow; the top stays by the helmet
local SAMPLE = 0.1 -- studs between test points along a piece and across the puck
local REFINE = 8 -- halvings that place each cut (SAMPLE / 256: well under a pixel)
local SHORT = 0.13 -- a slice no longer than this is tested once, at its middle, not cut
local SPLIT_H = 0.35 -- a slice taller than this is tested as a lower and an upper half
local PUCK_STRIPS = 20 -- a part-hidden puck is drawn as this many strips, each cut where it goes behind
local POOL_MAX = 320
local ONE = CFrame.new()

-- Skater occluder: a drum for the body and a ball for the head and helmet.
-- (Sized for the in-match skater, which is drawn at Looks.PLAY_SCALE.)
local K = Looks.PLAY_SCALE
local BODY_R = 1.95 * K
local BODY_R2 = BODY_R * BODY_R
local BODY_TOP = 3.9 * K
local HEAD_Y = (Looks.HEAD_Y + 0.35) * K
local HEAD_R = 2.0 * K -- the helmet shell, a little wider than the head
local HEAD_R2 = HEAD_R * HEAD_R
local BOARD_TOP = ARENA.BoardHeight + 0.6 -- the boards with their cap and rail
local NET_TOP = math.max(GOAL.CrossbarHeight, GOAL.BackHeight)

-- The rim's shade of a tint: a little darker and a touch warmer (grey for white).
local function rimOf(c: Color3): Color3
	local h, s, v = c:ToHSV()
	if s < 0.15 then
		return Color3.fromHSV(h, s, v * 0.6)
	end
	return Color3.fromHSV((h - 0.03) % 1, math.min(1, s + 0.1), v * 0.8)
end

local gui: ScreenGui? = nil
local view: ViewportFrame -- the fill
local edgeView: ViewportFrame -- the rim, under the fill
local viewCamera: Camera
local edgeCamera: Camera
local pool: { Part } = {}
local edgePool: { Part } = {}
local used = 0
local puckCopy: Part
local puckEdge: Part
local extraCopies: { Part } = {} -- Build 40: one round copy per extra practice puck
local extraEdges: { Part } = {}
local puckAlways = false
local stickTint = DEFAULT
local puckTint = DEFAULT
local stickRim = rimOf(DEFAULT)
local puckRim = rimOf(DEFAULT)

-- Settings: glow colours, and whether the whole puck is lit all the time.
function Xray.setColors(stick: Color3, puck: Color3)
	stickTint, puckTint = stick, puck
	stickRim, puckRim = rimOf(stick), rimOf(puck)
	if puckCopy then
		puckCopy.Color = puck
		puckEdge.Color = puckRim
	end
end

function Xray.setPuckAlways(on: boolean)
	puckAlways = on
end

local function copyPart(name: string, color: Color3, parent: Instance): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = false
	p.Material = Enum.Material.SmoothPlastic
	p.Color = color
	p.Transparency = 1
	p.Size = Vector3.new(0.2, 0.2, 0.2)
	p.Parent = parent
	return p
end

-- The whole-puck glow: a round copy the puck's size, and its rim a little fatter.
local function newPuckPair(name: string): (Part, Part)
	local fill = copyPart(name, puckTint, view)
	fill.Shape = Enum.PartType.Cylinder
	local d = PUCK.Radius * 2
	fill.Size = Vector3.new(PUCK.Thickness, d, d)
	local rim = copyPart(name .. "Rim", puckRim, edgeView)
	rim.Shape = Enum.PartType.Cylinder
	rim.Size = fill.Size + Vector3.new(EDGE * 2, EDGE * 2, EDGE * 2)
	return fill, rim
end

local function newView(name: string, z: number, parent: Instance): (ViewportFrame, Camera)
	local frame = Instance.new("ViewportFrame")
	frame.Name = name
	frame.Size = UDim2.fromScale(1, 1)
	frame.BackgroundTransparency = 1
	frame.ImageTransparency = 0
	frame.ZIndex = z
	-- Flat colour: full ambient light and no sun, so each piece is exactly its own colour.
	frame.Ambient = Color3.new(1, 1, 1)
	frame.LightColor = Color3.new(0, 0, 0)
	frame.Parent = parent
	local cam = Instance.new("Camera")
	cam.Name = name .. "Camera"
	cam.Parent = frame
	frame.CurrentCamera = cam
	return frame, cam
end

-- `_parent` is kept for the old call (Xray.init(workspace)); everything lives in the PlayerGui.
function Xray.init(_parent: Instance?)
	local playerGui = Players.LocalPlayer:WaitForChild("PlayerGui")
	local screen = Instance.new("ScreenGui")
	screen.Name = "Xray"
	screen.IgnoreGuiInset = true -- the frames must cover the exact 3D view, under the top bar too
	screen.ScreenInsets = Enum.ScreenInsets.None
	screen.ResetOnSpawn = false
	screen.DisplayOrder = -10 -- under every HUD and menu
	screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	screen:SetAttribute("SkipAutoScale", true)
	gui = screen

	edgeView, edgeCamera = newView("XrayRim", 1, screen)
	view, viewCamera = newView("XrayView", 2, screen)

	table.clear(pool)
	table.clear(edgePool)
	table.clear(extraCopies)
	table.clear(extraEdges)
	used = 0
	puckCopy, puckEdge = newPuckPair("Puck")
	screen.Parent = playerGui
end

-- True while the gui is still in the PlayerGui (anything that clears it gets a fresh one).
local function intact(): boolean
	local g = gui
	return g ~= nil
		and g.Parent ~= nil
		and view.Parent == g
		and edgeView.Parent == g
		and puckCopy.Parent == view
		and puckEdge.Parent == edgeView
end

type Skater = { x: number, z: number }

-- True when the straight line from `target` to the camera passes through a skater, the boards
-- or a net. A skater whose body the point is inside (the top of your own stick, at your chest)
-- is left out: it can't tell what is in front of what there.
local function hidden(camera: Vector3, target: Vector3, skaters: { Skater }): boolean
	local ray = camera - target
	local length = ray.Magnitude
	if length < 1e-3 then
		return false
	end
	local dx, dy, dz = ray.X / length, ray.Y / length, ray.Z / length
	if dy <= 1e-3 then
		return false -- the game camera always looks down from above
	end
	local flat = math.sqrt(dx * dx + dz * dz)

	-- Skaters, solved exactly: the ray against an upright drum, then against a ball.
	local a = dx * dx + dz * dz
	for _, s in skaters do
		local ox, oz = target.X - s.x, target.Z - s.z
		local c = ox * ox + oz * oz - BODY_R2
		if c >= 0 then
			local tTop = math.min(length, (BODY_TOP - target.Y) / dy)
			if tTop > 0 and a > 1e-9 then
				local b = 2 * (ox * dx + oz * dz)
				local disc = b * b - 4 * a * c
				if disc > 0 then
					local r = math.sqrt(disc)
					local t0, t1 = (-b - r) / (2 * a), (-b + r) / (2 * a)
					if t1 > 0 and t0 < tTop then
						return true
					end
				end
			end
			local hy = target.Y - HEAD_Y
			local b2 = ox * dx + hy * dy + oz * dz
			local disc2 = b2 * b2 - (ox * ox + hy * hy + oz * oz - HEAD_R2)
			if disc2 > 0 then
				local r = math.sqrt(disc2)
				if -b2 + r > 0 and -b2 - r < length then
					return true
				end
			end
		end
	end

	-- The boards: only near them (everything within reach of the line below the cap is ice).
	local tBoard = math.min(length, (BOARD_TOP - target.Y) / dy)
	if tBoard > 0 and not Sim.insideRink(target.X, target.Z, tBoard * flat + 0.05) then
		local t = 0
		while true do
			local px, pz = target.X + dx * t, target.Z + dz * t
			if not Sim.insideRink(px, pz, 0) then
				return true
			end
			if t >= tBoard then
				break
			end
			t = math.min(tBoard, t + SAMPLE)
		end
	end

	-- The nets: only near one (inside the netting, under its top).
	local tNet = math.min(length, (NET_TOP - target.Y) / dy)
	if tNet > 0.3 then
		local reach = tNet * flat + 0.5
		local depth0 = Sim.netFrame(target.X, target.Z)
		if depth0 > -reach and depth0 < GOAL.Depth + reach then
			local t = 0.3
			while t <= tNet do
				local p = target + Vector3.new(dx, dy, dz) * t
				local depth, across = Sim.netFrame(p.X, p.Z)
				if Sim.insideNet(depth, across) and p.Y < Sim.netRoofAt(depth) then
					return true
				end
				t += SAMPLE
			end
		end
	end
	return false
end

-- The hidden stretches of the straight line a -> b, as fractions along it: fills `out` with
-- start, finish pairs and returns how many. Each cut is placed by halving between two tests.
local runs: { number } = {}
local function hiddenRuns(a: Vector3, b: Vector3, eye: Vector3, skaters: { Skater }): number
	local n = math.clamp(math.ceil((b - a).Magnitude / SAMPLE), 2, 60)
	local prevU, prevH = 0, hidden(eye, a, skaters)
	local start: number? = if prevH then 0 else nil
	local count = 0
	for i = 1, n do
		local u = i / n
		local h = hidden(eye, a:Lerp(b, u), skaters)
		if h ~= prevH then
			local lo, hi = prevU, u
			for _ = 1, REFINE do
				local mid = (lo + hi) / 2
				if hidden(eye, a:Lerp(b, mid), skaters) == prevH then
					lo = mid
				else
					hi = mid
				end
			end
			local edge = (lo + hi) / 2
			if h then
				start = edge
			elseif start then
				count += 1
				runs[2 * count - 1], runs[2 * count] = start, edge
				start = nil
			end
		end
		prevU, prevH = u, h
	end
	if start then
		count += 1
		runs[2 * count - 1], runs[2 * count] = start, 1
	end
	return count
end

-- Shows the next fill piece and its rim at `cf` (false once the pool is full).
local function put(cf: CFrame, size: Vector3, color: Color3, rimColor: Color3): boolean
	if used >= POOL_MAX then
		return false
	end
	used += 1
	local p, e = pool[used], edgePool[used]
	if not p then
		p = copyPart("Piece" .. used, color, view)
		e = copyPart("Rim" .. used, rimColor, edgeView)
		pool[used], edgePool[used] = p, e
	end
	if p.Color ~= color then
		p.Color = color
	end
	if e.Color ~= rimColor then
		e.Color = rimColor
	end
	p.CFrame, e.CFrame = cf, cf
	p.Size = size
	e.Size = size + Vector3.new(EDGE * 2, EDGE * 2, EDGE * 2)
	p.Transparency, e.Transparency = 0, 0
	return true
end

-- Draws the hidden stretches of one straight stick piece from a to b, with the piece's cross-
-- section `w` (across `up` and the line) x `h` (along `up`). False once the pool is full.
local function drawStretch(a: Vector3, b: Vector3, up: Vector3, w: number, h: number, eye: Vector3, skaters: { Skater }): boolean
	local along = b - a
	local len = along.Magnitude
	if len < 1e-3 then
		return true
	end
	local dir = along / len
	if len <= SHORT then
		local mid = (a + b) / 2
		if hidden(eye, mid, skaters) then
			return put(CFrame.lookAt(mid, mid + dir, up), Vector3.new(w, h, len), stickTint, stickRim)
		end
		return true
	end
	local count = hiddenRuns(a, b, eye, skaters)
	for i = 1, count do
		local p0 = a + along * runs[2 * i - 1]
		local p1 = a + along * runs[2 * i]
		local mid = (p0 + p1) / 2
		if not put(CFrame.lookAt(mid, mid + dir, up), Vector3.new(w, h, math.max(0.02, (p1 - p0).Magnitude)), stickTint, stickRim) then
			return false
		end
	end
	return true
end

-- One box of a blade, given in the frame `F` (X thickness, Y up, Z heel (+) to toe (-)): its
-- hidden stretches, cut along its length; a tall box as two halves, so a cut across its height
-- is placed too.
local function drawBox(F: CFrame, z0: number, z1: number, y0: number, y1: number, x0: number, x1: number, eye: Vector3, skaters: { Skater }): boolean
	local w, h = x1 - x0, y1 - y0
	local xc = (x0 + x1) / 2
	local n = if h > SPLIT_H then 2 else 1
	local hh = h / n
	local up = F.UpVector
	for k = 1, n do
		local yc = y0 + (k - 0.5) * hh
		if not drawStretch(F * Vector3.new(xc, yc, z1), F * Vector3.new(xc, yc, z0), up, w, hh, eye, skaters) then
			return false
		end
	end
	return true
end

-- What the x-ray draws for one rig's stick, worked out once per rig (a new stick is a new rig).
type Shape = {
	shaft: BasePart?, -- the piece that spans the shaft (runs along its X; +X is the blade end)
	row: Looks.StickPiece?, -- a modelled blade piece, to find the blade-row frame from
	set: CFrame, -- the blade-row frame inside the blade frame (the Reaper Scythe's is turned)
	boxes: { number }?, -- StickOutlines boxes, in the blade-row frame
	parts: { BasePart }, -- a classic blade: its own box parts
}
local shapes: { [any]: Shape } = setmetatable({} :: any, { __mode = "k" })

local function shapeOf(rig: Looks.Rig): Shape
	local known = shapes[rig]
	if known then
		return known
	end
	local item = Catalog.ById[rig.look.stick]
	local style = item and item.style
	local shaft: BasePart? = nil
	local best = 0
	local row: Looks.StickPiece? = nil
	local parts: { BasePart } = {}
	for _, piece in rig.stick do
		local p = piece.part
		if piece.stretch then
			local cross = p.Size.Y * p.Size.Z
			if cross > best and p.Transparency < 0.7 then
				shaft, best = p, cross
			end
		elseif piece.on == "blade" then
			if p:IsA("MeshPart") then
				row = row or piece
			elseif p.Transparency < 0.7 then
				table.insert(parts, p)
			end
		end
	end
	local boxes = if style then StickOutlines[style] else nil
	local shape: Shape = {
		shaft = shaft,
		row = if boxes then row else nil,
		set = if style then Looks.BLADE_ROW_SET[style] or ONE else ONE,
		boxes = if row then boxes else nil,
		parts = parts,
	}
	shapes[rig] = shape
	return shape
end

local function drawStick(rig: Looks.Rig, eye: Vector3, skaters: { Skater })
	local shape = shapeOf(rig)
	local shaft = shape.shaft
	if shaft then
		local cf = shaft.CFrame
		local half = shaft.Size.X / 2
		local low = cf * Vector3.new(half, 0, 0)
		local high = cf * Vector3.new(half - shaft.Size.X * SHAFT_SHOWN, 0, 0)
		if not drawStretch(low, high, cf.UpVector, shaft.Size.Z, shaft.Size.Y, eye, skaters) then
			return
		end
	end
	local row, boxes = shape.row, shape.boxes
	if row and boxes then
		-- The blade frame from where this piece sits in it, then the row frame inside that.
		local F = row.part.CFrame * row.at:Inverse() * shape.set
		for i = 1, #boxes, 6 do
			if not drawBox(F, boxes[i], boxes[i + 1], boxes[i + 2], boxes[i + 3], boxes[i + 4], boxes[i + 5], eye, skaters) then
				return
			end
		end
	else
		for _, p in shape.parts do
			local s = p.Size
			if not drawBox(p.CFrame, -s.Z / 2, s.Z / 2, -s.Y / 2, s.Y / 2, -s.X / 2, s.X / 2, eye, skaters) then
				return
			end
		end
	end
end

local function showPair(fill: Part, rim: Part, cf: CFrame?)
	if cf then
		fill.CFrame, rim.CFrame = cf, cf
		fill.Transparency, rim.Transparency = 0, 0
	else
		fill.Transparency, rim.Transparency = 1, 1
	end
end

-- The puck: nothing when it is all in view, the whole round copy when it is all hidden, and
-- otherwise strips cut where they go behind something.
local RIM = 8
local function drawPuck(puck: BasePart, eye: Vector3, skaters: { Skater }, fill: Part, rim: Part)
	local cf = puck.CFrame
	local axis = cf.RightVector -- a cylinder part runs along its X
	if axis.Y < 0 then
		axis = -axis
	end
	local top = cf.Position + axis * (PUCK.Thickness / 2)
	local look = (cf.Position - eye).Unit
	local fwd = look - axis * look:Dot(axis)
	if fwd.Magnitude < 1e-3 then
		fwd = cf.UpVector
	end
	fwd = fwd.Unit
	local across = fwd:Cross(axis).Unit
	local R = PUCK.Radius

	if puckAlways then
		showPair(fill, rim, cf)
		return
	end
	-- Quick look: the middle and points around the rim.
	local h = hidden(eye, top, skaters)
	local anyHidden, allHidden = h, h
	for i = 1, RIM do
		local ang = (i / RIM) * 2 * math.pi
		local p = top + (across * math.cos(ang) + fwd * math.sin(ang)) * (R * 0.95)
		local hh = hidden(eye, p, skaters)
		anyHidden = anyHidden or hh
		allHidden = allHidden and hh
	end
	if allHidden then
		showPair(fill, rim, cf)
		return
	end
	showPair(fill, rim, nil)
	if not anyHidden then
		return
	end

	local w = 2 * R / PUCK_STRIPS
	for i = 1, PUCK_STRIPS do
		local x = -R + (i - 0.5) * w
		local half = math.sqrt(math.max(0, R * R - x * x))
		local a = top + across * x - fwd * half
		local b = top + across * x + fwd * half
		local count = hiddenRuns(a, b, eye, skaters)
		for j = 1, count do
			local p0, p1 = a:Lerp(b, runs[2 * j - 1]), a:Lerp(b, runs[2 * j])
			local mid = (p0 + p1) / 2 - axis * (PUCK.Thickness / 2)
			if not put(CFrame.lookAt(mid, mid + fwd, axis), Vector3.new(w + 0.01, PUCK.Thickness, math.max(0.02, (p1 - p0).Magnitude)), puckTint, puckRim) then
				return
			end
		end
	end
end

local function hideFrom(first: number, last: number)
	for i = first, last do
		local p, e = pool[i], edgePool[i]
		if p then
			p.Transparency = 1
		end
		if e then
			e.Transparency = 1
		end
	end
end

local function hideAll()
	hideFrom(1, #pool)
	used = 0
	if puckCopy then
		showPair(puckCopy, puckEdge, nil)
	end
	for i, copy in extraCopies do
		showPair(copy, extraEdges[i], nil)
	end
end

-- `rig` is the local skater's rig (nil when you aren't on the ice); `skaters` are every visible
-- skater's render state; `puck` is where the puck is drawn (nil when it is hidden); `more` are
-- any other pucks on the ice (practice's extra pucks, Build 40).
function Xray.update(camera: Camera, _dt: number, rig: Looks.Rig?, skaters: { Skater }, puck: BasePart?, more: { BasePart }?)
	if not gui then
		return
	end
	if not intact() then
		if gui then
			gui:Destroy()
		end
		Xray.init()
	end
	local g = gui :: ScreenGui
	g.Enabled = true
	viewCamera.CFrame, edgeCamera.CFrame = camera.CFrame, camera.CFrame
	viewCamera.FieldOfView, edgeCamera.FieldOfView = camera.FieldOfView, camera.FieldOfView
	local eye = camera.CFrame.Position
	local before = used
	used = 0

	-- Stick: the hidden stretches of the lower shaft and the blade, in the held stick's shape.
	if rig then
		drawStick(rig, eye, skaters)
	end

	-- Puck: only what is hidden (or all of it, with "puck outline" on).
	if puck and puck.Position.Y > -1 then
		drawPuck(puck, eye, skaters, puckCopy, puckEdge)
	else
		showPair(puckCopy, puckEdge, nil)
	end
	-- Build 40: practice's extra pucks (+ PUCK) glow through too, each with its own round copy.
	local n = if more then #more else 0
	for i = 1, n do
		local copy, edge = extraCopies[i], extraEdges[i]
		if not copy then
			copy, edge = newPuckPair("ExtraPuck" .. i)
			extraCopies[i], extraEdges[i] = copy, edge
		end
		if copy.Color ~= puckTint then
			copy.Color = puckTint
			edge.Color = puckRim
		end
		local p = (more :: { BasePart })[i]
		if p.Parent and p.Position.Y > -1 then
			drawPuck(p, eye, skaters, copy, edge)
		else
			showPair(copy, edge, nil)
		end
	end
	for i = n + 1, #extraCopies do
		showPair(extraCopies[i], extraEdges[i], nil)
	end

	hideFrom(used + 1, math.max(before, used))
end

function Xray.hide()
	if gui then
		hideAll()
		gui.Enabled = false
	end
end

return Xray
