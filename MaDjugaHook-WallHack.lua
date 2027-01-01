--[[

	MaDjugaHook - Wall Hack

	Визуалы рисуются через ScreenGui (Frame / TextLabel / UIStroke / UICorner / Highlight),
	а не через Drawing API экзекутора. Так ESP, трейсеры, боксы, точки на голове,
	полоски здоровья, прицел и Chams работают в любом экзекуторе — даже если
	Drawing у него не рендерится или отсутствует.

	Шкала прозрачности как в старом UI: 1 = полностью видно, 0 = невидимо.

	Оптимизация (v8):
	- игроки ищутся за O(1) по словарю (без линейного перебора WrappedPlayers);
	- проекции WorldToViewportPoint считаются один раз на игрока за кадр
	  и переиспользуются для ESP / трейсера / бокса / точки на голове / полоски здоровья;
	- каждое свойство GUI-объекта пишется только при реальном изменении значения (кэш);
	- шрифт, позиция мыши и размер вьюпорта берутся один раз за кадр;
	- в горячем цикле нет новых замыканий и таблиц;
	- при выключенном Wall Hack / выключенных визуалах кадр не тратит время на проекции.

]]

--// Cache

local select, next, tostring, pcall, getgenv, setmetatable, type, ipairs = select, next, tostring, pcall, getgenv, setmetatable, type, ipairs
local mathfloor, mathabs, mathcos, mathsin, mathrad, mathdeg, mathatan2, mathsqrt, mathmax, mathmin, mathclamp = math.floor, math.abs, math.cos, math.sin, math.rad, math.deg, math.atan2, math.sqrt, math.max, math.min, math.clamp
local Vector2new, Vector3new, CFramenew, Color3fromRGB = Vector2.new, Vector3.new, CFrame.new, Color3.fromRGB
local UDim2fromOffset, UDimnew = UDim2.fromOffset, UDim.new

--// Launching checks

if not getgenv().MaDjugaHook or getgenv().MaDjugaHook.WallHack then return end

--// Services

local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Players = game:GetService("Players")
local LocalPlayer = Players.LocalPlayer
local Camera = workspace.CurrentCamera

--// Constants

local GUI_NAME = "MaDjugaHook_Visuals"
local GUI_DISPLAY_ORDER = 999000

local FONT_NAMES = { UI = "GothamMedium", System = "SourceSans", Plex = "RobotoMono", Monospace = "Code" }

--// Variables

local ServiceConnections = {}
local Gui = nil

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
			EntireBody = false
		},

		ESPSettings = {
			Enabled = true,
			TextColor = Color3fromRGB(255, 255, 255),
			TextSize = 14,
			Outline = true,
			OutlineColor = Color3fromRGB(0, 0, 0),
			TextTransparency = 0.7,
			TextFont = "UI", -- UI, System, Plex, Monospace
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
			Type = 1, -- 1 - 3D; 2 - 2D
			Color = Color3fromRGB(255, 255, 255),
			Transparency = 0.7,
			Thickness = 1,
			Filled = false,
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
		},

		-- Цвет визуалов игрока, на которого наведён аимбот (Aimbot.Locked)
		AimTargetSettings = {
			Enabled = true,
			Color = Color3fromRGB(255, 80, 80)
		},

		-- Линия (snapline) к игроку, на которого наведён аимбот / Silent Aim
		SnaplinesSettings = {
			Enabled = true,
			Type = 1, -- 1 - Bottom; 2 - Center; 3 - Mouse
			Transparency = 0.7,
			Thickness = 1,
			Color = Color3fromRGB(255, 255, 255)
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

		Parts = {}
	},

	SnapLine = { Frame = nil },

	WrappedPlayers = {}
}

local Environment = getgenv().MaDjugaHook.WallHack

--// Helpers

-- Прозрачность Drawing (1 = видно) -> прозрачность GUI (0 = видно)
local function ToAlpha(Value)
	if type(Value) ~= "number" then
		Value = 1
	end
	if Value < 0 then
		Value = 0
	elseif Value > 1 then
		Value = 1
	end
	return 1 - Value
end

local FontCache = {}

local function GetFontEnum(Key)
	return Enum.Font[Key]
end

local function ResolveFont(FontName)
	if type(FontName) ~= "string" then
		FontName = "UI"
	end

	local Cached = FontCache[FontName]
	if Cached ~= nil then
		if Cached == false then
			return nil
		end
		return Cached
	end

	local Key = FONT_NAMES[FontName] or FontName
	if type(Key) ~= "string" then
		Key = "GothamMedium"
	end

	local Font = nil
	if Enum and Enum.Font then
		local Ok, Result = pcall(GetFontEnum, Key)
		if Ok and Result then
			Font = Result
		end
	end

	if Font then
		FontCache[FontName] = Font
	else
		FontCache[FontName] = false
	end
	return Font
end

local function GetCamera()
	local CurrentCamera = workspace.CurrentCamera
	if CurrentCamera then
		Camera = CurrentCamera
	end
	return Camera
end

-- Камера берётся один раз за кадр (в OnRender), а не на каждую проекцию
local FrameCamera = nil

local function GetViewportSize()
	local Cam = FrameCamera or GetCamera()
	if Cam and Cam.ViewportSize then
		return Cam.ViewportSize
	end
	return Vector2new(1920, 1080)
end

local function WorldToViewportPoint(Position)
	local Cam = FrameCamera
	if not Cam then
		Cam = GetCamera()
		if not Cam then
			return Vector3new(0, 0, -1), false
		end
	end
	return Cam:WorldToViewportPoint(Position)
end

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

local function SetParent(Object, Parent)
	Object.Parent = Parent
end

local function EnsureGui()
	if Gui then
		if not Gui.Parent then
			local Parent = GetGuiParent()
			if Parent then
				pcall(SetParent, Gui, Parent)
			end
		end
		return Gui
	end

	local Ok, NewGui = pcall(Instance.new, "ScreenGui")
	if not Ok or not NewGui then
		return nil
	end

	Gui = NewGui
	pcall(function()
		Gui.Name = GUI_NAME
		Gui.ResetOnSpawn = false
		Gui.IgnoreGuiInset = true
		Gui.DisplayOrder = GUI_DISPLAY_ORDER
		Gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	end)

	local Parent = GetGuiParent()
	if Parent then
		pcall(function()
			Gui.Parent = Parent
		end)
	end

	return Gui
end

local function AddStroke(Object)
	local Ok, Stroke = pcall(Instance.new, "UIStroke")
	if not Ok or not Stroke then
		return nil
	end
	pcall(function()
		Stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
		Stroke.Color = Color3fromRGB(0, 0, 0)
		Stroke.Thickness = 1
		Stroke.Transparency = 0
		Stroke.Enabled = true
		Stroke.Parent = Object
	end)
	return Stroke
end

local function AddCorner(Object)
	local Ok, Corner = pcall(Instance.new, "UICorner")
	if not Ok or not Corner then
		return nil
	end
	pcall(function()
		Corner.CornerRadius = UDimnew(1, 0)
		Corner.Parent = Object
	end)
	return Corner
end

