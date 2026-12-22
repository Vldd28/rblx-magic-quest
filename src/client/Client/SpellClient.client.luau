-- SpellClient: readies spells from typed chat or speech, casts them on click, and draws the spell HUD.
-- The server (SpellService) re-checks everything, so this script only asks.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TextChatService = game:GetService("TextChatService")
local VoiceChatService = game:GetService("VoiceChatService")
local UserInputService = game:GetService("UserInputService")
local CollectionService = game:GetService("CollectionService")
local RunService = game:GetService("RunService")

local Magic = ReplicatedStorage:WaitForChild("Magic")
local SpellBook = require(Magic:WaitForChild("SpellBook"))
local Remotes = Magic:WaitForChild("Remotes")

local player = Players.LocalPlayer

local function getEquippedWand(): Tool?
	local character = player.Character
	if not character then
		return nil
	end
	for _, child in character:GetChildren() do
		if child:IsA("Tool") and child:HasTag(SpellBook.WAND_TAG) then
			return child
		end
	end
	return nil
end

----------------------------------------------------------------- HUD
local gui = Instance.new("ScreenGui")
gui.Name = "SpellHUD"
gui.ResetOnSpawn = false
gui.Parent = player:WaitForChild("PlayerGui")

local panel = Instance.new("Frame")
panel.AnchorPoint = Vector2.new(0.5, 1)
panel.Position = UDim2.new(0.5, 0, 1, -90)
panel.Size = UDim2.fromOffset(300, 54)
panel.BackgroundColor3 = Color3.fromRGB(20, 16, 30)
panel.BackgroundTransparency = 0.25
panel.Visible = false
panel.Parent = gui
Instance.new("UICorner", panel).CornerRadius = UDim.new(0, 10)
local stroke = Instance.new("UIStroke")
stroke.Thickness = 2
stroke.Parent = panel

local title = Instance.new("TextLabel")
title.BackgroundTransparency = 1
title.Position = UDim2.fromOffset(12, 6)
title.Size = UDim2.new(1, -24, 0, 24)
title.Font = Enum.Font.Fantasy
title.TextSize = 22
title.TextXAlignment = Enum.TextXAlignment.Left
title.TextColor3 = Color3.new(1, 1, 1)
title.Parent = panel

local subtitle = Instance.new("TextLabel")
subtitle.BackgroundTransparency = 1
subtitle.Position = UDim2.fromOffset(12, 30)
subtitle.Size = UDim2.new(1, -24, 0, 16)
subtitle.Font = Enum.Font.Gotham
subtitle.TextSize = 13
subtitle.TextXAlignment = Enum.TextXAlignment.Left
subtitle.TextColor3 = Color3.fromRGB(200, 195, 220)
subtitle.Parent = panel

local barBack = Instance.new("Frame")
barBack.AnchorPoint = Vector2.new(0, 1)
barBack.Position = UDim2.new(0, 10, 1, -4)
barBack.Size = UDim2.new(1, -20, 0, 3)
barBack.BackgroundColor3 = Color3.fromRGB(60, 55, 75)
barBack.BorderSizePixel = 0
barBack.Parent = panel
local bar = Instance.new("Frame")
bar.BorderSizePixel = 0
bar.Size = UDim2.fromScale(1, 1)
bar.Parent = barBack

local mic = Instance.new("TextLabel")
mic.BackgroundTransparency = 1
mic.AnchorPoint = Vector2.new(1, 0)
mic.Position = UDim2.new(1, -10, 0, 8)
mic.Size = UDim2.fromOffset(80, 16)
mic.Font = Enum.Font.GothamBold
mic.TextSize = 12
mic.TextXAlignment = Enum.TextXAlignment.Right
mic.Visible = false
mic.Parent = panel

local hint = Instance.new("TextLabel")
hint.AnchorPoint = Vector2.new(0.5, 1)
hint.Position = UDim2.new(0.5, 0, 1, -150)
hint.Size = UDim2.fromOffset(400, 24)
hint.BackgroundTransparency = 1
hint.Font = Enum.Font.GothamMedium
hint.TextSize = 16
hint.TextColor3 = Color3.fromRGB(255, 220, 150)
hint.TextStrokeTransparency = 0.4
hint.TextTransparency = 1
hint.Parent = gui

local hintUntil = 0
local function showHint(text: string)
	hint.Text = text
	hintUntil = os.clock() + 2.5
end

----------------------------------------------------------------- Readying spells
local function tryReady(spellId: string)
	if not getEquippedWand() then
		showHint("You need a wand in hand to cast spells.")
		return
	end
	Remotes.ReadySpell:FireServer(spellId)
end

