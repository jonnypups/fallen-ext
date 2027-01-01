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
local Vector2new, CFramenew, Color3fromRGB = Vector2.new, CFrame.new, Color3.fromRGB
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
	-- Кружок FOV теперь рисуется через ScreenGui (см. UpdateFOVCircle),
	-- поэтому здесь только флаг для тестов/диагностики.
	FOVCircle = { Removed = false }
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

        local root = getgenv().MaDjugaHook
        local blox = root and root.BloxFruits
        if Original and blox and blox.Settings.AuraEnabled and Method == "FireServer" then
            local ok, args = pcall(blox.Functions.ExpandHit, blox.Functions, Self, Method, table.pack(...))
            if ok and args then return Original(Self, table.unpack(args, 1, args.n)) end
        end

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

--// FOV Circle (ScreenGui: работает даже если Drawing API экзекутора не рендерится)

local FOVWidgets = nil

local function GetGuiParent()
	local Ok, Parent = pcall(function()
		if type(gethui) == "function" then
			return gethui()
		end
	end)
	if Ok and Parent then
		return Parent
	end

	local Ok2, PlayerGui = pcall(function()
		return LocalPlayer:FindFirstChild("PlayerGui")
	end)
	if Ok2 and PlayerGui then
		return PlayerGui
	end

	return nil
end

local function ReparentGui(Gui, Parent)
	Gui.Parent = Parent
end

local function EnsureFOVWidgets()
	if FOVWidgets and FOVWidgets.Gui then
		-- Быстрый путь: в 99.9% кадров GUI уже на месте, без pcall-замыкания
		if not FOVWidgets.Gui.Parent then
			local Parent = GetGuiParent()
			if Parent then
				pcall(ReparentGui, FOVWidgets.Gui, Parent)
			end
		end
		return FOVWidgets
	end

	local Ok, Widgets = pcall(function()
		local Gui = Instance.new("ScreenGui")
		Gui.Name = "MaDjugaHook_AimbotFOV"
		Gui.ResetOnSpawn = false
		Gui.IgnoreGuiInset = true
		Gui.DisplayOrder = 998000
		Gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
		local Parent = GetGuiParent()
		if Parent then
			Gui.Parent = Parent
		end

		local Frame = Instance.new("Frame")
		Frame.Name = "FOVCircle"
		Frame.BorderSizePixel = 0
		Frame.AnchorPoint = Vector2new(0.5, 0.5)
		Frame.Position = UDim2.fromOffset(0, 0)
		Frame.Size = UDim2.fromOffset(0, 0)
		Frame.BackgroundColor3 = Color3fromRGB(255, 255, 255)
		Frame.BackgroundTransparency = 1
		Frame.Visible = false
		Frame.ZIndex = 1
		Frame.Parent = Gui

		local Corner = Instance.new("UICorner")
		Corner.CornerRadius = UDim.new(1, 0)
		Corner.Parent = Frame

		local Stroke = Instance.new("UIStroke")
		Stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
		Stroke.Color = Color3fromRGB(255, 255, 255)
		Stroke.Thickness = 1
		Stroke.Transparency = 0.5
		Stroke.Enabled = false
		Stroke.Parent = Frame

		return { Gui = Gui, Frame = Frame, Stroke = Stroke }
	end)

	if Ok and Widgets then
		FOVWidgets = Widgets
		Environment.FOVCircle.Gui = Widgets.Gui
		Environment.FOVCircle.Frame = Widgets.Frame
		Environment.FOVCircle.Stroke = Widgets.Stroke
	end
	return FOVWidgets
end

-- Кэш последних записанных значений кружка FOV: свойства пишутся только при изменении
local FOVCache = {
	Visible = false,
	PX = 0, PY = 0,
	Radius = 0,
	Color = nil,
	BgAlpha = nil,
	StrokeEnabled = false,
	StrokeColor = nil,
	StrokeThick = 0,
	StrokeAlpha = nil
}