local function NewLineFrame(Parent, Name)
	local Frame = Instance.new("Frame")
	Frame.Name = Name
	Frame.BorderSizePixel = 0
	Frame.AnchorPoint = Vector2new(0.5, 0.5)
	Frame.Position = UDim2fromOffset(0, 0)
	Frame.Size = UDim2fromOffset(0, 1)
	Frame.BackgroundColor3 = Color3fromRGB(255, 255, 255)
	Frame.BackgroundTransparency = 0
	Frame.Visible = false
	Frame.ZIndex = 4
	Frame.Parent = Parent
	return Frame
end

local function NewCircleFrame(Parent, Name)
	local Frame = Instance.new("Frame")
	Frame.Name = Name
	Frame.BorderSizePixel = 0
	Frame.AnchorPoint = Vector2new(0.5, 0.5)
	Frame.Position = UDim2fromOffset(0, 0)
	Frame.Size = UDim2fromOffset(0, 0)
	Frame.BackgroundColor3 = Color3fromRGB(255, 255, 255)
	Frame.BackgroundTransparency = 1
	Frame.Visible = false
	AddCorner(Frame)
	local Stroke = AddStroke(Frame)
	Frame.Parent = Parent
	return Frame, Stroke
end

-- Кэширующая запись свойств: пишем в Instance только когда значение изменилось
local function WriteProp(Object, Property, Cache, Key, Value)
	if Cache[Key] == Value then
		return
	end
	Cache[Key] = Value
	Object[Property] = Value
end

local function WriteOffset(Object, Property, Cache, KeyX, KeyY, X, Y)
	if Cache[KeyX] == X and Cache[KeyY] == Y then
		return
	end
	Cache[KeyX] = X
	Cache[KeyY] = Y
	Object[Property] = UDim2fromOffset(X, Y)
end

local function HideLine(Frame, Cache)
	if Cache.Visible ~= false then
		Cache.Visible = false
		if Frame then
			Frame.Visible = false
		end
	end
end

local function SetLine(Frame, FromX, FromY, ToX, ToY, Thickness, Color, Transparency, Cache)
	if not Frame then
		return
	end

	local DX, DY = ToX - FromX, ToY - FromY
	local Length = mathsqrt(DX * DX + DY * DY)
	if Length < 0.5 then
		if Cache then
			HideLine(Frame, Cache)
		else
			Frame.Visible = false
		end
		return
	end

	local Thick = mathmax(Thickness or 1, 1)
	local Alpha = ToAlpha(Transparency)

	if Cache then
		if Cache.Visible == true
			and Cache.FromX == FromX and Cache.FromY == FromY
			and Cache.ToX == ToX and Cache.ToY == ToY
			and Cache.Thickness == Thick
			and Cache.Color == Color
			and Cache.Alpha == Alpha then
			return
		end
		Cache.Visible = true
		Cache.FromX, Cache.FromY, Cache.ToX, Cache.ToY = FromX, FromY, ToX, ToY
		Cache.Thickness = Thick
		Cache.Color = Color
		Cache.Alpha = Alpha
	end

	Frame.Size = UDim2fromOffset(Length, Thick)
	Frame.Position = UDim2fromOffset((FromX + ToX) / 2, (FromY + ToY) / 2)
	Frame.Rotation = mathdeg(mathatan2(DY, DX))
	Frame.BackgroundColor3 = Color
	Frame.BackgroundTransparency = Alpha
	Frame.Visible = true
end

local function DestroyWidget(Object)
	if Object then
		pcall(function()
			Object:Destroy()
		end)
	end
end

--// Players

-- O(1) поиск обёрнутого игрока: словарь по объекту Player + запасной по имени
local PlayerTablesByPlayer = {}
local PlayerTablesByName = {}

local function GetPlayerTable(Player)
	if not Player then
		return nil
	end

	local Value = PlayerTablesByPlayer[Player]
	if Value then
		return Value
	end

	local Name = Player.Name
	if Name then
		return PlayerTablesByName[Name]
	end

	return nil
end

local function GetRigType(Humanoid)
	return Humanoid.RigType
end

local function DetectRig(Character, Humanoid)
	if not Character then
		return nil
	end

	Humanoid = Humanoid or Character:FindFirstChildOfClass("Humanoid")
	if Humanoid then
		local OkRig, RigType = pcall(GetRigType, Humanoid)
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

local function IsTeammate(Player)
	if not Player or not LocalPlayer or Player == LocalPlayer then
		return false
	end

	local Ok, Result = pcall(function()
		local PlayerTeam, LocalTeam = Player.Team, LocalPlayer.Team
		PlayerTeam = type(PlayerTeam) == "string" and PlayerTeam or ""
		LocalTeam = type(LocalTeam) == "string" and LocalTeam or ""

		if PlayerTeam ~= "" and LocalTeam ~= "" then
			return PlayerTeam == LocalTeam
		end

		-- В режимах без команд (обе Team пустые) все игроки — враги,
		-- даже если TeamColor у всех одинаковый (например, White).
		if PlayerTeam == "" and LocalTeam == "" then
			return false
		end

		return Player.TeamColor == LocalPlayer.TeamColor
	end)

	return Ok and Result == true
end

--// Widgets

local function EnsureESP(PlayerTable, Player, Parent)
	if PlayerTable.ESP then
		return
	end

	local Ok, Result = pcall(function()
		local Label = Instance.new("TextLabel")
		Label.Name = "MaDjugaHook_ESP_" .. tostring(Player.Name)
		Label.BackgroundTransparency = 1
		Label.BorderSizePixel = 0
		Label.AutomaticSize = Enum.AutomaticSize.XY
		Label.Size = UDim2fromOffset(0, 0)
		Label.AnchorPoint = Vector2new(0.5, 0.5)
		Label.Position = UDim2fromOffset(0, -1000)
		Label.Text = ""
		Label.TextColor3 = Color3fromRGB(255, 255, 255)
		Label.TextSize = 14
		Label.TextTransparency = 0.3
		Label.Font = ResolveFont("UI") or Enum.Font.GothamMedium
		Label.TextXAlignment = Enum.TextXAlignment.Center
		Label.TextYAlignment = Enum.TextYAlignment.Center
		Label.RichText = false
		Label.ClipsDescendants = false
		Label.Visible = false
		Label.ZIndex = 6
		Label.Parent = Parent

		local Stroke = AddStroke(Label)
		return { Label = Label, Stroke = Stroke, Visible = false, Text = "", Cache = {} }
	end)

	if Ok and Result then
		PlayerTable.ESP = Result
	end
end

local function EnsureTracer(PlayerTable, Player, Parent)
	if PlayerTable.Tracer then
		return
	end

	local Ok, Frame = pcall(NewLineFrame, Parent, "MaDjugaHook_Tracer_" .. tostring(Player.Name))
	if Ok and Frame then
		PlayerTable.Tracer = { Frame = Frame, Cache = { Visible = false } }
	end
end

local function EnsureBox(PlayerTable, Player, Parent)
	if PlayerTable.Box and PlayerTable.Box.Frame then
		return
	end

	local Ok, Result = pcall(function()
		local Frame = Instance.new("Frame")
		Frame.Name = "MaDjugaHook_Box_" .. tostring(Player.Name)
		Frame.BorderSizePixel = 0
		Frame.AnchorPoint = Vector2new(0, 0)
		Frame.Position = UDim2fromOffset(0, 0)
		Frame.Size = UDim2fromOffset(0, 0)
		Frame.BackgroundColor3 = Color3fromRGB(255, 255, 255)
		Frame.BackgroundTransparency = 1
		Frame.Visible = false
		Frame.ZIndex = 3
		Frame.Parent = Parent

		local Stroke = AddStroke(Frame)
		return { Frame = Frame, Stroke = Stroke, Cache = { Visible = false } }
	end)

	if Ok and Result then
		PlayerTable.Box = Result
	end
