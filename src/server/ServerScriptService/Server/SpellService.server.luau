-- SpellService: the server decides whether a spell may be readied or cast, and applies it.
-- Clients only say "I want spell X", "I'm aiming at point P" and (in a beam struggle) "I clicked";
-- everything else is checked and decided here.
-- Visuals run on every client (StarterPlayerScripts.SpellEffects) via Remotes.SpellEffect.
--
-- Sections: helpers, combat (crits, damage, kill feed), fire, ice and ropes, Hits (what each
-- spell does to someone it hits), beam struggles, clashes, projectiles, Kinds (casting), remotes.
-- To add a spell: add it to SpellBook. A new Kind needs a Kinds.<Kind> (and usually Hits.<Kind>)
-- below, and its visuals in SpellEffects keyed by the spell's Id.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Magic = ReplicatedStorage:WaitForChild("Magic")
local SpellBook = require(Magic:WaitForChild("SpellBook"))
-- The remote events are made here when the server starts (not stored in the place), so the
-- Magic folder only holds code and can be synced to Git with Script Sync. All four are created
-- before the folder is parented, so clients receive them together.
local Remotes = Instance.new("Folder")
Remotes.Name = "Remotes"
for _, name in { "ReadySpell", "CastSpell", "SpellEffect", "StruggleInput" } do
	local remote = Instance.new("RemoteEvent")
	remote.Name = name
	remote.Parent = Remotes
end
Remotes.Parent = Magic
local Combat = SpellBook.Combat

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
local function wandOrigin(character: Model, wand: Tool?): Vector3?
	local tip = wand and wand:FindFirstChild("Tip", true)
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

-- Holds a character in place (frozen, bound, in a struggle) for `duration` seconds;
-- holding them again extends it.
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

-- Lets a player go right away (used when a beam struggle ends).
local function release(character: Model)
	character:SetAttribute("ImmobilizedUntil", nil)
	local root = character:FindFirstChild("HumanoidRootPart") :: BasePart?
	local owner = Players:GetPlayerFromCharacter(character)
	if root and owner and not owner:GetAttribute("Channeling") then
		root.Anchored = false
	end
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

-- Distance from point p to the line segment a-b, and the closest point on it.
local function distanceToSegment(p: Vector3, a: Vector3, b: Vector3): (number, Vector3)
	local ab = b - a
	local t = if ab:Dot(ab) > 0 then math.clamp((p - a):Dot(ab) / ab:Dot(ab), 0, 1) else 0
	local closest = a + ab * t
	return (p - closest).Magnitude, closest
end

-------------------------------------------------- Combat: criticals, damage, kill feed

-- The head, or a hat/hair accessory attached to it.
local function isHeadPart(part: Instance?): boolean
	if not part or not part:IsA("BasePart") then
		return false
	end
	if part.Name == "Head" then
		return true
	end
	if part.Parent and part.Parent:IsA("Accessory") then
		for _, joint in part:GetJoints() do
			if joint:IsA("JointInstance") and ((joint.Part0 and joint.Part0.Name == "Head") or (joint.Part1 and joint.Part1.Name == "Head")) then
				return true
			end
		end
	end
	return false
end

local function rollCrit(hitPart: Instance?, forceCrit: boolean?): boolean
	return forceCrit == true or isHeadPart(hitPart) or math.random() < Combat.CritChance
end

local function nameOf(model: Model): string
	local player = Players:GetPlayerFromCharacter(model)
	if player then
		return player.DisplayName
	end
	local humanoid = model:FindFirstChildOfClass("Humanoid")
	return if humanoid and humanoid.DisplayName ~= "" then humanoid.DisplayName else model.Name
end

-- Remembers who last hurt the victim and with what, for the kill feed.
local function credit(attacker: Player?, victim: Model, spell)
	victim:SetAttribute("LastAttacker", if attacker then attacker.DisplayName else nil)
	victim:SetAttribute("LastAttackerSpell", spell.DisplayName)
	victim:SetAttribute("LastHitAt", time())
