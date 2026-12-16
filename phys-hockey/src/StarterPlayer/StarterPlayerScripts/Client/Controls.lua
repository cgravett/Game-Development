--!strict
-- Turns physical input into semantic intent for keyboard and mouse, gamepad and touch.
-- Movement and aim are converted to world space using the camera's rink orientation, and
-- chat or menu focus always releases every control.

local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Config = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("GameConfig"))
local Settings = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Settings"))

local Prefs = require(script.Parent:WaitForChild("Prefs"))

local Controls = {}

local TURN_PER_PIXEL = Config.Stick.MouseTurnPerPixel

local enabled = false
-- Build 54: reasons gameplay input is held off while a menu covers the game (the in-game menu and
-- Settings, the controls tip), by name. See Controls.block.
local blocks: { [string]: boolean } = {}
local function blocked(): boolean
	return next(blocks) ~= nil
end
-- Build 54 review: controller buttons that were down when the last block ended (the B or A that
-- closed the menu or the tip). They count as up until they are let go, so closing with B never
-- also stops the skater, and A on RESUME never dashes.
local stale: { [Enum.KeyCode]: boolean } = {}
local STALE_KEYS = { Enum.KeyCode.ButtonA, Enum.KeyCode.ButtonB, Enum.KeyCode.ButtonL2, Enum.KeyCode.ButtonL3 }
local function padDown(key: Enum.KeyCode): boolean
	local down = UserInputService:IsGamepadButtonDown(Enum.UserInputType.Gamepad1, key)
	if stale[key] and not down then
		stale[key] = nil -- let go (even if its InputEnded never came: unplugged, focus lost)
	end
	return down and not stale[key]
end
-- The stick's angle around the body. Horizontal mouse movement turns it; the distance from the
-- body never changes. nil until the first sample, which starts it pointing up the rink.
local aimAngle: number? = nil
local READY_ANGLE = 0.7 -- radians toward screen-right from straight up the screen
-- Hold Left Alt to free the cursor (for clicking menu buttons) while in a match.
local cursorFree = false
-- Other reasons the cursor is free (the held scoreboard, the in-game menu), by name.
local cursorHolds: { [string]: boolean } = {}
-- Stick lift (left mouse / RB) raises the blade over the puck; puck lift (right mouse / LB)
-- opens the blade face for chips. You shoot by swinging the stick (RT does a fast swing for you).
local mouseLift = false
local mouseLoft = false
local padLift = false
local padLoft = false
local touchLift = false
local touchLoft = false -- Build 50: a toggle on phones (tap CHIP on, tap it off)
local touchSprint = false
-- A dash press is latched until the next sim tick so a quick tap is never missed.
local dashTap = false
local touchBrake = false
local leftStick = Vector2.zero
local padLeft = Vector2.zero
local padRight = Vector2.zero
-- Build 55: the right stick pointing the stick (see stepPad).
local padTarget: number? = nil -- the world angle the right stick last pointed at
local padSweep = 0 -- latched way round (+1 / -1) for a flick through the middle, 0 = shortest
local padFrame = 0 -- the screenForward the target was read in
local padHeld: Vector2? = nil -- the thumb's direction when the screen turned round under it
-- Build 49: the touch swing pad's sideways push (-1..1). It spins the stick at a rate exactly
-- like the controller's right stick, instead of pointing it at any of 360 degrees.
local touchSpin = 0
local lastAim = Vector2.new(0.7, 0)
local deadzone = 0.15
local touchGui: Frame? = nil
-- Build 50: redraws the CHIP button for touchLoft (set once the touch buttons exist).
local showChip: () -> () = function() end

local function applyDeadzone(v: Vector2): Vector2
	local m = v.Magnitude
	if m < deadzone then
		return Vector2.zero
	end
	return v / m * math.min(1, (m - deadzone) / (1 - deadzone))
end

-- The stick angle the mouse is holding right now, read every rendered frame so the local stick
-- is drawn smoothly between fixed sim ticks. nil when the mouse isn't steering the stick.
function Controls.liveAim(): number?
	if enabled and UserInputService.MouseBehavior == Enum.MouseBehavior.LockCenter then
		return aimAngle
	end
	return nil
end

-- Frees the mouse cursor while `on` for the named reason (several can overlap).
function Controls.holdCursor(reason: string, on: boolean)
	cursorHolds[reason] = if on then true else nil
end

function Controls.setEnabled(on: boolean)
	enabled = on
	if not on then
		mouseLift, mouseLoft, padLift, padLoft = false, false, false, false
		touchLift, touchLoft, touchSprint, touchBrake = false, false, false, false
		showChip()
		dashTap = false
		Controls.cancelShot()
		leftStick = Vector2.zero
		touchSpin = 0
		padTarget, padSweep, padHeld = nil, 0, nil
		aimAngle = nil
		UserInputService.MouseBehavior = Enum.MouseBehavior.Default
		UserInputService.MouseIconEnabled = true
	end
	if touchGui then
		touchGui.Visible = on and not blocked()
		if not on and Controls.releaseTouches then
			Controls.releaseTouches()
		end
	end
end

-- Build 54: while any reason holds it, the skater gets no input from this player: no skating,
-- stick turning, Shoot, lift, chip, dash or stop, from keys, mouse, controller or touch. The
-- match itself runs on (the server keeps simulating; other players are untouched), and the
-- skater just coasts. Everything held is let go now, so nothing carries on behind the menu or
-- fires when it closes (a Shoot pressed in the menu is never queued). Once the last reason is
-- gone, only presses made after that count; a stick still pushed steers again at once, as it
-- does after any menu.
function Controls.block(reason: string, on: boolean)
	local was = blocked()
	blocks[reason] = if on then true else nil
	if blocked() and not was then
		mouseLift, mouseLoft, padLift, padLoft = false, false, false, false
		touchLift, touchLoft, touchSprint, touchBrake = false, false, false, false
		showChip()
		dashTap = false
		touchSpin = 0
		leftStick = Vector2.zero
		padTarget, padSweep, padHeld = nil, 0, nil -- Build 55: no sweep carries on behind a menu
		Controls.cancelShot()
		if Controls.releaseTouches then
			Controls.releaseTouches()
		end
	elseif was and not blocked() then
		table.clear(stale)
		for _, key in STALE_KEYS do
			if UserInputService:IsGamepadButtonDown(Enum.UserInputType.Gamepad1, key) then
				stale[key] = true
			end
		end
	end
	if touchGui then
		touchGui.Visible = enabled and not blocked()
	end
end

