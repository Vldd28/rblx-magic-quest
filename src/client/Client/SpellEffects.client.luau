-- SpellEffects: draws spell visuals on this client, for every player's casts.
-- The server fires Remotes.SpellEffect(spellId, ...) and the function with that id below plays it.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Players = game:GetService("Players")

local Magic = ReplicatedStorage:WaitForChild("Magic")
local Remotes = Magic:WaitForChild("Remotes")
local SpellBook = require(Magic:WaitForChild("SpellBook"))
local localPlayer = Players.LocalPlayer

local TAU = math.pi * 2

-- Character parts can be non-archivable, which makes Clone() return nil.
local function cloneAnyway(instance: Instance): Instance
	local wasArchivable = instance.Archivable
	instance.Archivable = true
	local copy = instance:Clone()
	instance.Archivable = wasArchivable
	return copy
end

----------------------------------------------------------------- Body pieces
-- Every visible part of the character (body, accessories, held wand), outermost first.
local function collectPieces(character: Model, rootCFrame: CFrame)
	local pieces = {}
	for _, descendant in character:GetDescendants() do
		if descendant:IsA("BasePart") and descendant.Name ~= "HumanoidRootPart" and descendant.Transparency < 1 then
			local decals = {}
			for _, child in descendant:GetChildren() do
				if child:IsA("Decal") then
					decals[child] = child.Transparency
				end
			end
			table.insert(pieces, {
				part = descendant,
				transparency = descendant.Transparency,
				decals = decals,
				offset = rootCFrame:ToObjectSpace(descendant.CFrame),
			})
		end
	end
	table.sort(pieces, function(a, b)
		return a.offset.Position.Magnitude > b.offset.Position.Magnitude
	end)
	return pieces
end

-- Hides or restores the real part (local to this client only).
local function setHidden(piece, hidden: boolean)
	piece.part.Transparency = if hidden then 1 else piece.transparency
	for decal, transparency in piece.decals do
		decal.Transparency = if hidden then 1 else transparency
	end
end

-- The flying copies live in this model. A Humanoid with the same rig type plus copies of the
-- character's Shirt, Pants and BodyColors makes Roblox paint the clothing onto the copied parts.
local function makeGhost(character: Model): Model
	local ghost = Instance.new("Model")
	ghost.Name = "SpellGhost"
	local original = character:FindFirstChildOfClass("Humanoid")
	local humanoid = Instance.new("Humanoid")
	humanoid.RigType = if original then original.RigType else Enum.HumanoidRigType.R15
	humanoid.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
	humanoid.HealthDisplayType = Enum.HumanoidHealthDisplayType.AlwaysOff
	humanoid.EvaluateStateMachine = false
	humanoid.RequiresNeck = false
	humanoid.BreakJointsOnDeath = false
	humanoid.Parent = ghost
	for _, child in character:GetChildren() do
		if child:IsA("Clothing") or child:IsA("ShirtGraphic") or child:IsA("BodyColors") then
			cloneAnyway(child).Parent = ghost
		end
	end
	return ghost
end

local function makeShard(piece, ghost: Model)
	local shard = cloneAnyway(piece.part) :: BasePart
	for _, child in shard:GetChildren() do
		if not (child:IsA("DataModelMesh") or child:IsA("Decal") or child:IsA("SurfaceAppearance")) then
			child:Destroy()
		end
	end
	shard.Anchored = true
	shard.CanCollide = false
	shard.CanQuery = false
	shard.CanTouch = false
	shard.CastShadow = false
	piece.shard = shard
	piece.size = shard.Size
	piece.mesh = shard:FindFirstChildWhichIsA("SpecialMesh")
	piece.meshScale = piece.mesh and piece.mesh.Scale
	-- Copied before the real part is hidden, so these are the original values.
	piece.shardDecals = {}
	for _, child in shard:GetChildren() do
		if child:IsA("Decal") then
			piece.shardDecals[child] = child.Transparency
		end
	end
	shard.Parent = ghost
end

-- Shards stay in the ghost model the whole time (so clothing stays applied); they are only hidden.
local function setShardVisible(piece, visible: boolean)
	piece.shard.Transparency = if visible then piece.transparency else 1
	for decal, transparency in piece.shardDecals do
		decal.Transparency = if visible then transparency else 1
	end
end

-- s = 0: the piece sits in its place on the body. s = 1: it's shrunk to nothing at the body's centre.
-- In between it spirals around that centre, tumbling and shrinking.
local function poseShard(piece, rootCFrame: CFrame, center: Vector3, s: number)
	local home = rootCFrame * piece.offset
	local swirl = CFrame.Angles(0, s * TAU * 1.25, 0)
	local position = center + swirl:VectorToWorldSpace((home.Position - center) * (1 - s))
	piece.shard.CFrame = CFrame.new(position) * home.Rotation * CFrame.Angles(s * 5, s * 7, s * 3)
	local scale = math.max(1 - 0.95 * s, 0.05)
	piece.shard.Size = piece.size * scale
	if piece.mesh then
		piece.mesh.Scale = piece.meshScale * scale
	end
end

----------------------------------------------------------------- Effects, by spell id
local Effects = {}