end

local function announceIfKilled(victim: Model, humanoid: Humanoid)
	if humanoid.Health > 0 or victim:GetAttribute("KillAnnounced") then
		return
	end
	victim:SetAttribute("KillAnnounced", true)
	local recent = time() - (victim:GetAttribute("LastHitAt") or -math.huge) < 15
	local killer = if recent then victim:GetAttribute("LastAttacker") else nil
	local spellName = if recent then victim:GetAttribute("LastAttackerSpell") else nil
	Remotes.SpellEffect:FireAllClients("killfeed", killer, nameOf(victim), spellName)
end

-- Floating numbers for the attacker and the victim (style: "hit", "burn" or "bound").
local function showDamage(attacker: Player?, victim: Model, amount: number, crit: boolean, style: string)
	local head = victim:FindFirstChild("Head") or victim:FindFirstChild("HumanoidRootPart")
	if not head or not head:IsA("BasePart") then
		return
	end
	local position = head.Position + Vector3.new(0, 1.5, 0)
	local victimPlayer = Players:GetPlayerFromCharacter(victim)
	if attacker and attacker ~= victimPlayer then
		Remotes.SpellEffect:FireClient(attacker, "damage", position, amount, crit, style, false)
	end
	if victimPlayer then
		Remotes.SpellEffect:FireClient(victimPlayer, "damage", position, amount, crit, style, true)
	end
end

-- All spell damage goes through here.
local function dealDamage(attacker: Player?, victim: Model, humanoid: Humanoid, amount: number, spell, crit: boolean, style: string)
	if humanoid.Health <= 0 or hasSpawnProtection(victim) then
		return
	end
	local final = math.floor((if crit then amount * Combat.CritMultiplier else amount) + 0.5)
	credit(attacker, victim, spell)
	humanoid:TakeDamage(final)
	showDamage(attacker, victim, final, crit, style)
	announceIfKilled(victim, humanoid)
end

-------------------------------------------------- Fire (Incendio)

-- Sets a character on fire, or keeps them burning longer if they already are.
-- Burning deals damage over time; water (or ice) puts it out.
local function ignite(victim: Model, spell, attacker: Player?)
	local humanoid = victim:FindFirstChildOfClass("Humanoid")
	if not humanoid or humanoid.Health <= 0 or hasSpawnProtection(victim) then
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
			dealDamage(attacker, victim, humanoid, spell.BurnDamagePerSecond * 0.5, spell, false, "burn")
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
local function makeFirePatch(position: Vector3, spell, attacker: Player?)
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
					ignite(model, spell, attacker)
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

-------------------------------------------------- Hits: what each spell does to someone it hits
-- Used by projectile impacts, hitscan spells and beam-struggle wins (which pass forceCrit).
-- info: { forceCrit, position, direction, origin }
local Hits = {}

function Hits.Fireball(attacker: Player?, spell, victim: Model, humanoid: Humanoid, hitPart: Instance?, info)
	dealDamage(attacker, victim, humanoid, spell.ImpactDamage, spell, rollCrit(hitPart, info.forceCrit), "hit")
	ignite(victim, spell, attacker)
end

function Hits.Freeze(attacker: Player?, spell, victim: Model, humanoid: Humanoid, hitPart: Instance?, info)
	if hasSpawnProtection(victim) then
		return
	end
	local crit = rollCrit(hitPart, info.forceCrit)
	dealDamage(attacker, victim, humanoid, spell.Damage, spell, crit, "hit")
	encaseInIce(victim, spell.FreezeTime * (if crit then Combat.CritDurationMultiplier else 1))
end

function Hits.Restrain(attacker: Player?, spell, victim: Model, humanoid: Humanoid, hitPart: Instance?, info)
	if hasSpawnProtection(victim) then
		return
	end
	local crit = rollCrit(hitPart, info.forceCrit)
	credit(attacker, victim, spell)
	bindWithRopes(victim, spell.RestrainTime * (if crit then Combat.CritDurationMultiplier else 1))
	showDamage(attacker, victim, 0, crit, "bound")
