--[[
	MaDjugaHook - единый файл для экзекутора

	Aimbot (Mouse Aim / Silent Aim / Prediction)
	+ Wall Hack
	+ Rivals Wall Penetration (только в игре Rivals)
	+ Configs (автосохранение настроек и именованные конфиги).
]]

--// Диагностика

local function Notify(Title, Text, Duration)
	pcall(function()
		game:GetService("StarterGui"):SetCore("SendNotification", {
			Title = Title,
			Text = tostring(Text),
			Duration = Duration or 6
		})
	end)
end

if not getgenv then
	error("MaDjugaHook: экзекутор не поддерживает getgenv()")
end

if not loadstring then
	error("MaDjugaHook: экзекутор не поддерживает loadstring()")
end

local function CleanupExisting()
	local Current = getgenv().MaDjugaHook
	if not Current then
		return
	end

	-- Повторный запуск: полностью выгружаем прошлый экземпляр (UI, хуки, конфиги),
	-- затем запускаемся заново. Так двойная инъекция не ломает и не крашит игру.
	if Current.Loaded and type(Current.Shutdown) == "function" then
		pcall(Current.Shutdown)
	end

	if getgenv().MaDjugaHook == Current then
		pcall(function()
			if Current.Configs and Current.Configs.Functions and Current.Configs.Functions.Stop then
				Current.Configs.Functions:Stop()
			end
		end)
		pcall(function()
			if Current.Aimbot and Current.Aimbot.Functions and Current.Aimbot.Functions.Exit then
				Current.Aimbot.Functions:Exit()
			end
		end)
		pcall(function()
			if Current.WallHack and Current.WallHack.Functions and Current.WallHack.Functions.Exit then
				Current.WallHack.Functions:Exit()
			end
		end)
		pcall(function()
			if Current.Rivals and Current.Rivals.Functions and Current.Rivals.Functions.Exit then
				Current.Rivals.Functions:Exit()
			end
		end)
		getgenv().MaDjugaHook = nil
	end
end

Notify("MaDjugaHook", "Запуск...", 4)

-- Если прошлый запуск упал на середине или скрипт запущен повторно — чистим старый экземпляр
CleanupExisting()

local MaDjugaHookModules = {}

MaDjugaHookModules.Aimbot = [===[
--[[

	MaDjugaHook - Aimbot

	- лок сбрасывается сразу: отпустил триггер / выключил аимбот / цель умерла,
	  респавнится, ушла за экран или из FOV, спряталась за стену, сменилась команда;
	- цель перевыбирается каждый кадр (ближайшая к прицелу), поэтому аимбот
	  не залипает на одном игроке и корректно переключается;
	- все обращения к Character/Humanoid/Part проверяются, нет ошибок в
	  рендер-колбэке, из-за которых лок оставался навсегда;
	- камера обновляется в BindToRenderStep с приоритетом выше стандартной
	  камеры (Camera + 1), иначе Roblox перезаписывает CFrame камеры каждый кадр;
	- чувствительность мыши сохраняется на время лока и восстанавливается
	  при любом разлоке (включая Exit и Restart);
	- Restart не теряет Typing-соединения и не запоминает 0 как
	  OriginalSensitivity;
	- плавность (Sensitivity) сделана через Lerp CFrame, без TweenService.

]]

--// Cache

local getgenv, next, setmetatable, ipairs, pcall = getgenv, next, setmetatable, ipairs, pcall
local Vector2new, CFramenew, Color3fromRGB, Drawingnew = Vector2.new, CFrame.new, Color3.fromRGB, Drawing.new
local mousemoverel = mousemoverel or (Input and Input.MouseMove)

--// Launching checks

getgenv().MaDjugaHook = getgenv().MaDjugaHook or {}

if getgenv().MaDjugaHook.Aimbot then
	return
end

--// Services

local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Players = game:GetService("Players")
local LocalPlayer = Players.LocalPlayer

--// Defaults

local function DefaultTriggerKey()
	-- На тач-устройствах правой кнопки мыши нет: по умолчанию используем Touch
	local Success, InputService = pcall(function()
		return game:GetService("UserInputService")
	end)
	if Success and InputService and InputService.TouchEnabled and not InputService.MouseEnabled then
		return "Touch"
	end
	return "MouseButton2"
end

local function CreateDefaultSettings()
	return {
		Enabled = false,
		TeamCheck = false,
		AliveCheck = true,
		WallCheck = false,
		Sensitivity = 0, -- Время плавной доводки прицела (сек), 0 = мгновенно
		ThirdPerson = false, -- mousemoverel вместо CFrame (для третьего лица)
		ThirdPersonSensitivity = 3,
		MouseAim = false, -- вести прицел мышкой (mousemoverel), не трогая CFrame камеры
		SilentAim = false, -- сайлент-аим: камера не двигается, выстрел уходит в цель через хук ремоутов
		Prediction = false, -- упреждение по скорости цели
		PredictionSpeed = 500, -- скорость снаряда/пули (studs/s) для упреждения
		TriggerKey = DefaultTriggerKey(),
		Toggle = false,
		LockPart = "Head"
	}
end

local function CreateDefaultFOVSettings()
	return {
		Enabled = true,
		Visible = true,
		Amount = 150,
		Color = Color3fromRGB(255, 255, 255),
		LockedColor = Color3fromRGB(255, 70, 70),
		Transparency = 0.5,
		Sides = 60,
		Thickness = 1,
		Filled = false
	}
end

--// Environment

getgenv().MaDjugaHook.Aimbot = {
	Settings = CreateDefaultSettings(),
	FOVSettings = CreateDefaultFOVSettings(),
	FOVCircle = Drawingnew("Circle")
}

local Environment = getgenv().MaDjugaHook.Aimbot
local RenderBindingName = "MaDjugaHook_Aimbot_Render"
local ServiceConnections = {}
local PersistentConnections = {}

local Running = false -- Триггер зажат / включён toggle
local Typing = false -- Фокус в TextBox (не аимить во время ввода)
local SavedSensitivity = nil -- Сохранённая MouseDeltaSensitivity на время лока
local SilentHookOriginal = nil -- Оригинальный __namecall до хука Silent Aim
local SilentHookInstalled = false

--// Helpers

local function GetCamera()
	return workspace.CurrentCamera
end

local function DisconnectAll(Connections)
	for Key in next, Connections do
		local Connection = Connections[Key]
		if Connection and Connection.Disconnect then
			Connection:Disconnect()
		end
		Connections[Key] = nil
	end
end

local function GetEnumItem(EnumType, Name)
	local Success, Item = pcall(function()
		return EnumType[Name]
	end)
	if Success then
		return Item
	end
end

local function RestoreSensitivity()
	if SavedSensitivity ~= nil then
		UserInputService.MouseDeltaSensitivity = SavedSensitivity
		SavedSensitivity = nil
	end
end

local function SaveAndFreezeSensitivity()
	if SavedSensitivity == nil then
		SavedSensitivity = UserInputService.MouseDeltaSensitivity
	end
	UserInputService.MouseDeltaSensitivity = 0
end

local function CancelLock()
	Environment.Locked = nil
	Environment.LockedPart = nil
	Environment.SilentPoint = nil
	Environment.SilentPart = nil
	RestoreSensitivity()
end

--// Silent Aim hook

local function InstallSilentHook()
	if SilentHookInstalled then
		return true
	end

	if type(hookmetamethod) ~= "function" or type(getnamecallmethod) ~= "function" then
		return false
	end

	local Hook = function(Self, ...)
		local Method = getnamecallmethod()
		local Point = Environment.SilentPoint
		local Original = SilentHookOriginal

		if Point and Original and (Method == "FireServer" or Method == "InvokeServer" or Method == "Fire") then
			local IsCaller = false
			if type(checkcaller) == "function" then
				local OkCaller, Result = pcall(checkcaller)
				IsCaller = OkCaller and Result == true
			end

			if not IsCaller then
				local Camera = GetCamera()
				if Camera then
					local Saved = Camera.CFrame
					local Origin = Saved.Position
					local OkLook, Desired = pcall(CFramenew, Origin, Point)

					if OkLook and Desired then
						Camera.CFrame = Desired
					end

					local Results = table.pack(pcall(Original, Self, ...))
					Camera.CFrame = Saved

					if Results[1] then
						return table.unpack(Results, 2, Results.n)
					end
					return nil
				end
			end
		end

		if Original then
			return Original(Self, ...)
		end
	end

	if type(newcclosure) == "function" then
		local OkWrap, Wrapped = pcall(newcclosure, Hook)
		if OkWrap and Wrapped then
			Hook = Wrapped
		end
	end

	local Ok, Original = pcall(function()
		return hookmetamethod(game, "__namecall", Hook)
	end)

	if Ok and Original then
		SilentHookOriginal = Original
		SilentHookInstalled = true
		return true
	end

	return false
end

local function UninstallSilentHook()
	if not SilentHookInstalled then
		return
	end

	local Original = SilentHookOriginal
	SilentHookInstalled = false
	SilentHookOriginal = nil

	if not Original then
		return
	end

	if type(restorefunction) == "function" then
		if pcall(restorefunction, Original) then
			return
		end
	end

	if type(hookmetamethod) == "function" then
		pcall(hookmetamethod, game, "__namecall", Original)
	end
end

--// Target checks

local function GetTargetPart(Player)
	local Character = Player.Character
	if not Character then
		return nil
	end

	local Humanoid = Character:FindFirstChildOfClass("Humanoid")
	if not Humanoid then
		return nil
	end

	local Part = Character:FindFirstChild(Environment.Settings.LockPart)
	if not Part or not Part:IsA("BasePart") then
		return nil
	end

	return Part, Character, Humanoid
end

local function IsTargetValid(Player)
	if not Player or Player == LocalPlayer then
		return false
	end

	local Part, Character, Humanoid = GetTargetPart(Player)
	if not Part then
		return false
	end

	local Settings = Environment.Settings

	if Settings.AliveCheck and Humanoid.Health <= 0 then
		return false
	end

	if Settings.TeamCheck and Player.TeamColor == LocalPlayer.TeamColor then
		return false
	end

	if Settings.WallCheck then
		local Camera = GetCamera()
		if not Camera then
			return false
		end
		if #Camera:GetPartsObscuringTarget({ Part.Position }, Character:GetDescendants()) > 0 then
			return false
		end
	end

	return true, Part
end

local function ProjectToScreenPoint(Position)
	local Camera = GetCamera()
	if not Camera then
		return nil
	end

	local Point, OnScreen = Camera:WorldToViewportPoint(Position)
	if not OnScreen or Point.Z <= 0 then
		return nil
	end

	return Vector2new(Point.X, Point.Y)
end

local function GetFOVRadius()
	local FOV = Environment.FOVSettings
	if FOV.Enabled then
		return FOV.Amount
	end
	return 2000
end

-- На тач-устройствах курсора мыши нет: центром прицела считаем центр экрана
local function GetAimPosition()
	local Camera = GetCamera()
	if Camera and UserInputService.TouchEnabled and not UserInputService.MouseEnabled then
		local Viewport = Camera.ViewportSize
		return Vector2new(Viewport.X / 2, Viewport.Y / 2)
	end
	return UserInputService:GetMouseLocation()
end

-- Позиция цели с упреждением (по скорости части и скорости снаряда)
local function PredictPosition(Part)
	local Position = Part.Position
	local Settings = Environment.Settings

	if not Settings.Prediction then
		return Position
	end

	local Speed = Settings.PredictionSpeed
	if not Speed or Speed <= 0 then
		return Position
	end

	local Velocity = Part.AssemblyLinearVelocity or Part.Velocity
	if not Velocity then
		return Position
	end

	local Camera = GetCamera()
	if not Camera then
		return Position
	end

	local Distance = (Position - Camera.CFrame.Position).Magnitude
	local TravelTime = Distance / Speed
	return Position + Velocity * TravelTime
end

local function FindClosestTarget(MousePosition)
	local Radius = GetFOVRadius()
	local BestPlayer, BestPart, BestDistance = nil, nil, math.huge

	for _, Player in ipairs(Players:GetPlayers()) do
		if Player ~= LocalPlayer then
			local Valid, Part = IsTargetValid(Player)
			if Valid and Part then
				local ScreenPosition = ProjectToScreenPoint(PredictPosition(Part))
				if ScreenPosition then
					local Distance = (MousePosition - ScreenPosition).Magnitude
					if Distance <= Radius and Distance < BestDistance then
						BestPlayer, BestPart, BestDistance = Player, Part, Distance
					end
				end
			end
		end
	end

	return BestPlayer, BestPart
end

--// Aim

local function ApplyAim(Camera, Part, DeltaTime)
	local Settings = Environment.Settings
	local AimPosition = PredictPosition(Part)

	-- Mouse Aim: двигаем мышь (mousemoverel) к цели на экране.
	-- Камера остаётся под управлением Roblox, чувствительность не замораживается.
	if Settings.MouseAim then
		RestoreSensitivity()

		if not mousemoverel then
			return
		end

		local ScreenPosition = ProjectToScreenPoint(AimPosition)
		if not ScreenPosition then
			return
		end

		local MousePosition = GetAimPosition()
		local DeltaX, DeltaY = ScreenPosition.X - MousePosition.X, ScreenPosition.Y - MousePosition.Y

		if math.abs(DeltaX) < 0.5 and math.abs(DeltaY) < 0.5 then
			return
		end

		local Smooth = Settings.Sensitivity
		local Factor = 1
		if Smooth and Smooth > 0 then
			Factor = math.clamp(DeltaTime / Smooth, 0, 1)
		end

		mousemoverel(DeltaX * Factor, DeltaY * Factor)
		return
	end

	if Settings.ThirdPerson then
		RestoreSensitivity()

		if not mousemoverel then
			return
		end

		local ScreenPosition = ProjectToScreenPoint(AimPosition)
		if not ScreenPosition then
			return
		end

		local MousePosition = GetAimPosition()
		local Factor = math.clamp(Settings.ThirdPersonSensitivity * DeltaTime * 10, 0, 1)

		mousemoverel((ScreenPosition.X - MousePosition.X) * Factor, (ScreenPosition.Y - MousePosition.Y) * Factor)
		return
	end

	SaveAndFreezeSensitivity()

	local CameraPosition = Camera.CFrame.Position
	if (AimPosition - CameraPosition).Magnitude < 1e-3 then
		return
	end

	local DesiredCFrame = CFramenew(CameraPosition, AimPosition)
	local Sensitivity = Settings.Sensitivity

	if Sensitivity and Sensitivity > 0 then
		-- 99.9% доводки за Sensitivity секунд
		local Alpha = 1 - 0.001 ^ (DeltaTime / Sensitivity)
		Camera.CFrame = Camera.CFrame:Lerp(DesiredCFrame, math.clamp(Alpha, 0, 1))
	else
		Camera.CFrame = DesiredCFrame
	end
end

--// FOV Circle

local function UpdateFOVCircle(MousePosition)
	local FOV = Environment.FOVSettings
	local Circle = Environment.FOVCircle

	if Environment.Settings.Enabled and FOV.Enabled then
		Circle.Radius = FOV.Amount
		Circle.Thickness = FOV.Thickness
		Circle.Filled = FOV.Filled
		Circle.NumSides = FOV.Sides
		Circle.Color = Environment.Locked and FOV.LockedColor or FOV.Color
		Circle.Transparency = FOV.Transparency
		Circle.Visible = FOV.Visible
		Circle.Position = Vector2new(MousePosition.X, MousePosition.Y)
	else
		Circle.Visible = false
	end
end

--// Frame

local function OnRenderStepped(DeltaTime)
	local MousePosition = GetAimPosition()

	-- Аимбот выключен или триггер отпущен - снимаем лок немедленно
	if not (Environment.Settings.Enabled and Running) then
		if Environment.Locked then
			CancelLock()
		end
		UpdateFOVCircle(MousePosition)
		return
	end

	local Camera = GetCamera()
	if not Camera then
		CancelLock()
		UpdateFOVCircle(MousePosition)
		return
	end

	-- Каждый кадр выбираем ближайшую к прицелу валидную цель.
	-- Если текущая цель умерла/респавнится/за стеной/вне экрана/вне FOV -
	-- она просто не пройдёт проверку и лок перейдёт на другую или снимется.
	local Target, Part = FindClosestTarget(MousePosition)

	if Target and Part then
		Environment.Locked = Target
		Environment.LockedPart = Part

		if Environment.Settings.SilentAim then
			-- Silent Aim: камеру и мышь не трогаем, только запоминаем точку,
			-- в которую хук __namecall подменит направление выстрела.
			RestoreSensitivity()
			Environment.SilentPoint = PredictPosition(Part)
			Environment.SilentPart = Part
		else
			Environment.SilentPoint = nil
			Environment.SilentPart = nil
			ApplyAim(Camera, Part, DeltaTime)
		end
	else
		CancelLock()
	end

	UpdateFOVCircle(MousePosition)
end

--// Input

local function IsTriggerInput(Input)
	local Key = Environment.Settings.TriggerKey
	if type(Key) ~= "string" or Key == "" then
		return false
	end

	if #Key == 1 then
		local KeyCode = GetEnumItem(Enum.KeyCode, string.upper(Key))
		return KeyCode ~= nil and Input.KeyCode == KeyCode
	end

	-- Многосимвольное имя: поддерживаем и KeyCode ("RightShift"), и UserInputType ("MouseButton2")
	local KeyCode = GetEnumItem(Enum.KeyCode, Key)
	if KeyCode and Input.KeyCode == KeyCode then
		return true
	end

	local InputType = GetEnumItem(Enum.UserInputType, Key)
	if InputType and Input.UserInputType == InputType then
		return true
	end

	return false
end

local function OnInputBegan(Input)
	if Typing then
		return
	end
	if not IsTriggerInput(Input) then
		return
	end

	if Environment.Settings.Toggle then
		if Running then
			Running = false
			CancelLock()
		else
			Running = true
		end
	else
		Running = true
	end
end

local function OnInputEnded(Input)
	if Typing then
		return
	end
	if Environment.Settings.Toggle then
		return
	end

	if IsTriggerInput(Input) then
		Running = false
		CancelLock()
	end
end

local function OnTextBoxFocused()
	Typing = true

	-- Открыли чат/поле ввода во время лока - отпускаем цель
	if Running then
		Running = false
		CancelLock()
	end
end

local function OnTextBoxFocusReleased()
	Typing = false
end

--// Load

local function Load()
	DisconnectAll(ServiceConnections)

	-- Камера в Roblox обновляется в BindToRenderStep с приоритетом Camera (200).
	-- Если менять CFrame в RenderStepped/раньше камеры, стандартная камера
	-- перезапишет его в этом же кадре и аимбот визуально "не работает".
	if RunService.BindToRenderStep and RunService.UnbindFromRenderStep then
		pcall(function()
			RunService:UnbindFromRenderStep(RenderBindingName)
		end)

		local Priority = 200
		if Enum.RenderPriority and Enum.RenderPriority.Camera then
			Priority = Enum.RenderPriority.Camera.Value + 1
		end

		local Bound = pcall(function()
			RunService:BindToRenderStep(RenderBindingName, Priority, OnRenderStepped)
		end)

		if Bound then
			ServiceConnections.RenderStepped = {
				Disconnect = function()
					pcall(function()
						RunService:UnbindFromRenderStep(RenderBindingName)
					end)
				end
			}
		else
			ServiceConnections.RenderStepped = RunService.RenderStepped:Connect(OnRenderStepped)
		end
	else
		ServiceConnections.RenderStepped = RunService.RenderStepped:Connect(OnRenderStepped)
	end

	ServiceConnections.InputBegan = UserInputService.InputBegan:Connect(OnInputBegan)
	ServiceConnections.InputEnded = UserInputService.InputEnded:Connect(OnInputEnded)

	InstallSilentHook()
end

--// Functions

Environment.Functions = {}

function Environment.Functions:Exit()
	Running = false
	CancelLock()

	DisconnectAll(ServiceConnections)
	DisconnectAll(PersistentConnections)
	UninstallSilentHook()

	pcall(function()
		Environment.FOVCircle:Remove()
	end)

	if getgenv().MaDjugaHook then
		getgenv().MaDjugaHook.Aimbot = nil
	end
end

function Environment.Functions:Restart()
	Running = false
	CancelLock()

	DisconnectAll(ServiceConnections)
	Load()
end

function Environment.Functions:ResetSettings()
	Running = false
	CancelLock()

	Environment.Settings = CreateDefaultSettings()
	Environment.FOVSettings = CreateDefaultFOVSettings()
end

setmetatable(Environment.Functions, {
	__newindex = warn
})

--// Start

PersistentConnections.TextBoxFocused = UserInputService.TextBoxFocused:Connect(OnTextBoxFocused)
PersistentConnections.TextBoxFocusReleased = UserInputService.TextBoxFocusReleased:Connect(OnTextBoxFocusReleased)

-- Потеря фокуса окна (Alt-Tab, сворачивание) не должна оставлять аимбот зажатым
if UserInputService.WindowFocusReleased then
	PersistentConnections.WindowFocusReleased = UserInputService.WindowFocusReleased:Connect(function()
		if Running or Environment.Locked then
			Running = false
			CancelLock()
		end
	end)
end

Load()
]===]