-- Appa: the body comes apart piece by piece, spiralling into its own centre, then is rebuilt the same way at the target.
function Effects.appa(character: Model, startCFrame: CFrame, endCFrame: CFrame, deconstructTime: number, reconstructTime: number)
	if typeof(character) ~= "Instance" or not character:IsA("Model") then
		return
	end
	local pieces = collectPieces(character, startCFrame)
	if #pieces == 0 then
		return
	end
	local ghost = makeGhost(character)
	for _, piece in pieces do
		makeShard(piece, ghost)
		poseShard(piece, startCFrame, startCFrame.Position, 0)
		setShardVisible(piece, false)
	end
	-- Parent once, up front, so clothing is applied before the first piece flies.
	ghost.Parent = workspace

	local OPEN, CLOSE = 0.2, 0.15 -- pause before the first piece leaves / after the last piece lands
	local inFlight = math.min(0.45, deconstructTime * 0.4)
	local outFlight = math.min(0.45, reconstructTime * 0.4)
	local inSpread = math.max(deconstructTime - OPEN - CLOSE - inFlight, 0)
	local outSpread = math.max(reconstructTime - OPEN - CLOSE - outFlight, 0)
	local count = #pieces
	for i, piece in pieces do
		local order = (i - 1) / math.max(count - 1, 1)
		piece.inAt = OPEN + inSpread * order -- outermost pieces go first
		piece.outAt = deconstructTime + OPEN * 0.75 + outSpread * (1 - order) -- and come back last
		piece.state = "home"
	end

	local total = deconstructTime + reconstructTime
	local began = os.clock()
	local connection
	connection = RunService.RenderStepped:Connect(function()
		local t = os.clock() - began
		if t >= total or not character.Parent then
			connection:Disconnect()
			for _, piece in pieces do
				setHidden(piece, false)
			end
			ghost:Destroy()
			return
		end

		for _, piece in pieces do
			if piece.state == "home" and t >= piece.inAt then
				piece.state = "in"
				setHidden(piece, true)
				setShardVisible(piece, true)
			end
			if piece.state == "in" then
				local s = math.clamp((t - piece.inAt) / inFlight, 0, 1)
				poseShard(piece, startCFrame, startCFrame.Position, s * s) -- speeds up as it spirals in
				if s >= 1 then
					piece.state = "gone"
					setShardVisible(piece, false)
				end
			elseif piece.state == "gone" and t >= piece.outAt then
				piece.state = "out"
				setShardVisible(piece, true)
			end
			if piece.state == "out" then
				local s = math.clamp((t - piece.outAt) / outFlight, 0, 1)
				poseShard(piece, endCFrame, endCFrame.Position, (1 - s) * (1 - s)) -- slows down as it lands
				if s >= 1 then
					piece.state = "done"
					setShardVisible(piece, false)
					setHidden(piece, false)
				end
			end
		end
	end)
end

local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local DUST_COLOR = Color3.fromRGB(170, 60, 255)

local function plainPart(): Part
	local part = Instance.new("Part")
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	return part
end

-- Jagged lightning from the wand to where it struck: _/\_/\ zigzags with a few short forks.
-- It shoots out almost instantly, flickers into new shapes a couple of times, then fades.
local LIGHTNING_CORE = Color3.fromRGB(235, 200, 255)
local LIGHTNING_GLOW = Color3.fromRGB(150, 40, 255)

-- Points along from -> to, each knocked sideways a random amount, alternating sides for sharp zigs.
local function zigzagPoints(from: Vector3, to: Vector3, segmentLength: number, amplitude: number): { Vector3 }
	local direction = to - from
	local length = direction.Magnitude
	local count = math.clamp(math.floor(length / segmentLength), 3, 40)
	-- Two directions at right angles to the bolt, to push points sideways.
	local side = direction:Cross(Vector3.yAxis)
	if side.Magnitude < 0.01 then
		side = direction:Cross(Vector3.xAxis)
	end
	side = side.Unit
	local up = side:Cross(direction).Unit
	local points = { from }
	local flip = 1
	for i = 1, count - 1 do
		flip = -flip
		local along = from + direction * (i / count)
		local push = amplitude * (0.5 + math.random() * 0.5)
		local offset = side * flip * push + up * (math.random() - 0.5) * amplitude
		table.insert(points, along + offset)
	end
	table.insert(points, to)
	return points
end

local function boltSegment(parent: Instance, thickness: number, color: Color3, transparency: number): Part
	local part = plainPart()
	part.Material = Enum.Material.Neon
	part.Color = color
	part.Transparency = transparency
	part.Size = Vector3.new(thickness, thickness, 0.1)
	part.Parent = parent
	return part
end

local function placeSegment(part: Part, p1: Vector3, p2: Vector3)
	local length = (p2 - p1).Magnitude
	part.Size = Vector3.new(part.Size.X, part.Size.Y, length + part.Size.X * 0.5)
	part.CFrame = CFrame.lookAt((p1 + p2) / 2, p2)
end