end

function Hits.WaterJet(attacker: Player?, spell, victim: Model, humanoid: Humanoid, hitPart: Instance?, info)
	extinguish(victim)
	if hasSpawnProtection(victim) then
		return
	end
	local crit = rollCrit(hitPart, info.forceCrit)
	dealDamage(attacker, victim, humanoid, spell.Damage, spell, crit, "hit")
	local direction = info.direction or Vector3.zero
	local flat = Vector3.new(direction.X, 0, direction.Z)
	local strength = if crit then 1.5 else 1
	local push = if flat.Magnitude > 0.01 then flat.Unit * spell.Knockback * strength else Vector3.zero
	knockback(victim, push + Vector3.new(0, spell.Lift * strength, 0))
end

-- Deletrius: instant death and a pile of dust. Also draws the lightning to the victim.
function Hits.Kill(attacker: Player?, spell, victim: Model, humanoid: Humanoid, hitPart: Instance?, info)
	if hasSpawnProtection(victim) then
		Remotes.SpellEffect:FireAllClients(spell.Id, info.origin, info.position, nil, spell.DustTime)
		return
	end
	Remotes.SpellEffect:FireAllClients(spell.Id, info.origin, info.position, victim, spell.DustTime)
	credit(attacker, victim, spell)
	-- Keep the body standing in one piece while it crumbles.
	humanoid.BreakJointsOnDeath = false
	local victimRoot = victim:FindFirstChild("HumanoidRootPart") :: BasePart?
	if victimRoot then
		victimRoot.Anchored = true
	end
	humanoid.Health = 0
	announceIfKilled(victim, humanoid)
	-- Once the dust is gone, hide the body for everyone (including players who join later).
	task.delay(spell.DustTime, function()
		for _, descendant in victim:GetDescendants() do
			if descendant:IsA("BasePart") or descendant:IsA("Decal") then
				descendant.Transparency = 1
			end
		end
	end)
end

-- Bombarda's blast: hurts and throws everyone nearby (the caster too). `critFor` always crits.
local function blast(attacker: Player?, spell, center: Vector3, critFor: Model?)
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
		local crit = rollCrit(nil, model == critFor)
		dealDamage(attacker, model, humanoid, spell.BlastDamage * closeness, spell, crit, "hit")
		if not hasSpawnProtection(model) then
			local away = Vector3.new(position.X - center.X, 0, position.Z - center.Z)
			local push = if away.Magnitude > 0.1 then away.Unit * spell.Knockback * closeness else Vector3.zero
			knockback(model, push + Vector3.new(0, spell.Lift * closeness, 0))
		end
	end
end

-------------------------------------------------- Beam struggles
-- Two players' spells meeting head-on lock into a struggle: both click as fast as they can to push
-- the meeting point towards the other. Pushing it into their wand hits them with your spell (always
-- a critical). If nobody wins in time, both are thrown back.
local struggles = {}
local nextStruggleId = 0
local StruggleRules = Combat.Struggle

local function canStruggle(playerA: Player?, playerB: Player?, directionA: Vector3, directionB: Vector3): boolean
	if not playerA or not playerB or playerA == playerB then
		return false
	end
	local characterA, characterB = playerA.Character, playerB.Character
	if not characterA or not characterB then
		return false
	end
	local rootA = characterA:FindFirstChild("HumanoidRootPart") :: BasePart?
	local rootB = characterB:FindFirstChild("HumanoidRootPart") :: BasePart?
	if not rootA or not rootB or not getEquippedWand(playerA) or not getEquippedWand(playerB) then
		return false
	end
	for _, player in { playerA, playerB } do
		if player:GetAttribute("StruggleId") or player:GetAttribute("Channeling") or isImmobilized(player.Character) then
			return false
		end
	end
	local between = rootB.Position - rootA.Position
	if between.Magnitude > StruggleRules.MaxDistance or between.Magnitude < 1 then
		return false
	end
	-- Head-on: each was aiming at the other.
	return directionA:Dot(between.Unit) > StruggleRules.FacingDot and directionB:Dot(-between.Unit) > StruggleRules.FacingDot
