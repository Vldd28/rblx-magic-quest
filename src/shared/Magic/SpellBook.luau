-- SpellBook: every spell in the game is defined here.
-- To add a spell: add an entry to SpellBook.Spells. If it uses a new Kind, also add that Kind
-- in ServerScriptService.Server.SpellService and its visuals in ReplicatedStorage.Client.SpellEffects.
local SpellBook = {}

-- Tools with this tag count as wands. Spells only work while one is equipped.
SpellBook.WAND_TAG = "Wand"

SpellBook.Spells = {
	appa = {
		Id = "appa",
		DisplayName = "Appa",
		Incantation = "appa",
		-- Speech-to-text often mishears made-up words, so these also count when spoken.
		VoiceAliases = { "apa", "aapa", "appah", "oppa", "aba", "abba" },
		Description = "Teleport to the spot you point at.",
		Kind = "Teleport",
		Cooldown = 4, -- seconds (counted from the cast)
		Range = 60, -- studs
		Color = Color3.fromRGB(120, 70, 220), -- HUD colour
		-- Teleport effect: the body comes apart piece by piece, then is rebuilt at the target.
		DeconstructTime = 1.3, -- seconds to pull the body in
		ReconstructTime = 1.1, -- seconds to rebuild it at the destination
	},

	deletrius = {
		Id = "deletrius",
		DisplayName = "Deletrius",
		Incantation = "deletrius",
		VoiceAliases = { "deletrious", "deleterious", "delitrius", "deletreus", "deletrios", "deletrus" },
		Description = "Turns whoever it hits to dust.",
		Kind = "Kill",
		CanClash = true, -- can collide with other spells and start a beam struggle
		Cooldown = 8, -- seconds
		Range = 80, -- studs
		HitRadius = 1, -- studs; how forgiving the aim is
		DustTime = 1.5, -- seconds for the body to crumble away
		Color = Color3.fromRGB(170, 60, 255),
	},

	incendio = {
		Id = "incendio",
		DisplayName = "Incendio",
		Incantation = "incendio",
		VoiceAliases = { "insendio", "incendo", "incendia", "encendio", "intendio", "incendiyo" },
		Description = "Hurls a fireball that sets things alight.",
		Kind = "Fireball",
		CanClash = true, -- can collide with other spells and start a beam struggle
		Cooldown = 2.5, -- seconds
		Range = 120, -- studs the fireball flies before fizzling out
		Speed = 110, -- studs per second
		Radius = 0.6, -- studs; size of the fireball for hitting things
		ImpactDamage = 20,
		BurnDamagePerSecond = 6,
		BurnTime = 4, -- seconds a person keeps burning
		PatchTime = 5, -- seconds a fire on the ground keeps burning
		PatchSize = 7, -- studs across
		Color = Color3.fromRGB(255, 130, 30),
	},

	glacius = {
		Id = "glacius",
		DisplayName = "Glacius",
		Incantation = "glacius",
		VoiceAliases = { "glacious", "glaseus", "glacias", "glatius", "glacier", "glacious" },
		Description = "Freezes whoever it hits in ice. Freezes water too.",
		Kind = "Freeze",
		CanClash = true, -- can collide with other spells and start a beam struggle
		Cooldown = 5, -- seconds
		Range = 100, -- studs
		Speed = 90, -- studs per second
		Radius = 0.5, -- studs; size of the shard for hitting things
		Damage = 10,
		FreezeTime = 3, -- seconds frozen
		IceSheetSize = 14, -- studs across, when it hits water
		IceSheetTime = 10, -- seconds before frozen water melts
		Color = Color3.fromRGB(150, 220, 255),
	},

	incarcerous = {
		Id = "incarcerous",
		DisplayName = "Incarcerous",
		Incantation = "incarcerous",
		VoiceAliases = { "incarcerus", "incarceros", "encarcerous", "incarcerate", "incarseris", "incarcerus" },
		Description = "Binds whoever it hits with ropes. They can't move or cast.",
		Kind = "Restrain",
		CanClash = true, -- can collide with other spells and start a beam struggle
		Cooldown = 6, -- seconds
		Range = 80, -- studs
		Speed = 80, -- studs per second
		Radius = 0.7, -- studs
		RestrainTime = 4, -- seconds bound
		Color = Color3.fromRGB(190, 140, 80),
	},

	aguamenti = {
		Id = "aguamenti",
		DisplayName = "Aguamenti",
		Incantation = "aguamenti",
		VoiceAliases = { "aquamenti", "aguamente", "agwamenti", "aguamenty", "aquamente", "agua" },
		Description = "A jet of water that pushes people back and puts out fire.",
		Kind = "WaterJet",
		CanClash = true, -- can collide with other spells and start a beam struggle
		Cooldown = 3, -- seconds
		Range = 40, -- studs
		JetRadius = 1.2, -- studs; how wide the jet is for hitting things
		JetTime = 0.6, -- seconds the jet is visible
		Damage = 5,
		Knockback = 60, -- studs per second, sideways
		Lift = 25, -- studs per second, upward
		Color = Color3.fromRGB(80, 170, 255),
	},

	bombarda = {
		Id = "bombarda",
		DisplayName = "Bombarda",
		Incantation = "bombarda",
		VoiceAliases = { "bombada", "bambarda", "bombardo", "bombard", "bomb arda", "bombardi" },
		Description = "A blast that explodes where it lands. Careful up close.",
		Kind = "Explosion",
		CanClash = true, -- can collide with other spells and start a beam struggle
		Cooldown = 6, -- seconds
		Range = 120, -- studs; it explodes at the end of its range if it hits nothing
		Speed = 100, -- studs per second
		Radius = 0.6, -- studs
		BlastRadius = 14, -- studs
		BlastDamage = 60, -- at the centre; less further out
		Knockback = 70, -- studs per second, sideways, at the centre
		Lift = 35, -- studs per second, upward, at the centre
		Color = Color3.fromRGB(255, 170, 60),
	},
}

