-- Sil comp: Auto Block, Side Dash M1, Loop Dash V2 and a whitelist.

if not shared then
	return warn("No shared, no script.")
end

local SilComp = {}

-- Constants.
local VERSION = "1.4.5"
local CONFIG_FOLDER = "silcomp"
local CONFIG_FILE = CONFIG_FOLDER .. "/config.json"

-- Run one subsystem on its own, so its error cannot skip the others. Errors are reported with a traceback,
-- at most once every five seconds per name.
SilComp.errorAt = {}
function SilComp.guard(name, callback, ...)
	local ok, message = xpcall(callback, debug.traceback, ...)
	if not ok then
		local now = os.clock()
		if not SilComp.errorAt[name] or now - SilComp.errorAt[name] >= 5 then
			SilComp.errorAt[name] = now
			warn("[sil comp] " .. name .. ": " .. tostring(message))
		end
	end

	return ok
end

-- A second execution replaces the first instead of running beside it.
if shared.SilComp then
	SilComp.guard("previous detach", shared.SilComp.detach)
end

local BLOCK_KEY = Enum.KeyCode.F
local PRESS = { Goal = "KeyPress", Key = BLOCK_KEY }
local RELEASE = { Goal = "KeyRelease", Key = BLOCK_KEY }
-- The gap between two M1s, how long a click is held, and how long block waits to come back after an M1.
local M1_GAP = 0.12
local M1_HOLD = 0.06
local M1_RESUME = 0.26

-- An M1 after a block is tried this long. A side dash M1 turns toward its enemy for this long, easing in and never
-- faster than FACE_RATE radians a second: the turn is done in about three frames, far inside the swing's wind-up,
-- and still reads as a flick and not a snap. It aims FACE_LEAD seconds ahead of a moving enemy, at most FACE_LEAD_CAP
-- studs.
local AFTER_WINDOW = 0.45
local FACE_FOR = 0.3
local FACE_RATE = math.rad(2600)
local FACE_EASE = 70
local FACE_LEAD = 0.1
local FACE_LEAD_CAP = 3

-- What the game puts into a fighter's character, by name, while the fighter does something.
local function setOf(names)
	local set = {}
	for _, name in ipairs(names) do
		set[name] = true
	end

	return set
end

-- Moves an M1 interrupts.
local INTERRUPT_MOVES = setOf({
	"Shove", "Normal Punch", "Uppercut", "Flowing Water", "Lethal Whirlwind Stream", "Hunter's Grasp", "Doom Dive",
	"Crowd Buster", "Hammer Heel", "Binding Cloth", "Jet Dive", "Blitz Shot", "Ignition Burst", "Flash Strike",
	"Scatter", "Explosive Shuriken", "Homerun", "Beatdown", "Four Ball", "Quick Slice", "Atmos Cleave", "Pinpoint Cut",
	"Crushing Pull", "Windstorm Fury", "Stone Coffin", "Expulsive Push", "GoPush", "Vanishing Kick", "Whirlwind Drop",
	"Head First", "Weboom", "Plasma Cannon", "Trinity Tear", "Twin Burst", "TornadoBind",
})

-- Nothing is answered while we are in one of these states, while the enemy is in one of those, and no M1 goes out
-- at an enemy in one of the last.
local IGNORE_LOCAL = setOf({ "Counter", "HunterCounter", "DoingEmote", "CancelEmote", "CancelEmote2", "BeingLaunched", "Ragdoll", "Freeze", "BarrageBind" })
local IGNORE_ENEMY = setOf({ "DoingEmote", "CancelEmote", "CancelEmote2", "BeingLaunched", "Freeze" })
local IGNORE_M1 = setOf({ "Counter", "AbsoluteImmortal", "AtomicCounter", "HunterCounter", "UpFrames", "Ragdoll", "ForceField", "CanBringUp" })

-- The kind of marker a name is.
local STATUS_KIND = { M1ing = "M1", NoBlock = "NOBLOCK" }
for name in pairs(INTERRUPT_MOVES) do
	STATUS_KIND[name] = "INTERRUPT"
end

-- The same enemy is not answered with an M1 twice inside this time.
local ANSWER_COOLDOWN = 0.3

-- How near an M1 is blocked, how near one from an enemy coming at us is, and how long block stays up.
local BLOCK_RANGE = 9
local CHASE_RANGE = 15
local BLOCK_HOLD = 0.25

-- Services.
local playersService = game:GetService("Players")
local runService = game:GetService("RunService")
local userInputService = game:GetService("UserInputService")
local httpService = game:GetService("HttpService")
local tweenService = game:GetService("TweenService")
local coreGui = game:GetService("CoreGui")

-- State.
local localPlayer = playersService.LocalPlayer
local connections = {}

local M1 = { nextAt = 0 }

local Settings = {
	autoBlock = false,
	interruptM1 = false,
	shoveM1 = false,
	shoveDelay = 0,
	consecBlock = false,
	autoM1 = false,
	keyAutoBlock = "None",
	sideM1 = false,
	keySideM1 = "None",
	sideLog = false,
	logSkips = false,
	closeMode = true,
	closeRange = 12,
	closeDelay = 0,
	farMode = true,
	farRange = 30,
	farDelay = 0,
	loopV2 = false,
	loopV2Jump = true,
	loopV2JumpHeight = 52,
	loopV2Delay = 3,
	loopV2Flick = 1,
	loopV2Smooth = 600,
	whitelistFriends = false,
	whitelist = "",
	keyMenu = "RightShift",
}

-- What a reset goes back to, and the range of every number.
local DEFAULTS = {}
for key, value in pairs(Settings) do
	DEFAULTS[key] = value
end

local RANGES = {
	closeRange = { 3, 40 },
	closeDelay = { 0, 300 },
	farRange = { 10, 60 },
	farDelay = { 0, 300 },
	shoveDelay = { 0, 100 },
	loopV2JumpHeight = { 10, 100 },
	loopV2Delay = { 0, 10 },
	loopV2Flick = { 0, 10 },
	loopV2Smooth = { 1, 1000 },
}

---Keep a connection so detach can let go of it.
---@param signal RBXScriptSignal
---@param callback function
---@return RBXScriptConnection
local function connect(signal, callback)
	local connection = signal:Connect(callback)
	table.insert(connections, connection)
	return connection
end

-- Config.

local Config = { lastText = nil, queued = false, loaded = false, closed = false, keys = {} }

-- Only real enum items. Indexing Enum.KeyCode also succeeds for methods such as GetEnumItems.
for _, item in ipairs(Enum.KeyCode:GetEnumItems()) do
	Config.keys[item.Name] = item
end

---Read one config file. data is nil unless the text is JSON holding at least one known setting.
---@param path string
---@return table? data, string? text, boolean exists
function Config.read(path)
	if not isfile(path) then
		return nil, nil, false
	end

	local readOk, text = pcall(readfile, path)
	if not readOk or type(text) ~= "string" then
		return nil, nil, true
	end

	local ok, data = pcall(httpService.JSONDecode, httpService, text)
	if ok and type(data) == "table" then
		for key in pairs(DEFAULTS) do
			if data[key] ~= nil then
				return data, text, true
			end
		end
	end

	return nil, text, true
end

---Write and read back, raising when the two differ.
---@param path string
---@param text string
function Config.put(path, text)
	writefile(path, text)
	if readfile(path) ~= text then
		error(path .. " did not read back")
	end
end

---Replace a config while a verified good copy stays on disk at every step.
---@param path string
---@param text string
---@return boolean ok, string? message
local function writeSafe(path, text)
	return pcall(function()
		local temp = path .. ".tmp"

		-- The last good copy goes to .bak before the temp file, which may be that copy, is overwritten.
		local data, good = Config.read(path)
		if not data then
			data, good = Config.read(temp)
		end

		if data then
			Config.put(path .. ".bak", good)
		end

		Config.put(temp, text)

		local ok, message = pcall(Config.put, path, text)
		if not ok then
			if data then
				pcall(Config.put, path, good)
			end

			error(message, 0)
		end

		if delfile and isfile(temp) then
			pcall(delfile, temp)
		end
	end)
end

---Whether a key setting names a real key, or None.
---@param name any
---@return boolean
local function validKey(name)
	return name == "None" or (type(name) == "string" and Config.keys[name] ~= nil)
end

---Load the saved settings over the defaults: the file, else the temp copy, else the backup. A value of the wrong
---type, outside its range or not a valid option keeps its default and is reported.
function Config.load()
	if not (isfile and readfile) then
		return
	end

	local data
	local damaged = {}
	for _, suffix in ipairs({ "", ".tmp", ".bak" }) do
		local path = CONFIG_FILE .. suffix
		local decoded, text, exists = Config.read(path)
		if decoded then
			data = decoded
			if suffix ~= "" then
				warn("[sil comp] config recovered from " .. path)
			end

			break
		elseif exists then
			table.insert(damaged, { path = path, text = text })
		end
	end

	if not data then
		-- Nothing usable. Saving stays off unless every damaged file could be set aside first.
		local preserved = true
		for _, file in ipairs(damaged) do
			local ok = file.text ~= nil and writefile ~= nil and pcall(Config.put, file.path .. ".corrupt", file.text)
			preserved = preserved and ok
		end

		Config.loaded = preserved
		if #damaged > 0 then
			warn("[sil comp] config unreadable, using defaults. " .. (preserved and "Originals kept as .corrupt" or "Saving is off for this session"))
		end

		return
	end

	for key, default in pairs(DEFAULTS) do
		local value = data[key]
		local range = RANGES[key]
		local valid = type(value) == type(default)
		if valid and type(value) == "number" then
			-- value == value rejects NaN; the range rejects infinities.
			valid = value == value and (not range or (value >= range[1] and value <= range[2]))
		elseif valid and string.sub(key, 1, 3) == "key" then
			valid = validKey(value)
		end

		if valid then
			Settings[key] = value
		elseif value ~= nil then
			warn("[sil comp] config: invalid " .. key .. ", using the default")
		end
	end

	Settings.whitelist = (string.gsub(Settings.whitelist, "[^%d,]", ""))

	if Settings.keyAutoBlock ~= "None" and Settings.keyAutoBlock == Settings.keyMenu then
		Settings.keyAutoBlock = "None"
		warn("[sil comp] config: keyAutoBlock repeats the menu key, using None")
	end

	if Settings.keySideM1 ~= "None" and (Settings.keySideM1 == Settings.keyMenu or Settings.keySideM1 == Settings.keyAutoBlock) then
		Settings.keySideM1 = "None"
		warn("[sil comp] config: keySideM1 repeats another key, using None")
	end

	Config.loaded = true
end

---Write the settings, only when they changed. Nothing is written before a load or after detach.
function Config.save()
	if not (writefile and readfile and isfile) or not Config.loaded or Config.closed then
		return
	end

	local ok, message = pcall(function()
		if isfolder and makefolder and not isfolder(CONFIG_FOLDER) then
			makefolder(CONFIG_FOLDER)
		end

		local text = httpService:JSONEncode(Settings)
		if text ~= Config.lastText then
			local written, reason = writeSafe(CONFIG_FILE, text)
			if not written then
				error(reason, 0)
			end

			Config.lastText = text
		end
	end)

	if not ok then
		warn("[sil comp] config not saved: " .. tostring(message))
	end
end

---Save a moment from now, so a dragged slider writes once.
function Config.queueSave()
	if Config.queued then
		return
	end

	Config.queued = true
	task.delay(1, function()
		Config.queued = false
		Config.save()
	end)
end

---The remote the game listens to, on our own character.
---@return RemoteEvent?
local function getCommunicate()
	local character = localPlayer.Character
	return character and character:FindFirstChild("Communicate")
end

---Fire the remote.
---@param payload table
---@return boolean
local function send(payload)
	local communicate = getCommunicate()
	if not communicate then
		return false
	end

	communicate:FireServer(payload)
	return true
end

---Where we stand, or nil while there is no character.
---@return Vector3?
local function getSelf()
	local character = localPlayer.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	return root and root.Position
end

local DOWN_STATES = {
	[Enum.HumanoidStateType.Ragdoll] = true,
	[Enum.HumanoidStateType.FallingDown] = true,
	[Enum.HumanoidStateType.Physics] = true,
	[Enum.HumanoidStateType.Dead] = true,
}

---Whether we are knocked down or dead, and so cannot act.
---@return boolean
local function selfDown()
	local character = localPlayer.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	if not humanoid or humanoid.Health <= 0 then
		return true
	end

	local ok, state = pcall(humanoid.GetState, humanoid)
	return ok and DOWN_STATES[state] == true
end

-- Block: every owner holds on its own, and the key stays down until the last owner is done.
local Block = { holding = false, holds = {}, floors = {}, pausedUntil = 0 }

---Press or let go of block to match the holds.
---@param now number
function Block.update(now)
	local latest = 0
	for owner, deadline in pairs(Block.holds) do
		if deadline <= now then
			Block.holds[owner] = nil
			Block.floors[owner] = nil
		elseif deadline > latest then
			latest = deadline
		end
	end

	if latest > 0 then
		if not Block.holding and now >= Block.pausedUntil and send(PRESS) then
			Block.holding = true
		end

		return
	end

	if Block.holding then
		Block.holding = false
		send(RELEASE)
	end
