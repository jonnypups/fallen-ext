-- Online loader for MaDjugaHook (not the Fallen Survival companion loader).
-- Does not require readfile or files in the executor workspace.
assert(type(getgenv) == "function", "MaDjugaHook: getgenv is unavailable")
assert(type(loadstring) == "function", "MaDjugaHook: loadstring is unavailable")

local Env = getgenv()
local Previous = Env.MaDjugaHookLaunch
if Previous and Previous.Running then
	warn("[MaDjugaHook] Still loading: " .. tostring(Previous.Stage))
	return
end
if Previous and Previous.Gui then
	pcall(function() Previous.Gui:Destroy() end)
end

local State = { Running = true, Stage = "Starting" }
Env.MaDjugaHookLaunch = State
local Label
pcall(function()
	local Gui = Instance.new("ScreenGui")
	State.Gui = Gui
	Gui.Name = "MaDjugaHook_LaunchStatus"
	Gui.ResetOnSpawn = false
	Gui.DisplayOrder = 1000000
	local Text = Instance.new("TextLabel")
	Label = Text
	Text.Size = UDim2.fromOffset(520, 90)
	Text.Position = UDim2.fromOffset(16, 48)
	Text.BackgroundColor3 = Color3.fromRGB(25, 16, 24)
	Text.TextColor3 = Color3.fromRGB(255, 220, 235)
	Text.TextSize = 16
	Text.TextWrapped = true
	Text.Parent = Gui
	local Candidates = {
		function() return type(gethui) == "function" and gethui() end,
		function() return game:GetService("CoreGui") end,
		function()
			local Player = game:GetService("Players").LocalPlayer
			return Player and Player:FindFirstChild("PlayerGui")
		end,
	}
	for _, GetParent in ipairs(Candidates) do
		local Ok = pcall(function()
			local Parent = GetParent()
			if not Parent then error("no GUI parent") end
			Gui.Parent = Parent
		end)
		if Ok then break end
	end
end)

local function Report(Text)
	State.Stage = Text
	print("[MaDjugaHook] " .. Text)
	if Label then pcall(function() Label.Text = "MaDjugaHook\n" .. Text end) end
	pcall(function()
		game:GetService("StarterGui"):SetCore("SendNotification", {
			Title = "MaDjugaHook", Text = Text, Duration = 5,
		})
	end)
end
State.Report = Report
Report("Downloading script")

-- A yielding HTTP/asset operation otherwise looks like a silent non-launch.
task.delay(20, function()
	if State.Running and Env.MaDjugaHookLaunch == State then
		Report("Still waiting: " .. State.Stage)
	end
end)

local Ok, RunError = pcall(function()
	local URLs = {
		"https://raw.githubusercontent.com/jonnypups/fallen-ext/main/MaDjugaHook.lua",
		"https://cdn.jsdelivr.net/gh/jonnypups/fallen-ext@main/MaDjugaHook.lua",
	}
	local Errors = {}
	for _, URL in ipairs(URLs) do
		local Downloaded, Source = pcall(function() return game:HttpGet(URL, true) end)
		if Downloaded and type(Source) == "string" and #Source > 1000 then
			Report("Compiling script")
			local Chunk, CompileError = loadstring(Source, "=MaDjugaHook.lua")
			if Chunk then
				Report("Starting script")
				Chunk()
				assert(Env.MaDjugaHook and Env.MaDjugaHook.Loaded,
					"script returned before menu initialization completed")
				return
			end
			Errors[#Errors + 1] = URL .. ": compile: " .. tostring(CompileError)
		else
			Errors[#Errors + 1] = URL .. ": " .. (Downloaded and "invalid response" or tostring(Source))
		end
	end
	error(table.concat(Errors, " | "), 0)
end)

State.Running = false
if not Ok then
	State.Error = tostring(RunError)
	Report("ERROR: " .. State.Error)
	warn("[MaDjugaHook] " .. State.Error)
	return
end
Report("Loaded. Menu opened; Insert / Right Shift / MENU button.")
task.delay(8, function()
	if State.Gui then pcall(function() State.Gui:Destroy() end) end
end)
