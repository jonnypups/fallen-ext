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