-- Builds one complete bolt shape: a main zigzag (bright core + wide glow) and some forks.
local function buildBoltShape(model: Model, from: Vector3, to: Vector3)
	model:ClearAllChildren()
	local length = (to - from).Magnitude
	local amplitude = math.clamp(length * 0.06, 0.4, 1.6)
	local main = zigzagPoints(from, to, 2.5, amplitude)
	for i = 1, #main - 1 do
		placeSegment(boltSegment(model, 0.12, LIGHTNING_CORE, 0), main[i], main[i + 1])
		placeSegment(boltSegment(model, 0.45, LIGHTNING_GLOW, 0.55), main[i], main[i + 1])
	end
	-- Forks: short jagged branches leaving from random points on the main bolt.
	for _ = 1, math.clamp(math.floor(length / 12), 1, 4) do
		local start = main[math.random(2, math.max(2, #main - 1))]
		local forward = (to - from).Unit
		local wander = Vector3.new(math.random() - 0.5, math.random() - 0.5, math.random() - 0.5) * 1.6
		local forkEnd = start + (forward + wander).Unit * (2 + math.random() * 3)
		local fork = zigzagPoints(start, forkEnd, 1, 0.4)
		for i = 1, #fork - 1 do
			placeSegment(boltSegment(model, 0.07, LIGHTNING_CORE, 0.1), fork[i], fork[i + 1])
			placeSegment(boltSegment(model, 0.25, LIGHTNING_GLOW, 0.7), fork[i], fork[i + 1])
		end
	end
	-- Lights up the surroundings at the impact point.
	local glow = plainPart()
	glow.Transparency = 1
	glow.Size = Vector3.one * 0.1
	glow.Position = to
	local light = Instance.new("PointLight")
	light.Color = LIGHTNING_GLOW
	light.Range = 12
	light.Brightness = 4
	light.Parent = glow
	glow.Parent = model
end

local function drawLightning(from: Vector3, to: Vector3)
	if (to - from).Magnitude < 0.1 then
		return
	end
	local model = Instance.new("Model")
	model.Name = "Lightning"
	model.Parent = workspace

	local FLICKERS = { 0, 0.05, 0.1 } -- seconds: when the bolt jumps into a new shape
	local FADE_START, FADE_END = 0.14, 0.26
	local nextFlicker = 1
	local began = os.clock()
	local connection
	connection = RunService.RenderStepped:Connect(function()
		local t = os.clock() - began
		if nextFlicker <= #FLICKERS and t >= FLICKERS[nextFlicker] then
			buildBoltShape(model, from, to)
			nextFlicker += 1
		end
		if t >= FADE_START then
			local fade = math.clamp((t - FADE_START) / (FADE_END - FADE_START), 0, 1)
			for _, part in model:GetChildren() do
				if part:IsA("BasePart") and part.Transparency < 1 then
					local base = if part.Color == LIGHTNING_CORE then 0 else 0.6
					part.Transparency = base + (1 - base) * fade
				end
			end
		end
		if t >= FADE_END then
			connection:Disconnect()
			model:Destroy()
		end
	end)
end

-- The victim's body turns glowing purple, then crumbles from head to toe into drifting dust.
local function crumbleToDust(victim: Model, duration: number)
	local pieces = collectPieces(victim, victim:GetPivot())
	if #pieces == 0 then
		return
	end
	local remains = Instance.new("Model")
	remains.Name = "Dust"

	local top, bottom = -math.huge, math.huge
	for _, piece in pieces do
		makeShard(piece, remains)
		local shard = piece.shard
		-- Plain glowing purple: no face, textures or clothing.
		for _, child in shard:GetChildren() do
			if child:IsA("Decal") or child:IsA("SurfaceAppearance") then
				child:Destroy()
			end
		end
		if shard:IsA("MeshPart") then
			pcall(function()
				shard.TextureID = ""
			end)
		end
		if piece.mesh then
			piece.mesh.TextureId = ""
		end
		shard.Material = Enum.Material.Neon
		shard.Color = DUST_COLOR
		shard.Transparency = 0
		shard.CFrame = piece.part.CFrame

		local dust = Instance.new("ParticleEmitter")
		dust.Color = ColorSequence.new(DUST_COLOR, Color3.fromRGB(60, 10, 100))
		dust.LightEmission = 0.6
		dust.Size = NumberSequence.new(0.3, 0)
		dust.Transparency = NumberSequence.new(0.1, 1)
		dust.Lifetime = NumberRange.new(0.8, 1.4)
		dust.Speed = NumberRange.new(0.5, 2)
		dust.SpreadAngle = Vector2.new(180, 180)
		dust.Acceleration = Vector3.new(0, 1.5, 0)
		dust.Drag = 1.5
		dust.Rate = 0
		dust.Parent = shard
		piece.dust = dust

		piece.startCFrame = shard.CFrame
		top = math.max(top, shard.Position.Y)
		bottom = math.min(bottom, shard.Position.Y)
		setHidden(piece, true)
	end
	remains.Parent = workspace

	-- Each piece crumbles over half the duration; the start times sweep from head to feet.
	local crumbleTime = duration * 0.5
	local height = math.max(top - bottom, 0.1)
	for _, piece in pieces do
		piece.crumbleAt = 0.15 + (top - piece.startCFrame.Position.Y) / height * (duration - crumbleTime - 0.15)
	end

	local began = os.clock()
	local connection
	connection = RunService.RenderStepped:Connect(function()
		local t = os.clock() - began
		local finished = true
		for _, piece in pieces do
			local s = math.clamp((t - piece.crumbleAt) / crumbleTime, 0, 1)
			if s < 1 then
				finished = false
			end
			if s > 0 then
				piece.dust.Rate = if s < 1 then 80 else 0
				piece.shard.Transparency = s
				piece.shard.Size = piece.size * (1 - 0.6 * s)
				if piece.mesh then
					piece.mesh.Scale = piece.meshScale * (1 - 0.6 * s)
				end
				piece.shard.CFrame = piece.startCFrame + Vector3.new(0, 1.2 * s, 0)
			end
		end
		if finished or t > duration + 1 then
			connection:Disconnect()
			-- Let the last specks of dust float away before removing everything.
			Debris:AddItem(remains, 1.5)
		end
	end)
end

-- Deletrius: jagged lightning from the wand; whoever it hit crumbles to purple dust.
function Effects.deletrius(from: Vector3, to: Vector3, victim: Model?, dustTime: number)
	drawLightning(from, to)
	if typeof(victim) == "Instance" and victim:IsA("Model") then
		crumbleToDust(victim, dustTime)
	end
end

----------------------------------------------------------------- Small shared effects

-- Chunks (ice shards, rubble, rope bits) flying out from a point, tumbling, shrinking and fading.
local function burstChunks(position: Vector3, count: number, size: number, color: Color3, material: Enum.Material, speed: number, lifetime: number)
	for _ = 1, count do
		local chunk = plainPart()
		chunk.Size = Vector3.one * size * (0.6 + math.random() * 0.8)
		chunk.Material = material
		chunk.Color = color
		chunk.CFrame = CFrame.new(position) * CFrame.Angles(math.random() * TAU, math.random() * TAU, math.random() * TAU)
		chunk.Parent = workspace
		local direction = Vector3.new(math.random() - 0.5, math.random() * 0.8 + 0.2, math.random() - 0.5).Unit
		local goal = chunk.CFrame * CFrame.Angles(math.random() * 4, math.random() * 4, 0) + direction * speed * lifetime
		TweenService:Create(chunk, TweenInfo.new(lifetime, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			CFrame = goal,
			Size = chunk.Size * 0.3,
			Transparency = 1,
		}):Play()
		Debris:AddItem(chunk, lifetime + 0.1)
	end
end

-- A glowing sphere that grows quickly and fades.
local function flare(position: Vector3, color: Color3, size: number, duration: number)
	local ball = plainPart()
	ball.Shape = Enum.PartType.Ball
	ball.Material = Enum.Material.Neon
	ball.Color = color
	ball.Size = Vector3.one * 0.5
	ball.Position = position
	ball.Parent = workspace
	TweenService:Create(ball, TweenInfo.new(duration, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = Vector3.one * size,
		Transparency = 1,
	}):Play()
	Debris:AddItem(ball, duration + 0.1)
end

-- Shakes this player's camera if they're near `origin`; stronger when closer.
local function shakeCamera(origin: Vector3, strength: number, duration: number)
	local character = localPlayer.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not root then
		return
	end
	local amount = strength * math.clamp(1 - (root.Position - origin).Magnitude / 60, 0, 1)
	if amount <= 0 then
		return
	end
	local name = "SpellShake" .. tostring(os.clock())
	local began = os.clock()
	RunService:BindToRenderStep(name, Enum.RenderPriority.Camera.Value + 1, function()
		local t = os.clock() - began
		if t > duration then
			RunService:UnbindFromRenderStep(name)
			return
		end
		local k = amount * (1 - t / duration) * 0.05
		local camera = workspace.CurrentCamera
		camera.CFrame *= CFrame.Angles((math.random() - 0.5) * k, (math.random() - 0.5) * k, 0)
	end)
end

-- Turns off every emitter and light under `root` so they fade out naturally.
local function stopEmitting(root: Instance)
	for _, d in root:GetDescendants() do
		if d:IsA("ParticleEmitter") or d:IsA("Fire") or d:IsA("Trail") or d:IsA("Light") then
			d.Enabled = false
		end
	end
end

local function explosion(position: Vector3, radius: number)
	flare(position, Color3.fromRGB(255, 230, 170), radius * 1.1, 0.3)
	flare(position, Color3.fromRGB(255, 130, 30), radius * 0.8, 0.5)

	-- Shockwave ring along the ground.
	local ring = plainPart()
	ring.Shape = Enum.PartType.Cylinder
	ring.Material = Enum.Material.Neon
	ring.Color = Color3.fromRGB(255, 190, 110)
	ring.Transparency = 0.3
	ring.Size = Vector3.new(0.2, 1, 1)
	ring.CFrame = CFrame.new(position) * CFrame.Angles(0, 0, math.pi / 2)
	ring.Parent = workspace
	TweenService:Create(ring, TweenInfo.new(0.4, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = Vector3.new(0.2, radius * 2.6, radius * 2.6),
		Transparency = 1,
	}):Play()
	Debris:AddItem(ring, 0.5)

	local holder = plainPart()
	holder.Transparency = 1
	holder.Size = Vector3.one
	holder.Position = position
	holder.Parent = workspace

	local smoke = Instance.new("ParticleEmitter")
	smoke.Color = ColorSequence.new(Color3.fromRGB(90, 85, 80), Color3.fromRGB(150, 145, 140))
	smoke.Size = NumberSequence.new(2.5, 7)
	smoke.Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.2), NumberSequenceKeypoint.new(1, 1) })
	smoke.Lifetime = NumberRange.new(1.5, 2.5)
	smoke.Speed = NumberRange.new(4, 12)
	smoke.SpreadAngle = Vector2.new(180, 180)
	smoke.Drag = 2
	smoke.Acceleration = Vector3.new(0, 4, 0)
	smoke.Rotation = NumberRange.new(0, 360)
	smoke.RotSpeed = NumberRange.new(-60, 60)
	smoke.Rate = 0
	smoke.Parent = holder
	smoke:Emit(30)

	local sparks = Instance.new("ParticleEmitter")
	sparks.Color = ColorSequence.new(Color3.fromRGB(255, 220, 120), Color3.fromRGB(255, 100, 20))
	sparks.LightEmission = 1
	sparks.Size = NumberSequence.new(0.3, 0)
	sparks.Lifetime = NumberRange.new(0.5, 1)
	sparks.Speed = NumberRange.new(25, 45)
	sparks.SpreadAngle = Vector2.new(180, 180)
	sparks.Acceleration = Vector3.new(0, -40, 0)
	sparks.Drag = 1
	sparks.Rate = 0
	sparks.Parent = holder
	sparks:Emit(50)

	local light = Instance.new("PointLight")
	light.Color = Color3.fromRGB(255, 160, 70)
	light.Range = radius * 3
	light.Brightness = 6
	light.Parent = holder
	TweenService:Create(light, TweenInfo.new(0.6), { Brightness = 0 }):Play()

	burstChunks(position, 10, 0.6, Color3.fromRGB(95, 90, 85), Enum.Material.Slate, 25, 0.8)
	Debris:AddItem(holder, 3)
	shakeCamera(position, 1, 0.5)