end

local function struggleMeetingPoint(s): Vector3?
	local tipA = wandOrigin(s.a.character, getEquippedWand(s.a.player))
	local tipB = wandOrigin(s.b.character, getEquippedWand(s.b.player))
	return if tipA and tipB then tipA:Lerp(tipB, s.p) else nil
end

local function endStruggle(s, winnerSide: string?, broken: boolean?)
	if not struggles[s.id] then
		return
	end
	struggles[s.id] = nil
	local meeting = struggleMeetingPoint(s)
	for _, side in { s.a, s.b } do
		side.player:SetAttribute("StruggleId", nil)
		release(side.character)
	end
	Remotes.SpellEffect:FireAllClients("struggle", "end", s.id, winnerSide)
	if broken then
		return -- someone died, left or put their wand away
	end

	if winnerSide then
		local winner = s[winnerSide]
		local loser = if winnerSide == "a" then s.b else s.a
		local humanoid = loser.character:FindFirstChildOfClass("Humanoid")
		local root = loser.character:FindFirstChild("HumanoidRootPart") :: BasePart?
		if not humanoid or humanoid.Health <= 0 or not root then
			return
		end
		local spell = winner.spell
		local origin = wandOrigin(winner.character, getEquippedWand(winner.player)) or root.Position
		if spell.Kind == "Explosion" then
			Remotes.SpellEffect:FireAllClients(spell.Id, "blast", root.Position)
			blast(winner.player, spell, root.Position, loser.character)
		else
			local hit = Hits[spell.Kind]
			if hit then
				local direction = root.Position - origin
				hit(winner.player, spell, loser.character, humanoid, loser.character:FindFirstChild("Head") or root, {
					forceCrit = true,
					position = root.Position,
					origin = origin,
					direction = if direction.Magnitude > 0 then direction.Unit else Vector3.zero,
				})
			end
		end
	elseif meeting then
		-- A draw: both thrown back.
		Remotes.SpellEffect:FireAllClients("clash", meeting, s.a.spell.Color, s.b.spell.Color)
		for _, side in { s.a, s.b } do
			local other = if side == s.a then s.b else s.a
			local humanoid = side.character:FindFirstChildOfClass("Humanoid")
			local root = side.character:FindFirstChild("HumanoidRootPart") :: BasePart?
			if humanoid and root then
				dealDamage(other.player, side.character, humanoid, StruggleRules.DrawDamage, other.spell, false, "hit")
				local away = Vector3.new(root.Position.X - meeting.X, 0, root.Position.Z - meeting.Z)
				local push = if away.Magnitude > 0.1 then away.Unit * StruggleRules.DrawKnockback else Vector3.zero
				knockback(side.character, push + Vector3.new(0, 25, 0))
			end
		end
	end
end

