-- WandStands: any model tagged "WandStand" gives the player a wand when its ProximityPrompt is used.
-- The stand's "WandName" attribute picks which Tool from ServerStorage.Wands it gives, and a copy
-- of that wand floats above the stand as a display.
-- To add a wand design: put a Tool in ServerStorage.Wands (tagged "Wand", with a Handle and an
-- Attachment named "Tip" at the tip), then set a stand's WandName to the Tool's name.
-- One wand per player. Wands are lost on death, so players grab a new one after respawning.
local ServerStorage = game:GetService("ServerStorage")
local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SpellBook = require(ReplicatedStorage:WaitForChild("Magic"):WaitForChild("SpellBook"))
local wandsFolder = ServerStorage:WaitForChild("Wands")

local DISPLAY_HEIGHT = 2.2 -- studs above the top of the pedestal

local function hasWand(player: Player): boolean
	for _, container in { player:FindFirstChildOfClass("Backpack"), player.Character } do
		for _, item in container:GetChildren() do
			if item:IsA("Tool") and item:HasTag(SpellBook.WAND_TAG) then
				return true
			end
		end
	end
	return false
end

-- An anchored, non-interactive copy of the wand's parts, floating above the pedestal.
local function buildDisplay(stand: Model, template: Tool, pedestal: BasePart)
	local display = Instance.new("Model")
	display.Name = "DisplayWand"
	for _, child in template:GetChildren() do
		if not child:IsA("LuaSourceContainer") then
			child:Clone().Parent = display
		end
	end
	for _, d in display:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.CanTouch = false
			d.CanQuery = false
		end
	end
	local handle = display:FindFirstChild("Handle")
	if handle then
		display.PrimaryPart = handle
	end
	local top = pedestal.CFrame * CFrame.new(0, pedestal.Size.Y / 2 + DISPLAY_HEIGHT, 0)
	-- The Grip frame's forward axis runs along the wand, so this lays it flat, turned and tipped up a little.
	if handle then
		display:PivotTo(top * CFrame.Angles(0, math.rad(45), 0) * CFrame.Angles(math.rad(12), 0, 0) * template.Grip:Inverse())
	end
	-- Re-centre on the pedestal (the pivot may be at one end of the wand).
	local cf = display:GetBoundingBox()
	display:PivotTo(display:GetPivot() + (top.Position - cf.Position))
	local tip = display:FindFirstChild("Tip", true)
	if tip and tip:IsA("Attachment") then
		local light = Instance.new("PointLight")
		light.Color = Color3.fromRGB(255, 220, 170)
		light.Range = 8
		light.Brightness = 1
		light.Parent = tip
	end
	display.Parent = stand
end

local function setupStand(stand: Instance)
	local prompt = stand:FindFirstChildWhichIsA("ProximityPrompt", true)
	local pedestal = stand:FindFirstChild("Pedestal")
	local wandName = stand:GetAttribute("WandName")
	local template = typeof(wandName) == "string" and wandsFolder:FindFirstChild(wandName)
	if not prompt or not pedestal or not template then
		warn("WandStand is missing a ProximityPrompt, Pedestal or valid WandName:", stand:GetFullName())
		return
	end
	prompt.ObjectText = template.Name
	buildDisplay(stand, template, pedestal)

	prompt.Triggered:Connect(function(player: Player)
		local character = player.Character
		local backpack = player:FindFirstChildOfClass("Backpack")
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")
		if not backpack or not humanoid or humanoid.Health <= 0 or hasWand(player) then
			return
		end
		local wand = template:Clone()
		wand.Parent = backpack
		humanoid:EquipTool(wand)
	end)
end

for _, stand in CollectionService:GetTagged("WandStand") do
	setupStand(stand)
end
CollectionService:GetInstanceAddedSignal("WandStand"):Connect(setupStand)
