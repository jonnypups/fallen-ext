--[[
	MaDjugaHook - единый файл для экзекутора

	Lite-сборка: Aimbot встроен.
	Wall Hack не встроен и грузится с GitHub (нужен интернет).
	Rivals и Configs встроены.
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
			if Current.UI and Current.UI.Destroy then Current.UI.Destroy() end
		end)
		pcall(function()
			if Current.Misc then Current.Misc.Functions:Exit() end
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
		WallPenetrationDesync = true, -- позиционный трюк для засчитывания выстрела
		AvoidMeleeExposure = false,
		TeleportProfile = 2,
		AutoFire = false,
		SpreadMultiplier = 1, -- множитель разброса оружия: 0 = без разброса, 1 = как в игре
		RecoilMultiplier = 1, -- множитель отдачи оружия: 0 = без отдачи, 1 = как в игре
		FireRateMultiplier = 1 -- скорострельность: 1 = как в игре, 5 = в 5 раз быстрее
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
local InstalledHook
local HookGeneration = 0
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

--// Weapon modifiers (разброс, отдача и скорострельность)
--
-- Клиент Rivals хранит параметры каждого оружия в общей таблице
-- ReplicatedStorage.Modules.ItemLibrary.Items[Name] (Info предмета).
-- Gun / ClientItem читают оттуда ShootSpread, QuickShotSpread, ShootRecoil,
-- ShootCooldown и т.д. Мы запоминаем исходные значения и применяем настройки:
--   SpreadMultiplier   = 0 -> разброс нулевой, 1 -> как в игре;
--   RecoilMultiplier   = 0 -> отдача нулевая, 1 -> как в игре;
--   FireRateMultiplier = 1 -> обычная скорострельность, 5 -> x5.
-- Дополнительно масштабируем ShootAccuracy: именно от него зависит разброс
-- прицела Rivals (MouseCrosshair), поэтому прицел показывает реальный
-- (уменьшенный/увеличенный) разброс, который выставлен ползунком.
-- При Exit / ResetSettings / возврате ползунков к 1 исходные значения возвращаются.

local SPREAD_FIELDS = {
	"ShootSpread",
	"QuickShotSpread",
	"ShootSpreadPerVelocityUnit",
	"ShootSpreadPerVelocityLimit"
}

local RECOIL_FIELDS = {
	"ShootRecoil",
	"ShootCameraDisplacementRecoil",
	"ShootCameraDisplacementRecoilWhileAiming"
}

local FIRE_RATE_FIELDS = {
	"ShootCooldown",
	"QuickShotCooldown",
	"BurstCooldown"
}

-- Точность в Info: используется клиентским прицелом Rivals (MouseCrosshair)
local ACCURACY_FIELD = "ShootAccuracy"

-- Вложенное поле Info.InputSpammingEnabled.StartShooting (задержка серии)
local SPAM_FIELD = "InputSpammingStartShooting"

local MIN_COOLDOWN = 0.01
local MIN_SPREAD_FACTOR = 0.001 -- при Spread = 0: ShootAccuracy = Base / 0.001 (прицел схлопывается)

local WeaponState = {
	Library = nil, -- то, что вернул require(ItemLibrary)
	Originals = {}, -- [Info] = { [Field] = исходное значение }
	Patched = {}, -- список Info-таблиц, куда мы писали
	Resolved = false,
	LastAttempt = -mathhuge
}

local function RestoreWeaponModifiers()
	if #WeaponState.Patched == 0 then
		return
	end

	for Index = #WeaponState.Patched, 1, -1 do
		local Info = WeaponState.Patched[Index]
		local Originals = WeaponState.Originals[Info]
		if Originals then
			pcall(function()
				for Field, Value in pairs(Originals) do
					if Field == SPAM_FIELD then
						local Spam = Info.InputSpammingEnabled
						if type(Spam) == "table" then
							Spam.StartShooting = Value
						end
					else
						Info[Field] = Value
					end
				end
			end)
		end
	end

	WeaponState.Patched = {}
end

local function ResolveItemLibrary()
	if WeaponState.Resolved then
		return WeaponState.Library
	end

	local Now = os.clock()
	if Now - WeaponState.LastAttempt < 1 then
		return nil
	end
	WeaponState.LastAttempt = Now

	local RSModules = ReplicatedStorage and ReplicatedStorage:FindFirstChild("Modules")
	local ItemLibraryScript = RSModules and RSModules:FindFirstChild("ItemLibrary")
	local Library = SafeRequire(ItemLibraryScript)

	if type(Library) ~= "table" or type(Library.Items) ~= "table" then
		return nil
	end

	if WeaponState.Library ~= Library then
		WeaponState.Originals = {}
		WeaponState.Patched = {}
	end

	WeaponState.Library = Library
	WeaponState.Resolved = true
	return Library
end

local function ApplyWeaponModifiers()
	local Settings = Environment.Settings

	local Spread = tonumber(Settings.SpreadMultiplier) or 1
	if Spread < 0 then
		Spread = 0
	elseif Spread > 1 then
		Spread = 1
	end

	local Recoil = tonumber(Settings.RecoilMultiplier) or 1
	if Recoil < 0 then
		Recoil = 0
	elseif Recoil > 1 then
		Recoil = 1
	end

	local FireRate = tonumber(Settings.FireRateMultiplier) or 1
	if FireRate < 1 then
		FireRate = 1
	elseif FireRate > 5 then
		FireRate = 5
	end

	-- Всегда возвращаем исходные значения, затем применяем множители заново:
	-- так значения не «перемножаются» при каждом вызове.
	RestoreWeaponModifiers()

	if Spread == 1 and Recoil == 1 and FireRate == 1 then
		return true
	end

	local Library = ResolveItemLibrary()
	if not Library then
		return false
	end

	-- Множитель ShootAccuracy: при разбросе 0 прицел полностью схлопывается
	local SpreadFactor = Spread
	if SpreadFactor < MIN_SPREAD_FACTOR then
		SpreadFactor = MIN_SPREAD_FACTOR
	end

	local Ok = pcall(function()
		for _, Info in pairs(Library.Items) do
			if type(Info) == "table" then
				local Originals = WeaponState.Originals[Info]
				if not Originals then
					Originals = {}
					for _, Field in ipairs(SPREAD_FIELDS) do
						if type(Info[Field]) == "number" then
							Originals[Field] = Info[Field]
						end
					end
					for _, Field in ipairs(RECOIL_FIELDS) do
						if type(Info[Field]) == "number" then
							Originals[Field] = Info[Field]
						end
					end
					for _, Field in ipairs(FIRE_RATE_FIELDS) do
						if type(Info[Field]) == "number" then
							Originals[Field] = Info[Field]
						end
					end
					if type(Info[ACCURACY_FIELD]) == "number" then
						Originals[ACCURACY_FIELD] = Info[ACCURACY_FIELD]
					end
					local Spam = Info.InputSpammingEnabled
					if type(Spam) == "table" and (type(Spam.StartShooting) == "number" or Spam.StartShooting == false) then
						Originals[SPAM_FIELD] = Spam.StartShooting
					end
					WeaponState.Originals[Info] = Originals
				end

				local Any = false

				for _, Field in ipairs(SPREAD_FIELDS) do
					local Base = Originals[Field]
					if Base then
						Info[Field] = Base * Spread
						Any = true
					end
				end

				for _, Field in ipairs(RECOIL_FIELDS) do
					local Base = Originals[Field]
					if Base then
						Info[Field] = Base * Recoil
						Any = true
					end
				end

				for _, Field in ipairs(FIRE_RATE_FIELDS) do
					local Base = Originals[Field]
					if Base then
						local Scaled = Base / FireRate
						if Scaled < MIN_COOLDOWN then
							Scaled = MIN_COOLDOWN
						end
						Info[Field] = Scaled
						Any = true
					end
				end

				-- Прицел Rivals (MouseCrosshair) делит разброс на ShootAccuracy:
				-- чем меньше разброс, тем больше точность и тем меньше прицел.
				local BaseAccuracy = Originals[ACCURACY_FIELD]
				if BaseAccuracy and BaseAccuracy > 0 then
					Info[ACCURACY_FIELD] = BaseAccuracy / SpreadFactor
					Any = true
				end

				-- Автоматические очереди: ускоряем и задержку повторного ввода
				local BaseSpam = Originals[SPAM_FIELD]
				if BaseSpam == false and FireRate > 1 then
					-- Semi-auto weapons disable held-input repetition with false.
					local Delay = Originals.ShootCooldown or Originals.QuickShotCooldown or MIN_COOLDOWN
					Info.InputSpammingEnabled.StartShooting = mathmax(MIN_COOLDOWN, Delay / FireRate)
					Any = true
				elseif type(BaseSpam) == "number" and BaseSpam > 0 then
					local Scaled = BaseSpam / FireRate
					if Scaled < MIN_COOLDOWN then
						Scaled = MIN_COOLDOWN
					end
					Info.InputSpammingEnabled.StartShooting = Scaled
					Any = true
				end

				if Any then
					WeaponState.Patched[#WeaponState.Patched + 1] = Info
				end
			end
		end
	end)

	if not Ok then
		RestoreWeaponModifiers()
		return false
	end

	return true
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
			-- Smart prefers the head whenever it passes the same FOV/distance gates.
			if Settings.WallPenetrationAimPart == "Smart" and Part.Name == "Head" then
				return Part
			end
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
	if not Character or not Part:IsDescendantOf(Character) then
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
		-- Keep the player sticky, but resolve the selected hitbox again.
		local UpdatedPart = BestPartForPlayer(CurrentTargetPlayer, DuelController)
		if UpdatedPart then
			CurrentTargetPart = UpdatedPart
			return CurrentTargetPlayer, CurrentTargetPart
		end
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

local function BuildPayload(Part, Utility, ShotOrigin)
	local PartFrame = Part.CFrame
	local TargetPosition = PartFrame.Position
	local Origin = ShotOrigin or (TargetPosition - Vector3new(0, 5, 0))
	local Facing = CFrameLib.lookAt(Origin, TargetPosition)
	local RX, RY, RZ = Facing:ToOrientation()
	local Orientation = CFrameLib.Angles(RX, RY, RZ)

	local LocalOffset = PartFrame:ToObjectSpace(
		CFramenew(TargetPosition)
	)

	return {
		[string.char(0)] = Utility:EncodeCFrame(CFramenew(Origin) * Orientation),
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
	WallbangRuntime.ShotCFrame = nil
	WallbangRuntime.ReadyAt = nil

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
	WallbangRuntime.ReadyAt = os.clock() + 0.10

	local OkConnection, Connection = pcall(function()
		return RunService.Heartbeat:Connect(function()
			local StepOk, StepError = pcall(function()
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
			WallbangRuntime.ShotCFrame = MyRoot.CFrame

			if RunService.BindToRenderStep then
				pcall(function()
					RunService:BindToRenderStep(WallbangRuntime.RestoreName, 101, RestoreWallbangFrame)
				end)
			end
			end)
			if not StepOk then
				Environment.Status = "сбой телепорта"
				warn("[Wallbang] " .. tostring(StepError))
				StopWallbangDesync()
			end
		end)
	end)

	if not OkConnection or not Connection then
		WallbangRuntime.Active = false
		WallbangRuntime.TargetPlayer = nil
	WallbangRuntime.ShotCFrame = nil
	WallbangRuntime.ReadyAt = nil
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

-- Keep the original preparation interval, then release promptly after the shot.
local function FinishWallbangShot()
	if not WallbangRuntime.Active then return end
	if WallbangRuntime.StopTask and task.cancel then
		pcall(task.cancel, WallbangRuntime.StopTask)
	end
	WallbangRuntime.StopTask = task.delay(0.12, function()
		WallbangRuntime.StopTask = nil
		StopWallbangDesync()
	end)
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

-- Some equipped guns cache their own cooldown independently of ItemLibrary.
local function AdjustShotCooldown(Item, BeforeCooldown, Results)
	if not Item or not Item.ClientFighter or not Item.ClientFighter.IsLocalPlayer
		or Results[1] ~= true or Results[2] ~= "StartShooting" then
		return
	end
	local Rate = tonumber(Environment.Settings.FireRateMultiplier) or 1
	if Rate ~= Rate or Rate <= 1 then return end
	Rate = math.min(Rate, 5)
	local After = Item._shoot_cooldown
	if type(After) ~= "number" or After == BeforeCooldown then return end
	local Now = tick()
	local Remaining = After - Now
	if Remaining <= 0 or Remaining > 60 then return end
	local Info = Item.Info
	local Originals = type(Info) == "table" and WeaponState.Originals[Info]
	local Base = Originals and Originals.ShootCooldown
	if not Base and type(Info) == "table" then Base = Info.ShootCooldown end
	-- Clamp to the scaled baseline; never divide an already scaled timer twice.
	local Delay = type(Base) == "number" and Base > 0 and Base / Rate or Remaining / Rate
	Item._shoot_cooldown = Now + math.min(Remaining, mathmax(MIN_COOLDOWN, Delay))
end

--// Wallbang StartShooting wrapper

local function WallbangStartShooting(Original, self, ...)
	if not Original then return nil end
	local Root = getgenv().MaDjugaHook
	local Settings = Environment.Settings
	Environment.Status = "нет цели"
	local TargetPlayer, Part, Blocked, Prepared
	local Current = Root and Root.Rivals == Environment and self and self.ClientFighter and self.ClientFighter.IsLocalPlayer
	-- Do not relocate for a cooldown check that cannot produce a shot.
	local Ready = not (self and type(self._shoot_cooldown) == "number" and self._shoot_cooldown > tick())
	if Current and Ready then
		TargetPlayer, Part = GetSilentAimTarget()
		local IsSilent = TargetPlayer ~= nil
		if not IsSilent and Settings.WallPenetration then TargetPlayer, Part = AcquireTarget(DuelControllerRef) end
		local Character = LocalPlayer.Character
		local LocalRoot = Character and Character:FindFirstChild("HumanoidRootPart")
		if TargetPlayer and Part and LocalRoot and IsTargetStillValid(TargetPlayer, Part, DuelControllerRef) then
			Blocked = IsBlocked(LocalRoot.Position, TargetPlayer.Character, Part)
			if Blocked and (not Settings.WallPenetration or mathrandom(1, 100) > Settings.WallPenetrationChance) then
				TargetPlayer, Part = nil, nil
			elseif not Blocked and not IsSilent then
				TargetPlayer, Part = nil, nil
			elseif Blocked and Settings.WallPenetrationDesync and not Settings.AvoidMeleeExposure then
				local Ok, Started = KeepWallbangAlive(TargetPlayer)
				if Ok then
					Prepared = true
					Environment.Status = "подготовка"
					local Wait = WallbangRuntime.ReadyAt and math.max(0, WallbangRuntime.ReadyAt - os.clock()) or (Started and 0.10 or 0)
					if Wait > 0 then task.wait(Wait) end
				else
					TargetPlayer, Part = nil, nil
				end
			end
		else
			TargetPlayer, Part = nil, nil
		end
	end
	-- Warmup precedes the original call so its timestamps/cooldowns are fresh.
	local BeforeCooldown = self and self._shoot_cooldown
	local Results = table.pack(Original(self, ...))
	AdjustShotCooldown(self, BeforeCooldown, Results)
	local function PassThrough()
		if Prepared then StopWallbangDesync() end
		return table.unpack(Results, 1, Results.n)
	end
	if not TargetPlayer or not Part or Results[1] ~= true or Results[2] ~= "StartShooting" then return PassThrough() end
	if getgenv().MaDjugaHook ~= Root or Root.Rivals ~= Environment
		or not IsTargetStillValid(TargetPlayer, Part, DuelControllerRef) then return PassThrough() end
	local Origin
	if Prepared then
		if not WallbangRuntime.Active or WallbangRuntime.TargetPlayer ~= TargetPlayer or not WallbangRuntime.ShotCFrame then return PassThrough() end
		local EyeHeight = 1.75
		if type(self.ClientFighter.IsCrouching) == "function" then
			local Ok, Crouching = pcall(self.ClientFighter.IsCrouching, self.ClientFighter)
			if Ok and Crouching then EyeHeight = 0.25 end
		end
		Origin = WallbangRuntime.ShotCFrame.Position + Vector3new(0, EyeHeight, 0)
	end
	local Ok, Payload = pcall(BuildPayload, Part, Environment.Utility, Origin)
	if not Ok or not Payload then return PassThrough() end
	Results[3] = WriteShotPayload(Results[3], Payload)
	Results[4] = true
	Results.n = mathmax(Results.n, 4)
	Environment.Status = "пакет подготовлен"
	if Prepared then FinishWallbangShot() end
	return table.unpack(Results, 1, Results.n)
end

--// Hook management

local function TryInstallHook()
	local Gun, Utility, DuelController = ResolveGameModules()
	if not Gun or not Utility then
		Environment.Status = "модули не готовы"
		return false
	end
	if Environment.Hooked and ActiveGun == Gun and Gun.StartShooting == InstalledHook then return true end
	StopWallbangDesync()
	HookGeneration += 1
	if ActiveGun and InstalledHook and ActiveGun.StartShooting == InstalledHook then
		ActiveGun.StartShooting = OriginalStartShooting
	end
	local Previous = Gun.StartShooting
	local Generation = HookGeneration
	local Hook = function(self, ...)
		local Root = getgenv().MaDjugaHook
		if Generation ~= HookGeneration or not Root or Root.Rivals ~= Environment then
			return Previous(self, ...)
		end
		return WallbangStartShooting(Previous, self, ...)
	end
	local Ok = pcall(function() Gun.StartShooting = Hook end)
	if not Ok then Environment.Hooked = false Environment.Status = "хук недоступен" return false end
	OriginalStartShooting, InstalledHook, ActiveGun = Previous, Hook, Gun
	Environment.Utility, DuelControllerRef = Utility, DuelController
	Environment.Hooked, Environment.Available = true, true
	Environment.Status = "готов"
	pcall(ApplyWeaponModifiers)
	return true
end

local function RemoveHook()
	HookGeneration += 1
	StopWallbangDesync()
	if ActiveGun and InstalledHook and ActiveGun.StartShooting == InstalledHook then
		pcall(function() ActiveGun.StartShooting = OriginalStartShooting end)
	end
	ActiveGun, InstalledHook, OriginalStartShooting = nil, nil, nil
	Environment.Hooked = false
	Environment.Status = "выключен"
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
			local Now = os.clock()
			if Now - LastInstallAttempt < 1 then
				return
			end
			LastInstallAttempt = Now

			pcall(TryInstallHook)

			-- ItemLibrary мог ещё не успеть загрузиться к моменту включения
			-- ползунков: пробуем применить модификаторы разброса/отдачи.
			local Settings = Environment.Settings
			if (Settings.SpreadMultiplier or 1) ~= 1 or (Settings.RecoilMultiplier or 1) ~= 1 or (Settings.FireRateMultiplier or 1) ~= 1 then
				-- Item entries can arrive after the initial library resolve.
				pcall(ApplyWeaponModifiers)
			end
		end)
	end)
end

-- Automatic input is allowed only with readable protection state and confirmed focus.
local function ProtectionClear(Player)
	local Character = Player and Player.Character
	if not Character or Character:FindFirstChildOfClass("ForceField") then return false end
	local Controller = DuelControllerRef
	if not Controller or type(Controller.GetDuel) ~= "function" then return false end
	local Ok, Clear = pcall(function()
		local Duel = Controller:GetDuel(LocalPlayer)
		if not Duel or type(Duel.GetDueler) ~= "function" then return false end
		local Dueler = Duel:GetDueler(Player)
		local Fighter = Dueler and Dueler.ClientFighter
		if type(Fighter) ~= "table" or type(Fighter.Entity) ~= "table"
			or type(Fighter.Items) ~= "table" or type(Fighter.EquippedItem) ~= "table" then return false end
		if Fighter.Entity._invincibility_visual then return false end
		local Item = Fighter.EquippedItem
		if Item._deflect_hash then
			if type(Item._attack_cooldown) ~= "number" or tick() < Item._attack_cooldown then return false end
		end
		-- Conservative: skip any target carrying a shield, not just frontal blocks.
		if Item.Name == "Riot Shield" then return false end
		for _, Other in pairs(Fighter.Items) do
			if type(Other) == "table" and Other.Name == "Riot Shield" then return false end
		end
		return true
	end)
	return Ok and Clear == true
end
local AutoConnection
local LastAutoShot = 0
local function AutoStep()
	if WallbangRuntime.Active and WallbangRuntime.ReadyAt and os.clock() < WallbangRuntime.ReadyAt then return end
	local Settings = Environment.Settings
	if not Settings.AutoFire or not Settings.WallPenetration or not Environment.Hooked then return end
	local UI = getgenv().MaDjugaHook and getgenv().MaDjugaHook.UI
	if not UI or not UI.IsOpen or UI.IsOpen() then return end
	local Input = game:GetService("UserInputService")
	if Input:GetFocusedTextBox() or Input:IsMouseButtonPressed(Enum.UserInputType.MouseButton1) then return end
	local Focus = isrbxactive or isgameactive
	if type(Focus) ~= "function" or type(mouse1click) ~= "function" then return end
	local OkFocus, Focused = pcall(Focus)
	if not OkFocus or not Focused then return end
	local Character = LocalPlayer.Character
	local Humanoid = Character and Character:FindFirstChildOfClass("Humanoid")
	local Root = Character and Character:FindFirstChild("HumanoidRootPart")
	if not Root or not Humanoid or Humanoid.Health <= 0 then return end
	local Duel = DuelControllerRef and DuelControllerRef:GetDuel(LocalPlayer)
	local LocalDueler = Duel and Duel:GetDueler(LocalPlayer)
	local Fighter = LocalDueler and LocalDueler.ClientFighter
	local Item = Fighter and Fighter.EquippedItem
	local Info = Item and Item.Info
	if type(Info) ~= "table" or type(Info.ShootCooldown) ~= "number" or type(Item.Get) ~= "function" then return end
	local Ammo = Item:Get("Ammo")
	if type(Ammo) ~= "number" or Ammo <= 0 then return end
	if type(Item._shoot_cooldown) == "number" and tick() < Item._shoot_cooldown then return end
	local Player, Part = AcquireTarget(DuelControllerRef)
	if not Player or not Part or not ProtectionClear(Player) then return end
	if not IsBlocked(Root.Position, Player.Character, Part) then return end
	local Now = os.clock()
	local Interval = type(Item._shoot_cooldown) == "number" and (1 / 120) or math.max(1 / 120, Info.ShootCooldown)
	if Now - LastAutoShot < Interval then return end
	LastAutoShot = Now
	mouse1click()
end

--// Functions

function Environment.Functions:Exit()
	if AutoConnection then AutoConnection:Disconnect() AutoConnection = nil end
	if Environment.WatcherConnection then
		pcall(function()
			Environment.WatcherConnection:Disconnect()
		end)
		Environment.WatcherConnection = nil
	end

	RemoveHook()
	StopWallbangDesync()

	-- Возвращаем оружию исходные разброс и отдачу
	RestoreWeaponModifiers()
	WeaponState.Originals = {}
	WeaponState.Library = nil
	WeaponState.Resolved = false
	WeaponState.LastAttempt = -mathhuge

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

	-- Множители сброшены к 1 -> возвращаем исходные значения ItemLibrary
	RestoreWeaponModifiers()
	WeaponState.Originals = {}
	WeaponState.Library = nil
	WeaponState.Resolved = false
	WeaponState.LastAttempt = -mathhuge
end

function Environment.Functions:SyncState()
	if (not Environment.Settings.WallPenetration or not Environment.Settings.WallPenetrationDesync or Environment.Settings.AvoidMeleeExposure) and WallbangRuntime.Active then
		StopWallbangDesync()
	end

	if not Environment.Hooked then
		pcall(TryInstallHook)
	end

	pcall(ApplyWeaponModifiers)
end

--// Start

local AutoRetryAt = 0
AutoConnection = RunService.Heartbeat:Connect(function()
	if os.clock() < AutoRetryAt then return end
	local Ok, Error = pcall(AutoStep)
	if not Ok then
		AutoRetryAt = os.clock() + 0.5
		Environment.Status = "авто: ожидание данных"
		if Environment.LastAutoError ~= tostring(Error) then warn("[AutoFire] " .. tostring(Error)) end
		Environment.LastAutoError = tostring(Error)
	else
		Environment.LastAutoError = nil
	end
end)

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
	if type(writefile) == "function" then
		EnsureFolders()
		local Ok, Err = pcall(writefile, Path, Content)
		if not Ok then
			return false, Err
		end
	end
	MemoryFiles[Path] = Content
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
	if type(delfile) == "function" then
		local Ok, Err = pcall(delfile, Path)
		if not Ok then
			return false, Err
		end
	elseif type(writefile) == "function" or type(readfile) == "function" then
		return false, "delfile unavailable"
	end
	MemoryFiles[Path] = nil
	return true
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
local AimTargetColors = { Color = true }
local SnaplinesColors = { Color = true }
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
				HealthBarSettings = CopyTable(Visuals.HealthBarSettings, HealthBarColors),
				AimTargetSettings = CopyTable(Visuals.AimTargetSettings, AimTargetColors),
				SnaplinesSettings = CopyTable(Visuals.SnaplinesSettings, SnaplinesColors)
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

	if type(Root.Misc) == "table" then
		Data.Misc = { Settings = CopyTable(Root.Misc.Settings) }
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
			ApplyTable(Visuals.AimTargetSettings, SavedVisuals.AimTargetSettings, AimTargetColors)
			ApplyTable(Visuals.SnaplinesSettings, SavedVisuals.SnaplinesSettings, SnaplinesColors)
		end

		if type(Saved.Crosshair) == "table" and type(WallHack.Crosshair) == "table" then
			ApplyTable(WallHack.Crosshair.Settings, Saved.Crosshair.Settings, CrosshairColors)
		end
	end

	if type(Data.Rivals) == "table" and type(Root.Rivals) == "table" then
		ApplyTable(Root.Rivals.Settings, Data.Rivals.Settings)
		-- Migrate the previous release's no-teleport defaults once.
		local Saved = Data.Rivals.Settings
		if type(Saved) == "table" and Saved.TeleportProfile ~= 2 then
			Root.Rivals.Settings.WallPenetrationDesync = true
			Root.Rivals.Settings.AvoidMeleeExposure = false
			Root.Rivals.Settings.TeleportProfile = 2
		end
		if type(Root.Rivals.Functions) == "table" and type(Root.Rivals.Functions.SyncState) == "function" then
			pcall(Root.Rivals.Functions.SyncState)
		end
	end

	if type(Data.Misc) == "table" and type(Root.Misc) == "table" then
		ApplyTable(Root.Misc.Settings, Data.Misc.Settings)
		Root.Misc.Functions:SyncState()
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
	local Ok, Err = FileDelete(ConfigPath(Clean))
	if not Ok then
		return false, Err
	end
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
	for _, Connection in ipairs(Environment.ExitConnections or {}) do Connection:Disconnect() end
	Environment.ExitConnections = {}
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

-- Save before a normal teleport/removal; changes are also saved while still playing.
Environment.ExitConnections = {}
pcall(function()
	local Players = game:GetService("Players")
	local Player = Players.LocalPlayer
	local function Flush()
		if Environment.Running then pcall(Environment.Functions.SaveAutoNow, Environment.Functions) end
	end
	if Player then
		Environment.ExitConnections[#Environment.ExitConnections + 1] = Player.OnTeleport:Connect(Flush)
	end
	Environment.ExitConnections[#Environment.ExitConnections + 1] = Players.PlayerRemoving:Connect(function(Leaving)
		if Leaving == Player then Flush() end
	end)
end)
]===]

MaDjugaHookModules.Misc = [===[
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

local function SetStage(Text)
	local Launch = getgenv().MaDjugaHookLaunch
	if Launch and type(Launch.Report) == "function" then
		Launch.Report(Text)
	end
end

local function LoadModule(Key, FileName)
	SetStage("Module: " .. Key)
	local Source = MaDjugaHookModules and MaDjugaHookModules[Key]
	if not Source then
		Source = game:HttpGet(MODULE_BASE_URL .. FileName)
	end
	local Chunk, CompileError = loadstring(Source, "=" .. FileName)
	if not Chunk then
		error(FileName .. ": compile: " .. tostring(CompileError), 0)
	end
	local Ok, RunError = pcall(Chunk)
	if not Ok then
		error(FileName .. ": runtime: " .. tostring(RunError), 0)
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

LoadModule("Misc", "MaDjugaHook-Misc.lua")
LoadModule("Configs", "MaDjugaHook-Configs.lua")

--// Variables

SetStage("UI library: downloading asset")
local function LoadUILibrary()
	local Asset = "rbxassetid://7657867786"
	local Errors = {}
	local function Try(GetObjects, Name)
		local Ok, Result = pcall(function()
			local Objects = GetObjects()
			local Object = type(Objects) == "table" and Objects[1]
			if not Object then error("asset returned no objects", 0) end
			local Source = Object.Source
			if type(Source) ~= "string" or Source == "" then
				error("asset has no readable source", 0)
			end
			SetStage("UI library: compiling (" .. Name .. ")")
			local Chunk, CompileError = loadstring(Source, "=MaDjugaHook-UI")
			if not Chunk then error(tostring(CompileError), 0) end
			SetStage("UI library: starting (" .. Name .. ")")
			local Value = Chunk()
			if type(Value) ~= "table" or type(Value.CreateWindow) ~= "function" then
				error("asset did not return a UI library", 0)
			end
			return Value
		end)
		if Ok then return Result end
		Errors[#Errors + 1] = Name .. ": " .. tostring(Result)
		return nil
	end
	-- Potassium documents getobjects separately from game:GetObjects.
	if type(getobjects) == "function" then
		local Value = Try(function() return getobjects(Asset) end, "getobjects")
		if Value then return Value end
	end
	local Value = Try(function() return game:GetObjects(Asset) end, "game:GetObjects")
	if Value then return Value end
	error("UI library failed: " .. table.concat(Errors, " | "), 0)
end
local Library = LoadUILibrary()
SetStage("UI: creating menu")
local Root = getgenv().MaDjugaHook
local Aimbot, WallHack = Root.Aimbot, Root.WallHack
local Rivals = Root.Rivals
local Configs = Root.Configs
local Misc = Root.Misc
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
		Hint.Text = "Escape — отмена. M4/M5: назначь F13/F14 в ПО мыши."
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
		if KeyName == "F13" then return "MouseButton4" end
		if KeyName == "F14" then return "MouseButton5" end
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
BindAPI.IsCapturing = function() return BindState.Active end
Root.Bind = BindAPI

--// Frame

local IsShuttingDown = false

local MenuInputConnection, MenuLocaleConnection
local function ShutdownHook()
	if MenuInputConnection then MenuInputConnection:Disconnect() end
	if MenuLocaleConnection then MenuLocaleConnection:Disconnect() end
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
		if Misc then Misc.Functions:Exit() end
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

-- Keep the menu in the same renderable PlayerGui as our status card.
local MenuGui = Library.MainScreenGui
assert(typeof(MenuGui) == "Instance" and MenuGui:IsA("ScreenGui"), "UI library returned no ScreenGui")
local MenuFrame = MenuGui:FindFirstChild("main")
assert(MenuFrame and MenuFrame:IsA("GuiObject"), "UI library returned no main frame")
local Player = game:GetService("Players").LocalPlayer
local PlayerGui = Player and Player:FindFirstChildOfClass("PlayerGui")
assert(PlayerGui, "PlayerGui is not ready")
MenuGui.Parent = PlayerGui
Library.gui_parent = PlayerGui
MenuGui.Enabled = true
MenuGui.AutoLocalize = false
MenuGui.ResetOnSpawn = false
MenuGui.IgnoreGuiInset = true
MenuGui.DisplayOrder = 999500
MenuFrame.AnchorPoint = Vector2.new(0.5, 0.5)
MenuFrame.Position = UDim2.fromScale(0.5, 0.5)
MenuFrame.Visible = true
local Viewport = workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize or Vector2.new(1280, 720)
MenuFrame.Size = UDim2.fromOffset(math.min(680, Viewport.X - 32), math.min(600, Viewport.Y - 80))

local MenuOpen = true
local function SetMenuVisible(Visible)
	if IsShuttingDown then return end
	MenuOpen = Visible == true
	MenuGui.Enabled = true
	MenuFrame.Visible = MenuOpen
end
Root.UI = {
	Show = function() SetMenuVisible(true) end,
	IsOpen = function() return MenuOpen end,
	Hide = function() SetMenuVisible(false) end,
	Destroy = function()
		if MenuInputConnection then MenuInputConnection:Disconnect() end
		if MenuLocaleConnection then MenuLocaleConnection:Disconnect() end
		MenuGui:Destroy()
	end,
	IsReady = function()
		return MenuGui.Parent == PlayerGui and MenuGui.Enabled and MenuFrame.Parent == MenuGui
	end,
}
MenuInputConnection = UserInputService.InputBegan:Connect(function(Input)
	if IsShuttingDown or UserInputService:GetFocusedTextBox() or BindState.Active then return end
	if Input.KeyCode == Enum.KeyCode.Insert or Input.KeyCode == Enum.KeyCode.RightShift then
		local NextVisible = not MenuOpen
		-- The legacy library also handles Right Shift; apply the requested state last.
		task.defer(function() SetMenuVisible(NextVisible) end)
	end
end)
SetMenuVisible(true)

--// Tabs

local AimbotTab = MainFrame:CreateTab({
	Name = "Аим"
})

local VisualsTab = MainFrame:CreateTab({
	Name = "Визуал"
})

local CrosshairTab = MainFrame:CreateTab({
	Name = "Прицел"
})

local ConfigsTab = MainFrame:CreateTab({
	Name = "Конфиги"
})

local RivalsTab = nil
if IsRivals and Rivals then
	RivalsTab = MainFrame:CreateTab({
		Name = "Rivals"
	})
end

local FunctionsTab = MainFrame:CreateTab({
	Name = "Система"
})

local MiscTab = MainFrame:CreateTab({ Name = "Разное" })
local MovementSection = MiscTab:CreateSection({ Name = "Движение" })
local MovementBinds = MiscTab:CreateSection({ Name = "Управление", Side = "Right" })
local MiscWidgets = {}
local BindPopup
local function CloseBindPopup()
	if BindPopup then BindPopup:Destroy() end
	BindPopup = nil
end
local function OpenBindPopup(Key, Dot)
	CloseBindPopup()
	BindPopup = Instance.new("Frame")
	BindPopup.Size = UDim2.fromOffset(220, 138)
	local P = Dot.AbsolutePosition
	BindPopup.Position = UDim2.fromOffset(math.clamp(P.X - 196, 8, Viewport.X - 228), math.clamp(P.Y + 24, 8, Viewport.Y - 146))
	BindPopup.BackgroundColor3 = Color3.fromRGB(28, 24, 31)
	BindPopup.BorderSizePixel = 0
	BindPopup.ZIndex = 100
	BindPopup.Parent = MenuGui
	Instance.new("UICorner", BindPopup).CornerRadius = UDim.new(0, 8)
	local function Button(Text, Y, Callback)
		local B = Instance.new("TextButton")
		B.Position = UDim2.fromOffset(8, Y)
		B.Size = UDim2.fromOffset(204, 34)
		B.BackgroundTransparency = 0.6
		B.BackgroundColor3 = Color3.fromRGB(65, 53, 65)
		B.TextColor3 = Color3.fromRGB(242, 231, 240)
		B.TextSize = 14
		B.Text = Text
		B.ZIndex = 101
		B.Parent = BindPopup
		B.Activated:Connect(Callback)
	end
	Button(Key .. " · " .. (Misc.Settings[Key .. "Key"] ~= "" and Misc.Settings[Key .. "Key"] or "без бинда") .. "  ×", 8, CloseBindPopup)
	Button("Назначить клавишу", 52, function()
		CloseBindPopup()
		Root.Bind.Capture(function(Name) Misc.Settings[Key .. "Key"] = Name Misc.Functions:SaveSettings() end)
	end)
	Button("Удалить бинд", 94, function() Misc.Settings[Key .. "Key"] = "" Misc.Functions:SaveSettings() CloseBindPopup() end)
end
for _, Spec in ipairs({ {"Speed", "Скорость бега"}, {"Fly", "Скорость полёта"}, {"Noclip"} }) do
	local Key = Spec[1]
	local Toggle = MovementSection:AddToggle({ Name = Key, Value = Misc.Settings[Key .. "Enabled"],
		Callback = function(Value) Misc.Settings[Key .. "Enabled"] = Value Misc.Functions:SyncState() end })
	MiscWidgets[Key] = Toggle
	local Row = Toggle.Instance.Parent
	local Dot = Instance.new("TextButton")
	Dot.Name = Key .. "BindMenu"
	Dot.Size = UDim2.fromOffset(30, 19)
	Dot.Position = UDim2.new(1, -32, 0, 0)
	Dot.BackgroundTransparency = 1
	Dot.TextColor3 = Color3.fromRGB(210, 192, 209)
	Dot.Text = "…"
	Dot.TextSize = 22
	Dot.ZIndex = Toggle.Instance.ZIndex + 5
	Dot.Parent = Row
	Dot.Activated:Connect(function() OpenBindPopup(Key, Dot) end)
	if Spec[2] then
		MovementSection:AddSlider({ Name = Spec[2], Value = Misc.Settings[Key == "Speed" and "Speed" or "FlySpeed"],
			Min = 1, Max = 150, Decimals = 1,
			Callback = function(Value) Misc.Settings[Key == "Speed" and "Speed" or "FlySpeed"] = Value Misc.Functions:SaveSettings() end })
	end
end
MovementBinds:AddLabel({ Name = "Бинды: нажми … рядом с функцией" })
MovementBinds:AddLabel({ Name = "Полёт: WASD, Space вверх, Ctrl вниз" })
MovementBinds:AddLabel({ Name = "M4/M5: переназначь на F13/F14 в ПО мыши" })

--// Aimbot Sections

local Values = AimbotTab:CreateSection({
	Name = "Основное"
})

local Checks = AimbotTab:CreateSection({
	Name = "Проверки"
})

local ThirdPerson = AimbotTab:CreateSection({
	Name = "От третьего лица"
})

local AimModes = AimbotTab:CreateSection({
	Name = "Режим наведения"
})

local KeybindSection = AimbotTab:CreateSection({
	Name = "Клавиша аима",
	Side = "Right"
})

local FOV_Values = AimbotTab:CreateSection({
	Name = "Область наведения",
	Side = "Right"
})

local FOV_Appearance = AimbotTab:CreateSection({
	Name = "Круг FOV",
	Side = "Right"
})

--// Visuals Sections

local WallHackChecks = VisualsTab:CreateSection({
	Name = "Проверки"
})

local ESPSettings = VisualsTab:CreateSection({
	Name = "Подписи ESP"
})

local BoxesSettings = VisualsTab:CreateSection({
	Name = "Рамки"
})

local ChamsSettings = VisualsTab:CreateSection({
	Name = "Подсветка"
})

local TracersSettings = VisualsTab:CreateSection({
	Name = "Линии",
	Side = "Right"
})

local HeadDotsSettings = VisualsTab:CreateSection({
	Name = "Точка головы",
	Side = "Right"
})

local HealthBarSettings = VisualsTab:CreateSection({
	Name = "Здоровье",
	Side = "Right"
})

local AimTargetSettings_UI = VisualsTab:CreateSection({
	Name = "Подсветка цели",
	Side = "Right"
})

local SnaplinesSettings_UI = VisualsTab:CreateSection({
	Name = "Линия к цели",
	Side = "Right"
})

--// Crosshair Sections

local CrosshairSettings = CrosshairTab:CreateSection({
	Name = "Настройки"
})

local CrosshairSettings_CenterDot = CrosshairTab:CreateSection({
	Name = "Центральная точка",
	Side = "Right"
})

--// Configs Sections

local ConfigsSection = ConfigsTab:CreateSection({
	Name = "Сохранение"
})

local ConfigsSavedSection = ConfigsTab:CreateSection({
	Name = "Сохранённые конфиги",
	Side = "Right"
})

--// Rivals Sections (только в игре Rivals)

local RivalsWallPenSection = nil
local RivalsTargetSection = nil
local RivalsWeaponSection = nil
if RivalsTab and Rivals then
	RivalsWallPenSection = RivalsTab:CreateSection({
		Name = "Прострелы"
	})

	RivalsWeaponSection = RivalsTab:CreateSection({
		Name = "Оружие"
	})

	RivalsTargetSection = RivalsTab:CreateSection({
		Name = "Цель прострела",
		Side = "Right"
	})
end

--// Functions Sections

local FunctionsSection = FunctionsTab:CreateSection({
	Name = "Система"
})

--// Aimbot Values

Values:AddToggle({
	Name = "Включено",
	Value = Aimbot.Settings.Enabled,
	Callback = function(New, Old)
		Aimbot.Settings.Enabled = New
	end
}).Default = Aimbot.Settings.Enabled

Values:AddToggle({
	Name = "Переключатель",
	Value = Aimbot.Settings.Toggle,
	Callback = function(New, Old)
		Aimbot.Settings.Toggle = New
	end
}).Default = Aimbot.Settings.Toggle

Aimbot.Settings.LockPart = Parts[1]; Values:AddDropdown({
	Name = "Часть тела",
	Value = Parts[1],
	Callback = function(New, Old)
		Aimbot.Settings.LockPart = New
	end,
	List = Parts,
	Nothing = "Head"
}).Default = Parts[1]

Values:AddSlider({
	Name = "Плавность",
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
	Name = "Наведение мышью",
	Value = Aimbot.Settings.MouseAim,
	Callback = function(New, Old)
		Aimbot.Settings.MouseAim = New
	end
}).Default = Aimbot.Settings.MouseAim

AimModes:AddToggle({
	Name = "Silent Aim без движения камеры",
	Value = Aimbot.Settings.SilentAim,
	Callback = function(New, Old)
		Aimbot.Settings.SilentAim = New
	end
}).Default = Aimbot.Settings.SilentAim

AimModes:AddToggle({
	Name = "Упреждение",
	Value = Aimbot.Settings.Prediction,
	Callback = function(New, Old)
		Aimbot.Settings.Prediction = New
	end
}).Default = Aimbot.Settings.Prediction

AimModes:AddSlider({
	Name = "Скорость пули",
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
			TriggerKeyButton:SetText("Клавиша: " .. tostring(Aimbot.Settings.TriggerKey))
		end)
	end
end

TriggerKeyButton = KeybindSection:AddButton({
	Name = "Клавиша: " .. tostring(Aimbot.Settings.TriggerKey),
	Callback = function()
		Root.Bind.Capture(function(KeyName)
			Aimbot.Settings.TriggerKey = KeyName
			UpdateTriggerKeyButton()
		end)
	end
})

KeybindSection:AddButton({
	Name = "Сбросить клавишу",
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

KeybindSection:AddLabel({ Name = "M4/M5: переназначь на F13/F14 в ПО мыши" })
for _, Side in ipairs({ {"M4", "MouseButton4", "F13"}, {"M5", "MouseButton5", "F14"} }) do
	KeybindSection:AddButton({ Name = "Назначить " .. Side[1] .. " (" .. Side[3] .. ")", Callback = function()
		Aimbot.Settings.TriggerKey = Side[2]
		UpdateTriggerKeyButton()
	end })
end

--// Aimbot Checks

Checks:AddToggle({
	Name = "Проверка команды",
	Value = Aimbot.Settings.TeamCheck,
	Callback = function(New, Old)
		Aimbot.Settings.TeamCheck = New
	end
}).Default = Aimbot.Settings.TeamCheck

Checks:AddToggle({
	Name = "Проверка стен",
	Value = Aimbot.Settings.WallCheck,
	Callback = function(New, Old)
		Aimbot.Settings.WallCheck = New
	end
}).Default = Aimbot.Settings.WallCheck

Checks:AddToggle({
	Name = "Проверка жизни",
	Value = Aimbot.Settings.AliveCheck,
	Callback = function(New, Old)
		Aimbot.Settings.AliveCheck = New
	end
}).Default = Aimbot.Settings.AliveCheck

--// Aimbot ThirdPerson

ThirdPerson:AddToggle({
	Name = "От третьего лица",
	Value = Aimbot.Settings.ThirdPerson,
	Callback = function(New, Old)
		Aimbot.Settings.ThirdPerson = New
	end
}).Default = Aimbot.Settings.ThirdPerson

ThirdPerson:AddSlider({
	Name = "Плавность",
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
	Name = "Включено",
	Value = Aimbot.FOVSettings.Enabled,
	Callback = function(New, Old)
		Aimbot.FOVSettings.Enabled = New
	end
}).Default = Aimbot.FOVSettings.Enabled

FOV_Values:AddToggle({
	Name = "Показывать",
	Value = Aimbot.FOVSettings.Visible,
	Callback = function(New, Old)
		Aimbot.FOVSettings.Visible = New
	end
}).Default = Aimbot.FOVSettings.Visible

FOV_Values:AddSlider({
	Name = "Радиус",
	Value = Aimbot.FOVSettings.Amount,
	Callback = function(New, Old)
		Aimbot.FOVSettings.Amount = New
	end,
	Min = 10,
	Max = 300
}).Default = Aimbot.FOVSettings.Amount

--// FOV Settings Appearance

FOV_Appearance:AddToggle({
	Name = "Заливка",
	Value = Aimbot.FOVSettings.Filled,
	Callback = function(New, Old)
		Aimbot.FOVSettings.Filled = New
	end
}).Default = Aimbot.FOVSettings.Filled

FOV_Appearance:AddSlider({
	Name = "Прозрачность",
	Value = Aimbot.FOVSettings.Transparency,
	Callback = function(New, Old)
		Aimbot.FOVSettings.Transparency = New
	end,
	Min = 0,
	Max = 1,
	Decimals = 1
}).Default = Aimbot.FOVSettings.Transparency

FOV_Appearance:AddSlider({
	Name = "Сегменты",
	Value = Aimbot.FOVSettings.Sides,
	Callback = function(New, Old)
		Aimbot.FOVSettings.Sides = New
	end,
	Min = 3,
	Max = 60
}).Default = Aimbot.FOVSettings.Sides

FOV_Appearance:AddSlider({
	Name = "Толщина",
	Value = Aimbot.FOVSettings.Thickness,
	Callback = function(New, Old)
		Aimbot.FOVSettings.Thickness = New
	end,
	Min = 1,
	Max = 50
}).Default = Aimbot.FOVSettings.Thickness

FOV_Appearance:AddColorpicker({
	Name = "Цвет",
	Value = Aimbot.FOVSettings.Color,
	Callback = function(New, Old)
		Aimbot.FOVSettings.Color = New
	end
}).Default = Aimbot.FOVSettings.Color

FOV_Appearance:AddColorpicker({
	Name = "Цвет захваченной цели",
	Value = Aimbot.FOVSettings.LockedColor,
	Callback = function(New, Old)
		Aimbot.FOVSettings.LockedColor = New
	end
}).Default = Aimbot.FOVSettings.LockedColor

--// Wall Hack Settings

WallHackChecks:AddToggle({
	Name = "Включено",
	Value = WallHack.Settings.Enabled,
	Callback = function(New, Old)
		WallHack.Settings.Enabled = New
	end
}).Default = WallHack.Settings.Enabled

WallHackChecks:AddToggle({
	Name = "Проверка команды",
	Value = WallHack.Settings.TeamCheck,
	Callback = function(New, Old)
		WallHack.Settings.TeamCheck = New
	end
}).Default = WallHack.Settings.TeamCheck

WallHackChecks:AddToggle({
	Name = "Проверка жизни",
	Value = WallHack.Settings.AliveCheck,
	Callback = function(New, Old)
		WallHack.Settings.AliveCheck = New
	end
}).Default = WallHack.Settings.AliveCheck

--// Visuals Settings

ESPSettings:AddToggle({
	Name = "Включено",
	Value = WallHack.Visuals.ESPSettings.Enabled,
	Callback = function(New, Old)
		WallHack.Visuals.ESPSettings.Enabled = New
	end
}).Default = WallHack.Visuals.ESPSettings.Enabled

ESPSettings:AddToggle({
	Name = "Обводка",
	Value = WallHack.Visuals.ESPSettings.Outline,
	Callback = function(New, Old)
		WallHack.Visuals.ESPSettings.Outline = New
	end
}).Default = WallHack.Visuals.ESPSettings.Outline

ESPSettings:AddToggle({
	Name = "Показывать расстояние",
	Value = WallHack.Visuals.ESPSettings.DisplayDistance,
	Callback = function(New, Old)
		WallHack.Visuals.ESPSettings.DisplayDistance = New
	end
}).Default = WallHack.Visuals.ESPSettings.DisplayDistance

ESPSettings:AddToggle({
	Name = "Показывать здоровье",
	Value = WallHack.Visuals.ESPSettings.DisplayHealth,
	Callback = function(New, Old)
		WallHack.Visuals.ESPSettings.DisplayHealth = New
	end
}).Default = WallHack.Visuals.ESPSettings.DisplayHealth

ESPSettings:AddToggle({
	Name = "Показывать имя",
	Value = WallHack.Visuals.ESPSettings.DisplayName,
	Callback = function(New, Old)
		WallHack.Visuals.ESPSettings.DisplayName = New
	end
}).Default = WallHack.Visuals.ESPSettings.DisplayName

ESPSettings:AddSlider({
	Name = "Смещение",
	Value = WallHack.Visuals.ESPSettings.Offset,
	Callback = function(New, Old)
		WallHack.Visuals.ESPSettings.Offset = New
	end,
	Min = -30,
	Max = 30
}).Default = WallHack.Visuals.ESPSettings.Offset

ESPSettings:AddColorpicker({
	Name = "Цвет текста",
	Value = WallHack.Visuals.ESPSettings.TextColor,
	Callback = function(New, Old)
		WallHack.Visuals.ESPSettings.TextColor = New
	end
}).Default = WallHack.Visuals.ESPSettings.TextColor

ESPSettings:AddColorpicker({
	Name = "Цвет обводки",
	Value = WallHack.Visuals.ESPSettings.OutlineColor,
	Callback = function(New, Old)
		WallHack.Visuals.ESPSettings.OutlineColor = New
	end
}).Default = WallHack.Visuals.ESPSettings.OutlineColor

ESPSettings:AddSlider({
	Name = "Прозрачность текста",
	Value = WallHack.Visuals.ESPSettings.TextTransparency,
	Callback = function(New, Old)
		WallHack.Visuals.ESPSettings.TextTransparency = New
	end,
	Min = 0,
	Max = 1,
	Decimals = 2
}).Default = WallHack.Visuals.ESPSettings.TextTransparency

ESPSettings:AddSlider({
	Name = "Размер текста",
	Value = WallHack.Visuals.ESPSettings.TextSize,
	Callback = function(New, Old)
		WallHack.Visuals.ESPSettings.TextSize = New
	end,
	Min = 8,
	Max = 24
}).Default = WallHack.Visuals.ESPSettings.TextSize

ESPSettings:AddDropdown({
	Name = "Шрифт",
	Value = WallHack.Visuals.ESPSettings.TextFont,
	Callback = function(New, Old)
		WallHack.Visuals.ESPSettings.TextFont = New
	end,
	List = Fonts,
	Nothing = "UI"
}).Default = WallHack.Visuals.ESPSettings.TextFont

BoxesSettings:AddToggle({
	Name = "Включено",
	Value = WallHack.Visuals.BoxSettings.Enabled,
	Callback = function(New, Old)
		WallHack.Visuals.BoxSettings.Enabled = New
	end
}).Default = WallHack.Visuals.BoxSettings.Enabled

BoxesSettings:AddSlider({
	Name = "Прозрачность",
	Value = WallHack.Visuals.BoxSettings.Transparency,
	Callback = function(New, Old)
		WallHack.Visuals.BoxSettings.Transparency = New
	end,
	Min = 0,
	Max = 1,
	Decimals = 2
}).Default = WallHack.Visuals.BoxSettings.Transparency

BoxesSettings:AddSlider({
	Name = "Толщина",
	Value = WallHack.Visuals.BoxSettings.Thickness,
	Callback = function(New, Old)
		WallHack.Visuals.BoxSettings.Thickness = New
	end,
	Min = 1,
	Max = 5
}).Default = WallHack.Visuals.BoxSettings.Thickness

BoxesSettings:AddSlider({
	Name = "Масштаб 3D",
	Value = WallHack.Visuals.BoxSettings.Increase,
	Callback = function(New, Old)
		WallHack.Visuals.BoxSettings.Increase = New
	end,
	Min = 1,
	Max = 5
}).Default = WallHack.Visuals.BoxSettings.Increase

BoxesSettings:AddColorpicker({
	Name = "Цвет",
	Value = WallHack.Visuals.BoxSettings.Color,
	Callback = function(New, Old)
		WallHack.Visuals.BoxSettings.Color = New
	end
}).Default = WallHack.Visuals.BoxSettings.Color

BoxesSettings:AddDropdown({
	Name = "Тип",
	Value = WallHack.Visuals.BoxSettings.Type == 1 and "3D" or "2D",
	Callback = function(New, Old)
		WallHack.Visuals.BoxSettings.Type = New == "3D" and 1 or 2
	end,
	List = {"3D", "2D"},
	Nothing = "3D"
}).Default = WallHack.Visuals.BoxSettings.Type == 1 and "3D" or "2D"

BoxesSettings:AddToggle({
	Name = "Заливка 2D",
	Value = WallHack.Visuals.BoxSettings.Filled,
	Callback = function(New, Old)
		WallHack.Visuals.BoxSettings.Filled = New
	end
}).Default = WallHack.Visuals.BoxSettings.Filled

ChamsSettings:AddToggle({
	Name = "Включено",
	Value = WallHack.Visuals.ChamsSettings.Enabled,
	Callback = function(New, Old)
		WallHack.Visuals.ChamsSettings.Enabled = New
	end
}).Default = WallHack.Visuals.ChamsSettings.Enabled

ChamsSettings:AddToggle({
	Name = "Заливка",
	Value = WallHack.Visuals.ChamsSettings.Filled,
	Callback = function(New, Old)
		WallHack.Visuals.ChamsSettings.Filled = New
	end
}).Default = WallHack.Visuals.ChamsSettings.Filled

ChamsSettings:AddToggle({
	Name = "Всё тело R15",
	Value = WallHack.Visuals.ChamsSettings.EntireBody,
	Callback = function(New, Old)
		WallHack.Visuals.ChamsSettings.EntireBody = New
	end
}).Default = WallHack.Visuals.ChamsSettings.EntireBody

ChamsSettings:AddSlider({
	Name = "Прозрачность",
	Value = WallHack.Visuals.ChamsSettings.Transparency,
	Callback = function(New, Old)
		WallHack.Visuals.ChamsSettings.Transparency = New
	end,
	Min = 0,
	Max = 1,
	Decimals = 2
}).Default = WallHack.Visuals.ChamsSettings.Transparency

ChamsSettings:AddSlider({
	Name = "Толщина",
	Value = WallHack.Visuals.ChamsSettings.Thickness,
	Callback = function(New, Old)
		WallHack.Visuals.ChamsSettings.Thickness = New
	end,
	Min = 0,
	Max = 3
}).Default = WallHack.Visuals.ChamsSettings.Thickness

ChamsSettings:AddColorpicker({
	Name = "Цвет",
	Value = WallHack.Visuals.ChamsSettings.Color,
	Callback = function(New, Old)
		WallHack.Visuals.ChamsSettings.Color = New
	end
}).Default = WallHack.Visuals.ChamsSettings.Color

TracersSettings:AddToggle({
	Name = "Включено",
	Value = WallHack.Visuals.TracersSettings.Enabled,
	Callback = function(New, Old)
		WallHack.Visuals.TracersSettings.Enabled = New
	end
}).Default = WallHack.Visuals.TracersSettings.Enabled

TracersSettings:AddSlider({
	Name = "Прозрачность",
	Value = WallHack.Visuals.TracersSettings.Transparency,
	Callback = function(New, Old)
		WallHack.Visuals.TracersSettings.Transparency = New
	end,
	Min = 0,
	Max = 1,
	Decimals = 2
}).Default = WallHack.Visuals.TracersSettings.Transparency

TracersSettings:AddSlider({
	Name = "Толщина",
	Value = WallHack.Visuals.TracersSettings.Thickness,
	Callback = function(New, Old)
		WallHack.Visuals.TracersSettings.Thickness = New
	end,
	Min = 1,
	Max = 5
}).Default = WallHack.Visuals.TracersSettings.Thickness

TracersSettings:AddColorpicker({
	Name = "Цвет",
	Value = WallHack.Visuals.TracersSettings.Color,
	Callback = function(New, Old)
		WallHack.Visuals.TracersSettings.Color = New
	end
}).Default = WallHack.Visuals.TracersSettings.Color

TracersSettings:AddDropdown({
	Name = "Начало линии",
	Value = TracersType[WallHack.Visuals.TracersSettings.Type],
	Callback = function(New, Old)
		WallHack.Visuals.TracersSettings.Type = tablefind(TracersType, New)
	end,
	List = TracersType,
	Nothing = "Bottom"
}).Default = TracersType[WallHack.Visuals.TracersSettings.Type]

HeadDotsSettings:AddToggle({
	Name = "Включено",
	Value = WallHack.Visuals.HeadDotSettings.Enabled,
	Callback = function(New, Old)
		WallHack.Visuals.HeadDotSettings.Enabled = New
	end
}).Default = WallHack.Visuals.HeadDotSettings.Enabled

HeadDotsSettings:AddToggle({
	Name = "Заливка",
	Value = WallHack.Visuals.HeadDotSettings.Filled,
	Callback = function(New, Old)
		WallHack.Visuals.HeadDotSettings.Filled = New
	end
}).Default = WallHack.Visuals.HeadDotSettings.Filled

HeadDotsSettings:AddSlider({
	Name = "Прозрачность",
	Value = WallHack.Visuals.HeadDotSettings.Transparency,
	Callback = function(New, Old)
		WallHack.Visuals.HeadDotSettings.Transparency = New
	end,
	Min = 0,
	Max = 1,
	Decimals = 2
}).Default = WallHack.Visuals.HeadDotSettings.Transparency

HeadDotsSettings:AddSlider({
	Name = "Толщина",
	Value = WallHack.Visuals.HeadDotSettings.Thickness,
	Callback = function(New, Old)
		WallHack.Visuals.HeadDotSettings.Thickness = New
	end,
	Min = 1,
	Max = 5
}).Default = WallHack.Visuals.HeadDotSettings.Thickness

HeadDotsSettings:AddSlider({
	Name = "Сегменты",
	Value = WallHack.Visuals.HeadDotSettings.Sides,
	Callback = function(New, Old)
		WallHack.Visuals.HeadDotSettings.Sides = New
	end,
	Min = 3,
	Max = 60
}).Default = WallHack.Visuals.HeadDotSettings.Sides

HeadDotsSettings:AddColorpicker({
	Name = "Цвет",
	Value = WallHack.Visuals.HeadDotSettings.Color,
	Callback = function(New, Old)
		WallHack.Visuals.HeadDotSettings.Color = New
	end
}).Default = WallHack.Visuals.HeadDotSettings.Color

HealthBarSettings:AddToggle({
	Name = "Включено",
	Value = WallHack.Visuals.HealthBarSettings.Enabled,
	Callback = function(New, Old)
		WallHack.Visuals.HealthBarSettings.Enabled = New
	end
}).Default = WallHack.Visuals.HealthBarSettings.Enabled

HealthBarSettings:AddDropdown({
	Name = "Положение",
	Value = WallHack.Visuals.HealthBarSettings.Type == 1 and "Top" or WallHack.Visuals.HealthBarSettings.Type == 2 and "Bottom" or WallHack.Visuals.HealthBarSettings.Type == 3 and "Left" or "Right",
	Callback = function(New, Old)
		WallHack.Visuals.HealthBarSettings.Type = New == "Top" and 1 or New == "Bottom" and 2 or New == "Left" and 3 or 4
	end,
	List = {"Top", "Bottom", "Left", "Right"},
	Nothing = "Left"
}).Default = WallHack.Visuals.HealthBarSettings.Type == 1 and "Top" or WallHack.Visuals.HealthBarSettings.Type == 2 and "Bottom" or WallHack.Visuals.HealthBarSettings.Type == 3 and "Left" or "Right"

HealthBarSettings:AddSlider({
	Name = "Прозрачность",
	Value = WallHack.Visuals.HealthBarSettings.Transparency,
	Callback = function(New, Old)
		WallHack.Visuals.HealthBarSettings.Transparency = New
	end,
	Min = 0,
	Max = 1,
	Decimals = 2
}).Default = WallHack.Visuals.HealthBarSettings.Transparency

HealthBarSettings:AddSlider({
	Name = "Размер",
	Value = WallHack.Visuals.HealthBarSettings.Size,
	Callback = function(New, Old)
		WallHack.Visuals.HealthBarSettings.Size = New
	end,
	Min = 2,
	Max = 10
}).Default = WallHack.Visuals.HealthBarSettings.Size

HealthBarSettings:AddSlider({
	Name = "Синий",
	Value = WallHack.Visuals.HealthBarSettings.Blue,
	Callback = function(New, Old)
		WallHack.Visuals.HealthBarSettings.Blue = New
	end,
	Min = 0,
	Max = 255
}).Default = WallHack.Visuals.HealthBarSettings.Blue

HealthBarSettings:AddSlider({
	Name = "Смещение",
	Value = WallHack.Visuals.HealthBarSettings.Offset,
	Callback = function(New, Old)
		WallHack.Visuals.HealthBarSettings.Offset = New
	end,
	Min = -30,
	Max = 30
}).Default = WallHack.Visuals.HealthBarSettings.Offset

HealthBarSettings:AddColorpicker({
	Name = "Цвет обводки",
	Value = WallHack.Visuals.HealthBarSettings.OutlineColor,
	Callback = function(New, Old)
		WallHack.Visuals.HealthBarSettings.OutlineColor = New
	end
}).Default = WallHack.Visuals.HealthBarSettings.OutlineColor

--// Aim Target Highlight (цвет визуалов игрока, на которого наведён аимбот)

if WallHack.Visuals.AimTargetSettings then
	AimTargetSettings_UI:AddToggle({
		Name = "Включено",
		Value = WallHack.Visuals.AimTargetSettings.Enabled,
		Callback = function(New, Old)
			if WallHack.Visuals.AimTargetSettings then
				WallHack.Visuals.AimTargetSettings.Enabled = New
			end
		end
	}).Default = WallHack.Visuals.AimTargetSettings.Enabled

	AimTargetSettings_UI:AddColorpicker({
		Name = "Цвет цели",
		Value = WallHack.Visuals.AimTargetSettings.Color,
		Callback = function(New, Old)
			if WallHack.Visuals.AimTargetSettings then
				WallHack.Visuals.AimTargetSettings.Color = New
			end
		end
	}).Default = WallHack.Visuals.AimTargetSettings.Color
end

--// Snaplines (линия к игроку, на которого наведён Silent Aim / Aimbot)

if WallHack.Visuals.SnaplinesSettings then
	SnaplinesSettings_UI:AddToggle({
		Name = "Включено",
		Value = WallHack.Visuals.SnaplinesSettings.Enabled,
		Callback = function(New, Old)
			if WallHack.Visuals.SnaplinesSettings then
				WallHack.Visuals.SnaplinesSettings.Enabled = New
			end
		end
	}).Default = WallHack.Visuals.SnaplinesSettings.Enabled

	SnaplinesSettings_UI:AddColorpicker({
		Name = "Цвет",
		Value = WallHack.Visuals.SnaplinesSettings.Color,
		Callback = function(New, Old)
			if WallHack.Visuals.SnaplinesSettings then
				WallHack.Visuals.SnaplinesSettings.Color = New
			end
		end
	}).Default = WallHack.Visuals.SnaplinesSettings.Color

	SnaplinesSettings_UI:AddSlider({
		Name = "Прозрачность",
		Value = WallHack.Visuals.SnaplinesSettings.Transparency,
		Callback = function(New, Old)
			if WallHack.Visuals.SnaplinesSettings then
				WallHack.Visuals.SnaplinesSettings.Transparency = New
			end
		end,
		Min = 0,
		Max = 1,
		Decimals = 2
	}).Default = WallHack.Visuals.SnaplinesSettings.Transparency

	SnaplinesSettings_UI:AddSlider({
		Name = "Толщина",
		Value = WallHack.Visuals.SnaplinesSettings.Thickness,
		Callback = function(New, Old)
			if WallHack.Visuals.SnaplinesSettings then
				WallHack.Visuals.SnaplinesSettings.Thickness = New
			end
		end,
		Min = 1,
		Max = 5
	}).Default = WallHack.Visuals.SnaplinesSettings.Thickness

	SnaplinesSettings_UI:AddDropdown({
		Name = "Начало линии",
		Value = TracersType[WallHack.Visuals.SnaplinesSettings.Type],
		Callback = function(New, Old)
			if WallHack.Visuals.SnaplinesSettings then
				WallHack.Visuals.SnaplinesSettings.Type = tablefind(TracersType, New)
			end
		end,
		List = TracersType,
		Nothing = "Bottom"
	}).Default = TracersType[WallHack.Visuals.SnaplinesSettings.Type]
end

--// Crosshair Settings

CrosshairSettings:AddToggle({
	Name = "Курсор мыши",
	Value = UserInputService.MouseIconEnabled,
	Callback = function(New, Old)
		UserInputService.MouseIconEnabled = New
	end
}).Default = UserInputService.MouseIconEnabled

CrosshairSettings:AddToggle({
	Name = "Включено",
	Value = WallHack.Crosshair.Settings.Enabled,
	Callback = function(New, Old)
		WallHack.Crosshair.Settings.Enabled = New
	end
}).Default = WallHack.Crosshair.Settings.Enabled

CrosshairSettings:AddColorpicker({
	Name = "Цвет",
	Value = WallHack.Crosshair.Settings.Color,
	Callback = function(New, Old)
		WallHack.Crosshair.Settings.Color = New
	end
}).Default = WallHack.Crosshair.Settings.Color

CrosshairSettings:AddSlider({
	Name = "Прозрачность",
	Value = WallHack.Crosshair.Settings.Transparency,
	Callback = function(New, Old)
		WallHack.Crosshair.Settings.Transparency = New
	end,
	Min = 0,
	Max = 1,
	Decimals = 2
}).Default = WallHack.Crosshair.Settings.Transparency

CrosshairSettings:AddSlider({
	Name = "Размер",
	Value = WallHack.Crosshair.Settings.Size,
	Callback = function(New, Old)
		WallHack.Crosshair.Settings.Size = New
	end,
	Min = 8,
	Max = 24
}).Default = WallHack.Crosshair.Settings.Size

CrosshairSettings:AddSlider({
	Name = "Толщина",
	Value = WallHack.Crosshair.Settings.Thickness,
	Callback = function(New, Old)
		WallHack.Crosshair.Settings.Thickness = New
	end,
	Min = 1,
	Max = 5
}).Default = WallHack.Crosshair.Settings.Thickness

CrosshairSettings:AddSlider({
	Name = "Зазор",
	Value = WallHack.Crosshair.Settings.GapSize,
	Callback = function(New, Old)
		WallHack.Crosshair.Settings.GapSize = New
	end,
	Min = 0,
	Max = 20
}).Default = WallHack.Crosshair.Settings.GapSize

CrosshairSettings:AddSlider({
	Name = "Поворот в градусах",
	Value = WallHack.Crosshair.Settings.Rotation,
	Callback = function(New, Old)
		WallHack.Crosshair.Settings.Rotation = New
	end,
	Min = -180,
	Max = 180
}).Default = WallHack.Crosshair.Settings.Rotation

CrosshairSettings:AddDropdown({
	Name = "Положение",
	Value = WallHack.Crosshair.Settings.Type == 1 and "Mouse" or "Center",
	Callback = function(New, Old)
		WallHack.Crosshair.Settings.Type = New == "Mouse" and 1 or 2
	end,
	List = {"Mouse", "Center"},
	Nothing = "Mouse"
}).Default = WallHack.Crosshair.Settings.Type == 1 and "Mouse" or "Center"

CrosshairSettings_CenterDot:AddToggle({
	Name = "Точка в центре",
	Value = WallHack.Crosshair.Settings.CenterDot,
	Callback = function(New, Old)
		WallHack.Crosshair.Settings.CenterDot = New
	end
}).Default = WallHack.Crosshair.Settings.CenterDot

CrosshairSettings_CenterDot:AddColorpicker({
	Name = "Цвет точки",
	Value = WallHack.Crosshair.Settings.CenterDotColor,
	Callback = function(New, Old)
		WallHack.Crosshair.Settings.CenterDotColor = New
	end
}).Default = WallHack.Crosshair.Settings.CenterDotColor

CrosshairSettings_CenterDot:AddSlider({
	Name = "Размер точки",
	Value = WallHack.Crosshair.Settings.CenterDotSize,
	Callback = function(New, Old)
		WallHack.Crosshair.Settings.CenterDotSize = New
	end,
	Min = 1,
	Max = 6
}).Default = WallHack.Crosshair.Settings.CenterDotSize

CrosshairSettings_CenterDot:AddSlider({
	Name = "Прозрачность точки",
	Value = WallHack.Crosshair.Settings.CenterDotTransparency,
	Callback = function(New, Old)
		WallHack.Crosshair.Settings.CenterDotTransparency = New
	end,
	Min = 0,
	Max = 1,
	Decimals = 2
}).Default = WallHack.Crosshair.Settings.CenterDotTransparency

CrosshairSettings_CenterDot:AddToggle({
	Name = "Заливка точки",
	Value = WallHack.Crosshair.Settings.CenterDotFilled,
	Callback = function(New, Old)
		WallHack.Crosshair.Settings.CenterDotFilled = New
	end
}).Default = WallHack.Crosshair.Settings.CenterDotFilled

--// Rivals UI (только в игре Rivals)

if Rivals and RivalsWallPenSection and RivalsTargetSection and RivalsWeaponSection then
	local function SyncRivals()
		if Rivals.Functions and Rivals.Functions.SyncState then
			pcall(Rivals.Functions.SyncState, Rivals.Functions)
		end
	end

	RivalsTargetSection:AddToggle({
		Name = "Прострелы",
		Value = Rivals.Settings.WallPenetration,
		Callback = function(New, Old)
			Rivals.Settings.WallPenetration = New
			SyncRivals()
		end
	}).Default = Rivals.Settings.WallPenetration

	RivalsWallPenSection:AddToggle({
		Name = "Проверка команды",
		Value = Rivals.Settings.WallPenetrationTeamCheck,
		Callback = function(New, Old)
			Rivals.Settings.WallPenetrationTeamCheck = New
		end
	}).Default = Rivals.Settings.WallPenetrationTeamCheck

	RivalsWallPenSection:AddToggle({
		Name = "Удерживать цель",
		Value = Rivals.Settings.WallPenetrationSticky,
		Callback = function(New, Old)
			Rivals.Settings.WallPenetrationSticky = New
		end
	}).Default = Rivals.Settings.WallPenetrationSticky

	RivalsWallPenSection:AddToggle({
		Name = "Позиционный desync",
		Value = Rivals.Settings.WallPenetrationDesync,
		Callback = function(New, Old)
			Rivals.Settings.WallPenetrationDesync = New
			SyncRivals()
		end
	}).Default = Rivals.Settings.WallPenetrationDesync

	RivalsTargetSection:AddSlider({
		Name = "Вероятность попадания, %",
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
		Name = "Макс. расстояние",
		Value = Rivals.Settings.WallPenetrationMaxDistance,
		Callback = function(New, Old)
			Rivals.Settings.WallPenetrationMaxDistance = New
		end,
		Min = 50,
		Max = 600,
		Decimals = 1 -- 0 нельзя: в UI-библиотеке баг (tostring(nil) -> 'nil' -> %0.nilf)
	}).Default = Rivals.Settings.WallPenetrationMaxDistance

	RivalsTargetSection:AddDropdown({
		Name = "Часть тела",
		Value = Rivals.Settings.WallPenetrationAimPart,
		Callback = function(New, Old)
			Rivals.Settings.WallPenetrationAimPart = New
		end,
		List = {"Smart", "Head", "UpperTorso", "LowerTorso", "HumanoidRootPart"},
		Nothing = "Smart"
	}).Default = Rivals.Settings.WallPenetrationAimPart

	-- Разброс оружия: 0 = полностью убрать, 1 = как в игре (по умолчанию)
	RivalsWallPenSection:AddToggle({ Name = "Без телепорта (может отключить прострел)", Value = Rivals.Settings.AvoidMeleeExposure,
		Callback = function(Value) Rivals.Settings.AvoidMeleeExposure = Value SyncRivals() end })
	RivalsWallPenSection:AddToggle({ Name = "Автострельба через стены", Value = Rivals.Settings.AutoFire,
		Callback = function(Value) Rivals.Settings.AutoFire = Value SyncRivals() end })
	RivalsWallPenSection:AddLabel({ Name = "Неуязвимость / катана / Riot Shield: пропуск цели" })
	RivalsWallPenSection:AddLabel({ Name = "Автострельба работает только с закрытым меню" })

	RivalsWeaponSection:AddSlider({
		Name = "Разброс: 0 нет, 1 обычный",
		Value = Rivals.Settings.SpreadMultiplier,
		Callback = function(New, Old)
			Rivals.Settings.SpreadMultiplier = New
			SyncRivals()
		end,
		Min = 0,
		Max = 1,
		Decimals = 1 -- 0 нельзя: в UI-библиотеке баг (tostring(nil) -> 'nil' -> %0.nilf)
	}).Default = Rivals.Settings.SpreadMultiplier

	-- Отдача оружия: 0 = полностью убрать, 1 = как в игре (по умолчанию)
	RivalsWeaponSection:AddSlider({
		Name = "Отдача: 0 нет, 1 обычная",
		Value = Rivals.Settings.RecoilMultiplier,
		Callback = function(New, Old)
			Rivals.Settings.RecoilMultiplier = New
			SyncRivals()
		end,
		Min = 0,
		Max = 1,
		Decimals = 1 -- 0 нельзя: в UI-библиотеке баг (tostring(nil) -> 'nil' -> %0.nilf)
	}).Default = Rivals.Settings.RecoilMultiplier

	-- Скорострельность: 1 = как в игре, 5 = стрелять в 5 раз быстрее
	RivalsWeaponSection:AddSlider({
		Name = "Темп стрельбы: 1 обычный, 5 x5",
		Value = Rivals.Settings.FireRateMultiplier or 1,
		Callback = function(New, Old)
			Rivals.Settings.FireRateMultiplier = New
			SyncRivals()
		end,
		Min = 1,
		Max = 5,
		Decimals = 1 -- 0 нельзя: в UI-библиотеке баг (tostring(nil) -> 'nil' -> %0.nilf)
	}).Default = Rivals.Settings.FireRateMultiplier or 1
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
			Name = "Загрузить: " .. Name,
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
	Name = "Имя конфига",
	Value = ConfigNameValue,
	Callback = function(New, Old)
		ConfigNameValue = tostring(New or "")
	end
})
if ConfigNameBox then
	ConfigNameBox.Default = ConfigNameValue
end

ConfigsSection:AddButton({
	Name = "Сохранить конфиг",
	Callback = function()
		if Configs and Configs.Functions then
			Configs.Functions:Save(ConfigNameValue)
			RefreshConfigList()
		end
	end
})

ConfigsSection:AddButton({
	Name = "Загрузить конфиг",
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
	Name = "Удалить конфиг",
	Callback = function()
		if Configs and Configs.Functions then
			Configs.Functions:Delete(ConfigNameValue)
			RefreshConfigList()
		end
	end
})

ConfigsSection:AddButton({
	Name = "Сохранить сейчас",
	Callback = function()
		if Configs and Configs.Functions then
			Configs.Functions:SaveAutoNow()
		end
	end
})

ConfigsSection:AddButton({
	Name = "Обновить список",
	Callback = function()
		RefreshConfigList()
	end
})

RefreshConfigList()

--// Functions / Functions

FunctionsSection:AddButton({
	Name = "Сбросить настройки",
	Callback = function()
		Misc.Functions:ResetSettings()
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
	Name = "Перезапустить",
	Callback = function()
		Aimbot.Functions:Restart()
		WallHack.Functions:Restart()
		if Rivals and Rivals.Functions then
			Rivals.Functions:Restart()
		end
	end
})

FunctionsSection:AddButton({
	Name = "Выгрузить",
	Callback = Library.Unload,
})

FunctionsSection:AddButton({
	Name = "Скопировать страницу скрипта",
	Callback = function()
		setclipboard("https://github.com/jonnypups/fallen-ext")
	end
})

--// UI sync после загрузки конфига

if Root then
	Root.SyncUI = function()
		UpdateTriggerKeyButton()
		for Key, Widget in pairs(MiscWidgets) do
			if Widget.Set then Widget:Set(Misc.Settings[Key .. "Enabled"]) end
		end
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

local function DisableAutoTranslation(Object)
	if Object:IsA("GuiBase2d") then Object.AutoLocalize = false end
end
DisableAutoTranslation(MenuGui)
for _, Object in ipairs(MenuGui:GetDescendants()) do DisableAutoTranslation(Object) end
MenuLocaleConnection = MenuGui.DescendantAdded:Connect(DisableAutoTranslation)
local Tabs = MenuFrame:FindFirstChild("tabsHolder", true)
local Layout = Tabs and Tabs:FindFirstChild("tabHolderList")
if Layout then Layout.Padding = UDim.new(0, 8) end

--// Ready flag

if getgenv().MaDjugaHook then
	assert(Root.UI and Root.UI.IsReady(), "Menu GUI did not remain attached")
	Root.UI.Show()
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
