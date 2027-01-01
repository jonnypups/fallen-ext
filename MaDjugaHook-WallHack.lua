--[[

	MaDjugaHook - Wall Hack

	Визуалы рисуются через ScreenGui (Frame / TextLabel / UIStroke / UICorner / Highlight),
	а не через Drawing API экзекутора. Так ESP, трейсеры, боксы, точки на голове,
	полоски здоровья, прицел и Chams работают в любом экзекуторе — даже если
	Drawing у него не рендерится или отсутствует.

	Шкала прозрачности как в старом UI: 1 = полностью видно, 0 = невидимо.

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

local function ResolveFont(FontName)
	local Key = FONT_NAMES[FontName] or FontName
	if type(Key) ~= "string" then
		Key = "GothamMedium"
	end
	if Enum and Enum.Font then
		local Ok, Font = pcall(function()
			return Enum.Font[Key]
		end)
		if Ok and Font then
			return Font
		end
	end
	return nil
end

local function GetCamera()
	local CurrentCamera = workspace.CurrentCamera
	if CurrentCamera then
		Camera = CurrentCamera
	end
	return Camera
end

local function GetViewportSize()
	local Cam = GetCamera()
	if Cam and Cam.ViewportSize then
		return Cam.ViewportSize
	end
	return Vector2new(1920, 1080)
end

local WorldToViewportPoint = function(...)
	local Cam = GetCamera()
	if not Cam then
		return Vector3new(0, 0, -1), false
	end
	return Cam:WorldToViewportPoint(...)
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

local function EnsureGui()
	if Gui then
		pcall(function()
			if not Gui.Parent then
				local Parent = GetGuiParent()
				if Parent then
					Gui.Parent = Parent
				end
			end
		end)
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

local function SetLine(Frame, FromX, FromY, ToX, ToY, Thickness, Color, Transparency)
	if not Frame then
		return
	end

	local DX, DY = ToX - FromX, ToY - FromY
	local Length = mathsqrt(DX * DX + DY * DY)
	if Length < 0.5 then
		Frame.Visible = false
		return
	end

	Frame.Size = UDim2fromOffset(Length, mathmax(Thickness or 1, 1))
	Frame.Position = UDim2fromOffset((FromX + ToX) / 2, (FromY + ToY) / 2)
	Frame.Rotation = mathdeg(mathatan2(DY, DX))
	Frame.BackgroundColor3 = Color
	Frame.BackgroundTransparency = ToAlpha(Transparency)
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

local function GetPlayerTable(Player)
	for _, v in next, Environment.WrappedPlayers do
		if v.Player == Player or v.Name == Player.Name then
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
		return { Label = Label, Stroke = Stroke, Visible = false, Text = "" }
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
		PlayerTable.Tracer = { Frame = Frame }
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
		return { Frame = Frame, Stroke = Stroke }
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
		PlayerTable.HeadDot = { Frame = Frame, Stroke = Stroke }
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

		return { Outline = Outline, OutlineStroke = OutlineStroke, Main = Main }
	end)

	if Ok and Result then
		PlayerTable.HealthBar.Outline = Result.Outline
		PlayerTable.HealthBar.OutlineStroke = Result.OutlineStroke
		PlayerTable.HealthBar.Main = Result.Main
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

--// Bounds

local function GetBoxBounds(HRP, Head, Increase)
	local CF = HRP.CFrame
	local Size = HRP.Size * (Increase or 1)
	if Size.X < 0.1 then
		Size = Vector3new(2, 2, 1)
	end

	local P1 = WorldToViewportPoint((CF * CFramenew(Size.X, Size.Y, 0)).Position)
	local P2 = WorldToViewportPoint((CF * CFramenew(-Size.X, Size.Y, 0)).Position)
	local P3 = WorldToViewportPoint((CF * CFramenew(Size.X, -Size.Y, 0)).Position)
	local P4 = WorldToViewportPoint((CF * CFramenew(-Size.X, -Size.Y, 0)).Position)
	local HeadTop = WorldToViewportPoint(Head.Position + Vector3new(0, 0.5, 0))
	local Feet = WorldToViewportPoint(HRP.Position - Vector3new(0, 3, 0))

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

	return MinX, MinY, MaxX, MaxY
end

--// Visual updates

local function UpdateESP(PlayerTable, Player, Character, Humanoid, Head, HRP)
	local ESP = PlayerTable.ESP
	if not ESP or not ESP.Label then
		return
	end

	local ESPSettings = Environment.Visuals.ESPSettings
	if not (Environment.Settings.Enabled and ESPSettings.Enabled) then
		ESP.Label.Visible = false
		ESP.Visible = false
		return
	end

	local Vector, OnScreen = WorldToViewportPoint(Head.Position)
	if not OnScreen or not (PlayerTable.Checks.Alive and PlayerTable.Checks.Team) then
		ESP.Label.Visible = false
		ESP.Visible = false
		return
	end

	local LocalCharacter = LocalPlayer.Character
	local LocalRoot = LocalCharacter and LocalCharacter:FindFirstChild("HumanoidRootPart")
	local Distance = 0
	if LocalRoot then
		Distance = mathfloor((HRP.Position - LocalRoot.Position).Magnitude)
	end

	local DisplayName = Player.DisplayName or Player.Name
	local Tool = Character:FindFirstChildOfClass("Tool")
	local Parts = {
		Health = "(" .. tostring(mathfloor(Humanoid.Health)) .. ")",
		Distance = "[" .. tostring(Distance) .. "]",
		Name = DisplayName == Player.Name and Player.Name or (DisplayName .. " {" .. Player.Name .. "}")
	}

	local Content = ""
	if ESPSettings.DisplayName then
		Content = Parts.Name .. Content
	end
	if ESPSettings.DisplayHealth then
		Content = Parts.Health .. (ESPSettings.DisplayName and " " or "") .. Content
	end
	if ESPSettings.DisplayDistance then
		Content = Content .. " " .. Parts.Distance
	end

	local Text = (Tool and "[" .. Tool.Name .. "]\n" or "") .. Content
	local Label = ESP.Label

	Label.Text = Text
	Label.TextColor3 = ESPSettings.TextColor
	Label.TextSize = ESPSettings.TextSize or 14
	Label.TextTransparency = ToAlpha(ESPSettings.TextTransparency)
	Label.Font = ResolveFont(ESPSettings.TextFont) or Label.Font
	Label.Position = UDim2fromOffset(Vector.X, Vector.Y - (ESPSettings.Offset or 0) - (Tool and 10 or 0))
	Label.Visible = true

	if ESP.Stroke then
		ESP.Stroke.Enabled = ESPSettings.Outline and true or false
		ESP.Stroke.Color = ESPSettings.OutlineColor
		ESP.Stroke.Thickness = 1
		ESP.Stroke.Transparency = ToAlpha(ESPSettings.TextTransparency)
	end

	ESP.Visible = true
	ESP.Text = Text
end

local function UpdateTracer(PlayerTable, Head, HRP)
	local Tracer = PlayerTable.Tracer
	if not Tracer or not Tracer.Frame then
		return
	end

	local TS = Environment.Visuals.TracersSettings
	if not (Environment.Settings.Enabled and TS.Enabled) or not (PlayerTable.Checks.Alive and PlayerTable.Checks.Team) then
		Tracer.Frame.Visible = false
		return
	end

	local _3DVector, OnScreen = WorldToViewportPoint((HRP.CFrame * CFramenew(0, -HRP.Size.Y - 0.5, 0)).Position)
	if not OnScreen then
		Tracer.Frame.Visible = false
		return
	end

	local _2DVector = WorldToViewportPoint(HRP.Position)
	local HeadOffset = WorldToViewportPoint(Head.Position + Vector3new(0, 0.5, 0))
	local LegsOffset = WorldToViewportPoint(HRP.Position - Vector3new(0, 1.5, 0))

	local ToX, ToY
	if Environment.Visuals.BoxSettings.Type == 1 then
		ToX, ToY = _3DVector.X, _3DVector.Y
	else
		ToX = _2DVector.X
		ToY = _2DVector.Y - (HeadOffset.Y - LegsOffset.Y) * 0.75
	end

	local Viewport = GetViewportSize()
	local FromX, FromY
	if TS.Type == 1 then
		FromX, FromY = Viewport.X / 2, Viewport.Y
	elseif TS.Type == 2 then
		FromX, FromY = Viewport.X / 2, Viewport.Y / 2
	elseif TS.Type == 3 then
		local Mouse = UserInputService:GetMouseLocation()
		FromX, FromY = Mouse.X, Mouse.Y
	else
		FromX, FromY = Viewport.X / 2, Viewport.Y
	end

	SetLine(Tracer.Frame, FromX, FromY, ToX, ToY, TS.Thickness, TS.Color, TS.Transparency)
end

local function UpdateBox(PlayerTable, Head, HRP)
	local Box = PlayerTable.Box
	if not Box or not Box.Frame then
		return
	end

	local BS = Environment.Visuals.BoxSettings
	if not (Environment.Settings.Enabled and BS.Enabled) or not (PlayerTable.Checks.Alive and PlayerTable.Checks.Team) then
		Box.Frame.Visible = false
		return
	end

	local _, OnScreen = WorldToViewportPoint(HRP.Position)
	if not OnScreen then
		Box.Frame.Visible = false
		return
	end

	local MinX, MinY, MaxX, MaxY = GetBoxBounds(HRP, Head, BS.Increase)
	local Frame = Box.Frame

	Frame.Position = UDim2fromOffset(MinX, MinY)
	Frame.Size = UDim2fromOffset(MaxX - MinX, MaxY - MinY)
	Frame.BackgroundColor3 = BS.Color
	Frame.BackgroundTransparency = BS.Filled and ToAlpha(BS.Transparency) or 1
	Frame.Visible = true

	if Box.Stroke then
		Box.Stroke.Enabled = not BS.Filled
		Box.Stroke.Color = BS.Color
		Box.Stroke.Thickness = mathmax(BS.Thickness or 1, 1)
		Box.Stroke.Transparency = ToAlpha(BS.Transparency)
	end
end

local function UpdateHeadDot(PlayerTable, Head)
	local HeadDot = PlayerTable.HeadDot
	if not HeadDot or not HeadDot.Frame then
		return
	end

	local HDS = Environment.Visuals.HeadDotSettings
	if not (Environment.Settings.Enabled and HDS.Enabled) or not (PlayerTable.Checks.Alive and PlayerTable.Checks.Team) then
		HeadDot.Frame.Visible = false
		return
	end

	local Vector, OnScreen = WorldToViewportPoint(Head.Position)
	if not OnScreen then
		HeadDot.Frame.Visible = false
		return
	end

	local Top = WorldToViewportPoint((Head.CFrame * CFramenew(0, Head.Size.Y / 2, 0)).Position)
	local Bottom = WorldToViewportPoint((Head.CFrame * CFramenew(0, -Head.Size.Y / 2, 0)).Position)
	local Radius = mathmax(mathabs(Top.Y - Bottom.Y) / 2, 2)

	local Frame = HeadDot.Frame
	Frame.Position = UDim2fromOffset(Vector.X, Vector.Y)
	Frame.Size = UDim2fromOffset(Radius * 2, Radius * 2)
	Frame.BackgroundColor3 = HDS.Color
	Frame.BackgroundTransparency = HDS.Filled and ToAlpha(HDS.Transparency) or 1
	Frame.Visible = true

	if HeadDot.Stroke then
		HeadDot.Stroke.Enabled = true
		HeadDot.Stroke.Color = HDS.Color
		HeadDot.Stroke.Thickness = mathmax(HDS.Thickness or 1, 1)
		HeadDot.Stroke.Transparency = HDS.Filled and 1 or ToAlpha(HDS.Transparency)
	end
end

local function UpdateHealthBar(PlayerTable, Humanoid, Head, HRP)
	local HealthBar = PlayerTable.HealthBar
	if not HealthBar.Main or not HealthBar.Outline then
		return
	end

	local HBS = Environment.Visuals.HealthBarSettings
	if not (Environment.Settings.Enabled and HBS.Enabled) or not (PlayerTable.Checks.Alive and PlayerTable.Checks.Team) then
		HealthBar.Main.Visible = false
		HealthBar.Outline.Visible = false
		return
	end

	local _, OnScreen = WorldToViewportPoint(HRP.Position)
	if not OnScreen then
		HealthBar.Main.Visible = false
		HealthBar.Outline.Visible = false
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

	Outline.Position = UDim2fromOffset(X, Y)
	Outline.Size = UDim2fromOffset(W, H)
	Outline.BackgroundTransparency = 1
	Outline.ZIndex = 1
	Outline.Visible = true

	if HealthBar.OutlineStroke then
		HealthBar.OutlineStroke.Enabled = true
		HealthBar.OutlineStroke.Color = HBS.OutlineColor
		HealthBar.OutlineStroke.Thickness = 3
		HealthBar.OutlineStroke.Transparency = ToAlpha(HBS.Transparency)
	end

	Main.ZIndex = 2
	Main.BackgroundColor3 = Color3fromRGB(255 - mathfloor(Fraction * 255), mathfloor(Fraction * 255), HBS.Blue or 50)
	Main.BackgroundTransparency = ToAlpha(HBS.Transparency)
	Main.Visible = true

	if HBS.Type == 1 or HBS.Type == 2 then
		Main.Size = UDim2fromOffset(W * Fraction, H)
		Main.Position = UDim2fromOffset(X, Y)
	else
		Main.Size = UDim2fromOffset(W, H * Fraction)
		Main.Position = UDim2fromOffset(X, Y + H * (1 - Fraction))
	end
end

local function UpdateChams(PlayerTable, Character)
	local CS = Environment.Visuals.ChamsSettings

	if not CS.Enabled then
		if PlayerTable.Chams and PlayerTable.Chams.Highlight then
			local Highlight = PlayerTable.Chams.Highlight
			pcall(function()
				Highlight.Enabled = false
				Highlight:Destroy()
			end)
		end
		PlayerTable.Chams = {}
		return
	end

	if not Character or not Character.Parent then
		return
	end

	local Highlight = PlayerTable.Chams and PlayerTable.Chams.Highlight
	if not Highlight then
		local Ok, NewHighlight = pcall(Instance.new, "Highlight")
		if not Ok or not NewHighlight then
			return
		end
		Highlight = NewHighlight
		pcall(function()
			Highlight.Name = "MaDjugaHook_Cham"
			Highlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
			Highlight.Parent = Character
		end)
		PlayerTable.Chams = { Highlight = Highlight }
	end

	pcall(function()
		if Highlight.Parent ~= Character then
			Highlight.Parent = Character
		end
		Highlight.Enabled = true
		Highlight.FillColor = CS.Color
		Highlight.OutlineColor = CS.Color
		if CS.Filled then
			Highlight.FillTransparency = ToAlpha(CS.Transparency)
			Highlight.OutlineTransparency = 1
		else
			Highlight.FillTransparency = 1
			Highlight.OutlineTransparency = ToAlpha(CS.Transparency)
		end
	end)
end

local function UpdatePlayer(PlayerTable, Player)
	local Character = Player.Character
	local Humanoid = Character and Character:FindFirstChildOfClass("Humanoid")
	local Head = Character and Character:FindFirstChild("Head")
	local HRP = Character and Character:FindFirstChild("HumanoidRootPart")

	if Character and Humanoid then
		if Environment.Settings.AliveCheck then
			PlayerTable.Checks.Alive = Humanoid.Health > 0
		else
			PlayerTable.Checks.Alive = true
		end

		if Environment.Settings.TeamCheck then
			PlayerTable.Checks.Team = not IsTeammate(Player)
		else
			PlayerTable.Checks.Team = true
		end
	else
		PlayerTable.Checks.Alive = false
		PlayerTable.Checks.Team = false
	end

	if Character then
		local Rig = DetectRig(Character)
		if Rig then
			PlayerTable.RigType = Rig
		elseif not PlayerTable.RigType then
			PlayerTable.RigType = "R15"
		end
	end

	if Character and Humanoid and Head and HRP then
		pcall(UpdateESP, PlayerTable, Player, Character, Humanoid, Head, HRP)
		pcall(UpdateTracer, PlayerTable, Head, HRP)
		pcall(UpdateBox, PlayerTable, Head, HRP)
		pcall(UpdateHeadDot, PlayerTable, Head)
		pcall(UpdateHealthBar, PlayerTable, Humanoid, Head, HRP)
	else
		if PlayerTable.ESP and PlayerTable.ESP.Label then
			PlayerTable.ESP.Label.Visible = false
			PlayerTable.ESP.Visible = false
		end
		if PlayerTable.Tracer and PlayerTable.Tracer.Frame then
			PlayerTable.Tracer.Frame.Visible = false
		end
		if PlayerTable.Box and PlayerTable.Box.Frame then
			PlayerTable.Box.Frame.Visible = false
		end
		if PlayerTable.HeadDot and PlayerTable.HeadDot.Frame then
			PlayerTable.HeadDot.Frame.Visible = false
		end
		if PlayerTable.HealthBar.Main then
			PlayerTable.HealthBar.Main.Visible = false
		end
		if PlayerTable.HealthBar.Outline then
			PlayerTable.HealthBar.Outline.Visible = false
		end
	end

	pcall(UpdateChams, PlayerTable, Character)
end

--// Crosshair

local function EnsureCrosshair(Parent)
	local Parts = Environment.Crosshair.Parts
	if Parts.LeftLine then
		return
	end
	if not Parent then
		return
	end

	pcall(function()
		local LeftLine = NewLineFrame(Parent, "Crosshair_Left")
		local RightLine = NewLineFrame(Parent, "Crosshair_Right")
		local TopLine = NewLineFrame(Parent, "Crosshair_Top")
		local BottomLine = NewLineFrame(Parent, "Crosshair_Bottom")
		for _, Line in ipairs({ LeftLine, RightLine, TopLine, BottomLine }) do
			Line.ZIndex = 10
		end
		local CenterDot, CenterDotStroke = NewCircleFrame(Parent, "Crosshair_CenterDot")
		CenterDot.ZIndex = 11
		Parts.LeftLine = LeftLine
		Parts.RightLine = RightLine
		Parts.TopLine = TopLine
		Parts.BottomLine = BottomLine
		Parts.CenterDot = CenterDot
		Parts.CenterDotStroke = CenterDotStroke
	end)
end

local function UpdateCrosshair()
	local Parts = Environment.Crosshair.Parts
	if not Parts.LeftLine then
		return
	end

	local S = Environment.Crosshair.Settings
	if not S.Enabled then
		Parts.LeftLine.Visible = false
		Parts.RightLine.Visible = false
		Parts.TopLine.Visible = false
		Parts.BottomLine.Visible = false
		Parts.CenterDot.Visible = false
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

	local function Line(Frame, DirX, DirY)
		SetLine(
			Frame,
			AxisX + DirX * Gap, AxisY + DirY * Gap,
			AxisX + DirX * (Size + Gap), AxisY + DirY * (Size + Gap),
			S.Thickness, S.Color, S.Transparency
		)
	end

	Line(Parts.LeftLine, -Cos, -Sin)
	Line(Parts.RightLine, Cos, Sin)
	Line(Parts.TopLine, Sin, -Cos)
	Line(Parts.BottomLine, -Sin, Cos)

	if S.CenterDot then
		local Radius = mathmax(S.CenterDotSize or 1, 1)
		Parts.CenterDot.Visible = true
		Parts.CenterDot.Position = UDim2fromOffset(AxisX, AxisY)
		Parts.CenterDot.Size = UDim2fromOffset(Radius * 2, Radius * 2)
		Parts.CenterDot.BackgroundColor3 = S.CenterDotColor
		Parts.CenterDot.BackgroundTransparency = S.CenterDotFilled and ToAlpha(S.CenterDotTransparency) or 1

		if Parts.CenterDotStroke then
			Parts.CenterDotStroke.Enabled = true
			Parts.CenterDotStroke.Color = S.CenterDotColor
			Parts.CenterDotStroke.Thickness = mathmax(S.CenterDotThickness or 1, 1)
			Parts.CenterDotStroke.Transparency = S.CenterDotFilled and 1 or ToAlpha(S.CenterDotTransparency)
		end
	else
		Parts.CenterDot.Visible = false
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

	local Value = {
		Player = Player,
		Name = Player.Name,
		RigType = DetectRig(Player.Character) or "R15",
		Checks = { Alive = true, Team = true },
		ESP = nil, Tracer = nil, Box = nil, HeadDot = nil,
		HealthBar = { Main = nil, Outline = nil, OutlineStroke = nil },
		Chams = {}
	}

	Environment.WrappedPlayers[#Environment.WrappedPlayers + 1] = Value
	EnsurePlayerWidgets(Value, Player, Parent)
end

local function UnWrap(Player)
	if not Player then
		return
	end

	for i, Value in next, Environment.WrappedPlayers do
		if Value.Player == Player or Value.Name == Player.Name then
			DestroyPlayerWidgets(Value)
			table.remove(Environment.WrappedPlayers, i)
			break
		end
	end
end

--// Render

local function OnRender()
	local Parent = EnsureGui()
	if Parent then
		EnsureCrosshair(Parent)
	end

	for _, Player in next, Players:GetPlayers() do
		if Player ~= LocalPlayer and not GetPlayerTable(Player) then
			pcall(Wrap, Player)
		end
	end

	for _, PlayerTable in next, Environment.WrappedPlayers do
		pcall(function()
			if Parent and (not PlayerTable.ESP or not PlayerTable.Tracer or not PlayerTable.Box or not PlayerTable.HeadDot or not PlayerTable.HealthBar.Main) then
				EnsurePlayerWidgets(PlayerTable, PlayerTable.Player, Parent)
			end
			UpdatePlayer(PlayerTable, PlayerTable.Player)
		end)
	end

	pcall(UpdateCrosshair)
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

	for _, v in next, Environment.Crosshair.Parts do
		DestroyWidget(v)
	end
	Environment.Crosshair.Parts = {}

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