end

----------------------------------------------------------------- Projectiles
-- Each projectile spell has a style: build() makes the flying object (pointing along -Z),
-- finish(part, position, impacted) plays the hit (or fizzle) effect. `spin` twirls it in flight.
local Styles = {}

Styles.incendio = {
	build = function(): BasePart
		local part = plainPart()
		part.Shape = Enum.PartType.Ball
		part.Size = Vector3.one * 0.7
		part.Material = Enum.Material.Neon
		part.Color = Color3.fromRGB(255, 150, 40)
		local flames = Instance.new("Fire")
		flames.Size = 3
		flames.Heat = 0 -- flames trail behind instead of rising
		flames.Color = Color3.fromRGB(255, 110, 20)
		flames.SecondaryColor = Color3.fromRGB(255, 220, 90)
		flames.Parent = part
		local light = Instance.new("PointLight")
		light.Color = Color3.fromRGB(255, 140, 50)
		light.Range = 14
		light.Brightness = 3
		light.Parent = part
		return part
	end,
	finish = function(part: BasePart, position: Vector3, impacted: boolean)
		part.Transparency = 1
		local flames = part:FindFirstChildOfClass("Fire")
		local light = part:FindFirstChildOfClass("PointLight")
		if light then
			light.Enabled = false
		end
		if impacted and flames then
			-- A quick, big flare of flame, then the flames die down.
			flames.Size = 10
			flames.Heat = 15
			task.delay(0.25, function()
				flames.Enabled = false
			end)
		elseif flames then
			flames.Enabled = false
		end
	end,
}