local function startStruggle(playerA: Player, spellA, playerB: Player, spellB, point: Vector3)
	local characterA, characterB = playerA.Character :: Model, playerB.Character :: Model
	local rootA = characterA:FindFirstChild("HumanoidRootPart") :: BasePart
	local rootB = characterB:FindFirstChild("HumanoidRootPart") :: BasePart
	-- Face each other and hold still.
	characterA:PivotTo(CFrame.lookAt(rootA.Position, Vector3.new(rootB.Position.X, rootA.Position.Y, rootB.Position.Z)))
	characterB:PivotTo(CFrame.lookAt(rootB.Position, Vector3.new(rootA.Position.X, rootB.Position.Y, rootA.Position.Z)))
	immobilize(characterA, StruggleRules.MaxTime + 2)
	immobilize(characterB, StruggleRules.MaxTime + 2)

	local line = rootB.Position - rootA.Position
	nextStruggleId += 1
	local s = {
		id = nextStruggleId,
		-- Meeting point along the beam: 0 = at A's wand, 1 = at B's wand.
		p = math.clamp((point - rootA.Position):Dot(line) / line:Dot(line), 0.3, 0.7),
		a = { player = playerA, character = characterA, spell = spellA, clicks = 0 },
		b = { player = playerB, character = characterB, spell = spellB, clicks = 0 },
	}
	struggles[s.id] = s
	playerA:SetAttribute("StruggleId", s.id)
	playerB:SetAttribute("StruggleId", s.id)
	Remotes.SpellEffect:FireAllClients("struggle", "start", s.id, characterA, characterB, spellA.Id, spellB.Id, s.p)

	task.spawn(function()
		local began = time()
		while struggles[s.id] do
			task.wait(StruggleRules.Tick)
			if not struggles[s.id] then
				return
			end
			for _, side in { s.a, s.b } do
				local humanoid = side.character:FindFirstChildOfClass("Humanoid")
				if not side.player.Parent or not side.character.Parent or not humanoid or humanoid.Health <= 0 or not getEquippedWand(side.player) then
					endStruggle(s, nil, true)
					return
				end
			end
			local cap = StruggleRules.MaxClicksPerTick
			local push = math.min(s.a.clicks, cap) - math.min(s.b.clicks, cap)
			s.a.clicks, s.b.clicks = 0, 0
			s.p = math.clamp(s.p + push * StruggleRules.PushPerClick + (math.random() - 0.5) * 0.01, 0, 1)
			Remotes.SpellEffect:FireAllClients("struggle", "update", s.id, s.p)
			if s.p >= StruggleRules.WinAt then
				endStruggle(s, "a") -- pushed into B's wand
				return
			elseif s.p <= 1 - StruggleRules.WinAt then
				endStruggle(s, "b")
				return
			elseif time() - began > StruggleRules.MaxTime then
				endStruggle(s, nil)
				return
			end
		end
	end)
end

-------------------------------------------------- Projectiles and clashes

local activeProjectiles = {} -- [id] = record
local nextProjectileId = 0

-- Closest the two moving points get during one step (a0->a1 and b0->b1), and where.
local function closestApproach(a0: Vector3, a1: Vector3, b0: Vector3, b1: Vector3): (number, Vector3)
	local p = a0 - b0
	local v = (a1 - a0) - (b1 - b0)
	local vv = v:Dot(v)
	local t = if vv > 1e-6 then math.clamp(-p:Dot(v) / vv, 0, 1) else 0
	local a = a0 + (a1 - a0) * t
	local b = b0 + (b1 - b0) * t
	return (a - b).Magnitude, (a + b) / 2
end

local function endProjectile(record, action: string, position: Vector3)
	record.done = true
	activeProjectiles[record.id] = nil
	Remotes.SpellEffect:FireAllClients(record.spell.Id, action, record.id, position)
end

-- Two spells met at `point`. Each side: { player, spell, direction, record (projectile or nil) }.
local function resolveClash(sideA, sideB, point: Vector3)
	local struggle = canStruggle(sideA.player, sideB.player, sideA.direction, sideB.direction)
	for _, side in { sideA, sideB } do
		if side.record and not side.record.done then
			local explodes = not struggle and side.spell.Kind == "Explosion"
			endProjectile(side.record, if explodes then "impact" else "fizzle", point)
		end
	end
	if struggle then
		startStruggle(sideA.player, sideA.spell, sideB.player, sideB.spell, point)
		return
	end
	Remotes.SpellEffect:FireAllClients("clash", point, sideA.spell.Color, sideB.spell.Color)
	for _, side in { sideA, sideB } do
		if side.spell.Kind == "Explosion" then
			blast(side.player, side.spell, point, nil)
		end
	end