end

---Hold block for this owner from now. The floor is the least time it stays up.
---@param owner table
---@param seconds number
---@param now number
---@param floor number?
function Block.hold(owner, seconds, now, floor)
	Block.holds[owner] = now + seconds
	Block.floors[owner] = floor and now + floor or nil
	Block.pausedUntil = 0
	Block.update(now)
end

---Renew a hold that is renewed every frame.
---@param owner table
---@param seconds number
---@param now number
function Block.keep(owner, seconds, now)
	Block.holds[owner] = now + seconds
	Block.update(now)
end

---Drop one owner's hold. Inside its floor it is only shortened to it; force ends it on the spot.
---@param owner table
---@param now number
---@param force boolean?
function Block.cut(owner, now, force)
	if Block.holds[owner] == nil then
		return
	end

	local floor = Block.floors[owner]
	if not force and floor and now < floor then
		Block.holds[owner] = floor
	else
		Block.holds[owner] = nil
		Block.floors[owner] = nil
	end

	Block.update(now)
end

---Let go of everything.
function Block.reset()
	table.clear(Block.holds)
	table.clear(Block.floors)
	Block.pausedUntil = 0
	if Block.holding then
		Block.holding = false
		send(RELEASE)
	end
end

---Click. Block, if down, is let go of in the same call and comes back after M1_RESUME when it is still wanted.
---@param hold number
---@return boolean
local function sendM1(hold)
	local now = os.clock()
	if now < M1.nextAt or not getCommunicate() or selfDown() then
		return false
	end

	M1.nextAt = now + math.max(M1_GAP, hold + 0.02)
	M1.sentAt = now
	if Block.holding then
		Block.holding = false
		Block.pausedUntil = now + M1_RESUME
		send(RELEASE)
	end

	send({ Goal = "LeftClick", Mobile = true })
	task.delay(hold, function()
		send({ Goal = "LeftClickRelease", Mobile = true })
	end)

	return true
end

-- Auto Block.

local AutoBlock = { afters = {} }
local Enemies = { byModel = {} }

---Whether a model has a child whose name is in the set.
---@param model Instance
---@param set table
---@return boolean
local function hasChild(model, set)
	for _, child in ipairs(model:GetChildren()) do
		if set[child.Name] then
			return true
		end
	end

	return false
end

---Whether an enemy is coming at us: moving toward us, or looking our way.
---@param root BasePart
---@param myPos Vector3
---@return boolean
local function movingToward(root, myPos)
	local toMe = myPos - root.Position
	if toMe.Magnitude < 0.01 then
		return true
	end

	local direction = toMe.Unit
	local velocity = root.AssemblyLinearVelocity
	if velocity.Magnitude >= 0.5 and velocity.Unit:Dot(direction) > 0.1 then
		return true
	end

	return root.CFrame.LookVector:Dot(direction) > 0.15
end

---Whether we can answer this enemy at all right now: neither of us is in a state that makes it pointless.
---@param record table
---@return boolean
local function answerable(record)
	local character = localPlayer.Character
	if not character or selfDown() or hasChild(character, IGNORE_LOCAL) then
		return false
	end

	return record.root.Parent ~= nil and record.humanoid.Health > 0 and not hasChild(record.model, IGNORE_ENEMY)
end

---Whether an M1 can land on this enemy.
---@param record table
---@return boolean
local function canM1(record)
	local character = localPlayer.Character
	if character and character:FindFirstChild("CanBringUp") then
		return false
	end

	return not hasChild(record.model, IGNORE_M1)
end

-- Turning to face the enemy while block is up, since block only covers the front.
local Face = { target = nil, untilAt = 0, restore = false, was = true }

---@return Humanoid?
local function selfHumanoid()
	local character = localPlayer.Character
	return character and character:FindFirstChildOfClass("Humanoid")
end

---Face an enemy for this long. The character stops turning by itself meanwhile.
---@param root BasePart?
---@param seconds number
---@param now number
function Face.start(root, seconds, now)
	if not root then
		return
	end

	Face.target = root
	Face.untilAt = math.max(Face.untilAt, now + seconds)
	if not Face.restore then
		local humanoid = selfHumanoid()
		if humanoid then
			Face.restore = true
			Face.was = humanoid.AutoRotate
			humanoid.AutoRotate = false
		end
	end
end

---Stop facing and let the character turn by itself again.
function Face.stop()
	Face.target = nil
	Face.untilAt = 0
	Face.lastAt = nil
	if Face.restore then
		Face.restore = false
		local humanoid = selfHumanoid()
		if humanoid and humanoid.Health > 0 then
			humanoid.AutoRotate = Face.was
		end
	end
end

---Turn toward the enemy this frame: a share of the remaining turn, never more than FACE_RATE allows.
---@param now number
function Face.step(now)
	local target = Face.target
	if not target then
		return
	end

	local character = localPlayer.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if now >= Face.untilAt or not root or not target.Parent then
		Face.stop()
		return
	end

	local dt = math.clamp(now - (Face.lastAt or now - 1 / 60), 1 / 240, 1 / 20)
	Face.lastAt = now

	local look = root.CFrame.LookVector * Vector3.new(1, 0, 1)
	local ahead = target.AssemblyLinearVelocity * Vector3.new(1, 0, 1) * FACE_LEAD
	if ahead.Magnitude > FACE_LEAD_CAP then
		ahead = ahead.Unit * FACE_LEAD_CAP
	end

	local aim = (target.Position + ahead - root.Position) * Vector3.new(1, 0, 1)
	if look.Magnitude < 0.01 or aim.Magnitude < 0.1 then
		return
	end

	look, aim = look.Unit, aim.Unit
	local delta = math.atan2(look:Cross(aim).Y, look:Dot(aim))
	local reach = FACE_RATE * dt
	local turn = math.clamp(delta * (1 - math.exp(-FACE_EASE * dt)), -reach, reach)
	root.CFrame = CFrame.new(root.Position) * CFrame.Angles(0, turn, 0) * root.CFrame.Rotation
end

-- One way an M1 goes out at an enemy. Interrupt M1, the M1 after a block, a shove, a side dash and a backdash cancel all
-- come through here, so none of them can answer the same enemy twice, and each is turned down the same way.
local SideLog = { lines = {}, active = {} }
local Answer = {}

---Send an M1 at an enemy. Returns whether it went out, and whether it is worth trying again
---on the next frame: only the gap after an earlier M1 is.
---@param record table
---@param hold number
---@param feature string Which feature is answering, for the log.
---@return boolean sent, boolean retry
function Answer.m1(record, hold, feature)
	if isrbxactive and not isrbxactive() then
		SideLog.skip(record, feature, "Roblox is not the window in front")
		return false, false
	end

	local now = os.clock()
	if record.answeredAt and now - record.answeredAt < ANSWER_COOLDOWN then
		SideLog.skip(record, feature, string.format("this enemy was answered %.0fms ago", (now - record.answeredAt) * 1000))
		return false, false
	end

	if not record.alive or not canM1(record) then
		SideLog.skip(record, feature, "an M1 cannot land on this enemy right now (their or your state)")
		return false, false
	end

	if not sendM1(hold) then
		local wait = M1.nextAt - now
		SideLog.skip(record, feature, wait > 0 and string.format("M1 gap, %.0fms left", wait * 1000) or "cannot click (knocked down or no remote)")
		return false, M1.nextAt > now
	end

	SideLog.sent(record, feature, now)
	record.answeredAt = now
	AutoBlock.afters[record] = nil
	return true, false
end

-- Side Dash M1.

-- A side dash is two animations. Only these start an M1 by animation: running, strafing and walking up never do.
local SIDE_IDS = {
	[10480793962] = true,
	[10480796021] = true,
}

-- A dash is answered while its animation is this young (wider close up), the same enemy once per dash, and a far
-- dash only counts when the enemy faces us and is not already carrying itself away.
local SIDE_START_WINDOW = 0.2
local SIDE_CLOSE_WINDOW = 0.4
local SIDE_COOLDOWN = 0.5
local SIDE_AIM_DOT = 0.2
local SIDE_AWAY_SPEED = 8

-- A dash also shows in how the enemy moves: its speed across the ground leaps within a frame or two, sideways to the
-- way it faces. Close up the bar is lower. A hit's knockback is speed too, so nothing counts just after a hurt.
local FLAT = Vector3.new(1, 0, 1)
local SIDE_BURST_SPEED = 34
local SIDE_BURST_JUMP = 22
local SIDE_CLOSE_SPEED = 30
local SIDE_CLOSE_JUMP = 18
local SIDE_SIDEWAYS = 0.7
local SIDE_HURT_QUIET = 0.6

-- A dash is judged where it will be this far ahead, with this much slack around the close range, and enemies this far
-- past the ranges are still watched. Close enemies have their animations listed this often.
local SIDE_LOOKAHEAD = 0.1
local SIDE_CLOSE_SLACK = 4
local SIDE_REACH_SLACK = 10
local SIDE_SCAN = 0.05

-- An M1 the gap turned down is tried again this long (longer close up), and a dash seen by animation but not yet
-- answerable is kept in sight this long. A click is held this long.
local SIDE_RETRY = 0.25
local SIDE_CLOSE_RETRY = 0.4
local SIDE_TRACK_LIFE = 0.6
local SIDE_HOLD = 0.04

-- The timing log, kept for the Timings tab. Every feature writes to it: one line per answer, with when it was seen, when
-- it was decided, when it went out and what came of it, and with Log skipped answers on, a line for each time a
-- feature saw its trigger and did nothing, with the reason.
local FEATURE_NAMES = {
	side = "side dash", after = "m1 after", interrupt = "interrupt", shove = "shove", block = "auto block", consec = "consec block",
}

---Add a line to the log.
---@param line string
function SideLog.add(line)
	table.insert(SideLog.lines, line)
	if #SideLog.lines > 300 then
		table.remove(SideLog.lines, 1)
	end

	print("[sil comp] " .. line)
	if SideLog.onChange then
		SideLog.onChange()
	end
end

---Our ping in milliseconds, or 0.
---@return number
local function pingMs()
	local ok, ping = pcall(function()
		return game:GetService("Stats").Network.ServerStatsItem["Data Ping"]:GetValue()
	end)

	return ok and type(ping) == "number" and ping or 0
end

---Start a trace for a feature answering an enemy.
---@param record table
---@param feature string
---@param seenAt number When the trigger was first seen.
---@param now number When the answer was decided.
---@param detail string
function SideLog.begin(record, feature, seenAt, now, detail)
	if not Settings.sideLog then
		return
	end

	record.traces = record.traces or {}
	record.traces[feature] = { feature = feature, record = record, seenAt = seenAt, startAt = now, detail = detail }
end

---The M1 for a traced answer has gone out.
---@param record table
---@param feature string
---@param now number
function SideLog.sent(record, feature, now)
	local trace = record.traces and record.traces[feature]
	if not trace or trace.sentAt then
		return
	end

	trace.sentAt = now
	trace.kind = "m1"
	trace.health = record.humanoid.Health
	trace.ragdolled = record.model:FindFirstChild("Ragdoll") ~= nil
	table.insert(SideLog.active, trace)
end

---A block for a traced answer has been put up. It is judged by whether we are hurt before it is over.
---@param record table
---@param feature string
---@param now number
---@param window number How long to watch for a hit.
function SideLog.blocked(record, feature, now, window)
	local trace = record.traces and record.traces[feature]
	if not trace or trace.sentAt then
		return
	end

	local humanoid = selfHumanoid()
	trace.sentAt = now
	trace.kind = "block"
	trace.pressed = Block.holding
	trace.myHealth = humanoid and humanoid.Health or 0
	trace.expires = now + window
	table.insert(SideLog.active, trace)
end

---The block for a traced answer is no longer needed: watch a short moment more, then close the line.
---@param record table
---@param feature string
---@param now number
function SideLog.endBlock(record, feature, now)
	local trace = record.traces and record.traces[feature]
	if trace and trace.kind == "block" and not trace.endedAt then
		trace.endedAt = now
		trace.expires = math.min(trace.expires, now + 0.25)
	end
end

---Say why a feature did not answer. The same reason for the same enemy is said once in a while, not every frame.
---@param record table
---@param feature string
---@param reason string
function SideLog.skip(record, feature, reason)
	if not Settings.sideLog or not Settings.logSkips then
		return
	end

	local now = os.clock()
	record.skipAt = record.skipAt or {}
	local key = feature .. reason
	if record.skipAt[key] and now - record.skipAt[key] < 0.75 then
		return
	end

	record.skipAt[key] = now
	SideLog.add(string.format("%s  %-11s skipped: %s", os.date("%H:%M:%S"), FEATURE_NAMES[feature] or feature, reason))
end

---Write a finished trace.
---@param trace table
---@param result string
local function finishTrace(trace, result)
	local text = string.format(
		"%s  %-11s %s | decide %.0fms | %s %.0fms | %s | ping %.0fms",
		os.date("%H:%M:%S"),
		FEATURE_NAMES[trace.feature] or trace.feature,
		trace.detail,
		(trace.startAt - trace.seenAt) * 1000,
		trace.kind == "block" and (trace.pressed and "block up" or "block NOT UP") or "send",
		(trace.sentAt - trace.startAt) * 1000,
		result,
		pingMs()
	)

	SideLog.add(text)