end

local function EnsureHeadDot(PlayerTable, Player, Parent)
	if PlayerTable.HeadDot then
		return
	end

	local Ok, Frame, Stroke = pcall(NewCircleFrame, Parent, "MaDjugaHook_HeadDot_" .. tostring(Player.Name))
	if Ok and Frame then
		Frame.ZIndex = 5
		PlayerTable.HeadDot = { Frame = Frame, Stroke = Stroke, Cache = { Visible = false } }
	end
end

local function EnsureHealthBar(PlayerTable, Player, Parent)
	if PlayerTable.HealthBar.Main and PlayerTable.HealthBar.Outline then
		return
	end

	local Ok, Result = pcall(function()
		local Outline = Instance.new("Frame")
		Outline.Name = "MaDjugaHook_HealthBar_Outline_" .. tostring(Player.Name)
		Outline.BorderSizePixel = 0
		Outline.AnchorPoint = Vector2new(0, 0)
		Outline.Position = UDim2fromOffset(0, 0)
		Outline.Size = UDim2fromOffset(0, 0)
		Outline.BackgroundTransparency = 1
		Outline.Visible = false
		Outline.ZIndex = 1
		Outline.Parent = Parent
		local OutlineStroke = AddStroke(Outline)

		local Main = Instance.new("Frame")
		Main.Name = "MaDjugaHook_HealthBar_Main_" .. tostring(Player.Name)
		Main.BorderSizePixel = 0
		Main.AnchorPoint = Vector2new(0, 0)
		Main.Position = UDim2fromOffset(0, 0)
		Main.Size = UDim2fromOffset(0, 0)
		Main.BackgroundColor3 = Color3fromRGB(255, 255, 255)
		Main.BackgroundTransparency = 0
		Main.Visible = false
		Main.ZIndex = 2
		Main.Parent = Parent

		return { Outline = Outline, OutlineStroke = OutlineStroke, Main = Main, Cache = { OVisible = false, MVisible = false } }
	end)

	if Ok and Result then
		PlayerTable.HealthBar.Outline = Result.Outline
		PlayerTable.HealthBar.OutlineStroke = Result.OutlineStroke
		PlayerTable.HealthBar.Main = Result.Main
		PlayerTable.HealthBar.Cache = Result.Cache
	end
end

local function EnsurePlayerWidgets(PlayerTable, Player, Parent)
	if not Parent then
		return
	end
	pcall(EnsureESP, PlayerTable, Player, Parent)
	pcall(EnsureTracer, PlayerTable, Player, Parent)
	pcall(EnsureBox, PlayerTable, Player, Parent)
	pcall(EnsureHeadDot, PlayerTable, Player, Parent)
	pcall(EnsureHealthBar, PlayerTable, Player, Parent)
end

local function DestroyPlayerWidgets(PlayerTable)
	if PlayerTable.ESP then
		DestroyWidget(PlayerTable.ESP.Label)
		PlayerTable.ESP = nil
	end
	if PlayerTable.Tracer then
		DestroyWidget(PlayerTable.Tracer.Frame)
		PlayerTable.Tracer = nil
	end
	if PlayerTable.Box then
		DestroyWidget(PlayerTable.Box.Frame)
		PlayerTable.Box = nil
	end
	if PlayerTable.HeadDot then
		DestroyWidget(PlayerTable.HeadDot.Frame)
		PlayerTable.HeadDot = nil
	end
	if PlayerTable.HealthBar then
		DestroyWidget(PlayerTable.HealthBar.Main)
		DestroyWidget(PlayerTable.HealthBar.Outline)
		PlayerTable.HealthBar = { Main = nil, Outline = nil, OutlineStroke = nil }
	end
	if PlayerTable.Chams then
		local Highlight = PlayerTable.Chams.Highlight
		if Highlight then
			pcall(function()
				Highlight.Enabled = false
				Highlight:Destroy()
			end)
		end
		PlayerTable.Chams = {}
	end
end

--// Frame projection cache

-- Один общий кэш на кадр (игроки обновляются последовательно, без рекурсии).
-- Одна и та же точка проецируется WorldToViewportPoint один раз на игрока
-- и переиспользуется ESP / трейсером / боксом / точкой на голове / полоской здоровья.
local Geo = {
	HeadVec = nil, HeadOn = false,
	HeadTopVec = nil,
	DotTopVec = nil, DotBottomVec = nil,
	HRPVec = nil, HRPOn = false,
	FeetVec = nil,
	TracerEndVec = nil, TracerEndOn = false,
	TracerLegsVec = nil,
	BoundsIncrease = nil,
	BoundsMinX = nil, BoundsMinY = nil, BoundsMaxX = nil, BoundsMaxY = nil,
	MouseVec = nil,
	Viewport = nil,
	LocalRootChecked = false,
	LocalRootPos = nil
}

local function ResetGeo()
	Geo.HeadVec = nil
	Geo.HeadOn = false
	Geo.HeadTopVec = nil
	Geo.DotTopVec = nil
	Geo.DotBottomVec = nil
	Geo.HRPVec = nil
	Geo.HRPOn = false
	Geo.FeetVec = nil
	Geo.TracerEndVec = nil
	Geo.TracerEndOn = false
	Geo.TracerLegsVec = nil
	Geo.BoundsIncrease = nil
	Geo.BoundsMinX = nil
	Geo.MouseVec = nil
	Geo.Viewport = nil
	Geo.LocalRootChecked = false
	Geo.LocalRootPos = nil
end

local function GeoHead(Head)
	if not Geo.HeadVec then
		local Vec, On = WorldToViewportPoint(Head.Position)
		Geo.HeadVec, Geo.HeadOn = Vec, On
	end
	return Geo.HeadVec, Geo.HeadOn
end

local function GeoHeadTop(Head)
	if not Geo.HeadTopVec then
		Geo.HeadTopVec = WorldToViewportPoint(Head.Position + Vector3new(0, 0.5, 0))
	end
	return Geo.HeadTopVec
end

local function GeoDotTop(Head)
	if not Geo.DotTopVec then
		Geo.DotTopVec = WorldToViewportPoint((Head.CFrame * CFramenew(0, Head.Size.Y / 2, 0)).Position)
	end
	return Geo.DotTopVec
end

local function GeoDotBottom(Head)
	if not Geo.DotBottomVec then
		Geo.DotBottomVec = WorldToViewportPoint((Head.CFrame * CFramenew(0, -Head.Size.Y / 2, 0)).Position)
	end
	return Geo.DotBottomVec
end

local function GeoHRP(HRP)
	if not Geo.HRPVec then
		local Vec, On = WorldToViewportPoint(HRP.Position)
		Geo.HRPVec, Geo.HRPOn = Vec, On
	end
	return Geo.HRPVec, Geo.HRPOn
end