-- Duelling rules shared by every spell.
SpellBook.Combat = {
	CritChance = 0.1, -- chance any hit is critical (head hits always are)
	CritMultiplier = 1.75, -- damage on a critical
	CritDurationMultiplier = 1.5, -- freezes and bindings last this much longer on a critical
	ClashMargin = 1.5, -- extra studs of leeway for two spells to count as colliding
	Struggle = {
		MaxDistance = 120, -- studs between the two casters
		FacingDot = 0.8, -- how directly each caster must be aiming at the other (1 = exactly)
		Tick = 0.1, -- seconds between updates
		PushPerClick = 0.025, -- how far one extra click moves the meeting point (whole beam = 1)
		MaxClicksPerTick = 2, -- caps clicking at 20 per second
		WinAt = 0.92, -- meeting point this close to a wand = that caster loses
		MaxTime = 12, -- seconds before it's a draw
		DrawDamage = 10, -- each caster takes this on a draw...
		DrawKnockback = 50, -- ...and is thrown back this hard
	},
}

-- Lowercase, letters and spaces only, single spaces, trimmed.
function SpellBook.normalize(text)
	local s = string.lower(text)
	s = (string.gsub(s, "[^%a%s]", ""))
	s = (string.gsub(s, "%s+", " "))
	return (string.match(s, "^%s*(.-)%s*$"))
end

-- Typed chat: the whole message must be the incantation ("Appa!" works, "i like appa" doesn't).
function SpellBook.matchTyped(text)
	local normalized = SpellBook.normalize(text)
	for id, spell in SpellBook.Spells do
		if normalized == spell.Incantation then
			return id
		end
	end
	return nil
end

-- Speech: any spoken word can be the incantation or one of its aliases.
function SpellBook.matchSpoken(text)
	local normalized = SpellBook.normalize(text)
	local compact = (string.gsub(normalized, " ", ""))
	for id, spell in SpellBook.Spells do
		if compact == spell.Incantation then
			return id
		end
		for word in string.gmatch(normalized, "%a+") do
			if word == spell.Incantation or table.find(spell.VoiceAliases, word) then
				return id
			end
		end
	end
	return nil
end

return SpellBook