Styles.glacius = {
	build = function(): BasePart
		local shard = plainPart()
		shard.Size = Vector3.new(0.3, 0.3, 1.4)
		shard.Material = Enum.Material.Glass
		shard.Color = Color3.fromRGB(190, 235, 255)
		shard.Transparency = 0.15
		local frost = Instance.new("ParticleEmitter")
		frost.Color = ColorSequence.new(Color3.fromRGB(220, 245, 255))
		frost.LightEmission = 1
		frost.Size = NumberSequence.new(0.18, 0)
		frost.Lifetime = NumberRange.new(0.3, 0.5)
		frost.Speed = NumberRange.new(0, 1)
		frost.SpreadAngle = Vector2.new(180, 180)
		frost.Rate = 80
		frost.Parent = shard
		local light = Instance.new("PointLight")
		light.Color = Color3.fromRGB(150, 220, 255)
		light.Range = 10
		light.Brightness = 2
		light.Parent = shard
		return shard
	end,
	spin = 12,
	finish = function(part: BasePart, position: Vector3, impacted: boolean)
		part.Transparency = 1
		stopEmitting(part)
		if impacted then
			burstChunks(position, 8, 0.35, Color3.fromRGB(190, 235, 255), Enum.Material.Ice, 12, 0.5)
		end
	end,
}

Styles.incarcerous = {
	build = function(): BasePart
		local rope = plainPart()
		rope.Size = Vector3.new(0.18, 0.18, 1.8)
		rope.Material = Enum.Material.Fabric
		rope.Color = Color3.fromRGB(125, 90, 55)
		local a0 = Instance.new("Attachment")
		a0.Position = Vector3.new(0.15, 0, 0.8)
		a0.Parent = rope
		local a1 = Instance.new("Attachment")
		a1.Position = Vector3.new(-0.15, 0, 0.8)
		a1.Parent = rope
		local trail = Instance.new("Trail")
		trail.Attachment0 = a0
		trail.Attachment1 = a1
		trail.Color = ColorSequence.new(Color3.fromRGB(150, 110, 70))
		trail.Transparency = NumberSequence.new(0.3, 1)
		trail.Lifetime = 0.2
		trail.Parent = rope
		return rope
	end,
	spin = 20,
	finish = function(part: BasePart, position: Vector3, impacted: boolean)
		part.Transparency = 1
		stopEmitting(part)
		if impacted then
			burstChunks(position, 6, 0.25, Color3.fromRGB(125, 90, 55), Enum.Material.Fabric, 8, 0.4)
		end
	end,
}

Styles.bombarda = {
	build = function(): BasePart
		local orb = plainPart()
		orb.Shape = Enum.PartType.Ball
		orb.Size = Vector3.one * 0.6
		orb.Material = Enum.Material.Neon
		orb.Color = Color3.fromRGB(255, 220, 150)
		local sparks = Instance.new("ParticleEmitter")
		sparks.Color = ColorSequence.new(Color3.fromRGB(255, 200, 100), Color3.fromRGB(255, 90, 20))
		sparks.LightEmission = 1
		sparks.Size = NumberSequence.new(0.2, 0)
		sparks.Lifetime = NumberRange.new(0.2, 0.4)
		sparks.Speed = NumberRange.new(1, 4)
		sparks.SpreadAngle = Vector2.new(180, 180)
		sparks.Rate = 120
		sparks.Parent = orb
		local light = Instance.new("PointLight")
		light.Color = Color3.fromRGB(255, 170, 80)
		light.Range = 12
		light.Brightness = 3
		light.Parent = orb
		return orb
	end,
	finish = function(part: BasePart, position: Vector3, impacted: boolean)
		part.Transparency = 1
		stopEmitting(part)
		explosion(position, SpellBook.Spells.bombarda.BlastRadius)
	end,
}

local projectiles = {} -- [id] = { part, style, connection }

local function finishProjectile(id: number, position: Vector3?, impacted: boolean)
	local projectile = projectiles[id]
	if not projectile then
		return
	end
	projectiles[id] = nil
	projectile.connection:Disconnect()
	local at = position or projectile.part.Position
	projectile.part.CFrame = CFrame.new(at) * projectile.part.CFrame.Rotation
	projectile.style.finish(projectile.part, at, impacted)
	Debris:AddItem(projectile.part, 2.5) -- lets trailing flames and sparks die down first
end

local function launchProjectile(spellId: string, id: number, origin: Vector3, velocity: Vector3)
	local style = Styles[spellId]
	if not style or typeof(origin) ~= "Vector3" or typeof(velocity) ~= "Vector3" or velocity.Magnitude < 0.01 then
		return
	end
	local direction = velocity.Unit
	local part = style.build()
	part.CFrame = CFrame.lookAt(origin, origin + direction)
	part.Parent = workspace
	local began = os.clock()
	local connection = RunService.RenderStepped:Connect(function()
		local t = os.clock() - began
		local position = origin + velocity * t
		local cf = CFrame.lookAt(position, position + direction)
		if style.spin then
			cf *= CFrame.Angles(0, 0, t * style.spin)
		end
		part.CFrame = cf
		if t > 5 then
			finishProjectile(id, nil, false) -- safety net if the server message never arrives
		end
	end)
	projectiles[id] = { part = part, style = style, connection = connection }
end

-- Incendio, Glacius, Incarcerous and Bombarda all arrive as ("launch" | "impact" | "fizzle", id, ...).
for spellId in Styles do
	Effects[spellId] = function(action: string, id: number, ...)
		if action == "launch" then
			launchProjectile(spellId, id, ...)
		elseif action == "impact" then
			finishProjectile(id, (...), true)
		elseif action == "fizzle" then
			finishProjectile(id, (...), false)
		end
	end
end

-- Glacius also tells everyone when someone's ice block breaks.
local glaciusProjectile = Effects.glacius
Effects.glacius = function(action: string, ...)
	if action == "shatter" then
		local position, size = ...
		if typeof(position) == "Vector3" and typeof(size) == "Vector3" then
			burstChunks(position, 14, math.max(size.X, size.Z) * 0.25, Color3.fromRGB(190, 235, 255), Enum.Material.Ice, 10, 0.6)
		end
	else
		glaciusProjectile(action, ...)
	end