end

-- Another caster's projectile that this one meets during its step from -> to.
local function findProjectileClash(record, from: Vector3, to: Vector3)
	for _, other in activeProjectiles do
		if other ~= record and not other.done and other.character ~= record.character then
			local distance, point = closestApproach(from, to, other.previous, other.position)
			if distance <= record.spell.Radius + other.spell.Radius + Combat.ClashMargin then
				return other, point
			end
		end
	end
	return nil, nil
end

-- Another caster's projectile that an instant spell (origin -> endPoint) passes through first.
local function findHitscanClash(character: Model, origin: Vector3, endPoint: Vector3)
	local best, bestPoint, bestDistance = nil, nil, math.huge
	for _, other in activeProjectiles do
		if not other.done and other.character ~= character then
			local distance, closest = distanceToSegment(other.position, origin, endPoint)
			local along = (closest - origin).Magnitude
			if distance <= other.spell.Radius + Combat.ClashMargin and along < bestDistance then
				best, bestPoint, bestDistance = other, closest, along
			end
		end
	end
	return best, bestPoint
end

-- What a projectile does when it lands (hit is nil if it reached the end of its range).
local function projectileImpact(record, position: Vector3, hit: RaycastResult?)
	local spell = record.spell
	if spell.Kind == "Explosion" then
		blast(record.player, spell, position, nil)
		return
	end
	if not hit then
		return
	end
	local victim, humanoid = getLivingCharacter(hit.Instance)
	if victim and humanoid then
		local onHit = Hits[spell.Kind]
		if onHit then
			onHit(record.player, spell, victim, humanoid, hit.Instance, { position = position, direction = record.direction })
		end
	elseif spell.Kind == "Fireball" and hit.Normal.Y > 0.6 and hit.Material ~= Enum.Material.Water then
		makeFirePatch(position, spell, record.player) -- floors, not walls or water
	elseif spell.Kind == "Freeze" and hit.Material == Enum.Material.Water then
		freezeWater(position, spell)
	end
end

-- Flies a projectile from the wand towards `target`. The server moves it itself (so hits can't be
-- faked) and checks it against other casters' spells for clashes; clients just draw it.
local function launchProjectile(player: Player, character: Model, wand: Tool, spell, target: Vector3): boolean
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
	local record = {
		id = nextProjectileId,
		player = player,
		character = character,
		spell = spell,
		direction = direction,
		position = origin,
		previous = origin,
		done = false,
	}
	activeProjectiles[record.id] = record
	Remotes.SpellEffect:FireAllClients(spell.Id, "launch", record.id, origin, direction * spell.Speed)

	task.spawn(function()
		local params = RaycastParams.new()
		params.FilterType = Enum.RaycastFilterType.Exclude
		params.FilterDescendantsInstances = { character, fireFolder }
		local travelled = 0
		while travelled < spell.Range do
			local dt = math.min(RunService.Heartbeat:Wait(), 0.1)
			if record.done then
				return -- clashed with another spell
			end
			local from = record.position
			local step = direction * math.min(spell.Speed * dt, spell.Range - travelled)
			local other, point = findProjectileClash(record, from, from + step)
			if other then
				resolveClash(
					{ player = player, spell = spell, direction = direction, record = record },
					{ player = other.player, spell = other.spell, direction = other.direction, record = other },
					point
				)
				return
			end
			local hit = workspace:Spherecast(from, spell.Radius, step, params)
			if hit then
				endProjectile(record, "impact", hit.Position)
				projectileImpact(record, hit.Position, hit)
				return
			end
			record.previous = from
			record.position = from + step
			travelled += step.Magnitude
		end
		if record.done then
			return
		end
		if spell.Kind == "Explosion" then
			endProjectile(record, "impact", record.position) -- Bombarda goes off at the end of its range
			projectileImpact(record, record.position, nil)
		else
			endProjectile(record, "fizzle", record.position)
		end
	end)
	return true
