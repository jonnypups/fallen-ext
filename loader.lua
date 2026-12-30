-- Fallen Extended loader (v1.3.0): mirrors + cache-buster + visible errors.
local buster = "?v=" .. tostring(os.time())
local urls = {
    "https://raw.githubusercontent.com/jonnypups/fallen-ext/main/fallen_ext.lua" .. buster,
    "https://raw.githack.com/jonnypups/fallen-ext/main/fallen_ext.lua" .. buster,
    "https://cdn.jsdelivr.net/gh/jonnypups/fallen-ext@20a3383/fallen_ext.lua",
}

local function toast(text)
    pcall(function()
        game:GetService("StarterGui"):SetCore("SendNotification", { Title = "Fallen Extended", Text = tostring(text), Duration = 6 })
    end)
end

local source, last_err
for _, url in ipairs(urls) do
    local ok, body = pcall(function()
        return game:HttpGet(url, true)
    end)
    if ok and type(body) == "string" and #body > 1000 then
        source = body
        break
    end
    last_err = ok and ("bad response (" .. tostring(type(body)) .. ")") or tostring(body)
end

if not source then
    warn("[FallenExt] loader: all mirrors failed: " .. tostring(last_err))
    toast("loader: download failed: " .. tostring(last_err))
    return
end

local chunk, compile_err = loadstring(source)
if type(chunk) ~= "function" then
    warn("[FallenExt] loader: compile failed: " .. tostring(compile_err))
    toast("loader: compile failed: " .. tostring(compile_err))
    return
end

local ok, run_err = pcall(chunk)
if not ok then
    warn("[FallenExt] runtime error: " .. tostring(run_err))
    toast("runtime error: " .. tostring(run_err))
end