function Controls.isBlocked(): boolean
	return blocked()
end

local function chatFocused(): boolean
	return UserInputService:GetFocusedTextBox() ~= nil
end

UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
	if not enabled or blocked() then
		return
	end
	if processed then
		return
	end
	if Prefs.matches("lift", input) then
		mouseLift = true
	elseif Prefs.matches("loft", input) then
		-- Settings: puck lift can toggle (press once on, once off) instead of hold.
		mouseLoft = if Prefs.get("toggleLoft") then not mouseLoft else true
	elseif input.KeyCode == Enum.KeyCode.ButtonR2 then
		-- Build 55: RT is stick lift (it was RB; RT's spin shot is gone: the right stick sweeps).
		padLift = true
	elseif input.KeyCode == Enum.KeyCode.ButtonL1 then
		-- Build 55: LB follows the same puck-lift toggle setting as the key.
		padLoft = if Prefs.get("toggleLoft") then not padLoft else true
	end
	-- Dash: Left Shift, or A (L3 too, for players used to clicking the stick to sprint).
	if Prefs.matches("dash", input) or input.KeyCode == Enum.KeyCode.ButtonA or input.KeyCode == Enum.KeyCode.ButtonL3 then
		dashTap = true
	end
end)

UserInputService.InputEnded:Connect(function(input: InputObject)
	stale[input.KeyCode] = nil
	if Prefs.matches("lift", input) then
		mouseLift = false
	elseif Prefs.matches("loft", input) then
		if not Prefs.get("toggleLoft") then
			mouseLoft = false
		end
	elseif input.KeyCode == Enum.KeyCode.ButtonR2 then
		padLift = false
	elseif input.KeyCode == Enum.KeyCode.ButtonL1 then
		if not Prefs.get("toggleLoft") then
			padLoft = false
		end
	end
end)

UserInputService.InputChanged:Connect(function(input: InputObject)
	if input.KeyCode == Enum.KeyCode.Thumbstick1 then
		padLeft = Vector2.new(input.Position.X, input.Position.Y)
	elseif input.KeyCode == Enum.KeyCode.Thumbstick2 then
		-- Build 55: the right stick points the stick again (see stepPad), it no longer spins it.
		padRight = Vector2.new(input.Position.X, input.Position.Y)
	end
end)

