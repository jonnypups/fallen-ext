-- Shared movement controls; loaded in every game, independently of Rivals.
local Root = getgenv().MaDjugaHook
if not Root or Root.Misc then return end
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Input = game:GetService("UserInputService")
local Player = Players.LocalPlayer
local function Defaults()
	return { SpeedEnabled = false, Speed = 24, FlyEnabled = false, FlySpeed = 40,
		SpeedKey = "", FlyKey = "", NoclipEnabled = false, NoclipKey = "" }
end
local State = { Settings = Defaults(), Functions = {} }
Root.Misc = State
local ActiveHumanoid, SavedSpeed, AppliedSpeed
local FlyRoot, Attachment, Velocity
local Connections = {}
local CollisionParts = {}
local CollisionCharacter
local function StopNoclip()
	for Part, Value in pairs(CollisionParts) do
		if Part.Parent then Part.CanCollide = Value end
	end
	CollisionParts, CollisionCharacter = {}, nil
end
local function UpdateNoclip(Character)
	if CollisionCharacter ~= Character then StopNoclip() end
	CollisionCharacter = Character
	for _, Part in ipairs(Character:GetDescendants()) do
		if Part:IsA("BasePart") then
			if CollisionParts[Part] == nil then CollisionParts[Part] = Part.CanCollide end
			Part.CanCollide = false
		end
	end
end
local function Number(Value, Default, Low, High)
	local N = tonumber(Value)
	if not N or N ~= N then return Default end
	return math.clamp(N, Low, High)
end
local function StopSpeed()
	if ActiveHumanoid and ActiveHumanoid.Parent and SavedSpeed ~= nil
		and ActiveHumanoid.WalkSpeed == AppliedSpeed then
		ActiveHumanoid.WalkSpeed = SavedSpeed
	end
	ActiveHumanoid, SavedSpeed, AppliedSpeed = nil, nil, nil
end
local function StopFly()
	if Velocity then Velocity:Destroy() end
	if Attachment then Attachment:Destroy() end
	FlyRoot, Attachment, Velocity = nil, nil, nil
end
local function Down(Key)
	return Input:IsKeyDown(Key) and 1 or 0
end
local function Step()
	local Character = Player.Character
	local Humanoid = Character and Character:FindFirstChildOfClass("Humanoid")
	local Part = Character and Character:FindFirstChild("HumanoidRootPart")
	if not Humanoid or Humanoid.Health <= 0 or not Part or not Part:IsA("BasePart") then
		StopSpeed()
		StopFly()
		StopNoclip()
		return
	end
	local Settings = State.Settings
	if Settings.NoclipEnabled then UpdateNoclip(Character) else StopNoclip() end
	if Settings.SpeedEnabled then
		if ActiveHumanoid ~= Humanoid then
			StopSpeed()
			ActiveHumanoid, SavedSpeed = Humanoid, Humanoid.WalkSpeed
		elseif AppliedSpeed and Humanoid.WalkSpeed ~= AppliedSpeed then
			-- Preserve a new server/game baseline when this override is disabled.
			SavedSpeed = Humanoid.WalkSpeed
		end
		AppliedSpeed = Number(Settings.Speed, 24, 1, 150)
		Humanoid.WalkSpeed = AppliedSpeed
		if not Settings.FlyEnabled and not Part.Anchored and not Humanoid.Sit and not Input:GetFocusedTextBox() then
			local Direction = Humanoid.MoveDirection
			if Direction.Magnitude < 0.001 and workspace.CurrentCamera then
				local Camera = workspace.CurrentCamera.CFrame
				Direction = Camera.RightVector * (Down(Enum.KeyCode.D) - Down(Enum.KeyCode.A))
					+ Camera.LookVector * (Down(Enum.KeyCode.W) - Down(Enum.KeyCode.S))
			end
			local Horizontal = Vector3.new(Direction.X, 0, Direction.Z)
			if Horizontal.Magnitude > 0.001 then
				local Target = Horizontal.Unit * AppliedSpeed
				Part.AssemblyLinearVelocity = Vector3.new(Target.X, Part.AssemblyLinearVelocity.Y, Target.Z)
			end
		end
	else
		StopSpeed()
	end
	if not Settings.FlyEnabled or Part.Anchored or Humanoid.Sit then
		StopFly()
		return
	end
	if FlyRoot ~= Part or not Velocity or not Velocity.Parent then
		StopFly()
		FlyRoot = Part
		Attachment = Instance.new("Attachment")
		Attachment.Name = "MaDjugaHook_FlyAttachment"
		Attachment.Parent = Part
		Velocity = Instance.new("LinearVelocity")
		Velocity.Name = "MaDjugaHook_FlyVelocity"
		Velocity.Attachment0 = Attachment
		Velocity.RelativeTo = Enum.ActuatorRelativeTo.World
		Velocity.VelocityConstraintMode = Enum.VelocityConstraintMode.Vector
		Velocity.ForceLimitsEnabled = false
		Velocity.VectorVelocity = Vector3.zero
		Velocity.Parent = Part
	end
	local Direction = Vector3.zero
	local Camera = workspace.CurrentCamera
	if Camera and not Input:GetFocusedTextBox() then
		local X = Down(Enum.KeyCode.D) - Down(Enum.KeyCode.A)
		local Z = Down(Enum.KeyCode.W) - Down(Enum.KeyCode.S)
		local Y = Down(Enum.KeyCode.Space) - math.max(Down(Enum.KeyCode.LeftControl), Down(Enum.KeyCode.RightControl))
		Direction = Camera.CFrame.RightVector * X + Camera.CFrame.LookVector * Z + Vector3.yAxis * Y
		if Input.TouchEnabled and not Input.KeyboardEnabled then
			Direction = Humanoid.MoveDirection
		end
		if Direction.Magnitude > 1 then Direction = Direction.Unit end
	end
	Velocity.VectorVelocity = Direction * Number(Settings.FlySpeed, 40, 1, 150)
