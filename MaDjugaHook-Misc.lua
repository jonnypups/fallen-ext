-- Shared movement controls; loaded in every game, independently of Rivals.
local Root = getgenv().MaDjugaHook
if not Root or Root.Misc then return end
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Input = game:GetService("UserInputService")
local Player = Players.LocalPlayer
local function Defaults()
	return { SpeedEnabled = false, Speed = 24, FlyEnabled = false, FlySpeed = 40,
		SpeedKey = "", FlyKey = "" }
end
local State = { Settings = Defaults(), Functions = {} }
Root.Misc = State
local ActiveHumanoid, SavedSpeed, AppliedSpeed
local FlyRoot, Attachment, Velocity
local Connections = {}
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
		return
	end
	local Settings = State.Settings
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
function State.Functions:SyncState()
	if not State.Settings.SpeedEnabled then StopSpeed() end
	if not State.Settings.FlyEnabled then StopFly() end
end
function State.Functions:ResetSettings()
	StopSpeed()
	StopFly()
	State.Settings = Defaults()
end
function State.Functions:Exit()
	for _, Connection in pairs(Connections) do Connection:Disconnect() end
	StopSpeed()
	StopFly()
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
	for _, Name in ipairs({ "Speed", "Fly" }) do
		if State.Functions:Matches(State.Settings[Name .. "Key"], Event) then
			State.Settings[Name .. "Enabled"] = not State.Settings[Name .. "Enabled"]
			State.Functions:SyncState()
			if Root.SyncUI then pcall(Root.SyncUI) end
		end
	end
end)
Connections.Step = RunService.Heartbeat:Connect(function()
	local Ok, Error = pcall(Step)
	if not Ok then
		StopSpeed()
		StopFly()
		State.Settings.SpeedEnabled, State.Settings.FlyEnabled = false, false
		warn("[MaDjugaHook/Misc] " .. tostring(Error))
	end
end)