MaDjugaHookModules.WallHack = [===[
--[[

	MaDjugaHook - Wall Hack

]]

--// Cache

local select, next, tostring, pcall, getgenv, setmetatable, mathfloor, mathabs, mathcos, mathsin, mathrad, wait = select, next, tostring, pcall, getgenv, setmetatable, math.floor, math.abs, math.cos, math.sin, math.rad, task.wait
local WorldToViewportPoint, Vector2new, Vector3new, Vector3zero, CFramenew, Drawingnew, Color3fromRGB = nil, Vector2.new, Vector3.new, Vector3.zero, CFrame.new, Drawing.new, Color3.fromRGB

--// Launching checks

if not getgenv().MaDjugaHook or getgenv().MaDjugaHook.WallHack then return end

--// Services

local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Players = game:GetService("Players")
local LocalPlayer = Players.LocalPlayer
local Camera = workspace.CurrentCamera

--// Variables

local ServiceConnections = {}

--// Environment

getgenv().MaDjugaHook.WallHack = {
	Settings = {
		Enabled = false,
		TeamCheck = false,
		AliveCheck = true
	},

	Visuals = {
		ChamsSettings = {
			Enabled = false,
			Color = Color3fromRGB(255, 255, 255),
			Transparency = 0.2,
			Thickness = 0,
			Filled = true,
			EntireBody = false -- For R15, keep false to prevent lag
		},

		ESPSettings = {
			Enabled = true,
			TextColor = Color3fromRGB(255, 255, 255),
			TextSize = 14,
			Outline = true,
			OutlineColor = Color3fromRGB(0, 0, 0),
			TextTransparency = 0.7,
			TextFont = Drawing.Fonts.UI, -- UI, System, Plex, Monospace
			Offset = 20,
			DisplayDistance = true,
			DisplayHealth = true,
			DisplayName = true
		},

		TracersSettings = {
			Enabled = true,
			Type = 1, -- 1 - Bottom; 2 - Center; 3 - Mouse
			Transparency = 0.7,
			Thickness = 1,
			Color = Color3fromRGB(255, 255, 255)
		},

		BoxSettings = {
			Enabled = true,
			Type = 1; -- 1 - 3D; 2 - 2D
			Color = Color3fromRGB(255, 255, 255),
			Transparency = 0.7,
			Thickness = 1,
			Filled = false, -- For 2D
			Increase = 1 -- For 3D
		},

		HeadDotSettings = {
			Enabled = true,
			Color = Color3fromRGB(255, 255, 255),
			Transparency = 0.5,
			Thickness = 1,
			Filled = false,
			Sides = 30
		},

		HealthBarSettings = {
			Enabled = false,
			Transparency = 0.8,
			Size = 2,
			Offset = 10,
			OutlineColor = Color3fromRGB(0, 0, 0),
			Blue = 50,
			Type = 3 -- 1 - Top; 2 - Bottom; 3 - Left; 4 - Right
		}
	},

	Crosshair = {
		Settings = {
			Enabled = false,
			Type = 1, -- 1 - Mouse; 2 - Center
			Size = 12,
			Thickness = 1,
			Color = Color3fromRGB(0, 255, 0),
			Transparency = 1,
			GapSize = 5,
			Rotation = 0,
			CenterDot = false,
			CenterDotColor = Color3fromRGB(0, 255, 0),
			CenterDotSize = 1,
			CenterDotTransparency = 1,
			CenterDotFilled = true,
			CenterDotThickness = 1
		},

		Parts = {
			LeftLine = Drawingnew("Line"),
			RightLine = Drawingnew("Line"),
			TopLine = Drawingnew("Line"),
			BottomLine = Drawingnew("Line"),
			CenterDot = Drawingnew("Circle")
		}
	},

	WrappedPlayers = {}
}

local Environment = getgenv().MaDjugaHook.WallHack

--// Core Functions

WorldToViewportPoint = function(...)
	-- Камера может пересоздаваться игрой (респавн/переход), поэтому берём актуальную
	local CurrentCamera = workspace.CurrentCamera
	if CurrentCamera then
		Camera = CurrentCamera
	end
	return Camera:WorldToViewportPoint(...)
end

local function GetPlayerTable(Player)
	for _, v in next, Environment.WrappedPlayers do
		if v.Name == Player.Name then
			return v
		end
	end
end

local function DetectRig(Character)
	if not Character then
		return nil
	end

	local Humanoid = Character:FindFirstChildOfClass("Humanoid")
	if Humanoid then
		local OkRig, RigType = pcall(function()
			return Humanoid.RigType
		end)
		local RigEnum = Enum and Enum.HumanoidRigType
		if OkRig and RigEnum then
			if RigType == RigEnum.R6 then
				return "R6"
			elseif RigType == RigEnum.R15 then
				return "R15"
			end
		end
	end

	if Character:FindFirstChild("LowerTorso") then
		return "R15"
	end
	if Character:FindFirstChild("Torso") then
		return "R6"
	end

	return nil
end

local function AssignRigType(Player, Character)
	local PlayerTable = GetPlayerTable(Player)
	if not PlayerTable then return end

	-- Никаких wait внутри Wrap/RenderStepped: определяем риг сразу,
	-- а если персонаж ещё не прогрузился — ставим R15 и уточним позже.
	local Rig = DetectRig(Character or Player.Character)
	if Rig then
		PlayerTable.RigType = Rig
	elseif not PlayerTable.RigType then
		PlayerTable.RigType = "R15"
	end
end

local function InitChecks(Player)
	local PlayerTable = GetPlayerTable(Player)

	PlayerTable.Connections.UpdateChecks = RunService.RenderStepped:Connect(function()
		if Player.Character and Player.Character:FindFirstChildOfClass("Humanoid") then
			if Environment.Settings.AliveCheck then
				PlayerTable.Checks.Alive = Player.Character:FindFirstChildOfClass("Humanoid").Health > 0
			else
				PlayerTable.Checks.Alive = true
			end

			if Environment.Settings.TeamCheck then
				PlayerTable.Checks.Team = Player.TeamColor ~= LocalPlayer.TeamColor
			else
				PlayerTable.Checks.Team = true
			end
		else
			PlayerTable.Checks.Alive = false
			PlayerTable.Checks.Team = false
		end
	end)
end

local function UpdateCham(Part, Cham)
	if not Cham or not Cham.Quad1 then
		return
	end

	if not Part or not Part:IsA("BasePart") then
		for i = 1, 6 do
			local Quad = Cham["Quad"..tostring(i)]
			if Quad then
				Quad.Visible = false
			end
		end
		return
	end

	local CorFrame, PartSize = Part.CFrame, Part.Size / 2

	if select(2, WorldToViewportPoint(CorFrame * CFramenew(PartSize.X / 2,  PartSize.Y / 2, PartSize.Z / 2).Position)) and Environment.Visuals.ChamsSettings.Enabled then

		--// Quad 1 - Front

		Cham.Quad1.Transparency = Environment.Visuals.ChamsSettings.Transparency
		Cham.Quad1.Color = Environment.Visuals.ChamsSettings.Color
		Cham.Quad1.Thickness = Environment.Visuals.ChamsSettings.Thickness
		Cham.Quad1.Filled = Environment.Visuals.ChamsSettings.Filled
		Cham.Quad1.Visible = Environment.Visuals.ChamsSettings.Enabled

		local PosTopLeft = WorldToViewportPoint(CorFrame * CFramenew(PartSize.X,  PartSize.Y, PartSize.Z).Position)
		local PosTopRight = WorldToViewportPoint(CorFrame * CFramenew(-PartSize.X,  PartSize.Y, PartSize.Z).Position)
		local PosBottomLeft = WorldToViewportPoint(CorFrame * CFramenew(PartSize.X, -PartSize.Y, PartSize.Z).Position)
		local PosBottomRight = WorldToViewportPoint(CorFrame * CFramenew(-PartSize.X, -PartSize.Y, PartSize.Z).Position)

		Cham.Quad1.PointA = Vector2new(PosTopLeft.X, PosTopLeft.Y)
		Cham.Quad1.PointB = Vector2new(PosBottomLeft.X, PosBottomLeft.Y)
		Cham.Quad1.PointC = Vector2new(PosBottomRight.X, PosBottomRight.Y)
		Cham.Quad1.PointD = Vector2new(PosTopRight.X, PosTopRight.Y)

		--// Quad 2 - Back

		Cham.Quad2.Transparency = Environment.Visuals.ChamsSettings.Transparency
		Cham.Quad2.Color = Environment.Visuals.ChamsSettings.Color
		Cham.Quad2.Thickness = Environment.Visuals.ChamsSettings.Thickness
		Cham.Quad2.Filled = Environment.Visuals.ChamsSettings.Filled
		Cham.Quad2.Visible = Environment.Visuals.ChamsSettings.Enabled

		local PosTopLeft2 = WorldToViewportPoint(CorFrame * CFramenew(PartSize.X,  PartSize.Y, -PartSize.Z).Position)
		local PosTopRight2 = WorldToViewportPoint(CorFrame * CFramenew(-PartSize.X,  PartSize.Y, -PartSize.Z).Position)
		local PosBottomLeft2 = WorldToViewportPoint(CorFrame * CFramenew(PartSize.X, -PartSize.Y, -PartSize.Z).Position)
		local PosBottomRight2 = WorldToViewportPoint(CorFrame * CFramenew(-PartSize.X, -PartSize.Y, -PartSize.Z).Position)

		Cham.Quad2.PointA = Vector2new(PosTopLeft2.X, PosTopLeft2.Y)
		Cham.Quad2.PointB = Vector2new(PosBottomLeft2.X, PosBottomLeft2.Y)
		Cham.Quad2.PointC = Vector2new(PosBottomRight2.X, PosBottomRight2.Y)
		Cham.Quad2.PointD = Vector2new(PosTopRight2.X, PosTopRight2.Y)

		--// Quad 3 - Top

		Cham.Quad3.Transparency = Environment.Visuals.ChamsSettings.Transparency
		Cham.Quad3.Color = Environment.Visuals.ChamsSettings.Color
		Cham.Quad3.Thickness = Environment.Visuals.ChamsSettings.Thickness
		Cham.Quad3.Filled = Environment.Visuals.ChamsSettings.Filled
		Cham.Quad3.Visible = Environment.Visuals.ChamsSettings.Enabled

		local PosTopLeft3 = WorldToViewportPoint(CorFrame * CFramenew(PartSize.X,  PartSize.Y, PartSize.Z).Position)
		local PosTopRight3 = WorldToViewportPoint(CorFrame * CFramenew(-PartSize.X, PartSize.Y, PartSize.Z).Position)
		local PosBottomLeft3 = WorldToViewportPoint(CorFrame * CFramenew(PartSize.X, PartSize.Y, -PartSize.Z).Position)
		local PosBottomRight3 = WorldToViewportPoint(CorFrame * CFramenew(-PartSize.X, PartSize.Y, -PartSize.Z).Position)

		Cham.Quad3.PointA = Vector2new(PosTopLeft3.X, PosTopLeft3.Y)
		Cham.Quad3.PointB = Vector2new(PosBottomLeft3.X, PosBottomLeft3.Y)
		Cham.Quad3.PointC = Vector2new(PosBottomRight3.X, PosBottomRight3.Y)
		Cham.Quad3.PointD = Vector2new(PosTopRight3.X, PosTopRight3.Y)

		--// Quad 4 - Bottom

		Cham.Quad4.Transparency = Environment.Visuals.ChamsSettings.Transparency
		Cham.Quad4.Color = Environment.Visuals.ChamsSettings.Color
		Cham.Quad4.Thickness = Environment.Visuals.ChamsSettings.Thickness
		Cham.Quad4.Filled = Environment.Visuals.ChamsSettings.Filled
		Cham.Quad4.Visible = Environment.Visuals.ChamsSettings.Enabled

		local PosTopLeft4 = WorldToViewportPoint(CorFrame * CFramenew(PartSize.X,  -PartSize.Y, PartSize.Z).Position)
		local PosTopRight4 = WorldToViewportPoint(CorFrame * CFramenew(-PartSize.X, -PartSize.Y, PartSize.Z).Position)
		local PosBottomLeft4 = WorldToViewportPoint(CorFrame * CFramenew(PartSize.X, -PartSize.Y, -PartSize.Z).Position)
		local PosBottomRight4 = WorldToViewportPoint(CorFrame * CFramenew(-PartSize.X, -PartSize.Y, -PartSize.Z).Position)

		Cham.Quad4.PointA = Vector2new(PosTopLeft4.X, PosTopLeft4.Y)
		Cham.Quad4.PointB = Vector2new(PosBottomLeft4.X, PosBottomLeft4.Y)
		Cham.Quad4.PointC = Vector2new(PosBottomRight4.X, PosBottomRight4.Y)
		Cham.Quad4.PointD = Vector2new(PosTopRight4.X, PosTopRight4.Y)

		--// Quad 5 - Right

		Cham.Quad5.Transparency = Environment.Visuals.ChamsSettings.Transparency
		Cham.Quad5.Color = Environment.Visuals.ChamsSettings.Color
		Cham.Quad5.Thickness = Environment.Visuals.ChamsSettings.Thickness
		Cham.Quad5.Filled = Environment.Visuals.ChamsSettings.Filled
		Cham.Quad5.Visible = Environment.Visuals.ChamsSettings.Enabled

		local PosTopLeft5 = WorldToViewportPoint(CorFrame * CFramenew(PartSize.X,  PartSize.Y, PartSize.Z).Position)
		local PosTopRight5 = WorldToViewportPoint(CorFrame * CFramenew(PartSize.X, PartSize.Y, -PartSize.Z).Position)
		local PosBottomLeft5 = WorldToViewportPoint(CorFrame * CFramenew(PartSize.X, -PartSize.Y, PartSize.Z).Position)
		local PosBottomRight5 = WorldToViewportPoint(CorFrame * CFramenew(PartSize.X, -PartSize.Y, -PartSize.Z).Position)

		Cham.Quad5.PointA = Vector2new(PosTopLeft5.X, PosTopLeft5.Y)
		Cham.Quad5.PointB = Vector2new(PosBottomLeft5.X, PosBottomLeft5.Y)
		Cham.Quad5.PointC = Vector2new(PosBottomRight5.X, PosBottomRight5.Y)
		Cham.Quad5.PointD = Vector2new(PosTopRight5.X, PosTopRight5.Y)

		--// Quad 6 - Left

		Cham.Quad6.Transparency = Environment.Visuals.ChamsSettings.Transparency
		Cham.Quad6.Color = Environment.Visuals.ChamsSettings.Color
		Cham.Quad6.Thickness = Environment.Visuals.ChamsSettings.Thickness
		Cham.Quad6.Filled = Environment.Visuals.ChamsSettings.Filled
		Cham.Quad6.Visible = Environment.Visuals.ChamsSettings.Enabled

		local PosTopLeft6 = WorldToViewportPoint(CorFrame * CFramenew(-PartSize.X,  PartSize.Y, PartSize.Z).Position)
		local PosTopRight6 = WorldToViewportPoint(CorFrame * CFramenew(-PartSize.X, PartSize.Y, -PartSize.Z).Position)
		local PosBottomLeft6 = WorldToViewportPoint(CorFrame * CFramenew(-PartSize.X, -PartSize.Y, PartSize.Z).Position)
		local PosBottomRight6 = WorldToViewportPoint(CorFrame * CFramenew(-PartSize.X, -PartSize.Y, -PartSize.Z).Position)

		Cham.Quad6.PointA = Vector2new(PosTopLeft6.X, PosTopLeft6.Y)
		Cham.Quad6.PointB = Vector2new(PosBottomLeft6.X, PosBottomLeft6.Y)
		Cham.Quad6.PointC = Vector2new(PosBottomRight6.X, PosBottomRight6.Y)
		Cham.Quad6.PointD = Vector2new(PosTopRight6.X, PosTopRight6.Y)
	else
		for i = 1, 6 do
			Cham["Quad"..tostring(i)].Visible = false
		end
	end
end

--// Visuals

local Visuals = {
	AddChams = function(Player)
		local PlayerTable = GetPlayerTable(Player)
		if not PlayerTable then return end

		local OldEntireBody = Environment.Visuals.ChamsSettings.EntireBody
		local OldEnabled = Environment.Visuals.ChamsSettings.Enabled

		local function UpdateRig()
			for _, v in next, PlayerTable.Chams do
				for i = 1, 6 do
					local Quad = v["Quad"..tostring(i)]
					if Quad and Quad.Remove then
						pcall(Quad.Remove, Quad)
					end
				end
			end

			PlayerTable.Chams = {}

			-- Cham-квады создаём только когда Cham реально включён:
			-- это не тратит лимит Drawing-объектов и не мешает остальному ESP.
			if not Environment.Visuals.ChamsSettings.Enabled then
				return
			end

			if PlayerTable.RigType == "R15" then
				if not Environment.Visuals.ChamsSettings.EntireBody then
					PlayerTable.Chams = {
						Head = {},
						UpperTorso = {},
						LeftLowerArm = {}, LeftUpperArm = {},
						RightLowerArm = {}, RightUpperArm = {},
						LeftLowerLeg = {}, LeftUpperLeg = {},
						RightLowerLeg = {}, RightUpperLeg = {}
					}
				else
					PlayerTable.Chams = {
						Head = {},
						UpperTorso = {}, LowerTorso = {},
						LeftLowerArm = {}, LeftUpperArm = {}, LeftHand = {},
						RightLowerArm = {}, RightUpperArm = {}, RightHand = {},
						LeftLowerLeg = {}, LeftUpperLeg = {}, LeftFoot = {},
						RightLowerLeg = {}, RightUpperLeg = {}, RightFoot = {}
					}
				end
			elseif PlayerTable.RigType == "R6" then
				PlayerTable.Chams = {
					Head = {},
					Torso = {},
					["Left Arm"] = {},
					["Right Arm"] = {},
					["Left Leg"] = {},
					["Right Leg"] = {}
				}
			end

			for _, v in next, PlayerTable.Chams do
				for i = 1, 6 do
					local OkQuad, Quad = pcall(Drawingnew, "Quad")
					if OkQuad and Quad then
						v["Quad"..tostring(i)] = Quad
					end
				end
			end
		end

		pcall(UpdateRig)

		PlayerTable.Connections.Chams = RunService.RenderStepped:Connect(function()
			local Character = Player.Character

			if Character then
				local Rig = DetectRig(Character)
				if Rig and Rig ~= PlayerTable.RigType then
					PlayerTable.RigType = Rig
					pcall(UpdateRig)
				end
			end

			if Environment.Visuals.ChamsSettings.Enabled ~= OldEnabled then
				OldEnabled = Environment.Visuals.ChamsSettings.Enabled
				pcall(UpdateRig)
			elseif OldEnabled and Environment.Visuals.ChamsSettings.EntireBody ~= OldEntireBody then
				OldEntireBody = Environment.Visuals.ChamsSettings.EntireBody
				pcall(UpdateRig)
			end

			if not OldEnabled or not Character then
				return
			end

			for i, v in next, PlayerTable.Chams do
				UpdateCham(Character:FindFirstChild(i), v)
			end
		end)
	end,

	AddESP = function(Player)
		local PlayerTable = GetPlayerTable(Player)
		if not PlayerTable then return end

		PlayerTable.ESP = Drawingnew("Text")

		PlayerTable.Connections.ESP = RunService.RenderStepped:Connect(function()
			local Character = Player.Character
			local Humanoid = Character and Character:FindFirstChildOfClass("Humanoid")
			local Head = Character and Character:FindFirstChild("Head")
			local HumanoidRootPart = Character and Character:FindFirstChild("HumanoidRootPart")

			if Humanoid and Head and HumanoidRootPart and Environment.Settings.Enabled then
				local Vector, OnScreen = WorldToViewportPoint(Head.Position)

				PlayerTable.ESP.Visible = Environment.Visuals.ESPSettings.Enabled

				if OnScreen and Environment.Visuals.ESPSettings.Enabled then
					PlayerTable.ESP.Visible = PlayerTable.Checks.Alive and PlayerTable.Checks.Team and true or false

					if PlayerTable.ESP.Visible then
						local ESPSettings = Environment.Visuals.ESPSettings

						PlayerTable.ESP.Center = true
						PlayerTable.ESP.Size = ESPSettings.TextSize
						PlayerTable.ESP.Outline = ESPSettings.Outline
						PlayerTable.ESP.OutlineColor = ESPSettings.OutlineColor
						PlayerTable.ESP.Color = ESPSettings.TextColor
						PlayerTable.ESP.Transparency = ESPSettings.TextTransparency
						PlayerTable.ESP.Font = ESPSettings.TextFont

						local LocalCharacter = LocalPlayer.Character
						local LocalRoot = LocalCharacter and LocalCharacter:FindFirstChild("HumanoidRootPart")
						local Distance = 0
						if LocalRoot then
							Distance = mathfloor((HumanoidRootPart.Position - LocalRoot.Position).Magnitude)
						end

						local DisplayName = Player.DisplayName or Player.Name
						local Parts, Content, Tool = {
							Health = "("..tostring(mathfloor(Humanoid.Health))..")",
							Distance = "["..tostring(Distance).."]",
							Name = DisplayName == Player.Name and Player.Name or DisplayName.." {"..Player.Name.."}"
						}, "", Character:FindFirstChildOfClass("Tool")

						if ESPSettings.DisplayName then
							Content = Parts.Name..Content
						end

						if ESPSettings.DisplayHealth then
							Content = Parts.Health..(ESPSettings.DisplayName and " " or "")..Content
						end

						if ESPSettings.DisplayDistance then
							Content = Content.." "..Parts.Distance
						end

						PlayerTable.ESP.Text = (Tool and "["..Tool.Name.."]\n" or "")..Content
						PlayerTable.ESP.Position = Vector2new(Vector.X, Vector.Y - ESPSettings.Offset - (Tool and 10 or 0))
					end
				else
					PlayerTable.ESP.Visible = false
				end
			else
				PlayerTable.ESP.Visible = false
			end
		end)
	end,

	AddTracer = function(Player)
		local PlayerTable = GetPlayerTable(Player)

		PlayerTable.Tracer = Drawingnew("Line")

		PlayerTable.Connections.Tracer = RunService.RenderStepped:Connect(function()
			if Player.Character and Player.Character:FindFirstChildOfClass("Humanoid") and Player.Character:FindFirstChild("HumanoidRootPart") and Player.Character:FindFirstChild("Head") and Environment.Settings.Enabled then
				local HRPCFrame, HRPSize = Player.Character.HumanoidRootPart.CFrame, Player.Character.HumanoidRootPart.Size
				local _3DVector, OnScreen = WorldToViewportPoint(HRPCFrame * CFramenew(0, -HRPSize.Y - 0.5, 0).Position)
				local _2DVector = WorldToViewportPoint(Player.Character.HumanoidRootPart.Position)

				local HeadOffset = WorldToViewportPoint(Player.Character.Head.Position + Vector3new(0, 0.5, 0))
				local LegsOffset = WorldToViewportPoint(Player.Character.HumanoidRootPart.Position - Vector3new(0, 1.5, 0))

				if OnScreen and Environment.Visuals.TracersSettings.Enabled then
					if Environment.Visuals.TracersSettings.Enabled then
						PlayerTable.Tracer.Visible = PlayerTable.Checks.Alive and PlayerTable.Checks.Team and true or false

						if PlayerTable.Tracer.Visible then
							PlayerTable.Tracer.Thickness = Environment.Visuals.TracersSettings.Thickness
							PlayerTable.Tracer.Color = Environment.Visuals.TracersSettings.Color
							PlayerTable.Tracer.Transparency = Environment.Visuals.TracersSettings.Transparency

							PlayerTable.Tracer.To = Environment.Visuals.BoxSettings.Type == 1 and Vector2new(_3DVector.X, _3DVector.Y) or Vector2new(_2DVector.X, _2DVector.Y - (HeadOffset.Y - LegsOffset.Y) * 0.75)

							if Environment.Visuals.TracersSettings.Type == 1 then
								PlayerTable.Tracer.From = Vector2new(Camera.ViewportSize.X / 2, Camera.ViewportSize.Y)
							elseif Environment.Visuals.TracersSettings.Type == 2 then
								PlayerTable.Tracer.From = Vector2new(Camera.ViewportSize.X / 2, Camera.ViewportSize.Y / 2)
							elseif Environment.Visuals.TracersSettings.Type == 3 then
								PlayerTable.Tracer.From = Vector2new(UserInputService:GetMouseLocation().X, UserInputService:GetMouseLocation().Y)
							else
								PlayerTable.Tracer.From = Vector2new(Camera.ViewportSize.X / 2, Camera.ViewportSize.Y)
							end
						end
					end
				else
					PlayerTable.Tracer.Visible = false
				end
			else
				PlayerTable.Tracer.Visible = false
			end
		end)
	end,

	AddBox = function(Player)
		local PlayerTable = GetPlayerTable(Player)

		PlayerTable.Box.Square = Drawingnew("Square")

		PlayerTable.Box.TopLeftLine = Drawingnew("Line")
		PlayerTable.Box.TopRightLine = Drawingnew("Line")
		PlayerTable.Box.BottomLeftLine = Drawingnew("Line")
		PlayerTable.Box.BottomRightLine = Drawingnew("Line")

		local function Visibility(Bool)
			if Environment.Visuals.BoxSettings.Type == 1 then
				PlayerTable.Box.Square.Visible = not Bool

				PlayerTable.Box.TopLeftLine.Visible = Bool
				PlayerTable.Box.TopRightLine.Visible = Bool
				PlayerTable.Box.BottomLeftLine.Visible = Bool
				PlayerTable.Box.BottomRightLine.Visible = Bool
			elseif Environment.Visuals.BoxSettings.Type == 2 then
				PlayerTable.Box.Square.Visible = Bool

				PlayerTable.Box.TopLeftLine.Visible = not Bool
				PlayerTable.Box.TopRightLine.Visible = not Bool
				PlayerTable.Box.BottomLeftLine.Visible = not Bool
				PlayerTable.Box.BottomRightLine.Visible = not Bool
			end
		end

		local function Visibility2(Bool)
			PlayerTable.Box.Square.Visible = Bool

			PlayerTable.Box.TopLeftLine.Visible = Bool
			PlayerTable.Box.TopRightLine.Visible = Bool
			PlayerTable.Box.BottomLeftLine.Visible = Bool
			PlayerTable.Box.BottomRightLine.Visible = Bool
		end

		PlayerTable.Connections.Box = RunService.RenderStepped:Connect(function()
			if Player.Character and Player.Character:FindFirstChildOfClass("Humanoid") and Player.Character:FindFirstChild("HumanoidRootPart") and Player.Character:FindFirstChild("Head") and Environment.Settings.Enabled then
				local Vector, OnScreen = WorldToViewportPoint(Player.Character.HumanoidRootPart.Position)

				Visibility(Environment.Visuals.BoxSettings.Enabled)

				if OnScreen and Environment.Visuals.BoxSettings.Enabled then
					if PlayerTable.Checks.Alive and PlayerTable.Checks.Team then
						Visibility(true)
					else
						Visibility2(false)
					end

					local HRPCFrame, HRPSize = Player.Character.HumanoidRootPart.CFrame, Player.Character.HumanoidRootPart.Size * Environment.Visuals.BoxSettings.Increase

					local HeadOffset = WorldToViewportPoint(Player.Character.Head.Position + Vector3new(0, 0.5, 0))
					local LegsOffset = WorldToViewportPoint(Player.Character.HumanoidRootPart.Position - Vector3new(0, 3, 0))

					local TopLeftPosition = WorldToViewportPoint(HRPCFrame * CFramenew(HRPSize.X, HRPSize.Y, 0).Position)
					local TopRightPosition = WorldToViewportPoint(HRPCFrame * CFramenew(-HRPSize.X, HRPSize.Y, 0).Position)
					local BottomLeftPosition = WorldToViewportPoint(HRPCFrame * CFramenew(HRPSize.X, -HRPSize.Y - 0.5, 0).Position)
					local BottomRightPosition = WorldToViewportPoint(HRPCFrame * CFramenew(-HRPSize.X, -HRPSize.Y - 0.5, 0).Position)

					if PlayerTable.Box.Square.Visible and not PlayerTable.Box.TopLeftLine.Visible and not PlayerTable.Box.TopRightLine.Visible and not PlayerTable.Box.BottomLeftLine.Visible and not PlayerTable.Box.BottomRightLine.Visible then
						PlayerTable.Box.Square.Thickness = Environment.Visuals.BoxSettings.Thickness
						PlayerTable.Box.Square.Color = Environment.Visuals.BoxSettings.Color
						PlayerTable.Box.Square.Transparency = Environment.Visuals.BoxSettings.Transparency
						PlayerTable.Box.Square.Filled = Environment.Visuals.BoxSettings.Filled

						PlayerTable.Box.Square.Size = Vector2new(2000 / Vector.Z, HeadOffset.Y - LegsOffset.Y)
						PlayerTable.Box.Square.Position = Vector2new(Vector.X - PlayerTable.Box.Square.Size.X / 2, Vector.Y - PlayerTable.Box.Square.Size.Y / 2)
					elseif not PlayerTable.Box.Square.Visible and PlayerTable.Box.TopLeftLine.Visible and PlayerTable.Box.TopRightLine.Visible and PlayerTable.Box.BottomLeftLine.Visible and PlayerTable.Box.BottomRightLine.Visible then
						PlayerTable.Box.TopLeftLine.Thickness = Environment.Visuals.BoxSettings.Thickness
						PlayerTable.Box.TopLeftLine.Transparency = Environment.Visuals.BoxSettings.Transparency
						PlayerTable.Box.TopLeftLine.Color = Environment.Visuals.BoxSettings.Color

						PlayerTable.Box.TopRightLine.Thickness = Environment.Visuals.BoxSettings.Thickness
						PlayerTable.Box.TopRightLine.Transparency = Environment.Visuals.BoxSettings.Transparency
						PlayerTable.Box.TopRightLine.Color = Environment.Visuals.BoxSettings.Color

						PlayerTable.Box.BottomLeftLine.Thickness = Environment.Visuals.BoxSettings.Thickness
						PlayerTable.Box.BottomLeftLine.Transparency = Environment.Visuals.BoxSettings.Transparency
						PlayerTable.Box.BottomLeftLine.Color = Environment.Visuals.BoxSettings.Color

						PlayerTable.Box.BottomRightLine.Thickness = Environment.Visuals.BoxSettings.Thickness
						PlayerTable.Box.BottomRightLine.Transparency = Environment.Visuals.BoxSettings.Transparency
						PlayerTable.Box.BottomRightLine.Color = Environment.Visuals.BoxSettings.Color

						PlayerTable.Box.TopLeftLine.From = Vector2new(TopLeftPosition.X, TopLeftPosition.Y)
						PlayerTable.Box.TopLeftLine.To = Vector2new(TopRightPosition.X, TopRightPosition.Y)

						PlayerTable.Box.TopRightLine.From = Vector2new(TopRightPosition.X, TopRightPosition.Y)
						PlayerTable.Box.TopRightLine.To = Vector2new(BottomRightPosition.X, BottomRightPosition.Y)

						PlayerTable.Box.BottomLeftLine.From = Vector2new(BottomLeftPosition.X, BottomLeftPosition.Y)
						PlayerTable.Box.BottomLeftLine.To = Vector2new(TopLeftPosition.X, TopLeftPosition.Y)

						PlayerTable.Box.BottomRightLine.From = Vector2new(BottomRightPosition.X, BottomRightPosition.Y)
						PlayerTable.Box.BottomRightLine.To = Vector2new(BottomLeftPosition.X, BottomLeftPosition.Y)
					end
				else
					Visibility2(false)
				end
			else
				Visibility2(false)
			end
		end)
	end,

	AddHeadDot = function(Player)
		local PlayerTable = GetPlayerTable(Player)

		PlayerTable.HeadDot = Drawingnew("Circle")

		PlayerTable.Connections.HeadDot = RunService.RenderStepped:Connect(function()
			if Player.Character and Player.Character:FindFirstChildOfClass("Humanoid") and Player.Character:FindFirstChild("Head") and Environment.Settings.Enabled then
				local Vector, OnScreen = WorldToViewportPoint(Player.Character.Head.Position)

				PlayerTable.HeadDot.Visible = Environment.Visuals.HeadDotSettings.Enabled

				if OnScreen and Environment.Visuals.HeadDotSettings.Enabled then
					if Environment.Visuals.HeadDotSettings.Enabled then
						PlayerTable.HeadDot.Visible = PlayerTable.Checks.Alive and PlayerTable.Checks.Team and true or false

						if PlayerTable.HeadDot.Visible then
							PlayerTable.HeadDot.Thickness = Environment.Visuals.HeadDotSettings.Thickness
							PlayerTable.HeadDot.Color = Environment.Visuals.HeadDotSettings.Color
							PlayerTable.HeadDot.Transparency = Environment.Visuals.HeadDotSettings.Transparency
							PlayerTable.HeadDot.NumSides = Environment.Visuals.HeadDotSettings.Sides
							PlayerTable.HeadDot.Filled = Environment.Visuals.HeadDotSettings.Filled
							PlayerTable.HeadDot.Position = Vector2new(Vector.X, Vector.Y)

							local Top, Bottom = WorldToViewportPoint((Player.Character.Head.CFrame * CFramenew(0, Player.Character.Head.Size.Y / 2, 0)).Position), WorldToViewportPoint((Player.Character.Head.CFrame * CFramenew(0, -Player.Character.Head.Size.Y / 2, 0)).Position)
							PlayerTable.HeadDot.Radius = mathabs((Top - Bottom).Y) - 3
						end
					end
				else
					PlayerTable.HeadDot.Visible = false
				end
			else
				PlayerTable.HeadDot.Visible = false
			end
		end)
	end,

	AddHealthBar = function(Player)
		local PlayerTable = GetPlayerTable(Player)

		PlayerTable.HealthBar.Main = Drawingnew("Square")
		PlayerTable.HealthBar.Outline = Drawingnew("Square")

		PlayerTable.Connections.HealthBar = RunService.RenderStepped:Connect(function()
			if Player.Character and Player.Character:FindFirstChildOfClass("Humanoid") and Player.Character:FindFirstChild("HumanoidRootPart") and Environment.Settings.Enabled then
				local Vector, OnScreen = WorldToViewportPoint(Player.Character.HumanoidRootPart.Position)

				local LeftPosition = WorldToViewportPoint(Player.Character.HumanoidRootPart.CFrame * CFramenew(Player.Character.HumanoidRootPart.Size.X, Player.Character.HumanoidRootPart.Size.Y / 2, 0).Position)
				local RightPosition = WorldToViewportPoint(Player.Character.HumanoidRootPart.CFrame * CFramenew(-Player.Character.HumanoidRootPart.Size.X, Player.Character.HumanoidRootPart.Size.Y / 2, 0).Position)

				PlayerTable.HealthBar.Main.Visible = Environment.Visuals.HealthBarSettings.Enabled
				PlayerTable.HealthBar.Outline.Visible = Environment.Visuals.HealthBarSettings.Enabled

				if OnScreen and Environment.Visuals.HealthBarSettings.Enabled then
					if Environment.Visuals.HealthBarSettings.Enabled then
						local Humanoid = Player.Character:FindFirstChildOfClass("Humanoid")

						PlayerTable.HealthBar.Main.Visible = PlayerTable.Checks.Alive and PlayerTable.Checks.Team and true or false
						PlayerTable.HealthBar.Outline.Visible = PlayerTable.HealthBar.Main.Visible

						if PlayerTable.HealthBar.Main.Visible then
							PlayerTable.HealthBar.Main.Thickness = 1
							PlayerTable.HealthBar.Main.Color = Color3fromRGB(255 - mathfloor(Humanoid.Health / 100 * 255), mathfloor(Humanoid.Health / 100 * 255), Environment.Visuals.HealthBarSettings.Blue)
							PlayerTable.HealthBar.Main.Transparency = Environment.Visuals.HealthBarSettings.Transparency
							PlayerTable.HealthBar.Main.Filled = true
							PlayerTable.HealthBar.Main.ZIndex = 2

							PlayerTable.HealthBar.Outline.Thickness = 3
							PlayerTable.HealthBar.Outline.Color = Environment.Visuals.HealthBarSettings.OutlineColor
							PlayerTable.HealthBar.Outline.Transparency = Environment.Visuals.HealthBarSettings.Transparency
							PlayerTable.HealthBar.Outline.Filled = false
							PlayerTable.HealthBar.Outline.ZIndex = 1

							if Environment.Visuals.HealthBarSettings.Type == 1 then
								PlayerTable.HealthBar.Outline.Size = Vector2new(2000 / Vector.Z, Environment.Visuals.HealthBarSettings.Size)
								PlayerTable.HealthBar.Main.Size = Vector2new(PlayerTable.HealthBar.Outline.Size.X * (Humanoid.Health / 100), PlayerTable.HealthBar.Outline.Size.Y)
								PlayerTable.HealthBar.Main.Position = Vector2new(Vector.X - PlayerTable.HealthBar.Outline.Size.X / 2, Vector.Y - PlayerTable.HealthBar.Outline.Size.X / 2 - Environment.Visuals.HealthBarSettings.Offset)
							elseif Environment.Visuals.HealthBarSettings.Type == 2 then
								PlayerTable.HealthBar.Outline.Size = Vector2new(2000 / Vector.Z, Environment.Visuals.HealthBarSettings.Size)
								PlayerTable.HealthBar.Main.Size = Vector2new(PlayerTable.HealthBar.Outline.Size.X * (Humanoid.Health / 100), PlayerTable.HealthBar.Outline.Size.Y)
								PlayerTable.HealthBar.Main.Position = Vector2new(Vector.X - PlayerTable.HealthBar.Outline.Size.X / 2, Vector.Y + PlayerTable.HealthBar.Outline.Size.X / 2 + Environment.Visuals.HealthBarSettings.Offset)
							elseif Environment.Visuals.HealthBarSettings.Type == 3 then
								PlayerTable.HealthBar.Outline.Size = Vector2new(Environment.Visuals.HealthBarSettings.Size, 2500 / Vector.Z)
								PlayerTable.HealthBar.Main.Size = Vector2new(PlayerTable.HealthBar.Outline.Size.X, PlayerTable.HealthBar.Outline.Size.Y * (Humanoid.Health / 100))
								PlayerTable.HealthBar.Main.Position = Vector2new(LeftPosition.X - Environment.Visuals.HealthBarSettings.Offset, Vector.Y - PlayerTable.HealthBar.Outline.Size.Y / 2)
							elseif Environment.Visuals.HealthBarSettings.Type == 4 then
								PlayerTable.HealthBar.Outline.Size = Vector2new(Environment.Visuals.HealthBarSettings.Size, 2500 / Vector.Z)
								PlayerTable.HealthBar.Main.Size = Vector2new(PlayerTable.HealthBar.Outline.Size.X, PlayerTable.HealthBar.Outline.Size.Y * (Humanoid.Health / 100))
								PlayerTable.HealthBar.Main.Position = Vector2new(RightPosition.X + Environment.Visuals.HealthBarSettings.Offset, Vector.Y - PlayerTable.HealthBar.Outline.Size.Y / 2)
							end

							PlayerTable.HealthBar.Outline.Position = PlayerTable.HealthBar.Main.Position
						end
					end
				else
					PlayerTable.HealthBar.Main.Visible = false
					PlayerTable.HealthBar.Outline.Visible = false
				end
			else
				PlayerTable.HealthBar.Main.Visible = false
				PlayerTable.HealthBar.Outline.Visible = false
			end
		end)
	end,

	AddCrosshair = function()
		local AxisX, AxisY = Camera.ViewportSize.X / 2, Camera.ViewportSize.Y / 2

		ServiceConnections.AxisConnection = RunService.RenderStepped:Connect(function()
			if Environment.Crosshair.Settings.Enabled then
				if Environment.Crosshair.Settings.Type == 1 then
					AxisX, AxisY = UserInputService:GetMouseLocation().X, UserInputService:GetMouseLocation().Y
				elseif Environment.Crosshair.Settings.Type == 2 then
					AxisX, AxisY = Camera.ViewportSize.X / 2, Camera.ViewportSize.Y / 2
				else
					Environment.Crosshair.Settings.Type = 1
				end
			end
		end)

		ServiceConnections.CrosshairConnection = RunService.RenderStepped:Connect(function()
			if Environment.Crosshair.Settings.Enabled then

				--// Left Line

				Environment.Crosshair.Parts.LeftLine.Visible = Environment.Crosshair.Settings.Enabled
				Environment.Crosshair.Parts.LeftLine.Color = Environment.Crosshair.Settings.Color
				Environment.Crosshair.Parts.LeftLine.Thickness = Environment.Crosshair.Settings.Thickness
				Environment.Crosshair.Parts.LeftLine.Transparency = Environment.Crosshair.Settings.Transparency

				Environment.Crosshair.Parts.LeftLine.From = Vector2new(AxisX - (mathcos(mathrad(Environment.Crosshair.Settings.Rotation)) * Environment.Crosshair.Settings.GapSize), AxisY - (mathsin(mathrad(Environment.Crosshair.Settings.Rotation)) * Environment.Crosshair.Settings.GapSize))
				Environment.Crosshair.Parts.LeftLine.To = Vector2new(AxisX - (mathcos(mathrad(Environment.Crosshair.Settings.Rotation)) * (Environment.Crosshair.Settings.Size + Environment.Crosshair.Settings.GapSize)), AxisY - (mathsin(mathrad(Environment.Crosshair.Settings.Rotation)) * (Environment.Crosshair.Settings.Size + Environment.Crosshair.Settings.GapSize)))

				--// Right Line

				Environment.Crosshair.Parts.RightLine.Visible = Environment.Crosshair.Settings.Enabled
				Environment.Crosshair.Parts.RightLine.Color = Environment.Crosshair.Settings.Color
				Environment.Crosshair.Parts.RightLine.Thickness = Environment.Crosshair.Settings.Thickness
				Environment.Crosshair.Parts.RightLine.Transparency = Environment.Crosshair.Settings.Transparency


				Environment.Crosshair.Parts.RightLine.From = Vector2new(AxisX + (mathcos(mathrad(Environment.Crosshair.Settings.Rotation)) * Environment.Crosshair.Settings.GapSize), AxisY + (mathsin(mathrad(Environment.Crosshair.Settings.Rotation)) * Environment.Crosshair.Settings.GapSize))
				Environment.Crosshair.Parts.RightLine.To = Vector2new(AxisX + (mathcos(mathrad(Environment.Crosshair.Settings.Rotation)) * (Environment.Crosshair.Settings.Size + Environment.Crosshair.Settings.GapSize)), AxisY + (mathsin(mathrad(Environment.Crosshair.Settings.Rotation)) * (Environment.Crosshair.Settings.Size + Environment.Crosshair.Settings.GapSize)))

				--// Top Line

				Environment.Crosshair.Parts.TopLine.Visible = Environment.Crosshair.Settings.Enabled
				Environment.Crosshair.Parts.TopLine.Color = Environment.Crosshair.Settings.Color
				Environment.Crosshair.Parts.TopLine.Thickness = Environment.Crosshair.Settings.Thickness
				Environment.Crosshair.Parts.TopLine.Transparency = Environment.Crosshair.Settings.Transparency

				Environment.Crosshair.Parts.TopLine.From = Vector2new(AxisX - (mathsin(mathrad(-Environment.Crosshair.Settings.Rotation)) * Environment.Crosshair.Settings.GapSize), AxisY - (mathcos(mathrad(-Environment.Crosshair.Settings.Rotation)) * Environment.Crosshair.Settings.GapSize))
				Environment.Crosshair.Parts.TopLine.To = Vector2new(AxisX - (mathsin(mathrad(-Environment.Crosshair.Settings.Rotation)) * (Environment.Crosshair.Settings.Size + Environment.Crosshair.Settings.GapSize)), AxisY - (mathcos(mathrad(-Environment.Crosshair.Settings.Rotation)) * (Environment.Crosshair.Settings.Size + Environment.Crosshair.Settings.GapSize)))

				--// Bottom Line

				Environment.Crosshair.Parts.BottomLine.Visible = Environment.Crosshair.Settings.Enabled
				Environment.Crosshair.Parts.BottomLine.Color = Environment.Crosshair.Settings.Color
				Environment.Crosshair.Parts.BottomLine.Thickness = Environment.Crosshair.Settings.Thickness
				Environment.Crosshair.Parts.BottomLine.Transparency = Environment.Crosshair.Settings.Transparency

				Environment.Crosshair.Parts.BottomLine.From = Vector2new(AxisX + (mathsin(mathrad(-Environment.Crosshair.Settings.Rotation)) * Environment.Crosshair.Settings.GapSize), AxisY + (mathcos(mathrad(-Environment.Crosshair.Settings.Rotation)) * Environment.Crosshair.Settings.GapSize))
				Environment.Crosshair.Parts.BottomLine.To = Vector2new(AxisX + (mathsin(mathrad(-Environment.Crosshair.Settings.Rotation)) * (Environment.Crosshair.Settings.Size + Environment.Crosshair.Settings.GapSize)), AxisY + (mathcos(mathrad(-Environment.Crosshair.Settings.Rotation)) * (Environment.Crosshair.Settings.Size + Environment.Crosshair.Settings.GapSize)))

				--// Center Dot

				Environment.Crosshair.Parts.CenterDot.Visible = Environment.Crosshair.Settings.Enabled and Environment.Crosshair.Settings.CenterDot
				Environment.Crosshair.Parts.CenterDot.Color = Environment.Crosshair.Settings.CenterDotColor
				Environment.Crosshair.Parts.CenterDot.Radius = Environment.Crosshair.Settings.CenterDotSize
				Environment.Crosshair.Parts.CenterDot.Transparency = Environment.Crosshair.Settings.CenterDotTransparency
				Environment.Crosshair.Parts.CenterDot.Filled = Environment.Crosshair.Settings.CenterDotFilled
				Environment.Crosshair.Parts.CenterDot.Thickness = Environment.Crosshair.Settings.CenterDotThickness

				Environment.Crosshair.Parts.CenterDot.Position = Vector2new(AxisX, AxisY)
			else
				Environment.Crosshair.Parts.LeftLine.Visible = false
				Environment.Crosshair.Parts.RightLine.Visible = false
				Environment.Crosshair.Parts.TopLine.Visible = false
				Environment.Crosshair.Parts.BottomLine.Visible = false
				Environment.Crosshair.Parts.CenterDot.Visible = false
			end
		end)
	end
}

--// Functions

local function Wrap(Player)
	if Player == LocalPlayer or GetPlayerTable(Player) then
		return
	end

	local Value = {Name = Player.Name, Checks = {Alive = true, Team = true}, Connections = {}, ESP = nil, Tracer = nil, HeadDot = nil, HealthBar = {Main = nil, Outline = nil}, Box = {Square = nil, TopLeftLine = nil, TopRightLine = nil, BottomLeftLine = nil, BottomRightLine = nil}, Chams = {}}

	Environment.WrappedPlayers[#Environment.WrappedPlayers + 1] = Value
	AssignRigType(Player)
	InitChecks(Player)

	-- ESP создаём первым и каждый визуал отдельно: ошибка в одном
	-- (например, лимит Drawing) не должна отключать остальные.
	pcall(Visuals.AddESP, Player)
	pcall(Visuals.AddTracer, Player)
	pcall(Visuals.AddBox, Player)
	pcall(Visuals.AddHeadDot, Player)
	pcall(Visuals.AddHealthBar, Player)
	pcall(Visuals.AddChams, Player)
end

local function UnWrap(Player)
	local Table, Index = nil, nil

	for i, v in next, Environment.WrappedPlayers do
		if v.Name == Player.Name then
			Table, Index = v, i
		end
	end

	if Table then
		for _, v in next, Table.Connections do
			pcall(function()
				v:Disconnect()
			end)
		end
		Table.Connections = {}

		pcall(function()
			if Table.ESP then Table.ESP:Remove() end
			if Table.Tracer then Table.Tracer:Remove() end
			if Table.HeadDot then Table.HeadDot:Remove() end
			if Table.HealthBar.Main then Table.HealthBar.Main:Remove() end
			if Table.HealthBar.Outline then Table.HealthBar.Outline:Remove() end
		end)

		for _, v in next, Table.Box do
			if type(v) == "table" and v.Remove then
				pcall(v.Remove, v)
			end
		end

		for _, v in next, Table.Chams do
			for _, v2 in next, v do
				if v2 and v2.Remove then
					pcall(v2.Remove, v2)
				end
			end
		end

		table.remove(Environment.WrappedPlayers, Index)
	end
end

local function Load()
	ServiceConnections = {}

	Visuals.AddCrosshair()

	ServiceConnections.PlayerAddedConnection = Players.PlayerAdded:Connect(function(Player)
		pcall(Wrap, Player)
	end)
	ServiceConnections.PlayerRemovingConnection = Players.PlayerRemoving:Connect(function(Player)
		pcall(UnWrap, Player)
	end)

	-- Без wait внутри RenderStepped: просто проверяем, все ли игроки обёрнуты
	ServiceConnections.ReWrapPlayers = RunService.RenderStepped:Connect(function()
		for _, v in next, Players:GetPlayers() do
			if v ~= LocalPlayer and not GetPlayerTable(v) then
				pcall(Wrap, v)
			end
		end
	end)
end

--// Functions

Environment.Functions = {}

function Environment.Functions:Exit()
	for _, v in next, ServiceConnections do
		pcall(function()
			v:Disconnect()
		end)
	end
	ServiceConnections = {}

	for _, v in next, Environment.Crosshair.Parts do
		pcall(function()
			v:Remove()
		end)
	end

	for _, v in next, Players:GetPlayers() do
		if v ~= LocalPlayer then
			pcall(UnWrap, v)
		end
	end

	local Root = getgenv().MaDjugaHook
	if Root and Root.WallHack == Environment then
		Root.WallHack = nil
	end
end

function Environment.Functions:Restart()
	for _, v in next, Players:GetPlayers() do
		if v ~= LocalPlayer then
			pcall(UnWrap, v)
		end
	end

	for _, v in next, ServiceConnections do
		pcall(function()
			v:Disconnect()
		end)
	end
	ServiceConnections = {}

	Load()
end

function Environment.Functions:ResetSettings()
	Environment.Visuals = {
		ChamsSettings = {
			Enabled = false,
			Color = Color3fromRGB(255, 255, 255),
			Transparency = 0.2,
			Thickness = 0,
			Filled = true,
			EntireBody = false -- For R15, keep false to prevent lag
		},

		ESPSettings = {
			Enabled = true,
			TextColor = Color3fromRGB(255, 255, 255),
			TextSize = 14,
			Outline = true,
			OutlineColor = Color3fromRGB(0, 0, 0),
			TextTransparency = 0.7,
			TextFont = Drawing.Fonts.UI, -- UI, System, Plex, Monospace
			Offset = 20,
			DisplayDistance = true,
			DisplayHealth = true,
			DisplayName = true
		},

		TracersSettings = {
			Enabled = true,
			Type = 1, -- 1 - Bottom; 2 - Center; 3 - Mouse
			Transparency = 0.7,
			Thickness = 1,
			Color = Color3fromRGB(255, 255, 255)
		},

		BoxSettings = {
			Enabled = true,
			Type = 1; -- 1 - 3D; 2 - 2D
			Color = Color3fromRGB(255, 255, 255),
			Transparency = 0.7,
			Thickness = 1,
			Filled = false, -- For 2D
			Increase = 1
		},

		HeadDotSettings = {
			Enabled = true,
			Color = Color3fromRGB(255, 255, 255),
			Transparency = 0.5,
			Thickness = 1,
			Filled = false,
			Sides = 30
		},

		HealthBarSettings = {
			Enabled = false,
			Transparency = 0.8,
			Size = 2,
			Offset = 10,
			OutlineColor = Color3fromRGB(0, 0, 0),
			Blue = 50,
			Type = 3 -- 1 - Top; 2 - Bottom; 3 - Left; 4 - Right
		}
	}

	Environment.Crosshair.Settings = {
		Enabled = false,
		Type = 1, -- 1 - Mouse; 2 - Center
		Size = 12,
		Thickness = 1,
		Color = Color3fromRGB(0, 255, 0),
		Transparency = 1,
		GapSize = 5,
		CenterDot = false,
		CenterDotColor = Color3fromRGB(0, 255, 0),
		CenterDotSize = 1,
		CenterDotTransparency = 1,
		CenterDotFilled = true,
		CenterDotThickness = 1
	}

	Environment.Settings = {
		Enabled = false,
		TeamCheck = false,
		AliveCheck = true
	}
end

setmetatable(Environment.Functions, {
	__newindex = warn
})

--// Main

Load()
]===]

MaDjugaHookModules.Rivals = [===[
--[[

	MaDjugaHook - Rivals (только для игры Rivals)

	Модуль загружается ТОЛЬКО в Rivals (PlaceId 17625359962 / GameId 6035872082).
	В других играх он сразу выходит и не создаёт ни переменных, ни UI.

	Что делает:
	- «Прострелы сквозь стены» (Wall Penetration): перехватывает
	  Gun.StartShooting из клиентских модулей Rivals и подменяет данные
	  выстрела (cameraData) на позицию цели за стеной + позиционный трюк
	  (desync), чтобы сервер засчитал попадание.
	- Сайлент-аим для Rivals: если в Aimbot включён Silent Aim и зажат
	  триггер, выстрел точно так же перенаправляется в выбранную цель
	  без движения камеры (работает и по видимым, и по скрытым целям,
	  если включены прострелы).

	Все функции обёрнуты в pcall: если разработчики Rivals обновят
	внутренние модули, скрипт просто перестанет вмешиваться в выстрелы
	и не сломает игру.

]]

--// Cache

local getgenv, pcall, ipairs, pairs, type, tostring = getgenv, pcall, ipairs, pairs, type, tostring
local Vector2new, Vector3new, CFramenew = Vector2.new, Vector3.new, CFrame.new
local CFrameLib = CFrame
local mathrandom, mathhuge, mathmax = math.random, math.huge, math.max

--// Game gate

local RIVALS_PLACE_ID = 17625359962
local RIVALS_GAME_ID = 6035872082

local function IsRivalsGame()
	local OkPlace, PlaceId = pcall(function()
		return game.PlaceId
	end)
	if OkPlace and PlaceId == RIVALS_PLACE_ID then
		return true
	end

	local OkGame, GameId = pcall(function()
		return game.GameId
	end)
	if OkGame and GameId == RIVALS_GAME_ID then
		return true
	end

	return false
end

getgenv().MaDjugaHook = getgenv().MaDjugaHook or {}

if getgenv().MaDjugaHook.Rivals or not IsRivalsGame() then
	return
end

--// Services

local RunService = game:GetService("RunService")
local Players = game:GetService("Players")
local LocalPlayer = Players.LocalPlayer

local ReplicatedStorage = nil
do
	local Ok, Service = pcall(function()
		return game:GetService("ReplicatedStorage")
	end)
	if Ok then
		ReplicatedStorage = Service
	end
end

--// Defaults

local function CreateDefaultSettings()
	return {
		WallPenetration = false, -- прострелы сквозь стены
		WallPenetrationChance = 100, -- шанс срабатывания (%)
		WallPenetrationFOV = 180, -- радиус поиска цели от центра экрана (px)
		WallPenetrationMaxDistance = 350, -- максимальная дистанция до цели (studs)
		WallPenetrationAimPart = "Smart", -- Smart / Head / UpperTorso / LowerTorso / HumanoidRootPart
		WallPenetrationTeamCheck = true, -- не стрелять по союзникам
		WallPenetrationSticky = true, -- держать выбранную цель, пока она валидна
		WallPenetrationDesync = true -- позиционный трюк для засчитывания выстрела
	}
end

--// Environment

getgenv().MaDjugaHook.Rivals = {
	Settings = CreateDefaultSettings(),
	Functions = {},
	Hooked = false,
	Available = false
}

local Environment = getgenv().MaDjugaHook.Rivals

local ActiveGun = nil
local OriginalStartShooting = nil
local DuelControllerRef = nil

local SMART_PARTS = {
	"Head",
	"UpperTorso",
	"LowerTorso",
	"HumanoidRootPart",
	"LeftUpperArm",
	"RightUpperArm",
	"LeftUpperLeg",
	"RightUpperLeg"
}

local PART_PENALTY = {
	Head = 0,
	UpperTorso = 1.5,
	LowerTorso = 3,
	HumanoidRootPart = 3
}

--// Helpers

local function SafeRequire(Module)
	if not Module then
		return nil
	end

	local Ok, Result = pcall(require, Module)
	if Ok then
		return Result
	end

	return nil
end

local function ResolveGameModules()
	local PlayerScripts = LocalPlayer and LocalPlayer:FindFirstChild("PlayerScripts")
	if not PlayerScripts then
		return nil
	end

	local ModulesFolder = PlayerScripts:FindFirstChild("Modules")
	local ItemTypes = ModulesFolder and ModulesFolder:FindFirstChild("ItemTypes")
	local GunScript = ItemTypes and ItemTypes:FindFirstChild("Gun")

	local Controllers = PlayerScripts:FindFirstChild("Controllers")
	local DuelScript = Controllers and Controllers:FindFirstChild("DuelController")

	local RSModules = ReplicatedStorage and ReplicatedStorage:FindFirstChild("Modules")
	local UtilityScript = RSModules and RSModules:FindFirstChild("Utility")

	local Gun = SafeRequire(GunScript)
	local Utility = SafeRequire(UtilityScript)
	local DuelController = SafeRequire(DuelScript)

	if type(Gun) == "table" and type(Gun.StartShooting) == "function" and type(Utility) == "table" and type(Utility.EncodeCFrame) == "function" then
		return Gun, Utility, DuelController
	end

	return nil
end

local function GetTeamId(DuelController, Player)
	if not DuelController or type(DuelController.GetDuel) ~= "function" then
		return nil
	end

	local OkDuel, Duel = pcall(DuelController.GetDuel, DuelController, LocalPlayer)
	if not OkDuel or not Duel or type(Duel.GetDueler) ~= "function" then
		return nil
	end

	local OkDueler, Dueler = pcall(Duel.GetDueler, Duel, Player)
	if not OkDueler or not Dueler or type(Dueler.Get) ~= "function" then
		return nil
	end

	local OkTeam, Team = pcall(Dueler.Get, Dueler, "TeamID")
	if OkTeam then
		return Team
	end

	return nil
end

local function IsEnemy(Player, DuelController)
	if not Player or Player == LocalPlayer then
		return false
	end

	if not Environment.Settings.WallPenetrationTeamCheck then
		return true
	end

	local MyTeam = GetTeamId(DuelController, LocalPlayer)
	local TheirTeam = GetTeamId(DuelController, Player)

	if MyTeam ~= nil and TheirTeam ~= nil then
		return MyTeam ~= TheirTeam
	end

	local OkTeam, TheirTeamProp = pcall(function()
		return Player.Team
	end)
	local MyTeamProp = LocalPlayer.Team
	if OkTeam and TheirTeamProp ~= nil and MyTeamProp ~= nil then
		return TheirTeamProp ~= MyTeamProp
	end

	local OkColor, TheirColor = pcall(function()
		return Player.TeamColor
	end)
	local MyColor = LocalPlayer.TeamColor
	if OkColor and TheirColor ~= nil and MyColor ~= nil then
		return TheirColor ~= MyColor
	end

	return true
end

local function GetScreenMetrics(Position)
	local Camera = workspace.CurrentCamera
	if not Camera then
		return nil
	end

	local Point, OnScreen = Camera:WorldToViewportPoint(Position)
	if not OnScreen or Point.Z <= 0 then
		return nil
	end

	local Viewport = Camera.ViewportSize
	local Center = Vector2new(Viewport.X * 0.5, Viewport.Y * 0.5)
	local ScreenDistance = (Vector2new(Point.X, Point.Y) - Center).Magnitude
	local WorldDistance = (Position - Camera.CFrame.Position).Magnitude

	return ScreenDistance, WorldDistance
end

local function GetTargetParts(Character)
	local AimPart = Environment.Settings.WallPenetrationAimPart

	if type(AimPart) == "string" and AimPart ~= "Smart" then
		local Part = Character:FindFirstChild(AimPart)
		if Part and Part:IsA("BasePart") then
			return { Part }
		end
		return {}
	end

	local Out = {}
	for _, Name in ipairs(SMART_PARTS) do
		local Part = Character:FindFirstChild(Name)
		if Part and Part:IsA("BasePart") then
			Out[#Out + 1] = Part
		end
	end

	return Out
end

local function BestPartForPlayer(Player, DuelController)
	local Character = Player.Character
	if not Character then
		return nil
	end

	local Humanoid = Character:FindFirstChildOfClass("Humanoid")
	if not Humanoid or Humanoid.Health <= 0 then
		return nil
	end

	if not IsEnemy(Player, DuelController) then
		return nil
	end

	local Settings = Environment.Settings
	local BestPart, BestScore = nil, mathhuge

	for _, Part in ipairs(GetTargetParts(Character)) do
		local ScreenDistance, WorldDistance = GetScreenMetrics(Part.Position)
		if ScreenDistance and ScreenDistance <= Settings.WallPenetrationFOV and WorldDistance <= Settings.WallPenetrationMaxDistance then
			local Penalty = PART_PENALTY[Part.Name] or 0
			local Score = ScreenDistance + Penalty

			if Score < BestScore then
				BestScore = Score
				BestPart = Part
			end
		end
	end

	return BestPart
end

local CurrentTargetPlayer = nil
local CurrentTargetPart = nil

local function IsTargetStillValid(Player, Part, DuelController)
	if not Player or not Player.Parent or not Part or not Part.Parent then
		return false
	end

	if not IsEnemy(Player, DuelController) then
		return false
	end

	local Character = Player.Character
	if not Character then
		return false
	end

	local Humanoid = Character:FindFirstChildOfClass("Humanoid")
	if not Humanoid or Humanoid.Health <= 0 then
		return false
	end

	local ScreenDistance, WorldDistance = GetScreenMetrics(Part.Position)
	if not ScreenDistance then
		return false
	end

	local Settings = Environment.Settings
	return ScreenDistance <= Settings.WallPenetrationFOV * 1.2 and WorldDistance <= Settings.WallPenetrationMaxDistance + 50
end

local function AcquireTarget(DuelController)
	local Settings = Environment.Settings

	if Settings.WallPenetrationSticky and CurrentTargetPlayer and CurrentTargetPart
		and IsTargetStillValid(CurrentTargetPlayer, CurrentTargetPart, DuelController) then
		return CurrentTargetPlayer, CurrentTargetPart
	end

	local BestPlayer, BestPart, BestScore = nil, nil, mathhuge

	for _, Player in ipairs(Players:GetPlayers()) do
		if Player ~= LocalPlayer then
			local Part = BestPartForPlayer(Player, DuelController)
			if Part then
				local ScreenDistance, WorldDistance = GetScreenMetrics(Part.Position)
				if ScreenDistance then
					-- Как в оригинальной логике: прицел важнее дистанции
					local Score = ScreenDistance + WorldDistance * 0.035

					if Score < BestScore then
						BestScore = Score
						BestPlayer = Player
						BestPart = Part
					end
				end
			end
		end
	end

	CurrentTargetPlayer = BestPlayer
	CurrentTargetPart = BestPart

	return BestPlayer, BestPart
end

local function IsBlocked(Origin, TargetCharacter, Part)
	if not Origin or not TargetCharacter or not Part then
		return false
	end

	local OkParams, Params = pcall(function()
		local P = RaycastParams.new()
		P.FilterType = Enum.RaycastFilterType.Exclude
		P.IgnoreWater = true

		local Filter = {}
		if LocalPlayer.Character then
			Filter[#Filter + 1] = LocalPlayer.Character
		end
		P.FilterDescendantsInstances = Filter

		return P
	end)

	if not OkParams or not Params then
		return false
	end

	local OkRay, Result = pcall(function()
		return workspace:Raycast(Origin, Part.Position - Origin, Params)
	end)

	if not OkRay or not Result or not Result.Instance then
		return false
	end

	local OkDesc, IsTarget = pcall(function()
		return Result.Instance:IsDescendantOf(TargetCharacter)
	end)

	if OkDesc and IsTarget then
		return false
	end

	return true
end

--// Shot payload

local function BuildPayload(Part, Utility)
	local TargetPosition = Part.Position
	local Origin = TargetPosition - Vector3new(0, 5, 0)
	local Facing = CFrameLib.lookAt(Origin, TargetPosition)
	local RX, RY, RZ = Facing:ToOrientation()
	local Orientation = CFrameLib.Angles(RX, RY, RZ)

	local LocalOffset = Part.CFrame:ToObjectSpace(
		CFramenew(TargetPosition + Vector3new(mathrandom(), mathrandom(), mathrandom()))
	)

	return {
		[string.char(0)] = Utility:EncodeCFrame(CFramenew(Origin, TargetPosition) * Orientation),
		[string.char(1)] = Utility:EncodeCFrame(CFramenew(TargetPosition) * Orientation),
		[string.char(2)] = Part,
		[string.char(3)] = Utility:EncodeCFrame(LocalOffset)
	}
end

local function WriteShotPayload(CameraData, Payload)
	if type(CameraData) ~= "table" then
		return Payload
	end

	for Key, Value in pairs(Payload) do
		CameraData[Key] = Value
	end

	return CameraData
end

--// Position desync (нужен, чтобы сервер принял прострел)

local WallbangRuntime = {
	Active = false,
	TargetPlayer = nil,
	Connection = nil,
	StopTask = nil,
	RestoreName = "MaDjugaHook_Rivals_WallbangRestore",
	PendingRoot = nil,
	PendingCFrame = nil,
	PendingVelocity = nil,
	PendingRotVelocity = nil
}

local function RestoreWallbangFrame()
	pcall(function()
		if RunService.UnbindFromRenderStep then
			RunService:UnbindFromRenderStep(WallbangRuntime.RestoreName)
		end
	end)

	local Root = WallbangRuntime.PendingRoot
	if Root and Root.Parent and WallbangRuntime.PendingCFrame then
		pcall(function()
			Root.CFrame = WallbangRuntime.PendingCFrame
			if WallbangRuntime.PendingVelocity ~= nil then
				Root.Velocity = WallbangRuntime.PendingVelocity
			end
			if WallbangRuntime.PendingRotVelocity ~= nil then
				Root.RotVelocity = WallbangRuntime.PendingRotVelocity
			end
		end)
	end

	WallbangRuntime.PendingRoot = nil
	WallbangRuntime.PendingCFrame = nil
	WallbangRuntime.PendingVelocity = nil
	WallbangRuntime.PendingRotVelocity = nil
end

local function StopWallbangDesync()
	WallbangRuntime.Active = false
	WallbangRuntime.TargetPlayer = nil

	if WallbangRuntime.Connection then
		pcall(function()
			WallbangRuntime.Connection:Disconnect()
		end)
		WallbangRuntime.Connection = nil
	end

	if WallbangRuntime.StopTask then
		pcall(function()
			if task and task.cancel then
				task.cancel(WallbangRuntime.StopTask)
			end
		end)
		WallbangRuntime.StopTask = nil
	end

	RestoreWallbangFrame()
end

local function StartWallbangDesync(TargetPlayer)
	if WallbangRuntime.Active and WallbangRuntime.TargetPlayer == TargetPlayer then
		return true, false
	end

	StopWallbangDesync()

	local Character = LocalPlayer.Character
	local Root = Character and Character:FindFirstChild("HumanoidRootPart")
	local TargetRoot = TargetPlayer and TargetPlayer.Character and TargetPlayer.Character:FindFirstChild("HumanoidRootPart")

	if not Root or not TargetRoot or not RunService.Heartbeat then
		return false, false
	end

	WallbangRuntime.Active = true
	WallbangRuntime.TargetPlayer = TargetPlayer

	local OkConnection, Connection = pcall(function()
		return RunService.Heartbeat:Connect(function()
			if not WallbangRuntime.Active then
				return
			end

			local MyCharacter = LocalPlayer.Character
			local MyRoot = MyCharacter and MyCharacter:FindFirstChild("HumanoidRootPart")
			local EnemyRoot = TargetPlayer.Character and TargetPlayer.Character:FindFirstChild("HumanoidRootPart")

			if not MyRoot or not EnemyRoot then
				StopWallbangDesync()
				return
			end

			-- Всегда возвращаем корень на место перед следующим сдвигом,
			-- чтобы не оставить персонажа под картой.
			RestoreWallbangFrame()

			WallbangRuntime.PendingRoot = MyRoot
			WallbangRuntime.PendingCFrame = MyRoot.CFrame
			WallbangRuntime.PendingVelocity = MyRoot.Velocity
			WallbangRuntime.PendingRotVelocity = MyRoot.RotVelocity

			MyRoot.CFrame = EnemyRoot.CFrame * CFramenew(0, -5, 0)

			if RunService.BindToRenderStep then
				pcall(function()
					RunService:BindToRenderStep(WallbangRuntime.RestoreName, 101, RestoreWallbangFrame)
				end)
			end
		end)
	end)

	if not OkConnection or not Connection then
		WallbangRuntime.Active = false
		WallbangRuntime.TargetPlayer = nil
		return false, false
	end

	WallbangRuntime.Connection = Connection
	return true, true
end

local function KeepWallbangAlive(TargetPlayer)
	local Ok, StartedNow = StartWallbangDesync(TargetPlayer)
	if not Ok then
		return false, false
	end

	if WallbangRuntime.StopTask then
		pcall(function()
			if task and task.cancel then
				task.cancel(WallbangRuntime.StopTask)
			end
		end)
	end

	if task and task.delay then
		WallbangRuntime.StopTask = task.delay(0.22, function()
			WallbangRuntime.StopTask = nil
			StopWallbangDesync()
		end)
	end

	return true, StartedNow
end

--// Aimbot Silent Aim integration

local function GetSilentAimTarget()
	local Root = getgenv().MaDjugaHook
	local Aimbot = Root and Root.Aimbot
	if not Aimbot or type(Aimbot.Settings) ~= "table" then
		return nil
	end

	if not Aimbot.Settings.SilentAim or not Aimbot.Settings.Enabled then
		return nil
	end

	local Player = Aimbot.Locked
	local Part = Aimbot.LockedPart
	local Point = Aimbot.SilentPoint

	if Player and Part and Point and Part.Parent and Player.Parent then
		return Player, Part
	end

	return nil
end

--// Wallbang StartShooting wrapper

local function WallbangStartShooting(self, ...)
	local Original = OriginalStartShooting
	if not Original then
		return nil
	end

	local Results = table.pack(Original(self, ...))

	local function PassThrough()
		return table.unpack(Results, 1, Results.n)
	end

	local Root = getgenv().MaDjugaHook
	if not Root or Root.Rivals ~= Environment then
		return PassThrough()
	end

	local Settings = Environment.Settings

	if not self or not self.ClientFighter or not self.ClientFighter.IsLocalPlayer then
		return PassThrough()
	end

	if Results[1] ~= true or Results[2] ~= "StartShooting" then
		return PassThrough()
	end

	local TargetPlayer, Part = GetSilentAimTarget()
	local IsSilent = TargetPlayer ~= nil

	if not IsSilent then
		if not Settings.WallPenetration then
			return PassThrough()
		end
		TargetPlayer, Part = AcquireTarget(DuelControllerRef)
	end

	if not TargetPlayer or not Part or not Part.Parent then
		return PassThrough()
	end

	local LocalCharacter = LocalPlayer.Character
	local LocalRoot = LocalCharacter and LocalCharacter:FindFirstChild("HumanoidRootPart")
	if not LocalRoot then
		return PassThrough()
	end

	local Blocked = IsBlocked(LocalRoot.Position, TargetPlayer.Character, Part)

	if not IsSilent and not Blocked then
		-- Цель видна: обычный выстрел не трогаем
		return PassThrough()
	end

	if Blocked then
		if not Settings.WallPenetration then
			return PassThrough()
		end

		if mathrandom(1, 100) > Settings.WallPenetrationChance then
			return PassThrough()
		end

		if Settings.WallPenetrationDesync then
			local OkAlive, StartedNow = KeepWallbangAlive(TargetPlayer)
			if not OkAlive then
				return PassThrough()
			end

			if StartedNow and task and task.wait then
				task.wait(0.10)
			end

			if not WallbangRuntime.Active or not Part.Parent then
				return PassThrough()
			end
		end
	end

	local OkPayload, Payload = pcall(BuildPayload, Part, Environment.Utility)
	if not OkPayload or not Payload then
		return PassThrough()
	end

	Results[3] = WriteShotPayload(Results[3], Payload)
	Results[4] = true
	Results.n = mathmax(Results.n, 4)

	return table.unpack(Results, 1, Results.n)
end

--// Hook management

local function TryInstallHook()
	if Environment.Hooked then
		return true
	end

	local Gun, Utility, DuelController = ResolveGameModules()
	if not Gun or not Utility then
		return false
	end

	Environment.Utility = Utility
	DuelControllerRef = DuelController

	local OkHook = pcall(function()
		OriginalStartShooting = Gun.StartShooting
		Gun.StartShooting = WallbangStartShooting
	end)

	if not OkHook then
		OriginalStartShooting = nil
		return false
	end

	ActiveGun = Gun
	Environment.Hooked = true
	Environment.Available = true
	return true
end

local function RemoveHook()
	if not Environment.Hooked then
		return
	end

	StopWallbangDesync()

	if ActiveGun and OriginalStartShooting then
		pcall(function()
			if ActiveGun.StartShooting == WallbangStartShooting then
				ActiveGun.StartShooting = OriginalStartShooting
			end
		end)
	end

	ActiveGun = nil
	OriginalStartShooting = nil
	Environment.Hooked = false
end

--// Watcher: пытается найти модули Rivals и повесить хук

local LastInstallAttempt = 0

local function ConnectWatcher()
	if Environment.WatcherConnection then
		return
	end

	if not RunService.Heartbeat then
		return
	end

	pcall(function()
		Environment.WatcherConnection = RunService.Heartbeat:Connect(function()
			if Environment.Hooked then
				return
			end

			local Now = os.clock()
			if Now - LastInstallAttempt < 1 then
				return
			end
			LastInstallAttempt = Now

			pcall(TryInstallHook)
		end)
	end)
end

--// Functions

function Environment.Functions:Exit()
	if Environment.WatcherConnection then
		pcall(function()
			Environment.WatcherConnection:Disconnect()
		end)
		Environment.WatcherConnection = nil
	end

	RemoveHook()
	StopWallbangDesync()

	if getgenv().MaDjugaHook and getgenv().MaDjugaHook.Rivals == Environment then
		getgenv().MaDjugaHook.Rivals = nil
	end
end

function Environment.Functions:Restart()
	StopWallbangDesync()
	RemoveHook()
	ConnectWatcher()
	pcall(TryInstallHook)
end

function Environment.Functions:ResetSettings()
	StopWallbangDesync()
	Environment.Settings = CreateDefaultSettings()
end

function Environment.Functions:SyncState()
	if (not Environment.Settings.WallPenetration or not Environment.Settings.WallPenetrationDesync) and WallbangRuntime.Active then
		StopWallbangDesync()
	end

	if not Environment.Hooked then
		pcall(TryInstallHook)
	end
end

--// Start

ConnectWatcher()
pcall(TryInstallHook)
]===]

MaDjugaHookModules.Configs = [===[
--[[

	MaDjugaHook - Configs (автосохранение + именованные конфиги)

	- Автосохранение всех настроек (Aimbot, Wall Hack, Rivals) каждые ~0.75 сек,
	  при потере фокуса окна и при выходе. Даже если закрыть чит без «Save»,
	  настройки останутся и восстановятся при следующем запуске.
	- Именованные конфиги в папке MaDjugaHook/configs (writefile/readfile экзекутора).
	- Активный именованный конфиг тоже автосохраняется при изменениях.

]]

--// Cache

local getgenv, pcall, type, pairs, tostring, string, table, math = getgenv, pcall, type, pairs, tostring, string, table, math
local Color3new = Color3.new
local writefile, readfile, isfile, listfiles, delfile, makefolder = writefile, readfile, isfile, listfiles, delfile, makefolder

--// Launching checks

getgenv().MaDjugaHook = getgenv().MaDjugaHook or {}

if getgenv().MaDjugaHook.Configs then
	return
end

--// Services

local HttpService = nil
do
	local Ok, Service = pcall(function()
		return game:GetService("HttpService")
	end)
	if Ok then
		HttpService = Service
	end
end

local UserInputService = nil
do
	local Ok, Service = pcall(function()
		return game:GetService("UserInputService")
	end)
	if Ok then
		UserInputService = Service
	end
end

local RunService = nil
do
	local Ok, Service = pcall(function()
		return game:GetService("RunService")
	end)
	if Ok then
		RunService = Service
	end
end

--// Files

local ROOT_DIR = "MaDjugaHook"
local CONFIG_DIR = ROOT_DIR .. "/configs"
local AUTOSAVE_FILE = ROOT_DIR .. "/autosave.json"
local INDEX_FILE = CONFIG_DIR .. "/index.json"
local MemoryFiles = {}

local function EnsureFolders()
	if type(makefolder) == "function" then
		pcall(makefolder, ROOT_DIR)
		pcall(makefolder, CONFIG_DIR)
	end
end

local function FileRead(Path)
	if type(readfile) == "function" then
		local Ok, Data = pcall(readfile, Path)
		if Ok and type(Data) == "string" then
			return Data
		end
	end
	return MemoryFiles[Path]
end

local function FileWrite(Path, Content)
	MemoryFiles[Path] = Content
	if type(writefile) == "function" then
		EnsureFolders()
		local Ok, Err = pcall(writefile, Path, Content)
		if not Ok then
			return false, Err
		end
		return true
	end
	return true
end

local function FileExists(Path)
	if MemoryFiles[Path] ~= nil then
		return true
	end
	if type(isfile) == "function" then
		local Ok, Exists = pcall(isfile, Path)
		if Ok then
			return Exists == true
		end
	end
	if type(readfile) == "function" then
		local Ok, Data = pcall(readfile, Path)
		return Ok and Data ~= nil
	end
	return false
end

local function FileDelete(Path)
	MemoryFiles[Path] = nil
	if type(delfile) == "function" then
		pcall(delfile, Path)
	end
end

local function FileList(Dir)
	local Files = {}
	if type(listfiles) == "function" then
		local Ok, Listed = pcall(listfiles, Dir)
		if Ok and type(Listed) == "table" then
			for _, Path in ipairs(Listed) do
				Files[#Files + 1] = Path
			end
		end
	end
	local Prefix = Dir .. "/"
	for Path in pairs(MemoryFiles) do
		if string.sub(Path, 1, #Prefix) == Prefix then
			Files[#Files + 1] = Path
		end
	end
	return Files
end

--// JSON

local function JSONEncode(Value)
	if not HttpService or type(HttpService.JSONEncode) ~= "function" then
		return nil
	end
	local Ok, Result = pcall(function()
		return HttpService:JSONEncode(Value)
	end)
	if Ok and type(Result) == "string" then
		return Result
	end
	return nil
end

local function JSONDecode(Text)
	if type(Text) ~= "string" or not HttpService or type(HttpService.JSONDecode) ~= "function" then
		return nil
	end
	local Ok, Result = pcall(function()
		return HttpService:JSONDecode(Text)
	end)
	if Ok then
		return Result
	end
	return nil
end

--// Config names

local function SanitizeName(Name)
	Name = tostring(Name or "")
	Name = string.gsub(Name, "^%s+", "")
	Name = string.gsub(Name, "%s+$", "")
	Name = string.gsub(Name, "[\\/:*?\"<>|]", "_")
	Name = string.gsub(Name, "%c", "")
	if #Name > 40 then
		Name = string.sub(Name, 1, 40)
	end
	if Name == "" then
		Name = "default"
	end
	return Name
end

local function ConfigPath(Name)
	return CONFIG_DIR .. "/" .. SanitizeName(Name) .. ".json"
end

local function Contains(List, Value)
	for _, Item in ipairs(List) do
		if Item == Value then
			return true
		end
	end
	return false
end

local function ReadIndex()
	local Raw = FileRead(INDEX_FILE)
	local Decoded = Raw and JSONDecode(Raw) or nil
	if type(Decoded) ~= "table" then
		return {}
	end
	local Out = {}
	for _, Name in ipairs(Decoded) do
		if type(Name) == "string" then
			Out[#Out + 1] = Name
		end
	end
	return Out
end

local function WriteIndex(List)
	local Encoded = JSONEncode(List)
	if Encoded then
		FileWrite(INDEX_FILE, Encoded)
	end
end

local function AddToIndex(Name)
	local List = ReadIndex()
	if not Contains(List, Name) then
		List[#List + 1] = Name
		WriteIndex(List)
	end
end

local function RemoveFromIndex(Name)
	local List = ReadIndex()
	local Filtered = {}
	for _, Item in ipairs(List) do
		if Item ~= Name then
			Filtered[#Filtered + 1] = Item
		end
	end
	WriteIndex(Filtered)
end

local function ListConfigs()
	local Seen, Out = {}, {}
	local function Add(Name)
		if type(Name) ~= "string" or Name == "" or Name == "index" then
			return
		end
		if not Seen[Name] then
			Seen[Name] = true
			Out[#Out + 1] = Name
		end
	end

	for _, Path in ipairs(FileList(CONFIG_DIR)) do
		local Base = string.match(Path, "([^/\\]+)%.json$")
		if Base and Base ~= "index" and FileExists(CONFIG_DIR .. "/" .. Base .. ".json") then
			Add(Base)
		end
	end
	for _, Name in ipairs(ReadIndex()) do
		if FileExists(ConfigPath(Name)) then
			Add(SanitizeName(Name))
		end
	end

	table.sort(Out)
	return Out
end

--// Snapshot (plain tables + colors as {R,G,B})

local AimbotFOVColors = { Color = true, LockedColor = true }
local ChamsColors = { Color = true }
local ESPColors = { TextColor = true, OutlineColor = true }
local TracersColors = { Color = true }
local BoxColors = { Color = true }
local HeadDotColors = { Color = true }
local HealthBarColors = { OutlineColor = true }
local CrosshairColors = { Color = true, CenterDotColor = true }

local function ColorToTable(Color)
	if type(Color) == "table" and Color.R ~= nil and Color.G ~= nil and Color.B ~= nil then
		return { R = Color.R, G = Color.G, B = Color.B }
	end
	return nil
end

local function TableToColor(Value)
	if type(Value) == "table" and type(Value.R) == "number" and type(Value.G) == "number" and type(Value.B) == "number" then
		local Ok, Color = pcall(Color3new, Value.R, Value.G, Value.B)
		if Ok then
			return Color
		end
	end
	return nil
end

local function CopyTable(Source, ColorFields)
	local Out = {}
	if type(Source) ~= "table" then
		return Out
	end

	for Key, Value in pairs(Source) do
		local ValueType = type(Value)
		if ValueType == "number" or ValueType == "string" or ValueType == "boolean" then
			Out[Key] = Value
		elseif ColorFields and ColorFields[Key] then
			local ColorTable = ColorToTable(Value)
			if ColorTable then
				Out[Key] = ColorTable
			end
		end
	end

	return Out
end

local function ApplyTable(Target, Saved, ColorFields)
	if type(Target) ~= "table" or type(Saved) ~= "table" then
		return
	end

	for Key, Value in pairs(Saved) do
		if ColorFields and ColorFields[Key] then
			local Color = TableToColor(Value)
			if Color then
				Target[Key] = Color
			end
		else
			local ValueType = type(Value)
			if ValueType == "number" or ValueType == "string" or ValueType == "boolean" then
				if Target[Key] == nil or type(Target[Key]) == ValueType then
					Target[Key] = Value
				end
			end
		end
	end
end

local function BuildSnapshot()
	local Root = getgenv().MaDjugaHook
	if type(Root) ~= "table" then
		return nil
	end

	local Data = { Version = 1 }

	if type(Root.Aimbot) == "table" then
		Data.Aimbot = {
			Settings = CopyTable(Root.Aimbot.Settings),
			FOVSettings = CopyTable(Root.Aimbot.FOVSettings, AimbotFOVColors)
		}
	end

	if type(Root.WallHack) == "table" then
		local WallHack = Root.WallHack
		local Visuals = type(WallHack.Visuals) == "table" and WallHack.Visuals or {}
		local Crosshair = type(WallHack.Crosshair) == "table" and WallHack.Crosshair or {}

		Data.WallHack = {
			Settings = CopyTable(WallHack.Settings),
			Visuals = {
				ChamsSettings = CopyTable(Visuals.ChamsSettings, ChamsColors),
				ESPSettings = CopyTable(Visuals.ESPSettings, ESPColors),
				TracersSettings = CopyTable(Visuals.TracersSettings, TracersColors),
				BoxSettings = CopyTable(Visuals.BoxSettings, BoxColors),
				HeadDotSettings = CopyTable(Visuals.HeadDotSettings, HeadDotColors),
				HealthBarSettings = CopyTable(Visuals.HealthBarSettings, HealthBarColors)
			},
			Crosshair = {
				Settings = CopyTable(Crosshair.Settings, CrosshairColors)
			}
		}
	end

	if type(Root.Rivals) == "table" and type(Root.Rivals.Settings) == "table" then
		Data.Rivals = {
			Settings = CopyTable(Root.Rivals.Settings)
		}
	end

	return Data
end

local function ApplySnapshot(Data)
	local Root = getgenv().MaDjugaHook
	if type(Root) ~= "table" or type(Data) ~= "table" then
		return false
	end

	if type(Data.Aimbot) == "table" and type(Root.Aimbot) == "table" then
		ApplyTable(Root.Aimbot.Settings, Data.Aimbot.Settings)
		ApplyTable(Root.Aimbot.FOVSettings, Data.Aimbot.FOVSettings, AimbotFOVColors)
	end

	if type(Data.WallHack) == "table" and type(Root.WallHack) == "table" then
		local Saved = Data.WallHack
		local WallHack = Root.WallHack

		ApplyTable(WallHack.Settings, Saved.Settings)

		if type(Saved.Visuals) == "table" and type(WallHack.Visuals) == "table" then
			local Visuals = WallHack.Visuals
			local SavedVisuals = Saved.Visuals
			ApplyTable(Visuals.ChamsSettings, SavedVisuals.ChamsSettings, ChamsColors)
			ApplyTable(Visuals.ESPSettings, SavedVisuals.ESPSettings, ESPColors)
			ApplyTable(Visuals.TracersSettings, SavedVisuals.TracersSettings, TracersColors)
			ApplyTable(Visuals.BoxSettings, SavedVisuals.BoxSettings, BoxColors)
			ApplyTable(Visuals.HeadDotSettings, SavedVisuals.HeadDotSettings, HeadDotColors)
			ApplyTable(Visuals.HealthBarSettings, SavedVisuals.HealthBarSettings, HealthBarColors)
		end

		if type(Saved.Crosshair) == "table" and type(WallHack.Crosshair) == "table" then
			ApplyTable(WallHack.Crosshair.Settings, Saved.Crosshair.Settings, CrosshairColors)
		end
	end

	if type(Data.Rivals) == "table" and type(Root.Rivals) == "table" then
		ApplyTable(Root.Rivals.Settings, Data.Rivals.Settings)
		if type(Root.Rivals.Functions) == "table" and type(Root.Rivals.Functions.SyncState) == "function" then
			pcall(Root.Rivals.Functions.SyncState)
		end
	end

	if type(Root.SyncUI) == "function" then
		pcall(Root.SyncUI)
	end

	return true
end

--// Environment

local Environment = {
	Settings = {
		AutoSaveInterval = 0.75
	},
	ActiveConfig = nil,
	LastSavedJSON = nil,
	Running = true,
	Functions = {}
}

getgenv().MaDjugaHook.Configs = Environment

--// Helpers for save/load

local function EncodeAll()
	local Snapshot = BuildSnapshot()
	if not Snapshot then
		return nil, nil
	end
	local Auto = JSONEncode({ Meta = { ActiveConfig = Environment.ActiveConfig }, Data = Snapshot })
	if not Auto then
		return nil, nil
	end
	local Named = nil
	if Environment.ActiveConfig then
		Named = JSONEncode({ Meta = { Name = Environment.ActiveConfig }, Data = Snapshot })
	end
	return Auto, Named
end

local function WriteAutosave(Auto)
	if not Auto then
		return false
	end
	local Ok = FileWrite(AUTOSAVE_FILE, Auto)
	if Ok then
		Environment.LastSavedJSON = Auto
	end
	return Ok
end

local function WriteNamed(Name, Named)
	if not Named or not Name then
		return false
	end
	local Ok = FileWrite(ConfigPath(Name), Named)
	if Ok then
		AddToIndex(SanitizeName(Name))
	end
	return Ok
end

--// Public functions

function Environment.Functions:Save(Name)
	local Clean = SanitizeName(Name)
	Environment.ActiveConfig = Clean

	local Auto, Named = EncodeAll()
	if not Auto or not Named then
		return false, "JSON недоступен"
	end

	local Ok, Err = WriteNamed(Clean, Named)
	if not Ok then
		return false, Err or "не удалось записать файл"
	end

	WriteAutosave(Auto)
	return true
end

function Environment.Functions:Load(Name)
	local Clean = SanitizeName(Name)
	local Raw = FileRead(ConfigPath(Clean))
	if not Raw then
		return false, "конфиг не найден"
	end

	local Decoded = JSONDecode(Raw)
	local Data = nil
	if type(Decoded) == "table" then
		Data = Decoded.Data or Decoded
	end
	if type(Data) ~= "table" then
		return false, "файл конфига повреждён"
	end

	Environment.ActiveConfig = Clean
	ApplySnapshot(Data)

	local Auto = EncodeAll()
	WriteAutosave(Auto)
	return true
end

function Environment.Functions:Delete(Name)
	local Clean = SanitizeName(Name)
	FileDelete(ConfigPath(Clean))
	RemoveFromIndex(Clean)

	if Environment.ActiveConfig == Clean then
		Environment.ActiveConfig = nil
		local Auto = EncodeAll()
		WriteAutosave(Auto)
	end

	return true
end

function Environment.Functions:List()
	return ListConfigs()
end

function Environment.Functions:SaveAutoNow()
	local Auto, Named = EncodeAll()
	if not Auto then
		return false
	end
	if Environment.ActiveConfig and Named then
		WriteNamed(Environment.ActiveConfig, Named)
	end
	return WriteAutosave(Auto)
end

function Environment.Functions:AutoTick()
	if not Environment.Running then
		return
	end

	local Auto, Named = EncodeAll()
	if not Auto then
		return
	end

	if Auto ~= Environment.LastSavedJSON then
		WriteAutosave(Auto)
		if Environment.ActiveConfig and Named then
			WriteNamed(Environment.ActiveConfig, Named)
		end
	end
end

function Environment.Functions:Stop()
	Environment.Running = false

	if Environment.TickConnection then
		pcall(function()
			Environment.TickConnection:Disconnect()
		end)
		Environment.TickConnection = nil
	end

	if Environment.FocusConnection then
		pcall(function()
			Environment.FocusConnection:Disconnect()
		end)
		Environment.FocusConnection = nil
	end
end

setmetatable(Environment.Functions, {
	__newindex = warn
})

--// Restore autosave at launch

do
	EnsureFolders()
	local Raw = FileRead(AUTOSAVE_FILE)
	if Raw then
		local Decoded = JSONDecode(Raw)
		if type(Decoded) == "table" and type(Decoded.Data) == "table" then
			local Meta = Decoded.Meta
			if type(Meta) == "table" and type(Meta.ActiveConfig) == "string" and Meta.ActiveConfig ~= "" then
				Environment.ActiveConfig = Meta.ActiveConfig
			end
			ApplySnapshot(Decoded.Data)
		end
	end
	Environment.LastSavedJSON = select(1, EncodeAll()) or Environment.LastSavedJSON
end

--// Autosave watcher

if UserInputService and UserInputService.WindowFocusReleased then
	pcall(function()
		Environment.FocusConnection = UserInputService.WindowFocusReleased:Connect(function()
			if Environment.Running then
				pcall(Environment.Functions.SaveAutoNow, Environment.Functions)
			end
		end)
	end)
end

-- Тикер автосохранения на Heartbeat (не блокирует поток и работает даже
-- если экзекутор не поддерживает task.spawn/task.wait)
if RunService and RunService.Heartbeat then
	local LastTick = os.clock()
	pcall(function()
		Environment.TickConnection = RunService.Heartbeat:Connect(function()
			if not Environment.Running then
				return
			end

			local Now = os.clock()
			local Interval = Environment.Settings.AutoSaveInterval or 0.75
			if Now - LastTick < Interval then
				return
			end
			LastTick = Now

			local Ok, Err = pcall(Environment.Functions.AutoTick, Environment.Functions)
			if not Ok then
				warn("[MaDjugaHook] Configs: " .. tostring(Err))
			end
		end)
	end)
end
]===]

getgenv().MaDjugaHookModules = MaDjugaHookModules

local MainSource = [===[
--[[

	MaDjugaHook

]]

--// Cache

local loadstring, getgenv, setclipboard, tablefind, UserInputService = loadstring, getgenv, setclipboard, table.find, game:GetService("UserInputService")

--// Loaded check

if getgenv().MaDjugaHook then
	return
end

--// Environment

getgenv().MaDjugaHook = {}

--// Load Modules

local MaDjugaHookModules = getgenv().MaDjugaHookModules
local MODULE_BASE_URL = "https://raw.githubusercontent.com/jonnypups/fallen-ext/main/"

local function LoadModule(Key, FileName)
	if MaDjugaHookModules and MaDjugaHookModules[Key] then
		loadstring(MaDjugaHookModules[Key])()
	else
		loadstring(game:HttpGet(MODULE_BASE_URL .. FileName))()
	end
end

local RIVALS_PLACE_ID, RIVALS_GAME_ID = 17625359962, 6035872082

local function IsRivalsGame()
	local OkPlace, PlaceId = pcall(function()
		return game.PlaceId
	end)
	if OkPlace and PlaceId == RIVALS_PLACE_ID then
		return true
	end

	local OkGame, GameId = pcall(function()
		return game.GameId
	end)
	return OkGame and GameId == RIVALS_GAME_ID
end

LoadModule("Aimbot", "MaDjugaHook-Aimbot.lua")
LoadModule("WallHack", "MaDjugaHook-WallHack.lua")

local IsRivals = IsRivalsGame()
if IsRivals then
	LoadModule("Rivals", "MaDjugaHook-Rivals.lua")
end

LoadModule("Configs", "MaDjugaHook-Configs.lua")

--// Variables

local Library = loadstring(game:GetObjects("rbxassetid://7657867786")[1].Source)() -- UI Library
local Root = getgenv().MaDjugaHook
local Aimbot, WallHack = Root.Aimbot, Root.WallHack
local Rivals = Root.Rivals
local Configs = Root.Configs
local Parts, Fonts, TracersType = {"Head", "HumanoidRootPart", "Torso", "Left Arm", "Right Arm", "Left Leg", "Right Leg", "LeftHand", "RightHand", "LeftLowerArm", "RightLowerArm", "LeftUpperArm", "RightUpperArm", "LeftFoot", "LeftLowerLeg", "UpperTorso", "LeftUpperLeg", "RightFoot", "RightLowerLeg", "LowerTorso", "RightUpperLeg"}, {"UI", "System", "Plex", "Monospace"}, {"Bottom", "Center", "Mouse"}

if IsRivals and not Rivals then
	IsRivals = false
end

--// Keybind capture system (нажатие любой клавиши / кнопки мыши / тача)

local BindState = { Active = false, Callback = nil, Connection = nil, Gui = nil, StartedAt = 0 }
local BindAPI = {}

local function DestroyBindGui()
	if BindState.Gui then
		pcall(function()
			BindState.Gui:Destroy()
		end)
		BindState.Gui = nil
	end
end

local function StopBindCapture()
	if BindState.Connection then
		pcall(function()
			BindState.Connection:Disconnect()
		end)
		BindState.Connection = nil
	end

	BindState.Active = false
	BindState.Callback = nil
	DestroyBindGui()
end

local function CreateBindGui()
	-- Оверлей может быть недоступен (например, в тестовом окружении) — не критично
	pcall(function()
		local PlayerGui = game:GetService("Players").LocalPlayer:WaitForChild("PlayerGui")

		local Gui = Instance.new("ScreenGui")
		Gui.Name = "MaDjugaHook_BindOverlay"
		Gui.ResetOnSpawn = false
		Gui.IgnoreGuiInset = true
		Gui.DisplayOrder = 999999
		Gui.Parent = PlayerGui

		local Backdrop = Instance.new("Frame")
		Backdrop.Size = UDim2.fromScale(1, 1)
		Backdrop.BackgroundColor3 = Color3.fromRGB(26, 11, 19)
		Backdrop.BackgroundTransparency = 0.35
		Backdrop.BorderSizePixel = 0
		Backdrop.Parent = Gui

		local Panel = Instance.new("Frame")
		Panel.AnchorPoint = Vector2.new(0.5, 0.5)
		Panel.Position = UDim2.fromScale(0.5, 0.5)
		Panel.Size = UDim2.fromOffset(430, 120)
		Panel.BackgroundColor3 = Color3.fromRGB(36, 16, 27)
		Panel.BorderSizePixel = 0
		Panel.Parent = Gui

		local Corner = Instance.new("UICorner")
		Corner.CornerRadius = UDim.new(0, 10)
		Corner.Parent = Panel

		local Stroke = Instance.new("UIStroke")
		Stroke.Color = Color3.fromRGB(122, 44, 79)
		Stroke.Thickness = 1.5
		Stroke.Parent = Panel

		local Title = Instance.new("TextLabel")
		Title.Size = UDim2.new(1, -24, 0, 42)
		Title.Position = UDim2.new(0, 12, 0, 16)
		Title.BackgroundTransparency = 1
		Title.Font = Enum.Font.GothamBold
		Title.TextSize = 18
		Title.TextColor3 = Color3.fromRGB(234, 220, 226)
		Title.Text = "Нажмите любую клавишу или кнопку мыши"
		Title.Parent = Panel

		local Hint = Instance.new("TextLabel")
		Hint.Size = UDim2.new(1, -24, 0, 36)
		Hint.Position = UDim2.new(0, 12, 0, 62)
		Hint.BackgroundTransparency = 1
		Hint.Font = Enum.Font.Gotham
		Hint.TextSize = 14
		Hint.TextColor3 = Color3.fromRGB(226, 76, 138)
		Hint.Text = "Клавиатура, мышь, геймпад или тач. Escape — отмена."
		Hint.Parent = Panel

		BindState.Gui = Gui
	end)
end

local function NormalizeBoundInput(Input)
	if not Input then
		return nil
	end

	local KeyCode = Input.KeyCode
	if KeyCode ~= nil and KeyCode ~= Enum.KeyCode.Unknown then
		local KeyName = KeyCode.Name
		if KeyName == "Escape" then
			return "CANCEL"
		end
		if KeyName ~= "Unknown" then
			return KeyName
		end
	end

	local InputType = Input.UserInputType
	if InputType ~= nil then
		local TypeName = InputType.Name
		if TypeName == "MouseButton1" or TypeName == "MouseButton2" or TypeName == "MouseButton3" or TypeName == "Touch" or string.match(TypeName, "^Gamepad") then
			return TypeName
		end
	end

	return nil
end

local function StartBindCapture(Callback)
	if type(Callback) ~= "function" then
		return
	end

	StopBindCapture()

	BindState.Active = true
	BindState.Callback = Callback
	BindState.StartedAt = os.clock()
	CreateBindGui()

	local Ok, Connection = pcall(function()
		return UserInputService.InputBegan:Connect(function(Input)
			if not BindState.Active or Input == nil then
				return
			end

			-- Игнорируем клик/тап, которым была нажата сама кнопка «Bind»
			if (Input.UserInputType == Enum.UserInputType.MouseButton1 or Input.UserInputType == Enum.UserInputType.Touch)
				and os.clock() - BindState.StartedAt < 0.2 then
				return
			end

			local Name = NormalizeBoundInput(Input)
			if not Name then
				return
			end

			local Callback = BindState.Callback
			StopBindCapture()

			if Name ~= "CANCEL" and Callback then
				Callback(Name)
			end
		end)
	end)

	if Ok and Connection then
		BindState.Connection = Connection
	else
		StopBindCapture()
	end
end

BindAPI.Capture = StartBindCapture
BindAPI.Stop = StopBindCapture
BindAPI.Normalize = NormalizeBoundInput
Root.Bind = BindAPI

--// Frame

local IsShuttingDown = false

local function ShutdownHook()
	if IsShuttingDown then
		return
	end
	IsShuttingDown = true

	pcall(function()
		if Root.Bind and Root.Bind.Stop then
			Root.Bind.Stop()
		end
	end)
	pcall(function()
		if Configs and Configs.Functions and Configs.Functions.SaveAutoNow then
			Configs.Functions:SaveAutoNow()
		end
	end)
	pcall(function()
		if Configs and Configs.Functions and Configs.Functions.Stop then
			Configs.Functions:Stop()
		end
	end)
	pcall(function()
		if Aimbot and Aimbot.Functions then
			Aimbot.Functions:Exit()
		end
	end)
	pcall(function()
		if WallHack and WallHack.Functions then
			WallHack.Functions:Exit()
		end
	end)
	pcall(function()
		if Rivals and Rivals.Functions then
			Rivals.Functions:Exit()
		end
	end)

	if getgenv().MaDjugaHook == Root then
		getgenv().MaDjugaHook = nil
	end
end

Library.UnloadCallback = ShutdownHook

local MainFrame = Library:CreateWindow({
	Name = "MaDjugaHook",
	Themeable = {
		Image = "7059346386",
		Info = "MaDjugaHook",
		Credit = false
	},
	Background = "",
	Theme = [[{"__Designer.Colors.topGradient":"24101B","__Designer.Colors.section":"E24C8A","__Designer.Colors.hoveredOptionBottom":"C93B77","__Designer.Background.ImageAssetID":"rbxassetid://4427304036","__Designer.Colors.selectedOption":"7A2C4F","__Designer.Colors.unselectedOption":"24101B","__Designer.Files.WorkspaceFile":"MaDjugaHook","__Designer.Colors.unhoveredOptionTop":"2A1220","__Designer.Colors.outerBorder":"5A2340","__Designer.Background.ImageColor":"E24C8A","__Designer.Colors.tabText":"D9A7BC","__Designer.Colors.elementBorder":"2E1422","__Designer.Background.ImageTransparency":100,"__Designer.Colors.background":"1A0B13","__Designer.Colors.innerBorder":"3A1B2C","__Designer.Colors.bottomGradient":"1A0B13","__Designer.Colors.sectionBackground":"2B1320","__Designer.Colors.hoveredOptionTop":"E24C8A","__Designer.Colors.otherElementText":"A86B86","__Designer.Colors.main":"E24C8A","__Designer.Colors.elementText":"EADCE2","__Designer.Colors.unhoveredOptionBottom":"1F0D17","__Designer.Background.UseBackgroundImage":false}]]
})

--// Tabs

local AimbotTab = MainFrame:CreateTab({
	Name = "Aimbot"
})

local VisualsTab = MainFrame:CreateTab({
	Name = "Visuals"
})

local CrosshairTab = MainFrame:CreateTab({
	Name = "Crosshair"
})

local ConfigsTab = MainFrame:CreateTab({
	Name = "Configs"
})

local RivalsTab = nil
if IsRivals and Rivals then
	RivalsTab = MainFrame:CreateTab({
		Name = "Rivals"
	})
end

local FunctionsTab = MainFrame:CreateTab({
	Name = "Functions"
})

--// Aimbot Sections

local Values = AimbotTab:CreateSection({
	Name = "Values"
})

local Checks = AimbotTab:CreateSection({
	Name = "Checks"
})

local ThirdPerson = AimbotTab:CreateSection({
	Name = "Third Person"
})

local AimModes = AimbotTab:CreateSection({
	Name = "Mouse / Silent Aim / Prediction"
})

local KeybindSection = AimbotTab:CreateSection({
	Name = "Trigger Bind",
	Side = "Right"
})

local FOV_Values = AimbotTab:CreateSection({
	Name = "Field Of View",
	Side = "Right"
})

local FOV_Appearance = AimbotTab:CreateSection({
	Name = "FOV Circle Appearance",
	Side = "Right"
})

--// Visuals Sections

local WallHackChecks = VisualsTab:CreateSection({
	Name = "Checks"
})

local ESPSettings = VisualsTab:CreateSection({
	Name = "ESP Settings"
})

local BoxesSettings = VisualsTab:CreateSection({
	Name = "Boxes Settings"
})

local ChamsSettings = VisualsTab:CreateSection({
	Name = "Chams Settings"
})

local TracersSettings = VisualsTab:CreateSection({
	Name = "Tracers Settings",
	Side = "Right"
})

local HeadDotsSettings = VisualsTab:CreateSection({
	Name = "Head Dots Settings",
	Side = "Right"
})

local HealthBarSettings = VisualsTab:CreateSection({
	Name = "Health Bar Settings",
	Side = "Right"
})

--// Crosshair Sections

local CrosshairSettings = CrosshairTab:CreateSection({
	Name = "Settings"
})

local CrosshairSettings_CenterDot = CrosshairTab:CreateSection({
	Name = "Center Dot Settings",
	Side = "Right"
})

--// Configs Sections

local ConfigsSection = ConfigsTab:CreateSection({
	Name = "Configs (сохранение и загрузка)"
})

local ConfigsSavedSection = ConfigsTab:CreateSection({
	Name = "Saved Configs",
	Side = "Right"
})

--// Rivals Sections (только в игре Rivals)

local RivalsWallPenSection = nil
local RivalsTargetSection = nil
if RivalsTab and Rivals then
	RivalsWallPenSection = RivalsTab:CreateSection({
		Name = "Wall Penetration (прострелы сквозь стены)"
	})

	RivalsTargetSection = RivalsTab:CreateSection({
		Name = "Wall Penetration Aim",
		Side = "Right"
	})
end

--// Functions Sections

local FunctionsSection = FunctionsTab:CreateSection({
	Name = "Functions"
})

--// Aimbot Values

Values:AddToggle({
	Name = "Enabled",
	Value = Aimbot.Settings.Enabled,
	Callback = function(New, Old)
		Aimbot.Settings.Enabled = New
	end
}).Default = Aimbot.Settings.Enabled

Values:AddToggle({
	Name = "Toggle",
	Value = Aimbot.Settings.Toggle,
	Callback = function(New, Old)
		Aimbot.Settings.Toggle = New
	end
}).Default = Aimbot.Settings.Toggle

Aimbot.Settings.LockPart = Parts[1]; Values:AddDropdown({
	Name = "Lock Part",
	Value = Parts[1],
	Callback = function(New, Old)
		Aimbot.Settings.LockPart = New
	end,
	List = Parts,
	Nothing = "Head"
}).Default = Parts[1]

Values:AddSlider({
	Name = "Sensitivity",
	Value = Aimbot.Settings.Sensitivity,
	Callback = function(New, Old)
		Aimbot.Settings.Sensitivity = New
	end,
	Min = 0,
	Max = 1,
	Decimals = 2
}).Default = Aimbot.Settings.Sensitivity

--// Aimbot Modes (Mouse Aim / Silent Aim / Prediction)

AimModes:AddToggle({
	Name = "Mouse Aim (mousemoverel)",
	Value = Aimbot.Settings.MouseAim,
	Callback = function(New, Old)
		Aimbot.Settings.MouseAim = New
	end
}).Default = Aimbot.Settings.MouseAim

AimModes:AddToggle({
	Name = "Silent Aim (камера не двигается)",
	Value = Aimbot.Settings.SilentAim,
	Callback = function(New, Old)
		Aimbot.Settings.SilentAim = New
	end
}).Default = Aimbot.Settings.SilentAim

AimModes:AddToggle({
	Name = "Prediction (упреждение)",
	Value = Aimbot.Settings.Prediction,
	Callback = function(New, Old)
		Aimbot.Settings.Prediction = New
	end
}).Default = Aimbot.Settings.Prediction

AimModes:AddSlider({
	Name = "Prediction Speed (studs/s)",
	Value = Aimbot.Settings.PredictionSpeed,
	Callback = function(New, Old)
		Aimbot.Settings.PredictionSpeed = New
	end,
	Min = 100,
	Max = 2000,
	Decimals = 1 -- 0 нельзя: в UI-библиотеке баг (tostring(nil) -> 'nil' -> %0.nilf)
}).Default = Aimbot.Settings.PredictionSpeed

--// Trigger Key (нажатие любой клавиши / кнопки мыши / тача)

local TriggerKeyButton = nil

local function UpdateTriggerKeyButton()
	if TriggerKeyButton and TriggerKeyButton.SetText then
		pcall(function()
			TriggerKeyButton:SetText("Trigger Key: " .. tostring(Aimbot.Settings.TriggerKey))
		end)
	end
end

TriggerKeyButton = KeybindSection:AddButton({
	Name = "Trigger Key: " .. tostring(Aimbot.Settings.TriggerKey),
	Callback = function()
		Root.Bind.Capture(function(KeyName)
			Aimbot.Settings.TriggerKey = KeyName
			UpdateTriggerKeyButton()
		end)
	end
})

KeybindSection:AddButton({
	Name = "Reset Trigger Key",
	Callback = function()
		local Success, InputService = pcall(function()
			return game:GetService("UserInputService")
		end)
		if Success and InputService and InputService.TouchEnabled and not InputService.MouseEnabled then
			Aimbot.Settings.TriggerKey = "Touch"
		else
			Aimbot.Settings.TriggerKey = "MouseButton2"
		end
		UpdateTriggerKeyButton()
	end
})

--// Aimbot Checks

Checks:AddToggle({
	Name = "Team Check",
	Value = Aimbot.Settings.TeamCheck,
	Callback = function(New, Old)
		Aimbot.Settings.TeamCheck = New
	end
}).Default = Aimbot.Settings.TeamCheck

Checks:AddToggle({
	Name = "Wall Check",
	Value = Aimbot.Settings.WallCheck,
	Callback = function(New, Old)
		Aimbot.Settings.WallCheck = New
	end
}).Default = Aimbot.Settings.WallCheck

Checks:AddToggle({
	Name = "Alive Check",
	Value = Aimbot.Settings.AliveCheck,
	Callback = function(New, Old)
		Aimbot.Settings.AliveCheck = New
	end
}).Default = Aimbot.Settings.AliveCheck

--// Aimbot ThirdPerson

ThirdPerson:AddToggle({
	Name = "Enable Third Person",
	Value = Aimbot.Settings.ThirdPerson,
	Callback = function(New, Old)
		Aimbot.Settings.ThirdPerson = New
	end
}).Default = Aimbot.Settings.ThirdPerson

ThirdPerson:AddSlider({
	Name = "Sensitivity",
	Value = Aimbot.Settings.ThirdPersonSensitivity,
	Callback = function(New, Old)
		Aimbot.Settings.ThirdPersonSensitivity = New
	end,
	Min = 0.1,
	Max = 5,
	Decimals = 1
}).Default = Aimbot.Settings.ThirdPersonSensitivity

--// FOV Settings Values

FOV_Values:AddToggle({
	Name = "Enabled",
	Value = Aimbot.FOVSettings.Enabled,
	Callback = function(New, Old)
		Aimbot.FOVSettings.Enabled = New
	end
}).Default = Aimbot.FOVSettings.Enabled

FOV_Values:AddToggle({
	Name = "Visible",
	Value = Aimbot.FOVSettings.Visible,
	Callback = function(New, Old)
		Aimbot.FOVSettings.Visible = New
	end
}).Default = Aimbot.FOVSettings.Visible

FOV_Values:AddSlider({
	Name = "Amount",
	Value = Aimbot.FOVSettings.Amount,
	Callback = function(New, Old)
		Aimbot.FOVSettings.Amount = New
	end,
	Min = 10,
	Max = 300
}).Default = Aimbot.FOVSettings.Amount

--// FOV Settings Appearance

FOV_Appearance:AddToggle({
	Name = "Filled",
	Value = Aimbot.FOVSettings.Filled,
	Callback = function(New, Old)
		Aimbot.FOVSettings.Filled = New
	end
}).Default = Aimbot.FOVSettings.Filled

FOV_Appearance:AddSlider({
	Name = "Transparency",
	Value = Aimbot.FOVSettings.Transparency,
	Callback = function(New, Old)
		Aimbot.FOVSettings.Transparency = New
	end,
	Min = 0,
	Max = 1,
	Decimals = 1
}).Default = Aimbot.FOVSettings.Transparency

FOV_Appearance:AddSlider({
	Name = "Sides",
	Value = Aimbot.FOVSettings.Sides,
	Callback = function(New, Old)
		Aimbot.FOVSettings.Sides = New
	end,
	Min = 3,
	Max = 60
}).Default = Aimbot.FOVSettings.Sides

FOV_Appearance:AddSlider({
	Name = "Thickness",
	Value = Aimbot.FOVSettings.Thickness,
	Callback = function(New, Old)
		Aimbot.FOVSettings.Thickness = New
	end,
	Min = 1,
	Max = 50
}).Default = Aimbot.FOVSettings.Thickness

FOV_Appearance:AddColorpicker({
	Name = "Color",
	Value = Aimbot.FOVSettings.Color,
	Callback = function(New, Old)
		Aimbot.FOVSettings.Color = New
	end
}).Default = Aimbot.FOVSettings.Color

FOV_Appearance:AddColorpicker({
	Name = "Locked Color",
	Value = Aimbot.FOVSettings.LockedColor,
	Callback = function(New, Old)
		Aimbot.FOVSettings.LockedColor = New
	end
}).Default = Aimbot.FOVSettings.LockedColor

--// Wall Hack Settings

WallHackChecks:AddToggle({
	Name = "Enabled",
	Value = WallHack.Settings.Enabled,
	Callback = function(New, Old)
		WallHack.Settings.Enabled = New
	end
}).Default = WallHack.Settings.Enabled

WallHackChecks:AddToggle({
	Name = "Team Check",
	Value = WallHack.Settings.TeamCheck,
	Callback = function(New, Old)
		WallHack.Settings.TeamCheck = New
	end
}).Default = WallHack.Settings.TeamCheck

WallHackChecks:AddToggle({
	Name = "Alive Check",
	Value = WallHack.Settings.AliveCheck,
	Callback = function(New, Old)
		WallHack.Settings.AliveCheck = New
	end
}).Default = WallHack.Settings.AliveCheck

--// Visuals Settings

ESPSettings:AddToggle({
	Name = "Enabled",
	Value = WallHack.Visuals.ESPSettings.Enabled,
	Callback = function(New, Old)
		WallHack.Visuals.ESPSettings.Enabled = New
	end
}).Default = WallHack.Visuals.ESPSettings.Enabled

ESPSettings:AddToggle({
	Name = "Outline",
	Value = WallHack.Visuals.ESPSettings.Outline,
	Callback = function(New, Old)
		WallHack.Visuals.ESPSettings.Outline = New
	end
}).Default = WallHack.Visuals.ESPSettings.Outline

ESPSettings:AddToggle({
	Name = "Display Distance",
	Value = WallHack.Visuals.ESPSettings.DisplayDistance,
	Callback = function(New, Old)
		WallHack.Visuals.ESPSettings.DisplayDistance = New
	end
}).Default = WallHack.Visuals.ESPSettings.DisplayDistance

ESPSettings:AddToggle({
	Name = "Display Health",
	Value = WallHack.Visuals.ESPSettings.DisplayHealth,
	Callback = function(New, Old)
		WallHack.Visuals.ESPSettings.DisplayHealth = New
	end
}).Default = WallHack.Visuals.ESPSettings.DisplayHealth

ESPSettings:AddToggle({
	Name = "Display Name",
	Value = WallHack.Visuals.ESPSettings.DisplayName,
	Callback = function(New, Old)
		WallHack.Visuals.ESPSettings.DisplayName = New
	end
}).Default = WallHack.Visuals.ESPSettings.DisplayName

ESPSettings:AddSlider({
	Name = "Offset",
	Value = WallHack.Visuals.ESPSettings.Offset,
	Callback = function(New, Old)
		WallHack.Visuals.ESPSettings.Offset = New
	end,
	Min = -30,
	Max = 30
}).Default = WallHack.Visuals.ESPSettings.Offset

ESPSettings:AddColorpicker({
	Name = "Text Color",
	Value = WallHack.Visuals.ESPSettings.TextColor,
	Callback = function(New, Old)
		WallHack.Visuals.ESPSettings.TextColor = New
	end
}).Default = WallHack.Visuals.ESPSettings.TextColor

ESPSettings:AddColorpicker({
	Name = "Outline Color",
	Value = WallHack.Visuals.ESPSettings.OutlineColor,
	Callback = function(New, Old)
		WallHack.Visuals.ESPSettings.OutlineColor = New
	end
}).Default = WallHack.Visuals.ESPSettings.OutlineColor

ESPSettings:AddSlider({
	Name = "Text Transparency",
	Value = WallHack.Visuals.ESPSettings.TextTransparency,
	Callback = function(New, Old)
		WallHack.Visuals.ESPSettings.TextTransparency = New
	end,
	Min = 0,
	Max = 1,
	Decimals = 2
}).Default = WallHack.Visuals.ESPSettings.TextTransparency

ESPSettings:AddSlider({
	Name = "Text Size",
	Value = WallHack.Visuals.ESPSettings.TextSize,
	Callback = function(New, Old)
		WallHack.Visuals.ESPSettings.TextSize = New
	end,
	Min = 8,
	Max = 24
}).Default = WallHack.Visuals.ESPSettings.TextSize

ESPSettings:AddDropdown({
	Name = "Text Font",
	Value = Fonts[WallHack.Visuals.ESPSettings.TextFont + 1],
	Callback = function(New, Old)
		WallHack.Visuals.ESPSettings.TextFont = Drawing.Fonts[New]
	end,
	List = Fonts,
	Nothing = "UI"
}).Default = Fonts[WallHack.Visuals.ESPSettings.TextFont + 1]

BoxesSettings:AddToggle({
	Name = "Enabled",
	Value = WallHack.Visuals.BoxSettings.Enabled,
	Callback = function(New, Old)
		WallHack.Visuals.BoxSettings.Enabled = New
	end
}).Default = WallHack.Visuals.BoxSettings.Enabled

BoxesSettings:AddSlider({
	Name = "Transparency",
	Value = WallHack.Visuals.BoxSettings.Transparency,
	Callback = function(New, Old)
		WallHack.Visuals.BoxSettings.Transparency = New
	end,
	Min = 0,
	Max = 1,
	Decimals = 2
}).Default = WallHack.Visuals.BoxSettings.Transparency

BoxesSettings:AddSlider({
	Name = "Thickness",
	Value = WallHack.Visuals.BoxSettings.Thickness,
	Callback = function(New, Old)
		WallHack.Visuals.BoxSettings.Thickness = New
	end,
	Min = 1,
	Max = 5
}).Default = WallHack.Visuals.BoxSettings.Thickness

BoxesSettings:AddSlider({
	Name = "Scale Increase (For 3D)",
	Value = WallHack.Visuals.BoxSettings.Increase,
	Callback = function(New, Old)
		WallHack.Visuals.BoxSettings.Increase = New
	end,
	Min = 1,
	Max = 5
}).Default = WallHack.Visuals.BoxSettings.Increase

BoxesSettings:AddColorpicker({
	Name = "Color",
	Value = WallHack.Visuals.BoxSettings.Color,
	Callback = function(New, Old)
		WallHack.Visuals.BoxSettings.Color = New
	end
}).Default = WallHack.Visuals.BoxSettings.Color

BoxesSettings:AddDropdown({
	Name = "Type",
	Value = WallHack.Visuals.BoxSettings.Type == 1 and "3D" or "2D",
	Callback = function(New, Old)
		WallHack.Visuals.BoxSettings.Type = New == "3D" and 1 or 2
	end,
	List = {"3D", "2D"},
	Nothing = "3D"
}).Default = WallHack.Visuals.BoxSettings.Type == 1 and "3D" or "2D"

BoxesSettings:AddToggle({
	Name = "Filled (2D Square)",
	Value = WallHack.Visuals.BoxSettings.Filled,
	Callback = function(New, Old)
		WallHack.Visuals.BoxSettings.Filled = New
	end
}).Default = WallHack.Visuals.BoxSettings.Filled

ChamsSettings:AddToggle({
	Name = "Enabled",
	Value = WallHack.Visuals.ChamsSettings.Enabled,
	Callback = function(New, Old)
		WallHack.Visuals.ChamsSettings.Enabled = New
	end
}).Default = WallHack.Visuals.ChamsSettings.Enabled

ChamsSettings:AddToggle({
	Name = "Filled",
	Value = WallHack.Visuals.ChamsSettings.Filled,
	Callback = function(New, Old)
		WallHack.Visuals.ChamsSettings.Filled = New
	end
}).Default = WallHack.Visuals.ChamsSettings.Filled

ChamsSettings:AddToggle({
	Name = "Entire Body (For R15 Rigs)",
	Value = WallHack.Visuals.ChamsSettings.EntireBody,
	Callback = function(New, Old)
		WallHack.Visuals.ChamsSettings.EntireBody = New
	end
}).Default = WallHack.Visuals.ChamsSettings.EntireBody

ChamsSettings:AddSlider({
	Name = "Transparency",
	Value = WallHack.Visuals.ChamsSettings.Transparency,
	Callback = function(New, Old)
		WallHack.Visuals.ChamsSettings.Transparency = New
	end,
	Min = 0,
	Max = 1,
	Decimals = 2
}).Default = WallHack.Visuals.ChamsSettings.Transparency

ChamsSettings:AddSlider({
	Name = "Thickness",
	Value = WallHack.Visuals.ChamsSettings.Thickness,
	Callback = function(New, Old)
		WallHack.Visuals.ChamsSettings.Thickness = New
	end,
	Min = 0,
	Max = 3
}).Default = WallHack.Visuals.ChamsSettings.Thickness

ChamsSettings:AddColorpicker({
	Name = "Color",
	Value = WallHack.Visuals.ChamsSettings.Color,
	Callback = function(New, Old)
		WallHack.Visuals.ChamsSettings.Color = New
	end
}).Default = WallHack.Visuals.ChamsSettings.Color

TracersSettings:AddToggle({
	Name = "Enabled",
	Value = WallHack.Visuals.TracersSettings.Enabled,
	Callback = function(New, Old)
		WallHack.Visuals.TracersSettings.Enabled = New
	end
}).Default = WallHack.Visuals.TracersSettings.Enabled

TracersSettings:AddSlider({
	Name = "Transparency",
	Value = WallHack.Visuals.TracersSettings.Transparency,
	Callback = function(New, Old)
		WallHack.Visuals.TracersSettings.Transparency = New
	end,
	Min = 0,
	Max = 1,
	Decimals = 2
}).Default = WallHack.Visuals.TracersSettings.Transparency

TracersSettings:AddSlider({
	Name = "Thickness",
	Value = WallHack.Visuals.TracersSettings.Thickness,
	Callback = function(New, Old)
		WallHack.Visuals.TracersSettings.Thickness = New
	end,
	Min = 1,
	Max = 5
}).Default = WallHack.Visuals.TracersSettings.Thickness

TracersSettings:AddColorpicker({
	Name = "Color",
	Value = WallHack.Visuals.TracersSettings.Color,
	Callback = function(New, Old)
		WallHack.Visuals.TracersSettings.Color = New
	end
}).Default = WallHack.Visuals.TracersSettings.Color

TracersSettings:AddDropdown({
	Name = "Start From",
	Value = TracersType[WallHack.Visuals.TracersSettings.Type],
	Callback = function(New, Old)
		WallHack.Visuals.TracersSettings.Type = tablefind(TracersType, New)
	end,
	List = TracersType,
	Nothing = "Bottom"
}).Default = TracersType[WallHack.Visuals.TracersSettings.Type]

HeadDotsSettings:AddToggle({
	Name = "Enabled",
	Value = WallHack.Visuals.HeadDotSettings.Enabled,
	Callback = function(New, Old)
		WallHack.Visuals.HeadDotSettings.Enabled = New
	end
}).Default = WallHack.Visuals.HeadDotSettings.Enabled

HeadDotsSettings:AddToggle({
	Name = "Filled",
	Value = WallHack.Visuals.HeadDotSettings.Filled,
	Callback = function(New, Old)
		WallHack.Visuals.HeadDotSettings.Filled = New
	end
}).Default = WallHack.Visuals.HeadDotSettings.Filled

HeadDotsSettings:AddSlider({
	Name = "Transparency",
	Value = WallHack.Visuals.HeadDotSettings.Transparency,
	Callback = function(New, Old)
		WallHack.Visuals.HeadDotSettings.Transparency = New
	end,
	Min = 0,
	Max = 1,
	Decimals = 2
}).Default = WallHack.Visuals.HeadDotSettings.Transparency

HeadDotsSettings:AddSlider({
	Name = "Thickness",
	Value = WallHack.Visuals.HeadDotSettings.Thickness,
	Callback = function(New, Old)
		WallHack.Visuals.HeadDotSettings.Thickness = New
	end,
	Min = 1,
	Max = 5
}).Default = WallHack.Visuals.HeadDotSettings.Thickness

HeadDotsSettings:AddSlider({
	Name = "Sides",
	Value = WallHack.Visuals.HeadDotSettings.Sides,
	Callback = function(New, Old)
		WallHack.Visuals.HeadDotSettings.Sides = New
	end,
	Min = 3,
	Max = 60
}).Default = WallHack.Visuals.HeadDotSettings.Sides

HeadDotsSettings:AddColorpicker({
	Name = "Color",
	Value = WallHack.Visuals.HeadDotSettings.Color,
	Callback = function(New, Old)
		WallHack.Visuals.HeadDotSettings.Color = New
	end
}).Default = WallHack.Visuals.HeadDotSettings.Color

HealthBarSettings:AddToggle({
	Name = "Enabled",
	Value = WallHack.Visuals.HealthBarSettings.Enabled,
	Callback = function(New, Old)
		WallHack.Visuals.HealthBarSettings.Enabled = New
	end
}).Default = WallHack.Visuals.HealthBarSettings.Enabled

HealthBarSettings:AddDropdown({
	Name = "Position",
	Value = WallHack.Visuals.HealthBarSettings.Type == 1 and "Top" or WallHack.Visuals.HealthBarSettings.Type == 2 and "Bottom" or WallHack.Visuals.HealthBarSettings.Type == 3 and "Left" or "Right",
	Callback = function(New, Old)
		WallHack.Visuals.HealthBarSettings.Type = New == "Top" and 1 or New == "Bottom" and 2 or New == "Left" and 3 or 4
	end,
	List = {"Top", "Bottom", "Left", "Right"},
	Nothing = "Left"
}).Default = WallHack.Visuals.HealthBarSettings.Type == 1 and "Top" or WallHack.Visuals.HealthBarSettings.Type == 2 and "Bottom" or WallHack.Visuals.HealthBarSettings.Type == 3 and "Left" or "Right"

HealthBarSettings:AddSlider({
	Name = "Transparency",
	Value = WallHack.Visuals.HealthBarSettings.Transparency,
	Callback = function(New, Old)
		WallHack.Visuals.HealthBarSettings.Transparency = New
	end,
	Min = 0,
	Max = 1,
	Decimals = 2
}).Default = WallHack.Visuals.HealthBarSettings.Transparency

HealthBarSettings:AddSlider({
	Name = "Size",
	Value = WallHack.Visuals.HealthBarSettings.Size,
	Callback = function(New, Old)
		WallHack.Visuals.HealthBarSettings.Size = New
	end,
	Min = 2,
	Max = 10
}).Default = WallHack.Visuals.HealthBarSettings.Size

HealthBarSettings:AddSlider({
	Name = "Blue",
	Value = WallHack.Visuals.HealthBarSettings.Blue,
	Callback = function(New, Old)
		WallHack.Visuals.HealthBarSettings.Blue = New
	end,
	Min = 0,
	Max = 255
}).Default = WallHack.Visuals.HealthBarSettings.Blue

HealthBarSettings:AddSlider({
	Name = "Offset",
	Value = WallHack.Visuals.HealthBarSettings.Offset,
	Callback = function(New, Old)
		WallHack.Visuals.HealthBarSettings.Offset = New
	end,
	Min = -30,
	Max = 30
}).Default = WallHack.Visuals.HealthBarSettings.Offset

HealthBarSettings:AddColorpicker({
	Name = "Outline Color",
	Value = WallHack.Visuals.HealthBarSettings.OutlineColor,
	Callback = function(New, Old)
		WallHack.Visuals.HealthBarSettings.OutlineColor = New
	end
}).Default = WallHack.Visuals.HealthBarSettings.OutlineColor

--// Crosshair Settings

CrosshairSettings:AddToggle({
	Name = "Mouse Cursor",
	Value = UserInputService.MouseIconEnabled,
	Callback = function(New, Old)
		UserInputService.MouseIconEnabled = New
	end
}).Default = UserInputService.MouseIconEnabled

CrosshairSettings:AddToggle({
	Name = "Enabled",
	Value = WallHack.Crosshair.Settings.Enabled,
	Callback = function(New, Old)
		WallHack.Crosshair.Settings.Enabled = New
	end
}).Default = WallHack.Crosshair.Settings.Enabled

CrosshairSettings:AddColorpicker({
	Name = "Color",
	Value = WallHack.Crosshair.Settings.Color,
	Callback = function(New, Old)
		WallHack.Crosshair.Settings.Color = New
	end
}).Default = WallHack.Crosshair.Settings.Color

CrosshairSettings:AddSlider({
	Name = "Transparency",
	Value = WallHack.Crosshair.Settings.Transparency,
	Callback = function(New, Old)
		WallHack.Crosshair.Settings.Transparency = New
	end,
	Min = 0,
	Max = 1,
	Decimals = 2
}).Default = WallHack.Crosshair.Settings.Transparency

CrosshairSettings:AddSlider({
	Name = "Size",
	Value = WallHack.Crosshair.Settings.Size,
	Callback = function(New, Old)
		WallHack.Crosshair.Settings.Size = New
	end,
	Min = 8,
	Max = 24
}).Default = WallHack.Crosshair.Settings.Size

CrosshairSettings:AddSlider({
	Name = "Thickness",
	Value = WallHack.Crosshair.Settings.Thickness,
	Callback = function(New, Old)
		WallHack.Crosshair.Settings.Thickness = New
	end,
	Min = 1,
	Max = 5
}).Default = WallHack.Crosshair.Settings.Thickness

CrosshairSettings:AddSlider({
	Name = "Gap Size",
	Value = WallHack.Crosshair.Settings.GapSize,
	Callback = function(New, Old)
		WallHack.Crosshair.Settings.GapSize = New
	end,
	Min = 0,
	Max = 20
}).Default = WallHack.Crosshair.Settings.GapSize

CrosshairSettings:AddSlider({
	Name = "Rotation (Degrees)",
	Value = WallHack.Crosshair.Settings.Rotation,
	Callback = function(New, Old)
		WallHack.Crosshair.Settings.Rotation = New
	end,
	Min = -180,
	Max = 180
}).Default = WallHack.Crosshair.Settings.Rotation

CrosshairSettings:AddDropdown({
	Name = "Position",
	Value = WallHack.Crosshair.Settings.Type == 1 and "Mouse" or "Center",
	Callback = function(New, Old)
		WallHack.Crosshair.Settings.Type = New == "Mouse" and 1 or 2
	end,
	List = {"Mouse", "Center"},
	Nothing = "Mouse"
}).Default = WallHack.Crosshair.Settings.Type == 1 and "Mouse" or "Center"

CrosshairSettings_CenterDot:AddToggle({
	Name = "Center Dot",
	Value = WallHack.Crosshair.Settings.CenterDot,
	Callback = function(New, Old)
		WallHack.Crosshair.Settings.CenterDot = New
	end
}).Default = WallHack.Crosshair.Settings.CenterDot

CrosshairSettings_CenterDot:AddColorpicker({
	Name = "Center Dot Color",
	Value = WallHack.Crosshair.Settings.CenterDotColor,
	Callback = function(New, Old)
		WallHack.Crosshair.Settings.CenterDotColor = New
	end
}).Default = WallHack.Crosshair.Settings.CenterDotColor

CrosshairSettings_CenterDot:AddSlider({
	Name = "Center Dot Size",
	Value = WallHack.Crosshair.Settings.CenterDotSize,
	Callback = function(New, Old)
		WallHack.Crosshair.Settings.CenterDotSize = New
	end,
	Min = 1,
	Max = 6
}).Default = WallHack.Crosshair.Settings.CenterDotSize

CrosshairSettings_CenterDot:AddSlider({
	Name = "Center Dot Transparency",
	Value = WallHack.Crosshair.Settings.CenterDotTransparency,
	Callback = function(New, Old)
		WallHack.Crosshair.Settings.CenterDotTransparency = New
	end,
	Min = 0,
	Max = 1,
	Decimals = 2
}).Default = WallHack.Crosshair.Settings.CenterDotTransparency

CrosshairSettings_CenterDot:AddToggle({
	Name = "Center Dot Filled",
	Value = WallHack.Crosshair.Settings.CenterDotFilled,
	Callback = function(New, Old)
		WallHack.Crosshair.Settings.CenterDotFilled = New
	end
}).Default = WallHack.Crosshair.Settings.CenterDotFilled

--// Rivals UI (только в игре Rivals)

if Rivals and RivalsWallPenSection and RivalsTargetSection then
	local function SyncRivals()
		if Rivals.Functions and Rivals.Functions.SyncState then
			pcall(Rivals.Functions.SyncState, Rivals.Functions)
		end
	end

	RivalsTargetSection:AddToggle({
		Name = "Wall Penetration (прострелы сквозь стены)",
		Value = Rivals.Settings.WallPenetration,
		Callback = function(New, Old)
			Rivals.Settings.WallPenetration = New
			SyncRivals()
		end
	}).Default = Rivals.Settings.WallPenetration

	RivalsWallPenSection:AddToggle({
		Name = "Team Check",
		Value = Rivals.Settings.WallPenetrationTeamCheck,
		Callback = function(New, Old)
			Rivals.Settings.WallPenetrationTeamCheck = New
		end
	}).Default = Rivals.Settings.WallPenetrationTeamCheck

	RivalsWallPenSection:AddToggle({
		Name = "Sticky Target",
		Value = Rivals.Settings.WallPenetrationSticky,
		Callback = function(New, Old)
			Rivals.Settings.WallPenetrationSticky = New
		end
	}).Default = Rivals.Settings.WallPenetrationSticky

	RivalsWallPenSection:AddToggle({
		Name = "Desync (позиционный трюк)",
		Value = Rivals.Settings.WallPenetrationDesync,
		Callback = function(New, Old)
			Rivals.Settings.WallPenetrationDesync = New
			SyncRivals()
		end
	}).Default = Rivals.Settings.WallPenetrationDesync

	RivalsTargetSection:AddSlider({
		Name = "Hit Chance (%)",
		Value = Rivals.Settings.WallPenetrationChance,
		Callback = function(New, Old)
			Rivals.Settings.WallPenetrationChance = New
		end,
		Min = 0,
		Max = 100,
		Decimals = 1 -- 0 нельзя: в UI-библиотеке баг (tostring(nil) -> 'nil' -> %0.nilf)
	}).Default = Rivals.Settings.WallPenetrationChance

	RivalsTargetSection:AddSlider({
		Name = "FOV",
		Value = Rivals.Settings.WallPenetrationFOV,
		Callback = function(New, Old)
			Rivals.Settings.WallPenetrationFOV = New
		end,
		Min = 10,
		Max = 400,
		Decimals = 1 -- 0 нельзя: в UI-библиотеке баг (tostring(nil) -> 'nil' -> %0.nilf)
	}).Default = Rivals.Settings.WallPenetrationFOV

	RivalsTargetSection:AddSlider({
		Name = "Max Distance",
		Value = Rivals.Settings.WallPenetrationMaxDistance,
		Callback = function(New, Old)
			Rivals.Settings.WallPenetrationMaxDistance = New
		end,
		Min = 50,
		Max = 600,
		Decimals = 1 -- 0 нельзя: в UI-библиотеке баг (tostring(nil) -> 'nil' -> %0.nilf)
	}).Default = Rivals.Settings.WallPenetrationMaxDistance

	RivalsTargetSection:AddDropdown({
		Name = "Aim Part",
		Value = Rivals.Settings.WallPenetrationAimPart,
		Callback = function(New, Old)
			Rivals.Settings.WallPenetrationAimPart = New
		end,
		List = {"Smart", "Head", "UpperTorso", "LowerTorso", "HumanoidRootPart"},
		Nothing = "Smart"
	}).Default = Rivals.Settings.WallPenetrationAimPart
end

--// Configs UI

local ConfigNameValue = tostring((Configs and Configs.ActiveConfig) or "default")
local ConfigNameBox = nil
local ConfigListButtons = {}

local function RefreshConfigList()
	for _, Button in ipairs(ConfigListButtons) do
		pcall(function()
			if Button.Remove then
				Button:Remove()
			end
		end)
	end
	ConfigListButtons = {}

	if not Configs or not Configs.Functions then
		return
	end

	local List = Configs.Functions:List()

	if #List == 0 then
		local Empty = ConfigsSavedSection:AddButton({
			Name = "Нет сохранённых конфигов",
			Callback = function() end
		})
		ConfigListButtons[#ConfigListButtons + 1] = Empty
		return
	end

	for _, Name in ipairs(List) do
		local Button = ConfigsSavedSection:AddButton({
			Name = "Load: " .. Name,
			Callback = function()
				if Configs.Functions:Load(Name) then
					ConfigNameValue = Name
					if ConfigNameBox and ConfigNameBox.Set then
						pcall(function()
							ConfigNameBox:Set(Name)
						end)
					end
					pcall(UpdateTriggerKeyButton)
					if Root and Root.SyncUI then
						pcall(Root.SyncUI)
					end
				end
			end
		})
		ConfigListButtons[#ConfigListButtons + 1] = Button
	end
end

ConfigNameBox = ConfigsSection:AddTextbox({
	Name = "Config Name",
	Value = ConfigNameValue,
	Callback = function(New, Old)
		ConfigNameValue = tostring(New or "")
	end
})
if ConfigNameBox then
	ConfigNameBox.Default = ConfigNameValue
end

ConfigsSection:AddButton({
	Name = "Save Config",
	Callback = function()
		if Configs and Configs.Functions then
			Configs.Functions:Save(ConfigNameValue)
			RefreshConfigList()
		end
	end
})

ConfigsSection:AddButton({
	Name = "Load Config",
	Callback = function()
		if Configs and Configs.Functions then
			if Configs.Functions:Load(ConfigNameValue) then
				pcall(UpdateTriggerKeyButton)
				if Root and Root.SyncUI then
					pcall(Root.SyncUI)
				end
			end
		end
	end
})

ConfigsSection:AddButton({
	Name = "Delete Config",
	Callback = function()
		if Configs and Configs.Functions then
			Configs.Functions:Delete(ConfigNameValue)
			RefreshConfigList()
		end
	end
})

ConfigsSection:AddButton({
	Name = "Save Autosave Now",
	Callback = function()
		if Configs and Configs.Functions then
			Configs.Functions:SaveAutoNow()
		end
	end
})

ConfigsSection:AddButton({
	Name = "Refresh List",
	Callback = function()
		RefreshConfigList()
	end
})

RefreshConfigList()

--// Functions / Functions

FunctionsSection:AddButton({
	Name = "Reset Settings",
	Callback = function()
		Aimbot.Functions:ResetSettings()
		WallHack.Functions:ResetSettings()
		if Rivals and Rivals.Functions then
			Rivals.Functions:ResetSettings()
		end
		Library.ResetAll()
		UpdateTriggerKeyButton()
	end
})

FunctionsSection:AddButton({
	Name = "Restart",
	Callback = function()
		Aimbot.Functions:Restart()
		WallHack.Functions:Restart()
		if Rivals and Rivals.Functions then
			Rivals.Functions:Restart()
		end
	end
})

FunctionsSection:AddButton({
	Name = "Exit",
	Callback = Library.Unload,
})

FunctionsSection:AddButton({
	Name = "Copy Script Page",
	Callback = function()
		setclipboard("https://github.com/jonnypups/fallen-ext")
	end
})

--// UI sync после загрузки конфига

if Root then
	Root.SyncUI = function()
		UpdateTriggerKeyButton()
	end

	-- Полная выгрузка экземпляра (используется при повторном запуске скрипта)
	Root.Shutdown = function()
		if not IsShuttingDown then
			local Ok = pcall(function()
				Library:Unload()
			end)
			if not Ok then
				pcall(ShutdownHook)
			end
		end

		if getgenv().MaDjugaHook == Root then
			getgenv().MaDjugaHook = nil
		end
	end
end

--// Ready flag

if getgenv().MaDjugaHook then
	getgenv().MaDjugaHook.Loaded = true
end
]===]

local MainChunk, CompileError = loadstring(MainSource)

if not MainChunk then
	getgenv().MaDjugaHookModules = nil
	Notify("MaDjugaHook: ошибка", "Компиляция: " .. tostring(CompileError), 12)
	error("MaDjugaHook: ошибка компиляции: " .. tostring(CompileError))
end

local Ok, RunError = pcall(MainChunk)

if getgenv().MaDjugaHookModules == MaDjugaHookModules then
	getgenv().MaDjugaHookModules = nil
end

if not Ok then
	CleanupExisting()
	warn("[MaDjugaHook] Ошибка запуска: " .. tostring(RunError))
	Notify("MaDjugaHook: ошибка", tostring(RunError), 12)
	error(RunError)
end

Notify("MaDjugaHook", "Загружено. Right Shift - меню.", 5)