local function GeoFeet(HRP)
	if not Geo.FeetVec then
		Geo.FeetVec = WorldToViewportPoint(HRP.Position - Vector3new(0, 3, 0))
	end
	return Geo.FeetVec
end

local function GeoTracerEnd(HRP)
	if not Geo.TracerEndVec then
		local Vec, On = WorldToViewportPoint((HRP.CFrame * CFramenew(0, -HRP.Size.Y - 0.5, 0)).Position)
		Geo.TracerEndVec, Geo.TracerEndOn = Vec, On
	end
	return Geo.TracerEndVec, Geo.TracerEndOn
end

local function GeoTracerLegs(HRP)
	if not Geo.TracerLegsVec then
		Geo.TracerLegsVec = WorldToViewportPoint(HRP.Position - Vector3new(0, 1.5, 0))
	end
	return Geo.TracerLegsVec
end

local function GeoViewport()
	local V = Geo.Viewport
	if not V then
		V = GetViewportSize()
		Geo.Viewport = V
	end
	return V
end

local function GeoMouse()
	local M = Geo.MouseVec
	if not M then
		M = UserInputService:GetMouseLocation()
		Geo.MouseVec = M
	end
	return M
end

local function GeoLocalRootPos()
	if not Geo.LocalRootChecked then
		Geo.LocalRootChecked = true
		local LocalCharacter = LocalPlayer.Character
		local LocalRoot = LocalCharacter and LocalCharacter:FindFirstChild("HumanoidRootPart")
		Geo.LocalRootPos = LocalRoot and LocalRoot.Position or nil
	end
	return Geo.LocalRootPos
end

--// Bounds

local function GetBoxBounds(HRP, Head, Increase)
	local Inc = Increase or 1
	if Geo.BoundsIncrease == Inc and Geo.BoundsMinX then
		return Geo.BoundsMinX, Geo.BoundsMinY, Geo.BoundsMaxX, Geo.BoundsMaxY
	end

	local CF = HRP.CFrame
	local Size = HRP.Size * Inc
	if Size.X < 0.1 then
		Size = Vector3new(2, 2, 1)
	end

	local P1 = WorldToViewportPoint((CF * CFramenew(Size.X, Size.Y, 0)).Position)
	local P2 = WorldToViewportPoint((CF * CFramenew(-Size.X, Size.Y, 0)).Position)
	local P3 = WorldToViewportPoint((CF * CFramenew(Size.X, -Size.Y, 0)).Position)
	local P4 = WorldToViewportPoint((CF * CFramenew(-Size.X, -Size.Y, 0)).Position)
	local HeadTop = GeoHeadTop(Head)
	local Feet = GeoFeet(HRP)

	local MinX = mathmin(P1.X, P2.X, P3.X, P4.X)
	local MaxX = mathmax(P1.X, P2.X, P3.X, P4.X)
	local MinY = mathmin(P1.Y, P2.Y, P3.Y, P4.Y, HeadTop.Y)
	local MaxY = mathmax(P1.Y, P2.Y, P3.Y, P4.Y, Feet.Y)

	if MaxX - MinX < 6 then
		MinX -= 3
		MaxX += 3
	end
	if MaxY - MinY < 6 then
		MaxY = MinY + 6
	end

	Geo.BoundsIncrease = Inc
	Geo.BoundsMinX, Geo.BoundsMinY, Geo.BoundsMaxX, Geo.BoundsMaxY = MinX, MinY, MaxX, MaxY
	return MinX, MinY, MaxX, MaxY
end

--// Visual updates

-- Игрок, на которого наведён аимбот в этом кадре (Aimbot.Locked), и
-- настройки подсветки/снаплайна цели
local FrameAimTarget = nil
local SnapLine = nil
local SnapLineCache = { Visible = false }

local function GetAimTargetPlayer()
	local Root = getgenv().MaDjugaHook
	local Aimbot = Root and Root.Aimbot
	if type(Aimbot) ~= "table" then
		return nil
	end

	local Settings = Aimbot.Settings
	if type(Settings) ~= "table" or not Settings.Enabled then
		return nil
	end

	local Target = Aimbot.Locked
	if Target and Target.Parent then
		return Target
	end

	return nil
end

-- Цвет визуала: для цели аима — настроенный цвет, для остальных — обычный
local function ResolveVisualColor(DefaultColor, IsTarget)
	if IsTarget then
		local TargetSettings = Environment.Visuals.AimTargetSettings
		if TargetSettings and TargetSettings.Enabled then
			return TargetSettings.Color or DefaultColor
		end
	end
	return DefaultColor
end

local function HideESP(ESP)
	if ESP and (ESP.Visible or ESP.Cache.Vis ~= false) then
		ESP.Visible = false
		ESP.Cache.Vis = false
		if ESP.Label then
			ESP.Label.Visible = false
		end
	end
end

local function UpdateESP(PlayerTable, Player, Character, Humanoid, Head, HRP, IsTarget)
	local ESP = PlayerTable.ESP
	if not ESP or not ESP.Label then
		return
	end

	local Cache = ESP.Cache
	local ESPSettings = Environment.Visuals.ESPSettings
	if not (Environment.Settings.Enabled and ESPSettings.Enabled) then
		HideESP(ESP)
		return
	end

	local Vector, OnScreen = GeoHead(Head)
	if not OnScreen or not (PlayerTable.Checks.Alive and PlayerTable.Checks.Team) then
		HideESP(ESP)
		return
	end

	local LocalRootPos = GeoLocalRootPos()
	local Distance = 0
	if LocalRootPos then
		Distance = mathfloor((HRP.Position - LocalRootPos).Magnitude)
	end

	local DisplayName = Player.DisplayName or Player.Name
	local Tool = Character:FindFirstChildOfClass("Tool")

	local Content = ""
	if ESPSettings.DisplayName then
		Content = DisplayName == Player.Name and Player.Name or (DisplayName .. " {" .. Player.Name .. "}")
	end
	if ESPSettings.DisplayHealth then
		Content = "(" .. tostring(mathfloor(Humanoid.Health)) .. ")" .. (ESPSettings.DisplayName and " " or "") .. Content
	end
	if ESPSettings.DisplayDistance then
		Content = Content .. " [" .. tostring(Distance) .. "]"
	end

	local Text = (Tool and "[" .. Tool.Name .. "]\n" or "") .. Content
	local Label = ESP.Label

	WriteProp(Label, "Text", Cache, "Text", Text)
	WriteProp(Label, "TextColor3", Cache, "TextColor", ResolveVisualColor(ESPSettings.TextColor, IsTarget))
	WriteProp(Label, "TextSize", Cache, "TextSize", ESPSettings.TextSize or 14)
	WriteProp(Label, "TextTransparency", Cache, "TextAlpha", ToAlpha(ESPSettings.TextTransparency))
	WriteProp(Label, "Font", Cache, "Font", ResolveFont(ESPSettings.TextFont) or Label.Font)
	WriteOffset(Label, "Position", Cache, "PX", "PY", Vector.X, Vector.Y - (ESPSettings.Offset or 0) - (Tool and 10 or 0))
	WriteProp(Label, "Visible", Cache, "Vis", true)

	if ESP.Stroke then
		WriteProp(ESP.Stroke, "Enabled", Cache, "SEnabled", ESPSettings.Outline and true or false)
		WriteProp(ESP.Stroke, "Color", Cache, "SColor", ESPSettings.OutlineColor)
		WriteProp(ESP.Stroke, "Thickness", Cache, "SThick", 1)
		WriteProp(ESP.Stroke, "Transparency", Cache, "SAlpha", ToAlpha(ESPSettings.TextTransparency))
	end

	ESP.Visible = true
	ESP.Text = Text
