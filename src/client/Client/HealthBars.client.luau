-- HealthBars: name and health bar over every other player and training dummy, plus your own
-- health bar at the bottom-left of the screen. Replaces Roblox's default name/health display.
local Players = game:GetService("Players")
local CollectionService = game:GetService("CollectionService")
local TweenService = game:GetService("TweenService")

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

local function healthColor(fraction: number): Color3
	-- green when healthy, through yellow, to red when low
	if fraction > 0.5 then
		return Color3.fromRGB(255, 220, 60):Lerp(Color3.fromRGB(80, 220, 100), (fraction - 0.5) * 2)
	end
	return Color3.fromRGB(230, 60, 50):Lerp(Color3.fromRGB(255, 220, 60), fraction * 2)
end

----------------------------------------------------------------- Bars over other characters
local function attachBar(model: Model, displayName: string)
	local humanoid = model:WaitForChild("Humanoid", 10) :: Humanoid?
	local head = model:WaitForChild("Head", 10) :: BasePart?
	if not humanoid or not head or not model.Parent then
		return
	end
	-- Hide Roblox's own name and health display for this character (on this screen only).
	humanoid.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
	humanoid.HealthDisplayType = Enum.HumanoidHealthDisplayType.AlwaysOff

	local billboard = Instance.new("BillboardGui")
	billboard.Name = "HealthBar_" .. model.Name
	billboard.Adornee = head
	billboard.Size = UDim2.new(4, 0, 0.9, 0)
	billboard.StudsOffset = Vector3.new(0, 2.3, 0)
	billboard.MaxDistance = 120
	billboard.LightInfluence = 0
	billboard.ResetOnSpawn = false

	local name = Instance.new("TextLabel")
	name.BackgroundTransparency = 1
	name.Size = UDim2.fromScale(1, 0.55)
	name.Font = Enum.Font.GothamBold
	name.TextScaled = true
	name.TextColor3 = Color3.new(1, 1, 1)
	name.TextStrokeTransparency = 0.4
	name.Text = displayName
	name.Parent = billboard

	local back = Instance.new("Frame")
	back.Position = UDim2.fromScale(0.1, 0.65)
	back.Size = UDim2.fromScale(0.8, 0.3)
	back.BackgroundColor3 = Color3.fromRGB(30, 25, 35)
	back.BorderSizePixel = 0
	back.Parent = billboard
	Instance.new("UICorner", back).CornerRadius = UDim.new(1, 0)
	local fill = Instance.new("Frame")
	fill.BorderSizePixel = 0
	fill.Parent = back
	Instance.new("UICorner", fill).CornerRadius = UDim.new(1, 0)

	local function update()
		local fraction = math.clamp(humanoid.Health / math.max(humanoid.MaxHealth, 1), 0, 1)
		TweenService:Create(fill, TweenInfo.new(0.15), { Size = UDim2.fromScale(fraction, 1) }):Play()
		fill.BackgroundColor3 = healthColor(fraction)
		billboard.Enabled = humanoid.Health > 0
	end
	update()
	humanoid.HealthChanged:Connect(update)
	billboard.Parent = playerGui
	model.AncestryChanged:Connect(function()
		if not model:IsDescendantOf(workspace) then
			billboard:Destroy()
		end
	end)
end

local function watchPlayer(other: Player)
	if other == player then
		return
	end
	other.CharacterAdded:Connect(function(character)
		attachBar(character, other.DisplayName)
	end)
	if other.Character then
		task.spawn(attachBar, other.Character, other.DisplayName)
	end
end
for _, other in Players:GetPlayers() do
	watchPlayer(other)
end
Players.PlayerAdded:Connect(watchPlayer)

local function watchDummy(dummy: Instance)
	if dummy:IsA("Model") then
		local humanoid = dummy:FindFirstChildOfClass("Humanoid")
		task.spawn(attachBar, dummy, if humanoid and humanoid.DisplayName ~= "" then humanoid.DisplayName else dummy.Name)
	end
end
for _, dummy in CollectionService:GetTagged("TrainingDummy") do
	watchDummy(dummy)
end
CollectionService:GetInstanceAddedSignal("TrainingDummy"):Connect(watchDummy)

----------------------------------------------------------------- Your own health
-- Roblox's built-in health bar would duplicate this one.
pcall(function()
	game:GetService("StarterGui"):SetCoreGuiEnabled(Enum.CoreGuiType.Health, false)
end)
local hud = Instance.new("ScreenGui")
hud.Name = "MyHealth"
hud.ResetOnSpawn = false
hud.Parent = playerGui

local panel = Instance.new("Frame")
panel.AnchorPoint = Vector2.new(0, 1)
panel.Position = UDim2.new(0, 20, 1, -24)
panel.Size = UDim2.fromOffset(260, 30)
panel.BackgroundColor3 = Color3.fromRGB(20, 16, 30)
panel.BackgroundTransparency = 0.25
panel.Parent = hud
Instance.new("UICorner", panel).CornerRadius = UDim.new(0, 8)
local myFill = Instance.new("Frame")
myFill.Position = UDim2.fromOffset(4, 4)
myFill.Size = UDim2.new(1, -8, 1, -8)
myFill.BorderSizePixel = 0
myFill.Parent = panel
Instance.new("UICorner", myFill).CornerRadius = UDim.new(0, 6)
local myText = Instance.new("TextLabel")
myText.BackgroundTransparency = 1
myText.Size = UDim2.fromScale(1, 1)
myText.Font = Enum.Font.GothamBlack
myText.TextSize = 15
myText.TextColor3 = Color3.new(1, 1, 1)
myText.TextStrokeTransparency = 0.3
myText.Parent = panel

local function trackSelf(character: Model)
	local humanoid = character:WaitForChild("Humanoid") :: Humanoid
	local function update()
		local fraction = math.clamp(humanoid.Health / math.max(humanoid.MaxHealth, 1), 0, 1)
		TweenService:Create(myFill, TweenInfo.new(0.15), { Size = UDim2.new(fraction, -8 * fraction, 1, -8) }):Play()
		myFill.BackgroundColor3 = healthColor(fraction)
		myText.Text = string.format("%d / %d", math.ceil(humanoid.Health), humanoid.MaxHealth)
	end
	update()
	humanoid.HealthChanged:Connect(update)
end
player.CharacterAdded:Connect(trackSelf)
if player.Character then
	task.spawn(trackSelf, player.Character)
end
