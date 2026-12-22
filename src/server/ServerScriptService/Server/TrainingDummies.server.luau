-- TrainingDummies: any model tagged "TrainingDummy" comes back a few seconds after it dies,
-- in the same place, so spells can be tested over and over.
local CollectionService = game:GetService("CollectionService")

local RESPAWN_DELAY = 3 -- seconds

local function watch(dummy: Model)
	local humanoid = dummy:FindFirstChildOfClass("Humanoid")
	if not humanoid or dummy:GetAttribute("Watched") then
		return
	end
	dummy:SetAttribute("Watched", true)
	-- Fresh copy taken while it's alive, kept outside the world until needed.
	local template = dummy:Clone()
	template:SetAttribute("Watched", nil)
	local parent = dummy.Parent
	humanoid.Died:Connect(function()
		task.wait(RESPAWN_DELAY)
		dummy:Destroy()
		local fresh = template:Clone()
		fresh.Parent = parent
		watch(fresh)
	end)
end

for _, dummy in CollectionService:GetTagged("TrainingDummy") do
	watch(dummy)
end
CollectionService:GetInstanceAddedSignal("TrainingDummy"):Connect(watch)