end

local function UpdateTracer(PlayerTable, Head, HRP, IsTarget)
	local Tracer = PlayerTable.Tracer
	if not Tracer or not Tracer.Frame then
		return
	end

	local Cache = Tracer.Cache
	local TS = Environment.Visuals.TracersSettings
	if not (Environment.Settings.Enabled and TS.Enabled) or not (PlayerTable.Checks.Alive and PlayerTable.Checks.Team) then
		HideLine(Tracer.Frame, Cache)
		return
	end

	local EndVec, OnScreen = GeoTracerEnd(HRP)
	if not OnScreen then
		HideLine(Tracer.Frame, Cache)
		return
	end

	local ToX, ToY
	if Environment.Visuals.BoxSettings.Type == 1 then
		ToX, ToY = EndVec.X, EndVec.Y
	else
		local CenterVec = GeoHRP(HRP)
		local HeadOffset = GeoHeadTop(Head)
		local LegsOffset = GeoTracerLegs(HRP)
		ToX = CenterVec.X
		ToY = CenterVec.Y - (HeadOffset.Y - LegsOffset.Y) * 0.75
	end

	local Viewport = GeoViewport()
	local FromX, FromY
	if TS.Type == 1 then
		FromX, FromY = Viewport.X / 2, Viewport.Y
	elseif TS.Type == 2 then
		FromX, FromY = Viewport.X / 2, Viewport.Y / 2
	elseif TS.Type == 3 then
		local Mouse = GeoMouse()
		FromX, FromY = Mouse.X, Mouse.Y
	else
		FromX, FromY = Viewport.X / 2, Viewport.Y
	end

	SetLine(Tracer.Frame, FromX, FromY, ToX, ToY, TS.Thickness, ResolveVisualColor(TS.Color, IsTarget), TS.Transparency, Cache)
end

local function HideBox(Box)
	if Box and Box.Cache and Box.Cache.Visible ~= false then
		Box.Cache.Visible = false
		if Box.Frame then
			Box.Frame.Visible = false
		end
	end
end

local function UpdateBox(PlayerTable, Head, HRP, IsTarget)
	local Box = PlayerTable.Box
	if not Box or not Box.Frame then
		return
	end

	local Cache = Box.Cache
	local BS = Environment.Visuals.BoxSettings
	if not (Environment.Settings.Enabled and BS.Enabled) or not (PlayerTable.Checks.Alive and PlayerTable.Checks.Team) then
		HideBox(Box)
		return
	end

	local _, OnScreen = GeoHRP(HRP)
	if not OnScreen then
		HideBox(Box)
		return
	end

	local MinX, MinY, MaxX, MaxY = GetBoxBounds(HRP, Head, BS.Increase)
	local Frame = Box.Frame
	local BoxColor = ResolveVisualColor(BS.Color, IsTarget)

	WriteOffset(Frame, "Position", Cache, "PX", "PY", MinX, MinY)
	WriteOffset(Frame, "Size", Cache, "SX", "SY", MaxX - MinX, MaxY - MinY)
	WriteProp(Frame, "BackgroundColor3", Cache, "BgColor", BoxColor)
	WriteProp(Frame, "BackgroundTransparency", Cache, "BgAlpha", BS.Filled and ToAlpha(BS.Transparency) or 1)
	WriteProp(Frame, "Visible", Cache, "Visible", true)

	if Box.Stroke then
		WriteProp(Box.Stroke, "Enabled", Cache, "SEnabled", not BS.Filled)
		WriteProp(Box.Stroke, "Color", Cache, "SColor", BoxColor)
		WriteProp(Box.Stroke, "Thickness", Cache, "SThick", mathmax(BS.Thickness or 1, 1))
		WriteProp(Box.Stroke, "Transparency", Cache, "SAlpha", ToAlpha(BS.Transparency))
	end
end

local function HideHeadDot(HeadDot)
	if HeadDot and HeadDot.Cache and HeadDot.Cache.Visible ~= false then
		HeadDot.Cache.Visible = false
		if HeadDot.Frame then
			HeadDot.Frame.Visible = false
		end
	end
end

local function UpdateHeadDot(PlayerTable, Head, IsTarget)
	local HeadDot = PlayerTable.HeadDot
	if not HeadDot or not HeadDot.Frame then
		return
	end

	local Cache = HeadDot.Cache
	local HDS = Environment.Visuals.HeadDotSettings
	if not (Environment.Settings.Enabled and HDS.Enabled) or not (PlayerTable.Checks.Alive and PlayerTable.Checks.Team) then
		HideHeadDot(HeadDot)
		return
	end

	local Vector, OnScreen = GeoHead(Head)
	if not OnScreen then
		HideHeadDot(HeadDot)
		return
	end

	local Top = GeoDotTop(Head)
	local Bottom = GeoDotBottom(Head)
	local Radius = mathmax(mathabs(Top.Y - Bottom.Y) / 2, 2)

	local Frame = HeadDot.Frame
	local DotColor = ResolveVisualColor(HDS.Color, IsTarget)
	WriteOffset(Frame, "Position", Cache, "PX", "PY", Vector.X, Vector.Y)
	WriteOffset(Frame, "Size", Cache, "SX", "SY", Radius * 2, Radius * 2)
	WriteProp(Frame, "BackgroundColor3", Cache, "BgColor", DotColor)
	WriteProp(Frame, "BackgroundTransparency", Cache, "BgAlpha", HDS.Filled and ToAlpha(HDS.Transparency) or 1)
	WriteProp(Frame, "Visible", Cache, "Visible", true)

	if HeadDot.Stroke then
		WriteProp(HeadDot.Stroke, "Enabled", Cache, "SEnabled", true)
		WriteProp(HeadDot.Stroke, "Color", Cache, "SColor", DotColor)
		WriteProp(HeadDot.Stroke, "Thickness", Cache, "SThick", mathmax(HDS.Thickness or 1, 1))
		WriteProp(HeadDot.Stroke, "Transparency", Cache, "SAlpha", HDS.Filled and 1 or ToAlpha(HDS.Transparency))
	end
end

local function HideHealthBar(HealthBar)
	local Cache = HealthBar and HealthBar.Cache
	if not Cache then
		return
	end
	local Outline = HealthBar.Outline
	local Main = HealthBar.Main

	if Cache.OVisible ~= false then
		Cache.OVisible = false
		if Outline then
			Outline.Visible = false
		end
	end
	if Cache.MVisible ~= false then
		Cache.MVisible = false
		if Main then
			Main.Visible = false
		end
	end
end