end

---Watch the traces for what came of them: an enemy hurt or ragdolled after an M1, us hurt or not during a block.
---@param now number
function SideLog.step(now)
	for index = #SideLog.active, 1, -1 do
		local trace = SideLog.active[index]
		if trace.kind == "block" then
			local humanoid = selfHumanoid()
			if humanoid and humanoid.Health < trace.myHealth then
				table.remove(SideLog.active, index)
				finishTrace(trace, string.format("HIT THROUGH after %.0fms", (now - trace.sentAt) * 1000))
			elseif now >= trace.expires then
				table.remove(SideLog.active, index)
				finishTrace(trace, string.format("held %.0fms, not hurt", ((trace.endedAt or now) - trace.sentAt) * 1000))
			end
		else
			local record = trace.record
			local ragdolled = not trace.ragdolled and record.model:FindFirstChild("Ragdoll") ~= nil
			if not record.alive or record.humanoid.Health < trace.health or ragdolled then
				table.remove(SideLog.active, index)
				finishTrace(trace, string.format("hit %.0fms", (now - trace.sentAt) * 1000))
			elseif now - trace.sentAt > 1 then
				table.remove(SideLog.active, index)
				finishTrace(trace, "hit none")
			end
		end
	end
end

local SideDash = { pending = {} }

---The id of an animation track, or nil.
---@param track AnimationTrack
---@return number?
local function animationId(track)
	return tonumber(string.match(track.Animation and track.Animation.AnimationId or "", "%d+"))
end

---How far an enemy is, or will be a moment from now when that is nearer.
---@param root BasePart
---@param myPos Vector3
---@return number
local function dashDistance(root, myPos)
	local distance = (root.Position - myPos).Magnitude
	local ahead = (root.Position + root.AssemblyLinearVelocity * FLAT * SIDE_LOOKAHEAD - myPos).Magnitude
	return math.min(distance, ahead)
end

---The delay and the name of the zone a distance falls in, or nil.
---@param distance number
---@return number?, string?
local function pickZone(distance)
	if Settings.closeMode and distance <= Settings.closeRange then
		return Settings.closeDelay / 1000, "close"
	end

	if Settings.farMode and distance <= Settings.farRange then
		return Settings.farDelay / 1000, "far"
	end

	return nil, nil
end

---How squarely an enemy faces us, from -1 to 1.
---@param root BasePart
---@param myPos Vector3
---@return number
local function aimDot(root, myPos)
	local toMe = (myPos - root.Position) * FLAT
	local look = root.CFrame.LookVector * FLAT
	if toMe.Magnitude < 0.01 or look.Magnitude < 0.01 then
		return 1
	end

	return math.clamp(look.Unit:Dot(toMe.Unit), -1, 1)
end

---Whether an enemy is already moving away from us fast.
---@param root BasePart
---@param myPos Vector3
---@return boolean
local function movingAway(root, myPos)
	local flat = root.AssemblyLinearVelocity * FLAT
	local offset = (myPos - root.Position) * FLAT
	if flat.Magnitude < SIDE_BURST_SPEED - 4 or offset.Magnitude < 0.1 then
		return false
	end

	return flat:Dot(offset.Unit) < -SIDE_AWAY_SPEED
end

---Whether an enemy is playing one of the two side dash animations.
---@param record table
---@return boolean
local function playingSideDash(record)
	for _, track in ipairs(record.source:GetPlayingAnimationTracks()) do
		local id = animationId(track)
		if id and SIDE_IDS[id] then
			return true
		end
	end

	return false
end

---Click at the dasher on the same frame and start turning to it. sendM1 lets go of block in the same call, so the click
---goes out through a block.
---@param record table
---@return boolean done False when only the M1 gap turned it down, so it is worth another try.
---@return boolean sent
local function answerSide(record)
	if not Settings.sideM1 or not record.alive or not answerable(record) then
		return true, false
	end

	local sent, retry = Answer.m1(record, SIDE_HOLD, "side")
	return sent or not retry, sent
end

---A side dash has just begun. Answered on this very frame, or when its delay is up. Returns whether the dash is dealt
---with: answered, queued, already answered by another signal, or too old to be answered.
---@param record table
---@param myPos Vector3
---@param now number
---@param age number? How far into its animation the dash was when seen.
---@param track AnimationTrack? The animation it was seen by: the answer is dropped once it stops.
---@param via string Which signal saw it, for the log.
---@return boolean
local function startSide(record, myPos, now, age, track, via)
	if record.sideAt and now - record.sideAt < SIDE_COOLDOWN then
		return true
	end

	if isrbxactive and not isrbxactive() then
		return false
	end

	local distance = dashDistance(record.root, myPos)
	local delay, zone = pickZone(distance)
	if not zone then
		SideLog.skip(record, "side", string.format("dash at %.1f studs is outside the ranges", distance))
		return false
	end

	-- Close up the window is wider, and the dash is taken from any side, aimed or not.
	if age and age > (zone == "close" and SIDE_CLOSE_WINDOW or SIDE_START_WINDOW) then
		SideLog.skip(record, "side", string.format("dash seen %.0fms into its animation, too old", age * 1000))
		return true
	end

	if zone == "far" and (aimDot(record.root, myPos) < SIDE_AIM_DOT or movingAway(record.root, myPos)) then
		SideLog.skip(record, "side", string.format("far dash at %.1f studs is not aimed at us or is moving away", distance))
		return false
	end

	if not answerable(record) then
		SideLog.skip(record, "side", "cannot answer now (your state or theirs)")
		return false
	end

	record.sideAt = now
	SideLog.begin(record, "side", (track and record.sideTracks[track]) or now, now, string.format(
		"%s/%s d%.1f age %s", zone, via, distance, age and string.format("%.0fms", age * 1000) or "n/a"
	))
	local retry = zone == "close" and SIDE_CLOSE_RETRY or SIDE_RETRY
	if delay <= 0 then
		local done, sent = answerSide(record)
		if not done then
			-- The gap after an earlier M1 turned it down: try again every frame while the dash is young.
			table.insert(SideDash.pending, { record = record, track = track, dueAt = now, expiresAt = now + retry })
		end
	else
		table.insert(SideDash.pending, { record = record, track = track, dueAt = now + delay, expiresAt = now + delay + retry })
	end

	return true
end

---Send the answers whose delay is up, and drop the ones that took too long, whose dash is over, or that no longer
---make sense. An answer the M1 gap turned down stays until its window ends and goes out the frame the gap clears.
---@param now number
local function stepPending(now)
	local pending = SideDash.pending
	for index = #pending, 1, -1 do
		local item = pending[index]
		if now > item.expiresAt or not item.record.alive or not Settings.sideM1 or (item.track and not item.track.IsPlaying) then
			table.remove(pending, index)
		elseif now >= item.dueAt then
			local done, sent = answerSide(item.record)
			if done then
				table.remove(pending, index)
			end
		end
	end
end

---An enemy played an animation: a side dash is answered the moment it is seen, and kept in sight until it is.
---@param record table
---@param track AnimationTrack
function SideDash.onTrack(record, track)
	if not Settings.sideM1 or not record.ready or not record.alive then
		return
	end

	local id = animationId(track)
	if not id or not SIDE_IDS[id] or record.sideDone[track] then
		return
	end

	local myPos = getSelf()
	if not myPos then
		return
	end

	-- Not in range yet or not answerable yet: step looks again every frame while the dash is young.
	if startSide(record, myPos, os.clock(), track.TimePosition, track, "animation") then
		record.sideDone[track] = true
	else
		record.sideTracks[track] = os.clock()
	end
end

---The SideDash marker appeared in an enemy's character. It comes after the animation, so it only answers a dash
---nothing else saw.
---@param record table
function SideDash.onMarker(record)
	if not Settings.sideM1 or not record.ready or not record.alive then
		return
	end

	local myPos = getSelf()
	if myPos then
		startSide(record, myPos, os.clock(), 0, nil, "marker")
	end
end

---One frame of side dash M1: every enemy in reach is watched for the movement of a dash, the side dash tracks seen
---so far are kept in sight until they are answered, and close enemies are checked for a track the event missed.
---@param now number
---@param myPos Vector3?
function SideDash.step(now, myPos)
	if #SideLog.active > 0 then
		SideLog.step(now)
	end

	if not Settings.sideM1 then
		if #SideDash.pending > 0 then
			table.clear(SideDash.pending)
		end

		return
	end

	if not myPos then
		return
	end

	stepPending(now)

	local closeRange = Settings.closeMode and Settings.closeRange or 0
	local reach = SIDE_REACH_SLACK + math.max(closeRange, Settings.farMode and Settings.farRange or 0)
	for _, record in pairs(Enemies.byModel) do
		if record.ready and record.alive and record.root.Parent and record.humanoid.Health > 0 then
			local distance = (record.root.Position - myPos).Magnitude
			if distance <= reach then
				-- A dash seen by its animation but not yet answerable is tried again on every frame.
				for track, seenAt in pairs(record.sideTracks) do
					if not track.IsPlaying or now - seenAt > SIDE_TRACK_LIFE or record.sideDone[track] then
						record.sideTracks[track] = nil
					elseif startSide(record, myPos, now, track.TimePosition, track, "animation") then
						record.sideDone[track] = true
						record.sideTracks[track] = nil
					end
				end

				-- Close in, the animations are listed as well, so a dash whose event was missed still counts.
				if distance <= closeRange + SIDE_REACH_SLACK and now - (record.scanAt or 0) >= SIDE_SCAN then
					record.scanAt = now
					for _, track in ipairs(record.source:GetPlayingAnimationTracks()) do
						local id = animationId(track)
						if id and SIDE_IDS[id] and not record.sideDone[track] and not record.sideTracks[track] then
							SideDash.onTrack(record, track)
						end
					end
				end
			else
				record.planar, record.planarOlder, record.motionPos = nil, nil, nil
			end
		end
	end
end

---Forget everything a side dash was about to do.
function SideDash.reset()
	table.clear(SideDash.pending)
	for _, record in pairs(Enemies.byModel) do
		table.clear(record.sideTracks)
		record.sideAt = nil
	end
end

---Block for a set time, facing the enemy.
---@param record table
---@param seconds number
---@param now number
local function pulse(record, seconds, now)
	record.pulseOwner = record.pulseOwner or {}
	-- A marker and an animation can report one swing: the shorter must not cut the longer off.
	seconds = math.max(seconds, (Block.holds[record.pulseOwner] or now) - now)
	Block.hold(record.pulseOwner, seconds, now, seconds)
end

---Plan an M1 for after a block. It is only ever planned, and only ever sent, while M1 after block is on.
---@param record table
---@param at number
local function queueAfter(record, at)
	if not Settings.autoM1 then
		return
	end

	local item = AutoBlock.afters[record]
	if not item then
		local now = os.clock()
		SideLog.begin(record, "after", now, now, string.format("block ends in %.0fms", (at - now) * 1000))
		AutoBlock.afters[record] = { at = at, expiresAt = at + AFTER_WINDOW }
	elseif at > item.at then
		-- A longer report of the same swing moves the M1 back with the block.
		item.at, item.expiresAt = at, at + AFTER_WINDOW
	end
end

---Send the M1s that follow a block.
---@param now number
local function stepAfters(now)
	for record, item in pairs(AutoBlock.afters) do
		if not record.alive or now >= item.expiresAt or not Settings.autoBlock or not Settings.autoM1 then
			AutoBlock.afters[record] = nil
		elseif now >= item.at then
			local sent, retry = Answer.m1(record, M1_HOLD, "after")
			if sent or not retry then
				AutoBlock.afters[record] = nil
			end
		end
	end
end

---A marker appeared in an enemy's character: Auto Block blocks an M1, Interrupt M1 hits a move. Neither needs the other.
---@param record table
---@param instance Instance
local function onMarker(record, instance)
	if instance.Name == "SideDash" then
		SideDash.onMarker(record)
		return
	end

	local kind = STATUS_KIND[instance.Name]
	local wanted = (kind == "M1" and Settings.autoBlock) or (kind == "INTERRUPT" and Settings.interruptM1)
	if not wanted or not record.ready or not record.alive then
		return
	end

	-- Nothing is answered while Roblox is not the window in front.
	if isrbxactive and not isrbxactive() then
		return
	end

	local feature = kind == "INTERRUPT" and "interrupt" or "block"
	local myPos = getSelf()
	if not myPos or not answerable(record) then
		SideLog.skip(record, feature, instance.Name .. ": cannot answer now (your state or theirs)")
		return
	end

	local now = os.clock()
	local root = record.root
	local distance = (root.Position - myPos).Magnitude
	if kind == "INTERRUPT" then
		if distance <= CHASE_RANGE then
			SideLog.begin(record, feature, now, now, string.format("%s d%.1f", instance.Name, distance))
			Answer.m1(record, M1_HOLD, feature)
		else
			SideLog.skip(record, feature, string.format("%s at %.1f studs is out of range", instance.Name, distance))
		end
	elseif distance <= BLOCK_RANGE or (distance <= CHASE_RANGE and movingToward(root, myPos)) then
		SideLog.begin(record, feature, now, now, string.format("d%.1f %s", distance, distance <= BLOCK_RANGE and "near" or "chasing"))
		pulse(record, BLOCK_HOLD, now)
		SideLog.blocked(record, feature, os.clock(), BLOCK_HOLD + 0.3)
		queueAfter(record, now + BLOCK_HOLD)
	else
		SideLog.skip(record, feature, string.format("M1 at %.1f studs, not close or coming at us", distance))
	end