local function UpdateFOVCircle(MousePosition)
	local FOV = Environment.FOVSettings
	local Active = Environment.Settings.Enabled and FOV.Enabled and FOV.Visible

	-- Кружок выключен и уже скрыт: ничего не создаём и не трогаем GUI
	if not Active and not FOVCache.Visible then
		return
	end

	local Widgets = FOVWidgets
	if not Widgets or not Widgets.Frame then
		Widgets = EnsureFOVWidgets()
	end
	if not Widgets or not Widgets.Frame then
		return
	end

	local Frame, Stroke = Widgets.Frame, Widgets.Stroke

	if Active then
		local Radius = math.max(FOV.Amount or 150, 1)
		local Color = Environment.Locked and FOV.LockedColor or FOV.Color
		local Transparency = type(FOV.Transparency) == "number" and math.clamp(FOV.Transparency, 0, 1) or 0.5
		local Alpha = 1 - Transparency -- 1 = видно, 0 = прозрачно

		if FOVCache.PX ~= MousePosition.X or FOVCache.PY ~= MousePosition.Y then
			FOVCache.PX, FOVCache.PY = MousePosition.X, MousePosition.Y
			Frame.Position = UDim2.fromOffset(MousePosition.X, MousePosition.Y)
		end
		if FOVCache.Radius ~= Radius then
			FOVCache.Radius = Radius
			Frame.Size = UDim2.fromOffset(Radius * 2, Radius * 2)
		end
		if FOVCache.Color ~= Color then
			FOVCache.Color = Color
			Frame.BackgroundColor3 = Color
		end

		if FOV.Filled then
			if FOVCache.BgAlpha ~= Alpha then
				FOVCache.BgAlpha = Alpha
				Frame.BackgroundTransparency = Alpha
			end
			if FOVCache.StrokeEnabled ~= false then
				FOVCache.StrokeEnabled = false
				Stroke.Enabled = false
			end
		else
			if FOVCache.BgAlpha ~= 1 then
				FOVCache.BgAlpha = 1
				Frame.BackgroundTransparency = 1
			end
			if FOVCache.StrokeEnabled ~= true then
				FOVCache.StrokeEnabled = true
				Stroke.Enabled = true
			end
			if FOVCache.StrokeColor ~= Color then
				FOVCache.StrokeColor = Color
				Stroke.Color = Color
			end
			local Thick = math.max(FOV.Thickness or 1, 1)
			if FOVCache.StrokeThick ~= Thick then
				FOVCache.StrokeThick = Thick
				Stroke.Thickness = Thick
			end
			if FOVCache.StrokeAlpha ~= Alpha then
				FOVCache.StrokeAlpha = Alpha
				Stroke.Transparency = Alpha
			end
		end

		if FOVCache.Visible ~= true then
			FOVCache.Visible = true
			Frame.Visible = true
		end
	else
		if FOVCache.Visible ~= false then
			FOVCache.Visible = false
			Frame.Visible = false
		end
	end
end

--// Frame

local function OnRenderStepped(DeltaTime)
	local Settings = Environment.Settings
	local Aiming = Settings.Enabled and Running

	local FOV = Environment.FOVSettings
	local FOVActive = Settings.Enabled and FOV.Enabled and FOV.Visible

	-- Позицию мыши запрашиваем только когда она реально нужна
	-- (аим или видимый кружок FOV), а не каждый кадр впустую
	local MousePosition = nil
	if Aiming or FOVActive then
		MousePosition = GetAimPosition()
	end

	-- Аимбот выключен или триггер отпущен - снимаем лок немедленно
	if not Aiming then
		if Environment.Locked then
			CancelLock()
		end
		if FOVActive or FOVCache.Visible then
			UpdateFOVCircle(MousePosition)
		end
		return
	end

	local Camera = GetCamera()
	if not Camera then
		CancelLock()
		if FOVActive or FOVCache.Visible then
			UpdateFOVCircle(MousePosition)
		end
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

	if FOVActive or FOVCache.Visible then
		UpdateFOVCircle(MousePosition)
	end
end

--// Input

local function IsTriggerInput(Input)
	local Key = Environment.Settings.TriggerKey
	local Aliases = { MouseButton4 = "F13", MouseButton5 = "F14" }
	Key = Aliases[Key] or Key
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

function Environment.Functions:HasRemoteHook() return SilentHookInstalled end

function Environment.Functions:IsTriggerActive()
	return Environment.Settings.Enabled and Running
end

function Environment.Functions:Exit()
	Running = false
	CancelLock()

	DisconnectAll(ServiceConnections)
	DisconnectAll(PersistentConnections)
	UninstallSilentHook()

	pcall(function()
		if FOVWidgets and FOVWidgets.Gui then
			FOVWidgets.Gui:Destroy()
		end
	end)
	FOVWidgets = nil
	FOVCache.Visible = false
	FOVCache.Color = nil
	FOVCache.StrokeColor = nil
	FOVCache.BgAlpha = nil
	FOVCache.StrokeAlpha = nil
	Environment.FOVCircle.Frame = nil
	Environment.FOVCircle.Gui = nil
	Environment.FOVCircle.Removed = true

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