local function UpdateHealthBar(PlayerTable, Humanoid, Head, HRP, IsTarget)
	local HealthBar = PlayerTable.HealthBar
	if not HealthBar.Main or not HealthBar.Outline then
		return
	end

	local Cache = HealthBar.Cache
	local HBS = Environment.Visuals.HealthBarSettings
	if not (Environment.Settings.Enabled and HBS.Enabled) or not (PlayerTable.Checks.Alive and PlayerTable.Checks.Team) then
		HideHealthBar(HealthBar)
		return
	end

	local _, OnScreen = GeoHRP(HRP)
	if not OnScreen then
		HideHealthBar(HealthBar)
		return
	end

	local MinX, MinY, MaxX, MaxY = GetBoxBounds(HRP, Head, 1)
	local Size = mathmax(HBS.Size or 2, 1)
	local Offset = HBS.Offset or 10

	local X, Y, W, H
	if HBS.Type == 1 then -- Top
		X, Y, W, H = MinX, MinY - Offset - Size, MaxX - MinX, Size
	elseif HBS.Type == 2 then -- Bottom
		X, Y, W, H = MinX, MaxY + Offset, MaxX - MinX, Size
	elseif HBS.Type == 3 then -- Left
		X, Y, W, H = MinX - Offset - Size, MinY, Size, MaxY - MinY
	elseif HBS.Type == 4 then -- Right
		X, Y, W, H = MaxX + Offset, MinY, Size, MaxY - MinY
	else
		X, Y, W, H = MinX - Offset - Size, MinY, Size, MaxY - MinY
	end

	if W < 1 then W = 1 end
	if H < 1 then H = 1 end

	local MaxHealth = Humanoid.MaxHealth
	if type(MaxHealth) ~= "number" or MaxHealth <= 0 then
		MaxHealth = 100
	end
	local Fraction = mathclamp(Humanoid.Health / MaxHealth, 0, 1)

	local Main = HealthBar.Main
	local Outline = HealthBar.Outline

	WriteOffset(Outline, "Position", Cache, "OX", "OY", X, Y)
	WriteOffset(Outline, "Size", Cache, "OW", "OH", W, H)
	WriteProp(Outline, "Visible", Cache, "OVisible", true)

	if HealthBar.OutlineStroke then
		WriteProp(HealthBar.OutlineStroke, "Enabled", Cache, "SEnabled", true)
		WriteProp(HealthBar.OutlineStroke, "Color", Cache, "SColor", HBS.OutlineColor)
		WriteProp(HealthBar.OutlineStroke, "Thickness", Cache, "SThick", 3)
		WriteProp(HealthBar.OutlineStroke, "Transparency", Cache, "SAlpha", ToAlpha(HBS.Transparency))
	end

	local Green = mathfloor(Fraction * 255)
	WriteProp(Main, "BackgroundColor3", Cache, "MainColor", ResolveVisualColor(Color3fromRGB(255 - Green, Green, HBS.Blue or 50), IsTarget))
	WriteProp(Main, "BackgroundTransparency", Cache, "MainAlpha", ToAlpha(HBS.Transparency))
	WriteProp(Main, "Visible", Cache, "MVisible", true)

	if HBS.Type == 1 or HBS.Type == 2 then
		WriteOffset(Main, "Size", Cache, "MW", "MH", W * Fraction, H)
		WriteOffset(Main, "Position", Cache, "MX", "MY", X, Y)
	else
		WriteOffset(Main, "Size", Cache, "MW", "MH", W, H * Fraction)
		WriteOffset(Main, "Position", Cache, "MX", "MY", X, Y + H * (1 - Fraction))
	end
end

local function DestroyHighlight(Highlight)
	Highlight.Enabled = false
	Highlight:Destroy()
end

local function InitHighlight(Highlight, Character)
	Highlight.Name = "MaDjugaHook_Cham"
	Highlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
	Highlight.Parent = Character
end

local function SetHighlightParent(Highlight, Character)
	Highlight.Parent = Character
end

local function UpdateChams(PlayerTable, Character, IsTarget)
	local CS = Environment.Visuals.ChamsSettings
	local Chams = PlayerTable.Chams

	if not CS.Enabled then
		if Chams and Chams.Highlight then
			local Highlight = Chams.Highlight
			PlayerTable.Chams = {}
			pcall(DestroyHighlight, Highlight)
		end
		return
	end

	if not Character or not Character.Parent then
		return
	end

	if not Chams then
		Chams = {}
		PlayerTable.Chams = Chams
	end

	local Highlight = Chams.Highlight
	if Highlight and Chams.Parent ~= Character and Highlight.Parent ~= Character and Highlight.Parent == nil then
		-- старый Highlight уничтожен вместе с прежним персонажем
		Chams.Highlight = nil
		Highlight = nil
	end

	if not Highlight then
		local Ok, NewHighlight = pcall(Instance.new, "Highlight")
		if not Ok or not NewHighlight then
			return
		end
		Highlight = NewHighlight
		pcall(InitHighlight, Highlight, Character)
		Chams.Highlight = Highlight
		Chams.Enabled = nil
		Chams.Color = nil
		Chams.FillTr = nil
		Chams.OutlineTr = nil
		Chams.Parent = nil
	end

	if Chams.Parent ~= Character then
		if Highlight.Parent ~= Character then
			pcall(SetHighlightParent, Highlight, Character)
		end
		Chams.Parent = Character
	end

	if Chams.Enabled ~= true then
		Highlight.Enabled = true
		Chams.Enabled = true
	end

	local Color = ResolveVisualColor(CS.Color, IsTarget)
	if Chams.Color ~= Color then
		Highlight.FillColor = Color
		Highlight.OutlineColor = Color
		Chams.Color = Color
	end

	local Filled = CS.Filled and true or false
	local Alpha = ToAlpha(CS.Transparency)
	local FillTransparency = Filled and Alpha or 1
	local OutlineTransparency = Filled and 1 or Alpha

	if Chams.FillTr ~= FillTransparency then
		Highlight.FillTransparency = FillTransparency
		Chams.FillTr = FillTransparency
	end
	if Chams.OutlineTr ~= OutlineTransparency then
		Highlight.OutlineTransparency = OutlineTransparency
		Chams.OutlineTr = OutlineTransparency
	end
end

local function HideAllWidgets(PlayerTable)
	HideESP(PlayerTable.ESP)

	local Tracer = PlayerTable.Tracer
	if Tracer then
		HideLine(Tracer.Frame, Tracer.Cache)
	end

	HideBox(PlayerTable.Box)
	HideHeadDot(PlayerTable.HeadDot)
	HideHealthBar(PlayerTable.HealthBar)
end