end

-- Shove M1 and Consecutive Block. Both are read off the enemy's animation, at a fixed range. A shove is judged when its
-- animation starts. A consecutive is watched for as long as its animation plays: the enemy may start it from further
-- off and cover the gap while punching, so block goes up the frame it is, or is about to be, inside the range, whether
-- we or they are the ones moving.
local Moves = { shoves = {}, consec = {} }
local SHOVE_ID = 10471336737
local CONSEC_ID = 10466974800
local SHOVE_RANGE = 8
local CONSEC_RANGE = 6
local CONSEC_LOOKAHEAD = 0.15
local CONSEC_START_RANGE = 16
local CONSEC_START_AIM = 0.5
local CONSEC_DROP = 20
local SHOVE_WINDOW = 0.25
local CONSEC_MAX = 1.5

---How far apart we and an enemy are now, and a moment from now at the speeds both move.
---@param root BasePart
---@param myPos Vector3
---@return number now, number ahead
local function closing(root, myPos)
	local character = localPlayer.Character
	local mine = character and character:FindFirstChild("HumanoidRootPart")
	local mySpeed = mine and mine.AssemblyLinearVelocity * FLAT or Vector3.zero
	local now = (root.Position - myPos).Magnitude
	local ahead = (root.Position + root.AssemblyLinearVelocity * FLAT * CONSEC_LOOKAHEAD - (myPos + mySpeed * CONSEC_LOOKAHEAD)).Magnitude
	return now, math.min(now, ahead)
end

---Put block up for a consecutive that is inside the range, or about to be. Returns whether it is up.
---@param record table
---@param item table
---@param now number
---@param start boolean? The frame the animation was seen: a consecutive that is aimed at us and near enough is blocked
---at once, since block takes about half our ping to reach the server and the first punch lands soon after the lunge.
---@return boolean
local function consecCheck(record, item, now, start)
	if item.up then
		return true
	end

	local myPos = getSelf()
	if not myPos or not answerable(record) then
		return false
	end

	local root = record.root
	local distance, ahead = closing(root, myPos)
	local aim = aimDot(root, myPos)
	local early = start and distance <= CONSEC_START_RANGE and aim >= CONSEC_START_AIM
	if not early and ahead > CONSEC_RANGE then
		SideLog.skip(record, "consec", string.format("%.1f studs, range is %d", distance, CONSEC_RANGE))
		return false
	end

	if aim < 0 then
		SideLog.skip(record, "consec", string.format("%.1f studs but facing away (aim %.2f)", distance, aim))
		return false
	end

	item.up = true
	item.upAt = now
	record.consecOwner = record.consecOwner or {}
	SideLog.begin(record, "consec", item.seenAt, now, string.format("d%.1f aim %.2f", distance, aim))
	Block.hold(record.consecOwner, 0.1, now)
	SideLog.blocked(record, "consec", os.clock(), CONSEC_MAX + 0.25)
	return true
end

---An enemy played an animation: a shove is answered with an M1 after the delay, a consecutive is watched for.
---@param record table
---@param track AnimationTrack
function Moves.onTrack(record, track)
	local id = animationId(track)
	if id ~= SHOVE_ID and id ~= CONSEC_ID then
		return
	end

	local shove = id == SHOVE_ID
	local enabled = shove and Settings.shoveM1 or (not shove and Settings.consecBlock)
	if not enabled or not record.ready or not record.alive then
		return
	end

	if isrbxactive and not isrbxactive() then
		return
	end

	local now = os.clock()
	if not shove then
		local item = { track = track, endAt = now + CONSEC_MAX, seenAt = now }
		Moves.consec[record] = item
		consecCheck(record, item, now, true)
		return
	end

	local myPos = getSelf()
	if not myPos or not answerable(record) then
		SideLog.skip(record, "shove", "cannot answer now (your state or theirs)")
		return
	end

	local root = record.root
	local distance = (root.Position - myPos).Magnitude
	local aim = aimDot(root, myPos)
	if distance > SHOVE_RANGE then
		SideLog.skip(record, "shove", string.format("%.1f studs, range is %d", distance, SHOVE_RANGE))
		return
	end

	if aim < SIDE_AIM_DOT then
		SideLog.skip(record, "shove", string.format("%.1f studs but not facing us (aim %.2f)", distance, aim))
		return
	end

	-- A block that is up is let go of now, so the release is ahead of the click and not beside it.
	local blocking = Block.holding
	if blocking then
		Block.holding = false
		Block.pausedUntil = now + M1_RESUME
		send(RELEASE)
	end

	local due = now + Settings.shoveDelay / 1000
	SideLog.begin(record, "shove", now, now, string.format(
		"d%.1f aim %.2f delay %dms%s", distance, aim, Settings.shoveDelay, blocking and " block was up" or ""
	))
	Moves.shoves[record] = { track = track, dueAt = due, expiresAt = due + SHOVE_WINDOW }
	if due <= now then
		Moves.step(now)
	end
end

---One frame: send the shove M1s that are due, put block up for a consecutive as soon as it is in range and keep it up
---while the animation plays.
---@param now number
function Moves.step(now)
	for record, item in pairs(Moves.shoves) do
		if not record.alive or now >= item.expiresAt or not Settings.shoveM1 or not item.track.IsPlaying then
			SideLog.skip(record, "shove", "no M1 went out before the shove window ended")
			Moves.shoves[record] = nil
		elseif now >= item.dueAt then
			if answerable(record) then
				local sent, retry = Answer.m1(record, M1_HOLD, "shove")
				if sent or not retry then
					Moves.shoves[record] = nil
				end
			else
				Moves.shoves[record] = nil
			end
		end
	end

	for record, item in pairs(Moves.consec) do
		if not record.alive or now >= item.endAt or not Settings.consecBlock or not item.track.IsPlaying then
			Moves.consec[record] = nil
			if item.up then
				SideLog.endBlock(record, "consec", now)
				Block.cut(record.consecOwner, now, true)
			else
				SideLog.skip(record, "consec", "never came inside the range while the animation played")
			end
		elseif consecCheck(record, item, now) then
			local myPos = getSelf()
			if myPos and now - item.upAt > 0.3 and (record.root.Position - myPos).Magnitude > CONSEC_DROP then
				-- Blocked early and the enemy is nowhere near after all: let go, and watch for it coming in.
				item.up = false
				SideLog.endBlock(record, "consec", now)
				Block.cut(record.consecOwner, now, true)
			else
				Block.keep(record.consecOwner, 0.1, now)
			end
		end
	end
end

---Everything Auto Block does in one frame.
---@param now number
---@param myPos Vector3?
function AutoBlock.step(now, myPos)
	if next(AutoBlock.afters) ~= nil then
		SilComp.guard("m1 after block", stepAfters, now)
	end

	if next(Moves.shoves) ~= nil or next(Moves.consec) ~= nil then
		SilComp.guard("moves", Moves.step, now)
	end

	SilComp.guard("face", Face.step, now)
	SilComp.guard("block", Block.update, now)
end

---Let go of everything Auto Block holds.
function AutoBlock.reset()
	local now = os.clock()
	for _, record in pairs(Enemies.byModel) do
		if record.pulseOwner then
			Block.cut(record.pulseOwner, now, true)
		end
	end

	table.clear(AutoBlock.afters)
	Face.stop()
	Block.reset()
end

---Let go of what is held for one enemy, which has gone.
---@param record table
---@param now number
function AutoBlock.release(record, now)
	if record.pulseOwner then
		Block.cut(record.pulseOwner, now, true)
	end

	if record.consecOwner then
		Block.cut(record.consecOwner, now, true)
	end

	Moves.shoves[record], Moves.consec[record] = nil, nil
	AutoBlock.afters[record] = nil
end

-- Whitelist.

-- Players the features ignore. The manual choices are kept in the settings as a list of user ids; friends are ignored
-- on top of that while the friend check is on. An ignored player is simply not listened to, so no feature reacts to
-- them, and listening starts again the moment they are taken off.
local Whitelist = { friends = {}, asked = {}, redraw = nil }

---The player behind a fighter model, when there is one.
---@param model Instance
---@return Player?
function Whitelist.playerOf(model)
	local player = playersService:GetPlayerFromCharacter(model)
	if player then
		return player
	end

	local named = playersService:FindFirstChild(model.Name)
	return named and named:IsA("Player") and named or nil
end

---Whether this player is on the manual list.
---@param player Player
---@return boolean
function Whitelist.manual(player)
	return string.find("," .. Settings.whitelist .. ",", "," .. player.UserId .. ",", 1, true) ~= nil
end

---Whether the features ignore this player.
---@param player Player
---@return boolean
function Whitelist.has(player)
	return Whitelist.manual(player) or (Settings.whitelistFriends and Whitelist.friends[player.UserId] == true)
end

---Whether the features ignore the player behind this model.
---@param model Instance
---@return boolean
function Whitelist.hasModel(model)
	local player = Whitelist.playerOf(model)
	return player ~= nil and player ~= localPlayer and Whitelist.has(player)
end

---The manual list with a player put on or taken off, as the text the setting keeps.
---@param player Player
---@param on boolean
---@return string
function Whitelist.listFor(player, on)
	local ids = {}
	for id in string.gmatch(Settings.whitelist, "%d+") do
		ids[tonumber(id)] = true
	end

	ids[player.UserId] = on or nil

	local list = {}
	for id in pairs(ids) do
		table.insert(list, string.format("%d", id))
	end

	table.sort(list)
	return table.concat(list, ",")
end

---Redraw the list after the ignored players change.
function Whitelist.apply()
	-- A friend check can answer after detach.
	if SilComp.detached then
		return
	end

	local live = Enemies.live
	if live then
		for _, child in ipairs(live:GetChildren()) do
			if child:IsA("Model") then
				if Whitelist.hasModel(child) then
					Enemies.remove(child)
				else
					Enemies.add(child)
				end
			end
		end
	end

	if Whitelist.redraw then
		Whitelist.redraw()
	end
end

---Ask once whether a player is a friend, without holding anything up. The answer is applied when it is in.
---@param player Player
function Whitelist.checkFriend(player)
	local id = player.UserId
	if player == localPlayer or Whitelist.asked[id] then
		return
	end

	Whitelist.asked[id] = true
	task.spawn(function()
		local ok, friend = pcall(function()
			return localPlayer:IsFriendsWith(id)
		end)

		if not ok then
			Whitelist.asked[id] = nil
		elseif friend then
			Whitelist.friends[id] = true
			Whitelist.apply()
		end
	end)
end

---Start following who is in the server.
function Whitelist.start()
	for _, player in ipairs(playersService:GetPlayers()) do
		Whitelist.checkFriend(player)
	end

	connect(playersService.PlayerAdded, function(player)
		Whitelist.checkFriend(player)
		if Whitelist.redraw then
			Whitelist.redraw()
		end
	end)

	-- The player is still counted while this fires, so the list is drawn a moment later.
	connect(playersService.PlayerRemoving, function()
		task.defer(function()
			if Whitelist.redraw then
				Whitelist.redraw()
			end
		end)
	end)
end

-- Enemies.

---Connect one fighter's listeners. Yields while its parts arrive.
---@param model Instance
---@param record table
function Enemies.setup(model, record)
	local humanoid = model:WaitForChild("Humanoid", 5)
	local root = model:WaitForChild("HumanoidRootPart", 5)

	-- Removed, or removed and added again, while waiting: this record no longer owns the model.
	if Enemies.byModel[model] ~= record then
		return
	end

	if not humanoid or not root or model == localPlayer.Character then
		Enemies.remove(model)
		return
	end

	record.humanoid = humanoid
	record.root = root

	-- One listener on the animator: the humanoid repeats the animator's events, so listening to both answers twice.
	local function listen(source)
		record.source = source
		local connection = source.AnimationPlayed:Connect(function(track)
			SilComp.guard("animation", SideDash.onTrack, record, track)
			SilComp.guard("moves", Moves.onTrack, record, track)
		end)
		table.insert(record.connections, connection)
		return connection
	end

	local animator = humanoid:FindFirstChildOfClass("Animator")
	local first = listen(animator or humanoid)
	if not animator then
		table.insert(record.connections, humanoid.ChildAdded:Connect(function(child)
			if child:IsA("Animator") and first then
				first:Disconnect()
				first = nil
				listen(child)
			end
		end))
	end

	table.insert(record.connections, model.DescendantAdded:Connect(function(instance)
		SilComp.guard("marker", onMarker, record, instance)
	end))

	-- A dead fighter keeps its record, so it is not added again, but nothing stays connected.
	local function died()
		record.alive = false
		Enemies.disconnect(record)
		AutoBlock.release(record, os.clock())
	end
	table.insert(record.connections, humanoid.Died:Connect(died))

	-- A replaced humanoid or root would leave the record pointing at the old one.
	table.insert(record.connections, model.ChildRemoved:Connect(function(child)
		if child ~= humanoid and child ~= root then
			return
		end

		task.defer(function()
			if Enemies.byModel[model] == record then
				Enemies.remove(model)
				if Enemies.live and model.Parent == Enemies.live then
					Enemies.add(model)
				end
			end
		end)
	end))

	record.ready = true

	-- Died does not fire again for a fighter that was already dead.
	if humanoid.Health <= 0 then
		died()
	end
