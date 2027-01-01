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
    if Root.BloxFruits then
        Data.BloxFruits = { Settings = Root.BloxFruits.Functions:GetSavedSettings() }
    end
	return Data
end

local function ApplySnapshot(Data)
	local Root = getgenv().MaDjugaHook
	if type(Root) ~= "table" or type(Data) ~= "table" then
		return false
	end

	if not Root.BloxFruits and type(Data.Aimbot) == "table" and type(Root.Aimbot) == "table" then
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

    if Root.BloxFruits and type(Data.BloxFruits) == "table" then
        Root.BloxFruits.Functions:ApplySettings(Data.BloxFruits.Settings)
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