local function UpdatePlayer(PlayerTable, Player)
	local Character = Player.Character
	local Humanoid = Character and Character:FindFirstChildOfClass("Humanoid")
	local Head = Character and Character:FindFirstChild("Head")
	local HRP = Character and Character:FindFirstChild("HumanoidRootPart")
	local Settings = Environment.Settings

	if Character and Humanoid then
		if Settings.AliveCheck then
			PlayerTable.Checks.Alive = Humanoid.Health > 0
		else
			PlayerTable.Checks.Alive = true
		end

		if Settings.TeamCheck then
			PlayerTable.Checks.Team = not IsTeammate(Player)
		else
			PlayerTable.Checks.Team = true
		end
	else
		PlayerTable.Checks.Alive = false
		PlayerTable.Checks.Team = false
	end

	-- Тип рига определяем один раз на персонажа, а не каждый кадр
	if Character and PlayerTable.RigCharacter ~= Character then
		PlayerTable.RigCharacter = Character
		PlayerTable.RigType = DetectRig(Character, Humanoid) or "R15"
	end

	if Settings.Enabled and Character and Humanoid and Head and HRP then
		local IsTarget = FrameAimTarget ~= nil and FrameAimTarget == Player
		ResetGeo()
		pcall(UpdateESP, PlayerTable, Player, Character, Humanoid, Head, HRP, IsTarget)
		pcall(UpdateTracer, PlayerTable, Head, HRP, IsTarget)
		pcall(UpdateBox, PlayerTable, Head, HRP, IsTarget)
		pcall(UpdateHeadDot, PlayerTable, Head, IsTarget)
		pcall(UpdateHealthBar, PlayerTable, Humanoid, Head, HRP, IsTarget)
	else
		HideAllWidgets(PlayerTable)
	end

	local IsTarget = FrameAimTarget ~= nil and FrameAimTarget == Player
	pcall(UpdateChams, PlayerTable, Character, IsTarget)
end

--// Snaplines (линия к игроку, на которого наведён аимбот / Silent Aim)

local function EnsureSnapLine(Parent)
	if SnapLine then
		if SnapLine.Parent then
			return SnapLine
		end
		SnapLine = nil
		SnapLineCache = { Visible = false }
	end

	if not Parent then
		return nil
	end

	local Ok, Frame = pcall(NewLineFrame, Parent, "MaDjugaHook_Snapline")
	if Ok and Frame then
		Frame.ZIndex = 2
		SnapLine = Frame
		SnapLineCache = { Visible = false }
		Environment.SnapLine.Frame = Frame
	end

	return SnapLine
end

local function UpdateSnapline()
	local SS = Environment.Visuals.SnaplinesSettings
	local Frame = SnapLine
	local Target = FrameAimTarget

	if not Frame or not Environment.Settings.Enabled or not SS or not SS.Enabled or not Target or not Target.Parent then
		HideLine(Frame, SnapLineCache)
		return
	end

	local Root = getgenv().MaDjugaHook
	local Aimbot = Root and Root.Aimbot
	local Part = Aimbot and Aimbot.LockedPart
	if not Part or not Part.Parent or Aimbot.Locked ~= Target then
		local Character = Target.Character
		Part = Character and (Character:FindFirstChild("Head") or Character:FindFirstChild("HumanoidRootPart"))
	end
	if not Part then
		HideLine(Frame, SnapLineCache)
		return
	end

	local Vector, OnScreen = WorldToViewportPoint(Part.Position)
	if not OnScreen or Vector.Z <= 0 then
		HideLine(Frame, SnapLineCache)
		return
	end

	local Viewport = GeoViewport()
	local FromX, FromY
	if SS.Type == 2 then
		FromX, FromY = Viewport.X / 2, Viewport.Y / 2
	elseif SS.Type == 3 then
		local Mouse = GeoMouse()
		FromX, FromY = Mouse.X, Mouse.Y
	else
		FromX, FromY = Viewport.X / 2, Viewport.Y
	end

	SetLine(Frame, FromX, FromY, Vector.X, Vector.Y, SS.Thickness, SS.Color, SS.Transparency, SnapLineCache)
end

--// Crosshair

local CrosshairCaches = nil
local CrosshairShown = false

local function InitCrosshair(Parent)
	local Parts = Environment.Crosshair.Parts

	local LeftLine = NewLineFrame(Parent, "Crosshair_Left")
	local RightLine = NewLineFrame(Parent, "Crosshair_Right")
	local TopLine = NewLineFrame(Parent, "Crosshair_Top")
	local BottomLine = NewLineFrame(Parent, "Crosshair_Bottom")
	LeftLine.ZIndex = 10
	RightLine.ZIndex = 10
	TopLine.ZIndex = 10
	BottomLine.ZIndex = 10

	local CenterDot, CenterDotStroke = NewCircleFrame(Parent, "Crosshair_CenterDot")
	CenterDot.ZIndex = 11

	Parts.LeftLine = LeftLine
	Parts.RightLine = RightLine
	Parts.TopLine = TopLine
	Parts.BottomLine = BottomLine
	Parts.CenterDot = CenterDot
	Parts.CenterDotStroke = CenterDotStroke

	local DotCache = { Visible = false }
	CrosshairCaches = {
		Left = { Visible = false },
		Right = { Visible = false },
		Top = { Visible = false },
		Bottom = { Visible = false },
		Dot = DotCache
	}
end

local function EnsureCrosshair(Parent)
	local Parts = Environment.Crosshair.Parts
	if Parts.LeftLine then
		return
	end
	if not Parent then
		return
	end

	pcall(InitCrosshair, Parent)
end

local function UpdateCrosshair()
	local Parts = Environment.Crosshair.Parts
	if not Parts.LeftLine then
		return
	end

	local Caches = CrosshairCaches
	if not Caches then
		return
	end

	local S = Environment.Crosshair.Settings
	if not S.Enabled then
		HideLine(Parts.LeftLine, Caches.Left)
		HideLine(Parts.RightLine, Caches.Right)
		HideLine(Parts.TopLine, Caches.Top)
		HideLine(Parts.BottomLine, Caches.Bottom)
		HideLine(Parts.CenterDot, Caches.Dot)
		return
	end

	local Viewport = GetViewportSize()
	local AxisX, AxisY
	if S.Type == 1 then
		local Mouse = UserInputService:GetMouseLocation()
		AxisX, AxisY = Mouse.X, Mouse.Y
	elseif S.Type == 2 then
		AxisX, AxisY = Viewport.X / 2, Viewport.Y / 2
	else
		S.Type = 1
		AxisX, AxisY = Viewport.X / 2, Viewport.Y / 2
	end

	local Rotation = mathrad(S.Rotation or 0)
	local Cos, Sin = mathcos(Rotation), mathsin(Rotation)
	local Gap, Size = S.GapSize or 5, S.Size or 12
	local Inner, Outer = Gap, Size + Gap
	local Thick, Color, Transp = S.Thickness, S.Color, S.Transparency

	SetLine(Parts.LeftLine, AxisX - Cos * Inner, AxisY - Sin * Inner, AxisX - Cos * Outer, AxisY - Sin * Outer, Thick, Color, Transp, Caches.Left)
	SetLine(Parts.RightLine, AxisX + Cos * Inner, AxisY + Sin * Inner, AxisX + Cos * Outer, AxisY + Sin * Outer, Thick, Color, Transp, Caches.Right)
	SetLine(Parts.TopLine, AxisX + Sin * Inner, AxisY - Cos * Inner, AxisX + Sin * Outer, AxisY - Cos * Outer, Thick, Color, Transp, Caches.Top)
	SetLine(Parts.BottomLine, AxisX - Sin * Inner, AxisY + Cos * Inner, AxisX - Sin * Outer, AxisY + Cos * Outer, Thick, Color, Transp, Caches.Bottom)

	local Dot = Caches.Dot
	local CenterDot = Parts.CenterDot
	if S.CenterDot then
		local Radius = mathmax(S.CenterDotSize or 1, 1)
		WriteProp(CenterDot, "Visible", Dot, "Visible", true)
		WriteOffset(CenterDot, "Position", Dot, "PX", "PY", AxisX, AxisY)
		WriteOffset(CenterDot, "Size", Dot, "SX", "SY", Radius * 2, Radius * 2)
		WriteProp(CenterDot, "BackgroundColor3", Dot, "BgColor", S.CenterDotColor)
		WriteProp(CenterDot, "BackgroundTransparency", Dot, "BgAlpha", S.CenterDotFilled and ToAlpha(S.CenterDotTransparency) or 1)

		if Parts.CenterDotStroke then
			WriteProp(Parts.CenterDotStroke, "Enabled", Dot, "SEnabled", true)
			WriteProp(Parts.CenterDotStroke, "Color", Dot, "SColor", S.CenterDotColor)
			WriteProp(Parts.CenterDotStroke, "Thickness", Dot, "SThick", mathmax(S.CenterDotThickness or 1, 1))
			WriteProp(Parts.CenterDotStroke, "Transparency", Dot, "SAlpha", S.CenterDotFilled and 1 or ToAlpha(S.CenterDotTransparency))
		end
	else
		HideLine(CenterDot, Dot)
	end