end

----------------------------------------------------------------- Aguamenti
-- A jet of water from the wand to where it hit, with spray along it and a splash at the end.
function Effects.aguamenti(caster: Model, origin: Vector3, endPoint: Vector3, duration: number)
	if typeof(origin) ~= "Vector3" or typeof(endPoint) ~= "Vector3" then
		return
	end
	local distance = (endPoint - origin).Magnitude
	if distance < 0.5 then
		return
	end
	local terrain = workspace.Terrain
	local a0 = Instance.new("Attachment")
	a0.Parent = terrain
	a0.WorldPosition = origin
	local a1 = Instance.new("Attachment")
	a1.Parent = terrain
	a1.WorldPosition = endPoint

	local function waterBeam(width0: number, width1: number, color: Color3, transparency: number): Beam
		local beam = Instance.new("Beam")
		beam.Attachment0 = a0
		beam.Attachment1 = a1
		beam.Width0 = width0
		beam.Width1 = width1
		beam.Color = ColorSequence.new(color)
		beam.Transparency = NumberSequence.new(transparency, transparency + 0.2)
		beam.LightEmission = 0.3
		beam.FaceCamera = true
		beam.Segments = 20
		beam.Parent = a0
		return beam
	end
	local core = waterBeam(0.3, 0.9, Color3.fromRGB(110, 180, 255), 0.15)
	local foam = waterBeam(0.6, 1.6, Color3.fromRGB(220, 240, 255), 0.65)

	local holder = plainPart()
	holder.Transparency = 1
	holder.Size = Vector3.one * 0.2
	holder.CFrame = CFrame.lookAt(origin, endPoint) -- the Front face (-Z) points along the jet
	holder.Parent = workspace

	local spray = Instance.new("ParticleEmitter")
	spray.EmissionDirection = Enum.NormalId.Front
	spray.Color = ColorSequence.new(Color3.fromRGB(170, 215, 255))
	spray.Size = NumberSequence.new(0.25, 0.1)
	spray.Transparency = NumberSequence.new(0.2, 0.8)
	spray.Lifetime = NumberRange.new(0.3, 0.35)
	spray.Speed = NumberRange.new(distance / 0.35)
	spray.SpreadAngle = Vector2.new(3, 3)
	spray.Rate = 150
	spray.Parent = holder

	local splashHolder = plainPart()
	splashHolder.Transparency = 1
	splashHolder.Size = Vector3.one * 0.5
	splashHolder.CFrame = CFrame.lookAt(endPoint, origin)
	splashHolder.Parent = workspace
	local splash = Instance.new("ParticleEmitter")
	splash.EmissionDirection = Enum.NormalId.Front
	splash.Color = ColorSequence.new(Color3.fromRGB(190, 225, 255))
	splash.Size = NumberSequence.new(0.35, 0)
	splash.Lifetime = NumberRange.new(0.4, 0.7)
	splash.Speed = NumberRange.new(8, 16)
	splash.SpreadAngle = Vector2.new(60, 60)
	splash.Acceleration = Vector3.new(0, -50, 0)
	splash.Rate = 160
	splash.Parent = splashHolder

	task.delay(duration, function()
		spray.Enabled = false
		splash.Enabled = false
		for _, beam in { core, foam } do
			TweenService:Create(beam, TweenInfo.new(0.15), { Width0 = 0, Width1 = 0 }):Play()
		end
		task.delay(1, function()
			a0:Destroy()
			a1:Destroy()
			holder:Destroy()
			splashHolder:Destroy()
		end)
	end)
end

----------------------------------------------------------------- Knockback (sent only to the player being pushed)
function Effects.knockback(velocity: Vector3)
	if typeof(velocity) ~= "Vector3" or velocity.Magnitude > 300 then
		return
	end
	local character = localPlayer.Character
	local root = character and character:FindFirstChild("HumanoidRootPart") :: BasePart?
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	if not root or not humanoid or root.Anchored then
		return
	end
	humanoid:ChangeState(Enum.HumanoidStateType.Freefall) -- so walking doesn't cancel the push
	root.AssemblyLinearVelocity = velocity
end

-- Bombarda also explodes on someone who loses a beam struggle to it.
local bombardaProjectile = Effects.bombarda
Effects.bombarda = function(action: string, ...)
	if action == "blast" then
		local position = ...
		if typeof(position) == "Vector3" then
			explosion(position, SpellBook.Spells.bombarda.BlastRadius)
		end
	else
		bombardaProjectile(action, ...)
	end
end

----------------------------------------------------------------- Combat feedback

local combatGui = Instance.new("ScreenGui")
combatGui.Name = "CombatFeedback"
combatGui.ResetOnSpawn = false
combatGui.IgnoreGuiInset = true
combatGui.DisplayOrder = 5
combatGui.Parent = localPlayer:WaitForChild("PlayerGui")

-- Red edge flash when you get hurt.
local hurtFlash = Instance.new("Frame")
hurtFlash.Size = UDim2.fromScale(1, 1)
hurtFlash.BackgroundColor3 = Color3.fromRGB(200, 0, 0)
hurtFlash.BackgroundTransparency = 1
hurtFlash.BorderSizePixel = 0
hurtFlash.Parent = combatGui

local CRIT_COLOR = Color3.fromRGB(255, 210, 60)