end

-------------------------------------------------- Kinds: casting each kind of spell
-- Each returns true if the spell went off (and so starts its cooldown).
local Kinds = {}

-- Appa: the body comes apart and is rebuilt at the target (the visuals do the coming apart).
function Kinds.Teleport(player: Player, character: Model, wand: Tool, spell, target: Vector3): boolean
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

-- Deletrius: instant lightning. Can meet an incoming spell (clash or struggle) on the way.
function Kinds.Kill(player: Player, character: Model, wand: Tool, spell, target: Vector3): boolean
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

	local other, point = findHitscanClash(character, origin, endPoint)
	if other and point then
		Remotes.SpellEffect:FireAllClients(spell.Id, origin, point, nil, spell.DustTime)
		resolveClash(
			{ player = player, spell = spell, direction = aim.Unit },
			{ player = other.player, spell = other.spell, direction = other.direction, record = other },
			point
		)
		return true
	end

	local victim, humanoid = nil, nil
	if hit then
		victim, humanoid = getLivingCharacter(hit.Instance)
	end
	if victim and humanoid then
		Hits.Kill(player, spell, victim, humanoid, hit and hit.Instance, { origin = origin, position = endPoint })
	else
		Remotes.SpellEffect:FireAllClients(spell.Id, origin, endPoint, nil, spell.DustTime)
	end
	return true
end

-- Incendio, Glacius, Incarcerous and Bombarda all fly as projectiles.
Kinds.Fireball = launchProjectile
Kinds.Freeze = launchProjectile
Kinds.Restrain = launchProjectile
Kinds.Explosion = launchProjectile

-- Aguamenti: a jet of water. Pushes back whoever it hits and puts out fires along the way.
function Kinds.WaterJet(player: Player, character: Model, wand: Tool, spell, target: Vector3): boolean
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

	local other, point = findHitscanClash(character, origin, endPoint)
	if other and point then
		Remotes.SpellEffect:FireAllClients(spell.Id, character, origin, point, spell.JetTime)
		resolveClash(
			{ player = player, spell = spell, direction = aim.Unit },
			{ player = other.player, spell = other.spell, direction = other.direction, record = other },
			point
		)
		return true
	end

	Remotes.SpellEffect:FireAllClients(spell.Id, character, origin, endPoint, spell.JetTime)
	for _, patch in fireFolder:GetChildren() do
		if patch:IsA("BasePart") and distanceToSegment(patch.Position, origin, endPoint) < patch.Size.X / 2 + 2 then
			patch:SetAttribute("Extinguished", true)
		end
	end
	if hit then
		local victim, humanoid = getLivingCharacter(hit.Instance)
		if victim and humanoid then
			Hits.WaterJet(player, spell, victim, humanoid, hit.Instance, { position = endPoint, direction = aim.Unit })
		end
	end
	return true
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
	if player:GetAttribute("Channeling") or player:GetAttribute("StruggleId") or isImmobilized(player.Character) then
		return -- mid-teleport, in a struggle, frozen or bound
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
	local cast = Kinds[spell.Kind]
	if not cast then
		warn("SpellService: no Kind for", spell.Kind)
		return
	end
	if cast(player, player.Character, wand, spell, target) then
		player:SetAttribute(cooldownAttribute(spellId), now + spell.Cooldown)
	end
end)

-- Beam struggle clicks. Counted per tick and capped there, so spamming the remote doesn't help.
Remotes.StruggleInput.OnServerEvent:Connect(function(player: Player)
	local s = struggles[player:GetAttribute("StruggleId")]
	if not s then
		return
	end
	if s.a.player == player then
		s.a.clicks += 1
	elseif s.b.player == player then
		s.b.clicks += 1
	end
end)

-- A player who respawns mid-spell must not stay frozen.
Players.PlayerAdded:Connect(function(player)
	player.CharacterAdded:Connect(function()
		player:SetAttribute("Channeling", nil)
	end)
end)