end

--// Wrap / UnWrap

local function Wrap(Player)
	if not Player or Player == LocalPlayer or GetPlayerTable(Player) then
		return
	end

	local Parent = EnsureGui()
	if not Parent then
		return
	end

	local Character = Player.Character
	local Value = {
		Player = Player,
		Name = Player.Name,
		RigCharacter = Character,
		RigType = DetectRig(Character) or "R15",
		Checks = { Alive = true, Team = true },
		ESP = nil, Tracer = nil, Box = nil, HeadDot = nil,
		HealthBar = { Main = nil, Outline = nil, OutlineStroke = nil },
		Chams = {},
		WidgetsReady = false
	}

	PlayerTablesByPlayer[Player] = Value
	PlayerTablesByName[Value.Name] = Value
	Environment.WrappedPlayers[#Environment.WrappedPlayers + 1] = Value
	EnsurePlayerWidgets(Value, Player, Parent)
	Value.WidgetsReady = Value.ESP ~= nil and Value.Tracer ~= nil and Value.Box ~= nil and Value.HeadDot ~= nil and Value.HealthBar.Main ~= nil
end

local function UnWrap(Player)
	if not Player then
		return
	end

	local Value = GetPlayerTable(Player)
	if not Value then
		return
	end

	DestroyPlayerWidgets(Value)

	if PlayerTablesByPlayer[Value.Player] == Value then
		PlayerTablesByPlayer[Value.Player] = nil
	end
	if Value.Name and PlayerTablesByName[Value.Name] == Value then
		PlayerTablesByName[Value.Name] = nil
	end

	local Wrapped = Environment.WrappedPlayers
	for Index = #Wrapped, 1, -1 do
		if Wrapped[Index] == Value then
			table.remove(Wrapped, Index)
			break
		end
	end
end

--// Render

local function OnRender()
	FrameCamera = GetCamera()
	FrameAimTarget = GetAimTargetPlayer()

	local Parent = EnsureGui()
	if Parent and not Environment.Crosshair.Parts.LeftLine then
		EnsureCrosshair(Parent)
	end
	if Parent then
		EnsureSnapLine(Parent)
	end

	local PlayersList = Players:GetPlayers()
	for Index = 1, #PlayersList do
		local Player = PlayersList[Index]
		if Player ~= LocalPlayer and not GetPlayerTable(Player) then
			pcall(Wrap, Player)
		end
	end

	local Wrapped = Environment.WrappedPlayers
	for Index = 1, #Wrapped do
		local PlayerTable = Wrapped[Index]
		if Parent and not PlayerTable.WidgetsReady then
			EnsurePlayerWidgets(PlayerTable, PlayerTable.Player, Parent)
			PlayerTable.WidgetsReady = PlayerTable.ESP ~= nil and PlayerTable.Tracer ~= nil and PlayerTable.Box ~= nil and PlayerTable.HeadDot ~= nil and PlayerTable.HealthBar.Main ~= nil
		end
		pcall(UpdatePlayer, PlayerTable, PlayerTable.Player)
	end

	local CrosshairEnabled = Environment.Crosshair.Settings.Enabled
	if CrosshairEnabled or CrosshairShown then
		pcall(UpdateCrosshair)
		CrosshairShown = CrosshairEnabled
	end

	pcall(UpdateSnapline)
end

local function Load()
	ServiceConnections = {}

	local Parent = EnsureGui()
	if Parent then
		EnsureCrosshair(Parent)
	end

	ServiceConnections.PlayerAddedConnection = Players.PlayerAdded:Connect(function(Player)
		pcall(Wrap, Player)
	end)
	ServiceConnections.PlayerRemovingConnection = Players.PlayerRemoving:Connect(function(Player)
		pcall(UnWrap, Player)
	end)
	ServiceConnections.RenderConnection = RunService.RenderStepped:Connect(OnRender)

	-- Сразу оборачиваем тех, кто уже в игре
	for _, Player in next, Players:GetPlayers() do
		if Player ~= LocalPlayer then
			pcall(Wrap, Player)
		end
	end
end

local function Teardown()
	for _, v in next, ServiceConnections do
		pcall(function()
			v:Disconnect()
		end)
	end
	ServiceConnections = {}

	for _, Value in next, Environment.WrappedPlayers do
		pcall(DestroyPlayerWidgets, Value)
	end
	Environment.WrappedPlayers = {}

	PlayerTablesByPlayer = {}
	PlayerTablesByName = {}

	for _, v in next, Environment.Crosshair.Parts do
		DestroyWidget(v)
	end
	Environment.Crosshair.Parts = {}
	CrosshairCaches = nil
	CrosshairShown = false
	FrameCamera = nil
	FrameAimTarget = nil

	if SnapLine then
		DestroyWidget(SnapLine)
		SnapLine = nil
	end
	SnapLineCache = { Visible = false }
	Environment.SnapLine.Frame = nil

	if Gui then
		pcall(function()
			Gui:Destroy()
		end)
		Gui = nil
	end
end

--// Functions

Environment.Functions = {}

function Environment.Functions:Exit()
	Teardown()

	local Root = getgenv().MaDjugaHook
	if Root and Root.WallHack == Environment then
		Root.WallHack = nil
	end
end

function Environment.Functions:Restart()
	Teardown()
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
			EntireBody = false
		},

		ESPSettings = {
			Enabled = true,
			TextColor = Color3fromRGB(255, 255, 255),
			TextSize = 14,
			Outline = true,
			OutlineColor = Color3fromRGB(0, 0, 0),
			TextTransparency = 0.7,
			TextFont = "UI", -- UI, System, Plex, Monospace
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
			Type = 1, -- 1 - 3D; 2 - 2D
			Color = Color3fromRGB(255, 255, 255),
			Transparency = 0.7,
			Thickness = 1,
			Filled = false,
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
		},

		AimTargetSettings = {
			Enabled = true,
			Color = Color3fromRGB(255, 80, 80)
		},

		SnaplinesSettings = {
			Enabled = true,
			Type = 1, -- 1 - Bottom; 2 - Center; 3 - Mouse
			Transparency = 0.7,
			Thickness = 1,
			Color = Color3fromRGB(255, 255, 255)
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
		Rotation = 0,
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
