-- Blade Ball runtime adapter. Only reads validated instances; parry uses the game's F control.
local Root = getgenv().MaDjugaHook
if not Root or not Root.BladeBall then return end
local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local Input = game:GetService("UserInputService")
local LocalPlayer = Players.LocalPlayer
local VirtualInput = game:GetService("VirtualInputManager")
local tracked, targetConnection, previousPosition, previousTime
local attack = 0
local releaseTask, keyDown
local status = "Ожидание мяча"

local function release()
    if releaseTask then pcall(task.cancel, releaseTask) releaseTask = nil end
    if keyDown then
        keyDown = false
        pcall(function() VirtualInput:SendKeyEvent(false, Enum.KeyCode.F, false, game) end)
    end
end

local function disconnectBall()
    if targetConnection then targetConnection:Disconnect() targetConnection = nil end
    tracked, previousPosition, previousTime = nil, nil, nil
end

local adapter = {}
function adapter.SupportsGame()
    return game.GameId == 4777817887 or game.PlaceId == 13772394625
end
function adapter.GetStatus() return status end
function adapter.Release()
    release()
    disconnectBall()
end
function adapter.Read(now)
    local character = LocalPlayer.Character
    local humanoid = character and character:FindFirstChildOfClass("Humanoid")
    local root = character and character:FindFirstChild("HumanoidRootPart")
    if not humanoid or humanoid.Health <= 0 or not root or not root:IsA("BasePart") then
        disconnectBall()
        status = "Ожидание живого персонажа"
        return nil
    end
    local folder = Workspace:FindFirstChild("Balls")
    if not folder then disconnectBall() status = "Не найден Workspace.Balls" return nil end
    local balls = folder:GetChildren()
    if #balls > 128 then disconnectBall() status = "Неожиданная структура Balls" return nil end
    local selected, count = nil, 0
    for _, ball in ipairs(balls) do
        if ball:IsA("BasePart") and ball:GetAttribute("realBall") == true
            and ball:GetAttribute("target") == LocalPlayer.Name then
            selected, count = ball, count + 1
        end
    end
    if count ~= 1 then
        disconnectBall()
        status = count > 1 and "Несколько мячей на игрока: ожидание" or "Ожидание мяча с целью на игрока"
        return nil
    end
    if selected ~= tracked then
        disconnectBall()
        tracked = selected
        attack = attack + 1
        targetConnection = selected:GetAttributeChangedSignal("target"):Connect(function()
            attack = attack + 1
        end)
    end
    local position = selected.Position
    local velocity = selected.AssemblyLinearVelocity
    local zoomies = selected:FindFirstChild("zoomies")
    if zoomies and zoomies:IsA("LinearVelocity") then
        velocity = zoomies.VectorVelocity
    elseif velocity.Magnitude < 0.01 and previousPosition and previousTime then
        local dt = now - previousTime
        if dt > 0 and dt <= 0.1 then velocity = (position - previousPosition) / dt end
    end
    previousPosition, previousTime = position, now
    local offset = position - root.Position
    local relativeVelocity = velocity - root.AssemblyLinearVelocity
    local typing = Input:GetFocusedTextBox() ~= nil
    status = typing and "Пауза: ввод текста" or "Отслеживается мяч на игрока; ввод F"
    return {
        X = offset.X, Y = offset.Y, Z = offset.Z,
        VX = relativeVelocity.X, VY = relativeVelocity.Y, VZ = relativeVelocity.Z,
        Timestamp = now, Ball = selected, Attack = attack, Character = character,
        Alive = true, TargetIsLocal = true, Ready = not typing,
    }
end
function adapter.Parry(sample)
    if Input:GetFocusedTextBox() or sample.Ball ~= tracked
        or tracked:GetAttribute("target") ~= LocalPlayer.Name then return false end
    release()
    keyDown = true
    local ok = pcall(function() VirtualInput:SendKeyEvent(true, Enum.KeyCode.F, false, game) end)
    if not ok then release() status = "Экзекутор не поддерживает ввод F" return false end
    releaseTask = task.delay(0.03, function()
        releaseTask = nil
        release()
    end)
    return true
end
Root.BladeBall.Functions:BindAdapter(adapter)