end

---Start listening to a fighter.
---@param model Instance
function Enemies.add(model)
	if SilComp.detached or Enemies.byModel[model] or not model:IsA("Model") or model == localPlayer.Character
		or playersService:GetPlayerFromCharacter(model) == localPlayer or Whitelist.hasModel(model) then
		return
	end

	local record = { model = model, alive = true, ready = false, connections = {}, sideTracks = {}, sideDone = setmetatable({}, { __mode = "k" }) }
	Enemies.byModel[model] = record

	task.spawn(function()
		if not SilComp.guard("enemy setup", Enemies.setup, model, record) and Enemies.byModel[model] == record then
			Enemies.remove(model)
		end
	end)
end

---@param record table
function Enemies.disconnect(record)
	for _, connection in ipairs(record.connections) do
		connection:Disconnect()
	end

	table.clear(record.connections)
end

---Stop listening to a fighter.
---@param model Instance
function Enemies.remove(model)
	local record = Enemies.byModel[model]
	if not record then
		return
	end

	record.alive = false
	Enemies.byModel[model] = nil
	Enemies.disconnect(record)
	AutoBlock.release(record, os.clock())
end

---Watch the folder the fighters stand in.
function Enemies.start()
	task.spawn(function()
		local live = workspace:WaitForChild("Live", 15)
		-- Detach can happen during the wait.
		if not live or SilComp.detached then
			return
		end

		Enemies.live = live
		for _, model in ipairs(live:GetChildren()) do
			Enemies.add(model)
		end

		connect(live.ChildAdded, Enemies.add)
		connect(live.ChildRemoved, Enemies.remove)
	end)
end

-- GUI.

local COLORS = {
	bg = Color3.fromRGB(14, 14, 16),
	panel = Color3.fromRGB(19, 19, 22),
	head = Color3.fromRGB(22, 30, 48),
	field = Color3.fromRGB(26, 26, 30),
	line = Color3.fromRGB(36, 36, 42),
	ink = Color3.fromRGB(240, 242, 248),
	accent = Color3.fromRGB(150, 112, 240),
	text = Color3.fromRGB(214, 216, 224),
	dim = Color3.fromRGB(120, 122, 134),
	off = Color3.fromRGB(38, 38, 44),
	over = Color3.fromRGB(34, 34, 40),
	row = Color3.fromRGB(23, 23, 27),
}

local Gui = { tabs = {}, refreshers = {}, orders = setmetatable({}, { __mode = "k" }), stats = {} }

---Make an instance with properties and a parent.
---@param class string
---@param props table
---@param parent Instance?
---@return Instance
local function create(class, props, parent)
	local instance = Instance.new(class)
	for key, value in pairs(props) do
		instance[key] = value
	end

	instance.Parent = parent
	return instance
end

---@param instance Instance
---@param radius number
local function corner(instance, radius)
	create("UICorner", { CornerRadius = UDim.new(0, radius) }, instance)
end

---@param instance Instance
---@param color Color3
---@param thickness number
---@return UIStroke
local function outline(instance, color, thickness)
	return create("UIStroke", { Color = color, Thickness = thickness, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, instance)
end

---A transparent text label.
---@param parent Instance
---@param props table
---@return TextLabel
local function label(parent, props)
	local base = {
		BackgroundTransparency = 1,
		TextColor3 = COLORS.text,
		Font = Enum.Font.GothamMedium,
		TextSize = 13,
		TextXAlignment = Enum.TextXAlignment.Left,
	}
	for key, value in pairs(props) do
		base[key] = value
	end

	return create("TextLabel", base, parent)
end

---Whether an input is a mouse button or a touch.
---@param input InputObject
---@return boolean
local function isPointer(input)
	return input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch
end

---Ease a property of an instance to a value.
---@param instance Instance
---@param props table
---@param seconds number?
local function ease(instance, props, seconds)
	tweenService:Create(instance, TweenInfo.new(seconds or 0.12, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), props):Play()
end

---Ease the colour of a surface to one colour while the pointer is over it, and back.
---@param hit GuiObject What the pointer is over.
---@param surface GuiObject What changes colour.
---@param rest Color3
---@param over Color3
---@param property string? BackgroundColor3 unless named.
local function hover(hit, surface, rest, over, property)
	property = property or "BackgroundColor3"
	connect(hit.MouseEnter, function()
		ease(surface, { [property] = over })
	end)
	connect(hit.MouseLeave, function()
		ease(surface, { [property] = rest })
	end)
end

---The next layout order inside a parent.
---@param parent Instance
---@return number
function Gui.nextOrder(parent)
	Gui.orders[parent] = (Gui.orders[parent] or 0) + 1
	return Gui.orders[parent]
end

---Change a setting, redraw what shows it and save.
---@param key string
---@param value any
function Gui.set(key, value)
	if Settings[key] == value then
		return
	end

	Settings[key] = value
	for _, refresh in ipairs(Gui.refreshers[key] or {}) do
		refresh()
	end

	if key == "autoBlock" and not value then
		AutoBlock.reset()
	end

	if key == "sideM1" and not value then
		SideDash.reset()
	end

	-- Who is ignored changed: listen to the right fighters.
	if key == "whitelist" or key == "whitelistFriends" then
		Whitelist.apply()
	end

	Config.queueSave()
end

---Redraw a control whenever its setting changes.
---@param key string
---@param refresh function
function Gui.bindRefresh(key, refresh)
	Gui.refreshers[key] = Gui.refreshers[key] or {}
	table.insert(Gui.refreshers[key], refresh)
end

---A short message at the top of the window area.
---@param text string
function Gui.notify(text)
	if not Gui.gui then
		return
	end

	if Gui.toast then
		Gui.toast:Destroy()
	end

	local toast = create("TextLabel", {
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 14),
		Size = UDim2.fromOffset(220, 30),
		BackgroundColor3 = COLORS.panel,
		BorderSizePixel = 0,
		Text = text,
		TextColor3 = COLORS.text,
		Font = Enum.Font.GothamMedium,
		TextSize = 12,
	}, Gui.gui)
	corner(toast, 9)
	local edge = create("Frame", { Size = UDim2.new(0, 3, 1, -12), Position = UDim2.fromOffset(6, 6), BackgroundColor3 = COLORS.accent, BorderSizePixel = 0 }, toast)
	corner(edge, 2)
	toast.Position = UDim2.new(0.5, 0, 0, 2)
	toast.TextTransparency = 1
	ease(toast, { Position = UDim2.new(0.5, 0, 0, 14), TextTransparency = 0 }, 0.16)
	Gui.toast = toast
	task.delay(1.8, function()
		if Gui.toast == toast then
			toast:Destroy()
			Gui.toast = nil
		end
	end)
end

---Follow a pointer until it lets go.
---@param input InputObject
---@param callback function Called with the pointer position.
function Gui.beginDrag(input, callback)
	Gui.dragging = callback
	callback(input.Position)
end

-- A card of rows, in one of the two columns of a page.

---@param page table
---@param title string
---@param column number
---@return Frame
function Gui.panel(page, title, column)
	local parent = page.columns[page.wide and 1 or column]
	local body = create("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = COLORS.panel,
		BackgroundTransparency = 0.3,
		BorderSizePixel = 0,
		LayoutOrder = Gui.nextOrder(parent),
	}, parent)
	corner(body, 8)
	create("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder }, body)
	create("UIPadding", { PaddingBottom = UDim.new(0, 6) }, body)

	local header = create("Frame", { Size = UDim2.new(1, 0, 0, 34), BackgroundTransparency = 1, LayoutOrder = Gui.nextOrder(body) }, body)
	local mark = create("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 12, 0.5, 0), Size = UDim2.fromOffset(3, 12), BackgroundColor3 = COLORS.accent, BorderSizePixel = 0 }, header)
	corner(mark, 2)
	label(header, {
		Position = UDim2.fromOffset(24, 0),
		Size = UDim2.new(1, -36, 1, 0),
		Text = title,
		TextColor3 = COLORS.ink,
		Font = Enum.Font.GothamBold,
		TextSize = 13,
		TextTruncate = Enum.TextTruncate.AtEnd,
	})

	return body
end

---A row with a title and a small line under it. `left` is the space before the text and `right` the space kept for
---the control on the right.
---@param body Frame
---@param title string
---@param subtitle string?
---@param left number?
---@param right number?
---@return Frame
function Gui.row(body, title, subtitle, left, right)
	left = left or 12
	right = right or 12
	local row = create("Frame", {
		Size = UDim2.new(1, 0, 0, subtitle and 40 or 30),
		BackgroundTransparency = 1,
		LayoutOrder = Gui.nextOrder(body),
	}, body)

	label(row, {
		Position = UDim2.fromOffset(left, subtitle and 4 or 0),
		Size = UDim2.new(1, -(left + right), 0, subtitle and 18 or 30),
		Text = title,
		TextSize = 12,
		TextTruncate = Enum.TextTruncate.AtEnd,
	})

	if subtitle then
		label(row, {
			Position = UDim2.fromOffset(left, 21),
			Size = UDim2.new(1, -(left + right), 0, 14),
			Text = subtitle,
			TextColor3 = COLORS.dim,
			Font = Enum.Font.Gotham,
			TextSize = 10,
			TextTruncate = Enum.TextTruncate.AtEnd,
		})
	end

	return row
end

---A checkbox row. The whole row can be pressed; `read` says whether it is ticked and `write` runs on a press.
---@param body Frame
---@param title string
---@param subtitle string?
---@param read function
---@param write function
---@return function refresh Redraws the tick from `read`.
function Gui.check(body, title, subtitle, read, write)
	local row = Gui.row(body, title, subtitle, 38, 12)
	local box = create("Frame", {
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 12, 0.5, 0),
		Size = UDim2.fromOffset(16, 16),
		BackgroundColor3 = COLORS.field,
		BorderSizePixel = 0,
	}, row)
	corner(box, 4)
	local edge = outline(box, COLORS.field, 1)

	-- The tick is two short bars: a small one and a long one.
	local tick = {}
	for index, spec in ipairs({
		{ Vector2.new(5, 9.5), Vector2.new(2, 5), -45 },
		{ Vector2.new(9, 8), Vector2.new(2, 9), 45 },
	}) do
		tick[index] = create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromOffset(spec[1].X, spec[1].Y),
			Size = UDim2.fromOffset(spec[2].X, spec[2].Y),
			Rotation = spec[3],
			BackgroundColor3 = COLORS.ink,
			BorderSizePixel = 0,
			Visible = false,
		}, box)
	end

	local hit = create("TextButton", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = COLORS.row, BackgroundTransparency = 1, BorderSizePixel = 0, Text = "", AutoButtonColor = false, ZIndex = 0 }, row)
	connect(hit.MouseEnter, function()
		ease(hit, { BackgroundTransparency = 0 })
	end)
	connect(hit.MouseLeave, function()
		ease(hit, { BackgroundTransparency = 1 })
	end)

	local function refresh()
		local on = read() == true
		ease(box, { BackgroundColor3 = on and COLORS.accent or COLORS.field })
		ease(edge, { Color = on and COLORS.accent or COLORS.field })
		for _, bar in ipairs(tick) do
			bar.Visible = on
		end
	end

	refresh()
	connect(hit.MouseButton1Click, write)
	return refresh
end

---A checkbox bound to a setting. The whole row can be pressed.
---@param body Frame
---@param title string
---@param subtitle string?
---@param key string
function Gui.toggle(body, title, subtitle, key)
	local refresh = Gui.check(body, title, subtitle, function()
		return Settings[key]
	end, function()
		Gui.set(key, not Settings[key])
	end)

	Gui.bindRefresh(key, refresh)
end

---A key bound to a setting: press, then press the new key. Backspace clears it, Escape cancels.
---@param body Frame
---@param title string
---@param subtitle string?
---@param key string
function Gui.keybind(body, title, subtitle, key)
	local row = Gui.row(body, title, subtitle, 12, 92)
	local button = create("TextButton", {
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -12, 0.5, 0),
		Size = UDim2.fromOffset(70, 22),
		BackgroundColor3 = COLORS.field,
		Text = "",
		TextColor3 = COLORS.text,
		Font = Enum.Font.GothamMedium,
		TextSize = 11,
		AutoButtonColor = false,
	}, row)
	corner(button, 5)
	hover(button, button, COLORS.field, COLORS.over)

	local function refresh()
		local value = tostring(Settings[key])
		button.Text = value
		button.TextColor3 = value == "None" and COLORS.dim or COLORS.text
	end

	Gui.bindRefresh(key, refresh)
	refresh()
	connect(button.MouseButton1Click, function()
		button.Text = "press a key"
		button.TextColor3 = COLORS.accent
		Gui.capture = function(code)
			Gui.capture = nil
			if code == Enum.KeyCode.Escape then
				refresh()
			elseif code == Enum.KeyCode.Backspace then
				Gui.set(key, "None")
				refresh()
			else
				local taken = false
				for _, other in ipairs({ "keyMenu", "keyAutoBlock", "keySideM1" }) do
					if other ~= key and Settings[other] == code.Name then
						taken = true
					end
				end

				if taken then
					Gui.notify(code.Name .. " is already used")
					refresh()
				else
					Gui.set(key, code.Name)
				end
			end
		end
	end)
