-- Blox Fruits: replicated dropped tools, physical collection, normal-hit target expansion.
local Root = getgenv().MaDjugaHook
if not Root or Root.BloxFruits or game.GameId ~= 994732206 then return end
local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local RunService = game:GetService("RunService")
local Storage = game:GetService("ReplicatedStorage")
local Input = game:GetService("UserInputService")
local Player = Players.LocalPlayer
local function defaults()
    return { SearchEnabled = false, CollectEnabled = false, FlightSpeed = 60,
        AuraEnabled = false, AuraRadius = 20, AffectNPCs = true, AffectPlayers = true }
end
local State = { Settings = defaults(), Functions = {} }
Root.BloxFruits = State
local Functions = State.Functions
local entries, connections, labels, retryAt = {}, {}, {}, {}
local heartbeat, guiRoot, pending, scanCursor
local flightRoot, attachment, velocity, target, phase, cruiseY, arrivalAt
local progressAt, progressPosition
local exited = false
local fruitStatus, auraStatus = "Выключено", "Выключено"
local auraDiagnostics = { Requests = 0, Expanded = 0, Added = 0, Original = 0, LastAt = nil }
local lastLabels = 0
local function number(value, fallback, low, high)
    if type(value) ~= "number" or value ~= value or math.abs(value) == math.huge then return fallback end
    return math.clamp(value, low, high)
end
local function alive(model)
    if not model or not model:IsA("Model") then return nil end
    local humanoid = model:FindFirstChildOfClass("Humanoid")
    local part = model:FindFirstChild("HumanoidRootPart")
    if humanoid and humanoid.Health > 0 and part and part:IsA("BasePart") then return part, humanoid end
end
function Functions:IsFruit(tool)
    if not tool or not tool:IsA("Tool") or not tool:IsDescendantOf(Workspace) then return nil end
    if not string.find(string.lower(tool.Name), "fruit", 1, true) and tool.ToolTip ~= "Blox Fruit" then return nil end
    local owner = tool.Parent
    for _ = 1, 32 do
        if not owner or owner == Workspace then break end
        if owner:IsA("Backpack") or (owner:IsA("Model") and owner:FindFirstChildOfClass("Humanoid")) then return nil end
        owner = owner.Parent
    end
    if owner ~= Workspace then return nil end
    local handle = tool:FindFirstChild("Handle")
    return handle and handle:IsA("BasePart") and handle or nil
end
local function clearLabel(tool)
    local item = labels[tool]
    if item then item.Gui:Destroy() labels[tool] = nil end
end
local function stopFlight()
    if velocity then velocity:Destroy() end
    if attachment then attachment:Destroy() end
    if flightRoot and flightRoot.Parent and not flightRoot.Anchored then flightRoot.AssemblyLinearVelocity = Vector3.zero end
    flightRoot, attachment, velocity, target, phase, cruiseY, arrivalAt = nil, nil, nil, nil, nil, nil, nil
    progressAt, progressPosition = nil, nil
end
local function clearVisuals()
    for tool in pairs(labels) do clearLabel(tool) end
    if guiRoot then guiRoot:Destroy() guiRoot = nil end
end
local function stopTracking()
    if heartbeat then heartbeat:Disconnect() heartbeat = nil end
    for _, connection in pairs(connections) do connection:Disconnect() end
    connections, entries, retryAt = {}, {}, {}
    pending, scanCursor = nil, nil
    stopFlight()
    clearVisuals()
end
local function remember(object)
    -- Tools are registered before their Handle is necessarily replicated.
    if object:IsA("Tool") then entries[object] = true end
end
local function label(tool, handle, distance)
    if not guiRoot then
        local playerGui = Player:FindFirstChildOfClass("PlayerGui")
        if not playerGui then return end
        guiRoot = Instance.new("Folder")
        guiRoot.Name = "MaDjugaHook_BloxFruits"
        guiRoot.Parent = playerGui
    end
    local item = labels[tool]
    if not item then
        local billboard = Instance.new("BillboardGui")
        billboard.Name = "FruitMarker"
        billboard.Size = UDim2.fromOffset(230, 44)
        billboard.StudsOffset = Vector3.new(0, 3, 0)
        billboard.AlwaysOnTop = true
        billboard.Adornee = handle
        billboard.Parent = guiRoot
        local text = Instance.new("TextLabel")
        text.Size = UDim2.fromScale(1, 1)
        text.BackgroundTransparency = 1
        text.TextColor3 = Color3.fromRGB(130, 255, 170)
        text.TextStrokeTransparency = 0.2
        text.TextSize = 14
        text.Font = Enum.Font.Code
        text.Parent = billboard
        item = { Gui = billboard, Text = text }
        labels[tool] = item
    end
    item.Gui.Adornee = handle
    item.Text.Text = tool.Name .. "\n" .. tostring(math.floor(distance)) .. " studs"