-- Called first thing every rendered frame, before the fixed steps: while the mouse is locked,
-- its sideways movement spins the stick around the body, in that same frame. Moving the mouse
-- up or down does nothing, and with the mouse still the stick never moves.
-- Swing speed has a fixed top speed: small mouse moves turn the stick by exactly that much, and
-- any faster movement swings it at one steady speed instead of speeding up with the hand (or
-- with Windows pointer acceleration). Any extra movement is dropped, never stored.
local MAX_TURN_PER_FRAME = 2.4 -- under half a turn, so a wild flick can't wrap the wrong way
local SWING_SPEED = Config.Stick.MouseSwingSpeed
-- The touch swing pad spins at up to SWING_PAD_SPIN radians a second at a full drag (times the
-- sensitivity slider). Build 55: the controller no longer spins: its right stick points the
-- stick (stepPad below), so this is the swing pad's alone.
local SWING_PAD_SPIN = 9 * 1.7
-- Build 62: the pad has its own speed setting (touchSpin, 1 = default) and no longer reads the
-- mouse sensitivity. 1 gives what the old default (sensitivity 0.5) gave: up to 7.65 rad/s.
local TOUCH_SPIN_BASE = 0.5
-- Build 51: the controller and touch Shoot is a spin. The stick turns one full turn in
-- Stick.SpinShotTime (SPIN_TICKS fixed ticks) from wherever it points at the press (shotYaw).
-- The press frame carries input.spin and the sim drives the turn (Sim.stepStick), so a client
-- can't choose its speed. Nothing turns the stick during the spin (mouse, right stick, swing pad,
-- camera flip). Skating, dash and stop still work; the blade stays down (lift is ignored) so CHIP
-- still lifts what it hits.
-- Build 57: the strike goes through the Build 46 token again: the first valid contact in the
-- turn launches the puck once along where the stick pointed at the press (Builds 54-56 moved it
-- by bare contact, which sent it off the blade's sweep).
-- Build 55: the Shoot is the phone SHOOT button only (the controller sweeps with the right
-- stick). It is Stick.SpinShotTime (0.25 s) and turns the way Main.chooseSpin picks
-- (Sim.shotSpinDir: the blade's path at the puck heads up the screen), not always the forehand:
-- a fixed way round sent half of all shots more than 90 degrees off screen up.
local TICK = Config.Tick
local SPIN_TICKS = math.round(Config.Stick.SpinShotTime / TICK)
-- A new spin may start only once the sim's stick is IDLE again: the spin's ACTIVE window plus
-- Recovery, counted from the press frame (plus a tick of margin).
local BUSY_TICKS = math.ceil((Config.Stick.SpinShotTime + TICK * 0.5 + Config.Stick.RecoveryTime) / TICK) + 2
local SHOT_IDLE, SHOT_SPIN = 0, 1
local FOREHAND = -1
local shotPhase = SHOT_IDLE
local shotTick = 0
local shotYaw = 0
local spinDir = FOREHAND
local shotQueued = false -- a press waiting for the stick to be free (at most one)
local queuedYaw: number? = nil
local ticksSinceSpin = 1e9
local function wrapAngle(a: number): number
	return (a + math.pi) % (2 * math.pi) - math.pi
end
function Controls.pollMouse(dt: number)
	if
		enabled
		and not blocked()
		and aimAngle
		and shotPhase == SHOT_IDLE
		and UserInputService.MouseBehavior == Enum.MouseBehavior.LockCenter
		and UserInputService:GetFocusedTextBox() == nil
	then
		local dx = UserInputService:GetMouseDelta().X
		if dx ~= 0 then
			local turn = TURN_PER_PIXEL * Prefs.get("sensitivity") * (if Prefs.get("invertSpin") then -1 else 1)
			local cap = math.min(MAX_TURN_PER_FRAME, SWING_SPEED * Prefs.get("sensitivity") * math.max(dt, 1 / 240))
			local step = math.clamp(dx * turn, -cap, cap)
			aimAngle = ((aimAngle :: number) + step + math.pi) % (2 * math.pi) - math.pi
		end
	end
	if enabled and not blocked() and aimAngle and shotPhase == SHOT_IDLE and UserInputService:GetFocusedTextBox() == nil then
		local spin = 0
		-- The touch swing pad: drag left and the stick spins left, drag right and it spins right,
		-- faster the further you drag (squared, so small drags make fine adjustments). It only
		-- sets how fast the stick turns; shot power is never scaled by it.
		local x = touchSpin
		if math.abs(x) > deadzone then
			local t = (math.abs(x) - deadzone) / (1 - deadzone)
			spin = math.sign(x) * t * t * SWING_PAD_SPIN * TOUCH_SPIN_BASE * Prefs.get("touchSpin") * (if Prefs.get("invertSpin") then -1 else 1)
		end
		if spin ~= 0 then
			local step = math.clamp(spin * dt, -MAX_TURN_PER_FRAME, MAX_TURN_PER_FRAME)
			aimAngle = ((aimAngle :: number) + step + math.pi) % (2 * math.pi) - math.pi
		end
	end
end

-- Build 55: the controller's right stick POINTS the stick: wherever the thumb pushes (on screen)
-- is where the blade goes round the body, and holding a direction holds it there. It uses the
-- frame the right stick used before Build 44 and that skating still uses: screen up is world
-- X * screenForward, screen right is world Z * screenForward, and screenForward already carries
-- the camera flip (Main passes screenForward * moveFlip()), so after a flip up is still up.
-- The stick never jumps: each fixed tick it turns toward the pushed direction by at most
-- padRate() radians (from where the sim really has it, syncAim), so a quick sweep of the thumb
-- is a real, physical sweep of the blade and the puck moves only if the blade meets it.
-- Below the deadzone nothing new is read (a zero vector is never normalised): the stick finishes
-- turning to the last real direction and stays there. A flick through the middle to the
-- opposite side (more than SWEEP_LATCH round) has no shortest way, so it is latched to sweep
-- round the front of the skater (the screen-up side) until it gets there: a wobbling thumb
-- near 180 degrees can't make the blade change its mind halfway, and the sweep is never faster
-- than any other (padRate is one fixed limit).
local SWEEP_LATCH = math.rad(150)
local FLIP_HOLD = math.cos(math.rad(25))

-- How fast the stick follows the right stick, radians a second: Stick.PadAimSpeed at the default
-- (Controller stick speed 1), up to the sim's own turn limit. It is the stick's top speed, so it
-- is also how hard the hardest controller sweep can be (the mouse has the same kind of limit).
local function padRate(): number
	return math.clamp(Config.Stick.PadAimSpeed * Prefs.get("padSpin"), 3, Config.Stick.PlayerMaxAimRadiansPerSecond) -- Build 60
end

local function stepPad(screenForward: number)
	local m = padRight.Magnitude
	if screenForward ~= padFrame then
		-- The camera flipped (or the side changed): screen up is now the other way. A thumb still
		-- pushing where it was would whip the stick half a turn by itself, so the stick stays put
		-- until the thumb moves (or comes back to the middle).
		padFrame = screenForward
		padTarget, padSweep = nil, 0
		padHeld = if m >= deadzone then padRight / m else nil
	end
	if m >= deadzone then
		local dir = padRight / m
		if padHeld and dir:Dot(padHeld) >= FLIP_HOLD then
			return
		end
		padHeld = nil
		padTarget = math.atan2(dir.X * screenForward, dir.Y * screenForward)
	else
		padHeld = nil
	end
	local target = padTarget
	if target == nil or aimAngle == nil then
		return
	end
	local from = aimAngle :: number
	local ccw = (target - from) % (2 * math.pi) -- the way round with the angle going up
	local delta = wrapAngle(target - from)
	if padSweep == 0 and math.abs(delta) > SWEEP_LATCH then
		local front = if screenForward > 0 then 0 else math.pi
		local midUp = wrapAngle(from + ccw / 2 - front)
		local midDown = wrapAngle(from - (2 * math.pi - ccw) / 2 - front)
		padSweep = if math.abs(midUp) <= math.abs(midDown) then 1 else -1
	end
	if padSweep ~= 0 then
		local left = if padSweep > 0 then ccw else 2 * math.pi - ccw
		if left > 1.5 * math.pi then
			padSweep = 0 -- the thumb went back behind the stick: just take the short way again
		else
			delta = padSweep * left
		end
	end
	local maxStep = padRate() * TICK
	if math.abs(delta) <= maxStep then
		aimAngle = target
		padSweep = 0
		if m < deadzone then
			padTarget = nil -- there and let go: the mouse or swing pad may move it again
		end
	else
		aimAngle = wrapAngle(from + math.sign(delta) * maxStep)
	end
end

-- Tests and the debug overlay: where the right stick is taking the stick (nil = nowhere).
function Controls.padInfo(): (number?, number)
	return padTarget, padSweep
end

-- Studio-only test hooks (a controller stick and the touch SHOOT can't be driven by the MCP
-- keyboard): DevRightStick / DevLeftStick (Vector2) are the sticks, DevTouchShot (any change) is one SHOOT
-- tap, and syncAim reports the sim's stick angle each tick as DevAimYaw.
local devPlayer: Player? = nil
if game:GetService("RunService"):IsStudio() then
	local lp = game:GetService("Players").LocalPlayer
	devPlayer = lp
	lp:GetAttributeChangedSignal("DevRightStick"):Connect(function()
		local v = lp:GetAttribute("DevRightStick")
		padRight = if typeof(v) == "Vector2" then v else Vector2.zero
	end)
	lp:GetAttributeChangedSignal("DevLeftStick"):Connect(function()
		local v = lp:GetAttribute("DevLeftStick")
		padLeft = if typeof(v) == "Vector2" then v else Vector2.zero
	end)
	lp:GetAttributeChangedSignal("DevTouchShot"):Connect(function()
		Controls.touchShot()
	end)
end

-- Set by Main: false while the predicted stick is spun out (the server would turn it only
-- sluggishly, so a spin then would play on screen but not on the server). nil = always ready.
Controls.stickReady = nil :: (() -> boolean)?
local function stickFree(): boolean
	local ready = Controls.stickReady
	return ticksSinceSpin >= BUSY_TICKS and (ready == nil or ready())
end

-- Build 51: RT or SHOOT pressed. The spin starts from where the stick points at the press.
-- A press during a spin or its recovery is kept (at most one) and plays as soon as the stick is
-- free, from where the stick points then: spins never overlap. A press while spun out does
-- nothing (held, it would fire up to SpinLockSeconds later, out of nowhere). Holding RT is one
-- press (InputBegan only). Build 54: nothing is kept while a menu holds input off.
function Controls.touchShot()
	if not aimAngle or not enabled or blocked() then
		return
	end
	local ready = Controls.stickReady
	if ready and not ready() then
		return
	end
	if shotPhase == SHOT_IDLE and stickFree() then
		queuedYaw = aimAngle :: number
	else
		queuedYaw = nil
	end
	shotQueued = true
end

-- Release does nothing: one press is one spin (kept for the touch button and tests).
function Controls.touchShotRelease() end

-- Build 55: set by Main. Given the frame's screenForward, which way (+1 / -1) the touch SHOOT
-- should turn the stick, or nil when there is no puck to go by.
Controls.chooseSpin = nil :: ((number) -> number?)?

-- Build 50: set by Main; flips the camera (the touch FLIP button calls it).
Controls.onFlip = nil :: (() -> boolean)? -- Build 62: true when skating flipped with the camera

function Controls.cancelShot()
	shotQueued = false
	shotPhase = SHOT_IDLE
	shotTick = 0
end

-- True while a Shoot press is playing (tests and the HUD can read it).
function Controls.shotPlaying(): boolean
	return shotPhase ~= SHOT_IDLE
end

-- Build 51, tests: the spin's length in fixed ticks and the captured line and direction.
function Controls.spinInfo(): (number, number, number)
	return SPIN_TICKS, shotYaw, spinDir
end

-- After each sim step: the aim becomes wherever the stick really is. If the boards (or the
-- turn limit) stopped it, that blocked turn is dropped, so the stick never keeps spinning on
-- its own afterwards to catch up with an old mouse movement.
function Controls.syncAim(yaw: number)
	if aimAngle ~= nil then
		aimAngle = yaw
	end
	if devPlayer then
		devPlayer:SetAttribute("DevAimYaw", yaw)
	end
end

UserInputService.WindowFocusReleased:Connect(function()
	mouseLift, mouseLoft, padLift, padLoft = false, false, false, false
	-- Build 55: a stick let go while the window was away sends no InputChanged, so forget both.
	padLeft, padRight = Vector2.zero, Vector2.zero
	padTarget, padSweep, padHeld = nil, 0, nil
end)

-- screenForward is the rink direction shown as "up": +1 for team 1 (+X), -1 for team 2.
function Controls.sample(into: any, screenForward: number, _camera: Camera, _skaterPos: Vector3)
	-- Lock the mouse in the middle of the screen while skating so it can spin the stick forever
	-- without hitting the screen edge. Chat, Left Alt and menus free the cursor.
	cursorFree = Prefs.isDown("cursor") or next(cursorHolds) ~= nil
	deadzone = Prefs.get("deadzone")
	local lockMouse = enabled and not blocked() and not chatFocused() and not cursorFree and not UserInputService.TouchEnabled
	UserInputService.MouseBehavior = if lockMouse then Enum.MouseBehavior.LockCenter else Enum.MouseBehavior.Default
	UserInputService.MouseIconEnabled = not lockMouse
	if aimAngle == nil then
		-- Start in a ready stance: blade out ahead and toward the forehand (screen-right) side,
		-- where the chase camera can see it instead of hiding it behind the helmet.
		aimAngle = if screenForward > 0 then READY_ANGLE else READY_ANGLE - math.pi
	end

	if not enabled or blocked() or chatFocused() then
		into.moveX, into.moveZ = 0, 0
		into.charge, into.sprint, into.lift, into.loft, into.brake = false, false, false, false, false
		into.strike = false
		into.spin = nil -- Build 54: a press frame must never repeat while input is held off
		-- The stick stays where it is (the aim the sim already has), and doesn't turn.
		local a = aimAngle :: number
		into.aimX, into.aimZ = math.cos(a), math.sin(a)
		Controls.cancelShot()
		dashTap = false
		return
	end

	local forward, right = 0, 0
	if Prefs.isDown("up") then
		forward += 1
	end
	if Prefs.isDown("down") then
		forward -= 1
	end
	if Prefs.isDown("right") then
		right += 1
	end
	if Prefs.isDown("left") then
		right -= 1
	end
	local stick = applyDeadzone(padLeft)
	if stick.Magnitude < 0.01 then
		stick = leftStick
	end
	forward += stick.Y
	right += stick.X
	local mag = math.sqrt(forward * forward + right * right)
	if mag > 1 then
		forward, right = forward / mag, right / mag
	end
	-- Screen up is world X * screenForward; screen right is world Z * screenForward.
	into.moveX = forward * screenForward
	into.moveZ = right * screenForward

	-- Build 55: the right stick points the stick (stepPad); the mouse and the touch swing pad
	-- turn aimAngle in pollMouse. Either way the aim sent is aimAngle.
	if shotPhase == SHOT_IDLE then
		stepPad(screenForward)
	end
	local a = aimAngle :: number
	lastAim = Vector2.new(math.cos(a), math.sin(a))
	into.aimX, into.aimZ = lastAim.X, lastAim.Y

	-- Build 51: the Shoot press plays out one tick at a time (see SHOT_SPIN above).
	ticksSinceSpin += 1
	into.charge = false
	into.strike = false
	into.spin = nil
	local shotAim: number? = nil
	if shotPhase == SHOT_IDLE and shotQueued and stickFree() then
		shotQueued = false
		shotYaw = queuedYaw or (aimAngle :: number)
		-- Build 55: the way round whose blade path at the puck heads up the screen (Main works it
		-- out with Sim.shotSpinDir from the predicted skater and puck); the forehand when unknown.
		local choose = Controls.chooseSpin
		spinDir = (if choose then choose(screenForward) else nil) or FOREHAND
		queuedYaw = nil
		shotPhase = SHOT_SPIN
		shotTick = 0
		ticksSinceSpin = 0
		into.spin = spinDir -- the press frame: its aim is where the spin starts
		shotAim = shotYaw
	elseif shotPhase == SHOT_SPIN then
		shotTick += 1
		shotAim = shotYaw + spinDir * 2 * math.pi * math.min(shotTick, SPIN_TICKS) / SPIN_TICKS
		if shotTick >= SPIN_TICKS then
			shotPhase = SHOT_IDLE
			aimAngle = wrapAngle(shotYaw)
		end
	end
	if shotAim then
		local a = wrapAngle(shotAim)
		lastAim = Vector2.new(math.cos(a), math.sin(a))
		into.aimX, into.aimZ = lastAim.X, lastAim.Y
		into.strike = true
	end
	into.lift = if shotAim then false else (mouseLift or padLift or touchLift)
	into.loft = mouseLoft or padLoft or touchLoft
	-- Dash (Left Shift / A / L3) and Stop (Space / B / LT) by default; keys come from Settings.
	into.sprint = Prefs.isDown("dash")
		or padDown(Enum.KeyCode.ButtonA)
		or padDown(Enum.KeyCode.ButtonL3)
		or touchSprint
		or dashTap
	dashTap = false
	into.brake = Prefs.isDown("brake")
		or padDown(Enum.KeyCode.ButtonB)
		or padDown(Enum.KeyCode.ButtonL2)
		or touchBrake
end

-- Touch (vault: "Touch Gestures - Pinch, Pan, Swipe and Long Press", "Safe Areas and Insets").
-- Two floating thumb sticks: a thumb landing anywhere on the left side of the screen steers,
-- one landing on the right side swings the stick. Each stick is measured from where that
-- thumb first landed, so it reads the same on every phone whatever its top-bar inset. Action
-- buttons sit in reach of the right thumb (LIFT, CHIP) and the left thumb (DASH, STOP); a touch
-- that starts on any button never moves a stick.
local GuiService = game:GetService("GuiService")

local STICK_SIZE = 0.3 -- of the screen's shorter side
local TOUCH_COLORS = {
	LIFT = Color3.fromRGB(255, 120, 40),
	CHIP = Color3.fromRGB(150, 90, 230),
	DASH = Color3.fromRGB(40, 150, 220),
	STOP = Color3.fromRGB(60, 60, 70),
	SHOOT = Color3.fromRGB(230, 40, 110),
	FLIP = Color3.fromRGB(30, 40, 70),
	MoveStick = Color3.fromRGB(255, 255, 255),
	AimPad = Color3.fromRGB(255, 255, 255),
}
local touchRoot: Frame? = nil
type Pad = { zone: Frame, knob: Frame, home: UDim2, input: InputObject?, start: Vector2, onMove: (Vector2) -> () }
local pads: { [string]: Pad } = {}
-- Build 62: each phone button press belongs to the finger (InputObject) that made it, and only
-- that finger lifting lets go. Before, the buttons used MouseButton1Down/Up/MouseLeave, which
-- track one pointer: moving another thumb (the sticks) counted as the "mouse" leaving, so DASH or
-- LIFT dropped mid-hold and SHOOT sometimes missed its press.
local buttonHolds: { [InputObject]: () -> () } = {}
local buttonPress: { [TextButton]: (InputObject) -> () } = {}
-- Build 62: -1 while the thumb that was steering when the camera flipped is still down, so that
-- thumb keeps the skater going the same way on the ice (it used to reverse under the thumb).
local moveFlipHold = 1
local extrasBar: Frame? = nil

local function makePad(parent: Frame, name: string, home: UDim2, onMove: (Vector2) -> ()): Pad
	local zone = Instance.new("Frame")
	zone.Name = name
	zone.Position = home
	zone.Size = UDim2.fromScale(STICK_SIZE, STICK_SIZE)
	zone.AnchorPoint = Vector2.new(0.5, 0.5)
	zone.BackgroundColor3 = Color3.new(1, 1, 1)
	zone.BackgroundTransparency = 0.85
	zone.Active = false
	zone.Parent = parent
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(1, 0)
	corner.Parent = zone
	local aspect = Instance.new("UIAspectRatioConstraint")
	aspect.DominantAxis = Enum.DominantAxis.Height
	aspect.Parent = zone
	local stroke = Instance.new("UIStroke")
	stroke.Color = Color3.new(1, 1, 1)
	stroke.Transparency = 0.5
	stroke.Thickness = 2
	stroke.Parent = zone
	local knob = Instance.new("Frame")
	knob.AnchorPoint = Vector2.new(0.5, 0.5)
	knob.Position = UDim2.fromScale(0.5, 0.5)
	knob.Size = UDim2.fromScale(0.42, 0.42)
	knob.BackgroundColor3 = Color3.new(1, 1, 1)
	knob.BackgroundTransparency = 0.3
	knob.Active = false
	knob.Parent = zone
	local knobCorner = Instance.new("UICorner")
	knobCorner.CornerRadius = UDim.new(1, 0)
	knobCorner.Parent = knob
	local pad: Pad = { zone = zone, knob = knob, home = home, input = nil, start = Vector2.zero, onMove = onMove }
	pads[name] = pad
	return pad
end

-- A touch position in the GUI's own space: only used to draw the stick under the thumb.
-- Build 49 fix (the stick sat below the thumb): touch positions and AbsolutePosition share one
-- space (measured in Studio: a full-screen frame in this IgnoreGuiInset gui has AbsolutePosition
-- (0, -58), and an input at y 310 is screen y 368), so subtracting the root's position is the
-- whole conversion. Adding GetGuiInset() as well moved the stick a whole top bar (58 px) down.
local function toScale(root: Frame, p: Vector3): UDim2
	local at = Vector2.new(p.X, p.Y)
	local rel = (at - root.AbsolutePosition) / root.AbsoluteSize
	return UDim2.fromScale(math.clamp(rel.X, 0, 1), math.clamp(rel.Y, 0, 1))
end

local function padRadius(pad: Pad): number
	return math.max(30, pad.zone.AbsoluteSize.X / 2)
end

local function releasePad(pad: Pad)
	pad.input = nil
	if pad == pads.MoveStick then
		moveFlipHold = 1
	end
	pad.zone.Position = pad.home
	pad.zone.BackgroundTransparency = 0.85
	pad.knob.Position = UDim2.fromScale(0.5, 0.5)
	pad.onMove(Vector2.zero)
end

local function makeHoldButton(parent: Frame, text: string, position: UDim2, size: number, color: Color3, onChange: (boolean) -> ()): TextButton
	local button = Instance.new("TextButton")
	button.Text = text
	button.AnchorPoint = Vector2.new(0.5, 0.5)
	button.Position = position
	button.Size = UDim2.fromScale(size, size)
	button.Font = Enum.Font.FredokaOne
	button.TextScaled = true
	button.TextColor3 = Color3.new(1, 1, 1)
	button.BackgroundColor3 = color
	button.BackgroundTransparency = 0.2
	button.AutoButtonColor = false
	button.Selectable = false
	button.Parent = parent
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(1, 0)
	corner.Parent = button
	local aspect = Instance.new("UIAspectRatioConstraint")
	aspect.DominantAxis = Enum.DominantAxis.Height
	aspect.Parent = button
	local stroke = Instance.new("UIStroke")
	stroke.Color = Color3.new(1, 1, 1)
	stroke.Transparency = 0.4
	stroke.Thickness = 2
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Parent = button
	local padding = Instance.new("UIPadding")
	padding.PaddingLeft = UDim.new(0.16, 0)
	padding.PaddingRight = UDim.new(0.16, 0)
	padding.PaddingTop = UDim.new(0.16, 0)
	padding.PaddingBottom = UDim.new(0.16, 0)
	padding.Parent = button
	-- Build 62: down while at least one finger that pressed it is still down (see buttonHolds).
	local count = 0
	local function press(input: InputObject)
		if buttonHolds[input] then
			return
		end
		count += 1
		buttonHolds[input] = function()
			count = math.max(0, count - 1)
			if count == 0 then
				button.BackgroundTransparency = 0.2
				onChange(false)
			end
		end
		if count == 1 then
			button.BackgroundTransparency = 0
			onChange(true)
		end
	end
	buttonPress[button] = press
	button.InputBegan:Connect(function(input: InputObject)
		local t = input.UserInputType
		if t == Enum.UserInputType.Touch or t == Enum.UserInputType.MouseButton1 then
			press(input)
		end
	end)
	return button
end

-- Build 44: puts every phone control where the player's saved layout says (Settings).
local holdButtons: { [string]: TextButton } = {}
local function applyTouchLayout()
	for id, pad in pads do
		local e = Prefs.touchItem(id)
		pad.home = UDim2.fromScale(e.x, e.y)
		pad.zone.Size = UDim2.fromScale(e.s, e.s)
		if not pad.input then
			pad.zone.Position = pad.home
		end
	end
	for id, button in holdButtons do
		local e = Prefs.touchItem(id)
		button.Position = UDim2.fromScale(e.x, e.y)
		button.Size = UDim2.fromScale(e.s, e.s)
	end
end
Prefs.onChanged(function(name: string)
	if name == "touch" or name == "*" then
		applyTouchLayout()
	end
end)

UserInputService.TouchStarted:Connect(function(input: InputObject, processed: boolean)
	local root = touchRoot
	-- A touch on a button (or any menu) is that button's, never a stick's.
	if processed or not enabled or not root or not root.Visible then
		return
	end
	-- Build 62: a thumb that lands just outside a button (within a third of its size again) presses
	-- that button instead of grabbing a stick, so a slightly missed FLIP or SHOOT no longer drags
	-- the move stick over to the middle of the screen.
	local at = Vector2.new(input.Position.X, input.Position.Y)
	for _, button in holdButtons do
		if button.Visible and button.Parent then
			local half = button.AbsoluteSize / 2
			local centre = button.AbsolutePosition + half
			if (at - centre).Magnitude <= math.max(half.X, half.Y) * 1.35 then
				local press = buttonPress[button]
				if press then
					press(input)
				end
				return
			end
		end
	end
	local camera = workspace.CurrentCamera
	local width = if camera then camera.ViewportSize.X else 1000
	local pad = pads[if input.Position.X < width / 2 then "MoveStick" else "AimPad"]
	if not pad or pad.input then
		return
	end
	pad.input = input
	pad.start = Vector2.new(input.Position.X, input.Position.Y)
	pad.zone.Position = toScale(root, input.Position)
	pad.zone.BackgroundTransparency = 0.7
	pad.knob.Position = UDim2.fromScale(0.5, 0.5)
end)

UserInputService.TouchMoved:Connect(function(input: InputObject)
	for _, pad in pads do
		if pad.input == input then
			local v = (Vector2.new(input.Position.X, input.Position.Y) - pad.start) / padRadius(pad)
			if v.Magnitude > 1 then
				v = v.Unit
			end
			pad.knob.Position = UDim2.fromScale(0.5 + v.X * 0.5, 0.5 + v.Y * 0.5)
			pad.onMove(Vector2.new(v.X, -v.Y))
		end
	end
end)

UserInputService.TouchEnded:Connect(function(input: InputObject)
	for _, pad in pads do
		if pad.input == input then
			releasePad(pad)
		end
	end
end)

-- Build 62: a finger (or the mouse button) lifting lets go of whatever button it pressed, wherever
-- it lifts (a thumb sliding off a button and lifting elsewhere still releases it).
UserInputService.InputEnded:Connect(function(input: InputObject)
	local release = buttonHolds[input]
	if release then
		buttonHolds[input] = nil
		release()
	end
end)

function Controls.setupTouch(screen: ScreenGui)
	if not UserInputService.TouchEnabled then
		return
	end
	local root = Instance.new("Frame")
	root.Name = "TouchControls"
	root.BackgroundTransparency = 1
	root.Size = UDim2.fromScale(1, 1)
	root.Visible = enabled
	root.Active = false
	root.Parent = screen
	touchGui = root
	touchRoot = root

	-- Resting spots; each stick jumps to wherever its thumb lands.
	makePad(root, "MoveStick", UDim2.fromScale(0.16, 0.7), function(v)
		leftStick = v * moveFlipHold
	end)
	makePad(root, "AimPad", UDim2.fromScale(0.84, 0.7), function(v)
		-- Build 49: controller-style steering. Drag the thumb left or right of where it landed and
		-- the stick spins that way, faster the further you drag (the right stick's curve, deadzone,
		-- sensitivity and invert setting, in pollMouse). Up and down do nothing, like the pad.
		touchSpin = v.X
	end)
	-- Hold buttons mirror the mouse buttons and keys. All at least 0.13 of the short side
	-- (about 50 px on a phone), above the 44 px touch target minimum.
	-- Build 44: where they sit and how big they are come from the player's layout (Settings).
	holdButtons.LIFT = makeHoldButton(root, "LIFT", UDim2.fromScale(0.66, 0.86), 0.16, TOUCH_COLORS.LIFT, function(down)
		touchLift = down
	end)
	-- Build 50: CHIP is a toggle on phones: tap it on, tap it off. While it is on the button is
	-- bright with a gold ring and reads "CHIP ON", and every shot and pass is lifted (the same
	-- loft as holding the chip button on keyboard or controller, which stay hold buttons).
	local chip = makeHoldButton(root, "CHIP", UDim2.fromScale(0.68, 0.62), 0.13, TOUCH_COLORS.CHIP, function(down)
		if down then
			touchLoft = not touchLoft
			showChip()
		end
	end)
	holdButtons.CHIP = chip
	local chipStroke = chip:FindFirstChildOfClass("UIStroke")
	showChip = function()
		chip.Text = if touchLoft then "CHIP ON" else "CHIP"
		chip.BackgroundColor3 = if touchLoft then Color3.fromRGB(205, 150, 255) else TOUCH_COLORS.CHIP
		if chipStroke then
			chipStroke.Color = if touchLoft then Color3.fromRGB(255, 214, 40) else Color3.new(1, 1, 1)
			chipStroke.Thickness = if touchLoft then 4 else 2
			chipStroke.Transparency = if touchLoft then 0 else 0.4
		end
	end
	showChip()
	holdButtons.DASH = makeHoldButton(root, "DASH", UDim2.fromScale(0.34, 0.86), 0.16, TOUCH_COLORS.DASH, function(down)
		touchSprint = down
	end)
	holdButtons.STOP = makeHoldButton(root, "STOP", UDim2.fromScale(0.32, 0.62), 0.13, TOUCH_COLORS.STOP, function(down)
		touchBrake = down
	end)
	-- Build 49: SHOOT is the controller's RT (the same shot path). Build 51: each press is one
	-- spin shot along where the stick points at the press.
	holdButtons.SHOOT = makeHoldButton(root, "SHOOT", UDim2.fromScale(0.86, 0.4), 0.2, TOUCH_COLORS.SHOOT, function(down)
		if down then
			Controls.touchShot()
		else
			Controls.touchShotRelease()
		end
	end)
	-- Build 50: camera flip (the E key / controller flip), wired by Main through Controls.onFlip.
	holdButtons.FLIP = makeHoldButton(root, "FLIP", UDim2.fromScale(0.5, 0.8), 0.11, TOUCH_COLORS.FLIP, function(down)
		local flip = Controls.onFlip
		if down and flip then
			-- Build 62: if skating flipped with the camera, a thumb still steering keeps its
			-- direction on the ice until it lifts (the stick reads the same, the skater doesn't turn).
			if flip() and pads.MoveStick and pads.MoveStick.input then
				moveFlipHold = -moveFlipHold
				leftStick = -leftStick
			end
		end
	end)
	applyTouchLayout()

	-- Practice and pond extras (reset puck, add a puck, goalie), top left under the menu button.
	local bar = Instance.new("Frame")
	bar.Name = "Extras"
	bar.BackgroundTransparency = 1
	bar.Position = UDim2.new(0, 12, 0, 116)
	bar.Size = UDim2.fromOffset(120, 200)
	bar.Visible = false
	bar.Parent = root
	local list = Instance.new("UIListLayout")
	list.Padding = UDim.new(0, 8)
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.Parent = bar
	extrasBar = bar
end

-- Build 49: the practice and pond buttons go in one row in the top bar's band, just left of the
-- HUD's MENU button (band = Hud.touchBand(), in real pixels). They used to be a column at the
-- top left, under Roblox's logo button and where Roblox's chat window drops down.
local extrasBand: any = nil
function Controls.placeExtras(band: any)
	extrasBand = band
	local bar = extrasBar
	if not bar or not band then
		return
	end
	local k = 1 / band.outer
	local list = bar:FindFirstChildOfClass("UIListLayout")
	if list then
		list.FillDirection = Enum.FillDirection.Horizontal
		list.HorizontalAlignment = Enum.HorizontalAlignment.Right
		list.Padding = UDim.new(0, band.gap * k)
	end
	bar.AnchorPoint = Vector2.new(1, 0)
	bar.Position = UDim2.new(1, -(band.right + band.menuW + band.gap) * k, 0, band.top * k)
	bar.Size = UDim2.fromOffset(3 * (82 + band.gap) * k, band.h * k)
	for _, b in bar:GetChildren() do
		if b:IsA("TextButton") then
			b.Size = UDim2.fromOffset(82 * k, band.h * k)
			b.TextSize = 18 * k
		end
	end
end

-- Shows these tap buttons (text, action) for practice and the pond on touch screens, or hides
-- them all (nil).
function Controls.setTouchExtras(actions: { { text: string, run: () -> () } }?)
	local bar = extrasBar
	if not bar then
		return
	end
	for _, child in bar:GetChildren() do
		if child:IsA("TextButton") then
			child:Destroy()
		end
	end
	bar.Visible = actions ~= nil and #actions > 0
	for i, action in actions or {} do
		local b = Instance.new("TextButton")
		b.Text = action.text
		b.LayoutOrder = i
		b.Size = UDim2.fromOffset(120, 48)
		b.Font = Enum.Font.FredokaOne
		b.TextSize = 20
		b.TextColor3 = Color3.new(1, 1, 1)
		b.BackgroundColor3 = Color3.fromRGB(16, 24, 46)
		b.BackgroundTransparency = 0.15
		b.Selectable = false
		b.Parent = bar
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(0, 10)
		corner.Parent = b
		b.Activated:Connect(action.run)
	end
	if extrasBand then
		Controls.placeExtras(extrasBand)
	end
end

-- Lets go of both thumb sticks (when the controls switch off mid-touch).
local function releaseTouches()
	for _, pad in pads do
		if pad.input then
			releasePad(pad)
		end
	end
	-- Build 62: and every phone button still held.
	for input, release in buttonHolds do
		buttonHolds[input] = nil
		release()
	end
end
Controls.releaseTouches = releaseTouches

-- Build 44: the touch layout editor (Settings, Controls, EDIT TOUCH LAYOUT). A full-screen page
-- over everything showing each phone control where it sits: drag one to move it, tap one and
-- use SMALLER / BIGGER to size it, RESET puts everything back, SAVE keeps it (saved with the
-- rest of the settings, so it follows the player to any phone). Works with a mouse too.
local editorOpen = false
function Controls.editTouchLayout()
	if editorOpen then
		return
	end
	local player = game:GetService("Players").LocalPlayer
	local playerGui = player and player:FindFirstChildOfClass("PlayerGui")
	if not playerGui then
		return
	end
	editorOpen = true
	local layout: { [string]: { x: number, y: number, s: number } } = {}
	for id in Settings.TouchDefaults do
		layout[id] = table.clone(Prefs.touchItem(id))
	end
	local gui = Instance.new("ScreenGui")
	gui.Name = "TouchLayoutEditor"
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 500
	gui.ResetOnSpawn = false
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	local root = Instance.new("Frame")
	root.Size = UDim2.fromScale(1, 1)
	root.BackgroundColor3 = Color3.fromRGB(8, 14, 28)
	root.BackgroundTransparency = 0.25
	root.Active = true
	root.Parent = gui
	local title = Instance.new("TextLabel")
	title.BackgroundTransparency = 1
	title.AnchorPoint = Vector2.new(0.5, 0)
	title.Position = UDim2.fromScale(0.5, 0.06)
	title.Size = UDim2.fromScale(0.8, 0.07)
	title.Font = Enum.Font.FredokaOne
	title.TextScaled = true
	title.TextColor3 = Color3.new(1, 1, 1)
	title.Text = "DRAG A BUTTON TO MOVE IT  -  TAP ONE, THEN RESIZE IT"
	title.Parent = root

	local items: { [string]: TextButton } = {}
	local selected: string? = nil
	local NAMES = { MoveStick = "MOVE", AimPad = "SWING" }
	local PAD_IDS = { MoveStick = true, AimPad = true }
	local function place(id: string)
		local e, b = layout[id], items[id]
		b.Position = UDim2.fromScale(e.x, e.y)
		b.Size = UDim2.fromScale(e.s, e.s)
		local stroke = b:FindFirstChildOfClass("UIStroke")
		if stroke then
			stroke.Color = if selected == id then Color3.fromRGB(255, 214, 40) else Color3.new(1, 1, 1)
			stroke.Thickness = if selected == id then 5 else 2
		end
	end
	local function select(id: string?)
		local was = selected
		selected = id
		if was and items[was] then
			place(was)
		end
		if id then
			place(id)
		end
	end
	local drag: { id: string, input: InputObject?, grab: Vector2 }? = nil
	local function scaleAt(p: Vector3): Vector2
		-- Build 49: input positions and AbsolutePosition share one space (see toScale).
		local at = Vector2.new(p.X, p.Y)
		return (at - root.AbsolutePosition) / root.AbsoluteSize
	end
	for id in Settings.TouchDefaults do
		local isPad = PAD_IDS[id] == true
		local b = Instance.new("TextButton")
		b.Name = id
		b.Text = NAMES[id] or id
		b.AnchorPoint = Vector2.new(0.5, 0.5)
		b.Font = Enum.Font.FredokaOne
		b.TextScaled = true
		b.TextColor3 = Color3.new(1, 1, 1)
		b.BackgroundColor3 = TOUCH_COLORS[id]
		b.BackgroundTransparency = if isPad then 0.8 else 0.15
		b.AutoButtonColor = false
		b.Selectable = false
		b.ZIndex = 2
		b.Parent = root
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(1, 0)
		corner.Parent = b
		local aspect = Instance.new("UIAspectRatioConstraint")
		aspect.DominantAxis = Enum.DominantAxis.Height
		aspect.Parent = b
		local stroke = Instance.new("UIStroke")
		stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
		stroke.Parent = b
		local padding = Instance.new("UIPadding")
		padding.PaddingLeft = UDim.new(if isPad then 0.3 else 0.16, 0)
		padding.PaddingRight = padding.PaddingLeft
		padding.PaddingTop = padding.PaddingLeft
		padding.PaddingBottom = padding.PaddingLeft
		padding.Parent = b
		items[id] = b
		b.InputBegan:Connect(function(input: InputObject)
			local t = input.UserInputType
			if t == Enum.UserInputType.Touch or t == Enum.UserInputType.MouseButton1 then
				select(id)
				local at = scaleAt(input.Position)
				drag = { id = id, input = if t == Enum.UserInputType.Touch then input else nil, grab = at - Vector2.new(layout[id].x, layout[id].y) }
			end
		end)
		place(id)
	end
	local moveConn = UserInputService.InputChanged:Connect(function(input: InputObject)
		local d = drag
		if not d then
			return
		end
		local t = input.UserInputType
		if (d.input and input == d.input) or (not d.input and t == Enum.UserInputType.MouseMovement) then
			local at = scaleAt(input.Position) - d.grab
			local e = layout[d.id]
			e.x = math.clamp(at.X, 0.02, 0.98)
			e.y = math.clamp(at.Y, 0.05, 0.98)
			place(d.id)
		end
	end)
	local endConn = UserInputService.InputEnded:Connect(function(input: InputObject)
		local d = drag
		if d and ((d.input and input == d.input) or (not d.input and input.UserInputType == Enum.UserInputType.MouseButton1)) then
			drag = nil
		end
	end)

	-- The bottom bar: SMALLER, BIGGER, RESET, CANCEL, SAVE.
	local bar = Instance.new("Frame")
	bar.AnchorPoint = Vector2.new(0.5, 0)
	bar.Position = UDim2.fromScale(0.5, 0.15)
	bar.Size = UDim2.fromScale(0.86, 0.09)
	bar.BackgroundTransparency = 1
	bar.ZIndex = 3
	bar.Parent = root
	local list = Instance.new("UIListLayout")
	list.FillDirection = Enum.FillDirection.Horizontal
	list.HorizontalAlignment = Enum.HorizontalAlignment.Center
	list.Padding = UDim.new(0.015, 0)
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.Parent = bar
	local function close()
		editorOpen = false
		moveConn:Disconnect()
		endConn:Disconnect()
		gui:Destroy()
	end
	local function barButton(order: number, text: string, color: Color3, run: () -> ())
		local b = Instance.new("TextButton")
		b.LayoutOrder = order
		b.Size = UDim2.fromScale(0.18, 1)
		b.Text = text
		b.Font = Enum.Font.FredokaOne
		b.TextScaled = true
		b.TextColor3 = Color3.new(1, 1, 1)
		b.BackgroundColor3 = color
		b.ZIndex = 3
		b.Parent = bar
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(0.25, 0)
		corner.Parent = b
		local padding = Instance.new("UIPadding")
		padding.PaddingTop = UDim.new(0.18, 0)
		padding.PaddingBottom = UDim.new(0.18, 0)
		padding.Parent = b
		b.Activated:Connect(run)
	end
	local function resize(by: number)
		local id = selected
		if not id then
			title.Text = "TAP A BUTTON FIRST, THEN RESIZE IT"
			return
		end
		local e = layout[id]
		e.s = math.clamp(e.s + by, Settings.TouchSize[1], Settings.TouchSize[2])
		place(id)
	end
	barButton(1, "SMALLER", Color3.fromRGB(52, 70, 104), function()
		resize(-0.02)
	end)
	barButton(2, "BIGGER", Color3.fromRGB(52, 70, 104), function()
		resize(0.02)
	end)
	barButton(3, "RESET", Color3.fromRGB(150, 60, 60), function()
		for id, e in Settings.TouchDefaults do
			layout[id] = table.clone(e)
			place(id)
		end
	end)
	barButton(4, "CANCEL", Color3.fromRGB(70, 70, 80), close)
	barButton(5, "SAVE", Color3.fromRGB(40, 170, 90), function()
		Prefs.setTouch(layout)
		close()
	end)
	gui.Parent = playerGui
end

return Controls