end

---A slider bound to a number setting; the value beside it follows the drag at once.
---@param body Frame
---@param title string
---@param subtitle string?
---@param key string
---@param minimum number
---@param maximum number
---@param step number
---@param format function
function Gui.slider(body, title, subtitle, key, minimum, maximum, step, format)
	local row = create("Frame", {
		Size = UDim2.new(1, 0, 0, subtitle and 56 or 42),
		BackgroundTransparency = 1,
		LayoutOrder = Gui.nextOrder(body),
	}, body)
	label(row, { Position = UDim2.fromOffset(12, 4), Size = UDim2.new(1, -90, 0, 16), Text = title, TextSize = 12, TextTruncate = Enum.TextTruncate.AtEnd })
	local valueLabel = label(row, {
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -12, 0, 3),
		Size = UDim2.fromOffset(0, 18),
		AutomaticSize = Enum.AutomaticSize.X,
		BackgroundTransparency = 0,
		BackgroundColor3 = COLORS.field,
		TextXAlignment = Enum.TextXAlignment.Center,
		TextColor3 = COLORS.text,
		TextSize = 11,
	})
	corner(valueLabel, 5)
	create("UIPadding", { PaddingLeft = UDim.new(0, 7), PaddingRight = UDim.new(0, 7) }, valueLabel)
	local hit = create("TextButton", {
		Position = UDim2.fromOffset(12, 22),
		Size = UDim2.new(1, -24, 0, 16),
		BackgroundTransparency = 1,
		Text = "",
		AutoButtonColor = false,
	}, row)
	local track = create("Frame", {
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.fromScale(0, 0.5),
		Size = UDim2.new(1, 0, 0, 3),
		BackgroundColor3 = COLORS.off,
		BorderSizePixel = 0,
	}, hit)
	corner(track, 2)
	local fill = create("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = COLORS.accent, BorderSizePixel = 0 }, track)
	corner(fill, 2)
	local knob = create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0, 0.5),
		Size = UDim2.fromOffset(10, 10),
		BackgroundColor3 = COLORS.ink,
		BorderSizePixel = 0,
		ZIndex = 2,
	}, track)
	corner(knob, 6)
	local knobEdge = outline(knob, COLORS.accent, 0)
	local function grow(size, edge)
		ease(knob, { Size = UDim2.fromOffset(size, size) })
		ease(knobEdge, { Thickness = edge })
	end
	connect(hit.MouseEnter, function()
		grow(13, 2)
	end)
	connect(hit.MouseLeave, function()
		if Gui.dragging == nil then
			grow(10, 0)
		end
	end)
	if subtitle then
		label(row, { Position = UDim2.fromOffset(12, 40), Size = UDim2.new(1, -24, 0, 12), Text = subtitle, TextColor3 = COLORS.dim, Font = Enum.Font.Gotham, TextSize = 10, TextTruncate = Enum.TextTruncate.AtEnd })
	end

	local function refresh()
		local alpha = math.clamp((Settings[key] - minimum) / (maximum - minimum), 0, 1)
		fill.Size = UDim2.fromScale(alpha, 1)
		knob.Position = UDim2.fromScale(alpha, 0.5)
		valueLabel.Text = format(Settings[key])
	end

	local function setFromPosition(position)
		local alpha = math.clamp((position.X - track.AbsolutePosition.X) / math.max(track.AbsoluteSize.X, 1), 0, 1)
		local value = minimum + math.floor((maximum - minimum) * alpha / step + 0.5) * step
		Gui.set(key, math.clamp(math.floor(value * 1000 + 0.5) / 1000, minimum, maximum))
	end

	Gui.bindRefresh(key, refresh)
	refresh()
	connect(hit.InputBegan, function(input)
		if isPointer(input) then
			grow(13, 2)
			Gui.beginDrag(input, setFromPosition)
		end
	end)
	connect(userInputService.InputEnded, function(input)
		if isPointer(input) then
			grow(10, 0)
		end
	end)
end

---A live value on a row; `read` returns the text.
---@param body Frame
---@param title string
---@param read function
function Gui.stat(body, title, read)
	local row = Gui.row(body, title, nil, 12, 150)
	local value = label(row, {
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -12, 0.5, 0),
		Size = UDim2.fromOffset(130, 18),
		TextXAlignment = Enum.TextXAlignment.Right,
		TextColor3 = COLORS.dim,
		TextSize = 11,
	})
	table.insert(Gui.stats, { label = value, read = read })
end