-- Typed: the message still goes to chat as normal, so everyone sees the incantation.
TextChatService.SendingMessage:Connect(function(message: TextChatMessage)
	local spellId = SpellBook.matchTyped(message.Text)
	if spellId then
		tryReady(spellId)
	end
end)

-- Spoken: only for voice-enabled players. Listening is switched on only while a wand is held.
local speechToText: AudioSpeechToText? = nil
task.spawn(function()
	local ok, voiceEnabled = pcall(function()
		return VoiceChatService:IsVoiceEnabledForUserIdAsync(player.UserId)
	end)
	if not ok or not voiceEnabled then
		return
	end
	-- Use the microphone input Roblox makes for voice chat, so the player's mute button still applies.
	local input = player:FindFirstChildOfClass("AudioDeviceInput")
	while not input do
		player.ChildAdded:Wait()
		input = player:FindFirstChildOfClass("AudioDeviceInput")
	end
	local stt = Instance.new("AudioSpeechToText")
	stt.Name = "SpellListener"
	stt.Enabled = false
	stt.Parent = player
	local wire = Instance.new("Wire")
	wire.SourceInstance = input
	wire.TargetInstance = stt
	wire.Parent = stt
	stt:GetPropertyChangedSignal("Text"):Connect(function()
		local text = stt.Text
		if text == "" then
			return
		end
		local spellId = SpellBook.matchSpoken(text)
		if spellId then
			tryReady(spellId)
		end
		stt.Text = ""
	end)
	speechToText = stt
end)

----------------------------------------------------------------- Casting
local function getAimPoint(): Vector3
	local camera = workspace.CurrentCamera
	local mouse = UserInputService:GetMouseLocation()
	local ray = camera:ViewportPointToRay(mouse.X, mouse.Y)
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { player.Character }
	local hit = workspace:Raycast(ray.Origin, ray.Direction * 1000, params)
	return if hit then hit.Position else ray.Origin + ray.Direction * 1000
end

local hooked = setmetatable({}, { __mode = "k" })
local function hookWand(tool: Instance)
	if not tool:IsA("Tool") or hooked[tool] then
		return
	end
	hooked[tool] = true
	-- Activated fires only for the local player's own equipped tool (click, tap or trigger).
	tool.Activated:Connect(function()
		-- In a beam struggle every click pushes instead of casting.
		if player:GetAttribute("StruggleId") then
			Remotes.StruggleInput:FireServer()
			return
		end
		local spellId = player:GetAttribute("ReadiedSpell")
		if not spellId then
			showHint("Say or type a spell first, e.g. \"appa\".")
			return
		end
		local readyAt = player:GetAttribute("Cooldown_" .. spellId) or 0
		if workspace:GetServerTimeNow() < readyAt then
			return
		end
		Remotes.CastSpell:FireServer(getAimPoint())
	end)
end
for _, tool in CollectionService:GetTagged(SpellBook.WAND_TAG) do
	hookWand(tool)
end
CollectionService:GetInstanceAddedSignal(SpellBook.WAND_TAG):Connect(hookWand)

----------------------------------------------------------------- HUD update
RunService.RenderStepped:Connect(function()
	local wand = getEquippedWand()
	panel.Visible = wand ~= nil
	if speechToText then
		speechToText.Enabled = wand ~= nil
		mic.Visible = wand ~= nil
		mic.Text = if speechToText.VoiceDetected then "● listening" else "mic on"
		mic.TextColor3 = if speechToText.VoiceDetected then Color3.fromRGB(255, 120, 120) else Color3.fromRGB(150, 145, 170)
	end

	hint.TextTransparency = if os.clock() < hintUntil then 0 else math.min(1, hint.TextTransparency + 0.05)

	if not wand then
		return
	end
	local spellId = player:GetAttribute("ReadiedSpell")
	local spell = spellId and SpellBook.Spells[spellId]
	if not spell then
		title.Text = "No spell readied"
		subtitle.Text = "Say or type an incantation"
		stroke.Color = Color3.fromRGB(90, 85, 110)
		bar.Size = UDim2.fromScale(0, 1)
		return
	end
	stroke.Color = spell.Color
	bar.BackgroundColor3 = spell.Color
	local remaining = (player:GetAttribute("Cooldown_" .. spellId) or 0) - workspace:GetServerTimeNow()
	if remaining > 0 then
		title.Text = spell.DisplayName .. string.format("  ·  %.1fs", remaining)
		bar.Size = UDim2.fromScale(1 - remaining / spell.Cooldown, 1)
	else
		title.Text = spell.DisplayName .. "  ·  ready"
		bar.Size = UDim2.fromScale(1, 1)
	end
	subtitle.Text = spell.Description .. "  Click to cast."
end)