end
function State.Functions:SaveSettings()
	local Configs = Root.Configs
	if Configs and Configs.Functions and Configs.Functions.AutoTick then
		local Ok, Error = pcall(Configs.Functions.AutoTick, Configs.Functions)
		if not Ok then warn("[Misc save] " .. tostring(Error)) end
	end
end
function State.Functions:SyncState()
	if not State.Settings.NoclipEnabled then StopNoclip() end
	if not State.Settings.SpeedEnabled then StopSpeed() end
	if not State.Settings.FlyEnabled then StopFly() end
	State.Functions:SaveSettings()
end
function State.Functions:ResetSettings()
	StopSpeed()
	StopFly()
	StopNoclip()
	State.Settings = Defaults()
	State.Functions:SaveSettings()
end
function State.Functions:Exit()
	State.Functions:SaveSettings()
	for _, Connection in pairs(Connections) do Connection:Disconnect() end
	StopSpeed()
	StopFly()
	StopNoclip()
	if Root.Misc == State then Root.Misc = nil end
end
local Aliases = { MouseButton4 = "F13", MouseButton5 = "F14" }
function State.Functions:Matches(Key, Event)
	if type(Key) ~= "string" or Key == "" then return false end
	Key = Aliases[Key] or Key
	return Event.KeyCode.Name == Key or Event.UserInputType.Name == Key
end
Connections.Input = Input.InputBegan:Connect(function(Event)
	if Input:GetFocusedTextBox() or (Root.Bind and Root.Bind.IsCapturing and Root.Bind.IsCapturing()) then return end
	for _, Name in ipairs({ "Speed", "Fly", "Noclip" }) do
		if State.Functions:Matches(State.Settings[Name .. "Key"], Event) then
			State.Settings[Name .. "Enabled"] = not State.Settings[Name .. "Enabled"]
			State.Functions:SyncState()
			if Root.SyncUI then pcall(Root.SyncUI) end
		end
	end
end)
Connections.Step = RunService.PreSimulation:Connect(function()
	local Ok, Error = pcall(Step)
	if not Ok then
		StopSpeed()
		StopFly()
		StopNoclip()
		State.Settings.SpeedEnabled, State.Settings.FlyEnabled, State.Settings.NoclipEnabled = false, false, false
		warn("[MaDjugaHook/Misc] " .. tostring(Error))
	end
end)
