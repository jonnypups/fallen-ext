-- Lua/Luau: session-only controller. No guessed Blade Ball objects or remotes.
local Root = getgenv().MaDjugaHook
assert(type(Root) == "table", "MaDjugaHook is not initialized")
local Controller = { Settings = { Enabled = false, LeadTime = 0.15, Radius = 8, Cooldown = 0.25 } }
Root.BladeBall = Controller
local Functions = {}
Controller.Functions = Functions
local adapter, connection, busy, exited
local status = "Не подключено: нужны данные Blade Ball"
local lastBall, lastAttack, lastCharacter
local nextAllowed = 0
local generation = 0

local function finite(value)
    return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function stop(message)
    generation = generation + 1
    local wasEnabled = Controller.Settings.Enabled
    Controller.Settings.Enabled = false
    if connection then connection:Disconnect() connection = nil end
    if adapter and type(adapter.Release) == "function" then pcall(adapter.Release) end
    status = message or "Выключено"
    if wasEnabled and type(Controller.OnDisabled) == "function" then pcall(Controller.OnDisabled, status) end
end

-- Pure decision: relative position/velocity, timestamp in the supplied clock domain.
function Functions:ShouldParry(sample, now)
    if type(sample) ~= "table" or not finite(now) then return false end
    if sample.Alive ~= true or sample.TargetIsLocal ~= true or sample.Ready ~= true then return false end
    if sample.Ball == nil or sample.Attack == nil or sample.Character == nil then return false end
    local settings = Controller.Settings
    if not finite(settings.LeadTime) or settings.LeadTime < 0.02 or settings.LeadTime > 0.5
        or not finite(settings.Radius) or settings.Radius < 1 or settings.Radius > 30
        or not finite(settings.Cooldown) or settings.Cooldown < 0.05 or settings.Cooldown > 2 then return false end
    for _, key in ipairs({ "X", "Y", "Z", "VX", "VY", "VZ", "Timestamp" }) do
        if not finite(sample[key]) then return false end
    end
    local age = now - sample.Timestamp
    if age < 0 or age > 0.1 then return false end
    if math.abs(sample.X) > 100000 or math.abs(sample.Y) > 100000 or math.abs(sample.Z) > 100000
        or math.abs(sample.VX) > 100000 or math.abs(sample.VY) > 100000 or math.abs(sample.VZ) > 100000 then return false end
    local speedSquared = sample.VX^2 + sample.VY^2 + sample.VZ^2
    if speedSquared < 0.0001 then return false end
    local dot = sample.X * sample.VX + sample.Y * sample.VY + sample.Z * sample.VZ
    if dot >= 0 then return false end
    local distanceSquared = sample.X^2 + sample.Y^2 + sample.Z^2
    local radiusSquared = settings.Radius^2
    local discriminant = dot^2 - speedSquared * (distanceSquared - radiusSquared)
    if discriminant < 0 then return false end
    local entry = math.max(0, (-dot - math.sqrt(discriminant)) / speedSquared)
    return entry <= settings.LeadTime
end

local function step()
    if busy or exited or not Controller.Settings.Enabled then return end
    busy = true
    local current, epoch = adapter, generation
    local now = os.clock()
    local ok, sample = pcall(current.Read, now)
    if epoch ~= generation or exited or not Controller.Settings.Enabled then busy = false return end
    if not ok then busy = false stop("Ошибка чтения данных: функция отключена") return end
    if Functions:ShouldParry(sample, now) and now >= nextAllowed
        and not (lastBall == sample.Ball and lastAttack == sample.Attack and lastCharacter == sample.Character) then
        -- Consume before dispatch: yielding callbacks cannot issue duplicate requests.
        lastBall, lastAttack, lastCharacter = sample.Ball, sample.Attack, sample.Character
        nextAllowed = now + Controller.Settings.Cooldown
        local sent, accepted = pcall(current.Parry, sample)
        if epoch == generation and (not sent or accepted ~= true) then
            local reason
            if type(current.GetStatus) == "function" then
                local readOk, value = pcall(current.GetStatus)
                if readOk and type(value) == "string" then reason = value end
            end
            stop(reason or "Парирование не подтверждено: функция отключена")
        end
    end
    busy = false
end

function Functions:BindAdapter(value)
    if exited then return false end
    stop()
    adapter = nil
    lastBall, lastAttack, lastCharacter = nil, nil, nil
    nextAllowed = 0
    if type(value) ~= "table" or type(value.Read) ~= "function" or type(value.Parry) ~= "function"
        or type(value.SupportsGame) ~= "function" then
        status = "Не подключено: нужны данные Blade Ball"
        return false
    end
    local ok, supported = pcall(value.SupportsGame)
    if not ok or supported ~= true then status = "Адаптер не поддерживает эту игру" return false end
    adapter = { Read = value.Read, Parry = value.Parry, SupportsGame = value.SupportsGame,
        Release = value.Release, GetStatus = value.GetStatus }
    status = "Выключено: адаптер подключён"
    return true
end

function Functions:SetEnabled(enabled)
    if enabled ~= true then stop() return true end
    if exited or not adapter then return false, status end
    if Controller.Settings.Enabled then return true end
    local ok, supported = pcall(adapter.SupportsGame)
    if not ok or supported ~= true then stop("Адаптер не поддерживает эту игру") return false, status end
    Controller.Settings.Enabled = true
    local connected, result = pcall(function() return game:GetService("RunService").Heartbeat:Connect(step) end)
    if not connected then stop("Не удалось подключить обработчик") return false, status end
    connection = result
    status = "Включено"
    return true
end

function Functions:GetStatus()
    if Controller.Settings.Enabled and adapter and type(adapter.GetStatus) == "function" then
        local ok, value = pcall(adapter.GetStatus)
        if ok and type(value) == "string" then return "Включено: " .. value end
    end
    return status
end
function Functions:ResetSettings()
    stop()
    Controller.Settings.LeadTime = 0.15
    Controller.Settings.Radius = 8
    Controller.Settings.Cooldown = 0.25
end
function Functions:Exit()
    stop()
    exited = true
    adapter = nil
end