end
function Functions:GetFruits(origin, now)
    local found = {}
    for tool in pairs(entries) do
        if not tool:IsDescendantOf(Workspace) then
            entries[tool], retryAt[tool] = nil, nil
            clearLabel(tool)
        else
            local handle = self:IsFruit(tool)
            if handle then
                found[#found + 1] = { Tool = tool, Handle = handle, Distance = (handle.Position - origin).Magnitude,
                    Available = not retryAt[tool] or now >= retryAt[tool] }
            else clearLabel(tool) end
        end
    end
    table.sort(found, function(a, b) return a.Distance < b.Distance end)
    return found
end
local function fly(part, destination, dt)
    if flightRoot ~= part or not velocity or not velocity.Parent then
        -- The target/route belongs to the collection job, not the physical constraint.
        if velocity then velocity:Destroy() end
        if attachment then attachment:Destroy() end
        flightRoot = part
        attachment = Instance.new("Attachment")
        attachment.Name = "MaDjugaHook_FruitAttachment"
        attachment.Parent = part
        velocity = Instance.new("LinearVelocity")
        velocity.Name = "MaDjugaHook_FruitFlight"
        velocity.Attachment0 = attachment
        velocity.RelativeTo = Enum.ActuatorRelativeTo.World
        velocity.VelocityConstraintMode = Enum.VelocityConstraintMode.Vector
        velocity.ForceLimitsEnabled = false
        velocity.VectorVelocity = Vector3.zero
        velocity.Parent = part
    end
    local delta = destination - part.Position
    local speed = number(State.Settings.FlightSpeed, 60, 10, 250)
    velocity.VectorVelocity = delta.Magnitude > 0.1 and delta.Unit * math.min(speed, delta.Magnitude / math.max(dt, 0.001)) or Vector3.zero