-- Floating damage number (style: "hit", "burn" or "bound"). isVictim = it's you getting hit.
function Effects.damage(position: Vector3, amount: number, crit: boolean, style: string, isVictim: boolean)
	if typeof(position) ~= "Vector3" then
		return
	end
	local anchor = Instance.new("Attachment")
	anchor.Parent = workspace.Terrain
	anchor.WorldPosition = position + Vector3.new((math.random() - 0.5) * 1.5, 0, (math.random() - 0.5) * 1.5)
	local billboard = Instance.new("BillboardGui")
	billboard.Adornee = anchor
	billboard.Size = UDim2.fromOffset(220, 70)
	billboard.AlwaysOnTop = true
	billboard.LightInfluence = 0
	billboard.MaxDistance = 250
	billboard.Parent = anchor

	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromScale(1, 1)
	label.Font = Enum.Font.GothamBlack
	label.TextStrokeTransparency = 0.2
	label.TextScaled = false
	if style == "bound" then
		label.Text = if crit then "CRITICAL  BOUND!" else "BOUND!"
		label.TextSize = if crit then 30 else 24
		label.TextColor3 = if crit then CRIT_COLOR else Color3.fromRGB(220, 180, 130)
	else
		label.Text = if crit then "CRITICAL  " .. amount .. "!" else tostring(amount)
		label.TextSize = if crit then 34 elseif style == "burn" then 18 else 24
		label.TextColor3 = if crit then CRIT_COLOR
			elseif style == "burn" then Color3.fromRGB(255, 150, 50)
			elseif isVictim then Color3.fromRGB(255, 90, 90)
			else Color3.new(1, 1, 1)
	end
	label.Parent = billboard

	-- Criticals pop in big and settle; everything floats up and fades.
	local scale = Instance.new("UIScale")
	scale.Scale = if crit then 1.8 else 1
	scale.Parent = label
	TweenService:Create(scale, TweenInfo.new(0.2, Enum.EasingStyle.Back), { Scale = 1 }):Play()
	TweenService:Create(billboard, TweenInfo.new(0.9, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), { StudsOffset = Vector3.new(0, 3, 0) }):Play()
	task.delay(0.45, function()
		TweenService:Create(label, TweenInfo.new(0.45), { TextTransparency = 1, TextStrokeTransparency = 1 }):Play()
	end)
	Debris:AddItem(anchor, 1.1)

	if isVictim and style ~= "bound" then
		hurtFlash.BackgroundTransparency = if crit then 0.55 elseif style == "burn" then 0.85 else 0.7
		TweenService:Create(hurtFlash, TweenInfo.new(0.35), { BackgroundTransparency = 1 }):Play()
	end
end

-- Kill feed, top right.
local feed = Instance.new("Frame")
feed.AnchorPoint = Vector2.new(1, 0)
feed.Position = UDim2.new(1, -16, 0, 70)
feed.Size = UDim2.fromOffset(380, 300)
feed.BackgroundTransparency = 1
feed.Parent = combatGui
local feedLayout = Instance.new("UIListLayout")
feedLayout.HorizontalAlignment = Enum.HorizontalAlignment.Right
feedLayout.Padding = UDim.new(0, 4)
feedLayout.SortOrder = Enum.SortOrder.LayoutOrder
feedLayout.Parent = feed
local feedOrder = 0

function Effects.killfeed(killer: string?, victim: string, spellName: string?)
	if typeof(victim) ~= "string" then
		return
	end
	local text
	if killer and killer == victim then
		text = string.format("%s was caught by their own %s", killer, spellName or "spell")
	elseif killer then
		text = string.format("%s  [%s]  %s", killer, spellName or "?", victim)
	else
		text = victim .. " was defeated"
	end
	feedOrder += 1
	local entry = Instance.new("TextLabel")
	entry.LayoutOrder = feedOrder
	entry.AutomaticSize = Enum.AutomaticSize.X
	entry.Size = UDim2.fromOffset(0, 26)
	entry.BackgroundColor3 = Color3.fromRGB(20, 16, 30)
	entry.BackgroundTransparency = 0.3
	entry.Font = Enum.Font.GothamBold
	entry.TextSize = 15
	entry.TextColor3 = Color3.new(1, 1, 1)
	entry.Text = text
	Instance.new("UICorner", entry).CornerRadius = UDim.new(0, 6)
	local padding = Instance.new("UIPadding")
	padding.PaddingLeft = UDim.new(0, 10)
	padding.PaddingRight = UDim.new(0, 10)
	padding.Parent = entry
	entry.Parent = feed
	task.delay(6, function()
		TweenService:Create(entry, TweenInfo.new(0.5), { BackgroundTransparency = 1, TextTransparency = 1 }):Play()
		Debris:AddItem(entry, 0.6)
	end)
end

-- Two spells cancelled each other out in mid-air.
function Effects.clash(point: Vector3, colorA: Color3, colorB: Color3)
	if typeof(point) ~= "Vector3" then
		return
	end
	flare(point, Color3.new(1, 1, 1), 7, 0.35)
	flare(point, colorA, 5, 0.5)
	flare(point, colorB, 4, 0.45)
	local holder = plainPart()
	holder.Transparency = 1
	holder.Size = Vector3.one
	holder.Position = point
	holder.Parent = workspace
	local sparks = Instance.new("ParticleEmitter")
	sparks.Color = ColorSequence.new(colorA, colorB)
	sparks.LightEmission = 1
	sparks.Size = NumberSequence.new(0.3, 0)
	sparks.Lifetime = NumberRange.new(0.4, 0.8)
	sparks.Speed = NumberRange.new(20, 35)
	sparks.SpreadAngle = Vector2.new(180, 180)
	sparks.Drag = 2
	sparks.Rate = 0
	sparks.Parent = holder
	sparks:Emit(40)
	Debris:AddItem(holder, 1.5)
	shakeCamera(point, 0.6, 0.35)
end

----------------------------------------------------------------- Beam struggles

local function findWandTip(character: Model?): Attachment?
	if not character then
		return nil
	end
	for _, child in character:GetChildren() do
		if child:IsA("Tool") then
			local tip = child:FindFirstChild("Tip", true)
			if tip and tip:IsA("Attachment") then
				return tip
			end
		end
	end
	return nil
end

local struggles = {} -- [id] = state

