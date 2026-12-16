--!strict
-- Player settings: defaults, limits and the key bindings. Shared so the server can clean a
-- saved or sent settings table with exactly the rules the client menu uses. Anything unknown
-- or out of range falls back to the default, so a bad save can never break controls.

local Settings = {}

export type Values = { [string]: any }

-- Number settings: { default, min, max, step }.
Settings.Numbers = table.freeze({
	sensitivity = table.freeze({ 0.5, 0.2, 10, 0.1 }), -- mouse and touch stick-spin speed (default 0.5 since Build 26; Build 60: up to 10, was 3)
	-- Build 52: the controller's own speed, apart from the mouse. Build 55: the right stick points
	-- the stick now, and this is how fast the stick follows it (1 = Stick.PadAimSpeed, 20 rad/s;
	-- 2 = the sim's top turn rate). The key stays padSpin so the saved value has a home.
	padSpin = table.freeze({ 1, 0.2, 10, 0.1 }), -- Build 60: 0.2-10 (was 0.3-2)
	-- Build 62: the phone swing pad's own speed. Until now it shared the mouse sensitivity, so a
	-- player who raised the mouse to 3+ (Build 60 allows 10) got a phone stick spinning 6x+ too
	-- fast, which also drained the spin meter and locked SHOOT. 1 = the old default feel.
	touchSpin = table.freeze({ 1, 0.2, 3, 0.1 }),
	-- Not shown in the menu: which defaults a saved table was made under (see sanitize).
	settingsVersion = table.freeze({ 4, 1, 99, 1 }),
	zoom = table.freeze({ 1, 0.6, 1.6, 0.05 }), -- camera distance
	fov = table.freeze({ 48, 36, 75, 1 }), -- camera field of view
	follow = table.freeze({ 6, 2, 14, 0.5 }), -- how tightly the camera follows
	deadzone = table.freeze({ 0.15, 0.05, 0.4, 0.01 }), -- gamepad stick deadzone
	volume = table.freeze({ 0.7, 0, 1, 0.05 }),
	uiScale = table.freeze({ 1, 0.8, 1.3, 0.05 }), -- player UI size, on top of the automatic fit
	zoomStep = table.freeze({ 0.1, 0.02, 0.3, 0.02 }), -- zoom per wheel notch
	camHeight = table.freeze({ 52, 30, 80, 1 }), -- camera height over the ice
	camBack = table.freeze({ 42, 18, 70, 1 }), -- how far behind the skater the camera sits
	camAhead = table.freeze({ 12, -10, 30, 1 }), -- how far up the ice the camera looks
	flipTime = table.freeze({ 0.3, 0, 0.5, 0.05 }), -- seconds the camera flip takes (0 = instant)
	-- Choices are stored as numbers (an index into the matching list below).
	stickColor = table.freeze({ 1, 1, 8, 1 }),
	puckColor = table.freeze({ 1, 1, 8, 1 }),
	trailGround = table.freeze({ 6, 1, 8, 1 }),
	trailAir = table.freeze({ 5, 1, 8, 1 }),
	nameSize = table.freeze({ 1, 0.6, 1.6, 0.05 }),
	minimapScale = table.freeze({ 1, 0.6, 1.6, 0.05 }),
	meterScale = table.freeze({ 1, 0.6, 1.8, 0.05 }),
	meterOpacity = table.freeze({ 1, 0.2, 1, 0.05 }),
	arena = table.freeze({ 1, 1, 4, 1 }), -- 1 = the match's own arena
	sfxVolume = table.freeze({ 1, 0, 1, 0.05 }), -- stick, puck and board sounds
	crowdVolume = table.freeze({ 1, 0, 1, 0.05 }),
	hornVolume = table.freeze({ 1, 0, 1, 0.05 }),
})

-- Labels for the number settings that are really choices.
Settings.Colors = table.freeze({
	{ "Yellow", Color3.fromRGB(255, 228, 30) }, -- Build 42: a cleaner lemon yellow (was 255, 214, 40)
	{ "Cyan", Color3.fromRGB(60, 220, 255) },
	{ "Pink", Color3.fromRGB(255, 90, 200) },
	{ "Lime", Color3.fromRGB(120, 240, 70) },
	{ "Blue", Color3.fromRGB(40, 110, 255) },
	{ "White", Color3.fromRGB(255, 255, 255) },
	{ "Orange", Color3.fromRGB(255, 140, 30) },
	{ "Red", Color3.fromRGB(240, 50, 50) },
})
Settings.Arenas = table.freeze({ "Match default", "Arena", "Night", "Timberline" })

Settings.Toggles = table.freeze({
	shake = true,
	invertSpin = false,
	reduceParticles = false,
	highContrast = false,
	nameTags = true,
	lowGraphics = false,
	matchCamera = true, -- movement keys follow the camera flip
	toggleLoft = false, -- puck lift key toggles instead of hold
	puckOutline = false, -- always outline the puck, not only when hidden
	teamRings = true,
	ownRing = true,
	ownName = true,
	minimap = true,
	showFps = false,
	showPing = true,
	scoreBug = true,
	camSmooth = true,
	shadows = true,
	bloom = true,
	grade = true,
	-- Build 49: the post-tutorial "change your controls" card has been shown (it shows once).
	controlsTipSeen = false,
})

-- Rebindable keyboard / mouse actions, in menu order. Gamepad buttons stay fixed.
Settings.Actions = table.freeze({
	{ id = "up", label = "Skate up", default = "W" },
	{ id = "down", label = "Skate down", default = "S" },
	{ id = "left", label = "Skate left", default = "A" },
	{ id = "right", label = "Skate right", default = "D" },
	{ id = "lift", label = "Stick lift", default = "MouseButton1" },
	{ id = "loft", label = "Puck lift", default = "MouseButton2" },
	{ id = "dash", label = "Dash", default = "LeftShift" },
	{ id = "brake", label = "Stop", default = "Space" },
	{ id = "flip", label = "Flip camera", default = "E" },
	{ id = "cursor", label = "Free cursor (hold)", default = "LeftAlt" },
	{ id = "reset", label = "Reset puck (practice)", default = "R" },
	{ id = "addPuck", label = "Add a puck (practice)", default = "P" },
	{ id = "goalie", label = "Goalie on / off (practice)", default = "G" },
	{ id = "hud", label = "Hide HUD", default = "F3" },
	{ id = "board", label = "Scoreboard (hold)", default = "Tab" },
})

-- Build 44: the phone controls' layout. Each item's resting centre (x, y as a fraction of the
-- screen) and size (s, a fraction of the screen height). Players drag and resize them in
-- Settings, Controls, EDIT TOUCH LAYOUT; a saved entry replaces the default.
Settings.TouchDefaults = table.freeze({
	MoveStick = table.freeze({ x = 0.16, y = 0.7, s = 0.3 }),
	AimPad = table.freeze({ x = 0.84, y = 0.7, s = 0.3 }),
	LIFT = table.freeze({ x = 0.66, y = 0.86, s = 0.16 }),
	CHIP = table.freeze({ x = 0.68, y = 0.62, s = 0.13 }),
	DASH = table.freeze({ x = 0.34, y = 0.86, s = 0.16 }),
	STOP = table.freeze({ x = 0.32, y = 0.62, s = 0.13 }),
	-- Build 49: the shot button (the controller's RT), above the swing thumb.
	SHOOT = table.freeze({ x = 0.86, y = 0.4, s = 0.2 }),
	-- Build 50: camera flip, bottom centre between DASH and LIFT (clear of both thumbs' sticks,
	-- the action buttons and Roblox's top bar).
	FLIP = table.freeze({ x = 0.5, y = 0.8, s = 0.11 }), -- above the stamina bars
})
Settings.TouchSize = table.freeze({ 0.09, 0.4 }) -- smallest and largest size allowed

-- A clean copy of a touch layout: only known items, every number in range.
function Settings.sanitizeTouch(raw: any): { [string]: { x: number, y: number, s: number } }
	local out = {}
	if type(raw) ~= "table" then
		return out
	end
	for id in Settings.TouchDefaults do
		local e = raw[id]
		if type(e) == "table" then
			local x, y, s = tonumber(e.x), tonumber(e.y), tonumber(e.s)
			if x and y and s and x == x and y == y and s == s then
				out[id] = {
					x = math.round(math.clamp(x, 0.02, 0.98) * 1000) / 1000,
					y = math.round(math.clamp(y, 0.05, 0.98) * 1000) / 1000,
					s = math.round(math.clamp(s, Settings.TouchSize[1], Settings.TouchSize[2]) * 1000) / 1000,
				}
			end
		end
	end
	return out
end

local MOUSE = { MouseButton1 = "Left click", MouseButton2 = "Right click", MouseButton3 = "Middle click" }
-- Keys that can never be bound: they belong to Roblox or the menus.
local RESERVED = { Escape = true, Slash = true, Backquote = true, F9 = true, F11 = true, F12 = true, Unknown = true }

local keyNames: { [string]: boolean } = {}
for _, item in Enum.KeyCode:GetEnumItems() do
	keyNames[item.Name] = true
end

function Settings.validBind(bind: any): boolean
	if type(bind) ~= "string" then
		return false
	end
	if MOUSE[bind] then
		return true
	end
	return keyNames[bind] == true and not RESERVED[bind] and string.sub(bind, 1, 6) ~= "Button" and string.sub(bind, 1, 4) ~= "DPad" and string.sub(bind, 1, 10) ~= "Thumbstick"
end

function Settings.bindLabel(bind: string): string
	if MOUSE[bind] then
		return MOUSE[bind]
	end
	local pretty = {
		LeftShift = "Left Shift", RightShift = "Right Shift", LeftControl = "Left Ctrl", RightControl = "Right Ctrl",
		LeftAlt = "Left Alt", RightAlt = "Right Alt", Space = "Space", Return = "Enter", Tab = "Tab",
		Up = "Up", Down = "Down", Left = "Left", Right = "Right", CapsLock = "Caps Lock",
	}
	return pretty[bind] or bind
end

function Settings.defaults(): Values
	local out: Values = {}
	for name, spec in Settings.Numbers do
		out[name] = spec[1]
	end
	for name, value in Settings.Toggles do
		out[name] = value
	end
	local binds = {}
	for _, action in Settings.Actions do
		binds[action.id] = action.default
	end
	out.binds = binds
	out.touch = {}
	return out
end

-- Returns a clean copy: every field present, in range, and every bind valid and unique.
function Settings.sanitize(raw: any): Values
	local out = Settings.defaults()
	if type(raw) ~= "table" then
		return out
	end
	for name, spec in Settings.Numbers do
		local n = tonumber(raw[name])
		if n and n == n and n > -math.huge and n < math.huge then
			out[name] = math.clamp(n, spec[2], spec[3])
		end
	end
	-- Build 26 made 0.5 the default sensitivity; a save from before that still on the old
	-- default of 1 moves to the new one (anyone who picked another value keeps it).
	if (tonumber(raw.settingsVersion) or 1) < 2 and tonumber(raw.sensitivity) == 1 then
		out.sensitivity = 0.5
	end
	-- Build 52: until now the one sensitivity slider also set the controller's spin speed. A save
	-- from before keeps the controller speed it had: padSpin starts at that slider's value over
	-- its default (0.5), so nobody's controller suddenly spins faster or slower.
	if (tonumber(raw.settingsVersion) or 1) < 3 and tonumber(raw.padSpin) == nil then
		local spec = Settings.Numbers.padSpin
		local step = spec[4]
		out.padSpin = math.clamp(math.round(out.sensitivity / 0.5 / step) * step, spec[2], spec[3])
	end
	-- Build 55: padSpin used to be how fast the right stick SPUN the stick; now it is how fast the
	-- stick follows where the right stick points. An old value means nothing here (a slow spin
	-- picked then would be a laggy stick now), so every save made before starts at the default.
	if (tonumber(raw.settingsVersion) or 1) < 4 then
		out.padSpin = Settings.Numbers.padSpin[1]
	end
	out.settingsVersion = 4
	for name in Settings.Toggles do
		if type(raw[name]) == "boolean" then
			out[name] = raw[name]
		end
	end
	out.touch = Settings.sanitizeTouch(raw.touch)
	if type(raw.binds) == "table" then
		local used: { [string]: boolean } = {}
		local wanted: { [string]: string } = {}
		for _, action in Settings.Actions do
			local bind = raw.binds[action.id]
			if Settings.validBind(bind) and not used[bind] then
				used[bind] = true
				wanted[action.id] = bind
			end
		end
		-- Actions left without a key get their default unless another action already took it.
		for _, action in Settings.Actions do
			local bind = wanted[action.id]
			if not bind then
				bind = if used[action.default] then "" else action.default
				used[bind] = true
			end
			out.binds[action.id] = bind
		end
	end
	return out
end

return Settings