end
local function step(dt)
    if pending then
        local last = math.min(scanCursor + 499, #pending)
        for i = scanCursor, last do remember(pending[i]) end
        scanCursor = last + 1
        if scanCursor > #pending then pending, scanCursor = nil, nil end
    end
    local now = os.clock()
    local part, humanoid = alive(Player.Character)
    if not part then stopFlight() fruitStatus = "Ожидание живого персонажа" return end
    local found = Functions:GetFruits(part.Position, now)
    if now - lastLabels >= 0.25 then
        lastLabels = now
        if State.Settings.SearchEnabled then
            for i, fruit in ipairs(found) do
                if i <= 64 then label(fruit.Tool, fruit.Handle, fruit.Distance) else clearLabel(fruit.Tool) end
            end
        else clearVisuals() end
    end
    if not State.Settings.CollectEnabled then
        stopFlight()
        fruitStatus = "Найдено фруктов: " .. #found .. (pending and " (поиск продолжается)" or "")
        return
    end
    if part.Anchored or humanoid.Sit or Input:GetFocusedTextBox()
        or (Root.Misc and Root.Misc.Settings.FlyEnabled) then
        stopFlight()
        fruitStatus = "Сбор приостановлен: персонаж занят или включён ручной Fly"
        return
    end
    if flightRoot and flightRoot ~= part then stopFlight() end
    if target and not Functions:IsFruit(target) then stopFlight() end
    if not target then
        for _, fruit in ipairs(found) do
            if fruit.Available then
                target = fruit.Tool
                cruiseY = math.max(part.Position.Y, fruit.Handle.Position.Y) + 50
                phase, arrivalAt = "ascend", nil
                progressAt, progressPosition = now, part.Position
                break
            end
        end
    end
    local handle = target and Functions:IsFruit(target)
    if not handle then stopFlight() fruitStatus = "Ожидание выпавшего фрукта" return end
    if progressAt and now - progressAt >= 8 then
        if (part.Position - progressPosition).Magnitude < 2 then
            retryAt[target] = now + 20
            stopFlight()
            fruitStatus = "Путь заблокирован: цель временно пропущена"
            return
        end
        progressAt, progressPosition = now, part.Position
    end
    local position = handle.Position
    local horizontal = Vector3.new(position.X - part.Position.X, 0, position.Z - part.Position.Z).Magnitude
    if phase == "ascend" and part.Position.Y >= cruiseY - 3 then phase = "cruise" end
    if phase == "cruise" and horizontal <= 4 then phase = "descend" end
    local destination = phase == "ascend" and Vector3.new(part.Position.X, cruiseY, part.Position.Z)
        or (phase == "cruise" and Vector3.new(position.X, cruiseY, position.Z) or position)
    fly(part, destination, math.clamp(dt, 0.001, 0.1))
    fruitStatus = "Сбор: " .. target.Name .. " · " .. math.floor((position - part.Position).Magnitude) .. " studs"
    if (position - part.Position).Magnitude <= 3 then
        arrivalAt = arrivalAt or now
        if now - arrivalAt > 4 then
            retryAt[target] = now + 15
            stopFlight()
            fruitStatus = "Фрукт не подобран: повтор через 15 секунд"
        end
    else arrivalAt = nil end
end
function Functions:SyncState()
    if exited then return end
    if not State.Settings.CollectEnabled then stopFlight() end
    if not State.Settings.SearchEnabled then clearVisuals() end
    if not State.Settings.SearchEnabled and not State.Settings.CollectEnabled then
        stopTracking()
        fruitStatus = "Выключено"
        return
    end
    if heartbeat then return end
    connections.Added = Workspace.DescendantAdded:Connect(remember)
    connections.Removing = Workspace.DescendantRemoving:Connect(function(object)
        if entries[object] then entries[object], retryAt[object] = nil, nil clearLabel(object) end
    end)
    pending, scanCursor = Workspace:GetDescendants(), 1
    heartbeat = RunService.Heartbeat:Connect(function(dt)
        local ok, err = pcall(step, dt)
        if not ok then
            State.Settings.SearchEnabled, State.Settings.CollectEnabled = false, false
            stopTracking()
            fruitStatus = "Ошибка сбора: " .. tostring(err)
            if State.SyncUI then pcall(State.SyncUI) end
        end
    end)
end
function Functions:SetAura(enabled)
    if exited then return false, "Модуль выгружен" end
    if enabled and (not Root.Aimbot or not Root.Aimbot.Functions.HasRemoteHook or not Root.Aimbot.Functions:HasRemoteHook()) then
        State.Settings.AuraEnabled = false
        auraStatus = "Экзекутор не поддерживает обработчик ударов"
        return false, auraStatus
    end
    if enabled then
        local modules = Storage:FindFirstChild("Modules")
        local net = modules and modules:FindFirstChild("Net")
        local current = net and net:FindFirstChild("RE/RegisterHit")
        local legacy = Storage:FindFirstChild("RigControllerEvent")
        if not (current and current:IsA("RemoteEvent")) and not (legacy and legacy:IsA("RemoteEvent")) then
            State.Settings.AuraEnabled = false
            auraStatus = "Не найден поддерживаемый обработчик попаданий"
            return false, auraStatus
        end
    end
    State.Settings.AuraEnabled = enabled == true
    auraStatus = enabled and "Ожидание обычного удара мечом / ближним боем" or "Выключено"
    return true
end
function Functions:GetTargets(origin, diagnosticRadius)
    local result, seen = {}, {}
    local radius = diagnosticRadius or number(State.Settings.AuraRadius, 20, 1, 100)
    local function add(model)
        if not model or seen[model] or model == Player.Character then return end
        seen[model] = true
        local part = alive(model)
        if part and not model:FindFirstChildOfClass("ForceField") then
            local distance = (part.Position - origin).Magnitude
            if distance <= radius then result[#result + 1] = { Model = model, Part = part, Distance = distance } end
        end
    end
    if State.Settings.AffectNPCs then
        local enemies = Workspace:FindFirstChild("Enemies")
        if enemies then
            local list = enemies:GetChildren()
            for i = 1, math.min(#list, 1024) do add(list[i]) end
        end
    end
    if State.Settings.AffectPlayers then
        local list = Players:GetPlayers()
        for i = 1, math.min(#list, 200) do if list[i] ~= Player then add(list[i].Character) end end
    end
    table.sort(result, function(a, b) return a.Distance < b.Distance end)
    return result
end
-- Called only from the existing outgoing-hit hook; never creates an attack or validator.
function Functions:ExpandHit(remote, method, args)
    if exited or not State.Settings.AuraEnabled or method ~= "FireServer" then return nil end
    if type(args) ~= "table" or type(args.n) ~= "number" or args.n < 2 or args.n > 32 then return nil end
    local part = alive(Player.Character)
    if not part then return nil end
    local tool = Player.Character:FindFirstChildOfClass("Tool")
    if not tool or (tool.ToolTip ~= "Melee" and tool.ToolTip ~= "Sword") then return nil end
    local modules = Storage:FindFirstChild("Modules")
    local net = modules and modules:FindFirstChild("Net")
    local current = net and net:FindFirstChild("RE/RegisterHit")
    local legacy = Storage:FindFirstChild("RigControllerEvent")
    local modern = remote == current and current and current:IsA("RemoteEvent")
    local old = remote == legacy and legacy and legacy:IsA("RemoteEvent") and args[1] == "hit"
    if not modern and not old then return nil end
    auraDiagnostics.Requests = auraDiagnostics.Requests + 1
    if type(args[2]) ~= "table" or #args[2] > 64 then return nil end
    if modern and (typeof(args[1]) ~= "Instance" or not args[1]:IsA("BasePart")) then return nil end
    local hits, seen = {}, {}
    if modern then seen[args[1].Parent] = true end
    for _, hit in ipairs(args[2]) do
        local model, hitPart
        if modern then
            if type(hit) ~= "table" then return nil end
            model, hitPart = hit[1], hit[2]
            if typeof(model) ~= "Instance" or not model:IsA("Model") then return nil end
        else
            hitPart = hit
            model = typeof(hitPart) == "Instance" and hitPart.Parent or nil
        end
        if typeof(hitPart) ~= "Instance" or not hitPart:IsA("BasePart") or hitPart.Parent ~= model then return nil end
        seen[model] = true
        hits[#hits + 1] = hit
    end
    local originalCount, added = #hits + (modern and 1 or 0), 0
    local candidates = self:GetTargets(part.Position)
    for _, item in ipairs(candidates) do
        if not seen[item.Model] and #hits < 64 then
            seen[item.Model] = true
            hits[#hits + 1] = modern and { item.Model, item.Part } or item.Part
            added = added + 1
        end
    end
    local result = table.pack(table.unpack(args, 1, args.n))
    result[2] = hits
    auraDiagnostics.Expanded = auraDiagnostics.Expanded + 1
    auraDiagnostics.Original, auraDiagnostics.Added, auraDiagnostics.LastAt = originalCount, added, os.clock()
    auraDiagnostics.Radius = number(State.Settings.AuraRadius, 20, 1, 100)
    auraDiagnostics.Candidates = #candidates
    auraStatus = "В исходном списке: " .. originalCount .. "; добавлено: " .. added .. " (урон не подтверждён)"
    return result
end
function Functions:GetStatus() return fruitStatus .. "\nKillaura: " .. auraStatus end
function Functions:GetAuraStatus()
    local part = alive(Player.Character)
    local tool = Player.Character and Player.Character:FindFirstChildOfClass("Tool")
    local radius = number(State.Settings.AuraRadius, 20, 1, 100)
    local targets = part and self:GetTargets(part.Position, 1000000) or {}
    local inRange = 0
    for _, item in ipairs(targets) do if item.Distance <= radius then inRange = inRange + 1 end end
    local nearest = targets[1] and tostring(math.floor(targets[1].Distance)) .. " studs" or "нет"
    local age = auraDiagnostics.LastAt and tostring(math.floor(os.clock() - auraDiagnostics.LastAt)) .. " сек назад" or "не было"
    return "Оружие: " .. (tool and tool.Name or "не экипировано")
        .. "\nРадиус: " .. radius .. "; целей в нём: " .. inRange
        .. "\nБлижайшая: " .. nearest
        .. "\nЗапросов: " .. auraDiagnostics.Requests .. "; распознано: " .. auraDiagnostics.Expanded
        .. "\nПоследний: " .. age .. "; исходных: " .. auraDiagnostics.Original .. "; добавлено: " .. auraDiagnostics.Added
        .. "\nПри последнем запросе: радиус " .. tostring(auraDiagnostics.Radius or "—")
        .. "; подходящих целей " .. tostring(auraDiagnostics.Candidates or "—")
        .. "\nУрон сервером не подтверждён"
end
function Functions:GetSavedSettings()
    return { FlightSpeed = number(State.Settings.FlightSpeed, 60, 10, 250),
        AuraRadius = number(State.Settings.AuraRadius, 20, 1, 100),
        AffectNPCs = State.Settings.AffectNPCs, AffectPlayers = State.Settings.AffectPlayers }
end
function Functions:ApplySettings(saved)
    if type(saved) ~= "table" then return end
    State.Settings.FlightSpeed = number(saved.FlightSpeed, 60, 10, 250)
    State.Settings.AuraRadius = number(saved.AuraRadius, 20, 1, 100)
    for _, key in ipairs({ "AffectNPCs", "AffectPlayers" }) do
        if type(saved[key]) == "boolean" then State.Settings[key] = saved[key] end
    end
    if State.SyncUI then pcall(State.SyncUI) end
end
function Functions:ResetSettings()
    stopTracking()
    State.Settings = defaults()
    auraDiagnostics = { Requests = 0, Expanded = 0, Added = 0, Original = 0, LastAt = nil }
    fruitStatus, auraStatus = "Выключено", "Выключено"
    if State.SyncUI then pcall(State.SyncUI) end
end
function Functions:Exit()
    State.Settings.SearchEnabled, State.Settings.CollectEnabled, State.Settings.AuraEnabled = false, false, false
    stopTracking()
    exited = true
    if Root.BloxFruits == State then Root.BloxFruits = nil end
end
