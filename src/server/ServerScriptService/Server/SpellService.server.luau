-- SpellService: the server decides whether a spell may be readied or cast, and applies it.
-- Clients only say "I want spell X" and "I'm aiming at point P"; everything else is checked here.
-- Visuals run on every client (StarterPlayerScripts.SpellEffects) via Remotes.SpellEffect.
--
-- To add a spell: add it to SpellBook. If it needs a new Kind, add Effects.<Kind> below
-- (and its visuals in SpellEffects, keyed by the spell's Id).
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Magic = ReplicatedStorage:WaitForChild("Magic")
local SpellBook = require(Magic:WaitForChild("SpellBook"))
local Remotes = Magic:WaitForChild("Remotes")

local fireFolder = Instance.new("Folder")
fireFolder.Name = "SpellFires"
fireFolder.Parent = workspace

-------------------------------------------------- Helpers

-- Returns the wand the player is holding right now, or nil.
local function getEquippedWand(player: Player): Tool?
	local character = player.Character
	if not character then
		return nil
	end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not humanoid or humanoid.Health <= 0 then
		return nil
	end
	for _, child in character:GetChildren() do
		if child:IsA("Tool") and child:HasTag(SpellBook.WAND_TAG) then
			return child
		end
	end
	return nil
end

local function cooldownAttribute(spellId: string): string
	return "Cooldown_" .. spellId
end

-- The living character (player or NPC) a hit part belongs to, if any.
local function getLivingCharacter(part: Instance): (Model?, Humanoid?)
	local model = part:FindFirstAncestorOfClass("Model")
	local humanoid = model and model:FindFirstChildOfClass("Humanoid")
	if humanoid and humanoid.Health > 0 then
		return model, humanoid
	end
	return nil, nil
end

-- Players still inside the spawn force field can't be affected by spells.
local function hasSpawnProtection(model: Model): boolean
	return model:FindFirstChildOfClass("ForceField") ~= nil
end

-- Where spells come out of: the wand's Tip attachment.
local function wandOrigin(character: Model, wand: Tool): Vector3?
	local tip = wand:FindFirstChild("Tip", true)
	if tip and tip:IsA("Attachment") then
		return tip.WorldPosition
	end
	local root = character:FindFirstChild("HumanoidRootPart") :: BasePart?
	return root and root.Position
end

-- Players own their own character's physics, so their client applies the push.
local function knockback(model: Model, velocity: Vector3)
	local player = Players:GetPlayerFromCharacter(model)
	if player then
		Remotes.SpellEffect:FireClient(player, "knockback", velocity)
	else
		local root = model:FindFirstChild("HumanoidRootPart") :: BasePart?
		if root and not root.Anchored then
			root.AssemblyLinearVelocity = velocity
		end
	end
end

local function isImmobilized(character: Model?): boolean
	return character ~= nil and (character:GetAttribute("ImmobilizedUntil") or 0) > time()
end

-- Holds a character in place (frozen, bound) for `duration` seconds; hitting them again extends it.
local function immobilize(victim: Model, duration: number)
	local root = victim:FindFirstChild("HumanoidRootPart") :: BasePart?
	if not root then
		return
	end
	local now = time()
	local current = victim:GetAttribute("ImmobilizedUntil") or 0
	victim:SetAttribute("ImmobilizedUntil", math.max(current, now + duration))
	if current > now then
		return -- already held; the running loop below sees the new end time
	end
	local owner = Players:GetPlayerFromCharacter(victim)
	local npcWasAnchored = owner == nil and root.Anchored -- e.g. training dummies stay anchored
	root.Anchored = true
	root.AssemblyLinearVelocity = Vector3.zero
	task.spawn(function()
		while victim.Parent and (victim:GetAttribute("ImmobilizedUntil") or 0) > time() do
			task.wait(0.1)
		end
		victim:SetAttribute("ImmobilizedUntil", nil)
		local channeling = owner and owner:GetAttribute("Channeling")
		if root.Parent and not npcWasAnchored and not channeling then
			root.Anchored = false
		end
	end)
end

-- Removes `thing` once the victim is no longer immobilized, then calls onRelease.
local function removeWhenReleased(victim: Model, thing: Instance, onRelease: (() -> ())?)
	task.spawn(function()
		while thing.Parent and victim.Parent and isImmobilized(victim) do
			task.wait(0.1)
		end
		if thing.Parent then
			if onRelease then
				onRelease()
			end
			thing:Destroy()
		end
	end)
end

-------------------------------------------------- Fire (Incendio)

-- Sets a character on fire, or keeps them burning longer if they already are.
-- Burning deals damage over time; getting into water (or being hit by water or ice) puts it out.
local function ignite(victim: Model, spell)
	local humanoid = victim:FindFirstChildOfClass("Humanoid")
	if not humanoid or humanoid.Health <= 0 then
		return
	end
	local alreadyBurning = (victim:GetAttribute("BurningUntil") or 0) > time()
	victim:SetAttribute("BurningUntil", time() + spell.BurnTime)
	if alreadyBurning then
		return
	end
	local body = victim:FindFirstChild("UpperTorso") or victim:FindFirstChild("Torso") or victim:FindFirstChild("HumanoidRootPart")
	if not body then
		return
	end
	local flames = Instance.new("Fire")
	flames.Name = "SpellFire"
	flames.Size = 5
	flames.Heat = 9
	flames.Color = Color3.fromRGB(255, 120, 20)
	flames.SecondaryColor = Color3.fromRGB(255, 220, 80)
	flames.Parent = body
	task.spawn(function()
		while victim.Parent and humanoid.Health > 0 and time() < (victim:GetAttribute("BurningUntil") or 0) do
			if humanoid:GetState() == Enum.HumanoidStateType.Swimming then
				break -- jumped in water
			end
			humanoid:TakeDamage(spell.BurnDamagePerSecond * 0.5)
			task.wait(0.5)
		end
		victim:SetAttribute("BurningUntil", nil)
		flames.Enabled = false
		task.delay(1, function()
			flames:Destroy()
		end)
	end)
end

local function extinguish(victim: Model)
	victim:SetAttribute("BurningUntil", nil)
end

-- A burning patch on the ground that sets alight anyone standing in it.
local function makeFirePatch(position: Vector3, spell)
	local patch = Instance.new("Part")
	patch.Name = "FirePatch"
	patch.Anchored = true
	patch.CanCollide = false
	patch.CanQuery = false
	patch.CanTouch = false
	patch.Transparency = 1
	patch.Size = Vector3.new(spell.PatchSize, 0.5, spell.PatchSize)
	patch.Position = position + Vector3.new(0, 0.25, 0)
	local flames = Instance.new("Fire")
	flames.Size = spell.PatchSize * 0.8
	flames.Heat = 10
	flames.Color = Color3.fromRGB(255, 110, 20)
	flames.SecondaryColor = Color3.fromRGB(255, 210, 70)
	flames.Parent = patch
	local light = Instance.new("PointLight")
	light.Color = Color3.fromRGB(255, 140, 50)
	light.Range = 16
	light.Brightness = 2
	light.Parent = patch
	patch.Parent = fireFolder

	local overlap = OverlapParams.new()
	overlap.FilterType = Enum.RaycastFilterType.Exclude
	overlap.FilterDescendantsInstances = { fireFolder }
	task.spawn(function()
		local endsAt = time() + spell.PatchTime
		while time() < endsAt and not patch:GetAttribute("Extinguished") do
			local touched = {}
			local zone = patch.CFrame + Vector3.new(0, 2.5, 0)
			for _, part in workspace:GetPartBoundsInBox(zone, Vector3.new(spell.PatchSize, 5, spell.PatchSize), overlap) do
				local model = part:FindFirstAncestorOfClass("Model")
				if model and not touched[model] and model:FindFirstChildOfClass("Humanoid") then
					touched[model] = true
					ignite(model, spell)
				end
			end
			task.wait(0.5)
		end
		flames.Enabled = false
		light.Enabled = false
		task.delay(2, function()
			patch:Destroy()
		end)
	end)
end

-------------------------------------------------- Projectiles

local nextProjectileId = 0

-- Flies a projectile from the wand towards `target`. The server moves it itself (so hits can't be
-- faked); clients just draw it. onHit(position, hit) runs on impact (hit is nil if it reached the
-- end of its range and explodeAtEnd is true).
local function launchProjectile(character: Model, wand: Tool, spell, target: Vector3, onHit: (Vector3, RaycastResult?) -> (), explodeAtEnd: boolean?): boolean
	local origin = wandOrigin(character, wand)
	if not origin then
		return false
	end
	local aim = target - origin
	if aim.Magnitude < 0.5 then
		return false
	end
	local direction = aim.Unit
	nextProjectileId += 1
	local id = nextProjectileId
	Remotes.SpellEffect:FireAllClients(spell.Id, "launch", id, origin, direction * spell.Speed)

	task.spawn(function()
		local params = RaycastParams.new()
		params.FilterType = Enum.RaycastFilterType.Exclude
		params.FilterDescendantsInstances = { character, fireFolder }
		local position = origin
		local travelled = 0
		while travelled < spell.Range do
			local dt = math.min(RunService.Heartbeat:Wait(), 0.1)
			local step = direction * math.min(spell.Speed * dt, spell.Range - travelled)
			local hit = workspace:Spherecast(position, spell.Radius, step, params)
			if hit then
				Remotes.SpellEffect:FireAllClients(spell.Id, "impact", id, hit.Position)
				onHit(hit.Position, hit)
				return
			end
			position += step
			travelled += step.Magnitude
		end
		if explodeAtEnd then
			Remotes.SpellEffect:FireAllClients(spell.Id, "impact", id, position)
			onHit(position, nil)
		else
			Remotes.SpellEffect:FireAllClients(spell.Id, "fizzle", id, position)
		end
	end)
	return true
end

-------------------------------------------------- Ice and ropes

local function encaseInIce(victim: Model, duration: number)
	immobilize(victim, duration)
	extinguish(victim)
	if victim:FindFirstChild("IceBlock") then
		return
	end
	local cf, size = victim:GetBoundingBox()
	local ice = Instance.new("Part")
	ice.Name = "IceBlock"
	ice.Anchored = true
	ice.CanCollide = false
	ice.CastShadow = false
	ice.Massless = true
	ice.Material = Enum.Material.Ice
	ice.Color = Color3.fromRGB(170, 220, 255)
	ice.Transparency = 0.35
	ice.Size = size + Vector3.new(1, 0.6, 1)
	ice.CFrame = cf
	ice.Parent = victim
	removeWhenReleased(victim, ice, function()
		Remotes.SpellEffect:FireAllClients("glacius", "shatter", ice.Position, ice.Size)
	end)
end

-- Turns the top of the water at `position` into ice for a while, so people can walk on it.
local function freezeWater(position: Vector3, spell)
	local half = Vector3.new(spell.IceSheetSize / 2, 2, spell.IceSheetSize / 2)
	local region = Region3.new(position - half, position + half):ExpandToGrid(4)
	workspace.Terrain:ReplaceMaterial(region, 4, Enum.Material.Water, Enum.Material.Glacier)
	task.delay(spell.IceSheetTime, function()
		workspace.Terrain:ReplaceMaterial(region, 4, Enum.Material.Glacier, Enum.Material.Water)
	end)
end

-- Rope bands around the body (arms pinned to the torso, legs together).
local function bindWithRopes(victim: Model, duration: number)
	immobilize(victim, duration)
	if victim:FindFirstChild("Ropes") then
		return
	end
	local cf, size = victim:GetBoundingBox()
	local bottom = cf * CFrame.new(0, -size.Y / 2, 0)
	local width = math.max(size.X, size.Z)
	local bands = {
		{ height = 0.66, diameter = width * 1.02 },
		{ height = 0.56, diameter = width * 1.02 },
		{ height = 0.46, diameter = width * 1.0 },
		{ height = 0.25, diameter = width * 0.55 },
		{ height = 0.1, diameter = width * 0.5 },
	}
	local ropes = Instance.new("Model")
	ropes.Name = "Ropes"
	for _, band in bands do
		local ring = Instance.new("Part")
		ring.Name = "Rope"
		ring.Shape = Enum.PartType.Cylinder
		ring.Anchored = true
		ring.CanCollide = false
		ring.CanQuery = false
		ring.CanTouch = false
		ring.Massless = true
		ring.Material = Enum.Material.Fabric
		ring.Color = Color3.fromRGB(125, 90, 55)
		ring.Size = Vector3.new(0.35, band.diameter, band.diameter)
		-- Cylinders run along X; turning 90 degrees about Z stands them up as a band around the body.
		ring.CFrame = bottom * CFrame.new(0, size.Y * band.height, 0) * CFrame.Angles(0, 0, math.pi / 2)
		ring.Parent = ropes
	end
	ropes.Parent = victim
	removeWhenReleased(victim, ropes)
end

-------------------------------------------------- Spell kinds
-- One function per spell Kind. Each returns true if the spell went off (and so starts its cooldown).
local Effects = {}

-- Appa: the body comes apart and is rebuilt at the target (the visuals do the coming apart).
function Effects.Teleport(player: Player, character: Model, wand: Tool, spell, target: Vector3): boolean
	local root = character:FindFirstChild("HumanoidRootPart") :: BasePart?
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not root or not humanoid then
		return false
	end

	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { character }

	local origin = root.Position
	local offset = target - origin
	if offset.Magnitude < 1 then
		return false
	end
	if offset.Magnitude > spell.Range then
		target = origin + offset.Unit * spell.Range
		offset = target - origin
	end

	-- Can't teleport through walls: stop just short of the first thing in the way.
	local blocked = workspace:Raycast(origin, offset, params)
	if blocked then
		target = blocked.Position - offset.Unit * 2
	end

	-- Land on whatever is below the target. No ground (the void) = no teleport.
	local ground = workspace:Raycast(target + Vector3.new(0, 4, 0), Vector3.new(0, -60, 0), params)
	if not ground then
		return false
	end

	local standHeight = humanoid.HipHeight + root.Size.Y / 2 + 0.25
	local destination = ground.Position + Vector3.new(0, standHeight, 0)
	local facing = Vector3.new(destination.X - origin.X, 0, destination.Z - origin.Z)
	if facing.Magnitude < 0.1 then
		facing = Vector3.new(root.CFrame.LookVector.X, 0, root.CFrame.LookVector.Z)
	end
	local startCFrame = root.CFrame
	local endCFrame = CFrame.lookAt(destination, destination + facing.Unit)

	-- Freeze the caster while their body is pulled apart, move them once it's gone, then release
	-- them once every client has rebuilt them at the destination.
	player:SetAttribute("Channeling", true)
	root.Anchored = true
	root.AssemblyLinearVelocity = Vector3.zero
	Remotes.SpellEffect:FireAllClients(spell.Id, character, startCFrame, endCFrame, spell.DeconstructTime, spell.ReconstructTime)

	task.delay(spell.DeconstructTime, function()
		if root.Parent then
			character:PivotTo(endCFrame)
			root.AssemblyLinearVelocity = Vector3.zero
		end
		task.delay(spell.ReconstructTime, function()
			player:SetAttribute("Channeling", nil)
			if root.Parent and not isImmobilized(character) then
				root.Anchored = false
			end
		end)
	end)
	return true
end

-- Deletrius: instant lightning; whoever it hits dies and crumbles to dust.
function Effects.Kill(player: Player, character: Model, wand: Tool, spell, target: Vector3): boolean
	local origin = wandOrigin(character, wand)
	if not origin then
		return false
	end
	local aim = target - origin
	if aim.Magnitude < 0.5 then
		return false
	end
	local direction = aim.Unit * spell.Range

	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { character }
	local hit = workspace:Spherecast(origin, spell.HitRadius, direction, params)
	local endPoint = if hit then hit.Position else origin + direction

	local victim: Model? = nil
	if hit then
		local model = getLivingCharacter(hit.Instance)
		if model and not hasSpawnProtection(model) then
			victim = model
		end
	end

	Remotes.SpellEffect:FireAllClients(spell.Id, origin, endPoint, victim, spell.DustTime)

	if victim then
		local humanoid = victim:FindFirstChildOfClass("Humanoid") :: Humanoid
		-- Keep the body standing in one piece while it crumbles.
		humanoid.BreakJointsOnDeath = false
		local victimRoot = victim:FindFirstChild("HumanoidRootPart") :: BasePart?
		if victimRoot then
			victimRoot.Anchored = true
		end
		humanoid.Health = 0
		-- Once the dust is gone, hide the body for everyone (including players who join later).
		task.delay(spell.DustTime, function()
			for _, descendant in victim:GetDescendants() do
				if descendant:IsA("BasePart") or descendant:IsA("Decal") then
					descendant.Transparency = 1
				end
			end
		end)
	end
	return true
end

-- Incendio: a fireball. Sets people on fire; leaves burning patches on the ground.
function Effects.Fireball(player: Player, character: Model, wand: Tool, spell, target: Vector3): boolean
	return launchProjectile(character, wand, spell, target, function(position, hit)
		if not hit then
			return
		end
		local victim, humanoid = getLivingCharacter(hit.Instance)
		if victim and humanoid then
			humanoid:TakeDamage(spell.ImpactDamage) -- respects spawn force fields
			if not hasSpawnProtection(victim) then
				ignite(victim, spell)
			end
		elseif hit.Normal.Y > 0.6 and hit.Material ~= Enum.Material.Water then -- floors, not walls or water
			makeFirePatch(position, spell)
		end
	end)
end

-- Glacius: an ice shard. Freezes people in ice; freezes water into a walkable sheet.
function Effects.Freeze(player: Player, character: Model, wand: Tool, spell, target: Vector3): boolean
	return launchProjectile(character, wand, spell, target, function(position, hit)
		if not hit then
			return
		end
		local victim, humanoid = getLivingCharacter(hit.Instance)
		if victim and humanoid then
			if hasSpawnProtection(victim) then
				return
			end
			humanoid:TakeDamage(spell.Damage)
			encaseInIce(victim, spell.FreezeTime)
		elseif hit.Material == Enum.Material.Water then
			freezeWater(position, spell)
		end
	end)
end

-- Incarcerous: flying ropes. Whoever they hit can't move or cast for a while.
function Effects.Restrain(player: Player, character: Model, wand: Tool, spell, target: Vector3): boolean
	return launchProjectile(character, wand, spell, target, function(position, hit)
		if not hit then
			return
		end
		local victim = getLivingCharacter(hit.Instance)
		if victim and not hasSpawnProtection(victim) then
			bindWithRopes(victim, spell.RestrainTime)
		end
	end)
end

-- Distance from point p to the line segment a-b.
local function distanceToSegment(p: Vector3, a: Vector3, b: Vector3): number
	local ab = b - a
	local t = if ab.Magnitude > 0 then math.clamp((p - a):Dot(ab) / ab:Dot(ab), 0, 1) else 0
	return (p - (a + ab * t)).Magnitude
end

-- Aguamenti: a jet of water. Pushes back whoever it hits and puts out fires along the way.
function Effects.WaterJet(player: Player, character: Model, wand: Tool, spell, target: Vector3): boolean
	local origin = wandOrigin(character, wand)
	if not origin then
		return false
	end
	local aim = target - origin
	if aim.Magnitude < 0.5 then
		return false
	end
	local direction = aim.Unit * spell.Range
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { character, fireFolder }
	params.IgnoreWater = true
	local hit = workspace:Spherecast(origin, spell.JetRadius, direction, params)
	local endPoint = if hit then hit.Position else origin + direction

	Remotes.SpellEffect:FireAllClients(spell.Id, character, origin, endPoint, spell.JetTime)

	for _, patch in fireFolder:GetChildren() do
		if patch:IsA("BasePart") and distanceToSegment(patch.Position, origin, endPoint) < patch.Size.X / 2 + 2 then
			patch:SetAttribute("Extinguished", true)
		end
	end
	if hit then
		local victim, humanoid = getLivingCharacter(hit.Instance)
		if victim and humanoid then
			extinguish(victim)
			if not hasSpawnProtection(victim) then
				humanoid:TakeDamage(spell.Damage)
				local flat = Vector3.new(direction.X, 0, direction.Z)
				local push = if flat.Magnitude > 0.01 then flat.Unit * spell.Knockback else Vector3.zero
				knockback(victim, push + Vector3.new(0, spell.Lift, 0))
			end
		end
	end
	return true
end

-- Bombarda: explodes where it lands (or at the end of its range). Hurts and throws everyone nearby,
-- the caster included.
function Effects.Explosion(player: Player, character: Model, wand: Tool, spell, target: Vector3): boolean
	return launchProjectile(character, wand, spell, target, function(center, hit)
		local caught = {}
		for _, part in workspace:GetPartBoundsInRadius(center, spell.BlastRadius) do
			local model, humanoid = getLivingCharacter(part)
			if model and not caught[model] then
				caught[model] = humanoid
			end
		end
		for model, humanoid in caught do
			local root = model:FindFirstChild("HumanoidRootPart") :: BasePart?
			local position = if root then root.Position else model:GetPivot().Position
			local closeness = math.clamp(1 - (position - center).Magnitude / spell.BlastRadius, 0.2, 1)
			humanoid:TakeDamage(spell.BlastDamage * closeness) -- respects spawn force fields
			if not hasSpawnProtection(model) then
				local away = Vector3.new(position.X - center.X, 0, position.Z - center.Z)
				local push = if away.Magnitude > 0.1 then away.Unit * spell.Knockback * closeness else Vector3.zero
				knockback(model, push + Vector3.new(0, spell.Lift * closeness, 0))
			end
		end
	end, true)
end

-------------------------------------------------- Remotes

Remotes.ReadySpell.OnServerEvent:Connect(function(player: Player, spellId: unknown)
	if typeof(spellId) ~= "string" or not SpellBook.Spells[spellId] then
		return
	end
	if not getEquippedWand(player) then
		return
	end
	player:SetAttribute("ReadiedSpell", spellId)
end)

Remotes.CastSpell.OnServerEvent:Connect(function(player: Player, target: unknown)
	-- Magnitude check also rejects NaN and infinity.
	if typeof(target) ~= "Vector3" or not (target.Magnitude < 1e5) then
		return
	end
	if player:GetAttribute("Channeling") or isImmobilized(player.Character) then
		return -- mid-teleport, frozen or bound
	end
	local wand = getEquippedWand(player)
	if not wand then
		return
	end
	local spellId = player:GetAttribute("ReadiedSpell")
	local spell = spellId and SpellBook.Spells[spellId]
	if not spell then
		return
	end
	local now = workspace:GetServerTimeNow()
	local readyAt = player:GetAttribute(cooldownAttribute(spellId)) or 0
	if now < readyAt then
		return
	end
	local effect = Effects[spell.Kind]
	if not effect then
		warn("SpellService: no effect for spell kind", spell.Kind)
		return
	end
	if effect(player, player.Character, wand, spell, target) then
		player:SetAttribute(cooldownAttribute(spellId), now + spell.Cooldown)
	end
end)

-- A player who respawns mid-spell must not stay frozen.
Players.PlayerAdded:Connect(function(player)
	player.CharacterAdded:Connect(function()
		player:SetAttribute("Channeling", nil)
	end)
end)