---A row of buttons side by side, each { text, callback }. The callback gets the button.
---@param body Frame
---@param specs table
---@return table buttons
function Gui.buttons(body, specs)
	local row = create("Frame", { Size = UDim2.new(1, 0, 0, 38), BackgroundTransparency = 1, LayoutOrder = Gui.nextOrder(body) }, body)
	create("UIPadding", { PaddingLeft = UDim.new(0, 12), PaddingRight = UDim.new(0, 12), PaddingTop = UDim.new(0, 5), PaddingBottom = UDim.new(0, 5) }, row)
	create("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder }, row)

	local buttons = {}
	for index, spec in ipairs(specs) do
		local button = create("TextButton", {
			Size = UDim2.new(1 / #specs, -8 * (#specs - 1) / #specs, 1, 0),
			BackgroundColor3 = COLORS.field,
			BorderSizePixel = 0,
			Text = spec[1],
			TextColor3 = COLORS.text,
			Font = Enum.Font.GothamMedium,
			TextSize = 12,
			AutoButtonColor = false,
			LayoutOrder = index,
		}, row)
		corner(button, 6)
		hover(button, button, COLORS.field, COLORS.over)
		connect(button.MouseButton1Click, function()
			spec[2](button)
		end)
		buttons[index] = button
	end

	return buttons
end

---A full width button.
---@param body Frame
---@param text string
---@param callback function
---@return TextButton
function Gui.button(body, text, callback)
	return Gui.buttons(body, { { text, callback } })[1]
end

---Add a tab to the header with one page of two columns; a `wide` page has one column across the whole width.
---@param name string
---@param wide boolean?
---@return table page
function Gui.addTab(name, wide)
	local button = create("TextButton", {
		Size = UDim2.new(1, 0, 0, 32),
		BackgroundColor3 = COLORS.accent,
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Text = name,
		TextColor3 = COLORS.dim,
		TextXAlignment = Enum.TextXAlignment.Left,
		Font = Enum.Font.GothamMedium,
		TextSize = 13,
		AutoButtonColor = false,
		LayoutOrder = #Gui.tabs + 1,
	}, Gui.tabBar)
	corner(button, 7)
	create("UIPadding", { PaddingLeft = UDim.new(0, 16) }, button)
	local bar = create("Frame", {
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, -16, 0.5, 0),
		Size = UDim2.fromOffset(3, 16),
		BackgroundColor3 = COLORS.accent,
		BorderSizePixel = 0,
		Visible = false,
	}, button)
	corner(bar, 2)
	connect(button.MouseEnter, function()
		if button.BackgroundTransparency > 0.9 then
			ease(button, { BackgroundTransparency = 0.92 })
		end
	end)
	connect(button.MouseLeave, function()
		if button.BackgroundTransparency > 0.85 then
			ease(button, { BackgroundTransparency = 1 })
		end
	end)

	local scroller = create("ScrollingFrame", {
		Position = UDim2.fromOffset(Gui.sideWidth + 12, 48),
		Size = UDim2.new(1, -(Gui.sideWidth + 24), 1, -80),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ScrollBarThickness = 2,
		ScrollBarImageColor3 = COLORS.line,
		CanvasSize = UDim2.new(),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		Visible = false,
	}, Gui.window)

	local columns = {}
	for index = 1, wide and 1 or 2 do
		local column = create("Frame", {
			Position = wide and UDim2.new() or UDim2.new((index - 1) * 0.5, index == 2 and 4 or 0, 0, 0),
			Size = wide and UDim2.new(1, -4, 0, 0) or UDim2.new(0.5, -4, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundTransparency = 1,
		}, scroller)
		create("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 8) }, column)
		columns[index] = column
	end

	local page = { name = name, wide = wide, scroller = scroller, columns = columns }
	table.insert(Gui.tabs, { name = name, button = button, bar = bar, page = page })
	connect(button.MouseButton1Click, function()
		Gui.select(name)
	end)

	return page
end

---Show one tab.
---@param name string
function Gui.select(name)
	for _, tab in ipairs(Gui.tabs) do
		local selected = tab.name == name
		ease(tab.button, { BackgroundTransparency = selected and 0.82 or 1, TextColor3 = selected and COLORS.ink or COLORS.dim })
		tab.bar.Visible = selected
		tab.page.scroller.Visible = selected
		if selected then
			Gui.footer.Text = tab.name
		end
	end
end

---Show or hide the window.
---@param open boolean
function Gui.setOpen(open)
	if open and not Gui.window.Visible then
		Gui.scale.Scale = 0.96
		Gui.window.Visible = true
		tweenService:Create(Gui.scale, TweenInfo.new(0.14, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), { Scale = 1 }):Play()
		return
	end

	Gui.window.Visible = open
end

---Build the window.
function Gui.build()
	local viewport = workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize or Vector2.new(1280, 720)
	local width = math.clamp(viewport.X - 40, 560, 780)
	local height = math.clamp(viewport.Y - 110, 320, 430)

	Gui.gui = create("ScreenGui", { Name = "SilComp", ResetOnSpawn = false, IgnoreGuiInset = true, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 100 })
	Gui.gui.Parent = (gethui and gethui()) or coreGui

	Gui.window = create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.new(0.5, 0, 0.5, 26),
		Size = UDim2.fromOffset(width, height),
		BackgroundColor3 = Color3.new(1, 1, 1),
		BorderSizePixel = 0,
		ClipsDescendants = true,
		Active = true,
	}, Gui.gui)
	corner(Gui.window, 12)
	create("UIGradient", {
		Rotation = 125,
		Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0, Color3.fromRGB(52, 34, 96)),
			ColorSequenceKeypoint.new(0.5, Color3.fromRGB(20, 14, 34)),
			ColorSequenceKeypoint.new(1, Color3.fromRGB(10, 8, 16)),
		}),
	}, Gui.window)
	Gui.scale = create("UIScale", { Scale = 1 }, Gui.window)

	-- The tabs stand in a column on the left, on a shade that fades out into the page.
	local sideWidth = 150
	Gui.sideWidth = sideWidth
	local side = create("Frame", { Size = UDim2.new(0, sideWidth + 40, 1, 0), BackgroundColor3 = Color3.new(0, 0, 0), BorderSizePixel = 0 }, Gui.window)
	corner(side, 12)
	create("UIGradient", { Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.3), NumberSequenceKeypoint.new(0.78, 0.55), NumberSequenceKeypoint.new(1, 1) }) }, side)
	local wordmark = label(side, {
		Position = UDim2.fromOffset(20, 14),
		Size = UDim2.fromOffset(110, 30),
		Text = "Sil comp",
		TextColor3 = COLORS.ink,
		Font = Enum.Font.GothamBold,
		TextSize = 20,
	})
	create("UIGradient", { Color = ColorSequence.new(Color3.new(1, 1, 1), Color3.fromRGB(196, 170, 255)) }, wordmark)

	-- The header holds the close button, and drags the window.
	local header = create("Frame", { Position = UDim2.fromOffset(sideWidth, 0), Size = UDim2.new(1, -sideWidth, 0, 44), BackgroundTransparency = 1, BorderSizePixel = 0, Active = true }, Gui.window)

	local closeButton = create("TextButton", {
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -10, 0.5, 0),
		Size = UDim2.fromOffset(24, 24),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Text = "x",
		TextColor3 = COLORS.dim,
		Font = Enum.Font.GothamBold,
		TextSize = 13,
		AutoButtonColor = false,
	}, header)
	connect(closeButton.MouseButton1Click, function()
		Gui.setOpen(false)
	end)
	hover(closeButton, closeButton, COLORS.dim, Color3.fromRGB(240, 110, 120), "TextColor3")
	connect(header.InputBegan, function(input)
		if isPointer(input) then
			local start = input.Position
			local origin = Gui.window.Position
			Gui.beginDrag(input, function(position)
				local moved = position - start
				Gui.window.Position = UDim2.new(origin.X.Scale, origin.X.Offset + moved.X, origin.Y.Scale, origin.Y.Offset + moved.Y)
			end)
		end
	end)

	Gui.tabBar = create("Frame", {
		Position = UDim2.fromOffset(8, 60),
		Size = UDim2.new(0, sideWidth - 16, 1, -72),
		BackgroundTransparency = 1,
	}, Gui.window)
	create("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 3) }, Gui.tabBar)

	-- The footer names the tab and carries the version.
	local footer = create("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, sideWidth, 1, 0), Size = UDim2.new(1, -sideWidth, 0, 24), BackgroundTransparency = 1 }, Gui.window)
	Gui.footer = label(footer, { Position = UDim2.fromOffset(14, 0), Size = UDim2.new(0.5, 0, 1, 0), Text = "", TextColor3 = COLORS.accent, TextSize = 11 })
	label(footer, {
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -14, 0, 0),
		Size = UDim2.new(0.5, 0, 1, 0),
		Text = "v" .. VERSION,
		TextColor3 = COLORS.dim,
		TextXAlignment = Enum.TextXAlignment.Right,
		TextSize = 11,
	})

	local combat = Gui.addTab("Combat")
	local main = Gui.panel(combat, "Auto Block", 1)
	Gui.toggle(main, "Auto Block", "Block incoming M1s", "autoBlock")
	Gui.keybind(main, "Toggle key", nil, "keyAutoBlock")
	Gui.toggle(main, "M1 after block", "Answer a block once the swing ends", "autoM1")

	local interrupt = Gui.panel(combat, "Interrupt M1", 2)
	Gui.toggle(interrupt, "Interrupt M1", "M1 an enemy's move to cut it off", "interruptM1")

	local studs = function(value)
		return value .. " studs"
	end
	local milliseconds = function(value)
		return value .. " ms"
	end

	local side = Gui.panel(combat, "Side Dash M1", 1)
	Gui.toggle(side, "Side Dash M1", "M1 a side dash the moment it starts, close or far", "sideM1")
	Gui.keybind(side, "Toggle key", nil, "keySideM1")
	Gui.toggle(side, "Close mode", "Any side dash this near is answered, aimed or not", "closeMode")
	Gui.slider(side, "Close range", "How near counts as close", "closeRange", 3, 40, 1, studs)
	Gui.slider(side, "Close delay", "Wait before the M1, 0 is the same frame", "closeDelay", 0, 300, 10, milliseconds)
	Gui.toggle(side, "Far mode", "A side dash aimed your way from further off", "farMode")
	Gui.slider(side, "Far range", "How far off a dash is answered", "farRange", 10, 60, 1, studs)
	Gui.slider(side, "Far delay", "Wait before the M1, 0 is the same frame", "farDelay", 0, 300, 10, milliseconds)

	local shove = Gui.panel(combat, "Shove M1", 2)
	Gui.toggle(shove, "Shove M1", "M1 an enemy's shove, even while you block", "shoveM1")
	Gui.slider(shove, "M1 delay", "Wait before the M1, 0 is the same frame", "shoveDelay", 0, 100, 10, milliseconds)

	local consec = Gui.panel(combat, "Consecutive Block", 2)
	Gui.toggle(consec, "Consecutive Block", "Block the moment a consecutive punches comes at you", "consecBlock")

	-- Comp.
	local tenths = function(value)
		return string.format("%.1f s", value / 10)
	end

	-- Timings: the side dash log, nothing else.
	local timings = Gui.addTab("Timings", true)
	local logBody = Gui.panel(timings, "Timings log", 1)
	Gui.toggle(logBody, "Log timings", "One line per answer of every feature: decide, send, result and ping", "sideLog")
	Gui.toggle(logBody, "Log skipped answers", "Also say why a feature saw its trigger and did nothing", "logSkips")

	local redrawLog = function() end
	Gui.buttons(logBody, {
		{ "Copy", function()
			if #SideLog.lines == 0 then
				Gui.notify("Nothing to copy")
			elseif setclipboard then
				setclipboard(table.concat(SideLog.lines, "\n"))
				Gui.notify("Copied " .. #SideLog.lines .. " lines")
			else
				Gui.notify("No clipboard here")
			end
		end },
		{ "Clear", function()
			table.clear(SideLog.lines)
			redrawLog()
			Gui.notify("Log cleared")
		end },
	})

	local viewRow = create("Frame", { Size = UDim2.new(1, 0, 0, 190), BackgroundTransparency = 1, LayoutOrder = Gui.nextOrder(logBody) }, logBody)
	create("UIPadding", { PaddingLeft = UDim.new(0, 12), PaddingRight = UDim.new(0, 12), PaddingBottom = UDim.new(0, 6) }, viewRow)
	local logBox = create("ScrollingFrame", {
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = COLORS.field,
		BorderSizePixel = 0,
		ScrollBarThickness = 3,
		ScrollBarImageColor3 = COLORS.line,
		CanvasSize = UDim2.new(),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
	}, viewRow)
	corner(logBox, 6)
	outline(logBox, COLORS.line, 1)
	local logText = label(logBox, {
		Position = UDim2.fromOffset(8, 6),
		Size = UDim2.new(1, -16, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		TextWrapped = true,
		TextYAlignment = Enum.TextYAlignment.Top,
		Font = Enum.Font.Code,
		TextSize = 11,
	})

	redrawLog = function()
		if #SideLog.lines == 0 then
			logText.Text = "No timings yet. Turn the log on and fight."
			logText.TextColor3 = COLORS.dim
			return
		end

		logText.Text = table.concat(SideLog.lines, "\n")
		logText.TextColor3 = COLORS.text
		task.defer(function()
			logBox.CanvasPosition = Vector2.new(0, logBox.AbsoluteCanvasSize.Y)
		end)
	end

	SideLog.onChange = redrawLog
	redrawLog()

	local compTab = Gui.addTab("Loop Dash")
	local loopV2 = Gui.panel(compTab, "Loop Dash V2", 1)
	Gui.toggle(loopV2, "Loop Dash V2", "After your uppercut, jump, dash and lock onto the nearest enemy", "loopV2")
	Gui.toggle(loopV2, "Jump assist", "A higher, surer jump", "loopV2Jump")
	Gui.slider(loopV2, "Jump height", nil, "loopV2JumpHeight", 10, 100, 1, function(value)
		return tostring(value)
	end)

	local loopTiming = Gui.panel(compTab, "Loop Dash timing", 2)
	Gui.slider(loopTiming, "Delay", "Wait after the uppercut", "loopV2Delay", 0, 10, 1, tenths)
	Gui.slider(loopTiming, "First flick delay", "Wait between the dash and the lock", "loopV2Flick", 0, 10, 1, tenths)
	Gui.slider(loopTiming, "Smoothness", "How fast the turn toward the enemy is", "loopV2Smooth", 1, 1000, 10, function(value)
		return tostring(value)
	end)

	-- Whitelist: players the features ignore.
	local whitelist = Gui.addTab("Whitelist")

	local friendBody = Gui.panel(whitelist, "Friends", 1)
	Gui.toggle(friendBody, "Friend check", "Ignore everyone on your friends list", "whitelistFriends")
	Gui.stat(friendBody, "Ignored now", function()
		local count = 0
		for _, player in ipairs(playersService:GetPlayers()) do
			if player ~= localPlayer and Whitelist.has(player) then
				count = count + 1
			end
		end

		return tostring(count)
	end)

	local listBody = Gui.panel(whitelist, "Players in server", 2)
	local emptyNote = label(listBody, {
		Size = UDim2.new(1, 0, 0, 38),
		Text = "No other players",
		TextColor3 = COLORS.dim,
		TextXAlignment = Enum.TextXAlignment.Center,
		LayoutOrder = 2,
	})

	local playerRows = {}
	local shownSignature = nil

	---Redraw every tick from the list: ticked when the player is ignored.
	local function paintRows()
		for _, refresh in ipairs(playerRows) do
			refresh()
		end
	end

	---One row per other player: the display name, the username under it, and a tick beside it.
	local function rebuildPlayers()
		for _, child in ipairs(listBody:GetChildren()) do
			if child:IsA("Frame") and child.LayoutOrder > 1 then
				child:Destroy()
			end
		end

		table.clear(playerRows)
		Gui.orders[listBody] = 1

		local players = {}
		for _, player in ipairs(playersService:GetPlayers()) do
			if player ~= localPlayer then
				table.insert(players, player)
			end
		end

		table.sort(players, function(a, b)
			return string.lower(a.DisplayName) < string.lower(b.DisplayName)
		end)

		emptyNote.Visible = #players == 0
		emptyNote.LayoutOrder = 2
		Gui.orders[listBody] = 2
		for _, player in ipairs(players) do
			local friend = Whitelist.friends[player.UserId] == true
			local refresh = Gui.check(listBody, player.DisplayName, "@" .. player.Name .. (friend and "  -  friend" or ""), function()
				return Whitelist.has(player)
			end, function()
				Gui.set("whitelist", Whitelist.listFor(player, not Whitelist.manual(player)))
			end)

			table.insert(playerRows, refresh)
		end
	end

	---Rebuild the list when someone joins, leaves or turns out to be a friend; otherwise only redraw the ticks.
	function Whitelist.redraw()
		local parts = {}
		for _, player in ipairs(playersService:GetPlayers()) do
			if player ~= localPlayer then
				table.insert(parts, player.UserId .. (Whitelist.friends[player.UserId] and "f" or ""))
			end
		end

		table.sort(parts)
		local signature = table.concat(parts, ",")
		if signature ~= shownSignature then
			shownSignature = signature
			rebuildPlayers()
		else
			paintRows()
		end
	end

	Gui.bindRefresh("whitelist", paintRows)
	Gui.bindRefresh("whitelistFriends", paintRows)
	Whitelist.redraw()

	local menu = Gui.panel(compTab, "Menu", 1)
	Gui.keybind(menu, "Menu key", nil, "keyMenu")

	Gui.select("Combat")

	-- The button that opens the menu on a touch screen.
	local opener = create("TextButton", {
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 12, 0.5, 0),
		Size = UDim2.fromOffset(40, 40),
		BackgroundColor3 = COLORS.bg,
		BackgroundTransparency = 0.1,
		BorderSizePixel = 0,
		Text = "S",
		TextColor3 = COLORS.accent,
		Font = Enum.Font.GothamBold,
		TextSize = 16,
		AutoButtonColor = false,
	}, Gui.gui)
	corner(opener, 20)
	local openerEdge = outline(opener, COLORS.accent, 1)
	openerEdge.Transparency = 1
	connect(opener.MouseEnter, function()
		ease(openerEdge, { Transparency = 0 })
	end)
	connect(opener.MouseLeave, function()
		ease(openerEdge, { Transparency = 1 })
	end)
	connect(opener.MouseButton1Click, function()
		Gui.setOpen(not Gui.window.Visible)
	end)
end

---Keep the status card and the live values up to date.
---@param now number
function Gui.tick(now)
	if not Gui.window or now - (Gui.tickAt or 0) < 0.25 then
		return
	end

	Gui.tickAt = now
	for _, item in ipairs(Gui.stats) do
		item.label.Text = item.read()
	end
end

-- Keys.

local function onInput(input, processed)
	if input.UserInputType ~= Enum.UserInputType.Keyboard then
		return
	end

	if Gui.capture then
		Gui.capture(input.KeyCode)
		return
	end

	if processed or userInputService:GetFocusedTextBox() then
		return
	end

	if input.KeyCode == Config.keys[Settings.keyMenu] then
		Gui.setOpen(not Gui.window.Visible)
	elseif input.KeyCode == Config.keys[Settings.keyAutoBlock] then
		Gui.set("autoBlock", not Settings.autoBlock)
		Gui.notify("Auto Block " .. (Settings.autoBlock and "on" or "off"))
	elseif input.KeyCode == Config.keys[Settings.keySideM1] then
		Gui.set("sideM1", not Settings.sideM1)
		Gui.notify("Side Dash M1 " .. (Settings.sideM1 and "on" or "off"))
	end
end

-- Comp: Loop Dash V2.

-- The animation that starts the dash, and the one an enemy plays while it blocks.
local COMP_UPPERCUT_ID = "10503381238"
local COMP_BLOCK_ID = "10471478869"

-- Loop Dash V2: how long it locks on, how far it looks for an enemy, how long it rests, the jump's debounce.
local LOOP_LOCK = 1.5
local LOOP_RADIUS = 50
local LOOP_REST = 1
local LOOP_JUMP_DEBOUNCE = 0.18

-- The dash press.
local COMP_DASH = { Dash = Enum.KeyCode.W, Key = Enum.KeyCode.Q, Goal = "KeyPress" }

local Comp = {
	off = true,
	animation = nil,
	added = nil,
	checker = nil,
	blocked = false,
	-- run identifies the one current loop dash; rotation is the AutoRotate value it has to give back.
	loop = { busy = false, jumpReady = true, lock = nil, run = 0, rotation = nil },
}

---Your character's parts, or nil while one is missing.
---@return Model?, Humanoid?, BasePart?
function Comp.parts()
	local character = localPlayer.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if humanoid and root and humanoid.Health > 0 then
		return character, humanoid, root
	end

	return nil
end

---Whether an animation id is playing on a humanoid.
---@param humanoid Humanoid
---@param id string
---@return boolean
function Comp.plays(humanoid, id)
	local source = humanoid:FindFirstChildOfClass("Animator") or humanoid
	local ok, tracks = pcall(source.GetPlayingAnimationTracks, source)
	if not ok then
		return false
	end

	for _, track in ipairs(tracks) do
		local animation = track.Animation
		if animation and string.find(animation.AnimationId, id, 1, true) then
			return true
		end
	end

	return false
end

---Whether any other fighter is blocking right now. Loop Dash V2 stands down while one is.
---@return boolean
function Comp.scanBlock()
	local live = workspace:FindFirstChild("Live")
	if not live then
		return false
	end

	for _, model in ipairs(live:GetChildren()) do
		if model:IsA("Model") and model ~= localPlayer.Character then
			local humanoid = model:FindFirstChildOfClass("Humanoid")
			if humanoid and humanoid.Health > 0 and Comp.plays(humanoid, COMP_BLOCK_ID) then
				return true
			end
		end
	end

	return false
end

---The nearest player or dummy in range, not whitelisted.
---@param radius number
---@return BasePart?
function Comp.nearest(radius)
	local live = workspace:FindFirstChild("Live")
	local _, _, root = Comp.parts()
	if not (live and root) then
		return nil
	end

	local best, bestDistance = nil, radius
	for _, model in ipairs(live:GetChildren()) do
		local target = model:IsA("Model") and model ~= localPlayer.Character and model:FindFirstChild("HumanoidRootPart")
		local humanoid = target and model:FindFirstChildOfClass("Humanoid")
		local isFighter = humanoid and (model.Name == "Weakest Dummy" or playersService:GetPlayerFromCharacter(model) ~= nil)
		if isFighter and humanoid.Health > 0 and not Whitelist.hasModel(model) then
			local distance = (target.Position - root.Position).Magnitude
			if distance <= bestDistance then
				best, bestDistance = target, distance
			end
		end
	end

	return best
end

---Wait, a frame at a time, while a condition holds. Returns false the moment it stops holding.
---@param seconds number
---@param holds function
---@return boolean
function Comp.wait(seconds, holds)
	local startAt = os.clock()
	while os.clock() - startAt < seconds do
		if not holds() then
			return false
		end

		runService.Heartbeat:Wait()
	end

	return holds()
end

-- The render step the lock-on runs in: just after the camera script, which in shift lock turns the character to the
-- camera every frame and would otherwise undo the turn.
local LOCK_STEP = "SilCompLoopLock"

---Whether shift lock is on: the mouse is held in the middle of the screen.
---@return boolean
local function shiftLocked()
	return userInputService.MouseBehavior == Enum.MouseBehavior.LockCenter
end

---Turn an angle into the shortest way round.
---@param angle number
---@return number
local function wrapAngle(angle)
	return math.atan2(math.sin(angle), math.cos(angle))
end

---Turn the root toward a part on the flat, easing by how smooth the setting is. In shift lock the camera is turned the
---same way, since the camera is what the character follows there. Runs until the time is up, the part is gone, or the
---dash is switched off or blocked. The returned function stops it.
---@param target BasePart
---@param seconds number
---@param alphaOf function Takes the frame time, gives how much of the turn to take.
---@param enabled function
---@return function
function Comp.lockOn(target, seconds, alphaOf, enabled)
	local _, _, root = Comp.parts()
	if not root or seconds <= 0 then
		return function() end
	end

	local startAt = os.clock()
	local bound = true

	local function stop()
		if bound then
			bound = false
			pcall(runService.UnbindFromRenderStep, runService, LOCK_STEP)
		end
	end

	pcall(runService.UnbindFromRenderStep, runService, LOCK_STEP)
	runService:BindToRenderStep(LOCK_STEP, Enum.RenderPriority.Camera.Value + 1, function(dt)
		if not (enabled() and not Comp.blocked and target.Parent and root.Parent) or os.clock() - startAt >= seconds then
			stop()
			return
		end

		local position = root.Position
		local aim = Vector3.new(target.Position.X, position.Y, target.Position.Z)
		if (aim - position).Magnitude < 0.001 then
			return
		end

		local goal = CFrame.new(position, aim)
		local alpha = alphaOf(dt)

		local camera = workspace.CurrentCamera
		if camera and shiftLocked() then
			local look = camera.CFrame.LookVector
			local turn = wrapAngle(math.atan2(-(aim.X - position.X), -(aim.Z - position.Z)) - math.atan2(-look.X, -look.Z))
			local pivot = CFrame.new(position)
			camera.CFrame = pivot * CFrame.Angles(0, turn * math.min(alpha, 1), 0) * pivot:Inverse() * camera.CFrame
		end

		if alpha >= 0.999999 then
			root.CFrame = goal
		else
			local mixed = root.CFrame:Lerp(goal, alpha)
			root.CFrame = CFrame.new(position) * CFrame.fromMatrix(Vector3.new(), mixed.RightVector, mixed.UpVector)
		end
	end)

	return stop
end

-- Loop Dash V2.

---How much of the turn one frame takes.
---@param dt number
---@return number
local function loopAlpha(dt)
	local smooth = math.clamp(Settings.loopV2Smooth, 1, 10000)
	if smooth >= 1000 then
		return 1
	end

	return math.clamp(1 - math.exp(-0.02 * smooth * dt), 0, 1)
end

---Jump as high as the setting says: a jump, and the speed on top of it.
---@param humanoid Humanoid
---@param root BasePart
function Comp.assistJump(humanoid, root)
	if not Comp.loop.jumpReady then
		return
	end

	Comp.loop.jumpReady = false
	pcall(function()
		humanoid.PlatformStand = false
		humanoid.Jump = true
		humanoid:ChangeState(Enum.HumanoidStateType.Jumping)
		local velocity = root.AssemblyLinearVelocity
		root.AssemblyLinearVelocity = Vector3.new(velocity.X, Settings.loopV2JumpHeight, velocity.Z)
	end)

	task.delay(LOOP_JUMP_DEBOUNCE, function()
		Comp.loop.jumpReady = true
	end)
end

---Give back the AutoRotate value the loop dash took.
function Comp.restoreRotation()
	local held = Comp.loop.rotation
	Comp.loop.rotation = nil
	if not held or not held.humanoid.Parent then
		return
	end

	-- While Face attacker holds rotation, it gives the value back instead.
	if Face.restore then
		Face.was = held.value
	else
		held.humanoid.AutoRotate = held.value
	end
end

---End the current loop dash now. Its thread sees a stale run number and touches nothing more.
function Comp.cancel()
	local loop = Comp.loop
	loop.run += 1
	loop.busy = false
	if loop.lock then
		loop.lock()
		loop.lock = nil
	end

	Comp.restoreRotation()
end

---The whole Loop Dash V2: after the uppercut, wait, jump, dash, then lock on to the nearest enemy.
function Comp.runLoop()
	local loop = Comp.loop
	local character = localPlayer.Character
	if Comp.off or loop.busy or not character or not Settings.loopV2 or Comp.blocked then
		return
	end

	loop.busy = true
	loop.run += 1
	local run = loop.run

	local function live()
		if run ~= loop.run or Comp.off or not Settings.loopV2 or Comp.blocked or localPlayer.Character ~= character then
			return false
		end

		local _, humanoid = Comp.parts()
		return humanoid ~= nil
	end

	local ok, err = xpcall(function()
		if not live() or not Comp.wait(Settings.loopV2Delay / 10, live) then
			return
		end

		local _, humanoid, root = Comp.parts()
		if not humanoid then
			return
		end

		local value = humanoid.AutoRotate
		if Face.restore then
			value = Face.was
		end

		loop.rotation = { humanoid = humanoid, value = value }
		humanoid.AutoRotate = false

		if Settings.loopV2Jump then
			Comp.assistJump(humanoid, root)
		else
			humanoid.Jump = true
			humanoid:ChangeState(Enum.HumanoidStateType.Jumping)
		end

		send(COMP_DASH)
		if not Comp.wait(Settings.loopV2Flick / 10, live) then
			return
		end

		local target = Comp.nearest(LOOP_RADIUS)
		if target then
			loop.lock = Comp.lockOn(target, LOOP_LOCK, loopAlpha, live)
		end

		-- The character stays unturned by the game for as long as the lock holds.
		Comp.wait(math.max(LOOP_LOCK, 1.2), live)
	end, debug.traceback)

	if not ok then
		warn("[sil comp] loop dash v2: " .. tostring(err))
	end

	-- Cancelled: cancel() has cleaned up, and the shared state may belong to a newer run.
	if run ~= loop.run then
		return
	end

	if loop.lock then
		loop.lock()
		loop.lock = nil
	end

	Comp.restoreRotation()
	task.delay(LOOP_REST, function()
		if run == loop.run then
			loop.busy = false
		end
	end)
end

---Listen to the animations of the current character.
---@param character Model
local function compHook(character)
	if Comp.animation then
		Comp.animation:Disconnect()
		Comp.animation = nil
	end

	local humanoid = character:WaitForChild("Humanoid", 10)
	if not humanoid or Comp.off or localPlayer.Character ~= character then
		return
	end

	-- A second hook may have connected while this one waited.
	if Comp.animation then
		Comp.animation:Disconnect()
	end

	Comp.animation = humanoid.AnimationPlayed:Connect(function(track)
		if localPlayer.Character ~= character then
			return
		end

		local animation = track.Animation
		local id = animation and animation.AnimationId
		if not id then
			return
		end

		if Settings.loopV2 and string.find(id, COMP_UPPERCUT_ID, 1, true) then
			task.spawn(Comp.runLoop)
		end
	end)
end

---Start the features.
function Comp.start()
	Comp.off = false

	Comp.added = localPlayer.CharacterAdded:Connect(function(character)
		Comp.cancel()
		-- Our own model can reach the fighter list before Player.Character names it.
		Enemies.remove(character)
		task.spawn(compHook, character)
	end)

	if localPlayer.Character then
		task.spawn(compHook, localPlayer.Character)
	end

	-- Whether another fighter is blocking, a few times a second.
	local elapsed = 0
	Comp.checker = runService.Heartbeat:Connect(function(dt)
		if not Settings.loopV2 then
			Comp.blocked = false
			return
		end

		elapsed += dt
		if elapsed >= 0.12 then
			elapsed = 0
			SilComp.guard("block scan", function()
				Comp.blocked = Comp.scanBlock()
			end)
		end
	end)

end

---Stop the features and give back what they held.
function Comp.reset()
	Comp.off = true

	for _, key in ipairs({ "animation", "added", "checker" }) do
		if Comp[key] then
			Comp[key]:Disconnect()
			Comp[key] = nil
		end
	end

	Comp.cancel()
	Comp.blocked = false
end

-- Lifecycle.

---Let go of everything and remove the script.
function SilComp.detach()
	if SilComp.detached then
		return
	end

	SilComp.detached = true
	for _, connection in ipairs(connections) do
		connection:Disconnect()
	end

	table.clear(connections)
	for model in pairs(Enemies.byModel) do
		SilComp.guard("detach enemy", Enemies.remove, model)
	end

	SilComp.guard("detach auto block", AutoBlock.reset)
	SilComp.guard("detach side dash", SideDash.reset)
	SilComp.guard("detach face", Face.stop)
	SilComp.guard("detach block", Block.reset)
	SilComp.guard("detach comp", Comp.reset)
	SilComp.guard("detach config", Config.save)
	Config.closed = true
	if Gui.gui then
		Gui.gui:Destroy()
	end

	if shared.SilComp == SilComp then
		shared.SilComp = nil
	end
end

local function initialize()
	Config.load()
	Gui.build()

	connect(userInputService.InputChanged, function(input)
		if Gui.dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
			Gui.dragging(input.Position)
		end
	end)
	connect(userInputService.InputEnded, function(input)
		if isPointer(input) then
			Gui.dragging = nil
		end
	end)
	connect(userInputService.InputBegan, onInput)
	-- Before the physics step too, so a dash is seen the frame it starts and not the one after.
	connect(runService.PreSimulation, function()
		SilComp.guard("side dash", SideDash.step, os.clock(), getSelf())
		if next(Moves.shoves) ~= nil or next(Moves.consec) ~= nil then
			SilComp.guard("moves", Moves.step, os.clock())
		end
	end)
	connect(runService.Heartbeat, function()
		local now = os.clock()
		SilComp.guard("side dash", SideDash.step, now, getSelf())
		SilComp.guard("auto block", function()
			AutoBlock.step(now, getSelf())
		end)
		SilComp.guard("gui", Gui.tick, now)
	end)
	connect(localPlayer.CharacterRemoving, function()
		SilComp.guard("respawn comp", Comp.cancel)
		SilComp.guard("respawn auto block", AutoBlock.reset)
		SilComp.guard("respawn side dash", SideDash.reset)
	end)

	Whitelist.start()
	Enemies.start()
	Comp.start()
	shared.SilComp = SilComp
	Gui.notify("Sil comp " .. VERSION .. " loaded")
end

local ok, message = xpcall(initialize, debug.traceback)
if not ok then
	warn("Sil comp failed to start.")
	warn(message)
	SilComp.detach()
end