-- On-screen tug-of-war bar for the two duellists.
local function makeStruggleGui(myColor: Color3, theirColor: Color3)
	local frame = Instance.new("Frame")
	frame.AnchorPoint = Vector2.new(0.5, 0)
	frame.Position = UDim2.new(0.5, 0, 0.22, 0)
	frame.Size = UDim2.fromOffset(420, 70)
	frame.BackgroundTransparency = 1
	frame.Parent = combatGui

	local title = Instance.new("TextLabel")
	title.Size = UDim2.new(1, 0, 0, 34)
	title.BackgroundTransparency = 1
	title.Font = Enum.Font.GothamBlack
	title.TextSize = 30
	title.TextColor3 = Color3.new(1, 1, 1)
	title.TextStrokeTransparency = 0.2
	title.Text = "CLICK AS FAST AS YOU CAN!"
	title.Parent = frame

	local bar = Instance.new("Frame")
	bar.Position = UDim2.fromOffset(0, 42)
	bar.Size = UDim2.new(1, 0, 0, 20)
	bar.BackgroundColor3 = theirColor
	bar.BorderSizePixel = 0
	bar.Parent = frame
	Instance.new("UICorner", bar).CornerRadius = UDim.new(0, 8)
	local mine = Instance.new("Frame")
	mine.Size = UDim2.fromScale(0.5, 1)
	mine.BackgroundColor3 = myColor
	mine.BorderSizePixel = 0
	mine.Parent = bar
	Instance.new("UICorner", mine).CornerRadius = UDim.new(0, 8)
	local stroke = Instance.new("UIStroke")
	stroke.Thickness = 2
	stroke.Color = Color3.new(1, 1, 1)
	stroke.Parent = bar
	return { frame = frame, title = title, mine = mine }
end

local function struggleStart(id: number, characterA: Model, characterB: Model, spellIdA: string, spellIdB: string, p: number)
	local spellA, spellB = SpellBook.Spells[spellIdA], SpellBook.Spells[spellIdB]
	if not spellA or not spellB then
		return
	end
	local orb = plainPart()
	orb.Shape = Enum.PartType.Ball
	orb.Material = Enum.Material.Neon
	orb.Color = Color3.new(1, 1, 1)
	orb.Size = Vector3.one * 1.2
	orb.Parent = workspace
	local meet = Instance.new("Attachment")
	meet.Parent = orb
	local light = Instance.new("PointLight")
	light.Range = 16
	light.Brightness = 4
	light.Color = spellA.Color:Lerp(spellB.Color, 0.5)
	light.Parent = orb
	local sparks = Instance.new("ParticleEmitter")
	sparks.Color = ColorSequence.new(spellA.Color, spellB.Color)
	sparks.LightEmission = 1
	sparks.Size = NumberSequence.new(0.25, 0)
	sparks.Lifetime = NumberRange.new(0.3, 0.6)
	sparks.Speed = NumberRange.new(8, 16)
	sparks.SpreadAngle = Vector2.new(180, 180)
	sparks.Rate = 90
	sparks.Parent = orb

	local function beam(character: Model, color: Color3): Beam?
		local tip = findWandTip(character)
		if not tip then
			return nil
		end
		local b = Instance.new("Beam")
		b.Attachment0 = tip
		b.Attachment1 = meet
		b.Color = ColorSequence.new(color, Color3.new(1, 1, 1))
		b.LightEmission = 1
		b.Width0 = 0.2
		b.Width1 = 0.6
		b.FaceCamera = true
		b.Segments = 30
		b.Parent = orb
		return b
	end

	local state = { p = p, shown = p, orb = orb, colorA = spellA.Color, colorB = spellB.Color }
	state.beams = { beam(characterA, spellA.Color), beam(characterB, spellB.Color) }
	if characterA == localPlayer.Character then
		state.mySide = "a"
		state.gui = makeStruggleGui(spellA.Color, spellB.Color)
	elseif characterB == localPlayer.Character then
		state.mySide = "b"
		state.gui = makeStruggleGui(spellB.Color, spellA.Color)
	end

	state.connection = RunService.RenderStepped:Connect(function(dt)
		local tipA, tipB = findWandTip(characterA), findWandTip(characterB)
		if not tipA or not tipB then
			return
		end
		state.shown += (state.p - state.shown) * math.min(1, dt * 10)
		orb.Position = tipA.WorldPosition:Lerp(tipB.WorldPosition, state.shown)
		orb.Size = Vector3.one * (1.1 + math.random() * 0.4)
		-- Crackle: the beams twitch every frame.
		for _, b in state.beams do
			b.CurveSize0 = (math.random() - 0.5) * 1.2
			b.CurveSize1 = (math.random() - 0.5) * 1.2
			b.Width1 = 0.45 + math.random() * 0.35
		end
		if state.gui then
			local myShare = if state.mySide == "a" then state.shown else 1 - state.shown
			state.gui.mine.Size = UDim2.fromScale(math.clamp(myShare, 0, 1), 1)
		end
	end)
	struggles[id] = state
	shakeCamera(orb.Position, 0.5, 0.3)
end

local function struggleEnd(id: number, winnerSide: string?)
	local state = struggles[id]
	if not state then
		return
	end
	struggles[id] = nil
	state.connection:Disconnect()
	local at = state.orb.Position
	state.orb:Destroy()
	if winnerSide then
		local color = if winnerSide == "a" then state.colorA else state.colorB
		flare(at, color, 6, 0.4)
	end
	if state.gui then
		local won = winnerSide == state.mySide
		state.gui.title.Text = if winnerSide == nil then "DRAW!" elseif won then "YOU WIN!" else "YOU LOSE!"
		state.gui.title.TextColor3 = if winnerSide == nil then Color3.new(1, 1, 1)
			elseif won then Color3.fromRGB(120, 255, 140)
			else Color3.fromRGB(255, 100, 100)
		state.gui.mine.Parent.Visible = false
		Debris:AddItem(state.gui.frame, 1.5)
	end
end

function Effects.struggle(action: string, id: number, ...)
	if action == "start" then
		struggleStart(id, ...)
	elseif action == "update" then
		local state = struggles[id]
		local p = ...
		if state and typeof(p) == "number" then
			state.p = p
		end
	elseif action == "end" then
		struggleEnd(id, ...)
	end
end

Remotes.SpellEffect.OnClientEvent:Connect(function(effectId: string, ...)
	local effect = Effects[effectId]
	if effect then
		effect(...)
	end
end)
