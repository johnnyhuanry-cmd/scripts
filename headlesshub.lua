--[[
    HEADLESS HUB v5 — Sidebar Edition
    Press K (changeable in Settings) to hide / show.
    Commands work from the Commands tab or chat: !shaders !hide !unhide !to !phase !headphase !aimbot ...
]]

-- Wait until the game has fully loaded. Auto-execute can start the hub
-- while you're still on the loading screen, before your character, camera and players exist.
pcall(function()
    if not game:IsLoaded() then game.Loaded:Wait() end
    local P = game:GetService("Players")
    while not P.LocalPlayer do task.wait() end
    local t0 = tick()
    while not workspace.CurrentCamera and tick() - t0 < 10 do task.wait() end
end)

------------------------------------------------------------------ KEY SYSTEM (custom, no third-party service)
-- Runs BEFORE the hub builds anything. If the key is wrong the hub simply never loads.
-- Everything lives inside this one do-block, so it adds nothing to the hub's own variables.
--
--  HOW KEYS ARE CHECKED
--    "list"   : the script downloads a plain text file (KeyListUrl) and looks for the typed key in it.
--               Simplest setup — a raw GitHub / Pastebin / any raw text link. Keys are visible to anyone
--               who finds that link, so treat it as a casual gate.
--    "worker" : the script asks your own Cloudflare Worker (WorkerUrl). Keys stay private on the server,
--               can expire, and can be locked to the first Roblox account that uses them.
--               Ready-made code: headlesshub/keysystem/worker.js (setup steps in KEYSYSTEM_SETUP.md).
--
--  KEY LIST FORMAT (one key per line, only used in "list" mode):
--      KEY                         works forever, any account
--      KEY | 2027-01-31            stops working after that date (UTC, end of day)
--      KEY | 2027-01-31 | 12345    same, and ONLY Roblox UserId 12345 can use it
--      KEY | never | 12345         never expires, locked to UserId 12345
--      # lines starting with # are notes and are ignored
--
--  Users can also pre-fill their key:   getgenv().Key = "THEIR-KEY"   (before the loadstring line)
do
    local KEY_CONFIG = {
        Enabled      = true,                        -- false = no key screen at all (hub loads straight away)
        Mode         = "worker",                    -- "list" or "worker"  (worker = keys from the Get Key website)
        KeyListUrl   = "https://raw.githubusercontent.com/johnnyhuanry-cmd/hh-keys/refs/heads/main/keys.txt", -- list mode
        WorkerUrl    = "https://headlesshub-keys.johnnyhuanry.workers.dev/check",                -- worker mode
        GetKeyUrl    = "https://headlesshub-keys.johnnyhuanry.workers.dev/", -- <<< replace johnnyhuanry with your Worker's (same as WorkerUrl). The Get Key button copies this. link copied by the "Get Key" button (Discord invite, site...). "" hides the button
        SaveKey      = true,                        -- remember a valid key on this device (needs writefile)
        SaveFile     = "HeadlessHub_key.txt",
        MaxAttempts  = 5,                           -- wrong tries before a short cooldown
        CooldownSecs = 30,
        BypassUserIds = {}, -- empty = nobody skips the key screen (owner accounts removed)
        Title        = "HEADLESS HUB",
        Subtitle     = "Enter your key to continue",
    }
    if not KEY_CONFIG.Enabled then
        -- key system switched off
    else
        local Players_, TweenService_, UIS_, HttpService_ = game:GetService("Players"), game:GetService("TweenService"), game:GetService("UserInputService"), game:GetService("HttpService")
        local LP_ = Players_.LocalPlayer
        local env_ = (getgenv and getgenv()) or _G
        local REQ_ = (syn and syn.request) or (http and http.request) or http_request or request or (fluxus and fluxus.request)

        -- ---- pure helpers (also unit-tested outside Roblox) -------- KS_PURE_BEGIN
        local function ks_trim(s) return (tostring(s or ""):gsub("^[%s\239\187\191]+", ""):gsub("%s+$", "")) end
        -- days since 1970-01-01 for a calendar date (UTC, no timezone surprises)
        local function ks_days(y, m, d)
            y = m <= 2 and y - 1 or y
            local era = math.floor(y / 400)
            local yoe = y - era * 400
            local doy = math.floor((153 * (m + (m > 2 and -3 or 9)) + 2) / 5) + d - 1
            local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
            return era * 146097 + doe - 719468
        end
        -- "2027-01-31" -> unix time of the END of that day (UTC). nil if it isn't a date (= never expires)
        local function ks_expiry(s)
            s = ks_trim(s)
            local y, m, d = s:match("^(%d%d%d%d)%-(%d%d?)%-(%d%d?)")
            if not y then return nil end
            return ks_days(tonumber(y), tonumber(m), tonumber(d)) * 86400 + 86399
        end
        -- body of the key list + the typed key -> ok, reason ("invalid" | "expired" | "wrong_user"), expiryUnix
        local function ks_check_list(body, typed, uid, now)
            typed = ks_trim(typed)
            if typed == "" then return false, "invalid" end
            local found
            for line in tostring(body):gmatch("[^\r\n]+") do
                local ln = ks_trim(line)
                if ln ~= "" and ln:sub(1, 1) ~= "#" then
                    local k, exp, who = ln:match("^([^|]*)|?([^|]*)|?([^|]*)")
                    if ks_trim(k) == typed then
                        local expAt = ks_expiry(exp)
                        local lock = tonumber(ks_trim(who))
                        if expAt and now > expAt then
                            found = found or { expired = true }
                        elseif lock and uid ~= lock then
                            found = found or { wrong = true }
                        else
                            return true, nil, expAt
                        end
                    end
                end
            end
            if found and found.expired then return false, "expired" end
            if found and found.wrong then return false, "wrong_user" end
            return false, "invalid"
        end
        -- KS_PURE_END

        local MESSAGES = {
            invalid    = "That key isn't valid. Double-check it and try again.",
            expired    = "This key has expired. Get a new one to keep using the hub.",
            wrong_user = "This key belongs to a different Roblox account.",
            network    = "Couldn't reach the key server. Check your connection and try again.",
            config     = "The key system isn't set up yet (the owner needs to set the key URL at the top of the script).",
            empty      = "Type your key in the box first.",
            cooldown   = "Too many wrong tries. Wait %ds, then try again.",
        }

        local function http_get(url)
            url = url .. (url:find("?", 1, true) and "&" or "?") .. "_=" .. os.time() .. math.random(1000, 9999)
            if REQ_ then
                local ok, res = pcall(REQ_, { Url = url, Method = "GET", Headers = { ["Cache-Control"] = "no-cache" } })
                if ok and type(res) == "table" then
                    local code = tonumber(res.StatusCode) or 200
                    if code >= 200 and code < 300 and type(res.Body) == "string" then return res.Body end
                    return nil, code
                end
            end
            local ok, body = pcall(function() return game:HttpGet(url) end)
            if ok and type(body) == "string" then return body end
            return nil, 0
        end

        local function validate(key)
            key = ks_trim(key)
            if key == "" then return false, "empty" end
            local uid = LP_.UserId
            if KEY_CONFIG.Mode == "worker" then
                local url = KEY_CONFIG.WorkerUrl
                if not url or url == "" or url:find("YOUR%-SUBDOMAIN") then return false, "config" end
                local body = http_get(url .. (url:find("?", 1, true) and "&" or "?") .. "key=" .. HttpService_:UrlEncode(key) .. "&uid=" .. uid)
                if not body then return false, "network" end
                local ok, data = pcall(function() return HttpService_:JSONDecode(body) end)
                if not ok or type(data) ~= "table" then return false, "network" end
                if data.ok == true then
                    -- timed keys: exact expiry in ms (countdown began on first use); older keys: a date
                    local exact = tonumber(data.expiresAt)
                    return true, nil, exact and exact / 1000 or (data.expires and ks_expiry(tostring(data.expires))), data.lifetime == true
                end
                local r = tostring(data.reason or "invalid")
                if r == "revoked" then r = "invalid" end
                return false, MESSAGES[r] and r or "invalid"
            end
            local url = KEY_CONFIG.KeyListUrl
            if not url or url == "" or url:find("YOUR%-USERNAME") then return false, "config" end
            local body = http_get(url)
            if not body or #body == 0 then return false, "network" end
            if body:sub(1, 15):lower():find("<!doctype") or body:sub(1, 6):lower() == "<html>" then return false, "network" end -- got a web page, not the list
            return ks_check_list(body, key, uid, os.time())
        end

        local function readSaved()
            local ok, v = pcall(function()
                if isfile and readfile and isfile(KEY_CONFIG.SaveFile) then return readfile(KEY_CONFIG.SaveFile) end
            end)
            return ok and v and ks_trim(v) or nil
        end
        local function writeSaved(k)
            if not KEY_CONFIG.SaveKey then return end
            pcall(function() if writefile then writefile(KEY_CONFIG.SaveFile, k) end end)
        end
        local function clearSaved()
            pcall(function()
                if delfile and isfile and isfile(KEY_CONFIG.SaveFile) then delfile(KEY_CONFIG.SaveFile)
                elseif writefile then writefile(KEY_CONFIG.SaveFile, "") end
            end)
        end

        local passed = false
        if KEY_CONFIG.BypassUserIds and KEY_CONFIG.BypassUserIds[LP_.UserId] then
            passed = true
        else
            local pre = env_.Key or env_.key or env_.script_key
            local startKey = (pre ~= nil and pre ~= "") and ks_trim(pre) or readSaved()
            if startKey == "" then startKey = nil end

            -- ---------------------------------------------------------- the key screen (liquid glass, matches the dock)
            local WHITE = Color3.new(1, 1, 1)
            local GOOD, BAD, SUB = Color3.fromRGB(70, 200, 125), Color3.fromRGB(230, 75, 85), Color3.fromRGB(160, 162, 175)
            local function mk(class, props, kids)
                local o = Instance.new(class)
                for k, v in pairs(props or {}) do if k ~= "Parent" then o[k] = v end end
                for _, c in ipairs(kids or {}) do c.Parent = o end
                if props and props.Parent then o.Parent = props.Parent end
                return o
            end
            local function rnd(r) return mk("UICorner", { CornerRadius = UDim.new(0, r) }) end
            local function line(c, t, tr) return mk("UIStroke", { Color = c, Thickness = t, Transparency = tr, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }) end
            local function twn(o, t, p, style, dir) local tw_ = TweenService_:Create(o, TweenInfo.new(t, style or Enum.EasingStyle.Quint, dir or Enum.EasingDirection.Out), p) tw_:Play() return tw_ end

            local W, H = 420, 332
            local sg = mk("ScreenGui", { Name = "HH_Key_" .. math.random(100000, 999999), ResetOnSpawn = false, IgnoreGuiInset = true, DisplayOrder = 1001, ZIndexBehavior = Enum.ZIndexBehavior.Sibling })
            pcall(function() if syn and syn.protect_gui then syn.protect_gui(sg) end sg.Parent = (gethui and gethui()) or game:GetService("CoreGui") end)
            if not sg.Parent then sg.Parent = LP_:WaitForChild("PlayerGui") end

            local dim = mk("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(0, 0, 0), BackgroundTransparency = 1, BorderSizePixel = 0, Parent = sg })
            local card = mk("Frame", { Name = "Card", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(W, H),
                BackgroundColor3 = Color3.fromRGB(30, 31, 36), BackgroundTransparency = 0.1, BorderSizePixel = 0, Parent = sg }, {
                rnd(24), line(WHITE, 1, 0.7),
                mk("UIGradient", { Rotation = 90, Color = ColorSequence.new(Color3.fromRGB(255, 255, 255), Color3.fromRGB(205, 205, 215)), Transparency = NumberSequence.new(0, 0.1) }),
            })
            local scale = mk("UIScale", { Scale = 0.9, Parent = card })
            mk("Frame", { Name = "GlassShine", AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 2), Size = UDim2.new(1, -36, 0, 1),
                BackgroundColor3 = WHITE, BackgroundTransparency = 0.35, BorderSizePixel = 0, ZIndex = 3, Parent = card }, {
                mk("UIGradient", { Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(0.5, 0), NumberSequenceKeypoint.new(1, 1) }) }) })

            local function txt(text, y, h, size, color, font, parent)
                return mk("TextLabel", { BackgroundTransparency = 1, Text = text, TextSize = size, TextColor3 = color, Font = font or Enum.Font.GothamMedium,
                    Position = UDim2.fromOffset(24, y), Size = UDim2.new(1, -48, 0, h), TextXAlignment = Enum.TextXAlignment.Center,
                    TextYAlignment = Enum.TextYAlignment.Center, TextWrapped = true, Parent = parent or card })
            end
            -- header (drag the card by it)
            local head = mk("Frame", { BackgroundTransparency = 1, Position = UDim2.fromOffset(0, 0), Size = UDim2.new(1, 0, 0, 92), Active = true, Parent = card })
            txt(KEY_CONFIG.Title, 26, 28, 22, Color3.fromRGB(240, 240, 246), Enum.Font.GothamBold, head)
            txt(KEY_CONFIG.Subtitle, 56, 18, 13, SUB, Enum.Font.Gotham, head)
            mk("Frame", { Position = UDim2.fromOffset(24, 92), Size = UDim2.new(1, -48, 0, 1), BackgroundColor3 = WHITE, BackgroundTransparency = 0.88, BorderSizePixel = 0, Parent = card })

            txt("LICENSE KEY", 106, 14, 10, SUB, Enum.Font.GothamBold, card).TextXAlignment = Enum.TextXAlignment.Left
            local inputBox = mk("Frame", { Position = UDim2.fromOffset(24, 126), Size = UDim2.new(1, -48, 0, 44), BackgroundColor3 = Color3.fromRGB(14, 14, 18), BackgroundTransparency = 0.25, BorderSizePixel = 0, Parent = card }, { rnd(12) })
            local inStroke = line(WHITE, 1, 0.8) inStroke.Parent = inputBox
            local input = mk("TextBox", { BackgroundTransparency = 1, Position = UDim2.fromOffset(14, 0), Size = UDim2.new(1, -28, 1, 0), Text = startKey or "", PlaceholderText = "Paste your key here",
                PlaceholderColor3 = Color3.fromRGB(110, 112, 124), TextColor3 = Color3.fromRGB(240, 240, 246), TextSize = 15, Font = Enum.Font.GothamMedium, ClearTextOnFocus = false,
                TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd, Parent = inputBox })
            local status = txt("", 178, 34, 12, SUB, Enum.Font.GothamMedium, card)

            local function button(text, x, y, w, h, solid)
                local b = mk("TextButton", { AutoButtonColor = false, Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(w, h), Text = text, TextSize = solid and 15 or 13,
                    Font = Enum.Font.GothamBold, TextColor3 = solid and Color3.fromRGB(20, 21, 26) or Color3.fromRGB(225, 226, 234),
                    BackgroundColor3 = solid and Color3.fromRGB(240, 242, 250) or Color3.fromRGB(255, 255, 255), BackgroundTransparency = solid and 0.04 or 0.9,
                    BorderSizePixel = 0, Parent = card }, { rnd(12) })
                if not solid then line(WHITE, 1, 0.78).Parent = b end
                local base = b.BackgroundTransparency
                b.MouseEnter:Connect(function() twn(b, 0.15, { BackgroundTransparency = solid and 0 or 0.8 }) end)
                b.MouseLeave:Connect(function() twn(b, 0.15, { BackgroundTransparency = base }) end)
                return b
            end
            local FULL = W - 48
            local verifyBtn = button("Verify Key", 24, 218, FULL, 44, true)
            local hasGet = KEY_CONFIG.GetKeyUrl and KEY_CONFIG.GetKeyUrl ~= ""
            local halfW = (FULL - 10) / 2
            local getBtn = hasGet and button("Get Key", 24, 274, halfW, 36, false) or nil
            local closeBtn = hasGet and button("Close", 24 + halfW + 10, 274, halfW, 36, false) or button("Close", 24, 274, FULL, 36, false)

            -- dragging
            do
                local drag, startPos, startMouse
                head.InputBegan:Connect(function(i)
                    if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
                        drag, startMouse, startPos = true, i.Position, card.Position
                    end
                end)
                UIS_.InputChanged:Connect(function(i)
                    if drag and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
                        local d = i.Position - startMouse
                        card.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
                    end
                end)
                UIS_.InputEnded:Connect(function(i)
                    if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then drag = false end
                end)
            end

            twn(dim, 0.4, { BackgroundTransparency = 0.45 })
            twn(scale, 0.45, { Scale = 1 }, Enum.EasingStyle.Back)

            local function setStatus(text, color) status.Text = text status.TextColor3 = color or SUB end
            local function shake()
                task.spawn(function()
                    local p = card.Position
                    for _, dx in ipairs({ 10, -10, 6, -6, 0 }) do
                        card.Position = UDim2.new(p.X.Scale, p.X.Offset + dx, p.Y.Scale, p.Y.Offset)
                        task.wait(0.04)
                    end
                    card.Position = p
                end)
                inStroke.Color = BAD
                task.delay(1.2, function() if inStroke.Parent then inStroke.Color = WHITE end end)
            end

            local done, busy, fails, lockUntil = false, false, 0, 0
            local function finish(ok)
                if done then return end
                passed, done = ok, true
                if ok then
                    inStroke.Color = GOOD
                    verifyBtn.Text = "✓  Verified"
                    task.wait(0.55)
                end
                twn(dim, 0.3, { BackgroundTransparency = 1 })
                twn(scale, 0.3, { Scale = 0.92 }, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
                task.wait(0.32)
                sg:Destroy()
            end

            local function attempt(key)
                if done or busy then return end
                if os.clock() < lockUntil then
                    setStatus(MESSAGES.cooldown:format(math.ceil(lockUntil - os.clock())), BAD) shake() return
                end
                key = ks_trim(key)
                if key == "" then setStatus(MESSAGES.empty, BAD) shake() return end
                busy = true
                verifyBtn.Text = "Checking..."
                setStatus("Checking your key...", SUB)
                local ok, reason, expAt, lifetime = validate(key)
                busy = false
                if done then return end
                verifyBtn.Text = "Verify Key"
                if ok then
                    writeSaved(key)
                    local extra = ""
                    if lifetime then
                        extra = "  ·  lifetime"
                    elseif expAt then
                        local left = math.max(0, expAt - os.time())
                        if left < 3600 then extra = "  ·  " .. math.max(1, math.ceil(left / 60)) .. " min left"
                        elseif left < 86400 then extra = "  ·  " .. math.floor(left / 3600) .. "h left"
                        else extra = "  ·  " .. math.floor(left / 86400) .. "d " .. math.floor((left % 86400) / 3600) .. "h left" end
                    end
                    setStatus("Key accepted" .. extra, GOOD)
                    finish(true)
                else
                    if reason == "invalid" or reason == "expired" or reason == "wrong_user" then
                        clearSaved()
                        fails = fails + 1
                        if fails >= KEY_CONFIG.MaxAttempts then
                            fails, lockUntil = 0, os.clock() + KEY_CONFIG.CooldownSecs
                            setStatus(MESSAGES.cooldown:format(KEY_CONFIG.CooldownSecs), BAD) shake() return
                        end
                    end
                    setStatus(MESSAGES[reason] or MESSAGES.invalid, BAD)
                    shake()
                end
            end

            verifyBtn.MouseButton1Click:Connect(function() attempt(input.Text) end)
            input.FocusLost:Connect(function(enter) if enter then attempt(input.Text) end end)
            closeBtn.MouseButton1Click:Connect(function() finish(false) end)
            if getBtn then
                getBtn.MouseButton1Click:Connect(function()
                    local copy = setclipboard or toclipboard or (Clipboard and Clipboard.set)
                    if copy then
                        pcall(copy, KEY_CONFIG.GetKeyUrl)
                        setStatus("Link copied. Paste it into your browser to get a key.", GOOD)
                    else
                        setStatus("Get your key here: " .. KEY_CONFIG.GetKeyUrl, SUB)
                    end
                end)
            end

            if startKey then task.spawn(function() task.wait(0.35) attempt(startKey) end) end
            while not done do task.wait(0.1) end
        end
        if not passed then return end -- invalid / closed: stop here, the hub never loads
    end
end

------------------------------------------------------------------ SEASON (owner setting)
-- Change this one word to switch the hub's season for EVERYONE. Players can't change the season,
-- but they can pick other colours in Visuals and always switch back to the season theme.
-- Options: "Christmas", "NewYear", "Fall", "Thanksgiving", "Summer", "None"
local SEASON = "Christmas"
local SEASONS = {
    Christmas = { lights = { Color3.fromRGB(235, 45, 60), Color3.fromRGB(45, 190, 95), Color3.fromRGB(255, 200, 70), Color3.fromRGB(70, 150, 255) },
        accent = Color3.fromRGB(215, 35, 50), flow2 = Color3.fromRGB(40, 170, 90),
        flake = Color3.fromRGB(255, 255, 255), cap = Color3.fromRGB(245, 248, 255), wire = Color3.fromRGB(30, 70, 40), greet = "Merry Christmas", event = "Christmas", month = 12, day = 25, song = true,
        steps = { "Wrapping presents...", "Hanging the lights...", "Waking up the reindeer..." } },
    Fall = { lights = { Color3.fromRGB(240, 130, 40), Color3.fromRGB(200, 70, 35), Color3.fromRGB(250, 200, 80), Color3.fromRGB(150, 90, 45) },
        accent = Color3.fromRGB(225, 115, 40), flow2 = Color3.fromRGB(150, 75, 35),
        flake = Color3.fromRGB(235, 140, 55), wire = Color3.fromRGB(70, 45, 25), greet = "Happy Fall", event = "Halloween", month = 10, day = 31,
        steps = { "Raking the leaves...", "Carving pumpkins...", "Brewing cider..." } },
    Thanksgiving = { lights = { Color3.fromRGB(225, 120, 40), Color3.fromRGB(180, 60, 40), Color3.fromRGB(240, 190, 80), Color3.fromRGB(120, 80, 40) },
        accent = Color3.fromRGB(200, 105, 40), flow2 = Color3.fromRGB(150, 60, 30),
        flake = Color3.fromRGB(225, 150, 70), wire = Color3.fromRGB(70, 45, 25), greet = "Happy Thanksgiving", event = "Thanksgiving", thanksgiving = true,
        steps = { "Setting the table...", "Baking the pie...", "Carving the turkey..." } },
    Summer = { lights = { Color3.fromRGB(60, 200, 230), Color3.fromRGB(255, 215, 80), Color3.fromRGB(255, 110, 160), Color3.fromRGB(120, 220, 110) },
        accent = Color3.fromRGB(40, 185, 225), flow2 = Color3.fromRGB(255, 110, 160),
        flake = Color3.fromRGB(255, 235, 160), wire = Color3.fromRGB(40, 60, 70), greet = "Happy Summer", event = "the 4th of July", month = 7, day = 4,
        steps = { "Putting on sunscreen...", "Filling the pool...", "Lighting the grill..." } },
    NewYear = { lights = { Color3.fromRGB(255, 205, 80), Color3.fromRGB(220, 230, 245), Color3.fromRGB(120, 190, 255), Color3.fromRGB(255, 120, 200) },
        accent = Color3.fromRGB(240, 185, 60), flow2 = Color3.fromRGB(60, 110, 230),
        flake = Color3.fromRGB(255, 215, 110), wire = Color3.fromRGB(40, 40, 60), greet = "Happy New Year", event = "New Year", month = 1, day = 1,
        steps = { "Chilling the sparkling cider...", "Filling Times Square...", "Raising the ball..." } },
    None = { off = true, lights = {}, flake = Color3.fromRGB(255, 255, 255), greet = "Welcome", steps = { "Getting things ready..." } },
}
local SZN = SEASONS[SEASON] or SEASONS.None

local ENV = (getgenv and getgenv()) or _G
if ENV.HeadlessHubCleanup then pcall(ENV.HeadlessHubCleanup) end

------------------------------------------------------------------ services
local Players         = game:GetService("Players")
local RunService      = game:GetService("RunService")
local UIS             = game:GetService("UserInputService")
local TweenService    = game:GetService("TweenService")
local Lighting        = game:GetService("Lighting")
local SoundService    = game:GetService("SoundService")
local TeleportService = game:GetService("TeleportService")
local HttpService     = game:GetService("HttpService")
local StarterGui      = game:GetService("StarterGui")
local Marketplace     = game:GetService("MarketplaceService")

local LP = Players.LocalPlayer
local Mouse = LP:GetMouse()

------------------------------------------------------------------ bookkeeping
local Conns, Cleanups = {}, {}
local function bind(sig, fn) local c = sig:Connect(fn) Conns[#Conns + 1] = c return c end
local function onCleanup(fn) Cleanups[#Cleanups + 1] = fn end

------------------------------------------------------------------ save data
local SAVE_FILE = "HeadlessHub_v5.json"
local Saved = { accent = 1, xmasSong = true, uiSounds = true, uiVol = 0.6, key = "K", waypoints = {} }
pcall(function()
    if isfile and readfile and isfile(SAVE_FILE) then
        local d = HttpService:JSONDecode(readfile(SAVE_FILE))
        for k, v in pairs(d) do Saved[k] = v end
    end
end)
local function save()
    pcall(function() if writefile then writefile(SAVE_FILE, HttpService:JSONEncode(Saved)) end end)
end
do -- daily streak: how many days in a row you've opened the hub
    local today = os.date("%Y-%m-%d")
    if Saved.lastDay ~= today then
        Saved.streak = (Saved.lastDay == os.date("%Y-%m-%d", os.time() - 86400)) and ((Saved.streak or 0) + 1) or 1
        Saved.lastDay = today
        Saved.streakNew = Saved.streak > 1
        save()
    else
        Saved.streakNew = false
    end
end

------------------------------------------------------------------ theme
local Theme = {
    Bg     = Color3.fromRGB(13, 13, 16),
    Bar    = Color3.fromRGB(17, 17, 21),
    Card   = Color3.fromRGB(23, 23, 28),
    Card2  = Color3.fromRGB(32, 32, 39),
    Stroke = Color3.fromRGB(50, 50, 60),
    Text   = Color3.fromRGB(236, 236, 242),
    Sub    = Color3.fromRGB(148, 148, 160),
    Icon   = Color3.fromRGB(222, 222, 230),
    Good   = Color3.fromRGB(70, 200, 125),
    Bad    = Color3.fromRGB(230, 75, 85),
}
-- { name, colour, second colour for the fading borders }. #1 is always the current SEASON (set by the owner above).
local ACCENTS = {
    { "Violet",  Color3.fromRGB(140, 110, 255) },
    { "Crimson", Color3.fromRGB(235, 70, 90) },
    { "Ocean",   Color3.fromRGB(60, 150, 255) },
    { "Mint",    Color3.fromRGB(55, 210, 150) },
    { "Amber",   Color3.fromRGB(255, 170, 60) },
    { "Snow",    Color3.fromRGB(225, 225, 235) },
}
if SZN.accent then table.insert(ACCENTS, 1, { SEASON, SZN.accent, SZN.flow2, season = true }) end
table.insert(ACCENTS, 1, { "Default", Color3.fromRGB(150, 160, 185) }) -- #1 = Default: neutral, no season decoration. The season theme (if any) is #2.
if Saved.themeV ~= 2 then Saved.accent = 1 Saved.themeV = 2 end -- everyone starts on Default once; after that they keep what they pick
if not ACCENTS[Saved.accent] then Saved.accent = 1 end
local SZN_REAL = SZN -- the real season data, kept so the decorations can switch on and off live
local function seasonOn() local a = ACCENTS[Saved.accent] return a ~= nil and a.season == true end
if not seasonOn() then SZN = SEASONS.None end -- season lights, snow, song and countdown only exist while the Season theme is selected (applies on next load)
Theme.Accent = ACCENTS[Saved.accent][2]
Theme.Green = Color3.fromRGB(40, 170, 90)
Theme.Gold = Color3.fromRGB(255, 200, 70)
local AccentHooks = {}
local function onAccent(fn) AccentHooks[#AccentHooks + 1] = fn pcall(fn, Theme.Accent) end
local function setAccent(i)
    if not ACCENTS[i] then i = 1 end
    Saved.accent = i
    Theme.Accent = ACCENTS[i][2]
    for _, f in ipairs(AccentHooks) do pcall(f, Theme.Accent) end
    save()
end

------------------------------------------------------------------ helpers
local function new(class, props, children)
    local o = Instance.new(class)
    local parent
    for k, v in pairs(props or {}) do
        if k == "Parent" then parent = v else o[k] = v end
    end
    for _, c in ipairs(children or {}) do c.Parent = o end
    if parent then o.Parent = parent end
    return o
end
local function corner(r) return new("UICorner", { CornerRadius = UDim.new(0, r) }) end
local function stroke(c, t, tr)
    return new("UIStroke", { Color = c, Thickness = t or 1, Transparency = tr or 0, ApplyStrokeMode = Enum.ApplyStrokeMode.Border })
end
local function tw(o, t, props, style, dir)
    local tween = TweenService:Create(o, TweenInfo.new(t, style or Enum.EasingStyle.Quint, dir or Enum.EasingDirection.Out), props)
    tween:Play()
    return tween
end
local function label(parent, text, size, color, font, props)
    local l = new("TextLabel", {
        BackgroundTransparency = 1, Text = text, TextSize = size, TextColor3 = color,
        Font = font or Enum.Font.GothamMedium, TextXAlignment = Enum.TextXAlignment.Left, Parent = parent,
    })
    for k, v in pairs(props or {}) do l[k] = v end
    return l
end
-- inner border for CanvasGroups (a border on the group itself gets clipped)
local function innerBorder(parent, r, tr)
    return new("Frame", { Name = "Border", BackgroundTransparency = 1, Position = UDim2.fromOffset(1, 1), Size = UDim2.new(1, -2, 1, -2), ZIndex = 50, Parent = parent },
        { corner(r - 1), new("UIStroke", { Color = Theme.Stroke, Thickness = 1, Transparency = tr or 0 }) })
end
local O = 0
local function nextO() O = O + 1 return O end

local function getHum() local c = LP.Character return c and c:FindFirstChildOfClass("Humanoid") end
local function getRoot() local c = LP.Character return c and c:FindFirstChild("HumanoidRootPart") end
local function copy(text)
    local f = setclipboard or toclipboard or (Clipboard and Clipboard.set)
    if f then pcall(f, text) return true end
    return false
end

local function findPlayer(q, allowSelf)
    q = (q or ""):lower():gsub("^@", "")
    if q == "" then return nil, "Type a player name." end
    local exact, prefix, sub = nil, {}, {}
    for _, p in ipairs(Players:GetPlayers()) do
        if allowSelf or p ~= LP then
            local n, d = p.Name:lower(), p.DisplayName:lower()
            if n == q or d == q then exact = p break end
            if n:sub(1, #q) == q or d:sub(1, #q) == q then prefix[#prefix + 1] = p
            elseif n:find(q, 1, true) or d:find(q, 1, true) then sub[#sub + 1] = p end
        end
    end
    if exact then return exact end
    if #prefix == 1 then return prefix[1] end
    if #prefix > 1 then return nil, "More than one player matches \"" .. q .. "\"." end
    if #sub == 1 then return sub[1] end
    if #sub > 1 then return nil, "More than one player matches \"" .. q .. "\"." end
    return nil, "No player matches \"" .. q .. "\"."
end

local State = { FlySpeed = 70 }
------------------------------------------------------------------ admins + ban check (runs before the hub builds anything)
local ADMINS = { [9755612419] = "Owner", [7379437318] = "Co-Owner" }
State.ADMINS = ADMINS
-- OWNER ANNOUNCEMENTS (!globalmessage) -- easy settings:
State.OWNER_BADGE = utf8.char(0xE000)   -- <<< the icon next to the owner's name (nametag, Hub Users list, announcement banner). 0xE000 = Roblox verified badge, 0xE001 = Roblox Premium icon, or any emoji in quotes like "\u{1F451}". "" = no badge
State.OWNER_NAME  = "Trey"         -- <<< the name shown on announcement banners
State.ANNOUNCE_SOUND_ID = ""      -- <<< sound played when an announcement shows. Paste a Roblox audio ID (numbers only, e.g. "1234567890"). "" = the hub's normal pop sound
State.ANNOUNCE_SOUND_VOLUME = 1
State.ANNOUNCE_URL = "https://headlesshub-keys.johnnyhuanry.workers.dev"   -- your Cloudflare Worker (same one as the key system)
State.ADMIN_TOKEN_FILE = "HeadlessHub_admintoken.txt"   -- owner only: your secret token can be saved in this file (see KEYSYSTEM_SETUP.md)
State.BAN_TOPIC = "https://ntfy.sh/hh5tags9755612419"
function State.showBan(b)
    local sg = Instance.new("ScreenGui")
    sg.Name, sg.IgnoreGuiInset, sg.DisplayOrder, sg.ResetOnSpawn = "HH_Banned", true, 1000, false
    pcall(function() sg.Parent = (gethui and gethui()) or game:GetService("CoreGui") end)
    if not sg.Parent then sg.Parent = LP:WaitForChild("PlayerGui") end
    local dim = Instance.new("Frame") dim.Size = UDim2.fromScale(1, 1) dim.BackgroundColor3 = Color3.new(0, 0, 0) dim.BackgroundTransparency = 0.35 dim.Parent = sg
    local c = Instance.new("Frame") c.AnchorPoint = Vector2.new(0.5, 0.5) c.Position = UDim2.fromScale(0.5, 0.5) c.Size = UDim2.fromOffset(380, 250)
    c.BackgroundColor3 = Color3.fromRGB(18, 18, 22) c.Parent = sg
    Instance.new("UICorner", c).CornerRadius = UDim.new(0, 16)
    local st = Instance.new("UIStroke", c) st.Color = Color3.fromRGB(230, 60, 70) st.Thickness = 1.5
    local function txt(t, y, h, size, col, font)
        local l = Instance.new("TextLabel") l.BackgroundTransparency = 1 l.Position = UDim2.fromOffset(24, y) l.Size = UDim2.new(1, -48, 0, h)
        l.Text, l.TextSize, l.TextColor3, l.Font, l.TextWrapped = t, size, col, font or Enum.Font.GothamMedium, true
        l.TextXAlignment = Enum.TextXAlignment.Left l.Parent = c
        return l
    end
    local left = (b.untilT or 0) == 0 and "Permanent" or nil
    if not left then
        local s = math.max(0, b.untilT - os.time())
        left = s >= 86400 and (math.floor(s / 86400) .. " days " .. math.floor(s % 86400 / 3600) .. " hours left") or (math.floor(s / 3600) .. " hours " .. math.floor(s % 3600 / 60) .. " minutes left")
        left = left .. " · ends " .. os.date("%b %d, %Y", b.untilT)
    end
    txt("🚫  Banned from Headless Hub", 22, 26, 20, Color3.new(1, 1, 1), Enum.Font.GothamBold)
    txt("Reason", 66, 14, 11, Color3.fromRGB(150, 150, 160), Enum.Font.GothamBold)
    txt(tostring(b.why ~= "" and b.why or "No reason given"), 82, 44, 14, Color3.fromRGB(230, 230, 235))
    txt("Length", 132, 14, 11, Color3.fromRGB(150, 150, 160), Enum.Font.GothamBold)
    txt(left, 148, 20, 14, Color3.fromRGB(255, 120, 120), Enum.Font.GothamBold)
    local ok = Instance.new("TextButton") ok.AnchorPoint = Vector2.new(0.5, 1) ok.Position = UDim2.new(0.5, 0, 1, -18) ok.Size = UDim2.fromOffset(120, 36)
    ok.BackgroundColor3 = Color3.fromRGB(40, 40, 48) ok.Text = "OK" ok.TextColor3 = Color3.new(1, 1, 1) ok.Font = Enum.Font.GothamBold ok.TextSize = 14 ok.Parent = c
    Instance.new("UICorner", ok).CornerRadius = UDim.new(0, 10)
    ok.MouseButton1Click:Connect(function() sg:Destroy() end)
end
do
    local b = Saved.myBan
    if type(b) == "table" and not ADMINS[LP.UserId] then
        local active = (tonumber(b.untilT) or 0) == 0 or b.untilT > os.time()
        if active then -- maybe an admin unbanned us while the hub wasn't running
            pcall(function()
                local body = game:HttpGet(State.BAN_TOPIC .. "/json?poll=1&since=12h&_=" .. math.random(1, 1e9))
                for line in tostring(body):gmatch("[^\n]+") do
                    local ok, m = pcall(HttpService.JSONDecode, HttpService, line)
                    local d = ok and m and m.message and select(2, pcall(HttpService.JSONDecode, HttpService, m.message))
                    if type(d) == "table" then
                        local recs = {}
                        if d.k == "unban" or d.k == "ban" then recs[1] = d end
                        if d.k == "all" and type(d.bans) == "table" then for _, r in pairs(d.bans) do recs[#recs + 1] = r end end
                        for _, r in ipairs(recs) do
                            if tonumber(r.to) == LP.UserId and (tonumber(r.t) or 0) > (tonumber(b.t) or 0) then
                                if r.k == "unban" then active = false end
                            end
                        end
                    end
                end
            end)
        end
        if active then
            State.showBan(b)
            return -- the hub doesn't load while you're banned
        end
        Saved.myBan = nil
        save()
    end
end

------------------------------------------------------------------ gui root
local Gui = new("ScreenGui", {
    Name = "HH_" .. tostring(math.random(100000, 999999)), ResetOnSpawn = false,
    ZIndexBehavior = Enum.ZIndexBehavior.Sibling, IgnoreGuiInset = true, DisplayOrder = 999,
})
local GuiParent
pcall(function()
    if syn and syn.protect_gui then syn.protect_gui(Gui) end
    GuiParent = (gethui and gethui()) or game:GetService("CoreGui")
    Gui.Parent = GuiParent
end)
if not Gui.Parent then GuiParent = LP:WaitForChild("PlayerGui") Gui.Parent = GuiParent end
-- 3D nametags (BillboardGuis) only show if they are NOT inside a ScreenGui. Many executors' gethui()
-- is a ScreenGui (or lives inside one), which silently hides every nametag. So nametags get their own spot.
local function canShow3D(p)
    local ok, good = pcall(function()
        if p:IsA("LayerCollector") or p:FindFirstAncestorWhichIsA("LayerCollector") then return false end
        return p == game:GetService("CoreGui") or p:IsDescendantOf(game:GetService("CoreGui"))
            or p:IsA("PlayerGui") or p:IsDescendantOf(LP:FindFirstChildOfClass("PlayerGui") or game)
    end)
    return ok and good
end
local WorldParent
for _, try in ipairs({
    function() return GuiParent end,
    function() return game:GetService("CoreGui") end,
    function() return LP:WaitForChild("PlayerGui") end,
}) do
    local ok, p = pcall(try)
    if ok and p and canShow3D(p) then
        local ok2 = pcall(function() local f = Instance.new("Folder") f.Parent = p f:Destroy() end)
        if ok2 then WorldParent = p break end
    end
end
WorldParent = WorldParent or LP:WaitForChild("PlayerGui")
local WorldFolder = new("Folder", { Name = Gui.Name .. "_W", Parent = WorldParent })
State.WorldParentName = tostring(WorldParent and WorldParent:GetFullName())

------------------------------------------------------------------ sounds
-- ONE place to tune every UI sound. Only Roblox's own built-in client sounds are used (they ship with the game, no asset
-- upload or ID needed, so they can't be "blocked" or deleted): clickfast.wav (a short tick) and electronicpingshort.wav (a soft ping).
-- Each cue = sound + volume (0-1) + pitch. Paste your own Roblox audio ID (numbers only) into  id  to replace a cue.
-- Master on/off + volume are in Settings (Saved.uiSounds / Saved.uiVol, default ON at 60%).
State.UI_SOUNDS = {
    TICK = "rbxasset://sounds/clickfast.wav",
    PING = "rbxasset://sounds/electronicpingshort.wav",
    -- extra stock sounds for variety. Each one is TESTED when the hub loads; if Roblox doesn't have it, that cue quietly keeps using TICK.
    BUTTON = "rbxasset://sounds/clickfast.wav", SWITCH = "rbxasset://sounds/clickfast.wav", SNAP = "rbxasset://sounds/clickfast.wav",
    candidates = {
        BUTTON = { "rbxasset://sounds/button.wav", "rbxasset://sounds/button.mp3" },
        SWITCH = { "rbxasset://sounds/switch.wav", "rbxasset://sounds/switch.mp3", "rbxasset://sounds/SWITCH3.mp3" },
        SNAP   = { "rbxasset://sounds/snap.wav", "rbxasset://sounds/snap.mp3" },
    },
    cues = {
        -- buttons: three soft "creamy" variants, one is picked at random each press (never the same twice in a row)
        btnA     = { src = "BUTTON", vol = 0.42, pitch = 1.0 },
        btnB     = { src = "SWITCH", vol = 0.38, pitch = 0.95 },
        btnC     = { src = "SNAP",   vol = 0.34, pitch = 1.15 },
        thock    = { src = "TICK",   vol = 0.5,  pitch = 0.55 },   -- the low, round bottom of every click
        thock2   = { src = "TICK",   vol = 0.4,  pitch = 0.75 },
        hover    = { src = "TICK",   vol = 0.12, pitch = 2.1 },
        hover2   = { src = "TICK",   vol = 0.1,  pitch = 2.4 },
        -- toggles: a little two-note step up for ON, down for OFF
        onA      = { src = "TICK",   vol = 0.55, pitch = 1.3 },
        onB      = { src = "TICK",   vol = 0.5,  pitch = 1.8 },
        offA     = { src = "TICK",   vol = 0.55, pitch = 1.15 },
        offB     = { src = "TICK",   vol = 0.5,  pitch = 0.8 },
        -- tabs: a soft swish-tick
        tab1     = { src = "SWITCH", vol = 0.34, pitch = 1.25 },
        tab2     = { src = "BUTTON", vol = 0.3,  pitch = 1.4 },
        -- sliders: a tiny tick as you drag
        slide    = { src = "TICK",   vol = 0.16, pitch = 2.0 },
        -- windows: a soft two-note chime
        open     = { src = "PING",   vol = 0.18, pitch = 1.6 },
        open2    = { src = "PING",   vol = 0.14, pitch = 2.1 },
        close    = { src = "PING",   vol = 0.14, pitch = 1.4 },
        close2   = { src = "PING",   vol = 0.1,  pitch = 1.0 },
        type     = { src = "TICK",   vol = 0.32, pitch = 1.75 },
        typelow  = { src = "TICK",   vol = 0.22, pitch = 0.95 },
        notify   = { src = "PING",   vol = 0.22, pitch = 1.9 },
        notify2  = { src = "PING",   vol = 0.18, pitch = 2.5 },
        warn     = { src = "PING",   vol = 0.26, pitch = 0.9 },
    },
    -- layered cues: { cueName, secondsDelay }
    combos = {
        btnA = { "btnA", "thock" }, btnB = { "btnB", { "thock2", 0.015 } }, btnC = { "btnC", "thock" },
        on = { "onA", { "onB", 0.05 }, "thock2" }, off = { "offA", { "offB", 0.05 }, "thock2" },
        tab1 = { "tab1", "thock2" }, tab2 = { "tab2", "thock2" },
        open = { "open", { "open2", 0.07 } }, close = { "close", { "close2", 0.07 } },
        type = { "type", "typelow" }, notify = { "notify", { "notify2", 0.09 } },
    },
    -- action -> list of variants to rotate through
    variants = { click = { "btnA", "btnB", "btnC" }, tab = { "tab1", "tab2" }, hover = { "hover", "hover2" } },
    pitch = {},
    spread = 0.06, -- random pitch wobble so no two clicks sound identical
}
local SFX = {}
local play
do
local U = State.UI_SOUNDS
local Debris = game:GetService("Debris")
for name, c in pairs(U.cues) do
    pcall(function()
        local id = U[c.src] or c.src
        if type(c.id) == "string" and c.id:match("^%d+$") then id = "rbxassetid://" .. c.id end
        SFX[name] = new("Sound", { Name = "HH_" .. name, SoundId = id, Volume = c.vol, PlaybackSpeed = c.pitch, Parent = SoundService })
        SFX[name]:SetAttribute("base", c.vol)
    end)
end
local lastType, lastHover, lastNotify, lastSlide = 0, 0, 0, 0
local lastVar = {}
-- find out which of the extra stock sounds this Roblox version actually has (a missing one just keeps the plain tick)
task.spawn(function()
    local CP = game:GetService("ContentProvider")
    for key, list in pairs(U.candidates or {}) do
        for _, path in ipairs(list) do
            local good = false
            pcall(function()
                local t = Instance.new("Sound")
                t.SoundId = path
                t.Volume = 0
                t.Parent = SoundService
                CP:PreloadAsync({ t })
                good = t.TimeLength > 0
                t:Destroy()
            end)
            if good then
                U[key] = path
                for cue, c in pairs(U.cues) do if c.src == key and SFX[cue] then pcall(function() SFX[cue].SoundId = path end) end end
                break
            end
        end
    end
end)
local function one(n, name)
    local s = SFX[n]
    if not s then return end
    pcall(function() -- a blocked / missing sound can never throw an error
        local c = s:Clone()
        c.Volume = (s:GetAttribute("base") or 0.3) * math.clamp(tonumber(Saved.uiVol) or 0.6, 0, 1) * 1.6
        local sp = U.spread or 0.06
        c.PlaybackSpeed = s.PlaybackSpeed * (U.pitch[name] or 1) * (name == "type" and (0.9 + math.random() * 0.2) or (1 - sp / 2 + math.random() * sp))
        c.Parent = SoundService
        c:Play()
        Debris:AddItem(c, 2)
    end)
end
play = function(name)
    if not Saved.uiSounds then return end
    if name == "hover" then
        if tick() - lastHover < 0.045 then return end
        lastHover = tick()
    elseif name == "type" then
        if tick() - lastType < 0.03 then return end
        lastType = tick()
    elseif name == "slide" then
        if tick() - lastSlide < 0.05 then return end
        lastSlide = tick()
    elseif name == "notify" then
        if tick() - lastNotify < 0.25 then return end
        lastNotify = tick()
    end
    local vs = U.variants and U.variants[name]
    if vs then -- pick a different variant than last time
        local pick = vs[math.random(#vs)]
        if #vs > 1 and pick == lastVar[name] then pick = vs[(table.find(vs, pick) % #vs) + 1] end
        lastVar[name] = pick
        name = pick
    end
    for _, n in ipairs(U.combos[name] or { name }) do
        if type(n) == "table" then
            task.delay(n[2], function() if Saved.uiSounds then one(n[1], name) end end)
        else
            one(n, name)
        end
    end
end

end
------------------------------------------------------------------ icons (drawn with frames)
local ICONS = {}
do
local function P_ring(h, d, x, y, th)
    return new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(d, d), BackgroundTransparency = 1, Parent = h },
        { new("UICorner", { CornerRadius = UDim.new(1, 0) }), new("UIStroke", { Thickness = th or 1.6, Color = Theme.Icon }) })
end
local function P_box(h, w, hh, x, y, r, th)
    return new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(w, hh), BackgroundTransparency = 1, Parent = h },
        { corner(r or 3), new("UIStroke", { Thickness = th or 1.6, Color = Theme.Icon }) })
end
local function P_bar(h, w, hh, x, y, rot, rad)
    local f = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(w, hh),
        Rotation = rot or 0, BorderSizePixel = 0, BackgroundColor3 = Theme.Icon, Parent = h },
        { new("UICorner", { CornerRadius = rad and UDim.new(0, rad) or UDim.new(1, 0) }) })
    f:SetAttribute("fill", true)
    return f
end
local function P_chev(h, x, y, d, th, rot)
    local g = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(d * 2, d * 2),
        BackgroundTransparency = 1, Rotation = rot or 0, Parent = h })
    local L = d * 1.414 + th * 0.6
    P_bar(g, L, th, d, d - d / 2, 45)
    P_bar(g, L, th, d, d + d / 2, -45)
    return g
end

ICONS.list = function(h) for i = 0, 2 do local y = 5 + i * 6 P_box(h, 4, 4, 5, y, 1, 1.4) P_bar(h, 10, 2, 15, y) end end
ICONS.terminal = function(h) P_box(h, 20, 16, 11, 11, 4, 1.6) P_chev(h, 7.5, 11, 2.6, 1.6) P_bar(h, 5, 1.6, 13.5, 13.6) end
ICONS.sun = function(h)
    P_ring(h, 8, 11, 11, 1.6)
    for i = 0, 7 do local a = math.rad(i * 45) P_bar(h, 1.8, 3.4, 11 + math.sin(a) * 8.2, 11 - math.cos(a) * 8.2, i * 45) end
end
ICONS.userplus = function(h) P_ring(h, 7, 8, 7, 1.6) P_box(h, 13, 7, 8, 17.5, 4, 1.6) P_bar(h, 7, 1.7, 18, 10) P_bar(h, 1.7, 7, 18, 10) end
ICONS.server = function(h) P_box(h, 18, 7, 11, 6.5, 2.5, 1.6) P_box(h, 18, 7, 11, 15.5, 2.5, 1.6) P_bar(h, 2.2, 2.2, 6, 6.5) P_bar(h, 2.2, 2.2, 6, 15.5) end
ICONS.scroll = function(h) P_box(h, 15, 18, 11, 11, 3, 1.6) P_bar(h, 7, 1.6, 11, 7) P_bar(h, 7, 1.6, 11, 11) P_bar(h, 5, 1.6, 10, 15) end
ICONS.music = function(h)
    P_bar(h, 6, 6, 6.5, 17) P_bar(h, 6, 6, 16.5, 15)
    P_bar(h, 1.8, 13, 9, 10) P_bar(h, 1.8, 13, 19, 8) P_bar(h, 11.5, 2.6, 14, 2.6, -11, 1)
end
ICONS.gear = function(h)
    P_ring(h, 11, 11, 11, 1.8) P_ring(h, 4, 11, 11, 1.6)
    for i = 0, 7 do local a = math.rad(i * 45) P_bar(h, 3.4, 3.6, 11 + math.sin(a) * 7.4, 11 - math.cos(a) * 7.4, i * 45, 1) end
end
ICONS.user = function(h) P_ring(h, 8, 11, 7, 1.6) P_box(h, 15, 7, 11, 18, 4, 1.6) end
ICONS.users = function(h) P_ring(h, 7, 8, 7.5, 1.6) P_box(h, 12, 6.5, 8, 17.5, 3.5, 1.6) P_ring(h, 5.5, 16.5, 8.5, 1.5) P_box(h, 6, 5.5, 18.5, 17, 2.5, 1.5) end
ICONS.search = function(h) P_ring(h, 10, 9, 9, 1.8) P_bar(h, 1.9, 6, 16, 16, -45) end
ICONS.close = function(h) P_bar(h, 15, 1.9, 11, 11, 45) P_bar(h, 15, 1.9, 11, 11, -45) end
ICONS.chev = function(h) P_chev(h, 11, 11, 4, 1.9) end
ICONS.updown = function(h) P_chev(h, 11, 6.5, 3.6, 2, -90) P_chev(h, 11, 15.5, 3.6, 2, 90) end
ICONS.play = function(h) P_chev(h, 11, 11, 5, 2.2) end
ICONS.globe = function(h) P_ring(h, 18, 11, 11, 1.7) P_box(h, 8, 18, 11, 11, 4, 1.5) P_bar(h, 17, 1.5, 11, 11) end
ICONS.up = function(h) P_chev(h, 11, 8, 5, 2.1, -90) P_bar(h, 2.1, 10, 11, 14.5) end
ICONS.up2 = function(h) P_chev(h, 11, 6.5, 4.5, 2, -90) P_chev(h, 11, 14.5, 4.5, 2, -90) end
ICONS.layers = function(h) P_box(h, 12, 12, 8.5, 8.5, 3, 1.7) P_box(h, 12, 12, 13.5, 13.5, 3, 1.7) end
ICONS.eye = function(h) P_box(h, 19, 11, 11, 11, 5.5, 1.7) P_ring(h, 6, 11, 11, 1.8) P_bar(h, 2.4, 2.4, 11, 11) end
ICONS.target = function(h)
    P_ring(h, 14, 11, 11, 1.7) P_bar(h, 3, 3, 11, 11)
    P_bar(h, 1.8, 4, 11, 2) P_bar(h, 1.8, 4, 11, 20) P_bar(h, 4, 1.8, 2, 11) P_bar(h, 4, 1.8, 20, 11)
end
end

-- picture icons: a few icons are real images packed into the script. The hub saves each one as a file once
-- and loads it from there (needs an executor that can load files as pictures; otherwise the drawn icon is used).
local imgIcon
local B64DECODE
do
local IMG_ICONS = { -- the Headless Hub icon pack (bold white outline PNGs, 64x64, made to stay bright at tile size)
    gear = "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",
    search = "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",
    list = "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAACKklEQVR42u2YMWsUURSFvzuzCVFIIUZECNgJYmGjWOg/UNBesbYRe/+AiFhY2dppKXbWioVWYhkEO9FWCEk2O8fmPhnWncnGYnfjngPLsMvcYe9755335gPLsizLsqwpJCkkxTI2PRj7rZZULUXzY99PSDreHoij3mP0NR8RyiYfALeBs8A28AF4GhGfJNURMZpQXwEV0My5tyYi9C+2ryStSXqjydqRdKPV7HjzC+vkAx1QZlXSc+AesAusAMqaUX7fAS4CW0BERNNyznngAvA1XRBZP4uZF3AKWAPeRsSw/K+pR0vSpqRdSfsdDtjL67O8f1AyQdKdrF0EvZe03rWDTbJqCbbLwGoZl7y+A362agVcK2sNaCQdAx5n7TDvmcenAfaAq8DdnP2/QnvQY4aVtjHSWj8yCNt2+/PQtP4grTfKuv05hmAJ4PXDBEaV13OSRj1LYCipkfSidTYoS+ChFkffJJ3pWgJdIVhloL0GbmYIruaItre2GrgSER9bwVlC8Dpwac4bwC/gZUR8nzoEx7bB05I+94zu/Y5tMI70Njh2ENoAHgG3gI0Mti/Ak4h41XMQqvueP0ON+mY+Dhq5UizpJLAJbEfEVvu8sAwvQ3XHDPPfvgt0rKNyvw59vjYPMA8wDzAPMA8wDzAPMA8wDzAPMA8wDzAPMA8wDzAPMA8wDzAPMA8wDzAPMA8wDzAPMA8wDzAPMA8wDzAPMA+wLMuyLMuasX4DJnJqB4etjOAAAAAASUVORK5CYII=",
    terminal = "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",
    sun = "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",
    userplus = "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",
    server = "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",
    scroll = "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAFJklEQVR42u2bTWhdRRTHf+e+lzaipS39AoUSulIQEepCVNDSDxDduNEg2KULPxYuuhRLdedOQnVRClVQEFyIaCkVXcQqdFFqqVpBxZSAEDdaGxqTd9/fRc7AeEnru+/N3JeXODDMTUJmzpxz5sz/nDkH1nmzVBNJMqBIOefNlgJkZt1VwUFJLUnFENY1Sa2haYBL3IIkJN0J3A1sy7z3v4ArZvZrTIuZqVHuR98HJZ2WdE3NtRuSzkmajOgoGt28pDFJJyqElZI6mXtZWfO0pJ39MsH6UXugDXwEPAmUFQPVhBEMdHSdlkvAQTOby3ocgtGRdNK5/3ck+aZbx8dFH6clbZBUxEc0mQZIaplZKWkf8AWwBIy5FApgBngfuBhJKvWVbcAeYBK4L1o70PKCmb0tqW1mndTSL3w8K6lbOY+fStraoBFuS5qKtC/0XyTdVkcD6hq+XZLmo4W7kq5KuiMyjC0nMEdv+RqBnq+i4xCE8WB8XFOf/QPR5pf8+1jYfIMaMOZA6OmIAUsukJeDlvQyV1HTVmxbwdpfdIk0B0SgdEv/Q7SPQNP2OhPVvTfLFX7XbhSF/bu1eqQxGQPsJvfy0FyRQbFNwTpvRQMemw3r/3tp7ZxuspmVVeepp3NmphjSxnONBAOc+FLSRmDMzK7Xhn3LTBgHWmY2nwvjtzNsvjCzrqTDwFFgg6Tf+3SSNgMbJR03szfC3KuWAdHm7wFORX+6a8CpX5d0wcw+c1Cm1WoEw3z3+7jg9/JSn70D3PA5Hkkdx8xxBEo3eNMeutp0C8BSl8ZPcuCOpAxww1WY2aykJ4BXHZpaH5KT93lgysy+8bnLlOGv5EbQbYCZ2TRwKPHN0h2JazBoQiKVDdHncqSAUEJpaSSRYCUooQHfLbq5PM6cUDip2o4MEqzYgf3AODDr0lQNyQvY4f9/xsyWcjAhCxT2z/eAZxNNe07S48D11N5hkcED7AKP+eY7juLUZ+8Ci8DDwGGXfms1a0CQzu3BeDmTOwPMF26TTaveCJpZx1X0LPA18FAiGmeAUz53mdIfyAWEFiQdAp4DdjH4c/gHZvZbMIIp7UAOKCwf54F31u016FJqJX4HGCkorAGMX2MtpwYUNa7ZcGzKNcGAyHXtrjsNiCz1BHDEoezVFaBw+HkcmABOm9m7TSc8tTM9o28FvvSN9domJW0xs7dyvgPkDoq2XHoHfPMLbgj/K/C56N/PRwhyJI9AIHzGx/Ho2Vq3gLsdp+XnSDCjpwEeDyzM7DxwzDXAKjk+1U6U6XWk6VyDnEHR1ySdBLb2sCEB3wdfosk84KxBUTObiY5Dzy9LawIIheNQ5xIZRgZ41qDoqklp/z9DJB0DlLPoIlG6v3IyYCX3tpM7jeUWrdMjjQMzQFF0hgqw2ePor0kmFG5gd0cALNB0LWeNwO4oQzxka18OyUyezlpk7u2QBSrp4xVSZfeROlU23NHez0eFEWHRKZqvGXqlkrNcSpqTtLlOYla73q1mpaQ3gQ8r6fIvSroXOAF8F8X1c6TLT7AcbH1qhXT542b2Z510eevz1eeMe3zVmoEmW/zm0AZ+Ah5wO6VeYwrWZ7HUduBzlosWltzyqiFs0Y3W6bgA5oD9Zna5Lpy2ATLBdvpReDS6KcoGPLlQoBkYfQV4xswuNRZIiapHWpJekvTjEGqGZiUdlbRlEKtvKR4qPCN0L8vpcTsy8/8a8C1wwcz+GJYXGSczt2GoZbs29OLpBgunY2TaHWKhxtpp/wDsEzWotJamZQAAAABJRU5ErkJggg==",
    music = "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",
    user = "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",
    users = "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",
    globe = "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAJ4ElEQVR42u1bW6weVRX+1j9zzqGnhdJCL6YXagHLsa0iIAY1Fku51NQbkggWtVGBaBWNECHRBxUf8KEv+KDyAIkCMdwSLmlSoRCN0lZK5ECDSCm10B5O6YVewZ4zM58PXbuurO6Z/9L/P6dcdjKZ/5/Ze+29Lnvd9hrg/fbebjKSk5EUM2fNvw6XiPBdQQBFuKbzFCJSNDEuUYIUnSSIdAjxBABEJHfPewFMA3AigFmKZGhbABwA8JqI7I/B6wQxpAOIH1kkyZMBnA/gYgAfAzAHwFQAaQWY7QBeAvAcgNUA1ojIoJ3DE3bUG8kayZr5/0mSvyf5OuOtIJm5qyjpu5vkn0gudnMkxwvyqfl9Mck/OwRyksOKZK6IBgIMm6uIvMscrKdJXhkIQTJRfTEqiItZyFySDzkODyvCMe7nFZJRJi12zFMkF1gJHHGRN79/TPKA4XZm7lUIPkryWySXkryrDhHK4K4g2TOiWyJMRPIUkg+axWSG86EdinD+vySvjsD9LMnBCBEORebIjUSsIfkhvx07jfxckht0AcMRsd5I8jqSzzgOkuRVCqOLZKpXlz47XwlkRf41kt8mudYRgiSH9L6d5KKOEsEg/xGdkIbb4X6A5C9JjiG50Cw2vL9TYXRH4Hfr/UYzLiB6vb77PskBN2dm/i/pCBGMsjvLIJ+5hawhOdeMWWe4VJDcQXKyN5lOqSYqEf06xnJ4rPb7gNl6dkuE/pe2VScEbU9yIskXHPLh/jujjFIV5cKYQJK8tR53wjuSV0ek4OvO5N5s9IUlwm6SfW2zDmZRDzmOB0V1k9nTvUqw2x33h0nO0T7dZu/7q0uv8caJCjD+qow4wRD7SrOOwhBrg67l2PwEs+9/5JROrr+XlXiFO1z/u1uY+2ZHgIzkrEi/T5Hca5RmYNDtjWwFqbPvCeBMAM8C6DYhrKjPfhuAEwAUIeLTIGeZCW9rAFYCeFp/F/q8bD2i72cB+KaD8yiAZwycRAOobwD4sD6rAcg03rhMRFZVxQ9VBEhEJCe5EsBiALmL3ioZONK5BtcCQzYCOBvAobI8g9RB/kIAT5YgT33OCAd931wX1UyrlcBhRILSCC5BCr4nIr8lmYpI1igBgvg/AWCBETe2EF6zAyF7I+sIUvAqgLkA3tIcBT2VY9wvAJwH4EKdLDFiXXVV7etWr1Zg0uiJ0wBcrogftYWrPKZrzH4Kg28B8ICOyxycDMByHZdp/wLAFQA2mwU1w/VeAA8DOMWI9GoANyo8q9gS/X8OgDuMlBDANSTvqjt/sJkkTzKmLHhbO0mOrzP+D8787Qw2+xhM8XoH8x8NjOl3a8/KnKNaRPFA01inGu4LgJUislcdmZq7UgU8x8EbAJCpQ1Jr8upSmFsczNPUUapF4HYrE+9xijoBsCiGc61E9C4NGVnz7AEFXojIkUvNS6b+wHQHb0uwv3ZMI5fCLQC87JTfBACTbB8zJtO9/ojZhjA4wW+DWsR+AsC5BvEEwEEAaxV4WULyJL1se70NNn3AMadLpfNoxSFSKJP+DeAVp0TnkezxqXmb2REF0GtEOSiSDQB2aFwgVuwAJHqfCmCcM1HbbJ9mLgDhPuBMGwDM1HdpZFyXrmGtO3CZBmCG1wO1iPhPAzDZIbJexSyLiGumVB2KMOVt7TPU7BYIY1T6fMsq4IZxTxm8qBbkTO9bpCWinDp3Vkierdshi5jSDMBFhuI1M+6jEbPZqCdYmG1lzd5CkptK4IZn48y4wMwJpc6VCXsvd7H+u6GFCPFnPicRk4C0IsDBceIKo0W3PG0EWZZEV3mLwUvRBgKkbVoPm3GFPbBW0ktJEyF0s/qhLYchacQHeNUpnUT977+VJDSCDz5P/f7CBCX3AnihyTgATntPAfBdI1EJgL9omB6DG571AfiqU+abG8n89rks65GEZh3/u8+ly0hyeRtykgsi6fWvNDBuqVGAQaF/vkoJBq5uA7ALwCTz7gIdVEXxMRHlM1nHtWIGw5ipEcWWVsANzz5j8AqR6SbvDqfGjSTJmojsI7lRCRAmnA/gRBF5Uz1GOg+SJN/QpEOvWcxEEclIIpaNqcNB6NiJEf9iQN8xUoQR/n/C5Q4GTWDFetHgs6ZToQ7EOabkJdb2ANjvns1ogymc7vKMOYA3YnCVgdQkyFnu/YsictD0KS1UAoDHDOWCuHxZB4oLQKiEOajbp2zxLWx/CoAPui2wRzPSMbjhHOAyAD3OVD7eSDgckP27cjMxCH+R5BgVPTGnRlYqfOw+neS4gEwzl8niznYwBwHss2swW3FYxyw1BAtmeFVDzDCHIfeZU52gRa+NHWyasb9whxlDJGcfgwXoIbnNZYTur+jfbQ5lC5MR6tekjdR1F01KfJFuhcIEFJmK+d6SNUwAMNPZ3o0hI9ss/hra9pn5Rfd/WZ5hvFqNHu0b8og/FJHbYqnxqrR4TU9h5jsN/E5pQdR3q0LcFUuLl7nConv9FgD3Gd1Al20tIhLl3dSiznFYlScYg8USX0Sc2csVv9+IyM6mDkaMFAiAdZoie6cdjQHAThw+M3yz7GisKhgS1QU/UKvgBx8C0K8eoOXIWABnOEJsDSLYRBsH4PQKOMHDe1tTeONNv0Jxu0lEdpnDnpaPx1e4xEKuxUtfsKZIf08iuc9p7jtbmPsGM2c4+j4vcoYxj+QuE78Ei7XymCtFTNlKtxYp2sOGQonwJVMZ0uVMaCDAPpJTTLVJlQ8QzgRedCa1X9eSmHnONSU7tlBrkORUW8uINtQHnWFOi3JXynaDKY5ISS5yVaIk+ZNGSmR00Z+LRIDXO+SvIHnQlcmE/gvbXScUtsJCw5HcUf1ukhOMQ/IvIwUFyc31ylbMPE867u8lOQX/L8W51RVR2vrEaztVKRaSpksiJWrhvonk11w8bgudflVRJhc4e1WE+7/Wd5eY6rPcMcKW03WsVjAQYbEefMbq9UhylS623xFhiOSnjZSEA5OA/EyFmxtdM6Bb4o+RQklbp3jdSFWLpqZa9J+GG3mklndPpAZ4O8kLInBnG4LZqtP9rhLMi/zWjleJVuzVXv0ugM5kZRWV32Fvr9AKr4+T/KnW97GikjxWi/wIyekjinxJxfgSks+7xdYjAkuqwsvK5S3iW0l+Z9Q/ngh+gv4eQ3K5Fkr7U5nMKavCfSQxHBHzzD0P9v3nJCcZszuaLvfRHCA5luQyNWV5Re3/sG6FIfPVSNlx3Hot1pzSbq5Lmz+RS2zERXI+DhdaXYLDlVozGjyM2YrDZ/yrATwhIuucEs7b9fWYdPBbwcJlj3s0WXI6gJM1YLJcfEUTLS8D+I+IvBWxPvlx/dlcRWKlaDYaM2M7+vGkjMJns1LnxHfEP599v72X2/8A/L1WweXrwJsAAAAASUVORK5CYII=",
}
local imgCache = {}
local function b64decode(data)
    local A = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    local map = {}
    for i = 1, #A do map[A:sub(i, i)] = i - 1 end
    local out, bits, n = {}, 0, 0
    for c in data:gmatch("[%w%+/]") do
        bits = bits * 64 + map[c]
        n = n + 6
        if n >= 8 then
            n = n - 8
            out[#out + 1] = string.char(math.floor(bits / 2 ^ n) % 256)
            bits = bits % 2 ^ n
        end
    end
    return table.concat(out)
end
B64DECODE = b64decode
imgIcon = function(name)
    if imgCache[name] ~= nil then return imgCache[name] or nil end
    imgCache[name] = false
    local loadAsset = getcustomasset or getsynasset
    if not (IMG_ICONS[name] and loadAsset and writefile) then return nil end
    pcall(function()
        local file = "HeadlessHub_icon2_" .. name .. ".png"
        writefile(file, b64decode(IMG_ICONS[name]))
        imgCache[name] = loadAsset(file)
    end)
    return imgCache[name] or nil
end
end
local function makeIcon(name, parent, size, color)
    local holder = new("Frame", { Name = "Icon", AnchorPoint = Vector2.new(0.5, 0.5), Size = UDim2.fromOffset(22, 22), BackgroundTransparency = 1, Parent = parent })
    new("UIScale", { Scale = (size or 22) / 22, Parent = holder })
    local pic = imgIcon(name)
    if pic then
        local im = new("ImageLabel", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1,
            Image = pic, ImageColor3 = color or Theme.Icon, Parent = holder })
        im:SetAttribute("tint", true)
    else
        ICONS[name](holder)
    end
    if color then
        for _, d in ipairs(holder:GetDescendants()) do
            if d:IsA("UIStroke") then d.Color = color elseif d:GetAttribute("fill") then d.BackgroundColor3 = color end
        end
    end
    return holder
end
local function paint(holder, color, t)
    for _, d in ipairs(holder:GetDescendants()) do
        if d:IsA("UIStroke") then tw(d, t or 0.2, { Color = color })
        elseif d:GetAttribute("fill") then tw(d, t or 0.2, { BackgroundColor3 = color })
        elseif d:GetAttribute("tint") then tw(d, t or 0.2, { ImageColor3 = color }) end
    end
end

------------------------------------------------------------------ notifications
local notify
do
local ToastHolder = new("Frame", { AnchorPoint = Vector2.new(1, 1), Position = UDim2.new(1, -80, 1, -16), Size = UDim2.fromOffset(290, 400), -- (-80: clear of the right-side dock)
    BackgroundTransparency = 1, Parent = Gui }, {
    new("UIListLayout", { VerticalAlignment = Enum.VerticalAlignment.Bottom, Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder }),
})
local toastN = 0
local TextSvc = game:GetService("TextService")
notify = function(title, text, dur)
    toastN = toastN + 1
    title = tostring(title)
    do local lt = title:lower() play((title:find("⚠", 1, true) or lt:find("fail", 1, true) or lt:find("error", 1, true) or lt:find("denied", 1, true)) and "warn" or "notify") end
    if text ~= nil then text = tostring(text) end
    -- height follows the real text size, so long messages are never cut off
    local th = 14
    if text then
        pcall(function() th = math.clamp(TextSvc:GetTextSize(text, 12, Enum.Font.Gotham, Vector2.new(258, 1000)).Y, 14, 96) end)
    end
    local h = text and math.max(56, 30 + th + 12) or 42
    local wrap = new("Frame", { Size = UDim2.fromOffset(290, 0), BackgroundTransparency = 1, LayoutOrder = toastN, Parent = ToastHolder })
    local card = new("CanvasGroup", { Size = UDim2.fromOffset(290, h), Position = UDim2.fromOffset(330, 0), GroupTransparency = 1,
        BackgroundColor3 = Theme.Card, Parent = wrap }, { corner(14) })
    local pop = new("UIScale", { Scale = 0.94, Parent = card })
    innerBorder(card, 12, 0.2)
    local bar = new("Frame", { Size = UDim2.new(0, 3, 1, -18), Position = UDim2.fromOffset(9, 9), BackgroundColor3 = (toastN % 2 == 0) and Theme.Green or Theme.Accent, BorderSizePixel = 0, Parent = card }, { corner(2) })
    label(card, title, 14, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(22, text and 10 or 0), Size = UDim2.new(1, -32, 0, text and 18 or h), TextTruncate = Enum.TextTruncate.AtEnd })
    if text then
        label(card, text, 12, Theme.Sub, Enum.Font.Gotham, { Position = UDim2.fromOffset(22, 30), Size = UDim2.new(1, -32, 0, th), TextWrapped = true, TextYAlignment = Enum.TextYAlignment.Top })
    end
    local timer = new("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 0, 1, 0), Size = UDim2.new(1, 0, 0, 2), BackgroundColor3 = Theme.Accent, BackgroundTransparency = 0.4, BorderSizePixel = 0, Parent = card })
    -- click a notification to dismiss it
    local hit = new("TextButton", { Text = "", BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), ZIndex = 20, AutoButtonColor = false, Parent = card })
    local gone = false
    local function dismiss(fast)
        if gone then return end
        gone = true
        tw(card, 0.35, { Position = UDim2.fromOffset(330, 0) }, Enum.EasingStyle.Quint, Enum.EasingDirection.In)
        tw(card, 0.3, { GroupTransparency = 1 })
        task.wait(0.2)
        tw(wrap, 0.3, { Size = UDim2.fromOffset(290, 0) })
        task.wait(0.32)
        wrap:Destroy()
    end
    hit.MouseEnter:Connect(function() tw(pop, 0.18, { Scale = 1.02 }) end)
    hit.MouseLeave:Connect(function() tw(pop, 0.2, { Scale = 1 }) end)
    hit.MouseButton1Click:Connect(function() play("close") task.spawn(dismiss) end)
    tw(wrap, 0.3, { Size = UDim2.fromOffset(290, h) })
    tw(card, 0.5, { Position = UDim2.fromOffset(0, 0) })
    tw(card, 0.3, { GroupTransparency = 0 })
    tw(pop, 0.5, { Scale = 1 }, Enum.EasingStyle.Back)
    dur = dur or 3.2
    tw(timer, dur, { Size = UDim2.new(0, 0, 0, 2) }, Enum.EasingStyle.Linear)
    task.delay(dur, function() dismiss() end)
end

end
------------------------------------------------------------------ active effects bar
-- everything you turn on shows up here as a pill; tap a pill to stop it
local Active = {}
local Registry = { hub = {} } -- searchable settings + hub users (read by search & player rows)
do
    local Tray = new("Frame", { Name = "ActiveTray", AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -18), Size = UDim2.fromOffset(0, 32),
        AutomaticSize = Enum.AutomaticSize.X, BackgroundTransparency = 1, ZIndex = 15, Parent = Gui }, {
        new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder,
            VerticalAlignment = Enum.VerticalAlignment.Center }) })
    local items, order, tipped = {}, 0, false
    local stopAllPill
    local function mkPill(text, danger)
        local p = new("TextButton", { Text = "", AutoButtonColor = false, Size = UDim2.fromOffset(0, 30), AutomaticSize = Enum.AutomaticSize.X,
            BackgroundColor3 = danger and Theme.Bad or Theme.Bar, ZIndex = 15, Parent = Tray }, {
            corner(15), stroke(danger and Theme.Bad or Theme.Stroke, 1, 0.1),
            new("UIPadding", { PaddingLeft = UDim.new(0, 11), PaddingRight = UDim.new(0, 4) }),
            new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, VerticalAlignment = Enum.VerticalAlignment.Center, Padding = UDim.new(0, 7), SortOrder = Enum.SortOrder.LayoutOrder }),
        })
        local sc = new("UIScale", { Name = "Pop", Scale = 0, Parent = p })
        local dot = new("Frame", { Size = UDim2.fromOffset(8, 8), BackgroundColor3 = danger and Color3.new(1, 1, 1) or Theme.Accent, LayoutOrder = 1, ZIndex = 16, Parent = p },
            { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        local lbl = new("TextLabel", { BackgroundTransparency = 1, Size = UDim2.fromOffset(0, 30), AutomaticSize = Enum.AutomaticSize.X, Text = text,
            TextColor3 = Color3.new(1, 1, 1), TextSize = 12, Font = Enum.Font.GothamBold, LayoutOrder = 2, ZIndex = 16, Parent = p })
        local x = new("Frame", { Size = UDim2.fromOffset(22, 22), BackgroundColor3 = danger and Color3.fromRGB(150, 40, 50) or Theme.Card2, LayoutOrder = 3, ZIndex = 16, Parent = p },
            { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        local xi = makeIcon("close", x, 10, Color3.fromRGB(220, 220, 228))
        xi.Position = UDim2.fromScale(0.5, 0.5)
        for _, d in ipairs(xi:GetDescendants()) do if d:IsA("GuiObject") then d.ZIndex = 17 end end
        p.MouseEnter:Connect(function() play("hover") tw(x, 0.15, { BackgroundColor3 = Theme.Bad }) tw(sc, 0.2, { Scale = 1.06 }, Enum.EasingStyle.Back) end)
        p.MouseLeave:Connect(function() tw(x, 0.2, { BackgroundColor3 = danger and Color3.fromRGB(150, 40, 50) or Theme.Card2 }) tw(sc, 0.2, { Scale = 1 }) end)
        tw(sc, 0.45, { Scale = 1 }, Enum.EasingStyle.Back)
        return p, lbl, dot, sc
    end
    local function count() local n = 0 for _ in pairs(items) do n = n + 1 end return n end
    local function refreshStopAll()
        if count() >= 2 then
            if not stopAllPill then
                stopAllPill = mkPill("Stop all", true)
                stopAllPill.LayoutOrder = 1e6
                stopAllPill.MouseButton1Click:Connect(function()
                    play("off")
                    local copyT = {}
                    for id, it in pairs(items) do copyT[id] = it end
                    for id, it in pairs(copyT) do Active.remove(id) if it.stop then pcall(it.stop) end end
                    notify("Stopped everything")
                end)
            end
        elseif stopAllPill then
            local p = stopAllPill
            stopAllPill = nil
            tw(p.Pop, 0.2, { Scale = 0 })
            task.delay(0.21, function() p:Destroy() end)
        end
    end
    function Active.add(id, text, stop)
        local it = items[id]
        if it then it.lbl.Text = text it.stop = stop return end
        order = order + 1
        local p, lbl, dot, sc = mkPill(text)
        p.LayoutOrder = order
        it = { p = p, lbl = lbl, dot = dot, sc = sc, stop = stop }
        items[id] = it
        p.MouseButton1Click:Connect(function()
            if items[id] ~= it then return end
            play("off")
            local f = it.stop
            Active.remove(id)
            if f then pcall(f) end
        end)
        refreshStopAll()
        if not tipped then
            tipped = true
            task.delay(0.5, function() notify("Tip", "Everything you turn on shows up in the bar at the top. Tap it to stop.", 5) end)
        end
    end
    function Active.remove(id)
        local it = items[id]
        if not it then return end
        items[id] = nil
        tw(it.sc, 0.22, { Scale = 0 })
        task.delay(0.23, function() it.p:Destroy() end)
        refreshStopAll()
    end
    onAccent(function(a) for _, it in pairs(items) do it.dot.BackgroundColor3 = a end end)
    bind(RunService.RenderStepped, function()
        local t = (math.sin(tick() * 4) + 1) / 2
        for _, it in pairs(items) do it.dot.BackgroundTransparency = t * 0.6 end
    end)
end

------------------------------------------------------------------ components
local Toggles = {}

local function card(parent, h, order)
    return new("TextButton", { Text = "", AutoButtonColor = false, Size = UDim2.new(1, 0, 0, h), BackgroundColor3 = Theme.Card,
        LayoutOrder = order or nextO(), Parent = parent }, { corner(12), stroke(Theme.Stroke, 1, 0.35) })
end
local function hoverable(c, base, hov)
    base = base or Theme.Card
    hov = hov or Theme.Card2
    c.MouseEnter:Connect(function() play("hover") tw(c, 0.18, { BackgroundColor3 = hov }) end)
    c.MouseLeave:Connect(function() tw(c, 0.25, { BackgroundColor3 = base }) end)
end
local function ripple(c, x, y)
    local r = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(x - c.AbsolutePosition.X + Gui.AbsolutePosition.X, y - c.AbsolutePosition.Y + Gui.AbsolutePosition.Y),
        Size = UDim2.fromOffset(0, 0), BackgroundColor3 = Theme.Accent, BackgroundTransparency = 0.7, ZIndex = 5, Parent = c },
        { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
    local s = math.max(c.AbsoluteSize.X, c.AbsoluteSize.Y) * 2.2
    tw(r, 0.55, { Size = UDim2.fromOffset(s, s), BackgroundTransparency = 1 })
    task.delay(0.56, function() r:Destroy() end)
end
local function press(c)
    local sc = c:FindFirstChild("PressScale") or new("UIScale", { Name = "PressScale", Parent = c })
    tw(sc, 0.06, { Scale = 0.94 }, Enum.EasingStyle.Quad)
    task.delay(0.06, function() tw(sc, 0.55, { Scale = 1 }, Enum.EasingStyle.Elastic) end)
end

local function section(parent, text)
    local f = new("Frame", { Size = UDim2.new(1, 0, 0, 22), BackgroundTransparency = 1, LayoutOrder = nextO(), Parent = parent })
    return label(f, text, 11, Theme.Sub, Enum.Font.GothamBold, { Position = UDim2.fromOffset(4, 6), Size = UDim2.new(1, -8, 0, 14) })
end

-- toggle{parent, id, text, desc, default, cb, swatch}
local function toggle(o)
    local h = o.desc and 58 or 46
    local c = card(o.parent, h)
    hoverable(c)
    Registry[#Registry + 1] = { card = c, text = o.text, desc = o.desc or "Toggle" }
    local tx = 14
    if o.swatch then
        tx = 54
        new("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 12, 0.5, 0), Size = UDim2.fromOffset(30, 30),
            BackgroundColor3 = Color3.new(1, 1, 1), Parent = c }, { corner(9), new("UIGradient", { Color = o.swatch, Rotation = 45 }) })
    end
    local rw = o.id and 112 or 66
    label(c, o.text, 14, Theme.Text, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(tx, o.desc and 11 or 0), Size = UDim2.new(1, -tx - rw, 0, o.desc and 18 or h) })
    if o.desc then
        label(c, o.desc, 12, Theme.Sub, Enum.Font.Gotham, { Position = UDim2.fromOffset(tx, 31), Size = UDim2.new(1, -tx - rw, 0, 16), TextTruncate = Enum.TextTruncate.AtEnd })
    end
    if o.id then -- keybind chip: tap it, then press any key
        local chip = new("TextButton", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -66, 0.5, 0), Size = UDim2.fromOffset(40, 22), BackgroundColor3 = Theme.Card2,
            AutoButtonColor = false, Text = "", TextSize = 10, Font = Enum.Font.GothamBold, TextColor3 = Theme.Sub, Parent = c }, { corner(7) })
        local function refreshChip()
            local k = Saved.binds and Saved.binds[o.id]
            chip.Text = k and (#k > 5 and k:sub(1, 5) or k) or "KEY"
            chip.TextColor3 = k and Theme.Accent or Theme.Sub
            chip.TextTransparency = k and 0 or 0.55
        end
        Registry.chips = Registry.chips or {}
        Registry.chips[o.id] = refreshChip
        refreshChip()
        chip.MouseEnter:Connect(function() play("hover") tw(chip, 0.15, { TextTransparency = 0, BackgroundColor3 = Theme.Stroke }) end)
        chip.MouseLeave:Connect(function() tw(chip, 0.2, { BackgroundColor3 = Theme.Card2 }) refreshChip() end)
        chip.MouseButton1Click:Connect(function()
            play("click")
            Registry.bindWaiting = { id = o.id, text = o.text }
            chip.Text = "..."
            chip.TextTransparency = 0
            notify("Press a key", "for " .. o.text .. " · Backspace removes the bind", 4)
        end)
    end
    local track = new("Frame", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -14, 0.5, 0), Size = UDim2.fromOffset(44, 24),
        BackgroundColor3 = Theme.Card2, Parent = c }, { corner(12), stroke(Theme.Stroke, 1, 0.2) })
    local knob = new("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 3, 0.5, 0), Size = UDim2.fromOffset(18, 18),
        BackgroundColor3 = Color3.fromRGB(185, 185, 195), Parent = track }, { corner(9) })
    local obj = { Value = false }
    local tstroke = track:FindFirstChildOfClass("UIStroke")
    local function visual(t)
        tw(track, t, { BackgroundColor3 = obj.Value and Theme.Accent or Theme.Card2 })
        if tstroke then tw(tstroke, t, { Color = obj.Value and Theme.Accent or Theme.Stroke, Transparency = obj.Value and 0.55 or 0.2 }) end
        tw(knob, t, { Position = obj.Value and UDim2.new(1, -21, 0.5, 0) or UDim2.new(0, 3, 0.5, 0),
            BackgroundColor3 = obj.Value and Color3.new(1, 1, 1) or Color3.fromRGB(185, 185, 195) })
    end
    function obj:Set(v, silent)
        v = not not v
        if v == obj.Value then return end
        obj.Value = v
        visual(0.3)
        if o.id then
            if v then Active.add("t_" .. o.id, o.text, function() obj:Set(false) end) else Active.remove("t_" .. o.id) end
            if not o.noRemember and Registry.loaded then
                Saved.on = Saved.on or {}
                Saved.on[o.id] = v or nil
                save()
            end
        end
        if not silent and o.cb then task.spawn(o.cb, v) end
    end
    c.MouseButton1Click:Connect(function()
        play(obj.Value and "off" or "on")
        press(c)
        tw(knob, 0.1, { Size = UDim2.fromOffset(23, 18) })
        task.delay(0.1, function() tw(knob, 0.25, { Size = UDim2.fromOffset(18, 18) }) end)
        obj:Set(not obj.Value)
    end)
    onAccent(function(a) if obj.Value then track.BackgroundColor3 = a if tstroke then tstroke.Color = a end end end)
    if o.id then Toggles[o.id] = obj end
    if o.default then obj:Set(true, o.silentDefault) end
    obj.Card = c
    return obj
end

local function slider(parent, text, min, max, default, step, suffix, cb, fmt)
    local c = card(parent, 60)
    hoverable(c)
    Registry[#Registry + 1] = { card = c, text = text, desc = "Slider · " .. min .. " to " .. max }
    label(c, text, 14, Theme.Text, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(14, 9), Size = UDim2.new(1, -110, 0, 20) })
    local val = label(c, "", 13, Theme.Sub, Enum.Font.GothamMedium, { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -14, 0, 9),
        Size = UDim2.fromOffset(100, 20), TextXAlignment = Enum.TextXAlignment.Right })
    local bar = new("Frame", { Position = UDim2.new(0, 14, 0, 40), Size = UDim2.new(1, -28, 0, 6), BackgroundColor3 = Theme.Card2, Parent = c }, { corner(3) })
    local fill = new("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = Theme.Accent, BorderSizePixel = 0, Parent = bar }, { corner(3) })
    onAccent(function(a) fill.BackgroundColor3 = a end)
    local knob = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0, 0.5), Size = UDim2.fromOffset(14, 14),
        BackgroundColor3 = Color3.new(1, 1, 1), ZIndex = 2, Parent = bar }, { corner(7) })
    local hit = new("TextButton", { Text = "", BackgroundTransparency = 1, Position = UDim2.new(0, -6, 0, -12), Size = UDim2.new(1, 12, 1, 24), ZIndex = 3, Parent = bar })
    local obj = { Value = default }
    local function setV(v, fire, instant)
        v = math.clamp(v, min, max)
        if step then v = math.floor((v - min) / step + 0.5) * step + min end
        v = math.clamp(v, min, max)
        local changed = v ~= obj.Value
        obj.Value = v
        local a = (v - min) / (max - min)
        local t = instant and 0 or 0.12
        tw(fill, t, { Size = UDim2.fromScale(a, 1) })
        tw(knob, t, { Position = UDim2.fromScale(a, 0.5) })
        if fmt then val.Text = fmt(v)
        elseif step and step < 1 then val.Text = string.format("%.1f", v) .. (suffix or "")
        else val.Text = tostring(math.floor(v + 0.5)) .. (suffix or "") end
        if fire and cb and changed then cb(v) end
    end
    local dragging = false
    local function fromX(x)
        local rel = (x - bar.AbsolutePosition.X) / math.max(bar.AbsoluteSize.X, 1)
        local before = obj.Value
        setV(min + (max - min) * rel, true)
        if obj.Value ~= before then play("slide") end
    end
    hit.MouseEnter:Connect(function() if not dragging then play("hover") tw(knob, 0.18, { Size = UDim2.fromOffset(17, 17) }, Enum.EasingStyle.Back) end end)
    hit.MouseLeave:Connect(function() if not dragging then tw(knob, 0.2, { Size = UDim2.fromOffset(14, 14) }) end end)
    hit.InputBegan:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            play("click")
            tw(knob, 0.15, { Size = UDim2.fromOffset(18, 18) })
            fromX(i.Position.X)
        end
    end)
    bind(UIS.InputChanged, function(i)
        if dragging and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then fromX(i.Position.X) end
    end)
    bind(UIS.InputEnded, function(i)
        if dragging and (i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch) then
            dragging = false
            tw(knob, 0.2, { Size = UDim2.fromOffset(14, 14) }, Enum.EasingStyle.Back)
        end
    end)
    function obj:Set(v, fire) setV(v, fire, false) end
    obj.Value = nil
    setV(default, false, true)
    return obj
end

local function button(parent, text, desc, cb, iconName)
    local h = desc and 54 or 44
    local c = card(parent, h)
    c.ClipsDescendants = true
    hoverable(c)
    Registry[#Registry + 1] = { card = c, text = text, desc = desc or "Button" }
    local tx = 14
    if iconName then
        tx = 50
        local ib = new("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 10, 0.5, 0), Size = UDim2.fromOffset(30, 30), BackgroundColor3 = Theme.Accent,
            BackgroundTransparency = 0.82, Parent = c }, { corner(9) })
        onAccent(function(a) ib.BackgroundColor3 = a end)
        local ic = makeIcon(iconName, ib, 17)
        ic.Position = UDim2.fromScale(0.5, 0.5)
        onAccent(function(a) paint(ic, a, 0) end)
    end
    label(c, text, 14, Theme.Text, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(tx, desc and 10 or 0), Size = UDim2.new(1, -tx - 40, 0, desc and 18 or h) })
    if desc then label(c, desc, 12, Theme.Sub, Enum.Font.Gotham, { Position = UDim2.fromOffset(tx, 30), Size = UDim2.new(1, -tx - 40, 0, 16), TextTruncate = Enum.TextTruncate.AtEnd }) end
    local arrow = makeIcon("chev", c, 14, Theme.Sub)
    arrow.Position = UDim2.new(1, -20, 0.5, 0)
    c.MouseEnter:Connect(function() tw(arrow, 0.2, { Position = UDim2.new(1, -16, 0.5, 0) }) paint(arrow, Theme.Text) end)
    c.MouseLeave:Connect(function() tw(arrow, 0.2, { Position = UDim2.new(1, -20, 0.5, 0) }) paint(arrow, Theme.Sub) end)
    c.MouseButton1Click:Connect(function()
        play("click")
        press(c)
        local m = UIS:GetMouseLocation()
        ripple(c, m.X, m.Y)
        if cb then task.spawn(cb, c) end
    end)
    return c
end

local function inputBox(parent, placeholder, order)
    local c = new("Frame", { Size = UDim2.new(1, 0, 0, 42), BackgroundColor3 = Theme.Card, LayoutOrder = order or nextO(), Parent = parent }, { corner(12) })
    local st = stroke(Theme.Stroke, 1, 0.2)
    st.Parent = c
    local ic = makeIcon("search", c, 16, Theme.Sub)
    ic.Position = UDim2.fromOffset(20, 21)
    local tb = new("TextBox", { BackgroundTransparency = 1, Position = UDim2.fromOffset(36, 0), Size = UDim2.new(1, -46, 1, 0), Font = Enum.Font.GothamMedium,
        TextSize = 14, Text = "", PlaceholderText = placeholder, PlaceholderColor3 = Theme.Sub, TextColor3 = Theme.Text,
        TextXAlignment = Enum.TextXAlignment.Left, ClearTextOnFocus = false, Parent = c })
    tb.Focused:Connect(function() play("click") tw(st, 0.2, { Color = Theme.Accent, Thickness = 1.6, Transparency = 0 }) paint(ic, Theme.Accent) end)
    do
        local icS = ic:FindFirstChildOfClass("UIScale")
        local icBase = icS and icS.Scale or 1
        local lastLen = 0
        tb:GetPropertyChangedSignal("Text"):Connect(function()
            local len = #tb.Text
            if tb:IsFocused() and len ~= lastLen then
                play("type")
                if icS then icS.Scale = icBase * 1.25 tw(icS, 0.18, { Scale = icBase }) end
            end
            lastLen = len
        end)
    end
    tb.FocusLost:Connect(function() tw(st, 0.25, { Color = Theme.Stroke, Thickness = 1, Transparency = 0.2 }) paint(ic, Theme.Sub) end)
    c.MouseEnter:Connect(function() play("hover") tw(c, 0.18, { BackgroundColor3 = Theme.Card2 }) end)
    c.MouseLeave:Connect(function() tw(c, 0.25, { BackgroundColor3 = Theme.Card }) end)
    return tb, c
end

local function pill(parent, text, xOff, w, color, cb)
    local b = new("TextButton", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, xOff, 0.5, 0), Size = UDim2.fromOffset(w, 28),
        BackgroundColor3 = color, Text = text, TextColor3 = Color3.new(1, 1, 1), Font = Enum.Font.GothamBold, TextSize = 12,
        AutoButtonColor = false, Parent = parent }, { corner(9) })
    local sc = new("UIScale", { Parent = b })
    b.MouseEnter:Connect(function() play("hover") tw(sc, 0.18, { Scale = 1.07 }) end)
    b.MouseLeave:Connect(function() tw(sc, 0.2, { Scale = 1 }) end)
    b.MouseButton1Click:Connect(function()
        play("click")
        tw(sc, 0.07, { Scale = 0.92 })
        task.delay(0.07, function() tw(sc, 0.3, { Scale = 1 }, Enum.EasingStyle.Back) end)
        if cb then task.spawn(cb, b) end
    end)
    return b
end

local headshot
do
local thumbCache = {}
headshot = function(img, userId)
    if thumbCache[userId] then img.Image = thumbCache[userId] return end
    task.spawn(function()
        local ok, res = pcall(function() return Players:GetUserThumbnailAsync(userId, Enum.ThumbnailType.HeadShot, Enum.ThumbnailSize.Size420x420) end)
        if ok then thumbCache[userId] = res if img.Parent then img.Image = res end end
    end)
end
end
local function playerRow(parent, plr, order, reserve, animDelay)
    local r = new("Frame", { Size = UDim2.new(1, 0, 0, 52), BackgroundColor3 = Theme.Card, LayoutOrder = order, ClipsDescendants = true, Parent = parent },
        { corner(12), stroke(Theme.Stroke, 1, 0.35) })
    local av = new("ImageLabel", { Position = UDim2.fromOffset(9, 9), Size = UDim2.fromOffset(34, 34), BackgroundColor3 = Theme.Card2, Parent = r }, { corner(17) })
    if Registry.hub[plr.UserId] then
        new("TextLabel", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(26, 43), Size = UDim2.fromOffset(28, 13), BackgroundColor3 = Theme.Accent,
            Text = "HUB", TextColor3 = Color3.new(1, 1, 1), TextSize = 8, Font = Enum.Font.GothamBlack, ZIndex = 3, Parent = r },
            { corner(6), new("UIStroke", { Color = Theme.Card, Thickness = 1.5, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }) })
    end
    headshot(av, plr.UserId)
    label(r, plr.DisplayName, 14, Theme.Text, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(52, 9), Size = UDim2.new(1, -60 - reserve, 0, 18), TextTruncate = Enum.TextTruncate.AtEnd })
    local idB = new("TextButton", { Text = "@" .. plr.Name .. "  ·  ID " .. plr.UserId, AutoButtonColor = false, BackgroundTransparency = 1, Position = UDim2.fromOffset(52, 27),
        Size = UDim2.new(1, -60 - reserve, 0, 16), Font = Enum.Font.Gotham, TextSize = 12, TextColor3 = Theme.Sub, TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd, ZIndex = 3, Parent = r })
    idB.MouseEnter:Connect(function() tw(idB, 0.15, { TextColor3 = Theme.Accent }) idB.Text = "@" .. plr.Name .. "  ·  ID " .. plr.UserId .. "  · click to copy" end)
    idB.MouseLeave:Connect(function() tw(idB, 0.2, { TextColor3 = Theme.Sub }) idB.Text = "@" .. plr.Name .. "  ·  ID " .. plr.UserId end)
    idB.MouseButton1Click:Connect(function() play("click") copy(tostring(plr.UserId)) notify("User ID copied", plr.DisplayName .. " · " .. plr.UserId) end)
    r.MouseEnter:Connect(function() tw(r, 0.18, { BackgroundColor3 = Theme.Card2 }) end)
    r.MouseLeave:Connect(function() tw(r, 0.25, { BackgroundColor3 = Theme.Card }) end)
    local open = new("TextButton", { Text = "", BackgroundTransparency = 1, Size = UDim2.new(1, -reserve - 20, 1, 0), ZIndex = 2, Parent = r })
    open.MouseButton1Click:Connect(function() if Registry.openProfile then play("click") Registry.openProfile(plr) end end)
    if animDelay then
        r.Size = UDim2.new(1, 0, 0, 0)
        task.delay(animDelay, function() if r.Parent then tw(r, 0.4, { Size = UDim2.new(1, 0, 0, 52) }) end end)
    end
    return r
end
local function emptyLabel(parent, text)
    local f = new("Frame", { Size = UDim2.new(1, 0, 0, 60), BackgroundTransparency = 1, LayoutOrder = 99999, Visible = false, Parent = parent })
    label(f, text, 13, Theme.Sub, Enum.Font.GothamMedium, { Size = UDim2.fromScale(1, 1), TextXAlignment = Enum.TextXAlignment.Center })
    return f
end
local function listFrame(parent, pad)
    return new("Frame", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, LayoutOrder = nextO(), Parent = parent },
        { new("UIListLayout", { Padding = UDim.new(0, pad or 6), SortOrder = Enum.SortOrder.LayoutOrder }) })
end

local function draggable(handle, frame)
    local dragging, start, startPos
    handle.InputBegan:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
            dragging, start, startPos = true, i.Position, frame.Position
            local c
            c = i.Changed:Connect(function()
                if i.UserInputState == Enum.UserInputState.End then dragging = false c:Disconnect() end
            end)
        end
    end)
    bind(UIS.InputChanged, function(i)
        if dragging and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
            local d = i.Position - start
            tw(frame, 0.09, { Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y) }, Enum.EasingStyle.Quad)
        end
    end)
end

------------------------------------------------------------------ FEATURES
local Stat = { fps = 60, frames = 0, t = 0 }
bind(RunService.RenderStepped, function(dt)
    Stat.frames = Stat.frames + 1
    Stat.t = Stat.t + dt
    if Stat.t >= 1 then Stat.fps = Stat.frames Stat.frames = 0 Stat.t = 0 end
end)
local function getPing()
    local ok, v = pcall(function() return LP:GetNetworkPing() * 2000 end)
    return ok and math.floor(v + 0.5) or 0
end

-- Noclip
local noclipped = {}
local function restoreClip() for p in pairs(noclipped) do if p.Parent then p.CanCollide = true end end noclipped = {} end
bind(RunService.Stepped, function()
    if not (State.Noclip and (not State.NoclipHold or State.NoclipHeld)) then if next(noclipped) then restoreClip() end return end
    local ch = LP.Character
    if not ch then return end
    for _, p in ipairs(ch:GetDescendants()) do
        if p:IsA("BasePart") and p.CanCollide then noclipped[p] = true p.CanCollide = false end
    end
end)
local function setNoclip(v)
    State.Noclip = v
    if not v then
        for p in pairs(noclipped) do if p.Parent then p.CanCollide = true end end
        noclipped = {}
    end
end

-- Fly
local Fly = { vel = Vector3.new() }
local function stopFly()
    if Fly.bv then Fly.bv:Destroy() Fly.bv = nil end
    if Fly.bg then Fly.bg:Destroy() Fly.bg = nil end
    local h = getHum()
    if h then h.PlatformStand = false end
end
local function startFly()
    local root, hum = getRoot(), getHum()
    if not root or not hum then return end
    stopFly()
    Fly.vel = Vector3.new()
    Fly.bv = new("BodyVelocity", { MaxForce = Vector3.new(9e9, 9e9, 9e9), Velocity = Vector3.new(), P = 1e4, Parent = root })
    Fly.bg = new("BodyGyro", { MaxTorque = Vector3.new(9e9, 9e9, 9e9), P = 3e4, D = 600, CFrame = root.CFrame, Parent = root })
    hum.PlatformStand = true
end
bind(RunService.RenderStepped, function(dt)
    if not (State.Fly and Fly.bv and Fly.bv.Parent) then return end
    local hum, cam = getHum(), workspace.CurrentCamera
    local md = hum and hum.MoveDirection or Vector3.new()
    local look = cam.CFrame.LookVector
    local flat = Vector3.new(look.X, 0, look.Z)
    local dir = Vector3.new()
    if flat.Magnitude > 0.01 and md.Magnitude > 0 then
        flat = flat.Unit
        local right = Vector3.new(-flat.Z, 0, flat.X)
        dir = look * md:Dot(flat) + cam.CFrame.RightVector * md:Dot(right)
    end
    if not UIS:GetFocusedTextBox() then
        if UIS:IsKeyDown(Enum.KeyCode.Space) or UIS:IsKeyDown(Enum.KeyCode.E) or State.flyUp then dir = dir + Vector3.new(0, 1, 0) end
        if UIS:IsKeyDown(Enum.KeyCode.LeftControl) or UIS:IsKeyDown(Enum.KeyCode.Q) or State.flyDown then dir = dir - Vector3.new(0, 1, 0) end
    end
    if dir.Magnitude > 1 then dir = dir.Unit end
    Fly.vel = Fly.vel:Lerp(dir * State.FlySpeed, math.clamp(dt * (State.FlySmooth == false and 40 or 7), 0, 1))
    Fly.bv.Velocity = Fly.vel
    local tilt = CFrame.Angles(math.rad(-math.clamp(Fly.vel.Magnitude / math.max(State.FlySpeed, 1), 0, 1) * (State.FlyTilt == false and 0 or 12)), 0, 0)
    Fly.bg.CFrame = cam.CFrame * tilt
end)
local function setFly(v)
    State.Fly = v
    if v then startFly() else stopFly() end
end

-- Click TP
local ClickTool
local function removeClickTool() if ClickTool then ClickTool:Destroy() ClickTool = nil end end
local function tpEffect(pos)
    local ring = new("Part", { Anchored = true, CanCollide = false, CanQuery = false, CanTouch = false, CastShadow = false, Material = Enum.Material.Neon,
        Color = Theme.Accent, Shape = Enum.PartType.Cylinder, Size = Vector3.new(0.2, 2, 2), Transparency = 0.2,
        CFrame = CFrame.new(pos) * CFrame.Angles(0, 0, math.rad(90)), Parent = workspace.CurrentCamera })
    tw(ring, 0.5, { Size = Vector3.new(0.2, 9, 9), Transparency = 1 })
    task.delay(0.55, function() ring:Destroy() end)
end
local function giveClickTool()
    removeClickTool()
    ClickTool = new("Tool", { Name = "Click TP", RequiresHandle = false, CanBeDropped = false, ToolTip = "Click to teleport" })
    ClickTool.Activated:Connect(function()
        local root = getRoot()
        local hit = Mouse.Hit
        if not root or not hit then return end
        local pos = hit.Position + Vector3.new(0, 3, 0)
        local lv = root.CFrame.LookVector
        local cf = CFrame.new(pos, pos + Vector3.new(lv.X, 0, lv.Z + 1e-3))
        tpEffect(hit.Position + Vector3.new(0, 0.1, 0))
        TweenService:Create(root, TweenInfo.new(0.16, Enum.EasingStyle.Quad), { CFrame = cf }):Play()
    end)
    ClickTool.Parent = LP:WaitForChild("Backpack")
end
local function setClickTP(v)
    State.ClickTP = v
    if v then giveClickTool() else removeClickTool() end
end

-- Inf jump / anti afk
bind(UIS.JumpRequest, function()
    if State.InfJump then local h = getHum() if h then h:ChangeState(Enum.HumanoidStateType.Jumping) end end
end)
bind(LP.Idled, function()
    if State.AntiAFK then
        pcall(function()
            local vu = game:GetService("VirtualUser")
            vu:CaptureController()
            vu:ClickButton2(Vector2.new())
        end)
    end
end)

-- Player stats (walkspeed etc)
local DefaultGravity = workspace.Gravity
bind(RunService.Heartbeat, function()
    local h = getHum()
    if not h then return end
    if State.WS and h.WalkSpeed ~= State.WS then h.WalkSpeed = State.WS end
    if State.JP then
        h.UseJumpPower = true
        if h.JumpPower ~= State.JP then h.JumpPower = State.JP end
    end
    if State.Grav and workspace.Gravity ~= State.Grav then workspace.Gravity = State.Grav end
    if State.FOV and workspace.CurrentCamera.FieldOfView ~= State.FOV then workspace.CurrentCamera.FieldOfView = State.FOV end
end)

-- Teleport / spectate
local function tpTo(plr)
    local root = getRoot()
    local tr = plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
    if not root or not tr then notify("Can't teleport", plr.DisplayName .. " has no character right now.") return end
    State.LastPos = root.CFrame
    root.CFrame = tr.CFrame * CFrame.new(0, 0, 3)
    tpEffect(tr.Position - Vector3.new(0, 2.9, 0))
    notify("Teleported", "to " .. plr.DisplayName)
end
local Spectating
local function spectate(plr)
    local h = plr and plr.Character and plr.Character:FindFirstChildOfClass("Humanoid")
    if plr and h then
        Spectating = plr
        workspace.CurrentCamera.CameraSubject = h
        notify("Spectating", plr.DisplayName .. " · tap the side bar to stop")
        Active.add("spectate", "Viewing " .. plr.DisplayName, function() spectate(nil) end)
    else
        Active.remove("spectate")
        Spectating = nil
        local mh = getHum()
        if mh then workspace.CurrentCamera.CameraSubject = mh end
    end
end

-- Hide / unhide (client side only)
local Hidden = {}
function State.updHidden()
    local n = 0
    for _ in pairs(Hidden) do n = n + 1 end
    State.HiddenCount = n
    if State.onHiddenChanged then task.defer(function() pcall(State.onHiddenChanged) end) end
end
local function hideObj(d, on, rec)
    pcall(function()
        if d:IsA("BasePart") or d:IsA("Decal") then
            d.LocalTransparencyModifier = on and 1 or 0
        elseif d:IsA("Sound") or d:IsA("AudioPlayer") or d:IsA("AudioDeviceInput") then
            if on then
                if rec.snd[d] == nil then rec.snd[d] = d.Volume end
                d.Volume = 0
            elseif rec.snd[d] then d.Volume = rec.snd[d] end
        elseif d:IsA("BillboardGui") or d:IsA("SurfaceGui") or d:IsA("ParticleEmitter") or d:IsA("Trail") or d:IsA("Beam") or d:IsA("Light") then
            if on then
                if rec.en[d] == nil then rec.en[d] = d.Enabled end
                d.Enabled = false
            elseif rec.en[d] ~= nil then d.Enabled = rec.en[d] end
        elseif d:IsA("Humanoid") then
            if on then
                if rec.disp == nil then rec.disp = d.DisplayDistanceType end
                d.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
            elseif rec.disp then d.DisplayDistanceType = rec.disp end
        end
    end)
end
local function hookHiddenChar(rec, ch)
    if rec.dconn then rec.dconn:Disconnect() end
    rec.snd, rec.en, rec.disp = {}, {}, nil
    rec.dconn = ch.DescendantAdded:Connect(function(d) task.defer(hideObj, d, true, rec) end)
    for _, d in ipairs(ch:GetDescendants()) do hideObj(d, true, rec) end
end
local function hidePlayer(plr, quiet)
    if Hidden[plr] then if not quiet then notify("Already hidden", plr.DisplayName .. " is already hidden.") end return end
    local rec = { snd = {}, en = {} }
    Hidden[plr] = rec
    State.updHidden()
    if plr.Character then hookHiddenChar(rec, plr.Character) end
    -- voice chat: new audio API (AudioDeviceInput lives on the Player) + classic voice
    rec.prec = { snd = {}, en = {} }
    for _, d in ipairs(plr:GetDescendants()) do hideObj(d, true, rec.prec) end
    pcall(function() game:GetService("VoiceChatInternal"):SubscribePause(plr.UserId, true) end)
    rec.cconn = plr.CharacterAdded:Connect(function(ch) task.wait(0.1) hookHiddenChar(rec, ch) end)
    if not quiet then notify("Player hidden", plr.DisplayName .. " is now invisible and muted for you.") end
end
local function unhidePlayer(plr, quiet)
    local rec = Hidden[plr]
    if not rec then if not quiet then notify("Not hidden", plr.DisplayName .. " isn't hidden.") end return end
    Hidden[plr] = nil
    State.updHidden()
    if rec.dconn then rec.dconn:Disconnect() end
    if rec.cconn then rec.cconn:Disconnect() end
    if plr.Character then for _, d in ipairs(plr.Character:GetDescendants()) do hideObj(d, false, rec) end end
    if rec.prec then for _, d in ipairs(plr:GetDescendants()) do hideObj(d, false, rec.prec) end end
    pcall(function() game:GetService("VoiceChatInternal"):SubscribePause(plr.UserId, false) end)
    if not quiet then notify("Player visible", plr.DisplayName .. " can be seen again.") end
end
State.unhide = unhidePlayer
local hideTick = 0
bind(RunService.Heartbeat, function(dt)
    hideTick = hideTick + dt
    if hideTick < 0.5 then return end
    hideTick = 0
    for plr, rec in pairs(Hidden) do
        if rec.prec then for _, d in ipairs(plr:GetDescendants()) do if d:IsA("AudioDeviceInput") and d.Volume ~= 0 then hideObj(d, true, rec.prec) end end end
        if plr.Character then
            for _, d in ipairs(plr.Character:GetDescendants()) do
                if d:IsA("BasePart") and d.LocalTransparencyModifier ~= 1 then d.LocalTransparencyModifier = 1
                elseif (d:IsA("Sound") or d:IsA("AudioPlayer")) and d.Volume ~= 0 then hideObj(d, true, Hidden[plr]) end
            end
        end
    end
end)
bind(Players.PlayerRemoving, function(plr)
    local rec = Hidden[plr]
    if rec then
        if rec.dconn then rec.dconn:Disconnect() end
        if rec.cconn then rec.cconn:Disconnect() end
        Hidden[plr] = nil
        State.updHidden()
    end
    if Spectating == plr then spectate(nil) end
end)

-- Friends
local FriendCache, SentTo = {}, {}
local function sendFriend(plr)
    local ok = pcall(function() LP:RequestFriendship(plr) end)
    if not ok then ok = pcall(function() StarterGui:SetCore("PromptSendFriendRequest", plr) end) end
    return ok
end

-- ESP
local ESP = { on = false, objs = {}, conns = {} }
ESP.opts = type(Saved.espOpts) == "table" and Saved.espOpts or { glow = true, names = true, dist = true, hp = true, max = 0 }
State.ESP = ESP
local function espClear(plr)
    if ESP.objs[plr] then for _, o in ipairs(ESP.objs[plr]) do pcall(function() o:Destroy() end) end ESP.objs[plr] = nil end
end
local function espAttach(plr, ch)
    espClear(plr)
    if not ESP.on or not ch then return end
    local hl = new("Highlight", { Adornee = ch, FillColor = Theme.Accent, FillTransparency = 0.78, OutlineColor = Theme.Accent,
        OutlineTransparency = 0, DepthMode = Enum.HighlightDepthMode.AlwaysOnTop, Parent = WorldFolder })
    local head = ch:FindFirstChild("Head") or ch:WaitForChild("Head", 5)
    local bb = new("BillboardGui", { Adornee = head, Size = UDim2.fromOffset(200, 44), StudsOffset = Vector3.new(0, 2.4, 0), AlwaysOnTop = true, Parent = WorldFolder })
    local nameL = label(bb, plr.DisplayName, 13, Color3.new(1, 1, 1), Enum.Font.GothamBold, { Size = UDim2.new(1, 0, 0, 16), TextXAlignment = Enum.TextXAlignment.Center, TextStrokeTransparency = 0.5 })
    local dist = label(bb, "", 11, Theme.Accent, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(0, 16), Size = UDim2.new(1, 0, 0, 14), TextXAlignment = Enum.TextXAlignment.Center, TextStrokeTransparency = 0.6 })
    local hpBack = new("Frame", { AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 33), Size = UDim2.fromOffset(60, 4), BackgroundColor3 = Color3.fromRGB(20, 20, 24), BorderSizePixel = 0, Parent = bb }, { corner(2) })
    local hp = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = Theme.Good, BorderSizePixel = 0, Parent = hpBack }, { corner(2) })
    ESP.objs[plr] = { hl, bb, dist, hp, nameL, hpBack }
end
local function setESP(v)
    ESP.on = v
    for _, c in ipairs(ESP.conns) do c:Disconnect() end
    ESP.conns = {}
    for _, plr in ipairs(Players:GetPlayers()) do espClear(plr) end
    if not v then return end
    local function track(plr)
        if plr == LP then return end
        if plr.Character then task.spawn(espAttach, plr, plr.Character) end
        ESP.conns[#ESP.conns + 1] = plr.CharacterAdded:Connect(function(ch) task.wait(0.2) espAttach(plr, ch) end)
    end
    for _, plr in ipairs(Players:GetPlayers()) do track(plr) end
    ESP.conns[#ESP.conns + 1] = Players.PlayerAdded:Connect(track)
    ESP.conns[#ESP.conns + 1] = Players.PlayerRemoving:Connect(espClear)
end
onAccent(function(a)
    for _, o in pairs(ESP.objs) do
        pcall(function() o[1].FillColor = a o[1].OutlineColor = a o[3].TextColor3 = a end)
    end
end)
bind(RunService.Heartbeat, function()
    if not ESP.on then return end
    local root = getRoot()
    for plr, o in pairs(ESP.objs) do
        local tr = plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
        local op = ESP.opts
        local d = (root and tr) and (tr.Position - root.Position).Magnitude or 0
        local inRange = (op.max or 0) <= 0 or d <= op.max
        if root and tr and o[3] then o[3].Text = math.floor(d) .. " studs" end
        pcall(function()
            o[1].Enabled = inRange and op.glow ~= false
            o[2].Enabled = inRange and (op.names ~= false or op.dist ~= false or op.hp ~= false)
            if o[5] then o[5].Visible = op.names ~= false end
            o[3].Visible = op.dist ~= false
            if o[6] then o[6].Visible = op.hp ~= false end
        end)
        local hm = plr.Character and plr.Character:FindFirstChildOfClass("Humanoid")
        if hm and o[4] then
            local f = math.clamp(hm.Health / math.max(hm.MaxHealth, 1), 0, 1)
            o[4].Size = UDim2.fromScale(f, 1)
            o[4].BackgroundColor3 = Color3.fromRGB(230, 70, 80):Lerp(Theme.Good, f)
        end
    end
end)

-- Fullbright
local FB = { on = false }
local FB_PROPS = { "Brightness", "ClockTime", "FogEnd", "FogStart", "GlobalShadows", "OutdoorAmbient", "Ambient" }
local function setFullbright(v)
    if v == FB.on then return end
    FB.on = v
    if v then
        FB.saved = {}
        for _, p in ipairs(FB_PROPS) do FB.saved[p] = Lighting[p] end
    elseif FB.saved then
        for p, val in pairs(FB.saved) do pcall(function() Lighting[p] = val end) end
    end
end
local FB_VALUES = { Brightness = 2, ClockTime = 14, FogEnd = 1e6, FogStart = 1e6, GlobalShadows = false,
    OutdoorAmbient = Color3.fromRGB(150, 150, 150), Ambient = Color3.fromRGB(150, 150, 150) }
bind(RunService.Heartbeat, function()
    if not FB.on then return end
    for p, val in pairs(FB_VALUES) do if Lighting[p] ~= val then Lighting[p] = val end end
end)

------------------------------------------------------------------ SHADERS
local Shader = { On = false, Preset = "Realistic", Made = {}, Hidden = {} }
local LPROPS = { "Ambient", "OutdoorAmbient", "Brightness", "ClockTime", "ColorShift_Top", "ColorShift_Bottom", "EnvironmentDiffuseScale",
    "EnvironmentSpecularScale", "ExposureCompensation", "GeographicLatitude", "GlobalShadows", "ShadowSoftness", "FogEnd", "FogStart", "FogColor" }
local C = Color3.fromRGB
local PRESETS = {
    Realistic = {
        props = { Brightness = 2.6, ClockTime = 14.2, ExposureCompensation = 0.15, EnvironmentDiffuseScale = 1, EnvironmentSpecularScale = 1,
            GlobalShadows = true, ShadowSoftness = 0.15, Ambient = C(70, 70, 76), OutdoorAmbient = C(120, 120, 128),
            ColorShift_Top = C(255, 247, 235), ColorShift_Bottom = C(0, 0, 0), GeographicLatitude = 35, FogEnd = 1e5, FogStart = 0 },
        fx = {
            { "ColorCorrectionEffect", { Brightness = 0.02, Contrast = 0.18, Saturation = 0.12, TintColor = C(255, 250, 244) } },
            { "BloomEffect", { Intensity = 0.6, Size = 28, Threshold = 1.4 } },
            { "SunRaysEffect", { Intensity = 0.08, Spread = 0.6 } },
            { "DepthOfFieldEffect", { FarIntensity = 0.12, FocusDistance = 60, InFocusRadius = 50, NearIntensity = 0 } },
            { "Atmosphere", { Density = 0.3, Offset = 0.1, Color = C(199, 210, 225), Decay = C(106, 112, 125), Glare = 0.3, Haze = 1.6 } },
        },
        sky = {},
    },
    Cartoony = {
        props = { Brightness = 3.2, ClockTime = 13, ExposureCompensation = 0.35, ShadowSoftness = 0, GlobalShadows = true,
            Ambient = C(120, 115, 140), OutdoorAmbient = C(175, 170, 195), EnvironmentDiffuseScale = 0.4, EnvironmentSpecularScale = 0,
            ColorShift_Top = C(255, 255, 255), ColorShift_Bottom = C(0, 0, 0), GeographicLatitude = 30, FogEnd = 1e5, FogStart = 0 },
        fx = {
            { "ColorCorrectionEffect", { Contrast = 0.28, Saturation = 0.65, Brightness = 0.04, TintColor = C(255, 252, 240) } },
            { "BloomEffect", { Intensity = 0.35, Size = 16, Threshold = 1.8 } },
            { "Atmosphere", { Density = 0.18, Offset = 0, Haze = 0, Glare = 0, Color = C(190, 225, 255), Decay = C(150, 200, 255) } },
        },
        sky = {},
    },
    Aesthetic = {
        props = { ClockTime = 16.4, GeographicLatitude = 20, Brightness = 2.4, ExposureCompensation = 0.25, Ambient = C(110, 90, 130),
            OutdoorAmbient = C(175, 145, 195), ColorShift_Top = C(255, 190, 230), ColorShift_Bottom = C(120, 90, 200), ShadowSoftness = 0.4,
            GlobalShadows = true, FogEnd = 1e5, FogStart = 0 },
        fx = {
            { "ColorCorrectionEffect", { Contrast = 0.12, Saturation = 0.2, Brightness = 0.02, TintColor = C(255, 228, 245) } },
            { "BloomEffect", { Intensity = 1.2, Size = 40, Threshold = 1.05 } },
            { "SunRaysEffect", { Intensity = 0.3, Spread = 1 } },
            { "Atmosphere", { Density = 0.24, Offset = 0.15, Haze = 1.8, Glare = 2.5, Color = C(255, 205, 235), Decay = C(170, 120, 220) } },
        },
        sky = { SunAngularSize = 32, MoonAngularSize = 14, CelestialBodiesShown = true },
        bigSun = { core = C(255, 196, 160), halo = C(255, 140, 200) },
    },
    Sunset = {
        props = { ClockTime = 17.75, GeographicLatitude = 41, Brightness = 2, ExposureCompensation = 0.1, Ambient = C(95, 70, 70),
            OutdoorAmbient = C(165, 110, 95), ColorShift_Top = C(255, 150, 90), ColorShift_Bottom = C(120, 70, 140), ShadowSoftness = 0.3,
            GlobalShadows = true, FogEnd = 1e5, FogStart = 0 },
        fx = {
            { "ColorCorrectionEffect", { Contrast = 0.15, Saturation = 0.25, TintColor = C(255, 222, 200) } },
            { "BloomEffect", { Intensity = 0.9, Size = 36, Threshold = 1.2 } },
            { "SunRaysEffect", { Intensity = 0.2, Spread = 0.85 } },
            { "Atmosphere", { Density = 0.38, Offset = 0.05, Color = C(255, 170, 120), Decay = C(120, 60, 90), Glare = 1.6, Haze = 2.6 } },
        },
        sky = { SunAngularSize = 20, CelestialBodiesShown = true },
        bigSun = { core = C(255, 170, 90), halo = C(255, 110, 70) },
    },
}

Shader.Intensity = 1
Shader.Time = nil
Shader.Last = "Realistic"
local SCALE_KEYS = { Intensity = true, Contrast = true, Saturation = true, Density = true, Haze = true, Glare = true, FarIntensity = true }
function Shader.capture()
    Shader.Saved = {}
    for _, p in ipairs(LPROPS) do
        local ok, v = pcall(function() return Lighting[p] end)
        if ok then Shader.Saved[p] = v end
    end
    Shader.Hidden = {}
    for _, o in ipairs(Lighting:GetChildren()) do
        if o:IsA("PostEffect") then
            if o.Enabled then o.Enabled = false table.insert(Shader.Hidden, { o, "fx" }) end
        elseif o:IsA("Atmosphere") or o:IsA("Sky") then
            if o:IsA("Sky") then Shader.BaseSky = o end
            table.insert(Shader.Hidden, { o, "parent" })
            o.Parent = nil
        end
    end
end
function Shader.clearFx()
    for _, o in ipairs(Shader.Made) do pcall(function() o:Destroy() end) end
    Shader.Made = {}
    Shader.FxBase = {}
    Shader.SunParts = nil
end
function Shader.restore()
    Shader.clearFx()
    if Shader.Saved then for p, v in pairs(Shader.Saved) do pcall(function() Lighting[p] = v end) end end
    for _, h in ipairs(Shader.Hidden) do
        pcall(function() if h[2] == "fx" then h[1].Enabled = true else h[1].Parent = Lighting end end)
    end
    Shader.Hidden = {}
    Shader.Saved = nil
end
function Shader.scaleFx()
    for _, e in ipairs(Shader.FxBase or {}) do
        for k, v in pairs(e[2]) do
            if SCALE_KEYS[k] and type(v) == "number" then pcall(function() e[1][k] = v * Shader.Intensity end) end
        end
    end
end
function Shader.apply()
    if not Shader.On then return end
    if not Shader.Preset then
        -- shaders stay ON, but with no preset picked the game looks normal
        if Shader.Saved then Shader.restore() end
        return
    end
    if not Shader.Saved then Shader.capture() end
    local pr = PRESETS[Shader.Preset]
    Shader.clearFx()
    for p, v in pairs(Shader.Saved) do pcall(function() Lighting[p] = v end) end
    for p, v in pairs(pr.props) do pcall(function() Lighting[p] = v end) end
    if Shader.Time then pcall(function() Lighting.ClockTime = Shader.Time end) end
    for _, f in ipairs(pr.fx) do
        local o = Instance.new(f[1])
        o.Name = "HH_" .. f[1]
        for k, v in pairs(f[2]) do pcall(function() o[k] = v end) end
        o.Parent = Lighting
        table.insert(Shader.Made, o)
        table.insert(Shader.FxBase, { o, f[2] })
    end
    Shader.scaleFx()
    local sky = Shader.BaseSky and Shader.BaseSky:Clone() or Instance.new("Sky")
    sky.Name = "HH_Sky"
    for k, v in pairs(pr.sky or {}) do pcall(function() sky[k] = v end) end
    sky.Parent = Lighting
    table.insert(Shader.Made, sky)
    if pr.bigSun then
        local parts = {}
        local function ball(size, color, tr)
            local p = new("Part", { Name = "HH_Sun", Shape = Enum.PartType.Ball, Material = Enum.Material.Neon, Color = color, Size = Vector3.new(size, size, size),
                Transparency = tr, Anchored = true, CanCollide = false, CanQuery = false, CanTouch = false, CastShadow = false, Parent = workspace.CurrentCamera })
            table.insert(Shader.Made, p)
            parts[#parts + 1] = { p, size }
        end
        ball(40, pr.bigSun.core, 0)
        ball(70, pr.bigSun.halo, 0.82)
        ball(110, pr.bigSun.halo, 0.92)
        Shader.SunParts = parts
    end
end
function Shader.enable()
    if FB.on and Toggles.Fullbright then Toggles.Fullbright:Set(false) end
    Shader.On = true
    Shader.apply()
end
function Shader.disable()
    Shader.On = false
    if Shader.Saved then Shader.restore() end
end
local shTick = 0
bind(RunService.RenderStepped, function(dt)
    if not (Shader.On and Shader.Preset) then return end
    if Shader.SunParts then
        local cam = workspace.CurrentCamera
        local base = cam.CFrame.Position + Lighting:GetSunDirection() * 650
        local pulse = 1 + math.sin(tick() * 1.6) * 0.06
        for i, sp in ipairs(Shader.SunParts) do
            sp[1].CFrame = CFrame.new(base)
            if i > 1 then sp[1].Size = Vector3.new(sp[2], sp[2], sp[2]) * pulse end
        end
    end
    shTick = shTick + dt
    if shTick > 0.5 then
        shTick = 0
        for p, v in pairs(PRESETS[Shader.Preset].props) do
            if p == "ClockTime" and Shader.Time then v = Shader.Time end
            local ok, cur = pcall(function() return Lighting[p] end)
            if ok and cur ~= v then pcall(function() Lighting[p] = v end) end
        end
    end
end)

------------------------------------------------------------------ SIDEBAR
local SB = { W = 56, EXP = 178, Expanded = false, Collapsed = false, Visible = true, BW = 56, MARGIN = 10, COLL_H = 98 } -- BW = bar width, MARGIN = gap to the right screen edge (px), COLL_H = height when minimized
local TABS = {
    { id = "Search",    icon = "search",   title = "Search",    sub = "Find any setting or command" },
    { id = "Main",      icon = "list",     title = "Main",      sub = "Movement & essentials" },
    { id = "Commands",  icon = "terminal", title = "Commands",  sub = "Type or tap a command" },
    { id = "Visuals",   icon = "sun",      title = "Visuals",   sub = "Shaders, ESP & camera" },
    { id = "Friends",   icon = "userplus", title = "Friends",   sub = "Send friend requests fast" },
    { id = "Server",    icon = "server",   title = "Server",    sub = "Server info & hopping" },
    { id = "Waypoints", icon = "scroll",   title = "Waypoints", sub = "Save spots and go back" },
    { id = "Music",     icon = "music",    title = "Music",     sub = "Play any audio by ID" },
    { id = "Settings",  icon = "gear",     title = "Settings",  sub = "Volume, graphics & hub" },
    "divider",
    { id = "Player",    icon = "user",     title = "Player",    sub = "Speed, jump & gravity" },
    { id = "Players",   icon = "users",    title = "Players",   sub = "Everyone in this server" },
    { id = "Troll",     icon = "target",   title = "Troll",     sub = "Harmless gags: phase, copy moves, silly stuff" },
    { id = "Hub",       icon = "globe",    title = "Hub Users", sub = "Everyone using Headless Hub right now" },
}
local TabById = {}
SB.tabIndex = {}
for i, t in ipairs(TABS) do if type(t) == "table" then TabById[t.id] = t SB.tabIndex[t.id] = i end end

local SideWrap = new("Frame", { Name = "Dock", AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, 160, 0.5, 0), BackgroundTransparency = 1, Parent = Gui }) -- docked to the RIGHT edge, vertically centred (starts off-screen, glides in)
local Side = new("Frame", { Name = "DockBar", Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.fromRGB(30, 31, 36), BackgroundTransparency = 0.12, ClipsDescendants = false, Parent = SideWrap }, {
    corner(24), stroke(Color3.new(1, 1, 1), 1, 0.7),
    new("UIGradient", { Rotation = 90, Color = ColorSequence.new(Color3.fromRGB(255, 255, 255), Color3.fromRGB(205, 205, 215)),
        Transparency = NumberSequence.new(0, 0.1) }), -- liquid glass: frosted tint, a little clearer toward the bottom
})
new("Frame", { Name = "GlassShine", AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 2), Size = UDim2.new(1, -36, 0, 1), -- soft specular edge along the top
    BackgroundColor3 = Color3.new(1, 1, 1), BackgroundTransparency = 0.35, BorderSizePixel = 0, ZIndex = 3, Parent = Side }, {
    new("UIGradient", { Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(0.5, 0), NumberSequenceKeypoint.new(1, 1) }) }) })

-- logo
local Logo, LogoScale, LogoIcon, HubTitle, HubVer
do
Logo = new("TextButton", { Text = "", AutoButtonColor = false, Position = UDim2.fromOffset(6, 8), Size = UDim2.fromOffset(44, 44),
    BackgroundColor3 = Color3.new(1, 1, 1), Parent = Side }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
local LogoGrad = new("UIGradient", { Parent = Logo })
onAccent(function(a) LogoGrad.Color = ColorSequence.new({ ColorSequenceKeypoint.new(0, a), ColorSequenceKeypoint.new(0.35, Color3.fromRGB(255, 255, 255)), ColorSequenceKeypoint.new(0.7, Theme.Green), ColorSequenceKeypoint.new(1, a) }) end)
local LogoInner = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(40, 40), -- even size: centres on whole pixels
    BackgroundColor3 = Color3.fromRGB(30, 30, 36), Parent = Logo }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }),
    new("UIGradient", { Rotation = 90, Color = ColorSequence.new(Color3.fromRGB(255, 255, 255), Color3.fromRGB(140, 140, 150)) }) })
LogoIcon = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(39, 39),
    BackgroundTransparency = 1, Parent = LogoInner })
local W = Color3.fromRGB(240, 240, 245)
local function part(x, y, w, h, r)
    return new("Frame", { AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(w, h), BackgroundColor3 = W,
        BorderSizePixel = 0, Parent = LogoIcon }, { corner(r), new("UIGradient", { Rotation = 90, Color = ColorSequence.new(Color3.new(1, 1, 1), Color3.fromRGB(165, 165, 178)) }) })
end
part(19.5, 17.5, 5, 3, 1)      -- neck stump (no head!)
part(19.5, 20, 13, 11, 3)      -- torso
part(10.8, 20.5, 4, 9.5, 2)    -- left arm
part(28.2, 20.5, 4, 9.5, 2)    -- right arm
part(16.6, 31.5, 5.2, 5, 1.5)  -- legs
part(22.4, 31.5, 5.2, 5, 1.5)
local halo = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(19.5, 9.5), Size = UDim2.fromOffset(14, 5),
    BackgroundTransparency = 1, Parent = LogoIcon }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
local haloStroke = new("UIStroke", { Thickness = 2, Color = Theme.Accent, Parent = halo })
local haloGlow = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(20, 9),
    BackgroundColor3 = Theme.Accent, BackgroundTransparency = 0.8, BorderSizePixel = 0, Parent = halo }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
local spark = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(29, 6), Size = UDim2.fromOffset(3.5, 3.5), Rotation = 45,
    BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, Parent = LogoIcon })
onAccent(function(a) haloStroke.Color = a haloGlow.BackgroundColor3 = a end)
if false then -- santa hat (removed: no seasonal decor on the top bar)
    local hat = new("Frame", { AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.fromOffset(8, 2), Size = UDim2.fromOffset(20, 15), Rotation = 14, BackgroundTransparency = 1, Parent = halo })
    new("Frame", { Position = UDim2.fromOffset(3, 3), Size = UDim2.fromOffset(14, 10), BackgroundColor3 = Color3.fromRGB(210, 30, 45), BorderSizePixel = 0, Parent = hat }, { corner(6) })
    new("Frame", { Position = UDim2.fromOffset(11, 0), Size = UDim2.fromOffset(8, 6), Rotation = 35, BackgroundColor3 = Color3.fromRGB(210, 30, 45), BorderSizePixel = 0, Parent = hat }, { corner(3) })
    new("Frame", { Position = UDim2.fromOffset(16, -3), Size = UDim2.fromOffset(5, 5), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, Parent = hat }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
    new("Frame", { Position = UDim2.fromOffset(1, 11), Size = UDim2.fromOffset(18, 4), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, Parent = hat }, { corner(2) })
end
-- HH logo (replaces the old robot icon): red disc, white H H with a gold outline and a Santa hat
LogoGrad.Enabled = false
onAccent(function(a) Logo.BackgroundColor3 = a end) -- the ring follows your theme colour
LogoInner.BackgroundColor3 = Color3.fromRGB(40, 42, 50) -- dark glass tile
for _, c in ipairs(LogoInner:GetChildren()) do if c:IsA("UIGradient") then c.Enabled = false end end
LogoIcon.Visible = false
local LOGO_IMAGE = "" -- optional: paste an uploaded Roblox image id here (e.g. "rbxassetid://123456789") to use that instead of the built-in logo
local LOGO_PNG = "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Qwh56cUXLlw4F8ei2WpihCkhECEueBCE9Vq9UChsbW/v7e05jquk1EBL8yqk63nVapULbjHLEExd+8EYAAARGh8bP3fu/Nkz5/r6+yxGa/WaEGKw0z8yOiKlXl15srr62HUT58+fX15e3tnbIRBC23GSXn8+n8cEAwD68n0npk987/2/jKLQslIm5B6upHumCJlVCiEty7aYjQmhlBqLtm3btm2gwUD/QCaTcRzn1KnZ1994s1AohkG49PChH/qM0nw+PzExOTNzYnJq6vz5c/VG4969ew8fLkmlhJAAAIE4ZbRaKTPKsPEIhEypiBAaGx+bPTmXzWbb7daPf/LDg4NS4PuGJ7Usa2Rk9PKzz549cz7m8f3799qtVjaXy6QyJJPKjI2OZrJZA3Ed1z0xPc15fOPmB47jaFN8myyEUC8iIuM6uWzuT//0T6emp6WQGuh2q9NsNSvl6t7ebhxzz/P8wG82mhPjE+1254ev/ujRoyVMULl80Om045gLIbRWju2MjI5euvjsZz/72U984iWLWdevX+dxrIF2HKfTbodh6DgOABAhqLVGCI+NjY+NTiitlpYWd3Z22u2WSfqG/dIASCkePXr0+puvjwwP//bnX3Fdb3t7u1AsZLM58qUvfwkjVDo4sGxLa93f35dKpf7u1R8Ui4VUMimOjhcghCE+DBiUUvIv/uW/vHr1GiHkzkd3y5WD0dGx+XSqL58XgtfrjWTKgwB2fL+/r397Z7fRqGugyuVqq9mMRayElEoqqRpRVK1VHz5c/O53/903v/kn3/zWH6czaS640ppgUtjfsx3HsphSWmuVz/eNjY0LIZYeLRYK+1JKjLFJaUoqpbvFIoLQti0b2uXywb//99958cVPMsaqtUrH75DhoaG9vT3XcRzHyWVzWuulpaW33nrDsR2lNDxOriCEIMIYWYwFQfBHf/gnoyMT/9v/+r/bDpsYn3j77bc2nz7NZjK5XH5+fv53fue3R0dHOZdyv/j2L35169atSrXcbrXCMOitVEmlTAGMIGSMcSFc16WEJhPJOIoxxmEQKKUymbSUimDSPzBg2+7e7u5B+YALbts251xKKYSQWgPDaajeGwCMOSigbt54/8LFy0DpMArIyupjmzHHcdPpdDqdev+DD95599elg5LrOFJKcIiTD4MwIlqDkZHhL335Kz/7+c82N9eq9frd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" -- the Headless Hub logo art (80x80 PNG, exactly 2x the 40px slot so it stays crisp)
local function embeddedLogo() -- written to a file and loaded with getcustomasset, like the tab icons; nil if the executor can't
    local loadAsset = getcustomasset or getsynasset
    if not (loadAsset and writefile and B64DECODE) then return nil end
    local id
    pcall(function() writefile("HeadlessHub_logo2.png", B64DECODE(LOGO_PNG)) id = loadAsset("HeadlessHub_logo2.png") end)
    return id
end
do
    local art = new("Frame", { Name = "HHLogo", Position = UDim2.fromOffset(1, 1), Size = UDim2.fromOffset(38, 38), BackgroundTransparency = 1, Active = false, Parent = LogoInner })
    local logoId = (LOGO_IMAGE ~= "" and LOGO_IMAGE) or embeddedLogo()
    if logoId then
        art.Position, art.Size = UDim2.fromOffset(0, 0), UDim2.fromOffset(40, 40)
        -- (a UICorner on a plain frame doesn't round its children, so the picture gets its own full-circle corner)
        new("ImageLabel", { Size = UDim2.fromOffset(40, 40), BackgroundColor3 = Color3.fromRGB(12, 12, 14), BackgroundTransparency = 0, BorderSizePixel = 0,
            Image = logoId, ScaleType = Enum.ScaleType.Fit, Active = false, Parent = art }, { new("UICorner", { CornerRadius = UDim.new(0.5, 0) }) })
    else
        -- headless figure: dark body with a glowing glass edge, and its square head floating free above it.
        -- Only whole-pixel, unrotated frames, so it stays crisp and never shimmers on hover.
        local function part(x, y, w, h, r)
            return new("Frame", { Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(w, h), BackgroundColor3 = Color3.fromRGB(10, 10, 12), BorderSizePixel = 0, Parent = art },
                { new("UICorner", { CornerRadius = UDim.new(0, r) }), new("UIStroke", { Color = Color3.new(1, 1, 1), Thickness = 1, Transparency = 0.55, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }) })
        end
        part(11, 23, 16, 13, 3)  -- torso
        part(7, 24, 4, 9, 2)    -- left arm
        part(27, 24, 4, 9, 2)   -- right arm
        part(16, 20, 6, 3, 1)    -- neck stump
        local head = new("Frame", { Position = UDim2.fromOffset(11, 3), Size = UDim2.fromOffset(16, 16), BackgroundColor3 = Color3.fromRGB(214, 218, 228), BackgroundTransparency = 0.3, BorderSizePixel = 0, Parent = art },
            { new("UICorner", { CornerRadius = UDim.new(0, 3) }), new("UIStroke", { Color = Color3.new(1, 1, 1), Thickness = 1, Transparency = 0.2, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }),
              new("UIGradient", { Rotation = 90, Transparency = NumberSequence.new(0, 0.35) }) })
        new("Frame", { Position = UDim2.fromOffset(5, 5), Size = UDim2.fromOffset(6, 6), BackgroundColor3 = Color3.fromRGB(14, 14, 17), BorderSizePixel = 0, Parent = head }, { new("UICorner", { CornerRadius = UDim.new(0, 1) }) })
        if not SZN_REAL.off then -- Santa hat sits on the floating head, only with the Season theme (switches live)
            local hatParts = {}
            hatParts[1] = new("Frame", { Position = UDim2.fromOffset(12, 0), Size = UDim2.fromOffset(12, 5), BackgroundColor3 = Color3.fromRGB(214, 36, 50), BorderSizePixel = 0, ZIndex = 3, Parent = art }, { new("UICorner", { CornerRadius = UDim.new(0, 3) }) })
            hatParts[2] = new("Frame", { Position = UDim2.fromOffset(10, 4), Size = UDim2.fromOffset(18, 3), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, ZIndex = 3, Parent = art }, { new("UICorner", { CornerRadius = UDim.new(0, 1) }) })
            hatParts[3] = new("Frame", { Position = UDim2.fromOffset(23, 0), Size = UDim2.fromOffset(4, 4), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, ZIndex = 4, Parent = art }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
            onAccent(function() local on = seasonOn() for _, f in ipairs(hatParts) do f.Visible = on end end)
        end
    end
end
bind(RunService.RenderStepped, function()
    local t = tick()
    halo.Position = UDim2.fromOffset(19.5, 9.5 + math.sin(t * 2.4) * 1.3)
    haloGlow.BackgroundTransparency = 0.72 + math.sin(t * 2.4) * 0.12
    local s = (math.sin(t * 3.1) + 1) / 2
    spark.Size = UDim2.fromOffset(1.5 + s * 3, 1.5 + s * 3)
    spark.BackgroundTransparency = 0.6 - s * 0.6
end)
LogoScale = new("UIScale", { Parent = Logo })
HubTitle = label(Side, "Headless Hub", 15, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(58, 10), Size = UDim2.fromOffset(110, 18), TextTransparency = 1 })
HubVer = label(Side, "v13.3 · new year", 11, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(58, 28), Size = UDim2.fromOffset(110, 14), TextTransparency = 1 })
bind(RunService.RenderStepped, function(dt) LogoGrad.Rotation = (LogoGrad.Rotation + dt * 80) % 360 end)
end

-- tooltip
local Tip = new("Frame", { AnchorPoint = Vector2.new(1, 0.5), Size = UDim2.fromOffset(0, 30), AutomaticSize = Enum.AutomaticSize.X,
    BackgroundColor3 = Theme.Card, BackgroundTransparency = 1, Visible = false, ZIndex = 20, Parent = Gui }, { corner(9),
    new("UIPadding", { PaddingLeft = UDim.new(0, 12), PaddingRight = UDim.new(0, 12) }) })
local TipText = label(Tip, "", 13, Theme.Text, Enum.Font.GothamMedium, { Size = UDim2.fromScale(0, 1), AutomaticSize = Enum.AutomaticSize.X, ZIndex = 21 })
local tipId = 0
function SB.spring(x, v, t, w, dt) -- critically damped spring (exact solution, so it is the same at any frame rate)
    local d = x - t
    local e = math.exp(-w * dt)
    local c = v + w * d
    return t + (d + c * dt) * e, (v - c * w * dt) * e
end
local function showTip(btn, text)
    if SB.Expanded then return end
    TipText.Text = text
    SB.tipOn = true
    SB.tipBtn = btn
end
local function hideTip()
    SB.tipOn = false
end

-- fancy helpers: animated gradient border + floating light motes
local function glowBorder(target, r, z)
    local g = new("Frame", { BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, ZIndex = z, Visible = false, Parent = Gui }, { corner(r + 2) })
    local gs = new("UIScale", { Parent = g })
    local grad = new("UIGradient", { Parent = g, Transparency = NumberSequence.new({
        NumberSequenceKeypoint.new(0, 0.15), NumberSequenceKeypoint.new(0.25, 0.9), NumberSequenceKeypoint.new(0.5, 0.35),
        NumberSequenceKeypoint.new(0.75, 0.9), NumberSequenceKeypoint.new(1, 0.15) }) })
    onAccent(function(a) local e = ACCENTS[Saved.accent] or ACCENTS[1] grad.Color = ColorSequence.new({ ColorSequenceKeypoint.new(0, a), ColorSequenceKeypoint.new(0.33, Color3.new(1, 1, 1)), ColorSequenceKeypoint.new(0.66, e[3] or Color3.fromRGB(90, 90, 100)), ColorSequenceKeypoint.new(1, a) }) end)
    local ts = target:FindFirstChildOfClass("UIScale")
    local gacc = 0
    bind(RunService.RenderStepped, function(dt)
        g.Visible = target.Visible
        if not g.Visible then return end
        local ap = target.AnchorPoint
        g.AnchorPoint = ap
        g.Size = target.Size + UDim2.fromOffset(4, 4)
        g.Position = target.Position + UDim2.fromOffset((ap.X * 2 - 1) * 2, (ap.Y * 2 - 1) * 2)
        if ts then gs.Scale = ts.Scale end
        g.BackgroundTransparency = target:IsA("CanvasGroup") and target.GroupTransparency or 0
        gacc = gacc + dt
        if gacc >= 0.033 then grad.Rotation = (grad.Rotation + gacc * 70) % 360 gacc = 0 end -- 30 Hz is plenty for a slow spin
    end)
end
local function addMotes(parent, height, count)
    local motes = {}
    count = math.min(count, 8)
    local macc = 0
    for i = 1, count do
        local m = new("Frame", { Size = UDim2.fromOffset(2, 2), BackgroundColor3 = Color3.new(1, 1, 1), BackgroundTransparency = 1, BorderSizePixel = 0, Parent = parent },
            { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        motes[i] = { f = m, x = math.random(), y = math.random(), s = 0.05 + math.random() * 0.08, p = math.random() * 6.28, sz = 1.5 + math.random() * 2.5 }
    end
    bind(RunService.RenderStepped, function(dt)
        if not parent.Visible then return end
        macc = macc + dt
        if macc < 0.033 then return end
        dt, macc = macc, 0
        local t0 = tick()
        for _, m in ipairs(motes) do
            m.y = m.y + m.s * dt
            if m.y > 1 then m.y = 0 m.x = math.random() end
            m.f.Position = UDim2.new(m.x + math.sin(t0 * 0.8 + m.p) * 0.015, 0, 0, m.y * height)
            m.f.Size = UDim2.fromOffset(m.sz, m.sz)
            m.f.BackgroundTransparency = 0.15 + 0.75 * m.y
        end
    end)
end

-- panel
local Panel = new("Frame", { ClipsDescendants = true, AnchorPoint = Vector2.new(1, 0.5), Size = UDim2.fromOffset(440, 500), BackgroundColor3 = Theme.Bg,
    Visible = false, Parent = Gui }, { corner(18) })
do -- liquid glass: soft top sheen, a faint diagonal specular streak and a thin gradient rim (all static, no per-frame cost)
    local KP = NumberSequenceKeypoint.new
    local sheen = new("Frame", { Name = "GlassSheen", Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, ZIndex = 1, Parent = Panel },
        { corner(18), new("UIGradient", { Rotation = 90, Transparency = NumberSequence.new({ KP(0, 0.9), KP(0.3, 0.96), KP(1, 1) }) }) })
    local streak = new("Frame", { Name = "GlassStreak", Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, ZIndex = 1, Parent = Panel },
        { corner(18), new("UIGradient", { Rotation = 28, Transparency = NumberSequence.new({ KP(0, 1), KP(0.36, 1), KP(0.46, 0.955), KP(0.56, 1), KP(1, 1) }) }) })
    local ib = innerBorder(Panel, 18, 0)
    local ibs = ib:FindFirstChildOfClass("UIStroke")
    ibs.Color = Color3.new(1, 1, 1)
    new("UIGradient", { Rotation = 55, Transparency = NumberSequence.new({ KP(0, 0.3), KP(0.45, 0.86), KP(0.7, 0.9), KP(1, 0.55) }), Parent = ibs })
end
local PanelScale = new("UIScale", { Parent = Panel })
;(function() -- slow drifting aurora blobs behind everything
    local blobs = {}
    for i = 1, 3 do
        local b = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Size = UDim2.fromOffset(260, 260), BackgroundColor3 = i == 2 and Color3.fromRGB(255, 255, 255) or Theme.Accent,
            BackgroundTransparency = i == 2 and 0.97 or 0.92, BorderSizePixel = 0, Parent = Panel }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        if i ~= 2 then onAccent(function(a) b.BackgroundColor3 = a end) end
        blobs[i] = b
    end
    local bacc = 0
    bind(RunService.RenderStepped, function(dt)
        if not Panel.Visible then return end
        bacc = bacc + dt
        if bacc < 0.04 then return end
        bacc = 0
        local t = tick() * 0.25
        blobs[1].Position = UDim2.new(0.2 + math.sin(t) * 0.15, 0, 0.25 + math.cos(t * 0.8) * 0.12, 0)
        blobs[2].Position = UDim2.new(0.8 + math.cos(t * 0.7) * 0.15, 0, 0.55 + math.sin(t * 1.1) * 0.15, 0)
        blobs[3].Position = UDim2.new(0.35 + math.sin(t * 0.6 + 2) * 0.2, 0, 0.9 + math.cos(t * 0.9) * 0.08, 0)
    end)
end)()
;(function() -- twinkling christmas lights across the top of the panel
    if SZN_REAL.off then return end -- season lights only while the Season theme is on (switches live)
    local cols = SZN_REAL.lights
    local bulbs = {}
    local pwire = new("Frame", { Position = UDim2.new(0, 10, 0, 3), Size = UDim2.new(1, -20, 0, 1), BackgroundColor3 = SZN_REAL.wire, BorderSizePixel = 0, ZIndex = 40, Parent = Panel })
    for i = 1, 14 do
        local b = new("Frame", { AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new((i - 0.5) / 14, 0, 0, 3 + (i % 2) * 2), Size = UDim2.fromOffset(5, 7),
            BackgroundColor3 = cols[(i - 1) % 4 + 1], BorderSizePixel = 0, ZIndex = 41, Parent = Panel }, { corner(3) })
        bulbs[i] = b
    end
    bind(RunService.RenderStepped, function()
        if not Panel.Visible then return end
        local t = tick()
        local on = seasonOn()
        if pwire then pwire.Visible = on end
        for i, b in ipairs(bulbs) do
            b.Visible = on
            b.BackgroundTransparency = (math.sin(t * 3 + i * 1.7) + 1) * 0.3
        end
    end)
end)()
local PTint = new("Frame", { Size = UDim2.new(1, 0, 0, 160), BackgroundColor3 = Theme.Accent, BorderSizePixel = 0, Parent = Panel },
    { new("UIGradient", { Rotation = 90, Transparency = NumberSequence.new(0.78, 1) }) })
onAccent(function(a) PTint.BackgroundColor3 = a end)
addMotes(Panel, 140, 16)
glowBorder(Panel, 18, 0)
local HeadIconBox = new("Frame", { Position = UDim2.fromOffset(16, 16), Size = UDim2.fromOffset(38, 38), BackgroundColor3 = Theme.Accent, Parent = Panel }, {
    corner(11), new("UIGradient", { Rotation = 45, Color = ColorSequence.new(Color3.new(1, 1, 1), Color3.fromRGB(150, 150, 160)) }) })
onAccent(function(a) HeadIconBox.BackgroundColor3 = a end)
local PTitle = label(Panel, "", 19, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(64, 16), Size = UDim2.new(1, -120, 0, 22) })
local PSub = label(Panel, "", 12, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(64, 38), Size = UDim2.new(1, -120, 0, 16) })
local PClose = new("TextButton", { Text = "", AutoButtonColor = false, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -14, 0, 19),
    Size = UDim2.fromOffset(32, 32), BackgroundColor3 = Theme.Card, Parent = Panel }, { corner(10) })
local PCloseIc = makeIcon("close", PClose, 13, Theme.Sub)
PCloseIc.Position = UDim2.fromScale(0.5, 0.5)
local divider = new("Frame", { Position = UDim2.fromOffset(0, 68), Size = UDim2.new(1, 0, 0, 1), BackgroundColor3 = Theme.Accent, BorderSizePixel = 0, Parent = Panel }, {
    new("UIGradient", { Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(0.5, 0.3), NumberSequenceKeypoint.new(1, 1) }) }) })
onAccent(function(a) divider.BackgroundColor3 = a end)
local PageHolder = new("Frame", { Position = UDim2.fromOffset(0, 70), Size = UDim2.new(1, 0, 1, -102), BackgroundTransparency = 1, ClipsDescendants = true, Parent = Panel })

;(function() -- live status footer
    local foot = new("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 0, 1, 0), Size = UDim2.new(1, 0, 0, 32), BackgroundColor3 = Theme.Bar,
        BackgroundTransparency = 0.2, BorderSizePixel = 0, Parent = Panel })
    new("Frame", { Size = UDim2.new(1, 0, 0, 1), BackgroundColor3 = Theme.Stroke, BackgroundTransparency = 0.3, BorderSizePixel = 0, Parent = foot })
    local dot = new("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 14, 0.5, 0), Size = UDim2.fromOffset(7, 7), BackgroundColor3 = Theme.Good, Parent = foot },
        { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
    local txt = label(foot, "", 11, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(28, 0), Size = UDim2.new(1, -40, 1, 0), RichText = true })
    task.spawn(function()
        while Gui.Parent do
            if Panel.Visible then
                local sy = State.Sync
                dot.BackgroundColor3 = (sy and sy.ok) and Theme.Good or Theme.Bad
                txt.Text = ('<font color="#ececf2"><b>%d</b></font> FPS   ·   <font color="#ececf2"><b>%d</b></font> ms   ·   <font color="#ececf2"><b>%d</b></font> players   ·   <font color="#ececf2"><b>%d</b></font> hub')
                    :format(Stat.fps, getPing(), #Players:GetPlayers(), sy and sy.count or 1)
            end
            task.wait(0.5)
        end
    end)
    local pulse = 0
    bind(RunService.RenderStepped, function(dt)
        if not Panel.Visible then return end
        pulse = pulse + dt * 3
        dot.BackgroundTransparency = (math.sin(pulse) + 1) * 0.25
    end)
end)()

local Pages, PageHooks = {}, {}
local function makePage(id)
    local sf = new("ScrollingFrame", { Name = id, Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 3,
        ScrollBarImageColor3 = Theme.Stroke, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y,
        ScrollingDirection = Enum.ScrollingDirection.Y, Visible = false, Parent = PageHolder }, {
        new("UIListLayout", { Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder }),
        new("UIPadding", { PaddingLeft = UDim.new(0, 14), PaddingRight = UDim.new(0, 14), PaddingTop = UDim.new(0, 10), PaddingBottom = UDim.new(0, 16) }),
    })
    Pages[id] = sf
    return sf
end

local CurrentTab, PanelOpen = nil, false
local TabBtns = {}
local headIcon
local function sideWidth() return SB.Expanded and SB.EXP or SB.W end
function SB.barSpace() -- horizontal room the dock takes from the right edge (screen px, includes the gap to the panel)
    local sc = SideWrap:FindFirstChildOfClass("UIScale")
    return SB.MARGIN + SB.BW * (sc and sc.Scale or 1) + 14
end
local function panelPos(dx) return UDim2.new(1, -SB.barSpace() + (dx or 0), 0.5, 0) end -- just left of the bar, vertically centred; dx > 0 slides it toward the bar/edge
local function fitPanel()
    local vp = workspace.CurrentCamera.ViewportSize
    Panel.Size = UDim2.fromOffset(math.max(240, math.min(460, vp.X - SB.barSpace() - 16)), math.min(560, vp.Y - 60))
end
local function refreshTabs() for _, b in pairs(TabBtns) do b.refresh(b.hovered) end if SB.moveSel then SB.moveSel() end end

local PanelCloseId = 0
local function closePanel()
    if not PanelOpen then return end
    PanelOpen = false
    CurrentTab = nil
    refreshTabs()
    play("close")
    PanelCloseId = (PanelCloseId or 0) + 1
    local myClose = PanelCloseId
    -- quick, snappy close: short ease-in (no long Quint tail), hidden for real right after
    tw(Panel, 0.12, { Position = panelPos(14) }, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
    tw(PanelScale, 0.12, { Scale = 0.94 }, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
    task.delay(0.13, function() if not PanelOpen and PanelCloseId == myClose then Panel.Visible = false end end)
end
local function openTab(id)
    if id == "Troll" and State.toggleTroll then State.toggleTroll() return end -- the Troll tab is its own floating window
    if CurrentTab == id and PanelOpen then closePanel() return end
    local prevTab = CurrentTab
    CurrentTab = id
    refreshTabs()
    local t = TabById[id]
    PTitle.Text, PSub.Text = t.title, t.sub
    if headIcon then headIcon:Destroy() end
    headIcon = makeIcon(t.icon, HeadIconBox, 20, Color3.new(1, 1, 1))
    headIcon.Position = UDim2.fromScale(0.5, 0.5)
    for pid, pg in pairs(Pages) do pg.Visible = (pid == id) end
    local pg = Pages[id]
    if PageHooks[id] then task.spawn(PageHooks[id]) end
    do -- cards pop in one after another
        local items = {}
        for _, ch in ipairs(pg:GetChildren()) do if ch:IsA("GuiObject") then items[#items + 1] = ch end end
        table.sort(items, function(p, q) return p.LayoutOrder < q.LayoutOrder end)
        for k, ch in ipairs(items) do
            if k > 7 then break end
            local sc = ch:FindFirstChild("PressScale") or new("UIScale", { Name = "PressScale", Parent = ch })
            sc.Scale = 0.95
            task.delay(0.03 + k * 0.025, function() tw(sc, 0.35, { Scale = 1 }, Enum.EasingStyle.Quint) end)
        end
    end
    fitPanel()
    if not PanelOpen then
        PanelOpen = true
        play("open")
        Panel.Visible = true
        PanelScale.Scale = 0.9
        Panel.Position = panelPos(40)
        tw(Panel, 0.5, { Position = panelPos(0) })
        tw(PanelScale, 0.5, { Scale = 1 }, Enum.EasingStyle.Back)
    else
        -- slide the new page in from the side you moved toward
        local dir = (SB.tabIndex[id] or 0) >= (SB.tabIndex[prevTab or ""] or 0) and 1 or -1
        play("tab")
        pg.Position = UDim2.fromOffset(0, dir * 34)
        tw(pg, 0.45, { Position = UDim2.fromOffset(0, 0) }, Enum.EasingStyle.Quint)
        SB.ptBase = SB.ptBase or PTitle.Position
        PTitle.Position = SB.ptBase + UDim2.fromOffset(0, dir * 8)
        tw(PTitle, 0.4, { Position = SB.ptBase }, Enum.EasingStyle.Quint)
        PTitle.TextTransparency, PSub.TextTransparency = 1, 1
        tw(PTitle, 0.25, { TextTransparency = 0 })
        tw(PSub, 0.35, { TextTransparency = 0 })
    end
    local hs = new("UIScale", { Scale = 0.6, Parent = HeadIconBox })
    tw(hs, 0.4, { Scale = 1 }, Enum.EasingStyle.Back)
    task.delay(0.41, function() hs:Destroy() end)
    SB.moveSel()
end
PClose.MouseEnter:Connect(function() play("hover") tw(PClose, 0.15, { BackgroundColor3 = Theme.Bad }) paint(PCloseIc, Color3.new(1, 1, 1)) end)
PClose.MouseLeave:Connect(function() tw(PClose, 0.2, { BackgroundColor3 = Theme.Card }) paint(PCloseIc, Theme.Sub) end)
PClose.MouseButton1Click:Connect(function() play("click") closePanel() end)

-- ================= BOTTOM DOCK (icons grow and neighbors slide apart, like macOS) =================
local DOCK_W = SB.BW
local MID = DOCK_W / 2 -- icons are centred horizontally in the vertical bar and never grow outside it
local GAP = 4
local Sel = new("Frame", { Name = "Sel", Size = UDim2.fromScale(1, 1), BackgroundColor3 = Theme.Accent, BackgroundTransparency = 1, BorderSizePixel = 0, ZIndex = 0 }, { corner(14) })
local SelBar = new("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, -6, 0.5, 0), Size = UDim2.fromOffset(4, 0),
    BackgroundColor3 = Theme.Accent, BorderSizePixel = 0, Parent = Sel }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
onAccent(function(a) Sel.BackgroundColor3 = a SelBar.BackgroundColor3 = a end)
function SB.moveSel()
    local b = PanelOpen and CurrentTab and TabBtns[CurrentTab]
    if b and not SB.Collapsed then
        if Sel.Parent ~= b.btn then
            Sel.Parent = b.btn
            Sel.BackgroundTransparency = 1
            SelBar.Size = UDim2.fromOffset(4, 0)
        end
        tw(Sel, 0.3, { BackgroundTransparency = 0.7 })
        tw(SelBar, 0.45, { Size = UDim2.fromOffset(4, 18) }, Enum.EasingStyle.Back)
    else
        tw(Sel, 0.2, { BackgroundTransparency = 1 })
        tw(SelBar, 0.2, { Size = UDim2.fromOffset(4, 0) })
    end
end

local ICON_C = Color3.fromRGB(232, 235, 244) -- light icons on the dark bar (re-tinted by the theme below)
local GlassTint = Color3.new(1, 1, 1)         -- tab glass / outline / glow tint (follows the theme) -- dark slate icons read clearly on the light glass
local Order = {}
local x = 64
local Dividers = {}
do -- ONE hover pill that glides between tabs (spring driven every frame, never restarted tweens)
    local pf = new("Frame", { Name = "HoverPill", AnchorPoint = Vector2.new(0.5, 0.5), Size = UDim2.fromOffset(40, 40), Position = UDim2.fromOffset(MID, 60),
        BackgroundColor3 = Color3.new(1, 1, 1), BackgroundTransparency = 1, BorderSizePixel = 0, Visible = false, Parent = Side }, { corner(14) })
    local pst = stroke(Color3.new(1, 1, 1), 1.2, 1) -- kept invisible (no ring on hover); the pill is a clean filled glass tile exactly the tab's size
    pst.Parent = pf
    SB.pill = { f = pf, st = pst, y = 60, yv = 0, a = 0, av = 0, ty = 60 }
end
for _, t in ipairs(TABS) do
    if t == "divider" then
        local d = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(MID, x + 4), Size = UDim2.fromOffset(16, 3), BackgroundColor3 = Color3.fromRGB(200, 205, 220), BackgroundTransparency = 0.6, BorderSizePixel = 0, Parent = Side },
            { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        Dividers[#Dividers + 1] = d
        Order[#Order + 1] = { d = d }
        x = x + 8 + GAP
    else
        local b = { hovered = false, s = 1, baseX = x, id = t.id }
        local btn = new("TextButton", { Text = "", AutoButtonColor = false, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(MID, x + 20), Size = UDim2.fromOffset(40, 40),
            BackgroundColor3 = Color3.new(1, 1, 1), BackgroundTransparency = 0.86, Parent = Side }, { corner(14) })
        local bst = stroke(Color3.new(1, 1, 1), 1, 0.7)
        bst.Parent = btn
        new("UIGradient", { Rotation = 90, Color = ColorSequence.new(Color3.new(1, 1, 1), Color3.fromRGB(200, 206, 225)),
            Transparency = NumberSequence.new(0, 0.3), Parent = btn }) -- glass sheen: lighter at the top
        local ic = makeIcon(t.icon, btn, 32, ICON_C) -- bigger so the detail shows; the picture icons are 96px so they stay sharp
        ic.Position = UDim2.fromScale(0.5, 0.5)
        -- every line in the icon the same 2px weight: outlines and the solid bars/dots alike
        for _, d in ipairs(ic:GetDescendants()) do
            if d:IsA("UIStroke") then d.Thickness = 1.38 -- x1.45 icon scale = 2px on screen
            elseif d:IsA("Frame") and d.BackgroundTransparency < 1 then
                local sz = d.Size
                d.Size = UDim2.fromOffset(math.max(1.38, math.floor(sz.X.Offset + 0.5)), math.max(1.38, math.floor(sz.Y.Offset + 0.5)))
            end
        end
        local icScale = ic:FindFirstChildOfClass("UIScale")
        local base = icScale.Scale
        local lbl = label(btn, t.title, 14, Theme.Icon, Enum.Font.GothamMedium, { Visible = false })
        local glow = new("Frame", { Name = "Glow", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.new(1, 0, 1, 0), BackgroundColor3 = Theme.Accent,
            BackgroundTransparency = 1, ZIndex = 0, Parent = btn }, { corner(14), new("UIStroke", { Color = Theme.Accent, Thickness = 3, Transparency = 1 }) })
        local glowOuter = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.new(1, 14, 1, 14), BackgroundColor3 = Theme.Accent,
            BackgroundTransparency = 1, ZIndex = 0, Parent = btn }, { corner(20) })
        glow.BackgroundColor3, glow.UIStroke.Color, glowOuter.BackgroundColor3 = Color3.new(1, 1, 1), Color3.new(1, 1, 1), Color3.new(1, 1, 1)
        function b.refresh(hov)
            -- hover visuals are spring driven per frame (see the dock loop); this only sets state + colours
            b.active = CurrentTab == t.id and PanelOpen
            glow.BackgroundTransparency, glow.UIStroke.Transparency, glowOuter.BackgroundTransparency = 1, 1, 1
            btn.BackgroundColor3, bst.Color = GlassTint, GlassTint
            paint(ic, b.active and Theme.Accent:Lerp(Color3.new(1, 1, 1), 0.25) or ICON_C, 0.22) -- bright white, your colour when the tab is open
        end
        b.bst = bst
        btn.MouseEnter:Connect(function() b.hovered = true SB.hoverB = b play("hover") showTip(btn, t.title) end)
        btn.MouseLeave:Connect(function() b.hovered = false if SB.hoverB == b then SB.hoverB = nil hideTip() end end)
        btn.MouseButton1Click:Connect(function()
            play("click")
            hideTip()
            b.flashT = tick() -- click = a soft brightness flash on the tab only (no ring, no hop, no movement)
            openTab(t.id)
            task.delay(0.05, function() b.refresh(b.hovered) end)
        end)
        b.btn, b.lbl, b.icScale, b.base = btn, lbl, icScale, base
        b.mag = { Scale = 1 }
        TabBtns[t.id] = b
        Order[#Order + 1] = { b = b }
        x = x + 40 + GAP
    end
end
local DockClock
local function applyBarTheme(a) -- THEME → the whole bar: charcoal glass tinted with the theme colour, light tinted icons so they stay readable on every theme
    local on = Saved.accent ~= 1 -- Default stays neutral charcoal
    Side.BackgroundColor3 = on and Color3.fromRGB(30, 31, 36):Lerp(a, 0.24) or Color3.fromRGB(30, 31, 36)
    GlassTint = on and a:Lerp(Color3.new(1, 1, 1), 0.35) or Color3.new(1, 1, 1)
    ICON_C = a:Lerp(Color3.new(1, 1, 1), on and 0.8 or 0.92)
    local ds = Side:FindFirstChildOfClass("UIStroke")
    if ds then ds.Color = GlassTint end
    local sh = Side:FindFirstChild("GlassShine")
    if sh then sh.BackgroundColor3 = GlassTint end
    for _, d in ipairs(Dividers) do d.BackgroundColor3 = ICON_C end
    if DockClock then
        DockClock.BackgroundColor3 = GlassTint
        local cs = DockClock:FindFirstChildOfClass("UIStroke") if cs then cs.Color = GlassTint end
        if DockClock:FindFirstChild("T") then DockClock.T.TextColor3 = ICON_C DockClock.S.TextColor3 = ICON_C:Lerp(Color3.fromRGB(30, 31, 36), 0.35) end
    end
end
onAccent(applyBarTheme)
onAccent(function() refreshTabs() end)
DockClock = new("Frame", { Position = UDim2.fromOffset(4, x + 2), Size = UDim2.fromOffset(48, 40), BackgroundColor3 = Color3.new(1, 1, 1), BackgroundTransparency = 0.86, Parent = Side }, { corner(14), stroke(Color3.new(1, 1, 1), 1, 0.7),
    new("UIGradient", { Rotation = 90, Transparency = NumberSequence.new(0, 0.3) }) })
label(DockClock, "", 13, ICON_C, Enum.Font.GothamBlack, { Name = "T", Position = UDim2.fromOffset(0, 4), Size = UDim2.new(1, 0, 0, 18), TextXAlignment = Enum.TextXAlignment.Center })
label(DockClock, "", 9, Color3.fromRGB(170, 176, 195), Enum.Font.GothamBold, { Name = "S", Position = UDim2.fromOffset(0, 22), Size = UDim2.new(1, 0, 0, 14), TextXAlignment = Enum.TextXAlignment.Center })
applyBarTheme(Theme.Accent)
task.spawn(function()
    while Gui.Parent do
        DockClock.T.Text = (os.date("%I:%M"):gsub("^0", ""))
        DockClock.S.Text = Stat.fps .. " FPS"
        task.wait(1)
    end
end)
local FULL_H = x + 80 -- length of the bar (top to bottom)
SB.FULL_H = FULL_H
for _, it in ipairs(Order) do if it.b then it.b.baseRel = it.b.baseX + 20 - FULL_H / 2 end end
local ExpBtn = new("Frame", { Visible = false, Parent = Side })
local ExpIc = ExpBtn
local _unused = ExpIc

-- every frame: lay the icons out left to right so nothing overlaps (no zooming, so they never shimmer)
do -- thin glass rim on the dock: bright at the top edge, fading toward the bottom
    local ds = Side:FindFirstChildOfClass("UIStroke")
    if ds and not ds:FindFirstChildOfClass("UIGradient") then
        new("UIGradient", { Rotation = 90, Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0), NumberSequenceKeypoint.new(0.5, 0.45), NumberSequenceKeypoint.new(1, 0.8) }), Parent = ds })
    end
end
local lastH = tick()
bind(RunService.RenderStepped, function()
    local nowH = tick()
    local dtH = math.min(nowH - lastH, 0.1)
    lastH = nowH
    do -- bar length glides between full and minimized (critically damped, no restarted tweens)
        local hT = SB.Collapsed and SB.COLL_H or FULL_H
        SB.h, SB.hv = SB.spring(SB.h or hT, SB.hv or 0, hT, 18, dtH)
        if math.abs(SB.h - hT) < 0.3 and math.abs(SB.hv) < 0.5 then SB.h, SB.hv = hT, 0 end
        SideWrap.Size = UDim2.fromOffset(DOCK_W, math.floor(SB.h + 0.5))
    end
    if SB.Collapsed or not SB.Visible then return end
    local m = UIS:GetMouseLocation()
    local gp = Gui.AbsolutePosition
    local dsc = SideWrap:FindFirstChildOfClass("UIScale")
    local scale = dsc and dsc.Scale or 1
    local left = SideWrap.AbsolutePosition.X - gp.X
    local top = SideWrap.AbsolutePosition.Y - gp.Y
    local centerX = left + SideWrap.AbsoluteSize.X / 2
    local inside = m.Y > top - 10 and m.Y < top + SideWrap.AbsoluteSize.Y + 10 and m.X > left - 20 and m.X < left + SideWrap.AbsoluteSize.X + 20
    if inside ~= SB.dockLit then
        SB.dockLit = inside
        tw(Side, 0.35, { BackgroundTransparency = inside and 0.05 or 0.12 })
        local ds = Side:FindFirstChildOfClass("UIStroke")
        if ds then tw(ds, 0.3, { Color = GlassTint, Transparency = inside and 0.5 or 0.7 }) end
    end
    local xx = 64
    local now = tick()
    local _ = centerX
    for _, it in ipairs(Order) do
        if it.d then
            it.d.Position = UDim2.fromOffset(MID, xx + 4)
            xx = xx + 8 + GAP
        else
            local b = it.b
            b.s, b.mag.Scale = 1, 1
            -- liquid hover: the tab under the mouse swells, its neighbours swell a little, all eased every frame
            local target = 0
            if b.hovered then target = 1 end -- only the tab under the mouse grows
            if b.active == nil then b.active = CurrentTab == b.id and PanelOpen end
            local k0, kv = b.k or 0, b.kv or 0
            k0, kv = SB.spring(k0, kv, target, 22, dtH)
            b.k, b.kv = k0, kv
            if math.abs(b.k - target) < 0.002 and math.abs(kv) < 0.02 then b.k, b.kv = target, 0 end
            local a0, av0 = SB.spring(b.a or 0, b.av or 0, b.active and 1 or 0, 16, dtH)
            b.a, b.av = math.clamp(a0, 0, 1), av0
            local kc = math.clamp(b.k, 0, 1.15)
            local cov = math.clamp(math.max(b.a, b.k), 0, 1) -- the tab's own grey glass + 1px outline fade out under the pill, so the highlight is the ONLY thing you see (no grey rim / inner grey)
            b.btn.BackgroundTransparency = 0.86 + 0.14 * cov
            b.bst.Transparency = 0.7 + 0.3 * cov
            if b.flashT then b.btn.BackgroundTransparency = b.btn.BackgroundTransparency * (1 - 0.35 * math.sin(math.clamp((now - b.flashT) / 0.5, 0, 1) * math.pi)) end -- brightness-only click flash
            local zoom = 1 + 0.0 * kc -- 40px tabs, 6px gaps: a 48px tab still clears a 40px neighbour (46px between centres) even mid-hand-off
            local w = 40 -- the tab itself NEVER changes size or place (no neighbour shifts, no hitbox flicker); only the icon inside eases a touch
            local flash = 0
            if b.flashT then
                local fk = (now - b.flashT) / 0.5
                if fk < 1 then flash = math.sin(fk * math.pi) else b.flashT = nil end
            end
            b.btn.Size = UDim2.fromOffset(w, w)
            b.btn.Position = UDim2.fromOffset(MID, math.floor(xx + 20 + 0.5))
            b.icScale.Scale = b.base * zoom
            b.cx = math.floor(xx + 20 + 0.5)
            xx = xx + 40 + GAP
        end
    end
    do -- the single hover pill + tooltip: critically-damped springs, frame-rate independent
        local P, hb = SB.pill, SB.hoverB
        local want = (hb and not SB.Expanded) and 1 or 0
        if hb and hb.cx then
            if P.a < 0.03 then P.y, P.yv = hb.cx, 0 end -- fresh hover: appear in place, then glide for later moves (cx = the tab's centre, measured down the bar)
            P.ty = hb.cx
        end
        P.y, P.yv = SB.spring(P.y, P.yv, P.ty, 20, dtH)
        P.a, P.av = SB.spring(P.a, P.av, want, 18, dtH)
        local al = math.clamp(P.a, 0, 1)
        P.f.Visible = al > 0.01
        P.f.Size = UDim2.fromOffset(40, 40) -- constant size: it only glides, never pulses
        P.f.Position = UDim2.fromOffset(MID, P.y)
        P.f.BackgroundColor3, P.st.Color = GlassTint, GlassTint
        P.f.BackgroundTransparency = 1 - 0.3 * al
        P.st.Transparency = 1
        -- tooltip
        local T = SB
        local tb = hb and hb.btn or T.tipBtn
        if tb and tb.Parent then
            local ap, as = tb.AbsolutePosition, tb.AbsoluteSize
            T.tipTY = ap.Y - gp.Y + as.Y / 2
        end
        local ton = T.tipOn and 1 or 0
        T.tipA = T.tipA or 0
        if (T.tipA or 0) < 0.03 and ton == 1 then T.tipY, T.tipYv = T.tipTY, 0 end
        T.tipY, T.tipYv = SB.spring(T.tipY or T.tipTY or 0, T.tipYv or 0, T.tipTY or 0, 22, dtH)
        T.tipA, T.tipAv = SB.spring(T.tipA, T.tipAv or 0, ton, 18, dtH)
        local ta = math.clamp(T.tipA, 0, 1)
        Tip.Visible = ta > 0.01
        if Tip.Visible then
            Tip.Position = UDim2.fromOffset(left - 20 * scale + (1 - ta) * 8, T.tipY) -- pops out to the LEFT of the bar and slides in from the bar
            Tip.BackgroundTransparency = 1 - ta
            TipText.TextTransparency = 1 - ta
        end
    end
    DockClock.Position = UDim2.fromOffset(4, xx + 2)
    -- keep the whole bar on whole pixels (a half-pixel spot makes every icon look soft); only once it has settled at the edge
    local sp = SideWrap.Position
    if sp.X.Scale == 1 and math.abs(sp.X.Offset + SB.MARGIN) < 0.8 and sp.Y.Scale == 0.5 and SB.h == FULL_H then
        local ax, ay = SideWrap.AbsolutePosition.X, SideWrap.AbsolutePosition.Y
        local fx, fy = ax - math.floor(ax + 0.5), ay - math.floor(ay + 0.5)
        if math.abs(fx) > 0.01 or math.abs(fy) > 0.01 then SideWrap.Position = UDim2.new(1, sp.X.Offset - fx, 0.5, sp.Y.Offset - fy) end
    end
end)

if not SZN_REAL.off then -- snow piled on the dock (Christmas) + a string of season lights hanging under it (never covers icons)
    local SNOW = SZN_REAL.cap or Color3.fromRGB(245, 248, 255)
    local cap = new("Frame", { Position = UDim2.fromOffset(8, -5), Size = UDim2.new(1, -16, 0, 9), BackgroundColor3 = SNOW, BorderSizePixel = 0, ZIndex = 1, Parent = SideWrap }, { corner(5) })
    for _, p in ipairs({ { 0.06, 8 }, { 0.22, 12 }, { 0.41, 9 }, { 0.6, 13 }, { 0.78, 9 }, { 0.94, 7 } }) do
        new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(p[1], 0, 0, 1), Size = UDim2.fromOffset(p[2] + 4, math.floor(p[2] * 0.8)), BackgroundColor3 = SNOW,
            BorderSizePixel = 0, ZIndex = 1, Parent = cap }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
    end
    for _, p in ipairs({ 0.15, 0.5, 0.85 }) do -- little drips
        new("Frame", { Position = UDim2.new(p, 0, 1, -2), Size = UDim2.fromOffset(4, 7), BackgroundColor3 = SNOW, BorderSizePixel = 0, ZIndex = 1, Parent = cap }, { corner(2) })
    end
    cap.Visible = SZN_REAL.cap ~= nil and seasonOn()
    local cols = SZN_REAL.lights
    local bulbs = {}
    local n = 16
    for i = 1, n do -- the string of lights hangs down the LEFT side of the bar (the right side is against the screen edge)
        local fx = i / (n + 1)
        local sag = math.sin(fx * math.pi * 3) * 3
        local bb = new("Frame", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(0, -(3 + sag), fx, 0), Size = UDim2.fromOffset(9, 6),
            BackgroundColor3 = cols[(i - 1) % #cols + 1], BorderSizePixel = 0, ZIndex = 2, Parent = SideWrap }, { corner(3) })
        new("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(1, -1, 0.5, 0), Size = UDim2.fromOffset(3, 4), BackgroundColor3 = SZN_REAL.wire, BorderSizePixel = 0, Parent = bb })
        bulbs[i] = bb
    end
    bind(RunService.RenderStepped, function()
        local t = tick()
        local show = not SB.Collapsed and seasonOn()
        for i, bb in ipairs(bulbs) do
            bb.Visible = show
            bb.BackgroundTransparency = (math.sin(t * 2.6 + i * 2.1) + 1) * 0.3
        end
        cap.Visible = show and SZN_REAL.cap ~= nil
    end)
end
do -- shrink the dock on narrow screens
    local sc = new("UIScale", { Parent = SideWrap })
    if Saved.dockLayout ~= 2 then Saved.dockLayout = 2 Saved.dockSize = 0.8 save() end -- one-time: vertical right-side bar, 0.8 = ~45px wide on a 1920x1080 screen
    local function fit()
        local vp = workspace.CurrentCamera.ViewportSize
        sc.Scale = math.clamp(math.clamp((vp.Y - 40) / (FULL_H + 40), 0.5, 1) * math.clamp(tonumber(Saved.dockSize) or 0.8, 0.5, 1.1), 0.4, 1.1)
        fitPanel()
        if PanelOpen then Panel.Position = panelPos(0) end
    end
    State.fitDock = fit
    fit()
    bind(workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"), fit)
end
do
    local b = TabBtns.Players
    local badge = new("TextLabel", { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, 5, 0, -5), Size = UDim2.fromOffset(18, 18), BackgroundColor3 = Theme.Accent,
        Text = "", TextColor3 = Color3.new(1, 1, 1), TextSize = 9, Font = Enum.Font.GothamBold, ZIndex = 3, Parent = b.btn },
        { new("UICorner", { CornerRadius = UDim.new(1, 0) }), new("UIStroke", { Color = Theme.Bar, Thickness = 2, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }) })
    local bs = new("UIScale", { Parent = badge })
    onAccent(function(a) badge.BackgroundColor3 = a end)
    local function upd()
        local n = #Players:GetPlayers()
        badge.Text = n > 99 and "99+" or tostring(n)
        bs.Scale = 0.4
        tw(bs, 0.5, { Scale = 1 }, Enum.EasingStyle.Elastic)
    end
    upd()
    bind(Players.PlayerAdded, upd)
    bind(Players.PlayerRemoving, function() task.defer(upd) end)
end
SideWrap.Size = UDim2.fromOffset(DOCK_W, FULL_H)

Logo.MouseEnter:Connect(function() play("hover") tw(LogoScale, 0.3, { Scale = 1.06 }) showTip(Logo, SB.Collapsed and "Open dock" or "Minimize dock") end)
Logo.MouseLeave:Connect(function() tw(LogoScale, 0.25, { Scale = 1 }) hideTip() end)
function SB.toggleCollapse()
    play("click")
    hideTip()
    SB.Collapsed = not SB.Collapsed
    if SB.Collapsed then closePanel() end
    for _, b in pairs(TabBtns) do b.btn.Visible = not SB.Collapsed end
    DockClock.Visible = not SB.Collapsed
    for _, d in ipairs(Dividers) do d.Visible = not SB.Collapsed end
    if SB.chevIc then tw(SB.chevIc, 0.4, { Rotation = SB.Collapsed and 180 or 0 }, Enum.EasingStyle.Back) end -- > tucks the bar toward the edge, < pulls it back out
    SB.moveSel()
    LogoScale.Scale = 0.8
    tw(LogoScale, 0.6, { Scale = 1.08 }, Enum.EasingStyle.Elastic)
end
Logo.MouseButton1Click:Connect(SB.toggleCollapse)
do -- chevron at the bottom of the bar: minimize / expand (points right = tuck away, left = bring back)
    local cb = new("TextButton", { Name = "Chevron", Text = "", AutoButtonColor = false, AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -6),
        Size = UDim2.fromOffset(40, 28), BackgroundColor3 = GlassTint, BackgroundTransparency = 0.86, Parent = Side }, { corner(14) })
    local cst = stroke(GlassTint, 1, 0.7)
    cst.Parent = cb
    local cic = makeIcon("chev", cb, 14, ICON_C)
    cic.Position = UDim2.fromScale(0.5, 0.5)
    SB.chevIc = cic
    onAccent(function() cb.BackgroundColor3, cst.Color = GlassTint, GlassTint paint(cic, ICON_C) end)
    cb.MouseEnter:Connect(function() play("hover") tw(cb, 0.15, { BackgroundTransparency = 0.7 }) showTip(cb, SB.Collapsed and "Expand dock" or "Minimize dock") end)
    cb.MouseLeave:Connect(function() tw(cb, 0.2, { BackgroundTransparency = 0.86 }) hideTip() end)
    cb.MouseButton1Click:Connect(SB.toggleCollapse)
end

------------------------------------------------------------------ SHADERS WINDOW
local ShaderWin, openShaders, closeShaders
do
ShaderWin = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(330, 440), ClipsDescendants = true,
    BackgroundColor3 = Theme.Bg, Visible = false, ZIndex = 5, Parent = Gui }, { corner(20) })
local ShaderOpen = false
innerBorder(ShaderWin, 20, 0.1)
local SWScale = new("UIScale", { Parent = ShaderWin })
glowBorder(ShaderWin, 20, 4)
local SWGlow = new("Frame", { Size = UDim2.new(1, 0, 0, 120), BackgroundColor3 = Theme.Accent, BorderSizePixel = 0, Parent = ShaderWin }, {
    new("UIGradient", { Rotation = 90, Transparency = NumberSequence.new(0.75, 1) }) })
onAccent(function(a) SWGlow.BackgroundColor3 = a end)
local SWHead = new("Frame", { Size = UDim2.new(1, 0, 0, 70), BackgroundTransparency = 1, Active = true, Parent = ShaderWin })
local SWIconBox = new("Frame", { Position = UDim2.fromOffset(16, 16), Size = UDim2.fromOffset(40, 40), BackgroundColor3 = Theme.Accent, Parent = SWHead }, {
    corner(12), new("UIGradient", { Rotation = 45, Color = ColorSequence.new(Color3.new(1, 1, 1), Color3.fromRGB(150, 150, 160)) }) })
onAccent(function(a) SWIconBox.BackgroundColor3 = a end)
local SWSun = makeIcon("sun", SWIconBox, 22, Color3.new(1, 1, 1))
SWSun.Position = UDim2.fromScale(0.5, 0.5)
label(SWHead, "Shaders", 19, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(66, 16), Size = UDim2.fromOffset(180, 22) })
local SWStatus = label(SWHead, "Off", 12, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(66, 38), Size = UDim2.fromOffset(200, 16) })
local SWClose = new("TextButton", { Text = "", AutoButtonColor = false, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -14, 0, 20),
    Size = UDim2.fromOffset(32, 32), BackgroundColor3 = Theme.Card, Parent = SWHead }, { corner(10) })
local SWCloseIc = makeIcon("close", SWClose, 13, Theme.Sub)
SWCloseIc.Position = UDim2.fromScale(0.5, 0.5)
draggable(SWHead, ShaderWin)
addMotes(ShaderWin, 120, 12)
local SWBody = new("ScrollingFrame", { Position = UDim2.fromOffset(0, 72), Size = UDim2.new(1, 0, 1, -72), BackgroundTransparency = 1, BorderSizePixel = 0,
    ScrollBarThickness = 3, ScrollBarImageColor3 = Theme.Stroke, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y,
    ScrollingDirection = Enum.ScrollingDirection.Y, Parent = ShaderWin }, {
    new("UIListLayout", { Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder }),
    new("UIPadding", { PaddingLeft = UDim.new(0, 14), PaddingRight = UDim.new(0, 14), PaddingTop = UDim.new(0, 2), PaddingBottom = UDim.new(0, 16) }),
})
bind(RunService.RenderStepped, function(dt) if ShaderWin.Visible then SWSun.Rotation = (SWSun.Rotation + dt * 25) % 360 end end)

local function updateShaderStatus()
    if not Shader.On then SWStatus.Text = "Off — pick a preset or flip the switch"
    elseif Shader.Preset then SWStatus.Text = "On · " .. Shader.Preset
    else SWStatus.Text = "On · no preset selected" end
    SWStatus.TextColor3 = Shader.On and Theme.Accent or Theme.Sub
end
onAccent(function() updateShaderStatus() end)
local presetToggles = {}
local timeSlider, intSlider
toggle({ parent = SWBody, id = "Shaders", text = "Shaders", desc = "Master switch · presets below", cb = function(v)
    if v then
        if not Shader.Preset then Shader.Preset = Shader.Last end
        Shader.enable()
        for n, t in pairs(presetToggles) do t:Set(n == Shader.Preset, true) end
        notify("Shaders on", Shader.Preset .. " preset applied.")
    else
        Shader.disable()
        for _, t in pairs(presetToggles) do t:Set(false, true) end
        notify("Shaders off", "Game lighting restored.")
    end
    updateShaderStatus()
end })
section(SWBody, "PRESETS")
local PRESET_UI = {
    { "Realistic", "Natural light & bloom",   ColorSequence.new(C(70, 130, 210), C(235, 225, 200)) },
    { "Cartoony",  "Bright & punchy",         ColorSequence.new(C(40, 200, 255), C(255, 235, 70)) },
    { "Aesthetic", "Pastel sky, giant sun",   ColorSequence.new(C(255, 140, 210), C(140, 110, 255)) },
    { "Sunset",    "Golden hour glow",        ColorSequence.new(C(255, 110, 60), C(120, 60, 160)) },
}
local tileGrid = new("Frame", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, LayoutOrder = nextO(), Parent = SWBody }, {
    new("UIGridLayout", { CellSize = UDim2.new(0.5, -5, 0, 88), CellPadding = UDim2.fromOffset(10, 10), SortOrder = Enum.SortOrder.LayoutOrder }) })
local function presetTile(i, p, cb)
    local t = new("TextButton", { Text = "", AutoButtonColor = false, BackgroundColor3 = Color3.new(1, 1, 1), LayoutOrder = i, ClipsDescendants = true, Parent = tileGrid },
        { corner(14), new("UIGradient", { Color = p[3], Rotation = 35 }) })
    local st = new("UIStroke", { Color = Color3.new(1, 1, 1), Thickness = 2, Transparency = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border, Parent = t })
    -- little sun emblem
    local orb = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(24, 24), Size = UDim2.fromOffset(14, 14), BackgroundColor3 = Color3.new(1, 1, 1),
        BackgroundTransparency = 0.1, Parent = t }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
    local orbGlow = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(24, 24), Size = UDim2.fromOffset(26, 26), BackgroundColor3 = Color3.new(1, 1, 1),
        BackgroundTransparency = 0.75, Parent = t }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
    local shade = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(0, 0, 0), BorderSizePixel = 0, Parent = t },
        { corner(14), new("UIGradient", { Rotation = 90, Transparency = NumberSequence.new(1, 0.25) }) })
    local dim = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(0, 0, 0), BackgroundTransparency = 0.45, BorderSizePixel = 0, Parent = t }, { corner(14) })
    label(t, p[1], 15, Color3.new(1, 1, 1), Enum.Font.GothamBold, { Position = UDim2.fromOffset(12, 48), Size = UDim2.new(1, -20, 0, 18), ZIndex = 2 })
    label(t, p[2], 11, Color3.fromRGB(230, 230, 235), Enum.Font.GothamMedium, { Position = UDim2.fromOffset(12, 66), Size = UDim2.new(1, -20, 0, 14), ZIndex = 2, TextTruncate = Enum.TextTruncate.AtEnd })
    local chip = new("TextLabel", { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -9, 0, 9), Size = UDim2.fromOffset(36, 18), BackgroundColor3 = Color3.new(0, 0, 0),
        BackgroundTransparency = 0.5, Text = "OFF", TextColor3 = Color3.fromRGB(220, 220, 225), TextSize = 10, Font = Enum.Font.GothamBold, ZIndex = 2, Parent = t }, { corner(9) })
    local obj = { Value = false }
    local function visual()
        local on = obj.Value
        tw(st, 0.3, { Transparency = on and 0 or 1 })
        tw(dim, 0.3, { BackgroundTransparency = on and 1 or 0.45 })
        tw(chip, 0.3, { BackgroundColor3 = on and Color3.new(1, 1, 1) or Color3.new(0, 0, 0), BackgroundTransparency = on and 0 or 0.5, TextColor3 = on and Color3.fromRGB(20, 20, 25) or Color3.fromRGB(220, 220, 225) })
        chip.Text = on and "ON" or "OFF"
        tw(orb, 0.45, { Size = on and UDim2.fromOffset(18, 18) or UDim2.fromOffset(14, 14) }, Enum.EasingStyle.Back)
    end
    function obj:Set(v, silent)
        v = not not v
        if v == obj.Value then return end
        obj.Value = v
        visual()
        if not silent then task.spawn(cb, v) end
    end
    t.MouseEnter:Connect(function() play("hover") if not obj.Value then tw(dim, 0.2, { BackgroundTransparency = 0.25 }) tw(st, 0.2, { Transparency = 0.6 }) end end)
    t.MouseLeave:Connect(function() if not obj.Value then tw(dim, 0.25, { BackgroundTransparency = 0.45 }) tw(st, 0.25, { Transparency = 1 }) end end)
    t.MouseButton1Click:Connect(function()
        play(obj.Value and "off" or "on")
        press(t)
        local m = UIS:GetMouseLocation()
        ripple(t, m.X, m.Y)
        obj:Set(not obj.Value)
    end)
    bind(RunService.RenderStepped, function()
        if not ShaderWin.Visible then return end
        local s2 = 26 + math.sin(tick() * 2 + i) * 4 + (obj.Value and 8 or 0)
        orbGlow.Size = UDim2.fromOffset(s2, s2)
    end)
    return obj
end
for i, p in ipairs(PRESET_UI) do
    local name = p[1]
    presetToggles[name] = presetTile(i, p, function(v)
        if v then
            for n, t in pairs(presetToggles) do if n ~= name then t:Set(false, true) end end
            Shader.Preset, Shader.Last, Shader.Time = name, name, nil
            if timeSlider then timeSlider:Set(PRESETS[name].props.ClockTime) end
            if Shader.On then Shader.apply() notify("Preset on", name) else Toggles.Shaders:Set(true) end
        elseif Shader.Preset == name then
            -- turning a preset off leaves the Shaders switch alone
            Shader.Preset = nil
            Shader.apply()
            notify("Preset off", name .. " turned off · Shaders still on")
        end
        updateShaderStatus()
    end)
end
SB.presets = presetToggles
section(SWBody, "TUNING")
intSlider = slider(SWBody, "Intensity", 0, 200, 100, 5, "%", function(v)
    Shader.Intensity = v / 100
    Shader.scaleFx()
end)
local function clockFmt(v)
    local hh = math.floor(v) % 24
    local mm = math.floor((v - math.floor(v)) * 60 + 0.5) % 60
    local ap = hh >= 12 and "PM" or "AM"
    local h12 = hh % 12
    if h12 == 0 then h12 = 12 end
    return string.format("%d:%02d %s", h12, mm, ap)
end
timeSlider = slider(SWBody, "Time of Day", 0, 24, PRESETS.Realistic.props.ClockTime, 0.25, "", function(v)
    Shader.Time = v
    if Shader.On and Shader.Preset then pcall(function() Lighting.ClockTime = v end) end
end, clockFmt)
button(SWBody, "Reset tuning", "Back to the preset's own look", function()
    Shader.Intensity, Shader.Time = 1, nil
    intSlider:Set(100)
    timeSlider:Set(PRESETS[Shader.Preset or Shader.Last].props.ClockTime)
    Shader.apply()
end)
updateShaderStatus()

openShaders = function()
    if ShaderOpen then return end
    ShaderOpen = true
    play("open")
    local vp = workspace.CurrentCamera.ViewportSize
    ShaderWin.Size = UDim2.fromOffset(math.min(340, vp.X - 30), math.min(560, vp.Y - 30))
    ShaderWin.Visible = true
    SWScale.Scale = 0.86
    tw(SWScale, 0.5, { Scale = 1 }, Enum.EasingStyle.Back)
end
closeShaders = function()
    play("close")
    ShaderOpen = false
    tw(SWScale, 0.2, { Scale = 0.86 })
    task.delay(0.21, function() if not ShaderOpen then ShaderWin.Visible = false end end)
end
SWClose.MouseEnter:Connect(function() play("hover") tw(SWClose, 0.15, { BackgroundColor3 = Theme.Bad }) paint(SWCloseIc, Color3.new(1, 1, 1)) end)
SWClose.MouseLeave:Connect(function() tw(SWClose, 0.2, { BackgroundColor3 = Theme.Card }) paint(SWCloseIc, Theme.Sub) end)
SWClose.MouseButton1Click:Connect(function() play("click") closeShaders() end)
end

------------------------------------------------------------------ COMMANDS
local function rejoin()
    notify("Rejoining", "Hang tight...")
    if #Players:GetPlayers() <= 1 then TeleportService:Teleport(game.PlaceId, LP)
    else TeleportService:TeleportToPlaceInstance(game.PlaceId, game.JobId, LP) end
end
local function serverHop()
    notify("Server hop", "Looking for another server...")
    task.spawn(function()
        local ok, res = pcall(function()
            return HttpService:JSONDecode(game:HttpGet(("https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=Desc&limit=100&excludeFullGames=true"):format(game.PlaceId)))
        end)
        if not ok or type(res) ~= "table" or not res.data then notify("Server hop failed", "Couldn't reach the server list.") return end
        local list = {}
        for _, s in ipairs(res.data) do
            if s.id ~= game.JobId and (s.playing or 0) < (s.maxPlayers or 0) then list[#list + 1] = s.id end
        end
        if #list == 0 then notify("No servers", "No other open servers right now.") return end
        TeleportService:TeleportToPlaceInstance(game.PlaceId, list[math.random(#list)], LP)
    end)
end
local function flip(id) local t = Toggles[id] if t then t:Set(not t.Value) notify(id, t.Value and "Enabled" or "Disabled") end end

local Commands = {
    { name = "shaders",    desc = "Open the shaders window",           run = function() openShaders() end },
    { name = "hide",       desc = "Hide a player (only for you)",      arg = "player", ask = "Who do you want to hide?", run = function(p) hidePlayer(p) end },
    { name = "unhide",     desc = "Show a hidden player again",        arg = "player", ask = "Who do you want to unhide?", onlyHidden = true, run = function(p) unhidePlayer(p) end },
    { name = "hideall",    desc = "Hide everyone in the server",       run = function() local n = 0 for _, p in ipairs(Players:GetPlayers()) do if p ~= LP and not Hidden[p] then hidePlayer(p, true) n = n + 1 end end notify("Hid " .. n .. " players") end },
    { name = "unhideall",  desc = "Show everyone again",               run = function() for p in pairs(Hidden) do unhidePlayer(p, true) end notify("Everyone is visible again") end },
    { name = "to",         desc = "Teleport to a player",              arg = "player", ask = "Who do you want to teleport to?", alias = { "tp", "goto" }, run = function(p) tpTo(p) end },
    { name = "spectate",   desc = "Watch a player's camera",           arg = "player", ask = "Who do you want to spectate?", alias = { "view" }, run = function(p) spectate(p) end },
    { name = "unspectate", desc = "Stop spectating",                   alias = { "unview" }, run = function() spectate(nil) notify("Stopped spectating") end },
    { name = "fly",        desc = "Open the fly menu and start flying", run = function() if State.openFlyGui then State.openFlyGui(true) else notify("Fly menu missing", "It didn't load. Flying without it.") if Toggles.Fly and not Toggles.Fly.Value then Toggles.Fly:Set(true) end end end },
    { name = "noclip",     desc = "Open Ghost Mode and walk through walls", run = function() if State.openNoclipGui then State.openNoclipGui(true) else flip("Noclip") end end },
    { name = "clicktp",    desc = "Toggle the Click TP tool",          run = function() flip("ClickTP") end },
    { name = "esp",        desc = "Open the ESP menu and turn ESP on",  run = function() if State.openESP then State.openESP(true) else flip("ESP") end end },
    { name = "fullbright", desc = "Toggle fullbright",                 run = function() flip("Fullbright") end },
    { name = "friends",    desc = "Open the Friends tab",              run = function() openTab("Friends") end },
    { name = "settings",   desc = "Open Settings",                     run = function() openTab("Settings") end },
    { name = "rejoin",     desc = "Rejoin this server",                alias = { "rj" }, run = rejoin },
    { name = "serverhop",  desc = "Jump to a different server",        alias = { "hop", "shop" }, run = serverHop },
    { name = "reset",      desc = "Respawn your character",            alias = { "re" }, run = function() local h = getHum() if h then h.Health = 0 end end },
}
------------------------------------------------------------------ EXTRA COMMANDS
;(function()
    local function add(t) Commands[#Commands + 1] = t end
    local function num(s, def) local n = tonumber(((s or ""):match("%-?%d+%.?%d*"))) return n or def end
    local function needChar() local r, h = getRoot(), getHum() if not (r and h) then notify("No character", "Wait until you spawn.") end return r, h end
    local function tpCF(cf)
        local r = needChar()
        if not r then return end
        State.LastPos = r.CFrame
        r.CFrame = cf
        r.AssemblyLinearVelocity = Vector3.new()
        tpEffect(cf.Position - Vector3.new(0, 2.9, 0))
    end
    local function rootOf(p) return p and p.Character and p.Character:FindFirstChild("HumanoidRootPart") end
    local function fmtV(v) return string.format("%.1f, %.1f, %.1f", v.X, v.Y, v.Z) end
    local function UGS() local u pcall(function() u = UserSettings():GetService("UserGameSettings") end) return u end
    local LocalParts = {}
    local Attach = { r = 8, speed = 2 }
    local AirPart, AirLevel
    local SpinBAV
    local XRay = {}
    local SavedPos, PrevVol
    local Anim = {}
    local FC = { on = false }
    local HHDefault
    local function stopAnims()
        local h = getHum()
        local an = h and (h:FindFirstChildOfClass("Animator") or h)
        if an then for _, t in ipairs(an:GetPlayingAnimationTracks()) do t:Stop(0.2) end end
        Active.remove("anim")
    end
    local function xrayOff()
        for p in pairs(XRay) do pcall(function() p.LocalTransparencyModifier = 0 end) end
        XRay = {}
        Active.remove("xray")
    end
    local function showNames()
        for _, p in ipairs(Players:GetPlayers()) do
            local h = p ~= LP and p.Character and p.Character:FindFirstChildOfClass("Humanoid")
            if h and not Hidden[p] then h.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.Viewer end
        end
        Active.remove("names")
    end
    local function stopAir()
        if AirPart then AirPart:Destroy() end
        AirPart, AirLevel = nil, nil
        Active.remove("airwalk")
    end
    local function clearParts()
        for _, p in ipairs(LocalParts) do pcall(function() p:Destroy() end) end
        LocalParts = {}
        Active.remove("platforms")
    end

    -- one loop for follow / orbit / headsit / piggyback / stare / tpwalk / airwalk
    bind(RunService.Heartbeat, function(dt)
        local r, h = getRoot(), getHum()
        if not (r and h) then return end
        if Attach.mode then
            local tr = rootOf(Attach.plr)
            if not tr then Attach.mode = nil h.Sit = false Active.remove("attach") notify("Stopped", "Your target left or has no character.")
            elseif Attach.mode == "follow" then
                if (tr.Position - r.Position).Magnitude > 6 then h:MoveTo(tr.Position - tr.CFrame.LookVector * 3) end
            elseif Attach.mode == "orbit" then
                Attach.a = (Attach.a or 0) + dt * Attach.speed
                local pos = tr.Position + Vector3.new(math.cos(Attach.a) * Attach.r, 0, math.sin(Attach.a) * Attach.r)
                r.CFrame = CFrame.new(pos, tr.Position)
                r.AssemblyLinearVelocity = Vector3.new()
            elseif Attach.mode == "headsit" then
                local head = Attach.plr.Character:FindFirstChild("Head") or tr
                h.Sit = true
                r.CFrame = head.CFrame * CFrame.new(0, 1.7, 0.2)
                r.AssemblyLinearVelocity = Vector3.new()
            elseif Attach.mode == "piggyback" then
                h.Sit = true
                r.CFrame = tr.CFrame * CFrame.new(0, 0.7, 1.3)
                r.AssemblyLinearVelocity = Vector3.new()
            end
        end
        if Attach.stare then
            local tr = rootOf(Attach.stare)
            if tr then r.CFrame = CFrame.new(r.Position, Vector3.new(tr.Position.X, r.Position.Y, tr.Position.Z)) end
        end
        if State.TPWalk and h.MoveDirection.Magnitude > 0 then r.CFrame = r.CFrame + h.MoveDirection * State.TPWalk * dt end
        if AirPart then
            local off = (h.RigType == Enum.HumanoidRigType.R6) and 3 or (r.Size.Y / 2 + h.HipHeight)
            if not AirLevel then AirLevel = r.Position.Y - off end
            if not UIS:GetFocusedTextBox() then
                if UIS:IsKeyDown(Enum.KeyCode.LeftControl) then AirLevel = AirLevel - 25 * dt end
                if UIS:IsKeyDown(Enum.KeyCode.E) then AirLevel = AirLevel + 25 * dt end
            end
            AirPart.CFrame = CFrame.new(r.Position.X, AirLevel - 0.1, r.Position.Z) * CFrame.Angles(0, 0, math.pi / 2)
            AirPart.Transparency = 0.55 + math.sin(tick() * 3) * 0.15
        end
    end)
    local function stopAttach()
        Active.remove("attach")
        Attach.mode, Attach.plr = nil, nil
        local h = getHum()
        if h then h.Sit = false end
    end
    local function attach(mode, p)
        if not rootOf(p) then notify("Can't do that", p.DisplayName .. " has no character.") return end
        Attach.mode, Attach.plr, Attach.a = mode, p, 0
        local nice = mode:sub(1, 1):upper() .. mode:sub(2)
        Active.add("attach", nice .. ": " .. p.DisplayName, stopAttach)
        notify(nice, p.DisplayName .. " · tap the side bar to stop")
    end

    local function playAnim(r15, r6, looped)
        local h = getHum()
        if not h then return end
        local animator = h:FindFirstChildOfClass("Animator") or h
        if Anim.track then pcall(function() Anim.track:Stop(0.2) end) end
        local a = Instance.new("Animation")
        a.AnimationId = "rbxassetid://" .. ((h.RigType == Enum.HumanoidRigType.R15) and r15 or r6)
        local ok, track = pcall(function() return animator:LoadAnimation(a) end)
        if not ok then notify("Animation failed") return end
        track.Priority = Enum.AnimationPriority.Action
        track.Looped = looped
        track:Play(0.2)
        Anim.track = track
        if looped then Active.add("anim", "Dancing", stopAnims) end
    end

    local function preset(name)
        if SB.presets and SB.presets[name] then
            if SB.presets[name].Value then notify("Already on", name) else SB.presets[name]:Set(true) end
        end
    end
    local function setFreecam(v)
        local cam = workspace.CurrentCamera
        FC.on = v
        if FC.conn then FC.conn:Disconnect() FC.conn = nil end
        local r = getRoot()
        if v then
            local look = cam.CFrame.LookVector
            FC.pos = cam.CFrame.Position
            FC.yaw = math.atan2(-look.X, -look.Z)
            FC.pitch = math.asin(math.clamp(look.Y, -1, 1))
            cam.CameraType = Enum.CameraType.Scriptable
            if r and not r.Anchored then r.Anchored = true FC.anch = true end
            FC.conn = RunService.RenderStepped:Connect(function(dt)
                local mv = Vector3.new()
                if not UIS:GetFocusedTextBox() then
                    if UIS:IsKeyDown(Enum.KeyCode.W) then mv = mv + Vector3.new(0, 0, -1) end
                    if UIS:IsKeyDown(Enum.KeyCode.S) then mv = mv + Vector3.new(0, 0, 1) end
                    if UIS:IsKeyDown(Enum.KeyCode.A) then mv = mv + Vector3.new(-1, 0, 0) end
                    if UIS:IsKeyDown(Enum.KeyCode.D) then mv = mv + Vector3.new(1, 0, 0) end
                    if UIS:IsKeyDown(Enum.KeyCode.E) then mv = mv + Vector3.new(0, 1, 0) end
                    if UIS:IsKeyDown(Enum.KeyCode.Q) then mv = mv + Vector3.new(0, -1, 0) end
                end
                if UIS:IsMouseButtonPressed(Enum.UserInputType.MouseButton2) then
                    UIS.MouseBehavior = Enum.MouseBehavior.LockCurrentPosition
                    local d = UIS:GetMouseDelta()
                    FC.yaw = FC.yaw - d.X * 0.004
                    FC.pitch = math.clamp(FC.pitch - d.Y * 0.004, -1.5, 1.5)
                else
                    UIS.MouseBehavior = Enum.MouseBehavior.Default
                end
                local rot = CFrame.Angles(0, FC.yaw, 0) * CFrame.Angles(FC.pitch, 0, 0)
                local spd = UIS:IsKeyDown(Enum.KeyCode.LeftShift) and 140 or 45
                FC.pos = FC.pos + rot:VectorToWorldSpace(mv) * spd * dt
                cam.CFrame = CFrame.new(FC.pos) * rot
            end)
            Active.add("freecam", "Freecam", function() setFreecam(false) end)
            notify("Freecam on", "WASD + Q/E · hold right-click to look · tap the side bar to stop")
        else
            cam.CameraType = Enum.CameraType.Custom
            UIS.MouseBehavior = Enum.MouseBehavior.Default
            if FC.anch and r then r.Anchored = false end
            FC.anch = false
            Active.remove("freecam")
        end
    end
    onCleanup(function()
        if FC.on then setFreecam(false) end
        stopAttach()
        stopAir()
        if SpinBAV then SpinBAV:Destroy() end
        clearParts()
        xrayOff()
        State.TPWalk = nil
    end)
    local function flipT(id, label2)
        local t = Toggles[id]
        if t then t:Set(not t.Value) notify(label2 or id, t.Value and "On" or "Off") end
    end
    local function hop(sortOrder, label2)
        notify(label2, "Searching servers...")
        task.spawn(function()
            local ok, res = pcall(function()
                return HttpService:JSONDecode(game:HttpGet(("https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=%s&limit=100&excludeFullGames=true"):format(game.PlaceId, sortOrder)))
            end)
            if not ok or type(res) ~= "table" or not res.data then notify("Failed", "Couldn't reach the server list.") return end
            local best
            for _, sv in ipairs(res.data) do
                if sv.id ~= game.JobId and (sv.playing or 0) > 0 and (sv.playing or 0) < (sv.maxPlayers or 0) then
                    if not best or sv.playing < best.playing then best = sv end
                end
            end
            if not best then notify("No servers", "Nothing else open right now.") return end
            notify("Joining", best.playing .. " players in that server")
            TeleportService:TeleportToPlaceInstance(game.PlaceId, best.id, LP)
        end)
    end

    ---------------------------------------------------------------- movement
    add({ name = "speed", usage = "speed", arg = "value", optional = true, desc = "Set your walk speed (no number opens the Movement menu)", alias = { "ws", "walkspeed" }, run = function(a) if a == "" and State.openMovement then State.openMovement() return end State.setMove("WS", num(a, 16)) end })
    add({ name = "jumppower", usage = "power", arg = "value", optional = true, desc = "Set your jump power (no number opens the Movement menu)", alias = { "jp" }, run = function(a) if a == "" and State.openMovement then State.openMovement() return end State.setMove("JP", num(a, 50)) end })
    add({ name = "movement", desc = "Open the Movement menu (speed, jump, gravity, FOV)", alias = { "move" }, run = function() State.openMovement() end })
    add({ name = "effects", desc = "Open the Effects menu (trails, entrances, fireworks)", alias = { "fx" }, run = function() State.openEffects() end })
    add({ name = "char", usage = "username", arg = "value", optional = true, desc = "Wear any Roblox user's avatar (no name opens the Avatar Copier)", alias = { "copyavatar", "morph" }, run = function(a) if a == "" and State.openAvatar then State.openAvatar() return end State.Char.wear(a) end })
    add({ name = "unchar", desc = "Go back to your own avatar", alias = { "uncopyavatar", "unmorph" }, run = function() State.Char.unwear() end })
    add({ name = "countryspoof", desc = "Pick any country flag to show as yours (Use real button resets it)", run = function() State.openCountryGui() end })
    add({ name = "gravity", usage = "amount", arg = "value", optional = true, desc = "Set gravity (no number opens the Movement menu)", alias = { "grav" }, run = function(a) if a == "" and State.openMovement then State.openMovement() return end State.setMove("Grav", num(a, DefaultGravity)) end })
    add({ name = "hipheight", usage = "height", arg = "value", desc = "Float higher off the ground", alias = { "hh" }, run = function(a)
        local _, h = needChar()
        if not h then return end
        if not HHDefault then HHDefault = h.HipHeight end
        h.HipHeight = num(a, 2)
        Active.add("hh", "Hip height " .. h.HipHeight, function() local h2 = getHum() if h2 then h2.HipHeight = HHDefault or 2 end HHDefault = nil end)
    end })
    add({ name = "normal", desc = "Reset speed, jump, gravity & tpwalk", alias = { "unspeed" }, run = function()
        State.WS, State.JP, State.Grav, State.TPWalk = nil, nil, nil, nil
        local h = getHum()
        if h then h.WalkSpeed = 16 h.JumpPower = 50 end
        workspace.Gravity = DefaultGravity
        for _, id in ipairs({ "speed", "jp", "grav", "tpwalk" }) do Active.remove(id) end
        notify("Movement reset")
    end })
    add({ name = "unfly", desc = "Stop flying and close the fly menu", run = function() if Toggles.Fly then Toggles.Fly:Set(false) end if State.closeFlyGui then State.closeFlyGui() end end })
    add({ name = "clip", desc = "Turn noclip off and close Ghost Mode", run = function() if Toggles.Noclip then Toggles.Noclip:Set(false) end if State.closeNoclipGui then State.closeNoclipGui() end end })
    add({ name = "sit", desc = "Sit down", run = function() local _, h = needChar() if h then h.Sit = true end end })
    add({ name = "stand", desc = "Stand back up", alias = { "unsit" }, run = function() local _, h = needChar() if h then h.Sit = false h.Jump = true end end })
    add({ name = "lay", desc = "Lie down flat", run = function()
        local r, h = needChar()
        if not r then return end
        h.Sit = true
        task.wait(0.1)
        r.CFrame = r.CFrame * CFrame.Angles(math.pi / 2, 0, 0)
    end })
    add({ name = "jumpnow", desc = "Jump once (even mid-air)", run = function() local _, h = needChar() if h then h:ChangeState(Enum.HumanoidStateType.Jumping) end end })
    add({ name = "freeze", desc = "Freeze yourself in place", alias = { "anchor" }, run = function() local r = needChar() if r then r.Anchored = true Active.add("freeze", "Frozen", function() local r2 = getRoot() if r2 then r2.Anchored = false end end) end end })
    add({ name = "unfreeze", desc = "Unfreeze yourself", alias = { "unanchor" }, run = function() local r = needChar() if r then r.Anchored = false end Active.remove("freeze") end })
    add({ name = "tpwalk", usage = "speed", arg = "value", desc = "Teleport-walk faster than walkspeed", run = function(a) State.TPWalk = num(a, 3) * 10 Active.add("tpwalk", "TP walk " .. num(a, 3), function() State.TPWalk = nil end) end })
    add({ name = "untpwalk", desc = "Stop tp walk", run = function() State.TPWalk = nil Active.remove("tpwalk") end })
    add({ name = "spin", usage = "speed", arg = "value", optional = true, desc = "Spin your character", run = function(a)
        local r = needChar()
        if not r then return end
        if SpinBAV then SpinBAV:Destroy() end
        SpinBAV = new("BodyAngularVelocity", { MaxTorque = Vector3.new(0, math.huge, 0), AngularVelocity = Vector3.new(0, num(a, 20), 0), P = 1e5, Parent = r })
        Active.add("spin", "Spinning", function() if SpinBAV then SpinBAV:Destroy() SpinBAV = nil end end)
    end })
    add({ name = "unspin", desc = "Stop spinning", run = function() if SpinBAV then SpinBAV:Destroy() SpinBAV = nil end Active.remove("spin") end })
    add({ name = "dash", desc = "Burst forward", run = function()
        local r = needChar()
        if r then r.AssemblyLinearVelocity = r.CFrame.LookVector * 130 + Vector3.new(0, 12, 0) end
    end })
    add({ name = "platform", desc = "Spawn a platform under you (only you see it)", run = function()
        local r = needChar()
        if not r then return end
        local p = new("Part", { Name = "HH_Platform", Anchored = true, Size = Vector3.new(10, 1, 10), Material = Enum.Material.Neon, Color = Theme.Accent, Transparency = 0.4,
            CFrame = CFrame.new(r.Position - Vector3.new(0, 3.6, 0)), Parent = workspace })
        LocalParts[#LocalParts + 1] = p
        Active.add("platforms", "Platforms: " .. #LocalParts, clearParts)
    end })
    add({ name = "airwalk", desc = "Walk on air · Ctrl down, E up", run = function()
        if AirPart then stopAir() return end
        AirPart = new("Part", { Name = "HH_Air", Anchored = true, Shape = Enum.PartType.Cylinder, Size = Vector3.new(0.2, 7, 7), Material = Enum.Material.Neon,
            Color = Theme.Accent, Transparency = 0.6, CastShadow = false, Parent = workspace })
        Active.add("airwalk", "Airwalk", stopAir)
        notify("Airwalk on", "Ctrl = down · E = up · tap the side bar to stop")
    end })
    add({ name = "clearparts", desc = "Remove platforms you spawned", run = clearParts })
    add({ name = "refresh", desc = "Respawn right where you are", alias = { "rf" }, run = function()
        local r, h = needChar()
        if not r then return end
        local cf = r.CFrame
        h.Health = 0
        local ch = LP.CharacterAdded:Wait()
        local nr = ch:WaitForChild("HumanoidRootPart", 10)
        task.wait(0.25)
        if nr then nr.CFrame = cf end
    end })
    add({ name = "infjump", desc = "Toggle infinite jump", run = function() flipT("InfJump", "Infinite jump") end })
    add({ name = "antiafk", desc = "Toggle anti-AFK", run = function() flipT("AntiAFK", "Anti-AFK") end })

    ---------------------------------------------------------------- teleport
    add({ name = "tppos", usage = "x y z", arg = "value", desc = "Teleport to coordinates", run = function(a)
        local x, y, z = a:match("(%-?[%d%.]+)[,%s]+(%-?[%d%.]+)[,%s]+(%-?[%d%.]+)")
        if not z then notify("Usage", "!tppos 100 20 -50") return end
        tpCF(CFrame.new(tonumber(x), tonumber(y), tonumber(z)))
    end })
    add({ name = "tpup", usage = "studs", arg = "value", optional = true, desc = "Teleport straight up", run = function(a) local r = needChar() if r then tpCF(r.CFrame + Vector3.new(0, num(a, 25), 0)) end end })
    add({ name = "tpdown", usage = "studs", arg = "value", optional = true, desc = "Teleport straight down", run = function(a) local r = needChar() if r then tpCF(r.CFrame - Vector3.new(0, num(a, 10), 0)) end end })
    add({ name = "tpforward", usage = "studs", arg = "value", optional = true, desc = "Teleport forward", alias = { "tpf" }, run = function(a) local r = needChar() if r then tpCF(r.CFrame + r.CFrame.LookVector * num(a, 20)) end end })
    add({ name = "back", desc = "Go back to before your last teleport", run = function() if State.LastPos then tpCF(State.LastPos) else notify("Nowhere to go back to") end end })
    add({ name = "savepos", desc = "Remember this spot", alias = { "sp" }, run = function() local r = needChar() if r then SavedPos = r.CFrame notify("Position saved", "!loadpos to return") end end })
    add({ name = "loadpos", desc = "Return to your saved spot", alias = { "lp" }, run = function() if SavedPos then tpCF(SavedPos) else notify("No saved position", "Use !savepos first") end end })
    add({ name = "spawn", desc = "Teleport to a spawn point", run = function()
        local best = LP.RespawnLocation
        if not best then
            for _, d in ipairs(workspace:GetDescendants()) do
                if d:IsA("SpawnLocation") then
                    if not best or (d.TeamColor == LP.TeamColor and not d.Neutral) then best = d end
                end
            end
        end
        if best then tpCF(best.CFrame + Vector3.new(0, 4, 0)) else notify("No spawn found") end
    end })
    add({ name = "tprandom", desc = "Teleport to a random player", run = function()
        local list = {}
        for _, p in ipairs(Players:GetPlayers()) do if p ~= LP and rootOf(p) then list[#list + 1] = p end end
        if #list == 0 then notify("Nobody to teleport to") return end
        tpTo(list[math.random(#list)])
    end })
    add({ name = "walkto", usage = "player", arg = "player", ask = "Who do you want to walk to?", desc = "Walk over to a player", run = function(p)
        local tr, _, h = rootOf(p), nil, getHum()
        if tr and h then h:MoveTo(tr.Position) notify("Walking to", p.DisplayName) end
    end })
    add({ name = "follow", arg = "player", ask = "Who do you want to follow?", desc = "Keep walking behind a player", run = function(p) attach("follow", p) end })
    add({ name = "orbit", arg = "player", ask = "Who do you want to orbit?", desc = "Circle around a player", run = function(p) attach("orbit", p) end })
    add({ name = "headsit", arg = "player", ask = "Whose head do you want to sit on?", desc = "Sit on a player's head", run = function(p) attach("headsit", p) end })
    add({ name = "piggyback", arg = "player", ask = "Who gives you a piggyback?", desc = "Ride on a player's back", run = function(p) attach("piggyback", p) end })
    add({ name = "unattach", desc = "Stop follow / orbit / headsit / piggyback", alias = { "unfollow", "unorbit", "unheadsit" }, run = function() stopAttach() notify("Stopped") end })
    add({ name = "stare", arg = "player", ask = "Who do you want to stare at?", desc = "Always face a player", run = function(p) Attach.stare = p Active.add("stare", "Staring: " .. p.DisplayName, function() Attach.stare = nil end) end })
    add({ name = "unstare", desc = "Stop staring", run = function() Attach.stare = nil Active.remove("stare") end })
    add({ name = "setwp", usage = "name", arg = "value", optional = true, desc = "Save a waypoint here", run = function(a)
        local r = needChar()
        if not r then return end
        local key = tostring(game.PlaceId)
        Saved.waypoints[key] = Saved.waypoints[key] or {}
        local list = Saved.waypoints[key]
        local name = a ~= "" and a or ("Spot " .. (#list + 1))
        table.insert(list, { n = name, x = r.Position.X, y = r.Position.Y, z = r.Position.Z })
        save()
        if SB.wpBuild then SB.wpBuild(true) end
        notify("Waypoint saved", name)
    end })
    add({ name = "wp", usage = "name", arg = "value", desc = "Teleport to a saved waypoint", alias = { "waypoint" }, run = function(a)
        local list = Saved.waypoints[tostring(game.PlaceId)] or {}
        a = a:lower()
        for _, w in ipairs(list) do
            if w.n:lower():sub(1, #a) == a then tpCF(CFrame.new(w.x, w.y, w.z)) return end
        end
        notify("No waypoint", "Nothing called \"" .. a .. "\"")
    end })
    add({ name = "coords", desc = "Show & copy your position", alias = { "pos" }, run = function()
        local r = needChar()
        if r then copy(fmtV(r.Position)) notify("Position (copied)", fmtV(r.Position)) end
    end })
    add({ name = "copypos", desc = "Copy a CFrame line for scripts", run = function()
        local r = needChar()
        if r then copy(("CFrame.new(%s)"):format(fmtV(r.Position))) notify("Copied", "CFrame copied to clipboard") end
    end })

    ---------------------------------------------------------------- camera
    add({ name = "fov", usage = "degrees", arg = "value", optional = true, desc = "Set field of view (no number opens the Movement menu)", run = function(a) if a == "" and State.openMovement then State.openMovement() return end State.setMove("FOV", math.clamp(num(a, 70), 1, 120)) end })
    add({ name = "resetcam", desc = "Fix your camera back to normal", alias = { "fixcam" }, run = function()
        if FC.on then setFreecam(false) end
        State.FOV = nil
        Active.remove("fov")
        local cam = workspace.CurrentCamera
        cam.FieldOfView = 70
        cam.CameraType = Enum.CameraType.Custom
        local h = getHum()
        if h then cam.CameraSubject = h end
        LP.CameraMode = Enum.CameraMode.Classic
    end })
    add({ name = "maxzoom", usage = "studs", arg = "value", desc = "Set how far you can zoom out", run = function(a) LP.CameraMaxZoomDistance = num(a, 400) end })
    add({ name = "nocamclip", desc = "Toggle seeing through walls with the camera", alias = { "invisicam" }, run = function()
        local on = LP.DevCameraOcclusionMode ~= Enum.DevCameraOcclusionMode.Invisicam
        pcall(function() LP.DevCameraOcclusionMode = on and Enum.DevCameraOcclusionMode.Invisicam or Enum.DevCameraOcclusionMode.Zoom end)
        if on then
            Active.add("camclip", "Camera through walls", function() pcall(function() LP.DevCameraOcclusionMode = Enum.DevCameraOcclusionMode.Zoom end) end)
        else
            Active.remove("camclip")
        end
    end })
    add({ name = "freecam", desc = "Toggle free camera", alias = { "fc" }, run = function() setFreecam(not FC.on) end })
    add({ name = "lookat", arg = "player", ask = "Who do you want to look at?", desc = "Point your camera at a player", run = function(p)
        local tr = rootOf(p)
        local cam = workspace.CurrentCamera
        if tr then cam.CFrame = CFrame.new(cam.CFrame.Position, tr.Position) end
    end })

    ---------------------------------------------------------------- world & visuals
    add({ name = "day", desc = "Make it daytime", run = function() Lighting.ClockTime = 14 end })
    add({ name = "night", desc = "Make it night", run = function() Lighting.ClockTime = 0 end })
    add({ name = "time", usage = "0-24", arg = "value", desc = "Set the time of day", run = function(a) Lighting.ClockTime = num(a, 14) % 24 end })
    add({ name = "brightness", usage = "amount", arg = "value", desc = "Set lighting brightness", run = function(a) Lighting.Brightness = num(a, 2) end })
    add({ name = "nofog", desc = "Remove fog and haze", run = function()
        Lighting.FogEnd, Lighting.FogStart = 1e6, 1e6
        for _, o in ipairs(Lighting:GetChildren()) do if o:IsA("Atmosphere") then o.Density = 0 o.Haze = 0 end end
    end })
    add({ name = "noshadows", desc = "Turn shadows off", run = function() Lighting.GlobalShadows = false end })
    add({ name = "shadows", desc = "Turn shadows on", run = function() Lighting.GlobalShadows = true end })
    add({ name = "xray", desc = "Toggle see-through walls", run = function()
        if next(XRay) then xrayOff() return end
        for _, d in ipairs(workspace:GetDescendants()) do
            if d:IsA("BasePart") then
                local m = d:FindFirstAncestorOfClass("Model")
                if not (m and m:FindFirstChildOfClass("Humanoid")) then
                    d.LocalTransparencyModifier = 0.6
                    XRay[d] = true
                end
            end
        end
        Active.add("xray", "X-ray", xrayOff)
    end })
    add({ name = "hidenames", desc = "Hide everyone's name tags", run = function()
        for _, p in ipairs(Players:GetPlayers()) do
            local h = p ~= LP and p.Character and p.Character:FindFirstChildOfClass("Humanoid")
            if h then h.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None end
        end
        Active.add("names", "Names hidden", showNames)
    end })
    add({ name = "shownames", desc = "Show name tags again", run = showNames })
    add({ name = "noparticles", desc = "Turn off particles & effects", run = function()
        local n = 0
        for _, d in ipairs(workspace:GetDescendants()) do
            if d:IsA("ParticleEmitter") or d:IsA("Trail") or d:IsA("Smoke") or d:IsA("Fire") or d:IsA("Sparkles") or d:IsA("Beam") then d.Enabled = false n = n + 1 end
        end
        notify("Particles off", n .. " effects disabled")
    end })
    add({ name = "boostfps", desc = "Simplify the map for more FPS", alias = { "fpsboost" }, run = function()
        for _, d in ipairs(workspace:GetDescendants()) do
            if not (LP.Character and d:IsDescendantOf(LP.Character)) then
                if d:IsA("BasePart") then d.Material = Enum.Material.SmoothPlastic d.Reflectance = 0
                elseif d:IsA("Decal") or d:IsA("Texture") then d.Transparency = 1
                elseif d:IsA("ParticleEmitter") or d:IsA("Trail") or d:IsA("Smoke") or d:IsA("Fire") or d:IsA("Sparkles") then d.Enabled = false end
            end
        end
        Lighting.GlobalShadows = false
        notify("FPS boosted", "Rejoin to undo")
    end })
    add({ name = "realistic", desc = "Realistic shaders", run = function() preset("Realistic") end })
    add({ name = "cartoony", desc = "Cartoony shaders", run = function() preset("Cartoony") end })
    add({ name = "aesthetic", desc = "Aesthetic shaders with a big sun", run = function() preset("Aesthetic") end })
    add({ name = "sunset", desc = "Sunset shaders", run = function() preset("Sunset") end })
    add({ name = "noshaders", desc = "Turn all shaders off", alias = { "unshaders" }, run = function() if Toggles.Shaders then Toggles.Shaders:Set(false) end end })
    add({ name = "headless", desc = "Hide your own head (only you see it)", run = function()
        local head = LP.Character and LP.Character:FindFirstChild("Head")
        if not head then return end
        head.Transparency = 1
        for _, d in ipairs(head:GetChildren()) do if d:IsA("Decal") then d.Transparency = 1 end end
        notify("Headless", "Client-side · resets when you respawn")
    end })
    add({ name = "nohats", desc = "Hide your accessories (only you see it)", run = function()
        if not LP.Character then return end
        for _, a in ipairs(LP.Character:GetChildren()) do
            if a:IsA("Accessory") then local hd = a:FindFirstChild("Handle") if hd then hd.Transparency = 1 end end
        end
    end })

    ---------------------------------------------------------------- audio
    add({ name = "music", usage = "audio id", arg = "value", desc = "Play music by ID", alias = { "play" }, run = function(a)
        local s = SoundService:FindFirstChild("HH_Music")
        local id = a:match("%d+")
        if not (s and id) then notify("Usage", "!music 1837849285") return end
        s:Stop()
        s.SoundId = "rbxassetid://" .. id
        s:Play()
        Active.add("music", "Music " .. id, function() s:Stop() end)
    end })
    add({ name = "stopmusic", desc = "Stop hub music", run = function() local s = SoundService:FindFirstChild("HH_Music") if s then s:Stop() end Active.remove("music") end })

    ---------------------------------------------------------------- players & social
    add({ name = "friend", arg = "player", ask = "Who do you want to friend?", desc = "Send a friend request", alias = { "fr" }, run = function(p)
        if sendFriend(p) then SentTo[p.UserId] = true notify("Friend request sent", "to " .. p.DisplayName) else notify("Couldn't send request") end
    end })
    add({ name = "friendall", desc = "Friend request everyone here", run = function()
        local n = 0
        for _, p in ipairs(Players:GetPlayers()) do
            if p ~= LP and not FriendCache[p.UserId] and not SentTo[p.UserId] then
                if sendFriend(p) then SentTo[p.UserId] = true n = n + 1 end
                task.wait(0.3)
            end
        end
        notify("Friend requests", "Sent " .. n)
    end })
    add({ name = "profile", arg = "player", ask = "Whose profile?", desc = "Open a player's avatar & profile", alias = { "inspect", "examine" }, run = function(p)
        pcall(function() game:GetService("GuiService"):InspectPlayerFromUserId(p.UserId) end)
    end })
    add({ name = "copyname", arg = "player", ask = "Copy whose username?", desc = "Copy a username", run = function(p) copy(p.Name) notify("Copied", p.Name) end })
    add({ name = "copyid", arg = "player", ask = "Copy whose user ID?", desc = "Copy a user ID", run = function(p) copy(tostring(p.UserId)) notify("Copied", tostring(p.UserId)) end })
    add({ name = "info", arg = "player", ask = "Info about who?", desc = "Account age, ID and team", alias = { "whois" }, run = function(p)
        notify(p.DisplayName .. " (@" .. p.Name .. ")", ("ID %d · %d days old · %s"):format(p.UserId, p.AccountAge, p.Team and p.Team.Name or "no team"), 6)
    end })
    add({ name = "block", arg = "player", ask = "Who do you want to block?", desc = "Open the block prompt", run = function(p) pcall(function() StarterGui:SetCore("PromptBlockPlayer", p) end) end })
    add({ name = "unblock", arg = "player", ask = "Who do you want to unblock?", desc = "Open the unblock prompt", run = function(p) pcall(function() StarterGui:SetCore("PromptUnblockPlayer", p) end) end })
    add({ name = "count", desc = "How many players are here", alias = { "players" }, run = function() notify("Players", #Players:GetPlayers() .. " / " .. Players.MaxPlayers) end })
    add({ name = "say", usage = "message", arg = "value", desc = "Send a chat message", alias = { "chat" }, run = function(a)
        if a == "" then return end
        local ok = pcall(function()
            local ch = game:GetService("TextChatService").TextChannels:FindFirstChild("RBXGeneral")
            ch:SendAsync(a)
        end)
        if not ok then
            pcall(function()
                game:GetService("ReplicatedStorage").DefaultChatSystemChatEvents.SayMessageRequest:FireServer(a, "All")
            end)
        end
    end })

    add({ name = "stopanims", desc = "Stop all animations on your character", run = stopAnims })
    add({ name = "equipall", desc = "Hold every tool at once", run = function()
        local ch = LP.Character
        if not ch then return end
        for _, t in ipairs(LP.Backpack:GetChildren()) do if t:IsA("Tool") then t.Parent = ch end end
    end })
    add({ name = "unequip", desc = "Put away your tools", run = function() local h = getHum() if h then h:UnequipTools() end end })
    add({ name = "tools", desc = "List the tools you have", run = function()
        local names = {}
        for _, t in ipairs(LP.Backpack:GetChildren()) do if t:IsA("Tool") then names[#names + 1] = t.Name end end
        notify("Tools (" .. #names .. ")", #names > 0 and table.concat(names, ", ") or "Backpack is empty", 6)
    end })
    add({ name = "smallserver", desc = "Join the emptiest server", alias = { "small" }, run = function() hop("Asc", "Small server") end })
    add({ name = "copyplaceid", desc = "Copy this game's place ID", run = function() copy(tostring(game.PlaceId)) notify("Copied", tostring(game.PlaceId)) end })
    add({ name = "copyjobid", desc = "Copy this server's job ID", run = function() copy(game.JobId) notify("Copied", "Job ID") end })
    add({ name = "gameinfo", desc = "Game name and creator", run = function()
        local ok, info = pcall(function() return Marketplace:GetProductInfo(game.PlaceId) end)
        if ok and info then notify(info.Name, "by " .. (info.Creator and info.Creator.Name or "?") .. " · place " .. game.PlaceId, 6) end
    end })
    add({ name = "ping", desc = "Show your ping", run = function() notify("Ping", getPing() .. " ms") end })
    add({ name = "fps", desc = "Show your FPS", run = function() notify("FPS", tostring(Stat.fps)) end })
    add({ name = "uptime", desc = "How long this server has been up", run = function()
        local s = math.floor(workspace.DistributedGameTime)
        notify("Server uptime", string.format("%dh %02dm %02ds", math.floor(s / 3600), math.floor(s % 3600 / 60), s % 60))
    end })
    add({ name = "joinplace", usage = "place id", arg = "value", desc = "Teleport to another game", run = function(a)
        local id = tonumber(a:match("%d+") or "")
        if id then notify("Teleporting", "Place " .. id) TeleportService:Teleport(id, LP) end
    end })
    add({ name = "leave", desc = "Leave the game", alias = { "exit" }, run = function() LP:Kick("You left with Headless Hub.") end })
    add({ name = "fpscap", usage = "5/30/60/80/120/140/180/240", arg = "value", desc = "Cap your FPS (same choices as Settings)", run = function(a)
        if State.setFpsCap then State.setFpsCap(num(a, 60)) end
    end })

    ---------------------------------------------------------------- new year's eve (v13)
    add({ name = "newyear", desc = "Times Square countdown with the ball drop", alias = { "nye", "countdown", "balldrop" }, run = function() if State.NYE then State.NYE.open() end end })
    add({ name = "previewdrop", desc = "Watch a 20-second preview of the ball drop and midnight", alias = { "testdrop" }, run = function() if State.NYE then State.NYE.open() State.NYE.preview() end end })
    ---------------------------------------------------------------- immersive pack (v12)
    add({ name = "cinematic", desc = "Movie mode: letterbox bars, no UI, film colours (F1 exits, O orbits the camera)", alias = { "cine", "movie" }, run = function() if State.Imm then State.Imm.cinematic() end end })
    add({ name = "snowstorm", desc = "Toggle a 3D snowstorm around you (only you see it)", alias = { "blizzard" }, run = function() if Toggles.Snowstorm then flip("Snowstorm") elseif State.Imm then State.Imm.snowstorm() end end })
    add({ name = "puffs", desc = "Toggle little snow puffs when you walk", alias = { "footsteps" }, run = function() if State.Imm then State.Imm.setPuffs(not State.Imm.puffs) notify("Footstep puffs", State.Imm.puffs and "On" or "Off") end end })
    add({ name = "vibe", desc = "Cinematic + snowstorm + footstep puffs at once (run again to turn off)", alias = { "cozy" }, run = function() if State.Imm then State.Imm.vibe() end end })
    add({ name = "streak", desc = "How many days in a row you've used the hub", run = function() notify("🔥 " .. (Saved.streak or 1) .. "-day streak", "Open the hub every day to keep it going!") end })
    ---------------------------------------------------------------- fun pack (v10.7)
    local function Fn() return State.Fun or {} end
    local function others() local t = {} for _, p in ipairs(Players:GetPlayers()) do if p ~= LP and p.Character and p.Character:FindFirstChild("HumanoidRootPart") then t[#t + 1] = p end end return t end
    local function distTo(p) local a, b = getRoot(), p.Character and p.Character:FindFirstChild("HumanoidRootPart") return (a and b) and (a.Position - b.Position).Magnitude or math.huge end
    local function toyNote(on, what) notify(what, on and "On · tap its pill or run the command again to stop" or "Off") end
    add({ name = "jetpack", desc = "Hold Space to blast upward with flames", run = function() toyNote(Fn().jetpack(), "Jetpack") end })
    add({ name = "float", desc = "Hover at your current height (walk normally)", alias = { "hover" }, run = function() toyNote(Fn().float(), "Float") end })
    add({ name = "doublejump", desc = "Jump again in mid-air", alias = { "djump" }, run = function() toyNote(Fn().doublejump(), "Double jump") end })
    add({ name = "glide", desc = "Fall slowly like a glider", run = function() toyNote(Fn().glide(), "Glide") end })
    add({ name = "sprint", desc = "Hold Shift to run almost twice as fast", run = function() toyNote(Fn().sprint(), "Sprint") end })
    add({ name = "bounce", desc = "Keep bouncing every time you land", run = function() toyNote(Fn().bounce(), "Bounce") end })
    add({ name = "earthquake", desc = "Shake your camera for a few seconds", alias = { "shake" }, run = function() Fn().earthquake() end })
    add({ name = "rain", desc = "Make it rain around you (only you see it)", run = function() toyNote(Fn().rain(), "Rain") end })
    add({ name = "tpclosest", desc = "Teleport to the closest player", alias = { "tpnear" }, run = function()
        local best, bd for _, p in ipairs(others()) do local d = distTo(p) if not bd or d < bd then best, bd = p, d end end
        if best then tpTo(best) else notify("Nobody to teleport to") end
    end })
    add({ name = "tpfar", desc = "Teleport to the farthest player", run = function()
        local best, bd for _, p in ipairs(others()) do local d = distTo(p) if not bd or d > bd then best, bd = p, d end end
        if best then tpTo(best) else notify("Nobody to teleport to") end
    end })
    add({ name = "tpanyone", desc = "Teleport to a random player", alias = { "tprandomplayer" }, run = function()
        local t = others() if #t > 0 then tpTo(t[math.random(#t)]) else notify("Nobody to teleport to") end
    end })
    add({ name = "nearest", desc = "Who's closest to you", run = function()
        local best, bd for _, p in ipairs(others()) do local d = distTo(p) if not bd or d < bd then best, bd = p, d end end
        if best then notify("Closest player", best.DisplayName .. " (@" .. best.Name .. ") · " .. math.floor(bd) .. " studs") else notify("Nobody else is here") end
    end })
    add({ name = "distance", desc = "How far a player is from you", arg = "player", ask = "Distance to who?", alias = { "dist" }, run = function(p)
        local d = distTo(p) notify(p.DisplayName, d == math.huge and "Not spawned" or (math.floor(d) .. " studs away"))
    end })
    add({ name = "age", desc = "How old a player's account is", arg = "player", ask = "Whose account age?", alias = { "accountage" }, run = function(p)
        local d = p.AccountAge
        notify(p.DisplayName .. "'s account", (d >= 365 and (math.floor(d / 365) .. "y " .. (d % 365) .. "d") or (d .. " days")) .. " old")
    end })
    add({ name = "timer", usage = "seconds", arg = "value", desc = "Start a countdown (shows in the side bar)", run = function(a)
        local m, sec = a:match("^(%d+):(%d+)$") local n = m and (tonumber(m) * 60 + tonumber(sec)) or num(a, 60)
        Fn().timer(n) notify("Timer started", tostring(a ~= "" and a or 60) .. (m and "" or "s"))
    end })
    add({ name = "stopwatch", desc = "Start / stop a stopwatch", alias = { "sw" }, run = function() Fn().stopwatch() end })
    add({ name = "note", usage = "text", arg = "value", desc = "Save a quick note (kept between sessions)", run = function(a)
        if a == "" then notify("Usage", "!note something to remember") return end
        Saved.notes = type(Saved.notes) == "table" and Saved.notes or {}
        table.insert(Saved.notes, 1, os.date("%b %d") .. " · " .. a:sub(1, 120))
        while #Saved.notes > 30 do table.remove(Saved.notes) end
        save() notify("Note saved", a)
    end })
    add({ name = "notes", desc = "Show your latest notes", run = function()
        local n = type(Saved.notes) == "table" and Saved.notes or {}
        if #n == 0 then notify("No notes yet", "Save one with !note") return end
        for i = math.min(4, #n), 1, -1 do notify("Note " .. i, n[i], 8) end
    end })
    add({ name = "clearnotes", desc = "Delete all your notes", run = function() Saved.notes = {} save() notify("Notes cleared") end })
    add({ name = "roll", usage = "max", arg = "value", optional = true, desc = "Roll a random number (default 1-100)", alias = { "dice" }, run = function(a)
        local mx = math.max(2, math.floor(num(a, 100))) play("click") notify("🎲 You rolled", math.random(1, mx) .. " (1-" .. mx .. ")")
    end })
    add({ name = "coinflip", desc = "Heads or tails", alias = { "flip" }, run = function() play("click") notify("🪙 Coin flip", math.random(2) == 1 and "Heads" or "Tails") end })
    add({ name = "8ball", usage = "question", arg = "value", optional = true, desc = "Ask the magic 8-ball", run = function()
        local A = { "Yes.", "No.", "Definitely.", "Ask again later.", "Don't count on it.", "Without a doubt.", "Very doubtful.", "Signs point to yes.", "Better not tell you now.", "Absolutely not." }
        notify("🎱 Magic 8-ball", A[math.random(#A)])
    end })
    add({ name = "chatlogs", desc = "Open a window with recent chat messages", alias = { "chatlog", "logs" }, run = function() Fn().chatlogs() end })
    add({ name = "antivoid", desc = "Toggle Anti-Void (saves you if you fall)", run = function() flip("AntiVoid") end })
    add({ name = "ctrltp", desc = "Toggle Ctrl + Click teleport", run = function() flip("CtrlTP") end })
    add({ name = "fullserver", desc = "Join the busiest server that still has room", alias = { "busy" }, run = function() hop("Desc", "Busy server") end })
    add({ name = "trail", usage = "rainbow/snow/fire/gold/ocean/candy/galaxy", arg = "value", optional = true, desc = "A glowing trail behind you (no name opens the Effects menu)", run = function(a)
        a = a:lower()
        if a == "" then if State.openEffects then State.openEffects() end return end
        if a == "off" or a == "none" then Fn().setTrail(nil) notify("Trail off") return end
        if Fn().setTrail(a) then notify("Trail", a .. " · other hub users see it too") else notify("Unknown trail", "rainbow, snow, fire, gold, ocean, candy or galaxy") end
    end })
    add({ name = "untrail", desc = "Remove your trail", run = function() Fn().setTrail(nil) notify("Trail off") end })
    add({ name = "fireworks", desc = "Launch fireworks around you (hub users see them)", alias = { "fw" }, run = function() Fn().fireworks(LP) if State.sendFx then State.sendFx("fireworks") end end })
    add({ name = "confetti", desc = "Confetti burst (hub users see it)", run = function() Fn().confetti(LP) if State.sendFx then State.sendFx("confetti") end end })
    add({ name = "combo", desc = "Jump, spin, confetti and fireworks (hub users see it)", alias = { "celebrate" }, run = function() Fn().combo(LP) if State.sendFx then State.sendFx("combo") end end })
    add({ name = "entrance", usage = "snow/lightning/portal/fire/candy/off", arg = "value", optional = true, desc = "Your join effect (hub users see it when you load in)", run = function(a)
        a = a:lower()
        if a == "" then Fn().entrance(LP, Saved.entrance) return end
        if a ~= "off" and not (Fn().ENTRANCES or {})[a] then notify("Unknown entrance", "snow, lightning, portal, fire, candy or off") return end
        Saved.entrance = a save()
        if a == "off" then notify("Entrance off") else Fn().entrance(LP, a) notify("Entrance", a .. " · plays when you load the hub") end
    end })
    add({ name = "afk", usage = "reason", arg = "value", optional = true, desc = "Show AFK on your hub nametag", run = function(a) if State.setAfk then State.setAfk(true, a) end end })
    add({ name = "unafk", desc = "You're back", alias = { "imback" }, run = function() if State.setAfk then State.setAfk(false) end end })
    add({ name = "status", usage = "text", arg = "value", optional = true, desc = "A short status hub users see in Hub Users", run = function(a) if State.setStatus then State.setStatus(a) end end })
    add({ name = "pinghub", desc = "Ping a hub user (they get a notification)", arg = "value", usage = "name", alias = { "hubping" }, run = function(a) if State.pingHubByName then State.pingHubByName(a) end end })
    add({ name = "hubusers", desc = "Open the Hub Users tab", alias = { "hubs" }, run = function() openTab("Hub") end })

    ---------------------------------------------------------------- hub
    add({ name = "cmds", desc = "Open the Commands tab", alias = { "help", "commands" }, run = function() openTab("Commands") end })
    add({ name = "open", usage = "tab", arg = "value", desc = "Open a tab by name", run = function(a)
        a = a:lower()
        for id in pairs(TabById) do
            if id:lower():sub(1, #a) == a then openTab(id) return end
        end
        notify("No tab", a)
    end })
    add({ name = "hidehub", desc = "Hide the hub (press your key to show)", run = function() if SB.setVisible then SB.setVisible(false) end end })
    add({ name = "unload", desc = "Turn everything off & remove the hub", alias = { "destroy" }, run = function() if ENV.HeadlessHubCleanup then ENV.HeadlessHubCleanup() end end })
    add({ name = "theme", usage = "color", arg = "value", desc = "default, season, violet, crimson, ocean, mint, amber, snow", alias = { "accent" }, run = function(a)
        a = a:lower()
        for i, c in ipairs(ACCENTS) do
            if c[1]:lower():sub(1, #a) == a then setAccent(i) notify("Theme", c[1]) return end
        end
        if a == "season" then
            for i, c in ipairs(ACCENTS) do if c.season then setAccent(i) notify("Theme", c[1] .. " · reload the hub to see the decorations") return end end
        end
        if a == "default" then setAccent(1) notify("Theme", "Default") return end
        notify("Unknown color", "Try default, season, violet, crimson, ocean, mint, amber or snow")
    end })
    add({ name = "uisounds", desc = "Toggle hub sounds", run = function() Saved.uiSounds = not Saved.uiSounds save() notify("UI sounds", Saved.uiSounds and "On" or "Off") end })
    if State.ADMINS[LP.UserId] then
        local secret = "🔒 Secret · only you and the " .. (LP.UserId == 9755612419 and "co-owner" or "owner") .. " can see this · "
        add({ name = "nametag", desc = secret .. "Nametag Studio", alias = { "studio" }, run = function() if State.openStudio then State.openStudio() end end })
        add({ name = "ban", desc = secret .. "ban someone", run = function() if State.openBan then State.openBan() end end })
        add({ name = "globalmessage", usage = "message", arg = "value", desc = secret .. "announce to every hub user (needs your admin token)", alias = { "gm", "announce" },
            run = function(a) if State.sendAnnouncement then State.sendAnnouncement(a) end end })
    end
    add({ name = "sync", desc = "Nametag sync status & refresh", alias = { "tags" }, run = function()
        if State.syncNow then State.syncNow() end
        local sy = State.Sync
        notify("Nametag sync", sy and sy.msg or "Starting...", 5)
    end })
    add({ name = "tagcheck", desc = "Find out why nametags aren't showing", run = function()
        local sy = State.Sync or {}
        local d = State.tagDebug and State.tagDebug() or {}
        notify("🔎 Nametag check",
            "Sync: " .. tostring(sy.msg) .. " (send " .. tostring(sy.pub) .. ")" ..
            "\nHub users here: " .. tostring(d.hub or "?") .. " · tags drawn: " .. tostring(d.drawn or "?") ..
            "\nNametags on: " .. tostring(State.TagsOn) .. " · placed in: " .. tostring(State.WorldParentName), 12)
    end })
    add({ name = "quickbar", desc = "Open the Quick Bar (or press ;)", alias = { "qb" }, run = function() if State.openQuickBar then State.openQuickBar() end end })
    add({ name = "emotes", desc = "Open the 7yd7 emotes menu", run = function()
        if State.emotesLoaded then notify("Emotes", "Already open · rejoin to reload it") return end
        notify("Emotes", "Loading the emotes menu...")
        task.spawn(function()
            local ok, err = pcall(function() loadstring(game:HttpGet("https://raw.githubusercontent.com/7yd7/Hub/refs/heads/Branch/GUIS/Emotes.lua"))() end)
            if ok then State.emotesLoaded = true else notify("Emotes failed to load", tostring(err):sub(1, 120), 6) end
        end)
    end })
    add({ name = "card", desc = "Open a player's profile card", arg = "player", ask = "Whose profile card?", alias = { "profilecard" }, run = function(p) if Registry.openProfile then Registry.openProfile(p) end end })
    add({ name = "clock", desc = "Show your real-world time", run = function() notify("Time", os.date("%I:%M %p · %A")) end })
    add({ name = "calc", usage = "math", arg = "value", desc = "Calculator, e.g. !calc 25*4+2", run = function(a)
        if not a:match("^[%d%s%+%-%*/%%%^%(%)%.]+$") then notify("Calc", "Only numbers and + - * / ^ % ( )") return end
        local f = loadstring and loadstring("return " .. a)
        local ok, res = pcall(function() return f() end)
        if ok and res then copy(tostring(res)) notify(a .. " =", tostring(res) .. "  (copied)") else notify("Calc", "Couldn't solve that") end
    end })
end)()

------------------------------------------------------------------ OWNER ANNOUNCEMENTS (!globalmessage)
-- Everyone running the hub polls the Worker for the owner's latest announcement and shows it as a banner.
-- Only someone holding the secret ADMIN token can publish one (the Worker checks it), so nobody can fake it from the script.
do
    local HS = game:GetService("HttpService")
    local REQ = (syn and syn.request) or (http and http.request) or http_request or request or (fluxus and fluxus.request)
    local MAXLEN = 200
    local base = tostring(State.ANNOUNCE_URL or ""):gsub("/+$", "")

    local function clean(t) -- plain text only: no control characters, one line, max 200 characters
        t = tostring(t or ""):gsub("%c", " "):gsub("%s+", " ")
        t = t:gsub("^ ", ""):gsub(" $", "")
        if utf8.len(t) == nil then t = t:gsub("[\128-\255]", "?") end
        if utf8.len(t) > MAXLEN then t = t:sub(1, utf8.offset(t, MAXLEN + 1) - 1) end
        return t
    end

    ---------------------------------------------------------------- the banner everyone sees
    -- big bold outlined text, no box (Grow-a-Garden style admin announcement). Stacks if several arrive.
    local Holder = new("Frame", { Name = "Announcements", AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 64), Size = UDim2.new(0.92, 0, 0, 10),
        BackgroundTransparency = 1, ZIndex = 100, Parent = Gui }, {
        new("UISizeConstraint", { MaxSize = Vector2.new(1000, 10000) }),
        new("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder, HorizontalAlignment = Enum.HorizontalAlignment.Center }) })
    local shown = 0
    local function esc(t) return (t:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub('"', "&quot;"):gsub("'", "&apos;")) end
    local function show(text)
        text = clean(text)
        if text == "" then return end
        shown = shown + 1
        local H = 76
        local dur = math.clamp(7 + #text / 25, 8, 14)
        local who = tostring(State.OWNER_NAME or "Owner")
        local badge = tostring(State.OWNER_BADGE or "")
        local head = esc(who) .. (badge ~= "" and (" " .. badge) or "") .. " : "
        local wrap = new("Frame", { Size = UDim2.new(1, 0, 0, 0), BackgroundTransparency = 1, LayoutOrder = shown, ZIndex = 100, Parent = Holder })
        local lbl = new("TextLabel", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, H), Position = UDim2.fromOffset(0, -18),
            Text = '<font color="rgb(255,200,70)">' .. head .. '</font>' .. esc(text), RichText = true, TextScaled = true, TextWrapped = true,
            Font = Enum.Font.GothamBlack, TextColor3 = Color3.fromRGB(255, 255, 255), TextStrokeColor3 = Color3.new(0, 0, 0),
            TextTransparency = 1, TextStrokeTransparency = 1, ZIndex = 100, Parent = wrap }, {
            new("UITextSizeConstraint", { MaxTextSize = 30, MinTextSize = 11 }) })
        tw(wrap, 0.35, { Size = UDim2.new(1, 0, 0, H) })
        tw(lbl, 0.5, { Position = UDim2.fromOffset(0, 0), TextTransparency = 0, TextStrokeTransparency = 0 }, Enum.EasingStyle.Back)
        local sid = tostring(State.ANNOUNCE_SOUND_ID or ""):gsub("%D", "")
        local played = false
        if sid ~= "" then
            played = pcall(function()   -- a missing / private / blocked sound can never break the hub
                local snd = Instance.new("Sound")
                snd.SoundId, snd.Volume, snd.Parent = "rbxassetid://" .. sid, tonumber(State.ANNOUNCE_SOUND_VOLUME) or 1, Gui
                snd.Ended:Connect(function() snd:Destroy() end)
                snd:Play()
                game:GetService("Debris"):AddItem(snd, 15)
            end)
        end
        if not played then play("on") end
        task.delay(dur, function()
            pcall(function()
                tw(lbl, 0.6, { Position = UDim2.fromOffset(0, -10), TextTransparency = 1, TextStrokeTransparency = 1 }, Enum.EasingStyle.Quad)
                task.wait(0.6)
                tw(wrap, 0.3, { Size = UDim2.new(1, 0, 0, 0) })
                task.wait(0.32)
                wrap:Destroy()
            end)
        end)
    end
    State.showAnnouncement = show

    ---------------------------------------------------------------- everyone: check for a new announcement
    local seen, first = nil, true
    local function poll()
        local url = base .. "/announce?_=" .. os.time() .. math.random(1000, 9999)
        local body
        if REQ then
            local ok, res = pcall(REQ, { Url = url, Method = "GET", Headers = { ["Cache-Control"] = "no-cache" } })
            if ok and type(res) == "table" and (tonumber(res.StatusCode) or 200) == 200 and type(res.Body) == "string" then body = res.Body end
        end
        if not body then
            local ok, b = pcall(function() return game:HttpGet(url) end)
            if ok and type(b) == "string" then body = b end
        end
        if not body then return end
        local ok, d = pcall(function() return HS:JSONDecode(body) end)
        if not ok or type(d) ~= "table" or d.ok ~= true then return end
        if d.none or type(d.id) ~= "string" or type(d.text) ~= "string" then first = false return end
        if d.id == seen then return end
        -- on joining, ignore announcements that are already old; only brand-new ones pop up
        local old = first and (tonumber(d.ageSec) or 999) > 20
        first, seen = false, d.id
        if not old then show(d.text) end
    end
    State.pollAnnouncements = function() task.spawn(pcall, poll) end
    if base ~= "" and not base:find("YOUR%-SUBDOMAIN") then
        task.spawn(function()
            task.wait(2 + math.random() * 4)
            while Gui.Parent do
                pcall(poll)
                task.wait(25 + math.random() * 10)   -- ~every 30s, spread out so servers aren't all hit at once
            end
        end)
    end

    ---------------------------------------------------------------- owner only: publish one
    local function getToken()
        local t = ENV.HH_ADMIN_TOKEN
        if type(t) ~= "string" or t == "" then
            t = nil
            pcall(function()
                local f = State.ADMIN_TOKEN_FILE
                if isfile and readfile and isfile(f) then t = readfile(f) end
            end)
        end
        t = tostring(t or ""):gsub("%s+", "")
        return t
    end
    State.sendAnnouncement = function(text)
        if not State.ADMINS[LP.UserId] then return end -- (the Worker checks the token too, this is just so nobody else even tries)
        text = clean(text)
        if text == "" then notify("Announcement", "Type a message after !globalmessage", 4) return end
        local token = getToken()
        if token == "" then
            notify("Admin token needed", "Set your token once (see KEYSYSTEM_SETUP.md, step 'Announcements'). It is never stored in the shared script.", 8)
            return
        end
        if not REQ then notify("Can't send", "Your executor doesn't support web requests (needs request / http_request).", 6) return end
        task.spawn(function()
            local ok, res = pcall(REQ, { Url = base .. "/admin/announce", Method = "POST",
                Headers = { ["Content-Type"] = "application/json", ["x-admin-token"] = token },
                Body = HS:JSONEncode({ text = text }) })
            if not ok or type(res) ~= "table" then notify("Announcement failed", "Couldn't reach the server.", 5) return end
            local code = tonumber(res.StatusCode) or 0
            local d = {}
            pcall(function() d = HS:JSONDecode(res.Body) end)
            if code == 200 and d.ok then
                notify("📣 Announcement sent", "Every hub user will see it within ~30 seconds.", 5)
                State.pollAnnouncements()
            elseif code == 401 then notify("Wrong admin token", "That token doesn't match the one in Cloudflare.", 6)
            elseif code == 429 then notify("Slow down", "Wait " .. tostring(d.retryInSeconds or 10) .. "s between announcements.", 4)
            else notify("Announcement failed", "Server said " .. tostring(code) .. " " .. tostring(d.reason or ""), 6) end
        end)
    end
end

------------------------------------------------------------------ TROLL TOOLS (phase / headphase / silly effects / panic)
-- Everything lives inside this one block (no new top-level variables). All of it is client-side:
--  Anything that moves YOUR character (phase, headphase, spin, vibrate...) is seen by everyone, because Roblox lets you move your own body.
;(function()
    local T = {}
    State.Troll = T
    T.spinSpeed = 12
    T.vibAmt = 0.5
    T.lagAmt = 1
    local fx = {}
    local function enabled() return Saved.trollOn ~= false end
    local function guard()
        if enabled() then return true end
        notify("Troll tools are off", "Turn them on in Settings or at the top of the Troll tab.", 4)
        return false
    end
    local function runCmd(name, arg)
        for _, c in ipairs(Commands) do
            if c.name == name then pcall(c.run, arg or "") return true end
        end
        return false
    end
    local function tchar(p) return p and p.Parent and p.Character end
    local function setAnimate(on)
        local an = LP.Character and LP.Character:FindFirstChild("Animate")
        if not an then return end
        pcall(function() an.Disabled = not on end)
        pcall(function() an.Enabled = on end)
    end
    local function stopOwnTracks()
        pcall(function()
            local an = getHum() and getHum():FindFirstChildOfClass("Animator")
            if an then for _, t in ipairs(an:GetPlayingAnimationTracks()) do t:Stop(0) end end
        end)
    end

    ---------------------------------------------------------------- animation copying (used by phase and by copy-moves)
    local function mirrorAnims(st, tch)
        local th = tch:FindFirstChildOfClass("Humanoid")
        local mh = getHum()
        local ta = th and th:FindFirstChildOfClass("Animator")
        local ma = mh and (mh:FindFirstChildOfClass("Animator") or mh)
        if not (ta and ma) then return end
        local seen = {}
        for _, tt in ipairs(ta:GetPlayingAnimationTracks()) do
            local a = tt.Animation
            local id = a and a.AnimationId
            if id and id ~= "" then
                seen[id] = true
                local mine = st.tracks[id]
                if mine == nil then
                    local an = Instance.new("Animation")
                    an.AnimationId = id
                    local ok, tr = pcall(function() return ma:LoadAnimation(an) end)
                    if ok and tr then
                        pcall(function() tr.Priority = Enum.AnimationPriority.Action4 end)
                        pcall(function() tr.Looped = tt.Looped end)
                        st.tracks[id] = tr
                        mine = tr
                    else
                        st.tracks[id] = false
                    end
                end
                if mine then
                    if not mine.IsPlaying then pcall(function() mine:Play(0.15, math.max(tt.WeightCurrent, 0.05), tt.Speed) end) end
                    pcall(function() mine:AdjustSpeed(tt.Speed) end)
                    pcall(function() mine:AdjustWeight(math.max(tt.WeightCurrent, 0.05), 0.1) end)
                    if tt.Length > 0 and math.abs(mine.TimePosition - tt.TimePosition) > 0.25 then pcall(function() mine.TimePosition = tt.TimePosition % tt.Length end) end
                end
            end
        end
        for id, tr in pairs(st.tracks) do
            if tr and not seen[id] and tr.IsPlaying then pcall(function() tr:Stop(0.2) end) end
        end
    end
    local function dropTracks(st)
        for _, tr in pairs(st.tracks) do if tr then pcall(function() tr:Stop(0.1) tr:Destroy() end) end end
    end

    ---------------------------------------------------------------- !copymoves (stay where you are, copy their animations)
    local function stopCopy(silent)
        local cm = T.cm
        if not cm then return end
        T.cm = nil
        for _, c in ipairs(cm.conns) do pcall(function() c:Disconnect() end) end
        dropTracks(cm)
        if cm.char == LP.Character then setAnimate(true) end
        Active.remove("copymoves")
        if not silent then notify("Stopped copying", nil, 3) end
    end
    local function startCopy(p)
        if not guard() then return end
        if p == LP then notify("Pick someone else") return end
        if not tchar(p) then notify("Can't copy", p.DisplayName .. " has no character right now.") return end
        T.unphase(true)
        stopCopy(true)
        local cm = { plr = p, conns = {}, tracks = {}, char = LP.Character }
        T.cm = cm
        setAnimate(false)
        stopOwnTracks()
        cm.conns[1] = RunService.Heartbeat:Connect(function()
            if T.cm ~= cm then return end
            local tch = tchar(cm.plr)
            if tch then pcall(mirrorAnims, cm, tch) end
        end)
        Active.add("copymoves", "Copying " .. p.DisplayName, function() stopCopy() end)
        notify("Copying " .. p.DisplayName, "You still walk around, but you do their dances and moves · !stopcopy to stop")
    end

    ---------------------------------------------------------------- !phase
    local function stopPhase(silent, why)
        local ph = T.ph
        if not ph then return end
        T.ph = nil
        for _, c in ipairs(ph.conns) do pcall(function() c:Disconnect() end) end
        pcall(function() RunService:UnbindFromRenderStep("HH_Phase") end)
        dropTracks(ph)
        for part in pairs(ph.cc) do pcall(function() if part.Parent then part.CanCollide = true end end) end
        for part in pairs(ph.vis) do pcall(function() if part.Parent then part.LocalTransparencyModifier = 0 end end) end
        if ph.char and ph.char == LP.Character then setAnimate(true) end
        Active.remove("phase")
        if not silent then notify("Phase off", why or "You're back to normal.", 3) end
    end
    local function startPhase(p)
        if not guard() then return end
        local myR, myH = getRoot(), getHum()
        if not (myR and myH) then notify("No character", "Wait until you spawn.") return end
        if p == LP then notify("Can't phase into yourself") return end
        local tr = tchar(p) and tchar(p):FindFirstChild("HumanoidRootPart")
        if not tr then notify("Can't phase", p.DisplayName .. " has no character right now.") return end
        T.unhead(true)
        stopCopy(true)
        stopPhase(true)
        runCmd("unattach")
        local ph = { plr = p, conns = {}, tracks = {}, cc = {}, vis = {}, char = LP.Character, off = CFrame.new(0, 0, 0) }
        T.ph = ph
        setAnimate(false) -- so you only play THEIR moves
        stopOwnTracks()
        local function follow()
            local r, h = getRoot(), getHum()
            local tch = tchar(ph.plr)
            local t = tch and tch:FindFirstChild("HumanoidRootPart")
            if not (r and h and t) then return nil end -- target respawning: just wait for their new body
            r.CFrame = t.CFrame * ph.off
            r.AssemblyLinearVelocity = t.AssemblyLinearVelocity
            r.AssemblyAngularVelocity = Vector3.new()
            return tch
        end
        ph.conns[#ph.conns + 1] = RunService.Stepped:Connect(function()
            local ch = LP.Character
            if T.ph ~= ph or not ch then return end
            for _, d in ipairs(ch:GetDescendants()) do
                if d:IsA("BasePart") and d.CanCollide then ph.cc[d] = true d.CanCollide = false end
            end
        end)
        ph.conns[#ph.conns + 1] = RunService.Heartbeat:Connect(function()
            if T.ph ~= ph then return end
            pcall(function()
                local tch = follow()
                if tch then mirrorAnims(ph, tch) end
            end)
        end)
        -- on YOUR screen: your own body is made see-through so you don't stare at a clipping double, and you stay glued every frame
        pcall(function()
            RunService:BindToRenderStep("HH_Phase", Enum.RenderPriority.Camera.Value + 1, function()
                if T.ph ~= ph then return end
                pcall(follow)
                local ch = LP.Character
                if ch then
                    for _, d in ipairs(ch:GetDescendants()) do
                        if d:IsA("BasePart") then ph.vis[d] = true d.LocalTransparencyModifier = 1 end
                    end
                end
            end)
        end)
        Active.add("phase", "Phased into " .. p.DisplayName, function() stopPhase(false, "Stopped.") end)
        notify("Phased into " .. p.DisplayName, "You're inside them and copying their moves · tap the top bar or type !unphase")
    end

    ---------------------------------------------------------------- !headphase
    local function stopHead(silent, why)
        local hd = T.hd
        if not hd then return end
        T.hd = nil
        for _, c in ipairs(hd.conns) do pcall(function() c:Disconnect() end) end
        pcall(function()
            if hd.neck and hd.neck.Parent then
                if hd.neckMode == "enabled" then hd.neck.Enabled = true else hd.neck.Part0 = hd.part0 end
            end
        end)
        pcall(function() if hd.head and hd.head.Parent then hd.head.CanCollide = hd.headCC end end)
        pcall(function() if hd.hum and hd.hum.Parent then hd.hum.RequiresNeck = hd.reqNeck end end)
        Active.remove("headphase")
        if not silent then notify("Head phase off", why or "Your head is back on your body.", 3) end
    end
    local function startHead(p)
        if not guard() then return end
        local ch, hum = LP.Character, getHum()
        local myHead = ch and ch:FindFirstChild("Head")
        local neck = ch and ch:FindFirstChild("Neck", true)
        if not (hum and myHead and neck and neck:IsA("Motor6D")) then notify("Can't headphase", "Your character needs a head and neck (normal R6/R15).") return end
        if p == LP then notify("Can't headphase yourself") return end
        local th = tchar(p) and tchar(p):FindFirstChild("Head")
        if not th then notify("Can't headphase", p.DisplayName .. " has no head right now.") return end
        T.unphase(true)
        stopHead(true)
        if fx.bobble and fx.bobble.on then T.fx("bobble", false) end
        local hd = { plr = p, conns = {}, head = myHead, neck = neck, hum = hum, reqNeck = hum.RequiresNeck, headCC = myHead.CanCollide, part0 = neck.Part0,
            off = CFrame.new(0, 0, 0) }
        T.hd = hd
        pcall(function() hum.RequiresNeck = false end) -- otherwise Roblox kills you when the head comes off
        local ok = pcall(function() neck.Enabled = false end)
        if ok and neck.Enabled == false then hd.neckMode = "enabled" else hd.neckMode = "part0" pcall(function() neck.Part0 = nil end) end
        hd.conns[#hd.conns + 1] = RunService.Stepped:Connect(function()
            if T.hd == hd and hd.head.Parent then hd.head.CanCollide = false end
        end)
        hd.conns[#hd.conns + 1] = RunService.Heartbeat:Connect(function()
            if T.hd ~= hd then return end
            pcall(function()
                local t = tchar(hd.plr) and tchar(hd.plr):FindFirstChild("Head")
                if not (t and hd.head.Parent) then return end -- target respawning: wait
                hd.head.CFrame = t.CFrame * hd.off
                hd.head.AssemblyLinearVelocity = Vector3.new()
                hd.head.AssemblyAngularVelocity = Vector3.new()
            end)
        end)
        Active.add("headphase", "Head in " .. p.DisplayName .. "'s head", function() stopHead(false, "Stopped.") end)
        notify("Head phased into " .. p.DisplayName, "!unheadphase to stop")
    end

    ---------------------------------------------------------------- !snake
    -- Head leads (it follows your real movement). Every other body part is cut loose from the rig and laid out in a line behind it,
    -- each one sitting on a point further back along the head's recorded path, lying flat and pointing along the direction of travel.
    -- Parts are moved by you, so everyone sees the same thing (same trick as phase / headphase).
    local SNAKE_RANK = { Torso = 1, UpperTorso = 1, LowerTorso = 2, ["Right Arm"] = 3, ["Left Arm"] = 4, ["Right Leg"] = 5, ["Left Leg"] = 6,
        RightUpperArm = 3, RightLowerArm = 4, RightHand = 5, LeftUpperArm = 6, LeftLowerArm = 7, LeftHand = 8,
        RightUpperLeg = 9, RightLowerLeg = 10, RightFoot = 11, LeftUpperLeg = 12, LeftLowerLeg = 13, LeftFoot = 14 }
    local function stopSnake(silent, why)
        local sn = T.sn
        if not sn then return end
        T.sn = nil
        for _, c in ipairs(sn.conns) do pcall(function() c:Disconnect() end) end
        local root = sn.root
        -- stack every part on the root first so the joints snap them straight back instead of flinging them
        for _, s in ipairs(sn.segs) do
            pcall(function()
                if s.p.Parent and root.Parent then
                    s.p.CFrame = root.CFrame
                    s.p.AssemblyLinearVelocity = Vector3.new()
                    s.p.AssemblyAngularVelocity = Vector3.new()
                end
            end)
        end
        pcall(function() if sn.head.Parent and root.Parent then sn.head.CFrame = root.CFrame * CFrame.new(0, 1.5, 0) end end)
        for _, m in ipairs(sn.motors) do
            pcall(function()
                if m.j.Parent then
                    if m.mode == "enabled" then m.j.Enabled = m.was else m.j.Part0 = m.p0 end
                end
            end)
        end
        for _, s in ipairs(sn.segs) do pcall(function() if s.p.Parent then s.p.CanCollide = s.cc end end) end
        pcall(function() if sn.head.Parent then sn.head.CanCollide = sn.headCC end end)
        pcall(function() if root.Parent then root.CanCollide = sn.rootCC if sn.r6 then root.CFrame = root.CFrame + Vector3.new(0, 3, 0) end end end)
        pcall(function() if sn.hum.Parent then sn.hum.RequiresNeck = sn.reqNeck sn.hum.CameraOffset = sn.camOff end end)
        setAnimate(true)
        Active.remove("snake")
        if T.syncUI then pcall(T.syncUI) end
        if not silent then notify("Snake off", why or "You're back in one piece.", 3) end
    end
    local function startSnake()
        if not guard() then return end
        local ch, hum, root = LP.Character, getHum(), getRoot()
        local head = ch and ch:FindFirstChild("Head")
        if not (ch and hum and root and head and head:IsA("BasePart") and hum.Health > 0) then notify("Can't snake", "You need a normal living character with a head.") return end
        if T.sn then stopSnake(true) end
        if T.ph then T.unphase(true) end
        if T.hd then stopHead(true) end
        if T.cm and T.uncopy then T.uncopy(true) end
        for name, f in pairs(fx) do if f.on then T.fx(name, false) end end
        pcall(stopOwnTracks) setAnimate(false) stopOwnTracks()
        local sn = { conns = {}, motors = {}, segs = {}, hum = hum, root = root, head = head, r6 = hum.RigType == Enum.HumanoidRigType.R6,
            reqNeck = hum.RequiresNeck, camOff = hum.CameraOffset, headCC = head.CanCollide, rootCC = root.CanCollide, gy = nil, spd = 0, last = nil }
        -- body parts (accessories stay welded to the part they sit on, so hats ride the head and the rest follow their limb)
        local list = {}
        for _, p in ipairs(ch:GetChildren()) do
            if p:IsA("BasePart") and p ~= root and p ~= head then list[#list + 1] = p end
        end
        table.sort(list, function(a, b)
            local ra, rb = SNAKE_RANK[a.Name] or 50, SNAKE_RANK[b.Name] or 50
            if ra ~= rb then return ra < rb end
            return a.Name < b.Name
        end)
        for _, p in ipairs(list) do sn.segs[#sn.segs + 1] = { p = p, cc = p.CanCollide, len = math.max(p.Size.Y, 0.4), h = p.Size.Z / 2 } end
        -- distance behind the head for each segment
        local d, prevHalf = 0, math.max(head.Size.Z, 1) / 2
        for _, s in ipairs(sn.segs) do
            d = d + prevHalf + s.len / 2 + 0.12
            s.d = d
            prevHalf = s.len / 2
        end
        sn.maxD = d + 2
        T.sn = sn
        -- cut every joint
        for _, j in ipairs(ch:GetDescendants()) do
            if j:IsA("Motor6D") then
                local m = { j = j, was = j.Enabled, p0 = j.Part0 }
                pcall(function() j.Enabled = false end)
                if j.Enabled == false then m.mode = "enabled" else m.mode = "part0" pcall(function() j.Part0 = nil end) end
                sn.motors[#sn.motors + 1] = m
            end
        end
        pcall(function() hum.RequiresNeck = false end) -- otherwise Roblox kills you when the head comes off
        if sn.r6 then pcall(function() root.CanCollide = true end) end -- R6 stands on its legs; they're gone, so the root holds you up
        pcall(function() hum.CameraOffset = Vector3.new(0, 2.2, 0) end)
        -- ground height under you (so the snake lies on the floor)
        local rp = RaycastParams.new()
        rp.FilterType = Enum.RaycastFilterType.Exclude
        rp.FilterDescendantsInstances = { ch }
        local function groundY()
            local hit = workspace:Raycast(root.Position, Vector3.new(0, -30, 0), rp)
            if hit then return hit.Position.Y end
            return root.Position.Y - (sn.r6 and 3 or (hum.HipHeight + root.Size.Y / 2))
        end
        sn.gy = groundY()
        -- trail of the head's path: newest point is the live head. Start with a straight tail behind you.
        local look = Vector3.new(root.CFrame.LookVector.X, 0, root.CFrame.LookVector.Z)
        look = look.Magnitude > 0.01 and look.Unit or Vector3.new(0, 0, -1)
        local hp0 = Vector3.new(root.Position.X, sn.gy, root.Position.Z)
        local pts, steps = {}, math.ceil(sn.maxD / 0.5) + 2
        for i = steps, 0, -1 do pts[#pts + 1] = { pos = hp0 - look * (i * 0.5), acc = (steps - i) * 0.5 } end
        sn.pts, sn.look = pts, look
        local function posAt(s)
            local n = #pts
            local k = n
            while k > 2 and pts[k - 1].acc > s do k = k - 1 end
            local a, b = pts[k - 1], pts[k]
            local span = b.acc - a.acc
            local t = span > 1e-4 and math.clamp((s - a.acc) / span, 0, 1) or 1
            return a.pos:Lerp(b.pos, t)
        end
        local function flat(v) return Vector3.new(v.X, 0, v.Z) end
        sn.conns[#sn.conns + 1] = RunService.Stepped:Connect(function()
            if T.sn ~= sn then return end
            if head.Parent then head.CanCollide = false end
            for _, s in ipairs(sn.segs) do if s.p.Parent then s.p.CanCollide = false end end
        end)
        sn.conns[#sn.conns + 1] = RunService.Heartbeat:Connect(function(dt)
            if T.sn ~= sn then return end
            if not (root.Parent and head.Parent and hum.Parent) then stopSnake(true) return end
            pcall(function()
                local gy = groundY()
                sn.gy = sn.gy + (gy - sn.gy) * math.min(1, dt * 14) -- glide over bumps and steps
                local hp = Vector3.new(root.Position.X, sn.gy, root.Position.Z)
                -- extend the trail
                local n = #pts
                local live, prev = pts[n], pts[n - 1]
                local dd = (hp - prev.pos).Magnitude
                live.pos, live.acc = hp, prev.acc + dd
                if dd >= 0.3 then pts[n + 1] = { pos = hp, acc = live.acc } end
                while #pts > 4 and pts[2].acc < live.acc - sn.maxD - 1 do table.remove(pts, 1) end
                local total = pts[#pts].acc
                -- which way the head faces: where you're looking when still, where you're travelling when moving
                local vel = flat(root.AssemblyLinearVelocity)
                sn.spd = sn.spd + (vel.Magnitude - sn.spd) * math.min(1, dt * 8)
                local want = flat(root.CFrame.LookVector)
                if vel.Magnitude > 2 then want = vel.Unit end
                if want.Magnitude > 0.01 then
                    sn.look = (sn.look + (want.Unit - sn.look) * math.min(1, dt * 12))
                    if sn.look.Magnitude < 0.01 then sn.look = want.Unit end
                    sn.look = sn.look.Unit
                end
                local up = Vector3.new(0, 1, 0)
                local clock = os.clock()
                local wig = 0.45 * math.clamp(sn.spd / 10, 0, 1)
                -- head
                head.CFrame = CFrame.lookAt(hp + Vector3.new(0, head.Size.Y / 2, 0), hp + Vector3.new(0, head.Size.Y / 2, 0) + sn.look)
                head.AssemblyLinearVelocity = Vector3.new()
                head.AssemblyAngularVelocity = Vector3.new()
                -- body
                for _, s in ipairs(sn.segs) do
                    if s.p.Parent then
                        local at = total - s.d
                        local pc = posAt(at)
                        local dir = flat(posAt(at + 0.7) - posAt(math.max(at - 0.7, pts[1].acc)))
                        if dir.Magnitude < 0.05 then dir = sn.look end
                        dir = dir.Unit
                        local amp = wig * math.min(1, s.d / 5)
                        local off = dir:Cross(up) * (math.sin(clock * 7 - s.d * 0.9) * amp)
                        local pos = pc + off + Vector3.new(0, s.h, 0)
                        s.p.CFrame = CFrame.lookAt(pos, pos + dir) * CFrame.Angles(-math.pi / 2, 0, 0)
                        s.p.AssemblyLinearVelocity = Vector3.new()
                        s.p.AssemblyAngularVelocity = Vector3.new()
                    end
                end
            end)
        end)
        local hd = hum.Died:Connect(function() if T.sn == sn then stopSnake(false, "You died.") end end)
        sn.conns[#sn.conns + 1] = hd
        Active.add("snake", "Snake mode", function() stopSnake(false, "Stopped.") end)
        if T.syncUI then pcall(T.syncUI) end
        notify("You're a snake", "Your head leads and your body trails behind · !unsnake to stop")
    end

    ---------------------------------------------------------------- silly effects on your own avatar (all toggles, all stopped by panic)
    local function neckOf() local c = LP.Character return c and c:FindFirstChild("Neck", true) end
    local function def(name, label, o) o.label = label fx[name] = o end
    def("spin", "Spinning", {
        start = function() local r = getRoot() if r then new("BodyAngularVelocity", { Name = "HH_TrollSpin", MaxTorque = Vector3.new(0, math.huge, 0), AngularVelocity = Vector3.new(0, T.spinSpeed, 0), P = 1e5, Parent = r }) end end,
        step = function() local r = getRoot() local b = r and r:FindFirstChild("HH_TrollSpin") if b and b.AngularVelocity.Y ~= T.spinSpeed then b.AngularVelocity = Vector3.new(0, T.spinSpeed, 0) end end,
        stop = function() local r = getRoot() local b = r and r:FindFirstChild("HH_TrollSpin") if b then b:Destroy() end end })
    def("ragdoll", "Ragdoll", {
        start = function() local h = getHum() if h then h.PlatformStand = true end end,
        step = function() local h = getHum() if h and not h.PlatformStand then h.PlatformStand = true end end,
        stop = function() local h = getHum() if h then h.PlatformStand = false pcall(function() h:ChangeState(Enum.HumanoidStateType.GettingUp) end) end end })
    def("bobble", "Bobblehead", {
        start = function() local n = neckOf() if n then T.bobN, T.bobC0 = n, n.C0 end end,
        step = function()
            local n = T.bobN
            if n and n.Parent and not T.hd then
                local t = tick()
                n.C0 = T.bobC0 * CFrame.Angles(math.sin(t * 9) * 0.45, 0, math.sin(t * 6) * 0.35)
            end
        end,
        stop = function() pcall(function() if T.bobN and T.bobN.Parent then T.bobN.C0 = T.bobC0 end end) T.bobN = nil end })
    def("moonwalk", "Moonwalk", {
        start = function() local h = getHum() if h then h.AutoRotate = false end end,
        step = function(dt)
            local r, h = getRoot(), getHum()
            if r and h and not T.ph then
                local d = h.MoveDirection
                if d.Magnitude > 0.1 then r.CFrame = CFrame.lookAt(r.Position, r.Position - Vector3.new(d.X, 0, d.Z)) end
            end
        end,
        stop = function() local h = getHum() if h then h.AutoRotate = true end end })
    -- vibrate + waddle share one "jiggle" offset on the root part (see the loop below), so they never fight each other
    def("vibrate", "Vibrating", {})
    def("waddle", "Waddling", {})
    def("lag", "Fake lag", {
        start = function() T.lag = { mode = "run", t = 0, runFor = 0.8, holdFor = 0.5 } end,
        step = function(dt)
            local r, h, L = getRoot(), getHum(), T.lag
            if not (r and h and L) or T.ph then return end
            L.t = L.t + dt
            local k = T.lagAmt or 1
            if L.mode == "run" then
                if L.t >= L.runFor then
                    -- freeze: other players see you stop dead while you keep "moving" in the background
                    L.mode, L.t = "hold", 0
                    L.holdFor = (0.35 + math.random() * 0.5) * k
                    L.cf, L.vel, L.dist = r.CFrame, r.AssemblyLinearVelocity, 0
                    r.Anchored = true
                end
            else
                local d = h.MoveDirection
                if L.dist < 22 then
                    local step = Vector3.new(d.X, 0, d.Z) * h.WalkSpeed * dt
                    L.cf = L.cf + step
                    L.dist = L.dist + step.Magnitude
                end
                if L.t >= L.holdFor then
                    -- rubber-band: let go and snap to where you "really" were
                    r.Anchored = false
                    r.CFrame = L.cf
                    r.AssemblyLinearVelocity = L.vel
                    L.mode, L.t = "run", 0
                    L.runFor = (0.6 + math.random() * 0.9) / math.max(k, 0.5)
                end
            end
        end,
        stop = function() local r = getRoot() if r then r.Anchored = false end T.lag = nil end })
    def("float", "Floating", {
        start = function() local h = getHum() if h then T.floatBase = h.HipHeight end end,
        step = function() local h = getHum() if h and T.floatBase then h.HipHeight = T.floatBase + 2.6 + math.sin(tick() * 2.2) * 0.5 end end,
        stop = function() local h = getHum() if h and T.floatBase then h.HipHeight = T.floatBase end T.floatBase = nil end })
    def("zoom", "Zoomies", {
        start = function() State.WS = 60 end,
        stop = function() State.WS = nil local h = getHum() if h then h.WalkSpeed = 16 end end })
    def("moongrav", "Moon gravity", {
        start = function() State.Grav = DefaultGravity * 0.25 end,
        stop = function() State.Grav = nil workspace.Gravity = DefaultGravity end })
    def("superjump", "Super jump", {
        start = function() State.JP = 120 end,
        stop = function() State.JP = nil local h = getHum() if h then h.JumpPower = 50 end end })
    function T.fx(name, v)
        local f = fx[name]
        if not f then return end
        v = v == true
        if v and not guard() then return end
        if (f.on == true) == v then return end
        f.on = v
        if v then
            pcall(f.start or function() end)
            Active.add("fx_" .. name, f.label, function() T.fx(name, false) end)
        else
            pcall(f.stop or function() end)
            Active.remove("fx_" .. name)
        end
        if T.syncUI then pcall(T.syncUI) end
    end
    function T.fxOn(name) return fx[name] and fx[name].on == true end
    function T.rocket()
        if not guard() then return end
        local r = getRoot()
        if not r then return end
        r.AssemblyLinearVelocity = Vector3.new(r.AssemblyLinearVelocity.X, 170, r.AssemblyLinearVelocity.Z)
        task.spawn(function() -- soft landing so you don't get hurt
            task.wait(1.4)
            local t0 = tick()
            while tick() - t0 < 7 do
                local rr, hh = getRoot(), getHum()
                if not rr or not hh then return end
                local v = rr.AssemblyLinearVelocity
                if v.Y < -28 then rr.AssemblyLinearVelocity = Vector3.new(v.X, -28, v.Z) end
                if hh.FloorMaterial ~= Enum.Material.Air then return end
                RunService.Heartbeat:Wait()
            end
        end)
    end
    local function jiggle()
        local r = getRoot()
        if not r then T.jigOff = nil return end
        local want = (fx.vibrate.on or fx.waddle.on) and not T.ph
        if not want then
            if T.jigOff then r.CFrame = r.CFrame * T.jigOff:Inverse() T.jigOff = nil end
            return
        end
        T.jigSign = -(T.jigSign or 1)
        local off = CFrame.new()
        if fx.vibrate.on then
            local a = T.vibAmt or 0.5
            off = off * CFrame.new(T.jigSign * a, 0, (math.random() - 0.5) * a * 0.6) * CFrame.Angles(0, T.jigSign * 0.3 * a, 0)
        end
        if fx.waddle.on then off = off * CFrame.Angles(0, 0, math.sin(tick() * 9) * 0.3) end
        -- take off last frame's wiggle, put on this frame's: your real position never drifts, only the shake is added
        r.CFrame = r.CFrame * (T.jigOff or CFrame.new()):Inverse() * off
        T.jigOff = off
    end
    bind(RunService.Heartbeat, function(dt)
        pcall(jiggle)
        for name, f in pairs(fx) do
            if f.on and f.step then
                local ok, err = pcall(f.step, dt)
                if not ok and not f.err then f.err = true notify("Effect hit an error", name .. ": " .. tostring(err):gsub("^.-:%d+: ", ""), 6) end
            end
        end
    end)
    ---------------------------------------------------------------- public + safety
    function T.phase(p) startPhase(p) end
    function T.unphase(silent) stopPhase(silent) end
    function T.headphase(p) startHead(p) end
    function T.unhead(silent) stopHead(silent) end
    function T.snake() if T.sn then stopSnake() else startSnake() end end
    function T.unsnake(silent) stopSnake(silent) end
    function T.copy(p) startCopy(p) end
    function T.uncopy(silent) stopCopy(silent) end
    function T.panic()
        stopSnake(true)
        stopPhase(true)
        stopHead(true)
        stopCopy(true)
        for name in pairs(fx) do T.fx(name, false) end
        runCmd("unattach")
        runCmd("unspin")
        runCmd("unstare")
        if Toggles.Fly and Toggles.Fly.Value then runCmd("unfly") end
        if Toggles.Noclip and Toggles.Noclip.Value then runCmd("clip") end
        if T.syncUI then pcall(T.syncUI, true) end
        notify("Troll stuff stopped", "Everything is back to normal.", 3)
    end
    bind(LP.CharacterAdded, function()
        if T.ph then stopPhase(false, "You respawned.") end
        if T.hd then stopHead(false, "You respawned.") end
        if T.sn then stopSnake(true) end
        if T.cm then stopCopy(false) end
        T.jigOff, T.lag = nil, nil
        for name, f in pairs(fx) do if f.on then T.fx(name, false) end end
    end)
    bind(Players.PlayerRemoving, function(p)
        if T.ph and T.ph.plr == p then stopPhase(false, p.DisplayName .. " left.") end
        if T.hd and T.hd.plr == p then stopHead(false, p.DisplayName .. " left.") end
        if T.cm and T.cm.plr == p then stopCopy(false) end
    end)
    onCleanup(function()
        stopSnake(true) stopPhase(true) stopHead(true) stopCopy(true)
        for name in pairs(fx) do T.fx(name, false) end
    end)

    local function add(t) Commands[#Commands + 1] = t end
    add({ name = "phase", arg = "player", ask = "Whose body do you want to phase into?", usage = "display name", desc = "Slide into a player's body and copy all their moves", run = function(p) T.phase(p) end })
    add({ name = "unphase", desc = "Get out of the body you phased into", run = function() if T.ph then T.unphase() else notify("You're not phased") end end })
    add({ name = "headphase", arg = "player", ask = "Whose head do you want to put yours in?", usage = "display name", desc = "Put your head in theirs", run = function(p) T.headphase(p) end })
    add({ name = "unheadphase", desc = "Take your head back", alias = { "unhead" }, run = function() if T.hd then T.unhead() else notify("Your head isn't phased") end end })
    add({ name = "snake", desc = "Turn into a snake: your head leads and the rest of your body trails behind in a line (run again to stop)", alias = { "slither" }, run = function() T.snake() end })
    add({ name = "unsnake", desc = "Put your body back together", alias = { "unslither" }, run = function() if T.sn then T.unsnake() else notify("You're not a snake") end end })
    add({ name = "copymoves", arg = "player", ask = "Whose moves do you want to copy?", usage = "display name", desc = "Do every dance and move they do, from where you stand", alias = { "mimic" }, run = function(p) T.copy(p) end })
    add({ name = "stopcopy", desc = "Stop copying someone's moves", alias = { "unmimic" }, run = function() if T.cm then T.uncopy() else notify("Not copying anyone") end end })
    add({ name = "stoptroll", desc = "Panic button: undo every troll effect at once", alias = { "panic", "untroll" }, run = function() T.panic() end })
    add({ name = "aimbot", usage = "on / off", arg = "value", optional = true, desc = "Open the Aimlock window (or: !aimbot on / off)", alias = { "aimlock", "aim" }, run = function(a)
        if State.aimCmd then State.aimCmd((a or ""):lower()) else notify("Aimlock didn't load") end
    end })
    add({ name = "unaim", desc = "Turn the aimlock off", run = function() if State.aimCmd then State.aimCmd("off") end end })
    add({ name = "reanim", usage = "on / off / menu", arg = "value", optional = true, desc = "Smoothly bend over (opens the Reanimate window; or: !reanim on / off)", alias = { "reanimate" }, run = function(a)
        if State.reanimCmd then State.reanimCmd((a or ""):lower()) else notify("Reanimate didn't load") end
    end })
    add({ name = "unreanim", desc = "Stop the bend-over", alias = { "unreanimate" }, run = function() if State.reanimCmd then State.reanimCmd("off") end end })
    add({ name = "troll", desc = "Open the Troll tab", run = function() openTab("Troll") end })
    add({ name = "ragdoll", desc = "Toggle going limp like a ragdoll", run = function() T.fx("ragdoll", not T.fxOn("ragdoll")) end })
    add({ name = "bobblehead", desc = "Toggle a wobbling bobblehead", alias = { "bobble" }, run = function() T.fx("bobble", not T.fxOn("bobble")) end })
    add({ name = "moonwalk", desc = "Toggle walking backwards-facing", run = function() T.fx("moonwalk", not T.fxOn("moonwalk")) end })
    add({ name = "vibrate", desc = "Toggle shaking like a phone", alias = { "shake" }, run = function() T.fx("vibrate", not T.fxOn("vibrate")) end })
    add({ name = "waddle", desc = "Toggle waddling side to side", run = function() T.fx("waddle", not T.fxOn("waddle")) end })
    add({ name = "levitate", desc = "Toggle floating a little above the ground", run = function() T.fx("float", not T.fxOn("float")) end })
    add({ name = "zoomies", desc = "Toggle running super fast", run = function() T.fx("zoom", not T.fxOn("zoom")) end })
    add({ name = "fakelag", desc = "Toggle looking laggy to other players", run = function() T.fx("lag", not T.fxOn("lag")) end })
    add({ name = "moongravity", desc = "Toggle floaty low gravity", alias = { "moon" }, run = function() T.fx("moongrav", not T.fxOn("moongrav")) end })
    add({ name = "superjump", desc = "Toggle a huge jump", run = function() T.fx("superjump", not T.fxOn("superjump")) end })
    add({ name = "rocket", desc = "Launch yourself into the air (soft landing)", run = function() T.rocket() end })
end)()

------------------------------------------------------------------ COMMAND PACK (data-driven: lighting, look, camera, teleport, movement, utility, server, fun, chat)
-- Every command here only changes things on YOUR screen / YOUR character. Nothing affects other players' games.
-- It lives in one block and builds its commands from tables, so adding more later is just adding table rows.
;(function() local packOk, packErr = pcall(function()
    local have = {}
    for _, c in ipairs(Commands) do
        have[c.name] = true
        for _, a in ipairs(c.alias or {}) do have[a] = true end
    end
    local added = 0
    local function add(cat, name, desc, run, extra)
        if have[name] then return end
        have[name] = true
        local t = { name = name, desc = desc, run = run, cat = cat }
        if extra then for k, v in pairs(extra) do t[k] = v end end
        Commands[#Commands + 1] = t
        added = added + 1
    end
    local function addv(cat, name, usage, desc, run) -- command that takes a value
        add(cat, name, desc, run, { arg = "value", usage = usage, optional = false })
    end
    local function addo(cat, name, usage, desc, run) -- value is optional
        add(cat, name, desc, run, { arg = "value", usage = usage, optional = true })
    end
    local function addp(cat, name, desc, run) -- takes a player
        add(cat, name, desc, run, { arg = "player", ask = "Which player?" })
    end
    local function N(a, d) local n = tonumber((tostring(a or ""):match("%-?%d+%.?%d*"))) return n or d end
    local function nums(a) local t = {} for x in tostring(a or ""):gmatch("%-?%d+%.?%d*") do t[#t + 1] = tonumber(x) end return t end
    local function toast(t, m, d) notify(t, m, d or 4) end
    local function need() local r, h = getRoot(), getHum() if not (r and h) then notify("No character", "Wait until you spawn.") end return r, h end
    local function eachPart(fn)
        local c = LP.Character
        if c then for _, d in ipairs(c:GetDescendants()) do if d:IsA("BasePart") then fn(d) end end end
    end
    local function runNamed(name, arg) for _, c in ipairs(Commands) do if c.name == name then c.run(arg or "") return true end end return false end
    local COLORS = {
        { "red", 255, 70, 70 }, { "orange", 255, 150, 50 }, { "yellow", 255, 225, 60 }, { "lime", 150, 255, 60 }, { "green", 60, 210, 90 }, { "teal", 40, 200, 190 },
        { "cyan", 70, 220, 255 }, { "blue", 70, 120, 255 }, { "purple", 150, 90, 255 }, { "magenta", 230, 70, 230 }, { "pink", 255, 130, 190 }, { "white", 245, 245, 250 },
        { "black", 20, 20, 24 }, { "gray", 130, 130, 140 }, { "brown", 130, 85, 50 }, { "gold", 255, 200, 50 },
    }
    local function col(c) return Color3.fromRGB(c[2], c[3], c[4]) end

    ---------------------------------------------------------------- shared helpers for loops, lighting snapshot, look snapshot
    local loops = {}
    local function setLoop(name, label, on, step, stop)
        if on then
            if loops[name] then return end
            loops[name] = { step = step, stop = stop }
            Active.add("c_" .. name, label, function() setLoop(name, label, false) end)
        else
            local l = loops[name]
            if not l then return end
            loops[name] = nil
            if l.stop then pcall(l.stop) end
            Active.remove("c_" .. name)
        end
    end
    local function loopCmd(cat, name, label, desc, step, stop)
        add(cat, name, desc, function() setLoop(name, label, not loops[name], step, stop) end)
    end
    bind(RunService.Heartbeat, function(dt)
        for n, l in pairs(loops) do
            if l.step then
                local ok, err = pcall(l.step, dt)
                if not ok and not l.err then l.err = true toast("!" .. n .. " hit an error", tostring(err):gsub("^.-:%d+: ", ""), 5) end
            end
        end
    end)

    local LPROPS = { "Brightness", "Ambient", "OutdoorAmbient", "ClockTime", "FogColor", "FogStart", "FogEnd", "ExposureCompensation", "ColorShift_Top", "ColorShift_Bottom", "EnvironmentDiffuseScale", "EnvironmentSpecularScale", "GlobalShadows" }
    local lsnap
    local function snapLight()
        if lsnap then return end
        lsnap = {}
        for _, p in ipairs(LPROPS) do pcall(function() lsnap[p] = Lighting[p] end) end
    end
    local function fxInst(class, name, parent)
        parent = parent or Lighting
        local i = parent:FindFirstChild("HHFX_" .. name)
        if i and i.ClassName ~= class then i:Destroy() i = nil end
        if not i then i = Instance.new(class) i.Name = "HHFX_" .. name i.Parent = parent end
        return i
    end
    local function clearFx()
        for _, c in ipairs(Lighting:GetChildren()) do if c.Name:sub(1, 5) == "HHFX_" then c:Destroy() end end
        pcall(function() for _, c in ipairs(workspace.Terrain:GetChildren()) do if c.Name:sub(1, 5) == "HHFX_" then c:Destroy() end end end)
    end
    local look = setmetatable({}, { __mode = "k" })
    local function saveLook(p) if not look[p] then look[p] = { p.Color, p.Material, p.Transparency } end end
    local function lightSet(prop, v) snapLight() pcall(function() Lighting[prop] = v end) end

    ---------------------------------------------------------------- WORLD: time of day
    local TIMES = { sunrise = 6, dawn = 5, morning = 9, noon = 12, afternoon = 15.5, goldenhour = 17.5, evening = 18, dusk = 19, twilight = 20, midnight = 0, latenight = 2 }
    for name, h in pairs(TIMES) do add("World", name, "Set the time of day to " .. name .. " (" .. h .. ":00)", function() lightSet("ClockTime", h) end) end
    loopCmd("World", "timelapse", "Time lapse", "Make the day and night cycle spin fast", function(dt) Lighting.ClockTime = (Lighting.ClockTime + dt * 1.2) % 24 end)
    addv("World", "clocktime", "0-24", "Set the exact clock time (e.g. 13.5)", function(a) lightSet("ClockTime", N(a, 14) % 24) end)
    addv("World", "exposure", "-3 to 3", "Set the camera exposure", function(a) lightSet("ExposureCompensation", N(a, 0)) end)
    addv("World", "ambient", "r g b", "Set the ambient light colour (0-255 each)", function(a) local n = nums(a) lightSet("Ambient", Color3.fromRGB(n[1] or 128, n[2] or 128, n[3] or 128)) end)
    addv("World", "outdoor", "r g b", "Set the outdoor ambient colour (0-255 each)", function(a) local n = nums(a) lightSet("OutdoorAmbient", Color3.fromRGB(n[1] or 128, n[2] or 128, n[3] or 128)) end)
    addv("World", "fogcolor", "r g b", "Set the fog colour (0-255 each)", function(a) local n = nums(a) lightSet("FogColor", Color3.fromRGB(n[1] or 192, n[2] or 192, n[3] or 192)) end)
    addv("World", "fogstart", "studs", "Set how far away fog starts", function(a) lightSet("FogStart", N(a, 0)) end)
    addv("World", "fogend", "studs", "Set how far away fog is fully thick", function(a) lightSet("FogEnd", N(a, 500)) end)
    addv("World", "lightcolor", "r g b", "Tint the top light (0-255 each)", function(a) local n = nums(a) lightSet("ColorShift_Top", Color3.fromRGB(n[1] or 0, n[2] or 0, n[3] or 0)) end)
    addv("World", "shadowcolor", "r g b", "Tint the bottom light (0-255 each)", function(a) local n = nums(a) lightSet("ColorShift_Bottom", Color3.fromRGB(n[1] or 0, n[2] or 0, n[3] or 0)) end)
    addv("World", "reflections", "0-1", "Set how shiny the world looks (environment reflections)", function(a) lightSet("EnvironmentSpecularScale", math.clamp(N(a, 1), 0, 1)) end)
    addv("World", "envlight", "0-1", "Set how much sky light lights things (environment diffuse)", function(a) lightSet("EnvironmentDiffuseScale", math.clamp(N(a, 1), 0, 1)) end)
    add("World", "globalshadows", "Toggle world shadows", function() snapLight() Lighting.GlobalShadows = not Lighting.GlobalShadows toast("Shadows", Lighting.GlobalShadows and "On" or "Off") end)
    for _, c in ipairs(COLORS) do
        add("World", "fog" .. c[1], "Fill the world with " .. c[1] .. " fog", function() snapLight() Lighting.FogColor = col(c) Lighting.FogStart = 0 Lighting.FogEnd = 260 end)
        add("World", "tint" .. c[1], "Tint all the world's ambient light " .. c[1], function()
            snapLight()
            local k = col(c)
            Lighting.Ambient = k:Lerp(Color3.new(0.3, 0.3, 0.3), 0.35)
            Lighting.OutdoorAmbient = k:Lerp(Color3.new(0.4, 0.4, 0.4), 0.3)
        end)
    end
    -- colour grading looks (one ColorCorrection effect, switched between presets)
    local GRADES = {
        grayscale = { sat = -1 }, sepia = { sat = -0.6, con = 0.05, tint = { 255, 225, 190 } }, vibrant = { sat = 0.7, con = 0.1 }, noir = { sat = -1, con = 0.4, bri = -0.05 },
        warm = { tint = { 255, 225, 200 } }, cool = { tint = { 200, 225, 255 } }, highcontrast = { con = 0.5 }, lowcontrast = { con = -0.3 }, dreamy = { sat = 0.3, bri = 0.08, tint = { 255, 230, 255 } },
        vintage = { sat = -0.3, con = 0.1, tint = { 255, 235, 205 } }, cyber = { sat = 0.5, con = 0.2, tint = { 220, 200, 255 } }, faded = { sat = -0.4, bri = 0.1 },
        nightvision = { sat = -1, bri = 0.1, con = 0.3, tint = { 120, 255, 140 } }, bloodmoon = { sat = 0.2, con = 0.2, tint = { 255, 160, 160 } }, oceangrade = { sat = 0.2, tint = { 190, 230, 255 } },
        sunsetgrade = { sat = 0.3, tint = { 255, 200, 160 } }, toxic = { sat = 0.4, tint = { 200, 255, 170 } }, overexposed = { bri = 0.25, con = -0.1 }, moody = { sat = -0.2, con = 0.25, bri = -0.08, tint = { 200, 210, 235 } },
        candy = { sat = 0.9, bri = 0.05, tint = { 255, 220, 245 } },
    }
    for name, g in pairs(GRADES) do
        add("World", name, "Colour-grade the screen: " .. name, function()
            local cc = fxInst("ColorCorrectionEffect", "Grade")
            cc.Saturation, cc.Contrast, cc.Brightness = g.sat or 0, g.con or 0, g.bri or 0
            local t = g.tint or { 255, 255, 255 }
            cc.TintColor = Color3.fromRGB(t[1], t[2], t[3])
        end)
    end
    add("World", "nograde", "Remove the colour grade", function() local c = Lighting:FindFirstChild("HHFX_Grade") if c then c:Destroy() end end)
    addv("World", "saturation", "-1 to 1", "Set colour saturation", function(a) fxInst("ColorCorrectionEffect", "Grade").Saturation = math.clamp(N(a, 0), -1, 1) end)
    addv("World", "contrast", "-1 to 1", "Set screen contrast", function(a) fxInst("ColorCorrectionEffect", "Grade").Contrast = math.clamp(N(a, 0), -1, 1) end)
    -- blur / bloom / sunrays / depth of field / atmosphere
    addv("World", "blur", "0-56", "Blur the screen (0 removes it)", function(a) local n = N(a, 12) if n <= 0 then local b = Lighting:FindFirstChild("HHFX_Blur") if b then b:Destroy() end else fxInst("BlurEffect", "Blur").Size = math.clamp(n, 0, 56) end end)
    add("World", "blurlight", "A gentle screen blur", function() fxInst("BlurEffect", "Blur").Size = 6 end)
    add("World", "blurheavy", "A heavy screen blur", function() fxInst("BlurEffect", "Blur").Size = 32 end)
    add("World", "unblur", "Remove the blur", function() local b = Lighting:FindFirstChild("HHFX_Blur") if b then b:Destroy() end end)
    add("World", "bloom", "Add a soft glow (bloom)", function() local b = fxInst("BloomEffect", "Bloom") b.Intensity, b.Size, b.Threshold = 0.8, 28, 1.6 end)
    add("World", "bloomheavy", "Add a strong dreamy glow", function() local b = fxInst("BloomEffect", "Bloom") b.Intensity, b.Size, b.Threshold = 2.2, 56, 0.9 end)
    add("World", "unbloom", "Remove the glow", function() local b = Lighting:FindFirstChild("HHFX_Bloom") if b then b:Destroy() end end)
    add("World", "sunrays", "Add sun rays", function() local s = fxInst("SunRaysEffect", "Rays") s.Intensity, s.Spread = 0.25, 1 end)
    add("World", "nosunrays", "Remove sun rays", function() local s = Lighting:FindFirstChild("HHFX_Rays") if s then s:Destroy() end end)
    add("World", "dof", "Blur the far distance (depth of field)", function() local d = fxInst("DepthOfFieldEffect", "DOF") d.FarIntensity, d.FocusDistance, d.InFocusRadius, d.NearIntensity = 0.7, 40, 30, 0 end)
    add("World", "nodof", "Remove depth of field", function() local d = Lighting:FindFirstChild("HHFX_DOF") if d then d:Destroy() end end)
    add("World", "haze", "Add soft atmospheric haze", function() local a = fxInst("Atmosphere", "Air") a.Density, a.Offset, a.Haze, a.Glare = 0.4, 0.25, 1.5, 0.3 end)
    add("World", "heavyhaze", "Add thick atmospheric haze", function() local a = fxInst("Atmosphere", "Air") a.Density, a.Offset, a.Haze, a.Glare = 0.7, 0.1, 4, 0.5 end)
    add("World", "nohaze", "Remove the haze", function() local a = Lighting:FindFirstChild("HHFX_Air") if a then a:Destroy() end end)
    addv("World", "hazecolor", "r g b", "Colour the haze (turns haze on)", function(a) local n = nums(a) local at = fxInst("Atmosphere", "Air") at.Density = at.Density > 0 and at.Density or 0.4 at.Color = Color3.fromRGB(n[1] or 199, n[2] or 199, n[3] or 199) end)
    addv("World", "sunsize", "degrees", "Change how big the sun looks", function(a) local s = Lighting:FindFirstChildOfClass("Sky") or fxInst("Sky", "Sky") s.SunAngularSize = math.clamp(N(a, 21), 0, 60) end)
    addv("World", "moonsize", "degrees", "Change how big the moon looks", function(a) local s = Lighting:FindFirstChildOfClass("Sky") or fxInst("Sky", "Sky") s.MoonAngularSize = math.clamp(N(a, 11), 0, 60) end)
    addv("World", "stars", "0-5000", "Change how many stars show at night", function(a) local s = Lighting:FindFirstChildOfClass("Sky") or fxInst("Sky", "Sky") s.StarCount = math.clamp(N(a, 3000), 0, 5000) end)
    addv("World", "clouds", "0-1", "Set cloud cover (0 = none)", function(a)
        local c = workspace.Terrain:FindFirstChildOfClass("Clouds") or fxInst("Clouds", "Clouds", workspace.Terrain)
        c.Cover = math.clamp(N(a, 0.6), 0, 1)
        c.Density = 0.7
    end)
    add("World", "noclouds", "Clear the sky of clouds", function() local c = workspace.Terrain:FindFirstChildOfClass("Clouds") if c then c.Cover = 0 end end)
    addv("World", "cloudcolor", "r g b", "Colour the clouds", function(a) local n = nums(a) local c = workspace.Terrain:FindFirstChildOfClass("Clouds") or fxInst("Clouds", "Clouds", workspace.Terrain) c.Color = Color3.fromRGB(n[1] or 255, n[2] or 255, n[3] or 255) end)
    -- water
    local function water(prop, v) pcall(function() workspace.Terrain[prop] = v end) end
    add("World", "clearwater", "Make water see-through", function() water("WaterTransparency", 0.95) end)
    add("World", "murkywater", "Make water thick and murky", function() water("WaterTransparency", 0.2) end)
    add("World", "calmwater", "Flatten the water waves", function() water("WaterWaveSize", 0) water("WaterWaveSpeed", 0) end)
    add("World", "roughwater", "Make the water choppy", function() water("WaterWaveSize", 1) water("WaterWaveSpeed", 40) end)
    add("World", "mirrorwater", "Make water reflect more", function() water("WaterReflectance", 1) end)
    addv("World", "watercolor", "r g b", "Colour the water", function(a) local n = nums(a) water("WaterColor", Color3.fromRGB(n[1] or 12, n[2] or 84, n[3] or 92)) end)
    for _, c in ipairs({ "red", "green", "blue", "purple", "pink", "yellow", "teal", "black" }) do
        for _, k in ipairs(COLORS) do
            if k[1] == c then add("World", c .. "water", "Turn the water " .. c, function() water("WaterColor", col(k)) end) end
        end
    end
    -- gravity presets (your own physics only)
    local GRAV = { mercury = 0.38, venus = 0.9, mars = 0.38, jupiter = 2.53, saturn = 1.07, pluto = 0.06, zerog = 0.0, lowgrav = 0.5, heavygrav = 2, tinygrav = 0.15 }
    for name, k in pairs(GRAV) do add("World", name, "Gravity like " .. name .. " (x" .. k .. " of normal)", function() State.Grav = DefaultGravity * k workspace.Gravity = State.Grav end) end
    add("World", "earthgrav", "Back to normal gravity", function() State.Grav = nil workspace.Gravity = DefaultGravity end)
    -- party world effects
    loopCmd("World", "disco", "Disco lights", "Cycle the world's light through every colour", function()
        local c = Color3.fromHSV((tick() * 0.25) % 1, 0.6, 1)
        Lighting.Ambient, Lighting.OutdoorAmbient = c, c
    end, function() if lsnap then Lighting.Ambient, Lighting.OutdoorAmbient = lsnap.Ambient, lsnap.OutdoorAmbient end end)
    do
        local nextFlash = 0
        loopCmd("World", "lightning", "Lightning", "Occasional lightning flashes in the sky", function()
            if tick() > nextFlash then
                nextFlash = tick() + 4 + math.random() * 7
                snapLight()
                local b = Lighting.Brightness
                task.spawn(function()
                    for _, v in ipairs({ 4, b, 3, b }) do pcall(function() Lighting.Brightness = v end) task.wait(0.07) end
                end)
            end
        end)
    end
    add("World", "resetlighting", "Put the lighting, fog and effects back how the game had them", function()
        if lsnap then for p, v in pairs(lsnap) do pcall(function() Lighting[p] = v end) end end
        clearFx()
        State.Grav = nil
        workspace.Gravity = DefaultGravity
        toast("Lighting reset", "Back to the game's own lighting")
    end)

    ---------------------------------------------------------------- CHARACTER: colours, materials, transparency (only you see these)
    for _, c in ipairs(COLORS) do
        add("Character", "color" .. c[1], "Paint your avatar " .. c[1] .. " (only you see it)", function() eachPart(function(p) saveLook(p) p.Color = col(c) end) end)
    end
    local MATS = { neon = Enum.Material.Neon, glass = Enum.Material.Glass, ice = Enum.Material.Ice, metal = Enum.Material.Metal, foil = Enum.Material.Foil, wood = Enum.Material.Wood, brick = Enum.Material.Brick,
        concrete = Enum.Material.Concrete, marble = Enum.Material.Marble, granite = Enum.Material.Granite, sand = Enum.Material.Sand, fabric = Enum.Material.Fabric, slate = Enum.Material.Slate,
        cobblestone = Enum.Material.Cobblestone, diamondplate = Enum.Material.DiamondPlate, plastic = Enum.Material.SmoothPlastic, forcefield = Enum.Material.ForceField, grass = Enum.Material.Grass, rust = Enum.Material.CorrodedMetal }
    for name, m in pairs(MATS) do
        add("Character", "mat" .. name, "Make your avatar look like " .. name .. " (only you see it)", function() eachPart(function(p) saveLook(p) p.Material = m end) end)
    end
    addv("Character", "transparent", "0-1", "Make your avatar see-through (only you see it)", function(a) local v = math.clamp(N(a, 0.5), 0, 1) eachPart(function(p) if p.Name ~= "HumanoidRootPart" then saveLook(p) p.Transparency = v end end) end)
    add("Character", "ghost", "Look like a ghost to yourself", function() eachPart(function(p) if p.Name ~= "HumanoidRootPart" then saveLook(p) p.Transparency = 0.6 end end) end)
    add("Character", "seethrough", "Make yourself almost invisible to yourself", function() eachPart(function(p) if p.Name ~= "HumanoidRootPart" then saveLook(p) p.Transparency = 0.9 end end) end)
    add("Character", "resetlook", "Put your avatar's colours, materials and see-through back", function()
        eachPart(function(p) local o = look[p] if o then p.Color, p.Material, p.Transparency = o[1], o[2], o[3] end end)
        toast("Avatar reset", "Back to how you look")
    end)
    loopCmd("Character", "rainbowbody", "Rainbow body", "Cycle your avatar through every colour (only you see it)", function()
        local c = Color3.fromHSV((tick() * 0.4) % 1, 0.8, 1)
        eachPart(function(p) if p.Name ~= "HumanoidRootPart" then saveLook(p) p.Color = c end end)
    end, function() eachPart(function(p) local o = look[p] if o then p.Color = o[1] end end) end)
    loopCmd("Character", "pulsebody", "Pulsing body", "Make your avatar fade in and out (only you see it)", function()
        local v = (math.sin(tick() * 3) + 1) / 2 * 0.7
        eachPart(function(p) if p.Name ~= "HumanoidRootPart" then saveLook(p) p.Transparency = v end end)
    end, function() eachPart(function(p) local o = look[p] if o then p.Transparency = o[3] end end) end)
    add("Character", "noface", "Hide your face", function() local h = LP.Character and LP.Character:FindFirstChild("Head") local f = h and h:FindFirstChildOfClass("Decal") if f then f.Transparency = 1 end end)
    add("Character", "showface", "Show your face again", function() local h = LP.Character and LP.Character:FindFirstChild("Head") local f = h and h:FindFirstChildOfClass("Decal") if f then f.Transparency = 0 end end)
    add("Character", "hidename", "Hide your own name tag", function() local _, h = need() if h then h.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None end end)
    add("Character", "showname", "Show your own name tag", function() local _, h = need() if h then h.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.Viewer end end)
    addv("Character", "headsize", "0.5-4", "Resize your head (only you see it)", function(a) local h = LP.Character and LP.Character:FindFirstChild("Head") if h then saveLook(h) h.Size = Vector3.new(1, 1, 1) * math.clamp(N(a, 1), 0.5, 4) end end)
    add("Character", "autojumpon", "Turn on auto-jump (hop over small steps)", function() local _, h = need() if h then h.AutoJumpEnabled = true end end)
    add("Character", "autojumpoff", "Turn off auto-jump", function() local _, h = need() if h then h.AutoJumpEnabled = false end end)
    add("Character", "autorotateoff", "Stop your character turning to face where you walk", function() local _, h = need() if h then h.AutoRotate = false end end)
    add("Character", "autorotateon", "Make your character turn to face where you walk again", function() local _, h = need() if h then h.AutoRotate = true end end)
    addv("Character", "jumpheight", "studs", "Set jump height in studs", function(a) local _, h = need() if h then State.JP = nil h.UseJumpPower = false h.JumpHeight = N(a, 7.2) end end)
    addv("Character", "maxslope", "degrees", "Set the steepest hill you can walk up", function(a) local _, h = need() if h then h.MaxSlopeAngle = math.clamp(N(a, 89), 0, 89) end end)
    add("Character", "nojumping", "Stop yourself jumping", function() local _, h = need() if h then State.JP = nil h.UseJumpPower = true h.JumpPower = 0 end end)
    add("Character", "stand2", "Get up and jump out of anything you're sitting on", function() local _, h = need() if h then h.Sit = false h:ChangeState(Enum.HumanoidStateType.Jumping) end end)
    add("Character", "restorestates", "Re-enable every humanoid state (fixes odd movement)", function() local _, h = need() if h then for _, s in ipairs(Enum.HumanoidStateType:GetEnumItems()) do pcall(function() h:SetStateEnabled(s, true) end) end end end)
    for _, s in ipairs({ "Climbing", "Swimming", "Ragdoll", "FallingDown", "Flying" }) do
        add("Character", "no" .. s:lower(), "Turn off the " .. s .. " state for your character", function() local _, h = need() if h then pcall(function() h:SetStateEnabled(Enum.HumanoidStateType[s], false) end) end end)
    end
    add("Character", "swimstate", "Swim through the air", function() local _, h = need() if h then h:ChangeState(Enum.HumanoidStateType.Swimming) end end)
    -- emotes
    local function chatSend(msg) for _, c in ipairs(Commands) do if c.name == "say" then c.run(msg) return end end end
    local function emote(name)
        local _, h = need()
        if not h then return end
        local ok, played = pcall(function() return h:PlayEmote(name) end)
        if not (ok and played) then chatSend("/e " .. name) end
    end
    for _, e in ipairs({ "wave", "point", "dance", "dance2", "dance3", "laugh", "cheer", "shrug", "stadium", "tilt", "salute" }) do
        add("Emotes", e, "Do the " .. e .. " emote", function() emote(e) end)
    end
    addv("Emotes", "e", "emote name", "Play any emote by name (same as /e name)", function(a) emote(a) end)

    ---------------------------------------------------------------- CAMERA
    for _, f in ipairs({ 40, 50, 60, 70, 80, 90, 100, 110, 120 }) do
        add("Camera", "fov" .. f, "Set field of view to " .. f, function() State.FOV = f workspace.CurrentCamera.FieldOfView = f end)
    end
    add("Camera", "resetfov", "Put the field of view back to normal", function() State.FOV = nil workspace.CurrentCamera.FieldOfView = 70 end)
    add("Camera", "firstperson", "Lock to first person view", function() LP.CameraMode = Enum.CameraMode.LockFirstPerson end)
    add("Camera", "thirdperson", "Back to normal third person view", function() LP.CameraMode = Enum.CameraMode.Classic LP.CameraMaxZoomDistance = math.max(LP.CameraMaxZoomDistance, 128) end)
    addv("Camera", "minzoom", "studs", "Set the closest you can zoom in", function(a) LP.CameraMinZoomDistance = math.clamp(N(a, 0.5), 0, 400) end)
    add("Camera", "zoomfar", "Let the camera zoom out really far", function() LP.CameraMaxZoomDistance = 2000 end)
    add("Camera", "zoomnear", "Keep the camera close behind you", function() LP.CameraMaxZoomDistance = 12 LP.CameraMinZoomDistance = 6 end)
    add("Camera", "zoomreset", "Reset how far the camera can zoom", function() LP.CameraMaxZoomDistance = 128 LP.CameraMinZoomDistance = 0.5 end)
    addv("Camera", "camoffset", "x y z", "Shift your camera by an offset", function(a) local _, h = need() local n = nums(a) if h then h.CameraOffset = Vector3.new(n[1] or 0, n[2] or 0, n[3] or 0) end end)
    for name, v in pairs({ camleft = Vector3.new(-3, 0, 0), camright = Vector3.new(3, 0, 0), camup = Vector3.new(0, 3, 0), camdown = Vector3.new(0, -2, 0), camback = Vector3.new(0, 0, 4), camforward = Vector3.new(0, 0, -2) }) do
        add("Camera", name, "Nudge your camera " .. name:sub(4), function() local _, h = need() if h then h.CameraOffset = v end end)
    end
    add("Camera", "camreset", "Put your camera offset back to normal", function() local _, h = need() if h then h.CameraOffset = Vector3.new() end end)
    add("Camera", "showmouse", "Show the mouse cursor", function() UIS.MouseIconEnabled = true end)
    add("Camera", "hidemouse", "Hide the mouse cursor", function() UIS.MouseIconEnabled = false end)
    add("Camera", "freemouse", "Unlock the mouse (stops shift lock / mouse lock)", function() UIS.MouseBehavior = Enum.MouseBehavior.Default end)
    -- camera effects (applied on top of the normal camera every frame)
    local camMods = {}
    local function camBind()
        pcall(function() RunService:UnbindFromRenderStep("HH_CamMods") end)
        if next(camMods) then
            RunService:BindToRenderStep("HH_CamMods", Enum.RenderPriority.Camera.Value + 1, function()
                local cam = workspace.CurrentCamera
                if not cam or cam.CameraType == Enum.CameraType.Scriptable then return end
                local off, t = CFrame.new(), tick()
                for _, f in pairs(camMods) do local ok, o = pcall(f, t) if ok and o then off = off * o end end
                cam.CFrame = cam.CFrame * off
            end)
        end
    end
    local function camMod(name, label, desc, f)
        add("Camera", name, desc, function()
            local on = not camMods[name]
            camMods[name] = on and f or nil
            camBind()
            if on then Active.add("cam_" .. name, label, function() camMods[name] = nil camBind() Active.remove("cam_" .. name) end) else Active.remove("cam_" .. name) end
        end)
    end
    camMod("dizzy", "Dizzy camera", "Make the camera sway like you're dizzy", function(t) return CFrame.Angles(math.sin(t * 1.3) * 0.04, math.sin(t * 0.9) * 0.05, math.sin(t * 1.7) * 0.08) end)
    camMod("drunkcam", "Drunk camera", "Wobble the camera like a drunk view", function(t) return CFrame.Angles(math.sin(t * 0.8) * 0.06, math.cos(t * 0.6) * 0.1, math.sin(t * 1.1) * 0.12) end)
    camMod("bobcam", "Bobbing camera", "Bob the camera up and down gently", function(t) return CFrame.new(0, math.sin(t * 5) * 0.12, 0) end)
    camMod("shakecam", "Shaky camera", "Make the camera shake a little", function() return CFrame.new((math.random() - 0.5) * 0.12, (math.random() - 0.5) * 0.12, 0) end)
    camMod("rollcam", "Rolling camera", "Slowly roll the camera all the way around", function(t) return CFrame.Angles(0, 0, (t * 0.4) % (math.pi * 2)) end)
    camMod("dutch", "Tilted camera", "Tilt the camera sideways (dutch angle)", function() return CFrame.Angles(0, 0, math.rad(15)) end)
    camMod("dutchleft", "Tilted camera", "Tilt the camera the other way", function() return CFrame.Angles(0, 0, math.rad(-15)) end)
    camMod("upsidedown", "Upside-down camera", "Flip the whole view upside down", function() return CFrame.Angles(0, 0, math.pi) end)
    camMod("breathe", "Breathing camera", "Gently breathe the camera in and out", function(t) return CFrame.new(0, 0, math.sin(t * 1.6) * 0.35) end)
    camMod("spincam", "Spinning camera", "Spin the view around you", function(t) return CFrame.Angles(0, (t * 0.7) % (math.pi * 2), 0) end)
    do -- fixed overhead / angled cameras that follow you
        local function followCam(name, label, desc, offset)
            loopCmd("Camera", name, label, desc, function()
                local cam, r = workspace.CurrentCamera, getRoot()
                if not (cam and r) then return end
                cam.CameraType = Enum.CameraType.Scriptable
                cam.CFrame = cam.CFrame:Lerp(CFrame.lookAt(r.Position + offset, r.Position), 0.25)
            end, function() workspace.CurrentCamera.CameraType = Enum.CameraType.Custom end)
        end
        followCam("topdown", "Top-down camera", "Look straight down on yourself from above", Vector3.new(0, 55, 0.01))
        followCam("isometric", "Isometric camera", "A fixed angled view like a strategy game", Vector3.new(38, 38, 38))
        followCam("sidescroll", "Side-scroller camera", "A side-on view like a 2D platformer", Vector3.new(0, 4, 45))
        followCam("farcam", "Far camera", "A wide view from far behind you", Vector3.new(0, 30, 70))
        followCam("lowcam", "Low camera", "A low angle looking up at you", Vector3.new(0, 1, 14))
        followCam("birdseye", "Bird's-eye camera", "A high angled view over your shoulder", Vector3.new(14, 70, 14))
        loopCmd("Camera", "orbitcam", "Orbiting camera", "Circle the camera around yourself", function()
            local cam, r = workspace.CurrentCamera, getRoot()
            if not (cam and r) then return end
            cam.CameraType = Enum.CameraType.Scriptable
            local a = tick() * 0.6
            cam.CFrame = CFrame.lookAt(r.Position + Vector3.new(math.cos(a) * 16, 6, math.sin(a) * 16), r.Position)
        end, function() workspace.CurrentCamera.CameraType = Enum.CameraType.Custom end)
    end
    loopCmd("Camera", "heartbeatfov", "Heartbeat FOV", "Pulse the field of view like a heartbeat", function()
        local b = State.FOV or 70
        workspace.CurrentCamera.FieldOfView = b + math.max(0, math.sin(tick() * 7)) * 4
    end, function() workspace.CurrentCamera.FieldOfView = State.FOV or 70 end)

    ---------------------------------------------------------------- TELEPORT
    local function tpCF(cf) local r = need() if r then State.LastPos = r.CFrame r.CFrame = cf r.AssemblyLinearVelocity = Vector3.new() end end
    local function rootOf(p) return p and p.Character and p.Character:FindFirstChild("HumanoidRootPart") end
    for name, off in pairs({ tpfront = CFrame.new(0, 0, -4), tpbehind = CFrame.new(0, 0, 4), tpabove = CFrame.new(0, 8, 0), tpbelow = CFrame.new(0, -8, 0), tpleftof = CFrame.new(-4, 0, 0), tprightof = CFrame.new(4, 0, 0) }) do
        addp("Teleport", name, "Teleport " .. name:sub(3) .. " a player", function(p) local t = rootOf(p) if t then tpCF(t.CFrame * off) else toast("Can't teleport", p.DisplayName .. " has no character") end end)
    end
    addv("Teleport", "tpuserid", "user id", "Teleport to a player in the server by their user id", function(a) local id = N(a, 0) for _, p in ipairs(Players:GetPlayers()) do if p.UserId == id and rootOf(p) then tpCF(rootOf(p).CFrame * CFrame.new(0, 0, 3)) return end end toast("Not here", "No player with that id in this server") end)
    addv("Teleport", "tpoffset", "x y z", "Move by an offset from where you are", function(a) local r = need() local n = nums(a) if r then tpCF(r.CFrame * CFrame.new(n[1] or 0, n[2] or 0, n[3] or 0)) end end)
    addo("Teleport", "tpleft", "studs", "Teleport to your left", function(a) local r = need() if r then tpCF(r.CFrame * CFrame.new(-N(a, 10), 0, 0)) end end)
    addo("Teleport", "tpright", "studs", "Teleport to your right", function(a) local r = need() if r then tpCF(r.CFrame * CFrame.new(N(a, 10), 0, 0)) end end)
    addo("Teleport", "tpbackward", "studs", "Teleport behind you", function(a) local r = need() if r then tpCF(r.CFrame * CFrame.new(0, 0, N(a, 10))) end end)
    add("Teleport", "tpmouse", "Teleport to where your mouse points", function()
        local cam = workspace.CurrentCamera
        local m = UIS:GetMouseLocation()
        local ray = cam:ViewportPointToRay(m.X, m.Y)
        local rp2 = RaycastParams.new() rp2.FilterType = Enum.RaycastFilterType.Exclude rp2.FilterDescendantsInstances = { LP.Character }
        local res = workspace:Raycast(ray.Origin, ray.Direction * 2000, rp2)
        if res then tpCF(CFrame.new(res.Position + Vector3.new(0, 3.5, 0))) else toast("Nothing there", "Point at the ground or a wall") end
    end)
    add("Teleport", "tpfloor", "Drop straight down to the ground below you", function()
        local r = need()
        if not r then return end
        local rp2 = RaycastParams.new() rp2.FilterType = Enum.RaycastFilterType.Exclude rp2.FilterDescendantsInstances = { LP.Character }
        local res = workspace:Raycast(r.Position, Vector3.new(0, -2000, 0), rp2)
        if res then tpCF(CFrame.new(res.Position + Vector3.new(0, 3.5, 0)) * (r.CFrame - r.CFrame.Position)) else toast("No ground below you") end
    end)
    add("Teleport", "tpceiling", "Pop up to the ceiling above you", function()
        local r = need()
        if not r then return end
        local rp2 = RaycastParams.new() rp2.FilterType = Enum.RaycastFilterType.Exclude rp2.FilterDescendantsInstances = { LP.Character }
        local res = workspace:Raycast(r.Position, Vector3.new(0, 2000, 0), rp2)
        if res then tpCF(CFrame.new(res.Position - Vector3.new(0, 4, 0)) * (r.CFrame - r.CFrame.Position)) else toast("Nothing above you") end
    end)
    add("Teleport", "tpcam", "Teleport to where your camera is", function() tpCF(CFrame.new(workspace.CurrentCamera.CFrame.Position)) end)
    add("Teleport", "tporigin", "Teleport to the middle of the map (0, 10, 0)", function() tpCF(CFrame.new(0, 10, 0)) end)
    add("Teleport", "tpsky", "Teleport high up in the sky", function() local r = need() if r then tpCF(r.CFrame + Vector3.new(0, 400, 0)) end end)
    addv("Teleport", "tppart", "part name", "Teleport to the first part with that name", function(a) local q = a:lower() for _, d in ipairs(workspace:GetDescendants()) do if d:IsA("BasePart") and d.Name:lower() == q then tpCF(d.CFrame + Vector3.new(0, 5, 0)) return end end toast("Not found", a) end)
    addv("Teleport", "tpmodel", "model name", "Teleport to the first model with that name", function(a) local q = a:lower() for _, d in ipairs(workspace:GetDescendants()) do if d:IsA("Model") and d.Name:lower() == q then tpCF(d:GetPivot() + Vector3.new(0, 6, 0)) return end end toast("Not found", a) end)
    add("Teleport", "tpseat", "Teleport to the nearest seat", function()
        local r = need()
        if not r then return end
        local best, bd
        for _, d in ipairs(workspace:GetDescendants()) do if d:IsA("Seat") or d:IsA("VehicleSeat") then local m = (d.Position - r.Position).Magnitude if not bd or m < bd then best, bd = d, m end end end
        if best then tpCF(best.CFrame + Vector3.new(0, 3, 0)) else toast("No seats here") end
    end)
    add("Teleport", "tpcheckpoint", "Teleport to the nearest spawn pad or checkpoint", function()
        local r = need()
        if not r then return end
        local best, bd
        for _, d in ipairs(workspace:GetDescendants()) do if d:IsA("SpawnLocation") then local m = (d.Position - r.Position).Magnitude if not bd or m < bd then best, bd = d, m end end end
        if best then tpCF(best.CFrame + Vector3.new(0, 4, 0)) else toast("No spawn pads here") end
    end)
    add("Teleport", "tpfarspawn", "Teleport to the spawn pad furthest from you", function()
        local r = need()
        if not r then return end
        local best, bd
        for _, d in ipairs(workspace:GetDescendants()) do if d:IsA("SpawnLocation") then local m = (d.Position - r.Position).Magnitude if not bd or m > bd then best, bd = d, m end end end
        if best then tpCF(best.CFrame + Vector3.new(0, 4, 0)) else toast("No spawn pads here") end
    end)

    ---------------------------------------------------------------- MOVEMENT
    local SPEEDS = { crawl = 2, snail = 4, slowwalk = 8, jog = 24, run = 32, fast = 50, faster = 80, sonic = 120, flash = 200, warp = 350 }
    for name, v in pairs(SPEEDS) do add("Movement", name, "Set your walk speed to " .. v, function() State.WS = v local h = getHum() if h then h.WalkSpeed = v end end) end
    add("Movement", "normalspeed", "Walk speed back to normal (16)", function() State.WS = nil local h = getHum() if h then h.WalkSpeed = 16 end end)
    local JUMPS = { lowjump = 30, highjump = 90, megajump = 150, ultrajump = 250, hyperjump = 400 }
    for name, v in pairs(JUMPS) do add("Movement", name, "Set your jump power to " .. v, function() State.JP = v local h = getHum() if h then h.UseJumpPower = true h.JumpPower = v end end) end
    add("Movement", "normaljump", "Jump power back to normal (50)", function() State.JP = nil local h = getHum() if h then h.UseJumpPower = true h.JumpPower = 50 end end)
    local function impulse(name, desc, f)
        add("Movement", name, desc, function() local r = need() if r then r.AssemblyLinearVelocity = f(r.CFrame) end end)
    end
    impulse("leapforward", "Leap forward through the air", function(cf) return cf.LookVector * 70 + Vector3.new(0, 55, 0) end)
    impulse("hopback", "Hop backwards", function(cf) return -cf.LookVector * 45 + Vector3.new(0, 35, 0) end)
    impulse("hopleft", "Hop to the left", function(cf) return -cf.RightVector * 45 + Vector3.new(0, 35, 0) end)
    impulse("hopright", "Hop to the right", function(cf) return cf.RightVector * 45 + Vector3.new(0, 35, 0) end)
    impulse("slide", "Slide forward along the ground", function(cf) return cf.LookVector * 90 end)
    impulse("longjump", "A long flat jump forward", function(cf) return cf.LookVector * 100 + Vector3.new(0, 30, 0) end)
    impulse("smallhop", "Do a small hop", function() return Vector3.new(0, 35, 0) end)
    impulse("dive", "Dive forward and down", function(cf) return cf.LookVector * 60 - Vector3.new(0, 30, 0) end)
    add("Movement", "stopmoving", "Stop all your momentum instantly", function() local r = need() if r then r.AssemblyLinearVelocity = Vector3.new() r.AssemblyAngularVelocity = Vector3.new() end end)
    loopCmd("Movement", "autowalk", "Auto-walk", "Keep walking forward by yourself", function() local h = getHum() if h then h:Move(Vector3.new(0, 0, -1), true) end end)
    loopCmd("Movement", "autojumper", "Auto-jump", "Keep jumping nonstop", function() local h = getHum() if h and h.FloorMaterial ~= Enum.Material.Air then h.Jump = true end end)
    loopCmd("Movement", "nofall", "No fall damage", "Slow you down before you hit the ground hard", function()
        local r = getRoot()
        if r and r.AssemblyLinearVelocity.Y < -90 then local v = r.AssemblyLinearVelocity r.AssemblyLinearVelocity = Vector3.new(v.X, -40, v.Z) end
    end)
    loopCmd("Movement", "slowfall", "Slow fall", "Fall gently like you have a parachute", function()
        local r = getRoot()
        if r and r.AssemblyLinearVelocity.Y < -18 then local v = r.AssemblyLinearVelocity r.AssemblyLinearVelocity = Vector3.new(v.X, -18, v.Z) end
    end)
    loopCmd("Movement", "antifling", "Anti-fling", "Stop yourself being spun or launched wildly by others", function()
        local r = getRoot()
        if not r then return end
        if r.AssemblyAngularVelocity.Magnitude > 30 then r.AssemblyAngularVelocity = Vector3.new() end
        if r.AssemblyLinearVelocity.Magnitude > 300 then r.AssemblyLinearVelocity = Vector3.new() end
    end)
    do
        local wp
        loopCmd("Movement", "waterwalk", "Water walk", "Walk on top of water", function()
            local r = getRoot()
            if not r then return end
            wp = wp or new("Part", { Name = "HH_WaterWalk", Anchored = true, CanQuery = false, Transparency = 1, Size = Vector3.new(12, 1, 12), Parent = workspace })
            local rp2 = RaycastParams.new() rp2.FilterType = Enum.RaycastFilterType.Exclude rp2.FilterDescendantsInstances = { LP.Character, wp } rp2.IgnoreWater = false
            local res = workspace:Raycast(r.Position, Vector3.new(0, -14, 0), rp2)
            if res and res.Material == Enum.Material.Water then wp.Position = Vector3.new(r.Position.X, res.Position.Y - 0.5, r.Position.Z) else wp.Position = Vector3.new(0, -5000, 0) end
        end, function() if wp then wp:Destroy() wp = nil end end)
    end
    do
        local orig = setmetatable({}, { __mode = "k" })
        loopCmd("Movement", "playernoclip", "Walk through players", "Players no longer block you (only for you)", function()
            for _, p in ipairs(Players:GetPlayers()) do
                if p ~= LP and p.Character then
                    for _, d in ipairs(p.Character:GetChildren()) do if d:IsA("BasePart") and d.CanCollide then orig[d] = true d.CanCollide = false end end
                end
            end
        end, function() for d in pairs(orig) do pcall(function() d.CanCollide = true end) end end)
    end
    loopCmd("Movement", "noseat", "No seats", "Stop yourself getting stuck sitting on things", function() local h = getHum() if h and h.Sit then h.Sit = false end end)

    ---------------------------------------------------------------- UTILITY: on-screen UI, sound, graphics
    local CG = Enum.CoreGuiType
    for _, p in ipairs({ { "chat", CG.Chat }, { "list", CG.PlayerList }, { "backpack", CG.Backpack }, { "health", CG.Health }, { "emotemenu", CG.EmotesMenu } }) do
        add("Utility", "hide" .. p[1], "Hide the Roblox " .. p[1] .. " window", function() pcall(function() StarterGui:SetCoreGuiEnabled(p[2], false) end) end)
        add("Utility", "show" .. p[1], "Show the Roblox " .. p[1] .. " window again", function() pcall(function() StarterGui:SetCoreGuiEnabled(p[2], true) end) end)
    end
    add("Utility", "hidecore", "Hide all of Roblox's own interface", function() pcall(function() StarterGui:SetCoreGuiEnabled(CG.All, false) end) end)
    add("Utility", "showcore", "Show all of Roblox's own interface again", function() pcall(function() StarterGui:SetCoreGuiEnabled(CG.All, true) end) end)
    do
        local hiddenGuis = {}
        add("Utility", "hidegamegui", "Hide the game's own menus and HUD", function()
            for _, g in ipairs(LP.PlayerGui:GetChildren()) do if g:IsA("ScreenGui") and g.Enabled and g ~= Gui then hiddenGuis[#hiddenGuis + 1] = g g.Enabled = false end end
        end)
        add("Utility", "showgamegui", "Bring the game's menus and HUD back", function() for _, g in ipairs(hiddenGuis) do pcall(function() g.Enabled = true end) end hiddenGuis = {} end)
    end
    do
        local muted = setmetatable({}, { __mode = "k" })
        add("Utility", "muteworld", "Silence every sound in the game (not the hub)", function()
            for _, s in ipairs(game:GetDescendants()) do if s:IsA("Sound") and not s:IsDescendantOf(Gui) then muted[s] = muted[s] or s.Volume s.Volume = 0 end end
        end)
        add("Utility", "unmuteworld", "Bring the game's sounds back", function() for s, v in pairs(muted) do pcall(function() s.Volume = v end) end muted = setmetatable({}, { __mode = "k" }) end)
    end
    add("Utility", "stopsounds", "Stop every sound playing right now", function() for _, s in ipairs(game:GetDescendants()) do if s:IsA("Sound") and not s:IsDescendantOf(Gui) then pcall(function() s:Stop() end) end end end)
    addv("Utility", "mastervolume", "0-10", "Set Roblox's master volume", function(a) pcall(function() UserSettings():GetService("UserGameSettings").MasterVolume = math.clamp(N(a, 5), 0, 10) / 10 end) end)
    addv("Utility", "quality", "1-21", "Set graphics quality level", function(a) pcall(function() settings().Rendering.QualityLevel = Enum.QualityLevel:FromValue(math.clamp(math.floor(N(a, 10)), 1, 21)) end) end)
    add("Utility", "lowquality", "Lowest graphics quality (best FPS)", function() pcall(function() settings().Rendering.QualityLevel = Enum.QualityLevel.Level01 end) end)
    add("Utility", "highquality", "High graphics quality", function() pcall(function() settings().Rendering.QualityLevel = Enum.QualityLevel.Level17 end) end)
    add("Utility", "maxquality", "Maximum graphics quality", function() pcall(function() settings().Rendering.QualityLevel = Enum.QualityLevel.Level21 end) end)
    add("Utility", "removedecals", "Hide every decal and texture in the world (only you)", function() for _, d in ipairs(workspace:GetDescendants()) do if d:IsA("Decal") or d:IsA("Texture") then d.Transparency = 1 end end end)
    add("Utility", "lowdetail", "Draw meshes at their simplest to boost FPS", function() for _, d in ipairs(workspace:GetDescendants()) do if d:IsA("MeshPart") then pcall(function() d.RenderFidelity = Enum.RenderFidelity.Performance end) end end end)
    add("Utility", "removeeffects", "Turn off the game's blur, bloom and other screen effects", function() for _, d in ipairs(Lighting:GetChildren()) do if d:IsA("PostEffect") or d:IsA("Atmosphere") then d.Enabled = false end end end)
    add("Utility", "removesky", "Remove the skybox", function() for _, d in ipairs(Lighting:GetChildren()) do if d:IsA("Sky") then d:Destroy() end end end)
    do
        local matOrig = setmetatable({}, { __mode = "k" })
        add("Utility", "flatmaterials", "Make every surface plain (big FPS boost, only you)", function()
            for _, d in ipairs(workspace:GetDescendants()) do if d:IsA("BasePart") and not d:IsDescendantOf(LP.Character or workspace) then matOrig[d] = matOrig[d] or d.Material d.Material = Enum.Material.SmoothPlastic end end
        end)
        add("Utility", "restorematerials", "Put the world's surfaces back", function() for d, m in pairs(matOrig) do pcall(function() d.Material = m end) end end)
    end
    add("Utility", "droptools", "Drop everything you're holding on the ground", function() local _, h = need() if h then h:UnequipTools() for _, t in ipairs(LP.Backpack:GetChildren()) do if t:IsA("Tool") then t.Parent = workspace end end end end)
    add("Utility", "holdnothing", "Put away whatever you're holding", function() local _, h = need() if h then h:UnequipTools() end end)

    -- copy / info
    local function info(t, m) toast(t, m, 6) end
    add("Utility", "myid", "Show your user id", function() info("Your user id", tostring(LP.UserId)) end)
    add("Utility", "myname", "Show your username", function() info("Your username", LP.Name) end)
    add("Utility", "mydisplay", "Show your display name", function() info("Your display name", LP.DisplayName) end)
    add("Utility", "myposition", "Show where you are", function() local r = need() if r then info("You are at", ("%.1f, %.1f, %.1f"):format(r.Position.X, r.Position.Y, r.Position.Z)) end end)
    add("Utility", "myspeed", "Show how fast you're moving", function() local r = need() if r then info("Speed", ("%.1f studs/second"):format(r.AssemblyLinearVelocity.Magnitude)) end end)
    add("Utility", "myhealth", "Show your health", function() local _, h = need() if h then info("Health", ("%d / %d"):format(h.Health, h.MaxHealth)) end end)
    add("Utility", "myteam", "Show your team", function() info("Team", LP.Team and LP.Team.Name or "No team") end)
    add("Utility", "myheight", "Show how high above sea level you are", function() local r = need() if r then info("Height", ("%.1f studs"):format(r.Position.Y)) end end)
    add("Utility", "myfacing", "Show which direction you're facing", function()
        local r = need()
        if not r then return end
        local look2 = r.CFrame.LookVector
        local deg = (math.deg(math.atan2(-look2.X, -look2.Z)) + 360) % 360
        local names = { "North", "North-East", "East", "South-East", "South", "South-West", "West", "North-West" }
        info("Facing", names[math.floor((deg + 22.5) / 45) % 8 + 1] .. (" (%d degrees)"):format(deg))
    end)
    add("Utility", "placeid", "Show this game's place id", function() info("Place id", tostring(game.PlaceId)) end)
    add("Utility", "gameid", "Show this game's universe id", function() info("Game (universe) id", tostring(game.GameId)) end)
    add("Utility", "jobid", "Show this server's job id", function() info("Server job id", game.JobId ~= "" and game.JobId or "(studio / private)") end)
    add("Utility", "servertime", "Show how long this server has been running", function() local t = workspace.DistributedGameTime info("Server age", ("%dh %dm %ds"):format(t // 3600, t % 3600 // 60, t % 60)) end)
    add("Utility", "maxplayers", "Show how many players this server holds", function() info("Max players", tostring(Players.MaxPlayers)) end)
    add("Utility", "copyuserid", "Copy your user id", function() copy(tostring(LP.UserId)) toast("Copied", "Your user id") end)
    add("Utility", "copydisplay", "Copy your display name", function() copy(LP.DisplayName) toast("Copied", LP.DisplayName) end)
    add("Utility", "copycframe", "Copy your exact position and rotation", function() local r = need() if r then copy("CFrame.new(" .. table.concat({ r.CFrame:GetComponents() }, ", ") .. ")") toast("Copied", "Your CFrame") end end)
    add("Utility", "copyplace", "Copy this game's place id", function() copy(tostring(game.PlaceId)) toast("Copied", "Place id") end)
    add("Utility", "copygameid", "Copy this game's universe id", function() copy(tostring(game.GameId)) toast("Copied", "Universe id") end)
    add("Utility", "copyjob", "Copy this server's job id", function() copy(game.JobId) toast("Copied", "Job id") end)
    add("Utility", "copyserverlink", "Copy a link that joins this exact server", function() copy(("roblox://experiences/start?placeId=%d&gameInstanceId=%s"):format(game.PlaceId, game.JobId)) toast("Copied", "Server join link") end)
    add("Utility", "copygamelink", "Copy this game's web link", function() copy("https://www.roblox.com/games/" .. game.PlaceId) toast("Copied", "Game link") end)
    add("Utility", "copyprofile", "Copy your profile link", function() copy("https://www.roblox.com/users/" .. LP.UserId .. "/profile") toast("Copied", "Profile link") end)
    addp("Utility", "copyplayerid", "Copy a player's user id", function(p) copy(tostring(p.UserId)) toast("Copied", p.DisplayName .. "'s id") end)
    addp("Utility", "copyusername", "Copy a player's username", function(p) copy(p.Name) toast("Copied", p.Name) end)
    addp("Utility", "copyplayerpos", "Copy where a player is standing", function(p) local t = rootOf(p) if t then copy(("%.1f, %.1f, %.1f"):format(t.Position.X, t.Position.Y, t.Position.Z)) toast("Copied", p.DisplayName .. "'s position") end end)
    addp("Utility", "playerprofile", "Copy a player's profile link", function(p) copy("https://www.roblox.com/users/" .. p.UserId .. "/profile") toast("Copied", p.DisplayName .. "'s profile link") end)
    addp("Utility", "playerage", "Show how old a player's account is", function(p) info(p.DisplayName, ("%d days old (about %.1f years)"):format(p.AccountAge, p.AccountAge / 365)) end)
    addp("Utility", "playerteam", "Show which team a player is on", function(p) info(p.DisplayName, p.Team and p.Team.Name or "No team") end)
    addp("Utility", "playerdist", "Show how far away a player is", function(p) local r, t = getRoot(), rootOf(p) if r and t then info(p.DisplayName, ("%.0f studs away"):format((r.Position - t.Position).Magnitude)) end end)
    addp("Utility", "playerhealth", "Show a player's health", function(p) local h = p.Character and p.Character:FindFirstChildOfClass("Humanoid") if h then info(p.DisplayName, ("%d / %d health"):format(h.Health, h.MaxHealth)) end end)
    addp("Utility", "playerspeed", "Show how fast a player is moving", function(p) local t = rootOf(p) if t then info(p.DisplayName, ("%.1f studs/second"):format(t.AssemblyLinearVelocity.Magnitude)) end end)
    addp("Utility", "playertools", "Show what a player is carrying", function(p)
        local names = {}
        for _, c in ipairs(p.Character and p.Character:GetChildren() or {}) do if c:IsA("Tool") then names[#names + 1] = c.Name end end
        for _, c in ipairs(p.Backpack and p.Backpack:GetChildren() or {}) do if c:IsA("Tool") then names[#names + 1] = c.Name end end
        info(p.DisplayName, #names > 0 and table.concat(names, ", ") or "Not carrying anything")
    end)
    addp("Utility", "isfriend", "Check if a player is your Roblox friend", function(p) local ok, r = pcall(function() return LP:IsFriendsWith(p.UserId) end) info(p.DisplayName, ok and (r and "Yes, you're friends" or "Not friends") or "Couldn't check") end)

    ---------------------------------------------------------------- SERVER
    local function names(list) local t = {} for _, p in ipairs(list) do t[#t + 1] = p.DisplayName end return #t > 0 and table.concat(t, ", ") or "Nobody" end
    add("Server", "listplayers", "List everyone in the server", function() info(#Players:GetPlayers() .. " players", names(Players:GetPlayers())) end)
    add("Server", "oldestplayer", "Find the player with the oldest account", function() local b for _, p in ipairs(Players:GetPlayers()) do if not b or p.AccountAge > b.AccountAge then b = p end end info("Oldest account", b.DisplayName .. " · " .. b.AccountAge .. " days") end)
    add("Server", "newestplayer", "Find the player with the newest account", function() local b for _, p in ipairs(Players:GetPlayers()) do if not b or p.AccountAge < b.AccountAge then b = p end end info("Newest account", b.DisplayName .. " · " .. b.AccountAge .. " days") end)
    add("Server", "premiumlist", "List players who have Roblox Premium", function() local t = {} for _, p in ipairs(Players:GetPlayers()) do if p.MembershipType == Enum.MembershipType.Premium then t[#t + 1] = p end end info("Premium players", names(t)) end)
    add("Server", "friendsonline", "List your friends who are in this server", function() local t = {} for _, p in ipairs(Players:GetPlayers()) do if p ~= LP then local ok, f = pcall(function() return LP:IsFriendsWith(p.UserId) end) if ok and f then t[#t + 1] = p end end end info("Friends here", names(t)) end)
    add("Server", "teamlist", "Show every team and how many players are on it", function()
        local out = {}
        for _, t in ipairs(game:GetService("Teams"):GetTeams()) do out[#out + 1] = t.Name .. " (" .. #t:GetPlayers() .. ")" end
        info("Teams", #out > 0 and table.concat(out, " · ") or "This game has no teams")
    end)
    add("Server", "neutralplayers", "List players who aren't on a team", function() local t = {} for _, p in ipairs(Players:GetPlayers()) do if not p.Team then t[#t + 1] = p end end info("No team", names(t)) end)
    addo("Server", "nearby", "studs", "List players within some distance of you", function(a)
        local r, d = need(), N(a, 60)
        if not r then return end
        local t = {}
        for _, p in ipairs(Players:GetPlayers()) do local x = rootOf(p) if p ~= LP and x and (x.Position - r.Position).Magnitude <= d then t[#t + 1] = p end end
        info("Within " .. d .. " studs", names(t))
    end)
    add("Server", "highestplayer", "Find who is highest up", function() local b, by for _, p in ipairs(Players:GetPlayers()) do local x = rootOf(p) if x and (not by or x.Position.Y > by) then b, by = p, x.Position.Y end end if b then info("Highest", b.DisplayName .. (" · %.0f studs up"):format(by)) end end)
    add("Server", "lowestplayer", "Find who is lowest down", function() local b, by for _, p in ipairs(Players:GetPlayers()) do local x = rootOf(p) if x and (not by or x.Position.Y < by) then b, by = p, x.Position.Y end end if b then info("Lowest", b.DisplayName .. (" · %.0f studs up"):format(by)) end end)
    add("Server", "fastestplayer", "Find who is moving fastest right now", function() local b, bs for _, p in ipairs(Players:GetPlayers()) do local x = rootOf(p) if x and (not bs or x.AssemblyLinearVelocity.Magnitude > bs) then b, bs = p, x.AssemblyLinearVelocity.Magnitude end end if b then info("Fastest", b.DisplayName .. (" · %.0f studs/s"):format(bs)) end end)
    add("Server", "randomplayer", "Pick a random player in the server", function() local l = Players:GetPlayers() info("Random player", l[math.random(#l)].DisplayName) end)
    do
        local idx = 0
        local function others() local t = {} for _, p in ipairs(Players:GetPlayers()) do if p ~= LP then t[#t + 1] = p end end return t end
        add("Server", "spectatenext", "Spectate the next player", function() local t = others() if #t == 0 then toast("Nobody else is here") return end idx = idx % #t + 1 runNamed("spectate", t[idx].Name) end)
        add("Server", "spectateprev", "Spectate the previous player", function() local t = others() if #t == 0 then toast("Nobody else is here") return end idx = (idx - 2) % #t + 1 runNamed("spectate", t[idx].Name) end)
        add("Server", "spectaterandom", "Spectate a random player", function() local t = others() if #t == 0 then toast("Nobody else is here") return end runNamed("spectate", t[math.random(#t)].Name) end)
    end

    ---------------------------------------------------------------- VISUAL: highlights, glow, particles on yourself
    local hl = {}
    local function highlight(p, color)
        if not p.Character then return end
        local h = hl[p]
        if not h or not h.Parent then h = new("Highlight", { Name = "HH_Hl", DepthMode = Enum.HighlightDepthMode.AlwaysOnTop, FillTransparency = 0.6, OutlineTransparency = 0, Parent = WorldFolder }) hl[p] = h end
        h.Adornee = p.Character
        h.FillColor, h.OutlineColor = color, color
    end
    local function unhl(p) local h = hl[p] if h then hl[p] = nil pcall(function() h:Destroy() end) end end
    addp("Visual", "highlight", "Outline a player so you can spot them anywhere (only you see it)", function(p) highlight(p, Theme.Accent) end)
    addp("Visual", "unhighlight", "Remove a player's outline", function(p) unhl(p) end)
    add("Visual", "highlightall", "Outline every player (only you see it)", function() for _, p in ipairs(Players:GetPlayers()) do if p ~= LP then highlight(p, Theme.Accent) end end end)
    add("Visual", "unhighlightall", "Remove every outline", function() for p in pairs(hl) do unhl(p) end end)
    add("Visual", "highlightteam", "Outline players by team colour", function() for _, p in ipairs(Players:GetPlayers()) do if p ~= LP then highlight(p, p.TeamColor and p.TeamColor.Color or Theme.Accent) end end end)
    for _, c in ipairs(COLORS) do
        add("Visual", "glow" .. c[1], "Give yourself a " .. c[1] .. " outline glow (only you see it)", function()
            local ch = LP.Character
            if not ch then return end
            unhl(LP)
            hl[LP] = new("Highlight", { Name = "HH_SelfGlow", Adornee = ch, FillColor = col(c), OutlineColor = col(c), FillTransparency = 0.7, DepthMode = Enum.HighlightDepthMode.Occluded, Parent = WorldFolder })
        end)
    end
    add("Visual", "unglow", "Remove your glow", function() unhl(LP) end)
    task.spawn(function() -- keep outlines on the right body after respawns
        while Gui.Parent do
            for p, h in pairs(hl) do
                if not p.Parent then unhl(p) elseif p.Character and h.Adornee ~= p.Character then pcall(function() h.Adornee = p.Character end) end
            end
            task.wait(1)
        end
    end)
    local function fxOn(kind, c)
        local r = need()
        if not r then return end
        for _, d in ipairs(r:GetChildren()) do if d.Name == "HH_Body" then d:Destroy() end end
        local i = Instance.new(kind)
        i.Name = "HH_Body"
        if kind == "Fire" then i.Color, i.SecondaryColor, i.Size, i.Heat = col(c), col(c):Lerp(Color3.new(1, 1, 1), 0.4), 6, 8
        elseif kind == "Sparkles" then i.SparkleColor = col(c)
        else i.Color, i.Opacity, i.Size, i.RiseVelocity = col(c), 0.4, 6, 4 end
        i.Parent = r
    end
    for _, c in ipairs(COLORS) do
        add("Visual", "flame" .. c[1], "Set yourself on " .. c[1] .. " fire (harmless, only you see it)", function() fxOn("Fire", c) end)
        add("Visual", "glitter" .. c[1], "Sparkle with " .. c[1] .. " glitter (only you see it)", function() fxOn("Sparkles", c) end)
        add("Visual", "puff" .. c[1], "Trail " .. c[1] .. " smoke puffs (only you see it)", function() fxOn("Smoke", c) end)
    end
    add("Visual", "stopfx", "Remove fire, sparkles or smoke from yourself", function() local r = getRoot() if r then for _, d in ipairs(r:GetChildren()) do if d.Name == "HH_Body" then d:Destroy() end end end end)
    add("Visual", "boom", "A small harmless explosion where you stand (only you see it)", function()
        local r = need()
        if r then local e = Instance.new("Explosion") e.BlastPressure, e.BlastRadius, e.DestroyJointRadiusPercent, e.Position, e.Parent = 0, 8, 0, r.Position - Vector3.new(0, 2, 0), workspace end
    end)
    add("Visual", "bigboom", "A big harmless explosion effect (only you see it)", function()
        local r = need()
        if r then local e = Instance.new("Explosion") e.BlastPressure, e.BlastRadius, e.DestroyJointRadiusPercent, e.Position, e.Parent = 0, 25, 0, r.Position + r.CFrame.LookVector * 14, workspace end
    end)
    local function neckSpin(name, label, desc, f)
        local n0, c0
        loopCmd("Fun", name, label, desc, function()
            if not n0 or not n0.Parent then n0 = LP.Character and LP.Character:FindFirstChild("Neck", true) c0 = n0 and n0.C0 end
            if n0 then n0.C0 = c0 * f(tick()) end
        end, function() if n0 and n0.Parent and c0 then n0.C0 = c0 end n0 = nil end)
    end
    neckSpin("headspin", "Head spin", "Spin your head around (others can see it)", function(t) return CFrame.Angles(0, (t * 6) % (math.pi * 2), 0) end)
    neckSpin("headnod", "Head nod", "Nod your head yes", function(t) return CFrame.Angles(math.sin(t * 6) * 0.35, 0, 0) end)
    neckSpin("headshake", "Head shake", "Shake your head no", function(t) return CFrame.Angles(0, math.sin(t * 7) * 0.5, 0) end)
    neckSpin("headtilt", "Head tilt", "Tilt your head side to side, curious", function(t) return CFrame.Angles(0, 0, math.sin(t * 2.5) * 0.4) end)

    ---------------------------------------------------------------- CHAT: quick phrases (sent through your normal chat)
    local PHRASES = { gg = "gg", gl = "good luck!", hi = "hi!", hello = "hello everyone!", bye = "bye!", lol = "lol", brb = "brb", thanks = "thank you!", sorry = "sorry!", nice = "nice!", wow = "wow", oof = "oof",
        nt = "nice try!", wp = "well played!", gj = "good job!", ty = "ty", np = "no problem", idk = "idk", omg = "omg", haha = "hahaha", yes = "yes!", no = "no", please = "please?", congrats = "congratulations!", lets_go = "let's go!", gn = "good night!", gm = "good morning!" }
    for name, text in pairs(PHRASES) do add("Chat", "s" .. name:gsub("_", ""), "Say \"" .. text .. "\" in chat", function() chatSend(text) end) end
    addv("Chat", "shout", "message", "Say something in CAPITALS", function(a) chatSend(a:upper()) end)
    addv("Chat", "whisper", "message", "Say something in lowercase", function(a) chatSend(a:lower()) end)
    addv("Chat", "sayrev", "message", "Say a message backwards", function(a) chatSend(a:reverse()) end)
    addv("Chat", "sayspaced", "message", "S a y   l i k e   t h i s", function(a) chatSend((a:gsub(".", "%0 "):gsub("%s+$", ""))) end)
    addv("Chat", "saymock", "message", "sAy LiKe ThIs", function(a) local o, up = {}, false for ch in a:gmatch(".") do if ch:match("%a") then up = not up o[#o + 1] = up and ch:upper() or ch:lower() else o[#o + 1] = ch end end chatSend(table.concat(o)) end)
    addv("Chat", "sayrepeat", "message", "Say a message 3 times in one line", function(a) chatSend(a .. " " .. a .. " " .. a) end)

    ---------------------------------------------------------------- UTILITY: text + maths (answers pop up as a notification and are copied)
    local function ans(t, v) v = tostring(v) copy(v) toast(t, v .. "  (copied)", 6) end
    addv("Utility", "echo", "text", "Show a message on screen", function(a) toast("Echo", a, 6) end)
    addv("Utility", "upper", "text", "Turn text into CAPITALS", function(a) ans("Upper", a:upper()) end)
    addv("Utility", "lower", "text", "Turn text into lowercase", function(a) ans("Lower", a:lower()) end)
    addv("Utility", "reverse", "text", "Reverse some text", function(a) ans("Reversed", a:reverse()) end)
    addv("Utility", "len", "text", "Count the characters in some text", function(a) ans("Length", #a) end)
    addv("Utility", "words", "text", "Count the words in some text", function(a) local n = 0 for _ in a:gmatch("%S+") do n = n + 1 end ans("Words", n) end)
    addv("Utility", "title", "text", "Capitalise Each Word", function(a) ans("Title case", (a:lower():gsub("(%a)([%w']*)", function(f, r) return f:upper() .. r end))) end)
    addv("Utility", "pick", "a, b, c", "Pick one option from a comma list", function(a) local o = {} for x in a:gmatch("[^,]+") do o[#o + 1] = x:match("^%s*(.-)%s*$") end if #o == 0 then return end ans("I pick", o[math.random(#o)]) end)
    addv("Utility", "rand", "min max", "Random number between two numbers", function(a) local n = nums(a) local lo, hi = n[1] or 1, n[2] or 100 if lo > hi then lo, hi = hi, lo end ans("Random", math.random(math.floor(lo), math.floor(hi))) end)
    addo("Utility", "password", "length", "Make a strong random password and copy it", function(a)
        local chars, out = "abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789!@#$%", {}
        for i = 1, math.clamp(math.floor(N(a, 16)), 6, 64) do local k = math.random(#chars) out[i] = chars:sub(k, k) end
        ans("Password", table.concat(out))
    end)
    add("Utility", "uuid", "Make a random unique id and copy it", function() ans("Unique id", HttpService:GenerateGUID(false)) end)
    addv("Utility", "hex", "r g b", "Turn red green blue (0-255) into a hex colour", function(a) local n = nums(a) ans("Hex", ("#%02X%02X%02X"):format(math.clamp(n[1] or 0, 0, 255), math.clamp(n[2] or 0, 0, 255), math.clamp(n[3] or 0, 0, 255))) end)
    addv("Utility", "rgb", "hex", "Turn a hex colour into red green blue", function(a) local h = a:gsub("#", "") local r, g, b = tonumber(h:sub(1, 2), 16), tonumber(h:sub(3, 4), 16), tonumber(h:sub(5, 6), 16) if r and g and b then ans("RGB", r .. ", " .. g .. ", " .. b) else toast("Not a hex colour", "Try ff8800") end end)
    addv("Utility", "sqrt", "number", "Square root", function(a) ans("Square root", math.sqrt(N(a, 0))) end)
    addv("Utility", "square", "number", "Square a number", function(a) local n = N(a, 0) ans("Squared", n * n) end)
    addv("Utility", "cube", "number", "Cube a number", function(a) local n = N(a, 0) ans("Cubed", n * n * n) end)
    addv("Utility", "pow", "base exponent", "Raise one number to the power of another", function(a) local n = nums(a) ans("Power", (n[1] or 0) ^ (n[2] or 2)) end)
    addv("Utility", "pct", "part total", "What percent is part of total", function(a) local n = nums(a) if (n[2] or 0) == 0 then toast("Total can't be 0") return end ans("Percent", ("%.2f%%"):format((n[1] or 0) / n[2] * 100)) end)
    addv("Utility", "sum", "numbers", "Add up numbers", function(a) local s = 0 for _, v in ipairs(nums(a)) do s = s + v end ans("Sum", s) end)
    addv("Utility", "avg", "numbers", "Average of numbers", function(a) local n = nums(a) local s = 0 for _, v in ipairs(n) do s = s + v end if #n > 0 then ans("Average", s / #n) end end)
    addv("Utility", "maxof", "numbers", "Biggest of some numbers", function(a) local n = nums(a) if #n > 0 then ans("Biggest", math.max(table.unpack(n))) end end)
    addv("Utility", "minof", "numbers", "Smallest of some numbers", function(a) local n = nums(a) if #n > 0 then ans("Smallest", math.min(table.unpack(n))) end end)
    addv("Utility", "factorial", "number", "Factorial (up to 20)", function(a) local n = math.clamp(math.floor(N(a, 5)), 0, 20) local f = 1 for i = 2, n do f = f * i end ans(n .. "!", string.format("%.0f", f)) end)
    addv("Utility", "isprime", "number", "Check if a number is prime", function(a)
        local n = math.floor(N(a, 2))
        local p = n >= 2
        for i = 2, math.floor(math.sqrt(math.max(n, 0))) do if n % i == 0 then p = false break end end
        toast(n .. (p and " is prime" or " is not prime"))
    end)
    addv("Utility", "fib", "n", "The nth Fibonacci number (up to 70)", function(a) local n = math.clamp(math.floor(N(a, 10)), 1, 70) local x, y = 0, 1 for _ = 2, n do x, y = y, x + y end ans("Fibonacci " .. n, string.format("%.0f", n == 1 and 0 or y)) end)
    addv("Utility", "gcd", "a b", "Greatest common divisor", function(a) local n = nums(a) local x, y = math.abs(n[1] or 0), math.abs(n[2] or 0) while y ~= 0 do x, y = y, x % y end ans("GCD", x) end)
    addv("Utility", "tobinary", "number", "Number to binary", function(a) local n = math.floor(N(a, 0)) local o = "" if n == 0 then o = "0" end while n > 0 do o = (n % 2) .. o n = n // 2 end ans("Binary", o) end)
    addv("Utility", "frombinary", "binary", "Binary to number", function(a) ans("Number", tonumber((a:gsub("%s", "")), 2) or "not binary") end)
    addv("Utility", "tohex", "number", "Number to hexadecimal", function(a) ans("Hex", ("%X"):format(math.floor(N(a, 0)))) end)
    addv("Utility", "fromhex", "hex", "Hexadecimal to number", function(a) ans("Number", tonumber((a:gsub("^0[xX]", "")), 16) or "not hex") end)
    addv("Utility", "c2f", "celsius", "Celsius to Fahrenheit", function(a) ans("Fahrenheit", ("%.1f"):format(N(a, 0) * 9 / 5 + 32)) end)
    addv("Utility", "f2c", "fahrenheit", "Fahrenheit to Celsius", function(a) ans("Celsius", ("%.1f"):format((N(a, 32) - 32) * 5 / 9)) end)
    addv("Utility", "km2mi", "km", "Kilometres to miles", function(a) ans("Miles", ("%.2f"):format(N(a, 0) * 0.621371)) end)
    addv("Utility", "mi2km", "miles", "Miles to kilometres", function(a) ans("Kilometres", ("%.2f"):format(N(a, 0) * 1.609344)) end)
    addv("Utility", "kg2lb", "kg", "Kilograms to pounds", function(a) ans("Pounds", ("%.2f"):format(N(a, 0) * 2.204623)) end)
    addv("Utility", "lb2kg", "pounds", "Pounds to kilograms", function(a) ans("Kilograms", ("%.2f"):format(N(a, 0) / 2.204623)) end)
    addv("Utility", "studs2m", "studs", "Roblox studs to metres (1 stud = 0.28 m)", function(a) ans("Metres", ("%.2f"):format(N(a, 0) * 0.28)) end)
    addv("Utility", "m2studs", "metres", "Metres to Roblox studs", function(a) ans("Studs", ("%.2f"):format(N(a, 0) / 0.28)) end)
    addv("Utility", "secs", "seconds", "Turn seconds into hours, minutes and seconds", function(a) local s = math.floor(N(a, 0)) ans("Time", ("%dh %dm %ds"):format(s // 3600, s % 3600 // 60, s % 60)) end)
    add("Utility", "date", "Show today's date", function() ans("Date", os.date("%A, %B %d, %Y")) end)
    add("Utility", "utc", "Show the current time in UTC", function() ans("UTC", os.date("!%H:%M:%S on %Y-%m-%d")) end)
    add("Utility", "epoch", "Show the current unix time", function() ans("Unix time", os.time()) end)
    addv("Utility", "dayof", "YYYY-MM-DD", "Which weekday a date falls on", function(a) local y, m, d = a:match("(%d+)%D+(%d+)%D+(%d+)") if y then ans("Weekday", os.date("%A", os.time({ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 12 }))) else toast("Use YYYY-MM-DD") end end)

    ---------------------------------------------------------------- FUN: jokes, facts, quotes, games
    local JOKES = { "Why don't skeletons fight each other? They don't have the guts.", "What do you call a fake noodle? An impasta.", "Why did the scarecrow win an award? He was outstanding in his field.",
        "I told my computer I needed a break. Now it won't stop sending me vacation ads.", "Why can't you trust stairs? They're always up to something.", "What do you call cheese that isn't yours? Nacho cheese.",
        "Why did the bike fall over? It was two tired.", "What's orange and sounds like a parrot? A carrot.", "I only know 25 letters of the alphabet. I don't know y.", "Why did the cookie go to the doctor? It felt crumby.",
        "How does a penguin build its house? Igloos it together.", "What do you call a bear with no teeth? A gummy bear." }
    local FACTS = { "Honey never spoils. Archaeologists found edible honey in ancient tombs.", "Octopuses have three hearts.", "A day on Venus is longer than its year.", "Bananas are berries, but strawberries aren't.",
        "Sharks existed before trees.", "Wombat poop is cube-shaped.", "There are more stars in the universe than grains of sand on Earth.", "A group of flamingos is called a flamboyance.", "Lightning is hotter than the surface of the sun.",
        "Your nose can remember 50,000 different scents.", "The Eiffel Tower grows about 15 cm taller in summer.", "Sea otters hold hands when they sleep so they don't drift apart." }
    local QUOTES = { "The best way out is always through. - Robert Frost", "Well done is better than well said. - Benjamin Franklin", "It always seems impossible until it's done. - Nelson Mandela",
        "Do what you can, with what you have, where you are. - Theodore Roosevelt", "Whether you think you can or you think you can't, you're right. - Henry Ford", "Fall seven times, stand up eight. - Japanese proverb",
        "Action is the foundational key to all success. - Pablo Picasso", "Stay hungry, stay foolish. - Steve Jobs", "Everything you can imagine is real. - Pablo Picasso", "Start where you are. Use what you have. Do what you can. - Arthur Ashe" }
    local FORTUNES = { "A surprise is waiting for you around the corner.", "Today you will meet someone who makes you smile.", "Great things come to those who keep playing.", "Your next game will be your best one.",
        "A small risk will bring a big reward.", "Someone is thinking about you right now.", "Patience will open a door you didn't see.", "You are about to find something you lost." }
    add("Fun", "joke", "Tell a joke", function() info("Joke", JOKES[math.random(#JOKES)]) end)
    add("Fun", "fact", "Tell a random fun fact", function() info("Did you know?", FACTS[math.random(#FACTS)]) end)
    add("Fun", "quote", "Show an inspiring quote", function() info("Quote", QUOTES[math.random(#QUOTES)]) end)
    add("Fun", "fortune", "Get your fortune", function() info("Your fortune", FORTUNES[math.random(#FORTUNES)]) end)
    add("Fun", "yesno", "Ask the universe a yes or no question", function() info("The universe says", math.random() < 0.5 and "Yes" or "No") end)
    addv("Fun", "rps", "rock / paper / scissors", "Play rock paper scissors", function(a)
        local m = a:lower():sub(1, 1)
        local map = { r = "rock", p = "paper", s = "scissors" }
        if not map[m] then toast("Pick one", "rock, paper or scissors") return end
        local cpu = ({ "rock", "paper", "scissors" })[math.random(3)]
        local me = map[m]
        local res = me == cpu and "It's a tie" or (((me == "rock" and cpu == "scissors") or (me == "paper" and cpu == "rock") or (me == "scissors" and cpu == "paper")) and "You win!" or "You lose!")
        info("You: " .. me .. " · Me: " .. cpu, res)
    end)
    addv("Fun", "rate", "anything", "Rate anything out of 10", function(a) info("Rating for " .. a, math.random(0, 10) .. " / 10") end)
    addv("Fun", "ship", "name and name", "How well do two names match", function(a)
        local x, y = a:match("^(.-)%s+and%s+(.+)$")
        if not x then x, y = a:match("^(%S+)%s+(.+)$") end
        if not x then toast("Use: !ship name and name") return end
        local s = 0
        for ch in (x:lower() .. y:lower()):gmatch(".") do s = (s * 31 + ch:byte()) % 101 end
        info(x .. " + " .. y, s .. "% match")
    end)
    addv("Fun", "magic", "your question", "Shake the magic ball", function(a) local r = { "Definitely", "Ask again later", "Very doubtful", "Absolutely yes", "Don't count on it", "Signs point to yes", "Without a doubt", "My sources say no" } info(a, r[math.random(#r)]) end)
    addv("Fun", "spinwheel", "a, b, c", "Spin a wheel of options", function(a) local o = {} for x in a:gmatch("[^,]+") do o[#o + 1] = x:match("^%s*(.-)%s*$") end if #o > 0 then info("The wheel lands on", o[math.random(#o)]) end end)
    add("Fun", "dice2", "Roll two dice", function() local x, y = math.random(6), math.random(6) info("Two dice", x .. " + " .. y .. " = " .. (x + y)) end)
    add("Fun", "d20", "Roll a 20-sided die", function() info("d20", tostring(math.random(20))) end)
    add("Fun", "lottery", "Draw six lucky numbers", function() local t, used = {}, {} while #t < 6 do local n = math.random(49) if not used[n] then used[n] = true t[#t + 1] = n end end table.sort(t) info("Lucky numbers", table.concat(t, " · ")) end)
    add("Fun", "luck", "Check how lucky you are today", function() info("Luck today", math.random(1, 100) .. "%") end)
    add("Fun", "mood", "Get a random mood", function() local m = { "Happy", "Sleepy", "Excited", "Chill", "Hyper", "Curious", "Brave", "Silly" } info("Your mood", m[math.random(#m)]) end)
    add("Fun", "superpower", "Get a random superpower", function() local m = { "Flying", "Invisibility", "Super speed", "Talking to animals", "Time freeze", "Teleporting", "Mind reading", "Super strength" } info("Your superpower", m[math.random(#m)]) end)
    add("Fun", "nickname", "Get a random silly nickname", function() local a = { "Captain", "Sir", "Professor", "Lord", "Mega", "Turbo", "Sneaky", "Cosmic" } local b = { "Noodle", "Waffle", "Pickle", "Muffin", "Potato", "Banana", "Taco", "Penguin" } info("Your nickname", a[math.random(#a)] .. " " .. b[math.random(#b)]) end)
    add("Fun", "pickcolor", "Pick a random colour", function() local c = COLORS[math.random(#COLORS)] info("Colour", c[1]) end)
    loopCmd("Fun", "pulsefov", "Zoom pulse", "Gently zoom the view in and out", function()
        workspace.CurrentCamera.FieldOfView = (State.FOV or 70) + math.sin(tick() * 2) * 6
    end, function() workspace.CurrentCamera.FieldOfView = State.FOV or 70 end)

    ---------------------------------------------------------------- housekeeping
    add("Utility", "resetall", "Undo every command-pack effect (lighting, avatar look, camera, glow, loops)", function()
        for n in pairs(loops) do setLoop(n, n, false) end
        for n in pairs(camMods) do camMods[n] = nil Active.remove("cam_" .. n) end
        camBind()
        runNamed("resetlighting") runNamed("resetlook") runNamed("unglow") runNamed("stopfx") runNamed("zoomreset") runNamed("camreset") runNamed("resetfov")
        toast("Everything reset", "All pack effects are off")
    end)
    onCleanup(function()
        for n in pairs(loops) do setLoop(n, n, false) end
        for n in pairs(camMods) do camMods[n] = nil end
        camBind()
        for p in pairs(hl) do unhl(p) end
        pcall(function() clearFx() end)
    end)
    State.PackAdded = added

    ---------------------------------------------------------------- categories for the Commands tab (everything that isn't already tagged)
    local GROUPS = {
        Movement = "fly unfly noclip clip speed jumppower sprint infjump doublejump glide jetpack tpwalk untpwalk dash float hipheight gravity normal bounce airwalk antivoid freeze unfreeze spin unspin sit stand lay jumpnow movement hover zoomies superjump moongravity moonwalk levitate rocket",
        Teleport = "to tp tppos tpup tpdown tpforward back savepos loadpos spawn tprandom walkto follow orbit headsit piggyback unattach stare unstare tpanyone tpclosest tpfar clicktp ctrltp nearest setwp wp waypoint lookat spectate unspectate",
        Visual = "esp xray fullbright shaders hide unhide hideall unhideall hidenames shownames nametag trail untrail effects theme fov aesthetic cinematic cartoony realistic vibe noshaders shadows noshadows nofog",
        World = "day night sunset time brightness rain snowstorm earthquake newyear",
        Character = "char unchar headless nohats refresh reset invisible",
        Troll = "phase unphase headphase unheadphase snake unsnake copymoves stopcopy stoptroll troll ragdoll bobblehead vibrate fakelag waddle",
        Camera = "freecam maxzoom resetcam nocamclip",
        Server = "rejoin serverhop smallserver fullserver hubusers friends friend friendall pinghub leave joinplace",
        Utility = "cmds settings open quickbar copyid copyjobid copyname copyplaceid copypos coords note notes clearnotes info gameinfo profile fps ping uptime sync status stopwatch timer clock calc roll coinflip 8ball age distance count tools equipall unequip say music stopmusic uisounds streak hidehub unload afk unafk antiafk boostfps fpscap noparticles aimbot unaim",
        Fun = "confetti fireworks combo puffs bounce previewdrop card emotes",
    }
    local bucket = {}
    for cat, list in pairs(GROUPS) do for n in list:gmatch("%S+") do bucket[n] = cat end end
    for _, c in ipairs(Commands) do if not c.cat then c.cat = bucket[c.name] or "General" end end
end) if not packOk then warn("[Headless Hub] command pack stopped early: " .. tostring(packErr)) for _, c in ipairs(Commands) do c.cat = c.cat or "General" end end end)()

local function findCommand(c)
    if c == "" then return nil end
    for _, cmd in ipairs(Commands) do
        if cmd.name == c then return cmd end
        for _, a in ipairs(cmd.alias or {}) do if a == c then return cmd end end
    end
    local hit
    for _, cmd in ipairs(Commands) do
        if cmd.name:sub(1, #c) == c then
            if hit then return nil end
            hit = cmd
        end
    end
    return hit
end
local function parse(text)
    local s = text:gsub("^%s+", "")
    s = s:gsub("^[!/;]", "")
    local cmd, rest = s:match("^(%S*)%s*(.-)%s*$")
    return (cmd or ""):lower(), rest or ""
end
local function startCommand(cmd, argText)
    -- every command runs protected: if something breaks you get a message instead of a silent fail
    Stat.cmds = (Stat.cmds or 0) + 1
    local ok, err = pcall(function()
        if cmd.arg == "player" and typeof(argText) ~= "Instance" then
            local p, e = findPlayer(argText)
            if p then cmd.run(p) else notify("Player not found", e) end
        else
            cmd.run(argText or "")
        end
    end)
    if not ok then notify("!" .. cmd.name .. " hit an error", (tostring(err):gsub("^.-:%d+: ", "")), 6) end
end
local lastChat, lastChatT = "", 0
local function runChat(msg)
    if type(msg) ~= "string" then return end
    msg = msg:gsub("^%s+", ""):gsub("%s+$", "")
    if msg:sub(1, 1) ~= "!" then return end
    if msg == lastChat and tick() - lastChatT < 2 then return end
    lastChat, lastChatT = msg, tick()
    local c, rest = parse(msg)
    local cmd = findCommand(c)
    if not cmd then notify("Unknown command", "!" .. c) return end
    if cmd.arg and not cmd.optional and rest == "" then notify("Usage", "!" .. cmd.name .. " <" .. (cmd.usage or cmd.arg) .. ">") return end
    startCommand(cmd, rest)
end
-- chat commands: listen every way Roblox offers, so "!command" works in any game
bind(LP.Chatted, runChat)
pcall(function()
    local TCS = game:GetService("TextChatService")
    bind(TCS.SendingMessage, function(m) runChat(m.Text) end)
    bind(TCS.MessageReceived, function(m)
        if m.TextSource and m.TextSource.UserId == LP.UserId then runChat(m.Text) end
    end)
end)
task.spawn(function() -- also read the chat box itself (catches games where the events above don't fire)
    local hooked = setmetatable({}, { __mode = "k" })
    local function hook(tb)
        if hooked[tb] then return end
        hooked[tb] = true
        local last = ""
        bind(tb:GetPropertyChangedSignal("Text"), function() if tb.Text ~= "" then last = tb.Text end end)
        bind(tb.FocusLost, function(enter)
            if enter then runChat(last) end
            last = ""
        end)
    end
    while Gui.Parent do
        pcall(function()
            local roots = {}
            local cg = game:GetService("CoreGui")
            roots[#roots + 1] = cg:FindFirstChild("ExperienceChat")
            roots[#roots + 1] = LP:FindFirstChild("PlayerGui") and LP.PlayerGui:FindFirstChild("Chat")
            for _, r in ipairs(roots) do
                if r then for _, d in ipairs(r:GetDescendants()) do if d:IsA("TextBox") then hook(d) end end end
            end
        end)
        task.wait(3)
    end
end)

;(function()
    local page = makePage("Commands")
    local tb = inputBox(page, "Type a command... e.g. !shaders")
    SB.cmdBox = tb
    local hintRow = new("Frame", { Size = UDim2.new(1, 0, 0, 16), BackgroundTransparency = 1, LayoutOrder = nextO(), Parent = page })
    local hint = label(hintRow, "Tap a command or press Enter · also works in chat", 11, Theme.Sub, Enum.Font.Gotham, { Position = UDim2.fromOffset(4, 0), Size = UDim2.new(1, -8, 1, 0) })
    local views = new("Frame", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, LayoutOrder = nextO(), Parent = page })
    local listView = new("Frame", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, Parent = views },
        { new("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }) })
    local pickView = new("Frame", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, Visible = false, Parent = views },
        { new("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }) })
    local noMatch = emptyLabel(listView, "No commands match that.")

    local cards = {}
    local LIMIT = 30 -- how many cards are on show; more are built a few per frame as you scroll (see the stream loop), never a 'show more' button
    local function ensure(e)
        if e.card then return e end
        local cmd = e.cmd
        local c = new("TextButton", { Text = "", AutoButtonColor = false, Size = UDim2.new(1, 0, 0, 50), BackgroundColor3 = Theme.Card, LayoutOrder = e.i,
            ClipsDescendants = true, Parent = listView }, { corner(12), stroke(Theme.Stroke, 1, 0.35) })
        hoverable(c)
        local nm = label(c, "!" .. cmd.name, 14, Theme.Accent, Enum.Font.Code, { Position = UDim2.fromOffset(14, 9), Size = UDim2.new(1, -100, 0, 18), RichText = true })
        onAccent(function(a) nm.TextColor3 = a end)
        if cmd.arg then nm.Text = "!" .. cmd.name .. ' <font color="#8a8a96">&lt;' .. (cmd.usage or cmd.arg) .. '&gt;</font>' end
        label(c, cmd.desc, 12, Theme.Sub, Enum.Font.Gotham, { Position = UDim2.fromOffset(14, 28), Size = UDim2.new(1, -100, 0, 14), TextTruncate = Enum.TextTruncate.AtEnd })
        local enter = new("TextLabel", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -38, 0.5, 0), Size = UDim2.fromOffset(46, 20), BackgroundColor3 = Theme.Card2,
            Text = "ENTER", TextColor3 = Theme.Sub, TextSize = 10, Font = Enum.Font.GothamBold, Visible = false, Parent = c }, { corner(6) })
        local arrow = makeIcon("chev", c, 14, Theme.Sub)
        arrow.Position = UDim2.new(1, -20, 0.5, 0)
        c.MouseEnter:Connect(function() tw(arrow, 0.2, { Position = UDim2.new(1, -16, 0.5, 0) }) end)
        c.MouseLeave:Connect(function() tw(arrow, 0.2, { Position = UDim2.new(1, -20, 0.5, 0) }) end)
        e.card, e.enter = c, enter
        c.MouseButton1Click:Connect(function()
            play("click")
            press(c)
            local m = UIS:GetMouseLocation()
            ripple(c, m.X, m.Y)
            if cmd.arg and not cmd.optional then
                tb.Text = "!" .. cmd.name .. " "
                if not UIS.TouchEnabled then tb:CaptureFocus() tb.CursorPosition = #tb.Text + 1 end
            else
                startCommand(cmd, "")
                tb.Text = ""
            end
        end)
        return e
    end
    for i, cmd in ipairs(Commands) do cards[i] = { cmd = cmd, i = i } end
    local filter, catSel, lastKey = nil, "All", nil
    do -- category chips
        local counts = {}
        for _, cmd in ipairs(Commands) do local k = cmd.cat or "General" counts[k] = (counts[k] or 0) + 1 end
        local row = new("ScrollingFrame", { Size = UDim2.new(1, 0, 0, 34), BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 0, CanvasSize = UDim2.new(),
            AutomaticCanvasSize = Enum.AutomaticSize.X, ScrollingDirection = Enum.ScrollingDirection.X, LayoutOrder = nextO(), Parent = page }, {
            new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder, VerticalAlignment = Enum.VerticalAlignment.Center }),
            new("UIPadding", { PaddingRight = UDim.new(0, 8), PaddingTop = UDim.new(0, 2) }) })
        local chips = {}
        local function paintChips()
            for name, ch in pairs(chips) do
                local on = name == catSel
                tw(ch, 0.2, { BackgroundColor3 = on and Theme.Accent or Theme.Card })
                ch.TextColor3 = on and Color3.new(1, 1, 1) or Theme.Sub
            end
        end
        local order = 0
        for _, name in ipairs({ "All", "Movement", "Teleport", "Character", "Camera", "World", "Visual", "Fun", "Troll", "Utility", "Server", "Chat", "Emotes", "General" }) do
            if name == "All" or counts[name] then
                order = order + 1
                local ch = new("TextButton", { Text = name .. (name == "All" and "" or ("  " .. counts[name])), AutoButtonColor = false, Size = UDim2.fromOffset(0, 28), AutomaticSize = Enum.AutomaticSize.X,
                    BackgroundColor3 = Theme.Card, TextColor3 = Theme.Sub, TextSize = 12, Font = Enum.Font.GothamBold, LayoutOrder = order, Parent = row },
                    { corner(14), new("UIPadding", { PaddingLeft = UDim.new(0, 12), PaddingRight = UDim.new(0, 12) }) })
                local sc = new("UIScale", { Parent = ch })
                ch.MouseEnter:Connect(function() play("hover") tw(sc, 0.15, { Scale = 1.06 }, Enum.EasingStyle.Back) end)
                ch.MouseLeave:Connect(function() tw(sc, 0.2, { Scale = 1 }) end)
                ch.MouseButton1Click:Connect(function() play("click") catSel = name LIMIT = 30 paintChips() filter(true) end)
                chips[name] = ch
            end
        end
        paintChips()
        onAccent(function() paintChips() end)
    end

    local pickCmd
    local pickRows = {}
    local pickHeader = new("Frame", { Size = UDim2.new(1, 0, 0, 44), BackgroundTransparency = 1, LayoutOrder = 0, Parent = pickView })
    local back = new("TextButton", { Text = "", AutoButtonColor = false, Position = UDim2.fromOffset(0, 6), Size = UDim2.fromOffset(32, 32), BackgroundColor3 = Theme.Card, Parent = pickHeader }, { corner(10) })
    local backIc = makeIcon("chev", back, 13, Theme.Sub)
    backIc.Position = UDim2.fromScale(0.5, 0.5)
    backIc.Rotation = 180
    local pickTitle = label(pickHeader, "", 15, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(42, 4), Size = UDim2.new(1, -46, 0, 18) })
    label(pickHeader, "Tap a player, or keep typing their name", 11, Theme.Sub, Enum.Font.Gotham, { Position = UDim2.fromOffset(42, 23), Size = UDim2.new(1, -46, 0, 14) })
    local pickEmpty = emptyLabel(pickView, "No players found.")
    back.MouseEnter:Connect(function() play("hover") tw(back, 0.15, { BackgroundColor3 = Theme.Card2 }) end)
    back.MouseLeave:Connect(function() tw(back, 0.2, { BackgroundColor3 = Theme.Card }) end)

    local visibleCards = {}
    filter = function(animate)
        local q = parse(tb.Text)
        local key = q .. "|" .. catSel
        if key ~= lastKey then lastKey = key LIMIT = 30 end
        visibleCards = {}
        for _, e in ipairs(cards) do
            local cmd = e.cmd
            local n = cmd.name
            local show = catSel == "All" or cmd.cat == catSel
            if show and q ~= "" then
                show = n:sub(1, #q) == q or n:find(q, 1, true) ~= nil
                if not show then
                    for _, a in ipairs(cmd.alias or {}) do if a:sub(1, #q) == q then show = true end end
                end
                if not show and #q >= 3 and cmd.desc and cmd.desc:lower():find(q, 1, true) then show = true end -- also match the description
            end
            if show then
                visibleCards[#visibleCards + 1] = e
                if #visibleCards <= LIMIT then
                    ensure(e)
                    if not e.card.Visible then
                        e.card.Visible = true
                        if animate ~= false and #visibleCards <= 14 then
                            e.card.Size = UDim2.new(1, 0, 0, 0)
                            tw(e.card, 0.3, { Size = UDim2.new(1, 0, 0, 50) })
                        else
                            e.card.Size = UDim2.new(1, 0, 0, 50)
                        end
                    end
                elseif e.card then
                    e.card.Visible = false
                end
            elseif e.card then
                e.card.Visible = false
            end
            if e.enter then e.enter.Visible = false end
        end
        if q ~= "" and visibleCards[1] and visibleCards[1].enter then visibleCards[1].enter.Visible = true end
        noMatch.Visible = #visibleCards == 0
    end

    local function buildPick(q)
        for _, r in ipairs(pickRows) do r:Destroy() end
        pickRows = {}
        q = (q or ""):lower()
        local list = {}
        for _, p in ipairs(Players:GetPlayers()) do
            if p ~= LP and (not pickCmd.onlyHidden or Hidden[p]) then
                if q == "" or p.Name:lower():find(q, 1, true) or p.DisplayName:lower():find(q, 1, true) then list[#list + 1] = p end
            end
        end
        for i, p in ipairs(list) do
            local r = playerRow(pickView, p, i, 70, i * 0.03)
            if pickCmd.name == "hide" and Hidden[p] then
                new("TextLabel", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -12, 0.5, 0), Size = UDim2.fromOffset(56, 22), BackgroundColor3 = Theme.Card2,
                    Text = "Hidden", TextColor3 = Theme.Sub, TextSize = 11, Font = Enum.Font.GothamBold, Parent = r }, { corner(7) })
            else
                local cmd = pickCmd
                pill(r, cmd.name == "unhide" and "Show" or (cmd.name == "hide" and "Hide" or "Go"), -10, 56, Theme.Accent, function()
                    startCommand(cmd, p)
                    tb.Text = ""
                end)
            end
            pickRows[#pickRows + 1] = r
        end
        pickEmpty.Visible = #list == 0
        pickEmpty:FindFirstChildOfClass("TextLabel").Text = pickCmd.onlyHidden and "Nobody is hidden right now." or "No players found."
        return list
    end
    local function openPicker(cmd)
        pickCmd = cmd
        pickTitle.Text = cmd.ask or ("Pick a player for !" .. cmd.name)
        listView.Visible = false
        pickView.Visible = true
        pickView.Position = UDim2.fromOffset(24, 0)
        tw(pickView, 0.35, { Position = UDim2.fromOffset(0, 0) })
        play("open")
        local _, rest = parse(tb.Text)
        buildPick(rest)
    end
    local function closePicker()
        pickCmd = nil
        pickView.Visible = false
        listView.Visible = true
        listView.Position = UDim2.fromOffset(-24, 0)
        tw(listView, 0.35, { Position = UDim2.fromOffset(0, 0) })
        for _, r in ipairs(pickRows) do r:Destroy() end
        pickRows = {}
    end
    back.MouseButton1Click:Connect(function() play("click") tb.Text = "" end)

    tb:GetPropertyChangedSignal("Text"):Connect(function()
        local c, rest = parse(tb.Text)
        local hasSpace = tb.Text:find("%s") ~= nil
        if pickCmd then
            local cmd = findCommand(c)
            if cmd ~= pickCmd or not hasSpace then closePicker() filter() else buildPick(rest) end
        else
            local cmd = hasSpace and findCommand(c)
            if cmd and cmd.arg == "player" then openPicker(cmd) else filter() end
        end
    end)

    tb.FocusLost:Connect(function(enter)
        if not enter then return end
        local c, rest = parse(tb.Text)
        if pickCmd then
            local list = buildPick(rest)
            if #list == 1 then startCommand(pickCmd, list[1]) tb.Text = ""
            elseif rest ~= "" then startCommand(pickCmd, rest) tb.Text = "" end
            return
        end
        local cmd = findCommand(c) or (visibleCards[1] and visibleCards[1].cmd)
        if not cmd then if c ~= "" then notify("Unknown command", "!" .. c) end return end
        if cmd.arg and not cmd.optional and rest == "" then
            tb.Text = "!" .. cmd.name .. " "
            task.defer(function() tb:CaptureFocus() tb.CursorPosition = #tb.Text + 1 end)
            return
        end
        startCommand(cmd, rest)
        tb.Text = ""
    end)
    bind(Players.PlayerAdded, function() if pickCmd then buildPick(select(2, parse(tb.Text))) end end)
    bind(Players.PlayerRemoving, function() task.defer(function() if pickCmd then buildPick(select(2, parse(tb.Text))) end end) end)
    bind(RunService.RenderStepped, function() -- endless smooth list: top up a few cards per frame just ahead of where you are scrolling
        if not page.Visible or pickCmd or LIMIT >= #visibleCards then return end
        local need = page.CanvasPosition.Y + page.AbsoluteWindowSize.Y + 1800 > LIMIT * 56 + 150
        if not need and LIMIT >= 120 then return end -- idle prefetch stops at 120 cards; the rest only load when you scroll toward them
        for _ = 1, need and 4 or 1 do
            if LIMIT >= #visibleCards then break end
            LIMIT = LIMIT + 1
            local e = ensure(visibleCards[LIMIT])
            e.card.Size = UDim2.new(1, 0, 0, 50)
            e.card.Visible = true
        end
    end)
    PageHooks.Commands = function() if not pickCmd then filter(false) end end -- no per-card size tweens: each one re-laid-out the whole 750-row list every frame
    filter(false)
    hint.Text = #Commands .. " commands · tap one or press Enter · works in chat too"
end)()

------------------------------------------------------------------ MAIN PAGE
;(function()
    local page = makePage("Main")
    local hero = new("Frame", { Size = UDim2.new(1, 0, 0, 86), BackgroundColor3 = Theme.Accent, LayoutOrder = nextO(), ClipsDescendants = true, Parent = page }, {
        corner(14), new("UIGradient", { Rotation = 20, Color = ColorSequence.new(Color3.new(1, 1, 1), Color3.fromRGB(45, 45, 55)) }) })
    onAccent(function(a) hero.BackgroundColor3 = a end)
    local av = new("ImageLabel", { Position = UDim2.fromOffset(14, 16), Size = UDim2.fromOffset(54, 54), BackgroundColor3 = Theme.Card2, Parent = hero },
        { new("UICorner", { CornerRadius = UDim.new(1, 0) }), new("UIStroke", { Color = Color3.new(1, 1, 1), Thickness = 2, Transparency = 0.3 }) })
    headshot(av, LP.UserId)
    label(hero, "Welcome back,", 12, Color3.fromRGB(235, 235, 240), Enum.Font.GothamMedium, { Position = UDim2.fromOffset(80, 18), Size = UDim2.new(1, -90, 0, 14), TextTransparency = 0.2 })
    label(hero, LP.DisplayName, 19, Color3.new(1, 1, 1), Enum.Font.GothamBold, { Position = UDim2.fromOffset(80, 33), Size = UDim2.new(1, -90, 0, 22), TextTruncate = Enum.TextTruncate.AtEnd })
    local keyLbl = label(hero, "", 11, Color3.fromRGB(235, 235, 240), Enum.Font.GothamMedium, { Position = UDim2.fromOffset(80, 56), Size = UDim2.new(1, -90, 0, 14), TextTransparency = 0.3 })
    task.spawn(function()
        while Gui.Parent do keyLbl.Text = ("⏱ %dm played · %d cmds · %d hub here"):format(math.floor((tick() - (Stat.start or tick())) / 60), Stat.cmds or 0, (State.Sync and State.Sync.count) or 1) task.wait(1) end
    end)
    local shine = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(-0.3, 0, 0.5, 0), Size = UDim2.new(0, 40, 2, 0), Rotation = 20,
        BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, Parent = hero }, {
        new("UIGradient", { Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(0.5, 0.75), NumberSequenceKeypoint.new(1, 1) }) }) })
    task.spawn(function()
        while Gui.Parent do
            shine.Position = UDim2.new(-0.3, 0, 0.5, 0)
            tw(shine, 1.4, { Position = UDim2.new(1.3, 0, 0.5, 0) }, Enum.EasingStyle.Sine)
            task.wait(5)
        end
    end)

    do -- live numbers that count up each time you open Main
        local strip = new("Frame", { Size = UDim2.new(1, 0, 0, 62), BackgroundTransparency = 1, LayoutOrder = nextO(), Parent = page },
            { new("UIGridLayout", { CellSize = UDim2.new(1 / 4, -6, 1, 0), CellPadding = UDim2.fromOffset(8, 0), SortOrder = Enum.SortOrder.LayoutOrder }) })
        local stats = {}
        local function stat(i, title, get)
            local c = new("Frame", { BackgroundColor3 = Theme.Card, LayoutOrder = i, Parent = strip }, { corner(12), stroke(Theme.Stroke, 1, 0.35) })
            local v = label(c, "0", 22, Theme.Text, Enum.Font.GothamBlack, { Position = UDim2.fromOffset(0, 8), Size = UDim2.new(1, 0, 0, 26), TextXAlignment = Enum.TextXAlignment.Center })
            label(c, title, 10, Theme.Sub, Enum.Font.GothamBold, { Position = UDim2.fromOffset(0, 37), Size = UDim2.new(1, 0, 0, 14), TextXAlignment = Enum.TextXAlignment.Center })
            local bar = new("Frame", { AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -5), Size = UDim2.fromOffset(0, 2), BackgroundColor3 = Theme.Accent, BorderSizePixel = 0, Parent = c }, { corner(1) })
            onAccent(function(a) bar.BackgroundColor3 = a end)
            stats[i] = { v = v, get = get, bar = bar }
        end
        stat(1, "IN SERVER", function() return #Players:GetPlayers() end)
        stat(2, "HUB USERS", function() local n = 0 for _ in pairs(State.getOnline and State.getOnline() or {}) do n = n + 1 end return math.max(n, 1) end)
        stat(3, "COMMANDS", function() return #Commands end)
        stat(4, "DAY STREAK", function() return Saved.streak or 1 end)
        local function countUp()
            for i, st in ipairs(stats) do
                local target = st.get()
                local nv = Instance.new("NumberValue")
                st.v.Text = "0"
                st.bar.Size = UDim2.fromOffset(0, 2)
                nv.Changed:Connect(function(x) st.v.Text = tostring(math.floor(x + 0.5)) end)
                task.delay(0.12 + i * 0.09, function()
                    tw(nv, 1, { Value = target }, Enum.EasingStyle.Quint)
                    tw(st.bar, 0.8, { Size = UDim2.fromOffset(28, 2) }, Enum.EasingStyle.Quint)
                    task.delay(1.1, function() nv:Destroy() end)
                end)
            end
        end
        PageHooks.Main = countUp
        countUp()
    end

    section(page, "QUICK TOGGLES")
    local grid = new("Frame", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, LayoutOrder = nextO(), Parent = page },
        { new("UIGridLayout", { CellSize = UDim2.new(1 / 3, -6, 0, 78), CellPadding = UDim2.fromOffset(8, 8), SortOrder = Enum.SortOrder.LayoutOrder }) })
    local QUICK = { { "AntiAFK", "user", "Anti-AFK" }, { "Fullbright", "layers", "Fullbright" }, { "ESP", "eye", "ESP" }, { "Shaders", "sun", "Shaders" }, { "ClickTP", "target", "Click TP" }, { "InfJump", "up2", "Inf Jump" } }
    for i, q in ipairs(QUICK) do
        local id = q[1]
        local t = new("TextButton", { Text = "", AutoButtonColor = false, BackgroundColor3 = Theme.Card, LayoutOrder = i, ClipsDescendants = true, Parent = grid }, { corner(14) })
        local st = stroke(Theme.Stroke, 1, 0.35)
        st.Parent = t
        local glow = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = Theme.Accent, BackgroundTransparency = 1, BorderSizePixel = 0, Parent = t },
            { corner(14), new("UIGradient", { Rotation = 90, Transparency = NumberSequence.new(0.55, 0.95) }) })
        local ic = makeIcon(q[2], t, 22, Theme.Icon)
        ic.Position = UDim2.new(0.5, 0, 0, 30)
        local icS = ic:FindFirstChildOfClass("UIScale")
        local icBase = icS.Scale
        local lb = label(t, q[3], 12, Theme.Sub, Enum.Font.GothamBold, { Position = UDim2.fromOffset(0, 50), Size = UDim2.new(1, 0, 0, 16), TextXAlignment = Enum.TextXAlignment.Center })
        local dot = new("Frame", { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -9, 0, 9), Size = UDim2.fromOffset(7, 7), BackgroundColor3 = Theme.Stroke, Parent = t },
            { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        local last
        local function vis(on)
            if on == last then return end
            last = on
            tw(glow, 0.35, { BackgroundTransparency = on and 0 or 1 })
            paint(ic, on and Color3.new(1, 1, 1) or Theme.Icon, 0.25)
            tw(lb, 0.25, { TextColor3 = on and Theme.Text or Theme.Sub })
            tw(dot, 0.25, { BackgroundColor3 = on and Theme.Good or Theme.Stroke })
            tw(st, 0.25, { Color = on and Theme.Accent or Theme.Stroke, Transparency = on and 0 or 0.35 })
            if on then icS.Scale = icBase * 0.7 tw(icS, 0.5, { Scale = icBase }, Enum.EasingStyle.Elastic) end
        end
        onAccent(function(a) glow.BackgroundColor3 = a if last then st.Color = a end end)
        t.MouseEnter:Connect(function() play("hover") tw(t, 0.18, { BackgroundColor3 = Theme.Card2 }) tw(icS, 0.25, { Scale = icBase * 1.15 }, Enum.EasingStyle.Back) end)
        t.MouseLeave:Connect(function() tw(t, 0.25, { BackgroundColor3 = Theme.Card }) tw(icS, 0.25, { Scale = icBase }) end)
        t.MouseButton1Click:Connect(function()
            local tg = Toggles[id]
            if not tg then return end
            play(tg.Value and "off" or "on")
            press(t)
            local m = UIS:GetMouseLocation()
            ripple(t, m.X, m.Y)
            tg:Set(not tg.Value)
        end)
        task.spawn(function()
            while Gui.Parent do
                local tg = Toggles[id]
                vis(tg and tg.Value or false)
                task.wait(0.15)
            end
        end)
    end
    section(page, "MOVEMENT")
    toggle({ parent = page, id = "Fly", text = "Fly", desc = "Opens the fly menu · speed and controls are in there", cb = setFly })
    toggle({ parent = page, id = "Noclip", text = "Noclip", desc = "Opens Ghost Mode · walk through walls", cb = setNoclip })
    toggle({ parent = page, id = "ClickTP", text = "Click TP", desc = "Gives a tool — click anywhere to teleport", cb = setClickTP })
    toggle({ parent = page, id = "InfJump", text = "Infinite Jump", desc = "Jump again in mid-air", cb = function(v) State.InfJump = v end })
    section(page, "UTILITY")
    toggle({ parent = page, id = "AntiAFK", text = "Anti-AFK", desc = "Stops the 20 minute idle kick", cb = function(v) State.AntiAFK = v end })
    toggle({ parent = page, id = "CtrlTP", text = "Ctrl + Click TP", desc = "Hold Ctrl and click anywhere to teleport", cb = function(v) State.CtrlTP = v end })
    toggle({ parent = page, id = "AntiVoid", text = "Anti-Void", desc = "Saves you if you fall out of the map", cb = function(v) State.AntiVoid = v end })
    button(page, "Quick Bar", "Press ; anywhere to type a command instantly", function() if State.openQuickBar then State.openQuickBar() end end, "terminal")
    button(page, "Open Shaders", "Realistic, cartoony, aesthetic, sunset", openShaders, "sun")
end)()

------------------------------------------------------------------ VISUALS PAGE
;(function()
    local page = makePage("Visuals")
    section(page, "THEME")
    do -- colour themes; the first one is always the current season (players can't change the season, only go back to it)
        local n = #ACCENTS
        local th = new("Frame", { Size = UDim2.new(1, 0, 0, 104), BackgroundColor3 = Theme.Card, LayoutOrder = nextO(), Parent = page }, { corner(12), stroke(Theme.Stroke, 1, 0.35) })
        label(th, "Theme", 14, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(14, 10), Size = UDim2.new(1, -28, 0, 18) })
        local nameL = label(th, "", 12, Theme.Sub, Enum.Font.GothamMedium, { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -14, 0, 11), Size = UDim2.fromOffset(200, 18), TextXAlignment = Enum.TextXAlignment.Right })
        local row = new("Frame", { Position = UDim2.fromOffset(14, 40), Size = UDim2.new(1, -28, 0, 52), BackgroundTransparency = 1, Parent = th },
            { new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 10), SortOrder = Enum.SortOrder.LayoutOrder, VerticalAlignment = Enum.VerticalAlignment.Top }) })
        local rings = {}
        local function nameOf(i) return ACCENTS[i][1] .. (ACCENTS[i].season and " · season theme" or "") end
        for i, a in ipairs(ACCENTS) do
            local holder = new("Frame", { Size = UDim2.fromOffset(a.season and 52 or 36, 52), BackgroundTransparency = 1, LayoutOrder = i, Parent = row })
            local sw = new("TextButton", { Text = "", AutoButtonColor = false, AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 2), Size = a.season and UDim2.fromOffset(48, 32) or UDim2.fromOffset(32, 32),
                BackgroundColor3 = a[2], Parent = holder }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
            if a.season then
                new("UIGradient", { Rotation = 20, Color = ColorSequence.new({ ColorSequenceKeypoint.new(0, a[2]), ColorSequenceKeypoint.new(0.5, Color3.new(1, 1, 1)), ColorSequenceKeypoint.new(1, a[3] or a[2]) }), Parent = sw })
                label(holder, "SEASON", 8, Theme.Sub, Enum.Font.GothamBlack, { Position = UDim2.fromOffset(0, 38), Size = UDim2.new(1, 0, 0, 10), TextXAlignment = Enum.TextXAlignment.Center })
            end
            local ring = new("UIStroke", { Color = Color3.new(1, 1, 1), Thickness = 2, Transparency = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border, Parent = sw })
            local sc = new("UIScale", { Parent = sw })
            rings[i] = ring
            sw.MouseEnter:Connect(function() play("hover") tw(sc, 0.25, { Scale = 1.15 }, Enum.EasingStyle.Back) nameL.Text = nameOf(i) end)
            sw.MouseLeave:Connect(function() tw(sc, 0.3, { Scale = 1 }) nameL.Text = nameOf(Saved.accent) end)
            sw.MouseButton1Click:Connect(function()
                play("click")
                tw(sc, 0.07, { Scale = 0.9 }) task.delay(0.07, function() tw(sc, 0.4, { Scale = 1.15 }, Enum.EasingStyle.Back) end)
                setAccent(i)
            end)
        end
        onAccent(function()
            for j, r in ipairs(rings) do tw(r, 0.25, { Transparency = j == Saved.accent and 0 or 1 }) end
            nameL.Text = nameOf(Saved.accent)
        end)
    end
    section(page, "LOOK")
    button(page, "Shaders", "Open the shaders window", openShaders, "sun")
    section(page, "WORLD")
    toggle({ parent = page, id = "Fullbright", text = "Fullbright", desc = "Light up everything, remove fog", cb = function(v)
        if v and Shader.On then Toggles.Shaders:Set(false) end
        setFullbright(v)
    end })
    toggle({ parent = page, id = "ESP", text = "Player ESP", desc = "See players through walls (client-side)", cb = setESP })
    toggle({ parent = page, text = "Hub Nametags", desc = "Tags over hub users · far away = tap circle to TP", default = true, silentDefault = true,
        cb = function(v) State.TagsOn = v end })
    section(page, "CAMERA")
    slider(page, "Field of View", 50, 120, workspace.CurrentCamera.FieldOfView, 1, "°", function(v) State.FOV = v end)
end)()

------------------------------------------------------------------ FRIENDS PAGE
;(function()
    local page = makePage("Friends")
    local tb = inputBox(page, "Search players by name...")
    local count = section(page, "IN THIS SERVER")
    local list = listFrame(page, 6)
    local empty = emptyLabel(list, "Nobody else is here yet.")
    local rows = {}
    local function build(animate)
        for _, r in ipairs(rows) do r:Destroy() end
        rows = {}
        local q = tb.Text:lower()
        local n = 0
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr ~= LP and (q == "" or plr.Name:lower():find(q, 1, true) or plr.DisplayName:lower():find(q, 1, true)) then
                n = n + 1
                local r = playerRow(list, plr, n, 86, animate and n * 0.035 or nil)
                local btn
                local function setState(s)
                    if s == "friends" then btn.Text = "Friends" btn.BackgroundColor3 = Theme.Card2 btn.TextColor3 = Theme.Sub
                    elseif s == "sent" then btn.Text = "Sent" btn.BackgroundColor3 = Theme.Good
                    else btn.Text = "+ Add" btn.BackgroundColor3 = Theme.Accent end
                end
                btn = pill(r, "+ Add", -10, 70, Theme.Accent, function()
                    if FriendCache[plr.UserId] or SentTo[plr.UserId] then return end
                    if sendFriend(plr) then
                        SentTo[plr.UserId] = true
                        tw(btn, 0.25, { BackgroundColor3 = Theme.Good })
                        btn.Text = "Sent"
                        notify("Friend request sent", "to " .. plr.DisplayName .. " (@" .. plr.Name .. ")")
                    else
                        notify("Couldn't send request", "Your executor blocked it — try from their profile.")
                    end
                end)
                if FriendCache[plr.UserId] then setState("friends")
                elseif SentTo[plr.UserId] then setState("sent")
                else
                    task.spawn(function()
                        local ok, isF = pcall(function() return LP:IsFriendsWith(plr.UserId) end)
                        if ok and isF then FriendCache[plr.UserId] = true if btn.Parent then setState("friends") end end
                    end)
                end
                rows[#rows + 1] = r
            end
        end
        count.Text = "IN THIS SERVER · " .. n
        empty.Visible = n == 0
        empty:FindFirstChildOfClass("TextLabel").Text = q ~= "" and "No one matches that name." or "Nobody else is here yet."
    end
    tb:GetPropertyChangedSignal("Text"):Connect(function() build(false) end)
    bind(Players.PlayerAdded, function() if CurrentTab == "Friends" then build(false) end end)
    bind(Players.PlayerRemoving, function() task.defer(function() if CurrentTab == "Friends" then build(false) end end) end)
    PageHooks.Friends = function() build(true) end
end)()

------------------------------------------------------------------ PLAYERS PAGE
;(function()
    local page = makePage("Players")
    local tb = inputBox(page, "Search players...")
    local hCount = section(page, "HIDDEN PLAYERS")
    local hList = listFrame(page, 6)
    local hEmpty = emptyLabel(hList, "Nobody is hidden. Use !hide or the Hide button.")
    local hRows = {}
    local count = section(page, "PLAYERS")
    local list = listFrame(page, 6)
    local empty = emptyLabel(list, "Nobody else is here yet.")
    local rows = {}
    local build
    local function buildHidden(animate)
        for _, r in ipairs(hRows) do r:Destroy() end
        hRows = {}
        local hn = 0
        for plr in pairs(Hidden) do
            if plr.Parent then
                hn = hn + 1
                local r = playerRow(hList, plr, hn, 120, animate and hn * 0.035 or nil)
                pill(r, "Unhide", -10, 58, Theme.Accent, function() unhidePlayer(plr) end)
                hRows[#hRows + 1] = r
            end
        end
        if hn > 1 then
            local all = new("TextButton", { Size = UDim2.new(1, 0, 0, 30), BackgroundColor3 = Theme.Card2, AutoButtonColor = false,
                Text = "Unhide everyone (" .. hn .. ")", TextColor3 = Theme.Text, TextSize = 12, Font = Enum.Font.GothamBold,
                LayoutOrder = 9999, Parent = hList }, { corner(8) })
            all.MouseButton1Click:Connect(function() play("click") for p in pairs(Hidden) do unhidePlayer(p, true) end notify("Everyone is visible again") end)
            hRows[#hRows + 1] = all
        end
        hCount.Text = "HIDDEN PLAYERS · " .. hn
        hEmpty.Visible = hn == 0
    end
    State.onHiddenChanged = function() buildHidden(false) if CurrentTab == "Players" then build(false) end end
    build = function(animate)
        buildHidden(animate)
        for _, r in ipairs(rows) do r:Destroy() end
        rows = {}
        local q = tb.Text:lower()
        local n = 0
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr ~= LP and (q == "" or plr.Name:lower():find(q, 1, true) or plr.DisplayName:lower():find(q, 1, true)) then
                n = n + 1
                local r = playerRow(list, plr, n, 150, animate and n * 0.035 or nil)
                pill(r, "TP", -10, 40, Theme.Accent, function() tpTo(plr) end)
                local v = pill(r, Spectating == plr and "Stop" or "View", -56, 46, Theme.Card2, function(b)
                    if Spectating == plr then spectate(nil) b.Text = "View" else spectate(plr) build(false) end
                end)
                v.TextColor3 = Theme.Text
                local h = pill(r, Hidden[plr] and "Show" or "Hide", -108, 46, Theme.Card2, function(b)
                    if Hidden[plr] then unhidePlayer(plr) b.Text = "Hide" else hidePlayer(plr) b.Text = "Show" end
                end)
                h.TextColor3 = Theme.Text
                rows[#rows + 1] = r
            end
        end
        count.Text = "PLAYERS · " .. n
        empty.Visible = n == 0
    end
    tb:GetPropertyChangedSignal("Text"):Connect(function() build(false) end)
    bind(Players.PlayerAdded, function() if CurrentTab == "Players" then build(false) end end)
    bind(Players.PlayerRemoving, function() task.defer(function() if CurrentTab == "Players" then build(false) end end) end)
    PageHooks.Players = function() build(true) end
end)()

------------------------------------------------------------------ PLAYER PAGE
;(function()
    local page = makePage("Player")
    local h = getHum()
    section(page, "CHARACTER")
    local ws = slider(page, "Walk Speed", 0, 250, h and h.WalkSpeed or 16, 1, "", function(v) State.WS = v end)
    local jp = slider(page, "Jump Power", 0, 350, h and h.JumpPower or 50, 1, "", function(v) State.JP = v end)
    local gr = slider(page, "Gravity", 0, 400, DefaultGravity, 1, "", function(v) State.Grav = v end)
    section(page, "ACTIONS")
    button(page, "Reset to defaults", "Speed 16 · Jump 50 · normal gravity", function()
        State.WS, State.JP, State.Grav = nil, nil, nil
        local hum = getHum()
        if hum then hum.WalkSpeed = 16 hum.JumpPower = 50 end
        workspace.Gravity = DefaultGravity
        ws:Set(16) jp:Set(50) gr:Set(DefaultGravity)
        notify("Defaults restored")
    end, "user")
    button(page, "Respawn", "Reset your character", function() local hum = getHum() if hum then hum.Health = 0 end end)
end)()

------------------------------------------------------------------ TROLL WINDOW (floating, draggable)
-- Opened from the Troll icon in the dock (or !troll). Own window: drag the title bar, minimize, close. Position is remembered.
;(function()
    local T = State.Troll
    local WIN_W, WIN_H, HEAD_H, FOOT_H = 408, 580, 58, 32
    local function on() return Saved.trollOn ~= false end
    local regN = #Registry -- these controls must not show up in the Search tab
    local tiles, refreshAll = {}, nil
    local dots = {}
    local function sec(parent, text) -- section header: accent bar + spaced caps
        local f = new("Frame", { Size = UDim2.new(1, 0, 0, 24), BackgroundTransparency = 1, LayoutOrder = nextO(), Parent = parent })
        local bar = new("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 4, 0.5, 2), Size = UDim2.fromOffset(3, 12), BackgroundColor3 = Theme.Accent, BorderSizePixel = 0, Parent = f }, { corner(2) })
        onAccent(function(a) bar.BackgroundColor3 = a end)
        label(f, text, 11, Theme.Sub, Enum.Font.GothamBold, { Position = UDim2.fromOffset(14, 6), Size = UDim2.new(1, -20, 0, 14) })
        new("Frame", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, 0, 0.5, 2), Size = UDim2.new(1, -92, 0, 1), BackgroundColor3 = Theme.Stroke, BackgroundTransparency = 0.5, BorderSizePixel = 0, Parent = f })
        return f
    end
    State.WinUI = { sec = sec }

    local vp = function() return Gui.AbsoluteSize end
    local function sizeNow()
        local v = vp()
        return math.min(WIN_W, v.X - 16), math.min(WIN_H, v.Y - 70)
    end
    local win = new("CanvasGroup", { Name = "TrollWin", Size = UDim2.fromOffset(WIN_W, WIN_H), BackgroundColor3 = Theme.Bg, GroupTransparency = 1, Visible = false,
        ZIndex = 38, Active = true, Parent = Gui }, { corner(18) })
    new("UIStroke", { Color = Theme.Accent, Thickness = 1.5, Transparency = 0.45, Parent = win })
    onAccent(function(a) local st = win:FindFirstChildOfClass("UIStroke") if st then st.Color = a end end)
    local blobs = {}
    for i = 1, 2 do -- slow drifting glow behind everything (liquid glass)
        local b = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Size = UDim2.fromOffset(240, 240), BackgroundColor3 = Theme.Accent, BackgroundTransparency = 0.93, BorderSizePixel = 0, Parent = win },
            { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        onAccent(function(a) b.BackgroundColor3 = a end)
        blobs[i] = b
    end
    State.WinUI = State.WinUI or {}
    -- soft accent glow behind the title
    local tint = new("Frame", { Size = UDim2.new(1, 0, 0, 150), BackgroundColor3 = Theme.Accent, BorderSizePixel = 0, Parent = win },
        { new("UIGradient", { Rotation = 90, Transparency = NumberSequence.new(0.8, 1) }) })
    onAccent(function(a) tint.BackgroundColor3 = a end)

    ---------------------------------------------------------------- header (drag here)
    local head = new("Frame", { Size = UDim2.new(1, 0, 0, HEAD_H), BackgroundTransparency = 1, Active = true, Parent = win })
    local badge = new("Frame", { Position = UDim2.fromOffset(14, 13), Size = UDim2.fromOffset(34, 34), BackgroundColor3 = Theme.Accent, Parent = head }, {
        corner(10), new("UIGradient", { Rotation = 45, Color = ColorSequence.new(Color3.new(1, 1, 1), Color3.fromRGB(150, 150, 160)) }) })
    onAccent(function(a) badge.BackgroundColor3 = a end)
    local bic = makeIcon("target", badge, 18, Color3.new(1, 1, 1)) bic.Position = UDim2.fromScale(0.5, 0.5)
    label(head, "Troll Tools", 17, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(58, 11), Size = UDim2.new(1, -230, 0, 20) })
    local sub = label(head, "Nothing running", 11, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(58, 32), Size = UDim2.new(1, -230, 0, 14) })
    local function hbtn(xo, w, bg, text, iconName)
        local b = new("TextButton", { Text = text or "", AutoButtonColor = false, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, xo, 0.5, 0), Size = UDim2.fromOffset(w, 30),
            BackgroundColor3 = bg, BackgroundTransparency = text and 0.1 or 0.35, TextColor3 = Color3.new(1, 1, 1), TextSize = 11, Font = Enum.Font.GothamBold, Parent = head }, { corner(9) })
        local sc = new("UIScale", { Parent = b })
        if iconName then local ic = makeIcon(iconName, b, 13, Theme.Sub) ic.Position = UDim2.fromScale(0.5, 0.5) end
        b.MouseEnter:Connect(function() play("hover") tw(b, 0.15, { BackgroundTransparency = 0 }) tw(sc, 0.2, { Scale = 1.07 }, Enum.EasingStyle.Back) end)
        b.MouseLeave:Connect(function() tw(b, 0.2, { BackgroundTransparency = text and 0.1 or 0.35 }) tw(sc, 0.2, { Scale = 1 }) end)
        b.MouseButton1Down:Connect(function() tw(sc, 0.08, { Scale = 0.92 }) end)
        return b
    end
    local bClose = hbtn(-12, 30, Theme.Card2, nil, "close")
    local bMin = hbtn(-48, 30, Theme.Card2, nil, "chev")
    local bStop = hbtn(-84, 64, Theme.Bad, "STOP ALL")
    local minIc = bMin:FindFirstChild("Icon")
    if minIc then minIc.Rotation = 90 end
    new("Frame", { Position = UDim2.new(0, 14, 0, HEAD_H - 1), Size = UDim2.new(1, -28, 0, 1), BackgroundColor3 = Theme.Accent, BackgroundTransparency = 0.6, BorderSizePixel = 0, Parent = win },
        { new("UIGradient", { Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(0.5, 0.2), NumberSequenceKeypoint.new(1, 1) }) }) })

    ---------------------------------------------------------------- body (scrolls)
    local body = new("ScrollingFrame", { Position = UDim2.fromOffset(0, HEAD_H), Size = UDim2.new(1, 0, 1, -HEAD_H - FOOT_H), BackgroundTransparency = 1, BorderSizePixel = 0,
        ScrollBarThickness = 3, ScrollBarImageColor3 = Theme.Stroke, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y,
        ScrollingDirection = Enum.ScrollingDirection.Y, Parent = win }, {
        new("UIListLayout", { Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder }),
        new("UIPadding", { PaddingLeft = UDim.new(0, 14), PaddingRight = UDim.new(0, 14), PaddingTop = UDim.new(0, 8), PaddingBottom = UDim.new(0, 14) }) })
    local foot = new("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 0, 1, 0), Size = UDim2.new(1, 0, 0, FOOT_H), BackgroundColor3 = Theme.Bar, BackgroundTransparency = 0.2,
        BorderSizePixel = 0, Parent = win })
    new("Frame", { Size = UDim2.new(1, 0, 0, 1), BackgroundColor3 = Theme.Stroke, BackgroundTransparency = 0.3, BorderSizePixel = 0, Parent = foot })
    local hintL = label(foot, "Hover a tool to see what it does", 11, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(14, 0), Size = UDim2.new(1, -28, 1, 0), TextTruncate = Enum.TextTruncate.AtEnd })
    local function hint(obj, text)
        obj.MouseEnter:Connect(function() hintL.Text = text hintL.TextColor3 = Theme.Text end)
        obj.MouseLeave:Connect(function() hintL.Text = "Hover a tool to see what it does" hintL.TextColor3 = Theme.Sub end)
    end

    ---------------------------------------------------------------- tool tiles (2 per row, glass cards with live ON/OFF state)
    local function grid()
        return new("Frame", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, LayoutOrder = nextO(), Parent = body },
            { new("UIGridLayout", { CellSize = UDim2.new(0.5, -4, 0, 58), CellPadding = UDim2.fromOffset(8, 8), SortOrder = Enum.SortOrder.LayoutOrder }) })
    end
    -- o: icon, name, tip, sub (actions) | get (toggles), run, free (works even when Troll Tools is off)
    local function tile(parent, o)
        local c = new("TextButton", { Text = "", AutoButtonColor = false, BackgroundColor3 = Theme.Card, ClipsDescendants = true, LayoutOrder = nextO(), Parent = parent },
            { corner(12), stroke(Theme.Stroke, 1, 0.35) })
        local st = c:FindFirstChildOfClass("UIStroke")
        local hov = new("UIScale", { Name = "Hov", Parent = c })
        local ib = new("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 10, 0.5, 0), Size = UDim2.fromOffset(34, 34), BackgroundColor3 = Theme.Accent,
            BackgroundTransparency = 0.82, Parent = c }, { corner(10) })
        onAccent(function(a) ib.BackgroundColor3 = a end)
        local ic = makeIcon(o.icon, ib, 18)
        ic.Position = UDim2.fromScale(0.5, 0.5)
        onAccent(function(a) paint(ic, a, 0) end)
        label(c, o.name, 13, Theme.Text, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(52, 11), Size = UDim2.new(1, -58, 0, 18), TextTruncate = Enum.TextTruncate.AtEnd })
        local subL = label(c, o.get and "Off" or (o.sub or "Tap"), 11, Theme.Sub, Enum.Font.GothamBold, { Position = UDim2.fromOffset(52, 30), Size = UDim2.new(1, -58, 0, 14), TextTruncate = Enum.TextTruncate.AtEnd })
        local dot = new("Frame", { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -9, 0, 9), Size = UDim2.fromOffset(7, 7), BackgroundColor3 = Theme.Accent, Visible = false, Parent = c },
            { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        onAccent(function(a) dot.BackgroundColor3 = a end)
        dots[#dots + 1] = dot
        local t = { c = c }
        local shown
        function t.refresh(instant)
            if not o.get then return end
            local v = o.get() and true or false
            if v == shown then return end
            shown = v
            local d = instant and 0 or 0.25
            tw(c, d, { BackgroundColor3 = v and Theme.Card2 or Theme.Card })
            tw(st, d, { Color = v and Theme.Accent or Theme.Stroke, Transparency = v and 0.05 or 0.35 })
            tw(ib, d, { BackgroundTransparency = v and 0.45 or 0.82 })
            dot.Visible = v
            subL.Text = v and "ON" or "Off"
            subL.TextColor3 = v and Theme.Accent or Theme.Sub
        end
        c.MouseEnter:Connect(function() play("hover") tw(hov, 0.18, { Scale = 1.03 }, Enum.EasingStyle.Back) hintL.Text = o.tip or o.name hintL.TextColor3 = Theme.Text end)
        c.MouseLeave:Connect(function() tw(hov, 0.2, { Scale = 1 }) hintL.Text = "Hover a tool to see what it does" hintL.TextColor3 = Theme.Sub end)
        c.MouseButton1Click:Connect(function()
            play(o.get and (o.get() and "off" or "on") or "click")
            press(c)
            local m = UIS:GetMouseLocation()
            pcall(ripple, c, m.X, m.Y)
            if not o.free and not on() then notify("Troll tools are off", "Switch them on with the Troll Tools tile.", 3) return end
            task.spawn(function()
                local ok, err = pcall(o.run)
                if not ok then notify("That didn't work", tostring(err):gsub("^.-:%d+: ", ""), 5) end
                task.wait(0.12)
                if refreshAll then refreshAll() end
            end)
        end)
        tiles[#tiles + 1] = t
        t.refresh(true)
        return t
    end
    local function runCmd(name, arg)
        for _, c in ipairs(Commands) do if c.name == name then pcall(c.run, arg) return end end
    end

    ---------------------------------------------------------------- target picker
    sec(body, "WHO")
    local tb = inputBox(body, "Player name (display name, a few letters is fine)")
    local tgtRow = new("Frame", { Size = UDim2.new(1, 0, 0, 16), BackgroundTransparency = 1, LayoutOrder = nextO(), Parent = body })
    local tgtL = label(tgtRow, "No one picked yet", 12, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(4, 0), Size = UDim2.new(1, -8, 1, 0), RichText = true })
    local function updTarget()
        local p = (tb.Text ~= "") and findPlayer(tb.Text) or nil
        if p then tgtL.Text = '<font color="#8a8a96">Target:</font> <b>' .. p.DisplayName .. '</b> <font color="#8a8a96">(@' .. p.Name .. ')</font>' tgtL.TextColor3 = Theme.Text
        else tgtL.Text = tb.Text == "" and "No one picked yet" or "No single match yet" tgtL.TextColor3 = Theme.Sub end
    end
    tb:GetPropertyChangedSignal("Text"):Connect(updTarget)
    local function target()
        local p, e = findPlayer(tb.Text)
        if not p then notify("Pick a player first", e or "Type a name at the top.", 3) return nil end
        return p
    end
    local function withTarget(fn) return function() local p = target() if p then fn(p) end end end
    local gWho = grid()
    tile(gWho, { icon = "users", name = "Random Player", sub = "Fills the name", tip = "Pick a random player for you", run = function()
        local list = {}
        for _, p in ipairs(Players:GetPlayers()) do if p ~= LP then list[#list + 1] = p end end
        if #list == 0 then notify("Nobody else is here") return end
        tb.Text = list[math.random(#list)].DisplayName
    end })
    tile(gWho, { icon = "globe", name = "Teleport To", sub = "Pop up next to them", tip = "Teleport right next to the target", run = withTarget(function(p) runCmd("to", p) end) })

    ---------------------------------------------------------------- switches
    sec(body, "SWITCHES")
    local gSw = grid()
    tile(gSw, { icon = "gear", name = "Troll Tools", free = true, tip = "Master switch for everything in this window and the troll commands",
        get = on, run = function() Saved.trollOn = not on() save() if not on() then T.panic() end notify("Troll tools", on() and "On" or "Off · everything was stopped", 3) end })

    ---------------------------------------------------------------- body swaps
    sec(body, "BODY SWAPS")
    local gSw2 = grid()
    local function swap(get, start, stop) return function() if get() then stop() else local p = target() if p then start(p) end end end end
    tile(gSw2, { icon = "user", name = "Phase Into Them", get = function() return T.ph ~= nil end, tip = "Slide inside their body and copy every move (others see you overlapping them)",
        run = swap(function() return T.ph end, T.phase, function() T.unphase() end) })
    tile(gSw2, { icon = "eye", name = "Headphase", get = function() return T.hd ~= nil end, tip = "Put your head inside theirs",
        run = swap(function() return T.hd end, T.headphase, function() T.unhead() end) })
    tile(gSw2, { icon = "layers", name = "Copy Moves", get = function() return T.cm ~= nil end, tip = "Stay where you are but do every dance and emote they do",
        run = swap(function() return T.cm end, T.copy, function() T.uncopy() end) })

    ---------------------------------------------------------------- on them
    sec(body, "ON THEM")
    local gOn = grid()
    tile(gOn, { icon = "up", name = "Headsit", sub = "Sit on their head", tip = "Sit on the target's head", run = withTarget(function(p) runCmd("headsit", p) end) })
    tile(gOn, { icon = "up2", name = "Piggyback", sub = "Ride their back", tip = "Hop on the target's back", run = withTarget(function(p) runCmd("piggyback", p) end) })
    tile(gOn, { icon = "target", name = "Orbit", sub = "Circle around them", tip = "Run circles around the target", run = withTarget(function(p) runCmd("orbit", p) end) })
    tile(gOn, { icon = "play", name = "Follow", sub = "Stay right behind", tip = "Keep walking right behind the target", run = withTarget(function(p) runCmd("follow", p) end) })
    tile(gOn, { icon = "eye", name = "Stare", sub = "Always face them", tip = "Always face the target", run = withTarget(function(p) runCmd("stare", p) end) })
    tile(gOn, { icon = "close", name = "Let Go", sub = "Stop sit / follow", tip = "Stop headsit, piggyback, orbit, follow and stare", run = function() runCmd("unattach") runCmd("unstare") end })

    ---------------------------------------------------------------- movement
    sec(body, "MOVEMENT")
    local gMv = grid()
    local function fxTile(g, icon, name, key, tip)
        return tile(g, { icon = icon, name = name, tip = tip, get = function() return T.fxOn(key) end, run = function() T.fx(key, not T.fxOn(key)) end })
    end
    tile(gMv, { icon = "up2", name = "Fly", tip = "Same fly as the Main tab", get = function() return Toggles.Fly and Toggles.Fly.Value end,
        run = function() if Toggles.Fly then Toggles.Fly:Set(not Toggles.Fly.Value) end end })
    tile(gMv, { icon = "layers", name = "Noclip", tip = "Same noclip as the Main tab · walk through walls", get = function() return Toggles.Noclip and Toggles.Noclip.Value end,
        run = function() if Toggles.Noclip then Toggles.Noclip:Set(not Toggles.Noclip.Value) end end })
    fxTile(gMv, "play", "Zoomies", "zoom", "Run super fast")
    fxTile(gMv, "sun", "Moon Gravity", "moongrav", "Float down slowly like on the moon")
    fxTile(gMv, "up", "Super Jump", "superjump", "Jump way higher")
    fxTile(gMv, "up2", "Float", "float", "Hover a little above the ground and bob gently")
    fxTile(gMv, "chev", "Moonwalk", "moonwalk", "Face backwards while you walk forwards")

    ---------------------------------------------------------------- silly body
    sec(body, "SILLY BODY")
    local gSb = grid()
    fxTile(gSb, "target", "Spin", "spin", "Twirl around like a top (speed slider below)")
    fxTile(gSb, "updown", "Ragdoll", "ragdoll", "Go limp and flop around")
    fxTile(gSb, "user", "Bobblehead", "bobble", "Your head wobbles like a bobblehead")
    fxTile(gSb, "server", "Vibrate", "vibrate", "Shake like a phone on silent · others see it (strength slider below)")
    fxTile(gSb, "scroll", "Fake Lag", "lag", "Freeze, then rubber-band forward like a laggy player (you feel it too)")
    fxTile(gSb, "list", "Waddle", "waddle", "Tilt side to side like a penguin")
    tile(gSb, { icon = "layers", name = "Snake", get = function() return T.sn ~= nil end, tip = "Your head leads and the rest of your body trails behind in a line (also: !snake / !unsnake)",
        run = function() T.snake() end })
    local sSpin = slider(body, "Spin Speed", 2, 40, T.spinSpeed, 1, "", function(v) T.spinSpeed = v end)
    local sVib = slider(body, "Vibrate Strength", 1, 15, math.floor(T.vibAmt * 10), 1, "", function(v) T.vibAmt = v / 10 end)
    local sLag = slider(body, "Fake Lag Strength", 5, 25, math.floor(T.lagAmt * 10), 1, "", function(v) T.lagAmt = v / 10 end)
    local _ = { sSpin, sVib, sLag }

    ---------------------------------------------------------------- one-shot stunts
    sec(body, "STUNTS")
    local gSt = grid()
    tile(gSt, { icon = "up2", name = "Rocket", sub = "Up and away", tip = "Launch high in the air, then float back down softly", run = function() T.rocket() end })
    tile(gSt, { icon = "play", name = "Dash", sub = "Burst forward", tip = "Quick burst forward", run = function() runCmd("dash") end })
    tile(gSt, { icon = "layers", name = "Lie Down", sub = "Flop flat", tip = "Flop flat on the ground", run = function() runCmd("lay") end })
    tile(gSt, { icon = "user", name = "Sit", sub = "Sit anywhere", tip = "Sit down wherever you are", run = function() runCmd("sit") end })
    tile(gSt, { icon = "close", name = "Stand Up", sub = "Get back up", tip = "Stand back up", run = function() runCmd("stand") end })
    new("Frame", { Size = UDim2.new(1, 0, 0, 4), BackgroundTransparency = 1, LayoutOrder = nextO(), Parent = body })

    for i = #Registry, regN + 1, -1 do Registry[i] = nil end -- keep the Search tab clean

    ---------------------------------------------------------------- status, dragging, open/close
    local open, minimized = false, false
    local function clampPos(x, y)
        local v = vp()
        local w = win.AbsoluteSize.X > 0 and win.AbsoluteSize.X or WIN_W
        return math.clamp(x, 8, math.max(8, v.X - w - 8)), math.clamp(y, 8, math.max(8, v.Y - HEAD_H - 8))
    end
    local function basePos()
        local p = Saved.trollWin
        if type(p) ~= "table" then local v = vp() p = { x = v.X - WIN_W - 24, y = 90 } end
        return clampPos(tonumber(p.x) or 24, tonumber(p.y) or 90)
    end
    local function placeWin(dy)
        local x, y = basePos()
        win.Position = UDim2.fromOffset(x, y + (dy or 0))
    end
    local function fit()
        local w, h = sizeNow()
        win.Size = UDim2.fromOffset(w, minimized and HEAD_H or h)
    end
    refreshAll = function()
        local n = 0
        for _, t in ipairs(tiles) do
            t.refresh()
        end
        if T.ph then n = n + 1 end if T.hd then n = n + 1 end if T.cm then n = n + 1 end
        for _, k in ipairs({ "spin", "ragdoll", "bobble", "vibrate", "lag", "waddle", "moonwalk", "moongrav", "superjump", "float", "zoom" }) do if T.fxOn(k) then n = n + 1 end end
        sub.Text = n == 0 and "Nothing running" or (n .. (n == 1 and " thing" or " things") .. " running")
        sub.TextColor3 = n == 0 and Theme.Sub or Theme.Accent
    end
    T.syncUI = function() if refreshAll then refreshAll() end end

    local dragging, dStart, dPos
    head.InputBegan:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
            dragging, dStart = true, i.Position
            dPos = Vector2.new(win.Position.X.Offset, win.Position.Y.Offset)
            tw(win, 0.15, { GroupTransparency = 0.08 })
        end
    end)
    bind(UIS.InputChanged, function(i)
        if dragging and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
            local d = i.Position - dStart
            local x, y = clampPos(dPos.X + d.X, dPos.Y + d.Y)
            win.Position = UDim2.fromOffset(x, y)
        end
    end)
    bind(UIS.InputEnded, function(i)
        if dragging and (i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch) then
            dragging = false
            Saved.trollWin = { x = win.Position.X.Offset, y = win.Position.Y.Offset }
            save()
            tw(win, 0.2, { GroupTransparency = 0 })
        end
    end)

    local openId = 0
    local function setOpen(v)
        if v == open then return end
        open = v
        openId = openId + 1
        local my = openId
        if v then
            fit()
            placeWin(18)
            win.GroupTransparency = 1
            win.Visible = true
            refreshAll()
            for k, t in ipairs(tiles) do -- tiles pop in one after another
                local sc = t.c:FindFirstChild("Hov")
                if sc then
                    sc.Scale = 0.88
                    task.delay(0.05 + math.min(k, 14) * 0.025, function() tw(sc, 0.45, { Scale = 1 }, Enum.EasingStyle.Back) end)
                end
            end
            local x, y = basePos()
            tw(win, 0.4, { Position = UDim2.fromOffset(x, y), GroupTransparency = 0 }, Enum.EasingStyle.Quint)
            play("open")
        else
            local x, y = basePos()
            tw(win, 0.2, { Position = UDim2.fromOffset(x, y + 14), GroupTransparency = 1 }, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
            play("close")
            task.delay(0.22, function() if openId == my and not open then win.Visible = false end end)
        end
    end
    local function setMin(v)
        minimized = v
        local w, h = sizeNow()
        tw(win, 0.3, { Size = UDim2.fromOffset(w, v and HEAD_H or h) }, Enum.EasingStyle.Quint)
        if minIc then tw(minIc, 0.25, { Rotation = v and -90 or 90 }) end
        play("click")
    end
    bClose.MouseButton1Click:Connect(function() play("click") setOpen(false) end)
    bMin.MouseButton1Click:Connect(function() setMin(not minimized) end)
    bStop.MouseButton1Click:Connect(function() play("off") T.panic() refreshAll() end)
    hint(bStop, "Stop every troll effect at once (also: !stoptroll)")
    hint(bMin, "Shrink to just the title bar")
    hint(bClose, "Close this window (effects keep running)")
    State.toggleTroll = function() setOpen(not open) end
    State.openTrollWin = function() setOpen(true) end
    do
        local cam = workspace.CurrentCamera
        bind(cam:GetPropertyChangedSignal("ViewportSize"), function() if open then fit() placeWin(0) end end)
    end
    task.spawn(function()
        while Gui.Parent do
            if open and not minimized then pcall(refreshAll) end
            task.wait(0.4)
        end
    end)
    bind(RunService.RenderStepped, function()
        if not win.Visible then return end
        local t = tick() * 0.25
        blobs[1].Position = UDim2.new(0.2 + math.sin(t) * 0.15, 0, 0.2 + math.cos(t * 0.8) * 0.1, 0)
        blobs[2].Position = UDim2.new(0.85 + math.cos(t * 0.7) * 0.12, 0, 0.6 + math.sin(t * 1.1) * 0.15, 0)
        local pulse = (math.sin(tick() * 4) + 1) / 2
        for _, d in ipairs(dots) do if d.Visible then d.BackgroundTransparency = pulse * 0.6 end end
    end)
    onCleanup(function() win:Destroy() end)
end)()

------------------------------------------------------------------ AIMLOCK (!aimbot) -- draggable control window + camera aim assist
;(function()
    local D = { on = false, part = 1, fov = 150, showFov = true, smooth = 4, pred = 0, team = true, wall = true, friends = false, mode = 1, act = 1,
        bind = "MouseButton2", sticky = true, maxDist = 800, center = 1, showTarget = true }
    Saved.aim = type(Saved.aim) == "table" and Saved.aim or {}
    local A = Saved.aim
    for k, v in pairs(D) do if A[k] == nil then A[k] = v end end
    A.on = false -- never starts on by itself
    local PARTS = { "Head", "Torso", "Root", "Nearest" }
    local MODES = { "Crosshair", "Distance", "Health" }
    local ACTS = { "Hold", "Toggle", "Always" }
    local CENTERS = { "Mouse", "Screen" }
    local WIN_W, WIN_H, HEAD_H, FOOT_H = 380, 600, 58, 32
    local regN = #Registry
    local S = { held = false, toggled = false, target = nil, capturing = false, friendCache = {} }
    local sec = State.WinUI and State.WinUI.sec or section

    ---------------------------------------------------------------- window
    local function vp() return Gui.AbsoluteSize end
    local win = new("CanvasGroup", { Name = "AimWin", Size = UDim2.fromOffset(WIN_W, WIN_H), BackgroundColor3 = Theme.Bg, GroupTransparency = 1, Visible = false,
        ZIndex = 39, Active = true, Parent = Gui }, { corner(18) })
    new("UIStroke", { Color = Theme.Accent, Thickness = 1.5, Transparency = 0.45, Parent = win })
    onAccent(function(a) local st = win:FindFirstChildOfClass("UIStroke") if st then st.Color = a end end)
    local blob = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Size = UDim2.fromOffset(260, 260), BackgroundColor3 = Theme.Accent, BackgroundTransparency = 0.93, BorderSizePixel = 0, Parent = win },
        { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
    onAccent(function(a) blob.BackgroundColor3 = a end)
    local tint = new("Frame", { Size = UDim2.new(1, 0, 0, 150), BackgroundColor3 = Theme.Accent, BorderSizePixel = 0, Parent = win },
        { new("UIGradient", { Rotation = 90, Transparency = NumberSequence.new(0.8, 1) }) })
    onAccent(function(a) tint.BackgroundColor3 = a end)
    local head = new("Frame", { Size = UDim2.new(1, 0, 0, HEAD_H), BackgroundTransparency = 1, Active = true, Parent = win })
    local badge = new("Frame", { Position = UDim2.fromOffset(14, 13), Size = UDim2.fromOffset(34, 34), BackgroundColor3 = Theme.Accent, Parent = head }, {
        corner(10), new("UIGradient", { Rotation = 45, Color = ColorSequence.new(Color3.new(1, 1, 1), Color3.fromRGB(150, 150, 160)) }) })
    onAccent(function(a) badge.BackgroundColor3 = a end)
    local bic = makeIcon("target", badge, 18, Color3.new(1, 1, 1)) bic.Position = UDim2.fromScale(0.5, 0.5)
    label(head, "Aimlock", 17, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(58, 11), Size = UDim2.new(1, -150, 0, 20) })
    local sub = label(head, "Off", 11, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(58, 32), Size = UDim2.new(1, -150, 0, 14) })
    local function hbtn(xo, iconName)
        local b = new("TextButton", { Text = "", AutoButtonColor = false, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, xo, 0.5, 0), Size = UDim2.fromOffset(30, 30),
            BackgroundColor3 = Theme.Card2, BackgroundTransparency = 0.35, Parent = head }, { corner(9) })
        local sc = new("UIScale", { Parent = b })
        local ic = makeIcon(iconName, b, 13, Theme.Sub) ic.Position = UDim2.fromScale(0.5, 0.5)
        b.MouseEnter:Connect(function() play("hover") tw(b, 0.15, { BackgroundTransparency = 0 }) tw(sc, 0.2, { Scale = 1.07 }, Enum.EasingStyle.Back) end)
        b.MouseLeave:Connect(function() tw(b, 0.2, { BackgroundTransparency = 0.35 }) tw(sc, 0.2, { Scale = 1 }) end)
        b.MouseButton1Down:Connect(function() tw(sc, 0.08, { Scale = 0.92 }) end)
        return b, ic
    end
    local bClose = hbtn(-12, "close")
    local bMin, minHolder = hbtn(-48, "chev")
    minHolder.Rotation = 90
    new("Frame", { Position = UDim2.new(0, 14, 0, HEAD_H - 1), Size = UDim2.new(1, -28, 0, 1), BackgroundColor3 = Theme.Accent, BackgroundTransparency = 0.6, BorderSizePixel = 0, Parent = win },
        { new("UIGradient", { Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(0.5, 0.2), NumberSequenceKeypoint.new(1, 1) }) }) })
    local body = new("ScrollingFrame", { Position = UDim2.fromOffset(0, HEAD_H), Size = UDim2.new(1, 0, 1, -HEAD_H - FOOT_H), BackgroundTransparency = 1, BorderSizePixel = 0,
        ScrollBarThickness = 3, ScrollBarImageColor3 = Theme.Stroke, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y,
        ScrollingDirection = Enum.ScrollingDirection.Y, Parent = win }, {
        new("UIListLayout", { Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder }),
        new("UIPadding", { PaddingLeft = UDim.new(0, 14), PaddingRight = UDim.new(0, 14), PaddingTop = UDim.new(0, 8), PaddingBottom = UDim.new(0, 14) }) })
    local foot = new("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 0, 1, 0), Size = UDim2.new(1, 0, 0, FOOT_H), BackgroundColor3 = Theme.Bar, BackgroundTransparency = 0.2,
        BorderSizePixel = 0, Parent = win })
    new("Frame", { Size = UDim2.new(1, 0, 0, 1), BackgroundColor3 = Theme.Stroke, BackgroundTransparency = 0.3, BorderSizePixel = 0, Parent = foot })
    local DEF_HINT = "Hover a setting to see what it does"
    local hintL = label(foot, DEF_HINT, 11, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(14, 0), Size = UDim2.new(1, -28, 1, 0), TextTruncate = Enum.TextTruncate.AtEnd })
    local function hint(obj, text)
        obj.MouseEnter:Connect(function() hintL.Text = text hintL.TextColor3 = Theme.Text end)
        obj.MouseLeave:Connect(function() hintL.Text = DEF_HINT hintL.TextColor3 = Theme.Sub end)
    end
    local function lastCard() -- the most recently added control in the body
        local best, bo = nil, -1
        for _, c in ipairs(body:GetChildren()) do if c:IsA("GuiObject") and c.LayoutOrder > bo then best, bo = c, c.LayoutOrder end end
        return best
    end
    local function tip(text) local c = lastCard() if c then hint(c, text) end end

    ---------------------------------------------------------------- controls
    local function segment(title, opts, get, set, tipText)
        local c = card(body, 68)
        label(c, title, 13, Theme.Text, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(14, 8), Size = UDim2.new(1, -28, 0, 18) })
        local row = new("Frame", { Position = UDim2.fromOffset(12, 34), Size = UDim2.new(1, -24, 0, 26), BackgroundTransparency = 1, Parent = c })
        local btns = {}
        local n = #opts
        local function paintAll()
            for i, b in ipairs(btns) do
                local sel = get() == i
                tw(b, 0.2, { BackgroundColor3 = sel and Theme.Accent or Theme.Card2 })
                b.TextColor3 = sel and Color3.new(1, 1, 1) or Theme.Sub
            end
        end
        for i, name in ipairs(opts) do
            local b = new("TextButton", { Text = name, AutoButtonColor = false, Position = UDim2.new((i - 1) / n, 2, 0, 0), Size = UDim2.new(1 / n, -4, 1, 0),
                BackgroundColor3 = Theme.Card2, TextColor3 = Theme.Sub, TextSize = 12, Font = Enum.Font.GothamBold, Parent = row }, { corner(8) })
            local sc = new("UIScale", { Parent = b })
            b.MouseEnter:Connect(function() play("hover") tw(sc, 0.15, { Scale = 1.04 }) end)
            b.MouseLeave:Connect(function() tw(sc, 0.2, { Scale = 1 }) end)
            b.MouseButton1Click:Connect(function() play("click") set(i) paintAll() end)
            btns[i] = b
        end
        paintAll()
        hint(c, tipText)
        onAccent(function() paintAll() end)
    end
    local function flag(key, text, desc, tipText, cb)
        toggle({ parent = body, text = text, desc = desc, default = A[key], silentDefault = true, cb = function(v) A[key] = v save() if cb then cb(v) end end })
        tip(tipText)
    end

    -- master switch
    do
        local c = card(body, 70)
        c.ClipsDescendants = true
        local ib = new("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 14, 0.5, 0), Size = UDim2.fromOffset(42, 42), BackgroundColor3 = Theme.Accent, BackgroundTransparency = 0.8, Parent = c }, { corner(12) })
        onAccent(function(a) ib.BackgroundColor3 = a end)
        local ic = makeIcon("target", ib, 22) ic.Position = UDim2.fromScale(0.5, 0.5)
        onAccent(function(a) paint(ic, a, 0) end)
        label(c, "Aimlock", 16, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(68, 14), Size = UDim2.new(1, -150, 0, 22) })
        local t2 = label(c, "Tap to turn on", 12, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(68, 38), Size = UDim2.new(1, -150, 0, 16) })
        local pill = new("Frame", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -14, 0.5, 0), Size = UDim2.fromOffset(62, 28), BackgroundColor3 = Theme.Card2, Parent = c }, { corner(14) })
        local pl = label(pill, "OFF", 12, Theme.Sub, Enum.Font.GothamBold, { Size = UDim2.fromScale(1, 1), TextXAlignment = Enum.TextXAlignment.Center })
        function S.paintMaster()
            tw(pill, 0.25, { BackgroundColor3 = A.on and Theme.Accent or Theme.Card2 })
            tw(ib, 0.25, { BackgroundTransparency = A.on and 0.45 or 0.8 })
            pl.Text, pl.TextColor3 = A.on and "ON" or "OFF", A.on and Color3.new(1, 1, 1) or Theme.Sub
            t2.Text = A.on and "Running · aim with your key below" or "Tap to turn on"
        end
        hoverable(c)
        c.MouseButton1Click:Connect(function()
            play(A.on and "off" or "on") press(c)
            local m = UIS:GetMouseLocation() pcall(ripple, c, m.X, m.Y)
            S.setOn(not A.on)
        end)
        hint(c, "Master switch. Nothing aims until this is on")
    end

    sec(body, "AIM")
    segment("Aim At", PARTS, function() return A.part end, function(i) A.part = i save() end, "Which body part to aim at. Nearest picks whichever is closest to your crosshair")
    segment("Pick Target By", MODES, function() return A.mode end, function(i) A.mode = i save() end, "Crosshair: nearest to your cursor · Distance: nearest to you · Health: weakest")
    segment("Aim When", ACTS, function() return A.act end, function(i) A.act = i S.toggled = false save() end, "Hold: aim while the key is held · Toggle: press once to lock · Always: aim whenever it's on")
    do -- keybind
        local c = card(body, 50)
        label(c, "Aim Key", 14, Theme.Text, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(14, 0), Size = UDim2.new(1, -140, 1, 0) })
        local bindBtn = new("TextButton", { Text = "", AutoButtonColor = false, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -12, 0.5, 0), Size = UDim2.fromOffset(116, 28),
            BackgroundColor3 = Theme.Card2, TextColor3 = Theme.Accent, TextSize = 12, Font = Enum.Font.GothamBold, Parent = c }, { corner(9) })
        onAccent(function(a) bindBtn.TextColor3 = a end)
        function S.showBind()
            local nice = A.bind == "MouseButton2" and "Right Mouse" or A.bind == "MouseButton1" and "Left Mouse" or A.bind == "MouseButton3" and "Middle Mouse" or A.bind
            bindBtn.Text = S.capturing and "Press a key..." or nice
        end
        S.showBind()
        bindBtn.MouseEnter:Connect(function() play("hover") tw(bindBtn, 0.15, { BackgroundColor3 = Theme.Stroke }) end)
        bindBtn.MouseLeave:Connect(function() tw(bindBtn, 0.2, { BackgroundColor3 = Theme.Card2 }) end)
        bindBtn.MouseButton1Click:Connect(function() play("click") S.capturing = true S.showBind() notify("Press the aim key", "Any key or mouse button · Escape cancels", 4) end)
        hint(c, "Click, then press the key or mouse button you want to aim with")
    end

    sec(body, "TARGETING")
    slider(body, "FOV Size", 30, 600, A.fov, 5, " px", function(v) A.fov = v save() end) tip("How far from the crosshair a player can be and still get locked")
    slider(body, "Smoothness", 1, 30, A.smooth, 1, "", function(v) A.smooth = v save() end) tip("1 snaps instantly · higher = slower, more human-looking aim")
    slider(body, "Prediction", 0, 30, math.floor(A.pred * 100 + 0.5), 1, "", function(v) A.pred = v / 100 save() end) tip("Leads moving players. 0 = off")
    slider(body, "Max Distance", 50, 2000, A.maxDist, 10, " studs", function(v) A.maxDist = v save() end) tip("Ignore players further away than this")
    segment("Circle Centre", CENTERS, function() return A.center end, function(i) A.center = i save() end, "Where the FOV circle sits: on your cursor or the middle of the screen")

    sec(body, "FILTERS")
    flag("team", "Team Check", "Skip your teammates", "Never aim at players on your team")
    flag("wall", "Wall Check", "Skip players behind walls", "Only lock players you can actually see")
    flag("friends", "Skip Friends", "Never aim at your Roblox friends", "Friends are ignored", function() S.friendCache = {} end)
    flag("sticky", "Sticky Target", "Stay on one player until they leave range", "Keeps the same target instead of switching to whoever is closest each moment")

    sec(body, "VISUALS")
    flag("showFov", "Show FOV Circle", "Draws the circle on screen", "Shows the circle that limits who can be locked")
    flag("showTarget", "Show Target Marker", "A ring and name on the locked player", "Marks who you're locked on to")
    new("Frame", { Size = UDim2.new(1, 0, 0, 4), BackgroundTransparency = 1, LayoutOrder = nextO(), Parent = body })
    for i = #Registry, regN + 1, -1 do Registry[i] = nil end

    ---------------------------------------------------------------- on-screen bits (FOV circle + target marker)
    local fovC = new("Frame", { Name = "HH_AimFov", AnchorPoint = Vector2.new(0.5, 0.5), BackgroundTransparency = 1, Visible = false, ZIndex = 5, Parent = Gui },
        { new("UICorner", { CornerRadius = UDim.new(1, 0) }), new("UIStroke", { Color = Theme.Accent, Thickness = 1.5, Transparency = 0.35 }) })
    onAccent(function(a) fovC.UIStroke.Color = a end)
    local mark = new("Frame", { Name = "HH_AimMark", AnchorPoint = Vector2.new(0.5, 0.5), Size = UDim2.fromOffset(26, 26), BackgroundTransparency = 1, Visible = false, ZIndex = 6, Parent = Gui },
        { new("UICorner", { CornerRadius = UDim.new(1, 0) }), new("UIStroke", { Color = Color3.fromRGB(255, 80, 90), Thickness = 2, Transparency = 0.1 }) })
    local markT = label(mark, "", 12, Color3.new(1, 1, 1), Enum.Font.GothamBold, { AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 1, 4), Size = UDim2.fromOffset(160, 16), TextXAlignment = Enum.TextXAlignment.Center, ZIndex = 6 })
    markT.TextStrokeTransparency = 0.4

    ---------------------------------------------------------------- targeting
    local function isFriend(p)
        local v = S.friendCache[p.UserId]
        if v == nil then
            local ok, r = pcall(function() return LP:IsFriendsWith(p.UserId) end)
            v = ok and r or false
            S.friendCache[p.UserId] = v
        end
        return v
    end
    local rp = RaycastParams.new()
    rp.FilterType = Enum.RaycastFilterType.Exclude
    local function visible(cam, part)
        local ignore = { LP.Character, part.Parent }
        local origin = cam.CFrame.Position
        for _ = 1, 4 do
            rp.FilterDescendantsInstances = ignore
            local res = workspace:Raycast(origin, part.Position - origin, rp)
            if not res then return true end
            local h = res.Instance
            if h.CanCollide == false or h.Transparency > 0.9 then ignore[#ignore + 1] = h else return false end -- see-through things don't block
        end
        return false
    end
    local function pickPart(ch, cam, center)
        local which = A.part
        local hd, tr = ch:FindFirstChild("Head"), ch:FindFirstChild("UpperTorso") or ch:FindFirstChild("Torso")
        local rt = ch:FindFirstChild("HumanoidRootPart")
        if which == 1 then return hd or rt end
        if which == 2 then return tr or rt end
        if which == 3 then return rt or tr end
        local best, bd
        for _, c in ipairs({ hd, tr, rt }) do
            if c then
                local v, on = cam:WorldToViewportPoint(c.Position)
                local d = on and (Vector2.new(v.X, v.Y) - center).Magnitude or math.huge
                if not bd or d < bd then best, bd = c, d end
            end
        end
        return best
    end
    -- returns part, score (nil if this player can't be locked right now)
    local function evaluate(p, cam, center)
        if p == LP then return nil end
        local ch = p.Character
        local hum = ch and ch:FindFirstChildOfClass("Humanoid")
        if not ch or not hum or hum.Health <= 0 then return nil end
        if A.team and p.Team ~= nil and p.Team == LP.Team then return nil end
        if A.friends and isFriend(p) then return nil end
        if ch:FindFirstChildOfClass("ForceField") then return nil end
        local part = pickPart(ch, cam, center)
        if not part then return nil end
        local dist = (part.Position - cam.CFrame.Position).Magnitude
        if dist > A.maxDist then return nil end
        local v, on = cam:WorldToViewportPoint(part.Position)
        if not on then return nil end
        local d2 = (Vector2.new(v.X, v.Y) - center).Magnitude
        if d2 > A.fov then return nil end
        if A.wall and not visible(cam, part) then return nil end
        local score = A.mode == 1 and d2 or (A.mode == 2 and dist or hum.Health)
        return part, score
    end
    local function findTarget(cam, center)
        if A.sticky and S.target and S.target.Parent then
            local part = evaluate(S.target, cam, center)
            if part then return S.target, part end
        end
        local bp, bpart, bs
        for _, p in ipairs(Players:GetPlayers()) do
            local part, score = evaluate(p, cam, center)
            if part and (not bs or score < bs) then bp, bpart, bs = p, part, score end
        end
        return bp, bpart
    end
    local function engaged()
        if UIS:GetFocusedTextBox() then return false end
        if A.act == 3 then return true end
        if A.act == 1 then return S.held end
        return S.toggled
    end

    ---------------------------------------------------------------- the aim loop (runs right after Roblox moves the camera)
    local statusT = 0
    local function step(dt)
        local cam = workspace.CurrentCamera
        if not cam then return end
        local vps = cam.ViewportSize
        local center = (A.center == 1) and UIS:GetMouseLocation() or Vector2.new(vps.X / 2, vps.Y / 2)
        fovC.Visible = A.on and A.showFov
        if fovC.Visible then
            fovC.Position = UDim2.fromOffset(center.X, center.Y)
            fovC.Size = UDim2.fromOffset(A.fov * 2, A.fov * 2)
        end
        if not A.on or cam.CameraType == Enum.CameraType.Scriptable or not engaged() then
            S.target = nil
            mark.Visible = false
            return
        end
        local p, part = findTarget(cam, center)
        S.target = p
        if not (p and part) then mark.Visible = false return end
        local aimPos = part.Position
        if A.pred > 0 then aimPos = aimPos + part.AssemblyLinearVelocity * A.pred end
        local desired = CFrame.lookAt(cam.CFrame.Position, aimPos)
        local alpha = 1 - (1 - 1 / math.max(A.smooth, 1)) ^ (dt * 60)
        cam.CFrame = cam.CFrame:Lerp(desired, math.clamp(alpha, 0, 1))
        if A.showTarget then
            local v, on = cam:WorldToViewportPoint(part.Position)
            mark.Visible = on
            if on then mark.Position = UDim2.fromOffset(v.X, v.Y) markT.Text = p.DisplayName end
        else
            mark.Visible = false
        end
    end
    pcall(function() RunService:UnbindFromRenderStep("HH_Aim") end)
    RunService:BindToRenderStep("HH_Aim", Enum.RenderPriority.Camera.Value + 2, function(dt) pcall(step, dt) end)
    onCleanup(function() pcall(function() RunService:UnbindFromRenderStep("HH_Aim") end) pcall(function() fovC:Destroy() mark:Destroy() win:Destroy() end) end)

    ---------------------------------------------------------------- input (aim key + capturing a new key)
    local function matches(i)
        if i.UserInputType == Enum.UserInputType.Keyboard then return i.KeyCode.Name == A.bind end
        return i.UserInputType.Name == A.bind
    end
    bind(UIS.InputBegan, function(i, gp)
        if S.capturing then
            local t = i.UserInputType
            if t == Enum.UserInputType.Keyboard or t == Enum.UserInputType.MouseButton1 or t == Enum.UserInputType.MouseButton2 or t == Enum.UserInputType.MouseButton3 then
                S.capturing = false
                if i.KeyCode ~= Enum.KeyCode.Escape then
                    A.bind = t == Enum.UserInputType.Keyboard and i.KeyCode.Name or t.Name
                    save()
                    notify("Aim key set", A.bind == "MouseButton2" and "Right Mouse" or A.bind, 3)
                end
                S.showBind()
            end
            return
        end
        if A.on and matches(i) and not UIS:GetFocusedTextBox() then
            if i.UserInputType == Enum.UserInputType.Keyboard and gp then return end
            S.held = true
            if A.act == 2 then S.toggled = not S.toggled end
        end
    end)
    bind(UIS.InputEnded, function(i) if matches(i) then S.held = false end end)

    ---------------------------------------------------------------- on / off, status, open / close, dragging
    function S.setOn(v)
        A.on = v and true or false
        S.held, S.toggled, S.target = false, false, nil
        if A.on then
            Active.add("aimlock", "Aimlock", function() S.setOn(false) end)
            notify("Aimlock on", A.act == 3 and "Always aiming at the closest target" or ("Aim with: " .. (A.bind == "MouseButton2" and "Right Mouse" or A.bind)), 4)
        else
            Active.remove("aimlock")
            mark.Visible = false fovC.Visible = false
        end
        S.paintMaster()
    end
    local open, minimized, openId = false, false, 0
    local function sizeNow() local v = vp() return math.min(WIN_W, v.X - 16), math.min(WIN_H, v.Y - 70) end
    local function clampPos(x, y)
        local v = vp()
        local w = win.AbsoluteSize.X > 0 and win.AbsoluteSize.X or WIN_W
        return math.clamp(x, 8, math.max(8, v.X - w - 8)), math.clamp(y, 8, math.max(8, v.Y - HEAD_H - 8))
    end
    local function basePos()
        local p = Saved.aimWin
        if type(p) ~= "table" then p = { x = 24, y = 90 } end
        return clampPos(tonumber(p.x) or 24, tonumber(p.y) or 90)
    end
    local function fit() local w, h = sizeNow() win.Size = UDim2.fromOffset(w, minimized and HEAD_H or h) end
    local dragging, dStart, dPos
    head.InputBegan:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
            dragging, dStart = true, i.Position
            dPos = Vector2.new(win.Position.X.Offset, win.Position.Y.Offset)
            tw(win, 0.15, { GroupTransparency = 0.08 })
        end
    end)
    bind(UIS.InputChanged, function(i)
        if dragging and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
            local d = i.Position - dStart
            local x, y = clampPos(dPos.X + d.X, dPos.Y + d.Y)
            win.Position = UDim2.fromOffset(x, y)
        end
    end)
    bind(UIS.InputEnded, function(i)
        if dragging and (i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch) then
            dragging = false
            Saved.aimWin = { x = win.Position.X.Offset, y = win.Position.Y.Offset }
            save()
            tw(win, 0.2, { GroupTransparency = 0 })
        end
    end)
    local function setOpen(v)
        if v == open then return end
        open = v
        openId = openId + 1
        local my = openId
        local x, y = basePos()
        if v then
            fit()
            win.Position = UDim2.fromOffset(x, y + 18)
            win.GroupTransparency = 1
            win.Visible = true
            S.paintMaster()
            tw(win, 0.4, { Position = UDim2.fromOffset(x, y), GroupTransparency = 0 }, Enum.EasingStyle.Quint)
            play("open")
        else
            tw(win, 0.2, { Position = UDim2.fromOffset(x, y + 14), GroupTransparency = 1 }, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
            play("close")
            task.delay(0.22, function() if openId == my and not open then win.Visible = false end end)
        end
    end
    bClose.MouseButton1Click:Connect(function() play("click") setOpen(false) end)
    bMin.MouseButton1Click:Connect(function()
        minimized = not minimized
        local w, h = sizeNow()
        tw(win, 0.3, { Size = UDim2.fromOffset(w, minimized and HEAD_H or h) }, Enum.EasingStyle.Quint)
        tw(minHolder, 0.25, { Rotation = minimized and -90 or 90 })
        play("click")
    end)
    hint(bMin, "Shrink to just the title bar")
    hint(bClose, "Close this window (aimlock keeps running if it's on)")
    function State.aimCmd(a)
        if a == "on" then S.setOn(true) elseif a == "off" then S.setOn(false) else setOpen(not open) end
    end
    bind(RunService.RenderStepped, function()
        if not win.Visible then return end
        local t = tick() * 0.25
        blob.Position = UDim2.new(0.8 + math.cos(t * 0.7) * 0.12, 0, 0.35 + math.sin(t * 1.1) * 0.2, 0)
        statusT = statusT + 1
        if statusT % 8 == 0 then
            if not A.on then sub.Text, sub.TextColor3 = "Off", Theme.Sub
            elseif S.target then sub.Text, sub.TextColor3 = "Locked on " .. S.target.DisplayName, Theme.Accent
            else sub.Text, sub.TextColor3 = (engaged() and "Searching..." or "Ready · waiting for your aim key"), Theme.Text end
        end
    end)
    bind(workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"), function() if open then fit() local x, y = basePos() win.Position = UDim2.fromOffset(x, y) end end)
    S.paintMaster()
end)()

------------------------------------------------------------------ REANIM (!reanim) -- smooth bend-over + hip sway, draggable window with an oval toggle
;(function()
    Saved.reanim = type(Saved.reanim) == "table" and Saved.reanim or {}
    local R = Saved.reanim
    local D = { on = false, bend = 55, speed = 4, width = 22 }
    for k, v in pairs(D) do if R[k] == nil then R[k] = v end end
    local WIN_W, WIN_H, HEAD_H, FOOT_H = 330, 440, 58, 32
    local regN = #Registry
    local S = { amt = 0, t = 0, ch = nil, j = nil }
    local sec = State.WinUI and State.WinUI.sec or section
    local GREEN, GREY = Color3.fromRGB(52, 211, 110), Color3.fromRGB(72, 74, 84)

    ---------------------------------------------------------------- animation engine (smooth ease in/out, restores the pose when off)
    local function grab(ch)
        local j = { list = {} }
        local function reg(m, key)
            if m and m:IsA("Motor6D") then j[key] = { m = m, c0 = m.C0 } j.list[#j.list + 1] = j[key] end
        end
        local hrp = ch:FindFirstChild("HumanoidRootPart")
        local lt, ut = ch:FindFirstChild("LowerTorso"), ch:FindFirstChild("UpperTorso")
        if lt and ut then -- R15
            j.r15 = true
            reg(lt:FindFirstChild("Root"), "root")
            reg(ut:FindFirstChild("Waist"), "waist")
        elseif hrp then -- R6
            reg(hrp:FindFirstChild("RootJoint"), "root")
        end
        if not j.root then return nil end
        return j
    end
    local function restore()
        local j = S.j
        if j then for _, e in ipairs(j.list) do if e.m and e.m.Parent then e.m.C0 = e.c0 end end end
    end
    local function step(dt)
        local ch = LP.Character
        local hum = ch and ch:FindFirstChildOfClass("Humanoid")
        if ch ~= S.ch then restore() S.ch, S.j = ch, nil end
        if ch and not S.j and (R.on or S.amt > 0) then S.j = grab(ch) end
        local target = (R.on and hum and hum.Health > 0) and 1 or 0
        S.amt = S.amt + (target - S.amt) * math.min(1, dt * 4.5) -- ease toward on/off
        if math.abs(S.amt - target) < 0.002 then S.amt = target end
        local j = S.j
        if not j then return end
        if S.amt <= 0 then restore() S.j = nil return end
        S.t = S.t + dt * R.speed
        local e = S.amt * S.amt * (3 - 2 * S.amt) -- smoothstep
        local bend = math.rad(R.bend) * e
        if j.r15 then
            -- the waist bends the upper body forward; hips stay still
            if j.waist and j.waist.m.Parent then j.waist.m.C0 = j.waist.c0 * CFrame.Angles(-bend, 0, 0) end
        else
            if j.root.m.Parent then j.root.m.C0 = CFrame.Angles(-bend * 0.8, 0, 0) * j.root.c0 end
        end
    end
    bind(RunService.RenderStepped, function(dt)
        if R.on or S.amt > 0 then pcall(step, dt) end
    end)
    onCleanup(function() R.on = false pcall(restore) end)

    ---------------------------------------------------------------- window
    local function vp() return Gui.AbsoluteSize end
    local win = new("CanvasGroup", { Name = "ReanimWin", Size = UDim2.fromOffset(WIN_W, WIN_H), BackgroundColor3 = Theme.Bg, GroupTransparency = 1, Visible = false,
        ZIndex = 39, Active = true, Parent = Gui }, { corner(18) })
    new("UIStroke", { Color = Theme.Accent, Thickness = 1.5, Transparency = 0.45, Parent = win })
    onAccent(function(a) local st = win:FindFirstChildOfClass("UIStroke") if st then st.Color = a end end)
    local blob = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Size = UDim2.fromOffset(260, 260), BackgroundColor3 = Theme.Accent, BackgroundTransparency = 0.93, BorderSizePixel = 0, Parent = win },
        { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
    onAccent(function(a) blob.BackgroundColor3 = a end)
    local tint = new("Frame", { Size = UDim2.new(1, 0, 0, 150), BackgroundColor3 = Theme.Accent, BorderSizePixel = 0, Parent = win },
        { new("UIGradient", { Rotation = 90, Transparency = NumberSequence.new(0.8, 1) }) })
    onAccent(function(a) tint.BackgroundColor3 = a end)
    local head = new("Frame", { Size = UDim2.new(1, 0, 0, HEAD_H), BackgroundTransparency = 1, Active = true, Parent = win })
    local badge = new("Frame", { Position = UDim2.fromOffset(14, 13), Size = UDim2.fromOffset(34, 34), BackgroundColor3 = Theme.Accent, Parent = head }, {
        corner(10), new("UIGradient", { Rotation = 45, Color = ColorSequence.new(Color3.new(1, 1, 1), Color3.fromRGB(150, 150, 160)) }) })
    onAccent(function(a) badge.BackgroundColor3 = a end)
    local bic = makeIcon("target", badge, 18, Color3.new(1, 1, 1)) bic.Position = UDim2.fromScale(0.5, 0.5)
    label(head, "Reanimate", 17, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(58, 11), Size = UDim2.new(1, -150, 0, 20) })
    local sub = label(head, "Off", 11, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(58, 32), Size = UDim2.new(1, -150, 0, 14) })
    local function hbtn(xo, iconName)
        local b = new("TextButton", { Text = "", AutoButtonColor = false, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, xo, 0.5, 0), Size = UDim2.fromOffset(30, 30),
            BackgroundColor3 = Theme.Card2, BackgroundTransparency = 0.35, Parent = head }, { corner(9) })
        local sc = new("UIScale", { Parent = b })
        local ic = makeIcon(iconName, b, 13, Theme.Sub) ic.Position = UDim2.fromScale(0.5, 0.5)
        b.MouseEnter:Connect(function() play("hover") tw(b, 0.15, { BackgroundTransparency = 0 }) tw(sc, 0.2, { Scale = 1.07 }, Enum.EasingStyle.Back) end)
        b.MouseLeave:Connect(function() tw(b, 0.2, { BackgroundTransparency = 0.35 }) tw(sc, 0.2, { Scale = 1 }) end)
        b.MouseButton1Down:Connect(function() tw(sc, 0.08, { Scale = 0.92 }) end)
        return b, ic
    end
    local bClose = hbtn(-12, "close")
    local bMin, minHolder = hbtn(-48, "chev")
    minHolder.Rotation = 90
    new("Frame", { Position = UDim2.new(0, 14, 0, HEAD_H - 1), Size = UDim2.new(1, -28, 0, 1), BackgroundColor3 = Theme.Accent, BackgroundTransparency = 0.6, BorderSizePixel = 0, Parent = win },
        { new("UIGradient", { Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(0.5, 0.2), NumberSequenceKeypoint.new(1, 1) }) }) })
    local body = new("ScrollingFrame", { Position = UDim2.fromOffset(0, HEAD_H), Size = UDim2.new(1, 0, 1, -HEAD_H - FOOT_H), BackgroundTransparency = 1, BorderSizePixel = 0,
        ScrollBarThickness = 3, ScrollBarImageColor3 = Theme.Stroke, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y,
        ScrollingDirection = Enum.ScrollingDirection.Y, Parent = win }, {
        new("UIListLayout", { Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder }),
        new("UIPadding", { PaddingLeft = UDim.new(0, 14), PaddingRight = UDim.new(0, 14), PaddingTop = UDim.new(0, 8), PaddingBottom = UDim.new(0, 14) }) })
    local foot = new("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 0, 1, 0), Size = UDim2.new(1, 0, 0, FOOT_H), BackgroundColor3 = Theme.Bar, BackgroundTransparency = 0.2,
        BorderSizePixel = 0, Parent = win })
    new("Frame", { Size = UDim2.new(1, 0, 0, 1), BackgroundColor3 = Theme.Stroke, BackgroundTransparency = 0.3, BorderSizePixel = 0, Parent = foot })
    local DEF_HINT = "Hover a setting to see what it does"
    local hintL = label(foot, DEF_HINT, 11, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(14, 0), Size = UDim2.new(1, -28, 1, 0), TextTruncate = Enum.TextTruncate.AtEnd })
    local function hint(obj, text)
        obj.MouseEnter:Connect(function() hintL.Text = text hintL.TextColor3 = Theme.Text end)
        obj.MouseLeave:Connect(function() hintL.Text = DEF_HINT hintL.TextColor3 = Theme.Sub end)
    end
    local function lastCard()
        local best, bo = nil, -1
        for _, c in ipairs(body:GetChildren()) do if c:IsA("GuiObject") and c.LayoutOrder > bo then best, bo = c, c.LayoutOrder end end
        return best
    end
    local function tip(text) local c = lastCard() if c then hint(c, text) end end

    ---------------------------------------------------------------- master oval toggle (grey when off, green when on)
    do
        local c = card(body, 78)
        c.ClipsDescendants = true
        label(c, "Reanimate", 16, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(16, 15), Size = UDim2.new(1, -120, 0, 22) })
        local t2 = label(c, "Tap the oval to turn on", 12, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(16, 40), Size = UDim2.new(1, -120, 0, 16) })
        local oval = new("Frame", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -16, 0.5, 0), Size = UDim2.fromOffset(64, 32), BackgroundColor3 = GREY, Parent = c }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        new("UIStroke", { Color = Color3.new(1, 1, 1), Transparency = 0.85, Thickness = 1, Parent = oval })
        local knob = new("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 4, 0.5, 0), Size = UDim2.fromOffset(24, 24), BackgroundColor3 = Color3.fromRGB(235, 236, 240), Parent = oval },
            { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        function S.paint()
            tw(oval, 0.28, { BackgroundColor3 = R.on and GREEN or GREY })
            tw(knob, 0.32, { Position = R.on and UDim2.new(1, -28, 0.5, 0) or UDim2.new(0, 4, 0.5, 0) }, Enum.EasingStyle.Back)
            t2.Text = R.on and "Bending over" or "Tap the oval to turn on"
        end
        hoverable(c)
        c.MouseButton1Click:Connect(function()
            play(R.on and "off" or "on") press(c)
            S.setOn(not R.on)
        end)
        hint(c, "Smoothly bends you over")
    end
    sec(body, "KEYFRAMES")
    button(body, "Keyframes", "Paste keyframe code, name it, bind keys and speeds", function() if State.kfOpen then State.kfOpen() else notify("Keyframes didn't load") end end, "music") tip("Opens the keyframe window: your own animations on keybinds, with speed presets")
    sec(body, "TUNING")
    slider(body, "Bend Angle", 10, 90, R.bend, 1, "°", function(v) R.bend = v save() end) tip("How far you lean forward")
    new("Frame", { Size = UDim2.new(1, 0, 0, 4), BackgroundTransparency = 1, LayoutOrder = nextO(), Parent = body })
    for i = #Registry, regN + 1, -1 do Registry[i] = nil end

    ---------------------------------------------------------------- on / off, open / close, dragging
    function S.setOn(v)
        R.on = v and true or false
        S.t = 0
        save()
        if R.on then
            Active.add("reanim", "Reanimate", function() S.setOn(false) end)
            notify("Reanimate on", "Smooth bend over", 3)
        else
            Active.remove("reanim")
        end
        S.paint()
    end
    local open, minimized, openId = false, false, 0
    local function sizeNow() local v = vp() return math.min(WIN_W, v.X - 16), math.min(WIN_H, v.Y - 70) end
    local function clampPos(x, y)
        local v = vp()
        local w = win.AbsoluteSize.X > 0 and win.AbsoluteSize.X or WIN_W
        return math.clamp(x, 8, math.max(8, v.X - w - 8)), math.clamp(y, 8, math.max(8, v.Y - HEAD_H - 8))
    end
    local function basePos()
        local p = R.win
        if type(p) ~= "table" then p = { x = 24, y = 160 } end
        return clampPos(tonumber(p.x) or 24, tonumber(p.y) or 160)
    end
    local function fit() local w, h = sizeNow() win.Size = UDim2.fromOffset(w, minimized and HEAD_H or h) end
    local dragging, dStart, dPos
    head.InputBegan:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
            dragging, dStart = true, i.Position
            dPos = Vector2.new(win.Position.X.Offset, win.Position.Y.Offset)
            tw(win, 0.15, { GroupTransparency = 0.08 })
        end
    end)
    bind(UIS.InputChanged, function(i)
        if dragging and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
            local d = i.Position - dStart
            local x, y = clampPos(dPos.X + d.X, dPos.Y + d.Y)
            win.Position = UDim2.fromOffset(x, y)
        end
    end)
    bind(UIS.InputEnded, function(i)
        if dragging and (i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch) then
            dragging = false
            R.win = { x = win.Position.X.Offset, y = win.Position.Y.Offset }
            save()
            tw(win, 0.2, { GroupTransparency = 0 })
        end
    end)
    local function setOpen(v)
        if v == open then return end
        open = v
        openId = openId + 1
        local my = openId
        local x, y = basePos()
        if v then
            fit()
            win.Position = UDim2.fromOffset(x, y + 18)
            win.GroupTransparency = 1
            win.Visible = true
            S.paint()
            tw(win, 0.4, { Position = UDim2.fromOffset(x, y), GroupTransparency = 0 }, Enum.EasingStyle.Quint)
            play("open")
        else
            tw(win, 0.2, { Position = UDim2.fromOffset(x, y + 14), GroupTransparency = 1 }, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
            play("close")
            task.delay(0.22, function() if openId == my and not open then win.Visible = false end end)
        end
    end
    bClose.MouseButton1Click:Connect(function() play("click") setOpen(false) end)
    bMin.MouseButton1Click:Connect(function()
        minimized = not minimized
        local w, h = sizeNow()
        tw(win, 0.3, { Size = UDim2.fromOffset(w, minimized and HEAD_H or h) }, Enum.EasingStyle.Quint)
        tw(minHolder, 0.25, { Rotation = minimized and -90 or 90 })
        play("click")
    end)
    hint(bMin, "Shrink to just the title bar")
    hint(bClose, "Close this window (the animation keeps running if it's on)")
    -- !reanim: on / off / menu, or no argument = open the window (first time) / toggle (when it's already open)
    function State.reanimCmd(a)
        if a == "on" then S.setOn(true) elseif a == "off" then S.setOn(false)
        elseif a == "menu" or a == "ui" or a == "window" then setOpen(not open)
        elseif a == "keyframes" or a == "keyframe" or a == "kf" then if State.kfOpen then State.kfOpen() end
        elseif not open then setOpen(true) S.setOn(true)
        else S.setOn(not R.on) end
    end
    onCleanup(function() pcall(function() win:Destroy() end) end)
    local st = 0
    bind(RunService.RenderStepped, function()
        if not win.Visible then return end
        local t = tick() * 0.25
        blob.Position = UDim2.new(0.8 + math.cos(t * 0.7) * 0.12, 0, 0.35 + math.sin(t * 1.1) * 0.2, 0)
        st = st + 1
        if st % 8 == 0 then sub.Text, sub.TextColor3 = R.on and "Running" or "Off", R.on and GREEN or Theme.Sub end
    end)
    bind(workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"), function() if open then fit() local x, y = basePos() win.Position = UDim2.fromOffset(x, y) end end)
    S.paint()
    if R.on then R.on = false S.setOn(true) end -- saved state: resume if it was on last time
end)()

------------------------------------------------------------------ REANIM KEYFRAMES -- paste keyframe code / animation id, name it, bind a key, speed presets with binds
;(function()
    Saved.reanimKF = type(Saved.reanimKF) == "table" and Saved.reanimKF or {}
    local K = Saved.reanimKF
    K.list = type(K.list) == "table" and K.list or {}
    if type(K.speeds) ~= "table" or #K.speeds ~= 8 then K.speeds = { 1, 1.5, 2, 3, 5, 7, 8, 10 } end
    K.keys = type(K.keys) == "table" and K.keys or {} -- speed binds, by string index "1".."8"
    if type(K.speed) ~= "number" then K.speed = 1 end
    if K.loop == nil then K.loop = true end
    local WIN_W, WIN_H, HEAD_H, FOOT_H = 360, 580, 58, 32
    local sec = State.WinUI and State.WinUI.sec or section
    local regN = #Registry
    local S = { track = nil, id = nil, animate = nil, cap = nil, token = 0, cache = {} }
    local GREEN = Color3.fromRGB(52, 211, 110)
    local SPEED_MIN, SPEED_MAX = 0.1, 100

    ---------------------------------------------------------------- small helpers
    local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end
    local function fmtN(v) return tostring(math.floor(v * 100 + 0.5) / 100) end
    local function keyNice(n)
        if not n then return nil end
        return n == "MouseButton2" and "Right Mouse" or n == "MouseButton3" and "Middle Mouse" or n
    end

    ---------------------------------------------------------------- keyframe code -> KeyframeSequence (accepts the XML you get from copying a KeyframeSequence in Studio)
    local function parseXml(s)
        s = s:gsub("<!%[CDATA%[(.-)%]%]>", "%1")
        local root = { children = {}, text = "", attrs = "" }
        local stack, pos = { root }, 1
        while true do
            local a, b, cl, tag, attrs = s:find("<(/?)([%a_][%w_%.]*)([^>]*)>", pos)
            if not a then break end
            local top = stack[#stack]
            if cl == "" then
                local node = { tag = tag, attrs = attrs, children = {}, text = "" }
                top.children[#top.children + 1] = node
                if attrs:sub(-1) ~= "/" then stack[#stack + 1] = node end
            else
                top.text = s:sub(pos, a - 1)
                if #stack > 1 then stack[#stack] = nil end
            end
            pos = b + 1
        end
        return root
    end
    local function attr(n, k) return n.attrs:match(k .. '="([^"]*)"') end
    local function propsOf(item)
        local p = {}
        for _, c in ipairs(item.children) do
            if c.tag == "Properties" then
                for _, q in ipairs(c.children) do local nm = attr(q, "name") if nm then p[nm] = q end end
            end
        end
        return p
    end
    local function cframeOf(node)
        local v = {}
        for _, c in ipairs(node.children) do v[c.tag] = tonumber(c.text) or 0 end
        return CFrame.new(v.X or 0, v.Y or 0, v.Z or 0, v.R00 or 1, v.R01 or 0, v.R02 or 0, v.R10 or 0, v.R11 or 1, v.R12 or 0, v.R20 or 0, v.R21 or 0, v.R22 or 1)
    end
    local function enumByValue(e, n)
        for _, it in ipairs(e:GetEnumItems()) do if it.Value == n then return it end end
    end
    local function buildPose(item, parent)
        local p = propsOf(item)
        local pose = Instance.new("Pose")
        pose.Name = p.Name and trim(p.Name.text) or "Pose"
        if p.CFrame then pose.CFrame = cframeOf(p.CFrame) end
        if p.Weight then pose.Weight = tonumber(p.Weight.text) or 1 end
        pcall(function() if p.EasingStyle then pose.EasingStyle = enumByValue(Enum.PoseEasingStyle, tonumber(p.EasingStyle.text)) or pose.EasingStyle end end)
        pcall(function() if p.EasingDirection then pose.EasingDirection = enumByValue(Enum.PoseEasingDirection, tonumber(p.EasingDirection.text)) or pose.EasingDirection end end)
        pose.Parent = parent
        for _, c in ipairs(item.children) do
            if c.tag == "Item" and attr(c, "class") == "Pose" then buildPose(c, pose) end
        end
    end
    local function findClass(node, cls)
        for _, c in ipairs(node.children) do
            if c.tag == "Item" and attr(c, "class") == cls then return c end
            local r = findClass(c, cls)
            if r then return r end
        end
    end
    local function ksFromXml(xml)
        local tree = parseXml(xml)
        local item = findClass(tree, "KeyframeSequence")
        if not item then error("no KeyframeSequence found in that code") end
        local p = propsOf(item)
        local ks = Instance.new("KeyframeSequence")
        ks.Name = "HH_KF"
        pcall(function() if p.Loop then ks.Loop = trim(p.Loop.text) == "true" end end)
        pcall(function() if p.Priority then ks.Priority = enumByValue(Enum.AnimationPriority, tonumber(p.Priority.text)) or ks.Priority end end)
        local n = 0
        for _, c in ipairs(item.children) do
            if c.tag == "Item" and attr(c, "class") == "Keyframe" then
                local kp = propsOf(c)
                local kf = Instance.new("Keyframe")
                kf.Time = kp.Time and tonumber(kp.Time.text) or 0
                for _, pc in ipairs(c.children) do
                    if pc.tag == "Item" and attr(pc, "class") == "Pose" then buildPose(pc, kf) end
                end
                kf.Parent = ks
                n = n + 1
            end
        end
        if n == 0 then error("that KeyframeSequence has no keyframes") end
        return ks
    end
    local function registerKs(ks)
        return game:GetService("KeyframeSequenceProvider"):RegisterKeyframeSequence(ks)
    end
    -- code -> animation id string (cached). Throws a readable error when the code can't be understood.
    local function resolveId(code)
        if S.cache[code] then return S.cache[code] end
        local id
        if code:find("<roblox", 1, true) or code:find("<Item", 1, true) then
            id = registerKs(ksFromXml(code))
        else
            local n = code:match("%d%d%d+")
            if not n then error("couldn't find an animation id or keyframe data") end
            id = "rbxassetid://" .. n
        end
        S.cache[code] = id
        return id
    end

    ---------------------------------------------------------------- playback (stops your normal animations while a keyframe plays, e.g. R15 / Rthro walk cycles)
    local paintList, paintSpeed
    local function stopCur()
        local t, an = S.track, S.animate
        S.track, S.id, S.animate = nil, nil, nil
        S.token = S.token + 1
        if t then pcall(function() t:Stop(0.15) end) end
        if an and an.Parent then pcall(function() an.Disabled = false end) end
        if paintList then paintList() end
    end
    local function playEntry(e)
        local ch = LP.Character
        local hum = ch and ch:FindFirstChildOfClass("Humanoid")
        if not hum or hum.Health <= 0 then notify("Keyframe", "You need a living character first", 3) return end
        if S.id then stopCur() end
        S.token = S.token + 1
        local my = S.token
        task.spawn(function()
            local animator = hum:FindFirstChildOfClass("Animator") or new("Animator", { Parent = hum })
            local ok, id = pcall(resolveId, e.code)
            if not ok then notify("Keyframe failed", tostring(id):gsub("^.-:%d+: ", ""):sub(1, 90), 5) return end
            local function load(aid)
                local a = Instance.new("Animation")
                a.AnimationId = aid
                return animator:LoadAnimation(a)
            end
            local okT, track = pcall(load, id)
            if not okT then notify("Keyframe failed", "Couldn't load that animation", 4) return end
            -- asset ids that are plain keyframe sequences: wait for the length, then fall back to GetObjects
            local t0 = tick()
            while track.Length <= 0 and tick() - t0 < 1.2 do task.wait(0.05) end
            if track.Length <= 0 and id:find("^rbxassetid://") then
                local okO, objs = pcall(function() return game:GetObjects(id) end)
                local ks = okO and objs and objs[1]
                if ks and ks:IsA("KeyframeSequence") then
                    local okR, rid = pcall(registerKs, ks)
                    if okR then S.cache[e.code] = rid okT, track = pcall(load, rid) end
                end
            end
            if S.token ~= my or not okT or not track then return end
            if track.Length <= 0 then notify("Keyframe failed", "That animation didn't load (is the id public?)", 5) return end
            local an = ch:FindFirstChild("Animate")
            if an and (an:IsA("LocalScript") or an:IsA("Script")) and not an.Disabled then an.Disabled = true S.animate = an end
            for _, tr in ipairs(animator:GetPlayingAnimationTracks()) do pcall(function() tr:Stop(0.1) end) end
            track.Priority = Enum.AnimationPriority.Action4
            track.Looped = K.loop and true or false
            S.track, S.id = track, e
            track:Play(0.15, 1, K.speed)
            track.Stopped:Connect(function() if S.track == track then stopCur() end end)
            paintList()
        end)
    end
    local function toggleEntry(e)
        if S.id == e then stopCur() play("off") else play("on") playEntry(e) end
    end
    local function setSpeed(v, fromSlider)
        v = math.clamp(tonumber(v) or 1, SPEED_MIN, SPEED_MAX)
        K.speed = v
        if S.track then pcall(function() S.track:AdjustSpeed(v) end) end
        save()
        if paintSpeed then paintSpeed(fromSlider) end
    end
    -- keep every other animation off while ours plays (other scripts, tools, emotes)
    bind(RunService.Heartbeat, function()
        local t = S.track
        if not t then return end
        local hum = LP.Character and LP.Character:FindFirstChildOfClass("Humanoid")
        local animator = hum and hum:FindFirstChildOfClass("Animator")
        if not animator then return end
        for _, tr in ipairs(animator:GetPlayingAnimationTracks()) do
            if tr ~= t then pcall(function() tr:Stop(0.1) end) end
        end
    end)
    bind(LP.CharacterAdded, function() S.track, S.id, S.animate = nil, nil, nil S.token = S.token + 1 if paintList then paintList() end end)
    onCleanup(function() pcall(stopCur) end)

    ---------------------------------------------------------------- window
    local function vp() return Gui.AbsoluteSize end
    local win = new("CanvasGroup", { Name = "ReanimKFWin", Size = UDim2.fromOffset(WIN_W, WIN_H), BackgroundColor3 = Theme.Bg, GroupTransparency = 1, Visible = false,
        ZIndex = 40, Active = true, Parent = Gui }, { corner(18) })
    new("UIStroke", { Color = Theme.Accent, Thickness = 1.5, Transparency = 0.45, Parent = win })
    onAccent(function(a) local st = win:FindFirstChildOfClass("UIStroke") if st then st.Color = a end end)
    local blob = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Size = UDim2.fromOffset(260, 260), BackgroundColor3 = Theme.Accent, BackgroundTransparency = 0.93, BorderSizePixel = 0, Parent = win },
        { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
    onAccent(function(a) blob.BackgroundColor3 = a end)
    local tint = new("Frame", { Size = UDim2.new(1, 0, 0, 150), BackgroundColor3 = Theme.Accent, BorderSizePixel = 0, Parent = win },
        { new("UIGradient", { Rotation = 90, Transparency = NumberSequence.new(0.8, 1) }) })
    onAccent(function(a) tint.BackgroundColor3 = a end)
    local head = new("Frame", { Size = UDim2.new(1, 0, 0, HEAD_H), BackgroundTransparency = 1, Active = true, Parent = win })
    local badge = new("Frame", { Position = UDim2.fromOffset(14, 13), Size = UDim2.fromOffset(34, 34), BackgroundColor3 = Theme.Accent, Parent = head }, {
        corner(10), new("UIGradient", { Rotation = 45, Color = ColorSequence.new(Color3.new(1, 1, 1), Color3.fromRGB(150, 150, 160)) }) })
    onAccent(function(a) badge.BackgroundColor3 = a end)
    local bic = makeIcon("music", badge, 18, Color3.new(1, 1, 1)) bic.Position = UDim2.fromScale(0.5, 0.5)
    label(head, "Keyframes", 17, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(58, 11), Size = UDim2.new(1, -150, 0, 20) })
    local sub = label(head, "Idle", 11, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(58, 32), Size = UDim2.new(1, -150, 0, 14) })
    local function hbtn(xo, iconName)
        local b = new("TextButton", { Text = "", AutoButtonColor = false, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, xo, 0.5, 0), Size = UDim2.fromOffset(30, 30),
            BackgroundColor3 = Theme.Card2, BackgroundTransparency = 0.35, Parent = head }, { corner(9) })
        local sc = new("UIScale", { Parent = b })
        local ic = makeIcon(iconName, b, 13, Theme.Sub) ic.Position = UDim2.fromScale(0.5, 0.5)
        b.MouseEnter:Connect(function() play("hover") tw(b, 0.15, { BackgroundTransparency = 0 }) tw(sc, 0.2, { Scale = 1.07 }, Enum.EasingStyle.Back) end)
        b.MouseLeave:Connect(function() tw(b, 0.2, { BackgroundTransparency = 0.35 }) tw(sc, 0.2, { Scale = 1 }) end)
        b.MouseButton1Down:Connect(function() tw(sc, 0.08, { Scale = 0.92 }) end)
        return b, ic
    end
    local bClose = hbtn(-12, "close")
    local bMin, minHolder = hbtn(-48, "chev")
    minHolder.Rotation = 90
    new("Frame", { Position = UDim2.new(0, 14, 0, HEAD_H - 1), Size = UDim2.new(1, -28, 0, 1), BackgroundColor3 = Theme.Accent, BackgroundTransparency = 0.6, BorderSizePixel = 0, Parent = win },
        { new("UIGradient", { Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(0.5, 0.2), NumberSequenceKeypoint.new(1, 1) }) }) })
    local body = new("ScrollingFrame", { Position = UDim2.fromOffset(0, HEAD_H), Size = UDim2.new(1, 0, 1, -HEAD_H - FOOT_H), BackgroundTransparency = 1, BorderSizePixel = 0,
        ScrollBarThickness = 3, ScrollBarImageColor3 = Theme.Stroke, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y,
        ScrollingDirection = Enum.ScrollingDirection.Y, Parent = win }, {
        new("UIListLayout", { Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder }),
        new("UIPadding", { PaddingLeft = UDim.new(0, 14), PaddingRight = UDim.new(0, 14), PaddingTop = UDim.new(0, 8), PaddingBottom = UDim.new(0, 14) }) })
    local foot = new("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 0, 1, 0), Size = UDim2.new(1, 0, 0, FOOT_H), BackgroundColor3 = Theme.Bar, BackgroundTransparency = 0.2,
        BorderSizePixel = 0, Parent = win })
    new("Frame", { Size = UDim2.new(1, 0, 0, 1), BackgroundColor3 = Theme.Stroke, BackgroundTransparency = 0.3, BorderSizePixel = 0, Parent = foot })
    local DEF_HINT = "Hover a setting to see what it does"
    local hintL = label(foot, DEF_HINT, 11, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(14, 0), Size = UDim2.new(1, -28, 1, 0), TextTruncate = Enum.TextTruncate.AtEnd })
    local function hint(obj, text)
        obj.MouseEnter:Connect(function() hintL.Text = text hintL.TextColor3 = Theme.Text end)
        obj.MouseLeave:Connect(function() hintL.Text = DEF_HINT hintL.TextColor3 = Theme.Sub end)
    end
    local function pad(p) return new("UIPadding", { PaddingLeft = UDim.new(0, p), PaddingRight = UDim.new(0, p), PaddingTop = UDim.new(0, 4), PaddingBottom = UDim.new(0, 4) }) end
    local function pill(parent, text, x, y, w, h, color, tcol)
        local b = new("TextButton", { Text = text, AutoButtonColor = false, Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(w, h), BackgroundColor3 = color or Theme.Card2,
            TextColor3 = tcol or Theme.Text, TextSize = 12, Font = Enum.Font.GothamBold, Parent = parent }, { corner(8) })
        local base = color or Theme.Card2
        b.MouseEnter:Connect(function() play("hover") tw(b, 0.15, { BackgroundTransparency = 0.15 }) end)
        b.MouseLeave:Connect(function() tw(b, 0.2, { BackgroundTransparency = 0 }) end)
        return b
    end

    ---------------------------------------------------------------- key capture (click a "Bind key" button, then press a key)
    local function capture(btn, current, onSet, refresh)
        if S.cap then local old = S.cap S.cap = nil if old.refresh then old.refresh() end end
        S.cap = { onSet = onSet, refresh = refresh }
        btn.Text = "Press a key...  (Esc cancel · Backspace clear)"
        notify("Press a key to bind", "Esc cancels · Backspace clears the bind", 4)
    end
    local function bindButton(parent, x, y, w, getKey, setKey)
        local b = pill(parent, "", x, y, w, 22, Theme.Card2, Theme.Accent)
        b.TextSize = 11
        onAccent(function(a) if not S.cap then b.TextColor3 = a end end)
        local function refresh() b.Text = getKey() and ("Key: " .. keyNice(getKey()) .. "  ·  click to change") or "Bind key" end
        refresh()
        b.MouseButton1Click:Connect(function()
            play("click")
            capture(b, getKey(), function(k) setKey(k) refresh() end, refresh)
        end)
        return b, refresh
    end

    ---------------------------------------------------------------- add a keyframe
    local listHolder, speedRows
    do
        local c = new("Frame", { Size = UDim2.new(1, 0, 0, 176), BackgroundColor3 = Theme.Card, LayoutOrder = nextO(), Parent = body }, { corner(12), stroke(Theme.Stroke, 1, 0.35) })
        label(c, "Paste keyframe code or animation ID", 12, Theme.Sub, Enum.Font.GothamBold, { Position = UDim2.fromOffset(14, 10), Size = UDim2.new(1, -28, 0, 14) })
        local codeBox = new("TextBox", { Position = UDim2.fromOffset(12, 30), Size = UDim2.new(1, -24, 0, 66), BackgroundColor3 = Theme.Card2, ClearTextOnFocus = false, MultiLine = true,
            TextWrapped = true, TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top, Font = Enum.Font.Gotham, TextSize = 12, Text = "",
            PlaceholderText = "Ctrl+V the KeyframeSequence code (or an animation ID like rbxassetid://123456)", TextColor3 = Theme.Text, PlaceholderColor3 = Theme.Sub,
            ClipsDescendants = true, Parent = c }, { corner(8), pad(8) })
        local nameBox = new("TextBox", { Position = UDim2.fromOffset(12, 104), Size = UDim2.new(1, -24, 0, 28), BackgroundColor3 = Theme.Card2, ClearTextOnFocus = false,
            TextXAlignment = Enum.TextXAlignment.Left, Font = Enum.Font.GothamMedium, TextSize = 13, Text = "", PlaceholderText = "Name this keyframe",
            TextColor3 = Theme.Text, PlaceholderColor3 = Theme.Sub, ClipsDescendants = true, Parent = c }, { corner(8), pad(8) })
        local add = pill(c, "Add keyframe", 12, 140, 0, 28, Theme.Accent, Color3.new(1, 1, 1))
        add.Size = UDim2.new(1, -24, 0, 28)
        add.TextSize = 13
        onAccent(function(a) add.BackgroundColor3 = a end)
        add.MouseButton1Click:Connect(function()
            play("click") press(add)
            local code, name = trim(codeBox.Text), trim(nameBox.Text)
            if code == "" then notify("Nothing to add", "Paste the keyframe code first", 3) return end
            local ok, err = pcall(resolveId, code)
            if not ok then notify("Couldn't read that code", tostring(err):gsub("^.-:%d+: ", ""):sub(1, 90), 5) return end
            if name == "" then name = "Keyframe " .. (#K.list + 1) end
            K.list[#K.list + 1] = { name = name, code = code }
            save()
            codeBox.Text, nameBox.Text = "", ""
            paintList()
            notify("Keyframe added", name .. " · bind a key below", 3)
        end)
        hint(c, "Paste the code, name it, press Add. It joins your list below")
    end
    sec(body, "YOUR KEYFRAMES")
    listHolder = new("Frame", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, LayoutOrder = nextO(), Parent = body }, {
        new("UIListLayout", { Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder }) })
    toggle({ parent = body, text = "Loop Animation", desc = "Repeat until you stop it", default = K.loop, silentDefault = true,
        cb = function(v) K.loop = v and true or false if S.track then pcall(function() S.track.Looped = K.loop end) end save() end })

    function paintList()
        for _, ch in ipairs(listHolder:GetChildren()) do if ch:IsA("GuiObject") then ch:Destroy() end end
        if #K.list == 0 then
            local e = new("Frame", { Size = UDim2.new(1, 0, 0, 44), BackgroundColor3 = Theme.Card, LayoutOrder = 1, Parent = listHolder }, { corner(12), stroke(Theme.Stroke, 1, 0.5) })
            label(e, "No keyframes yet. Paste one above to start.", 12, Theme.Sub, Enum.Font.GothamMedium, { Size = UDim2.fromScale(1, 1), Position = UDim2.fromOffset(14, 0) })
        end
        for idx, e in ipairs(K.list) do
            local playing = S.id == e
            local c = new("Frame", { Size = UDim2.new(1, 0, 0, 72), BackgroundColor3 = Theme.Card, LayoutOrder = idx, Parent = listHolder },
                { corner(12), new("UIStroke", { Color = playing and GREEN or Theme.Stroke, Thickness = playing and 1.5 or 1, Transparency = playing and 0.1 or 0.35 }) })
            label(c, e.name, 14, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(14, 9), Size = UDim2.new(1, -108, 0, 18), TextTruncate = Enum.TextTruncate.AtEnd })
            local isXml = e.code:find("<", 1, true) ~= nil
            label(c, playing and "Playing" or (isXml and "Keyframe sequence" or ("Animation " .. (e.code:match("%d%d%d+") or "?"))), 11,
                playing and GREEN or Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(14, 27), Size = UDim2.new(1, -108, 0, 14), TextTruncate = Enum.TextTruncate.AtEnd })
            local pb = pill(c, playing and "■" or "▶", 0, 0, 30, 30, playing and GREEN or Theme.Card2, playing and Color3.new(1, 1, 1) or Theme.Text)
            pb.AnchorPoint, pb.Position, pb.TextSize = Vector2.new(1, 0), UDim2.new(1, -48, 0, 9), 13
            pb.MouseButton1Click:Connect(function() toggleEntry(e) end)
            hint(pb, "Play or stop this keyframe (stops your normal animations while it plays)")
            local db = pill(c, "✕", 0, 0, 30, 30, Theme.Card2, Color3.fromRGB(255, 110, 120))
            db.AnchorPoint, db.Position = Vector2.new(1, 0), UDim2.new(1, -12, 0, 9)
            db.MouseButton1Click:Connect(function()
                play("click")
                if S.id == e then stopCur() end
                table.remove(K.list, idx) save() paintList()
            end)
            hint(db, "Remove this keyframe from your list")
            local bb = bindButton(c, 12, 44, 336 - 24 - 0, function() return e.key end, function(k) e.key = k save() end)
            bb.Size = UDim2.new(1, -24, 0, 22)
            hint(bb, "Click, then press a key. Pressing it in game toggles this keyframe")
        end
    end

    ---------------------------------------------------------------- speed
    sec(body, "SPEED")
    local speedSlider = slider(body, "Playback Speed", SPEED_MIN, SPEED_MAX, K.speed, 0.1, "x", function(v) setSpeed(v, true) end,
        function(v) return fmtN(v) .. "x" end)
    speedRows = {}
    for i = 1, 8 do
        local c = new("Frame", { Size = UDim2.new(1, 0, 0, 78), BackgroundColor3 = Theme.Card, LayoutOrder = nextO(), Parent = body },
            { corner(12), new("UIStroke", { Color = Theme.Stroke, Thickness = 1, Transparency = 0.35 }) })
        local tb = new("TextBox", { Position = UDim2.fromOffset(12, 9), Size = UDim2.fromOffset(92, 30), BackgroundColor3 = Theme.Card2, ClearTextOnFocus = false,
            TextXAlignment = Enum.TextXAlignment.Center, Font = Enum.Font.GothamBold, TextSize = 15, Text = fmtN(K.speeds[i]) .. "x",
            TextColor3 = Theme.Text, Parent = c }, { corner(8) })
        local use = pill(c, "Use speed", 112, 9, 86, 30, Theme.Card2, Theme.Text)
        local state = label(c, "", 11, Theme.Sub, Enum.Font.GothamMedium, { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -14, 0, 9), Size = UDim2.fromOffset(120, 30),
            TextXAlignment = Enum.TextXAlignment.Right })
        tb.Focused:Connect(function() tb.Text = fmtN(K.speeds[i]) end)
        tb.FocusLost:Connect(function()
            local v = tonumber((tb.Text:gsub("[^%d%.]", "")))
            if v then K.speeds[i] = math.clamp(math.floor(v * 100 + 0.5) / 100, SPEED_MIN, SPEED_MAX) save() end
            tb.Text = fmtN(K.speeds[i]) .. "x"
            if paintSpeed then paintSpeed() end
        end)
        use.MouseButton1Click:Connect(function() play("click") setSpeed(K.speeds[i]) end)
        local bb = bindButton(c, 12, 46, 0, function() return K.keys[tostring(i)] end, function(k) K.keys[tostring(i)] = k save() end)
        bb.Size = UDim2.new(1, -24, 0, 24)
        hint(tb, "Click the number to edit it. Any value from 0.1 to 100, like 1.25")
        hint(use, "Switch to this speed now")
        hint(bb, "Click, then press a key. Pressing it in game jumps to this speed")
        speedRows[i] = { card = c, state = state }
    end
    function paintSpeed(fromSlider)
        for i, r in ipairs(speedRows) do
            local on = math.abs(K.speed - K.speeds[i]) < 0.0001
            r.state.Text = on and "● Active" or ""
            r.state.TextColor3 = GREEN
            local st = r.card:FindFirstChildOfClass("UIStroke")
            if st then st.Color = on and GREEN or Theme.Stroke st.Transparency = on and 0.15 or 0.35 st.Thickness = on and 1.5 or 1 end
        end
        if not fromSlider and speedSlider then speedSlider:Set(K.speed, false) end
    end
    new("Frame", { Size = UDim2.new(1, 0, 0, 4), BackgroundTransparency = 1, LayoutOrder = nextO(), Parent = body })
    for i = #Registry, regN + 1, -1 do Registry[i] = nil end
    paintList()
    paintSpeed()

    ---------------------------------------------------------------- input: bind capture + keyframe / speed keys
    local function nameOf(i)
        if i.UserInputType == Enum.UserInputType.Keyboard then return i.KeyCode.Name end
        if i.UserInputType == Enum.UserInputType.MouseButton2 or i.UserInputType == Enum.UserInputType.MouseButton3 then return i.UserInputType.Name end
    end
    bind(UIS.InputBegan, function(i, gp)
        if S.cap then
            local n = nameOf(i)
            if not n then return end
            local cap = S.cap
            S.cap = nil
            if n == "Escape" then if cap.refresh then cap.refresh() end return end
            if n == "Backspace" or n == "Delete" then cap.onSet(nil) notify("Bind cleared", "", 2) return end
            cap.onSet(n)
            notify("Key bound", keyNice(n), 2)
            return
        end
        if gp or UIS:GetFocusedTextBox() then return end
        local n = nameOf(i)
        if not n then return end
        for _, e in ipairs(K.list) do if e.key == n then toggleEntry(e) end end
        for idx = 1, 8 do
            if K.keys[tostring(idx)] == n then
                setSpeed(K.speeds[idx])
                notify("Speed " .. fmtN(K.speeds[idx]) .. "x", "", 1.5)
            end
        end
    end)

    ---------------------------------------------------------------- open / close, dragging
    local open, minimized, openId = false, false, 0
    local function sizeNow() local v = vp() return math.min(WIN_W, v.X - 16), math.min(WIN_H, v.Y - 70) end
    local function clampPos(x, y)
        local v = vp()
        local w = win.AbsoluteSize.X > 0 and win.AbsoluteSize.X or WIN_W
        return math.clamp(x, 8, math.max(8, v.X - w - 8)), math.clamp(y, 8, math.max(8, v.Y - HEAD_H - 8))
    end
    local function basePos()
        local p = K.win
        if type(p) ~= "table" then p = { x = 370, y = 90 } end
        return clampPos(tonumber(p.x) or 370, tonumber(p.y) or 90)
    end
    local function fit() local w, h = sizeNow() win.Size = UDim2.fromOffset(w, minimized and HEAD_H or h) end
    local dragging, dStart, dPos
    head.InputBegan:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
            dragging, dStart = true, i.Position
            dPos = Vector2.new(win.Position.X.Offset, win.Position.Y.Offset)
            tw(win, 0.15, { GroupTransparency = 0.08 })
        end
    end)
    bind(UIS.InputChanged, function(i)
        if dragging and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
            local d = i.Position - dStart
            local x, y = clampPos(dPos.X + d.X, dPos.Y + d.Y)
            win.Position = UDim2.fromOffset(x, y)
        end
    end)
    bind(UIS.InputEnded, function(i)
        if dragging and (i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch) then
            dragging = false
            K.win = { x = win.Position.X.Offset, y = win.Position.Y.Offset }
            save()
            tw(win, 0.2, { GroupTransparency = 0 })
        end
    end)
    local function setOpen(v)
        if v == open then return end
        open = v
        openId = openId + 1
        local my = openId
        local x, y = basePos()
        if v then
            fit()
            win.Position = UDim2.fromOffset(x, y + 18)
            win.GroupTransparency = 1
            win.Visible = true
            tw(win, 0.4, { Position = UDim2.fromOffset(x, y), GroupTransparency = 0 }, Enum.EasingStyle.Quint)
            play("open")
        else
            tw(win, 0.2, { Position = UDim2.fromOffset(x, y + 14), GroupTransparency = 1 }, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
            play("close")
            task.delay(0.22, function() if openId == my and not open then win.Visible = false end end)
        end
    end
    bClose.MouseButton1Click:Connect(function() play("click") setOpen(false) end)
    bMin.MouseButton1Click:Connect(function()
        minimized = not minimized
        local w, h = sizeNow()
        tw(win, 0.3, { Size = UDim2.fromOffset(w, minimized and HEAD_H or h) }, Enum.EasingStyle.Quint)
        tw(minHolder, 0.25, { Rotation = minimized and -90 or 90 })
        play("click")
    end)
    hint(bMin, "Shrink to just the title bar")
    hint(bClose, "Close this window (binds keep working)")
    function State.kfOpen() setOpen(not open) end
    onCleanup(function() pcall(function() win:Destroy() end) end)
    local st = 0
    bind(RunService.RenderStepped, function()
        if not win.Visible then return end
        local t = tick() * 0.25
        blob.Position = UDim2.new(0.8 + math.cos(t * 0.7) * 0.12, 0, 0.35 + math.sin(t * 1.1) * 0.2, 0)
        st = st + 1
        if st % 8 == 0 then
            sub.Text = S.id and ("Playing " .. S.id.name .. " · " .. fmtN(K.speed) .. "x") or ("Idle · speed " .. fmtN(K.speed) .. "x")
            sub.TextColor3 = S.id and GREEN or Theme.Sub
        end
    end)
    bind(workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"), function() if open then fit() local x, y = basePos() win.Position = UDim2.fromOffset(x, y) end end)
end)()

------------------------------------------------------------------ SERVER PAGE
;(function()
    local page = makePage("Server")
    local grid = new("Frame", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, LayoutOrder = nextO(), Parent = page }, {
        new("UIGridLayout", { CellSize = UDim2.new(0.5, -4, 0, 64), CellPadding = UDim2.fromOffset(8, 8), SortOrder = Enum.SortOrder.LayoutOrder }) })
    local tiles = {}
    for i, name in ipairs({ "Players", "Ping", "FPS", "Server age" }) do
        local t = new("Frame", { BackgroundColor3 = Theme.Card, LayoutOrder = i, Parent = grid }, { corner(12), stroke(Theme.Stroke, 1, 0.35) })
        label(t, name:upper(), 10, Theme.Sub, Enum.Font.GothamBold, { Position = UDim2.fromOffset(12, 10), Size = UDim2.new(1, -20, 0, 12) })
        local v = label(t, "—", 20, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(12, 26), Size = UDim2.new(1, -20, 0, 26) })
        tiles[name] = v
    end
    section(page, "SERVER")
    button(page, "Rejoin", "Reconnect to this same server", rejoin, "server")
    button(page, "Server Hop", "Jump to a different public server", serverHop)
    button(page, "Copy Job ID", nil, function() if copy(game.JobId) then notify("Copied", "Job ID copied to clipboard.") end end)
    button(page, "Copy join script", "Lets a friend join this exact server", function()
        if copy(('game:GetService("TeleportService"):TeleportToPlaceInstance(%d, "%s")'):format(game.PlaceId, game.JobId)) then notify("Copied", "Join script copied.") end
    end)
    task.spawn(function()
        while Gui.Parent do
            if CurrentTab == "Server" then
                tiles["Players"].Text = #Players:GetPlayers() .. "/" .. Players.MaxPlayers
                tiles["Ping"].Text = getPing() .. " ms"
                tiles["FPS"].Text = tostring(Stat.fps)
                local s = math.floor(workspace.DistributedGameTime)
                tiles["Server age"].Text = string.format("%dh %02dm", math.floor(s / 3600), math.floor(s % 3600 / 60))
            end
            task.wait(1)
        end
    end)
end)()

------------------------------------------------------------------ WAYPOINTS PAGE
;(function()
    local page = makePage("Waypoints")
    local key = tostring(game.PlaceId)
    Saved.waypoints[key] = Saved.waypoints[key] or {}
    local wps = Saved.waypoints[key]
    local tb = inputBox(page, "Waypoint name (optional)")
    local list
    local rows = {}
    local build
    toggle({ parent = page, id = "Beacons", text = "Show Beacons", desc = "Glowing markers over your saved spots", cb = function(v) State.Beacons = v end })
    button(page, "Save current position", "Stored for this game", function()
        local root = getRoot()
        if not root then return end
        local p = root.Position
        local name = tb.Text ~= "" and tb.Text or ("Spot " .. (#wps + 1))
        table.insert(wps, { n = name, x = p.X, y = p.Y, z = p.Z })
        tb.Text = ""
        save()
        build(true)
        notify("Waypoint saved", name)
    end, "scroll")
    section(page, "SAVED")
    list = listFrame(page, 6)
    local empty = emptyLabel(list, "No waypoints yet.")
    build = function(animateLast)
        for _, r in ipairs(rows) do r:Destroy() end
        rows = {}
        for i, w in ipairs(wps) do
            local r = new("Frame", { Size = UDim2.new(1, 0, 0, 50), BackgroundColor3 = Theme.Card, LayoutOrder = i, ClipsDescendants = true, Parent = list },
                { corner(12), stroke(Theme.Stroke, 1, 0.35) })
            label(r, w.n, 14, Theme.Text, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(14, 8), Size = UDim2.new(1, -120, 0, 18), TextTruncate = Enum.TextTruncate.AtEnd })
            label(r, string.format("%d, %d, %d", w.x, w.y, w.z), 11, Theme.Sub, Enum.Font.Code, { Position = UDim2.fromOffset(14, 27), Size = UDim2.new(1, -120, 0, 14) })
            pill(r, "Go", -10, 42, Theme.Accent, function()
                local root = getRoot()
                if root then root.CFrame = CFrame.new(w.x, w.y, w.z) tpEffect(Vector3.new(w.x, w.y - 2.9, w.z)) end
            end)
            local del = pill(r, "Del", -58, 42, Theme.Card2, function()
                table.remove(wps, i)
                save()
                build(false)
            end)
            del.TextColor3 = Theme.Bad
            if animateLast and i == #wps then r.Size = UDim2.new(1, 0, 0, 0) tw(r, 0.35, { Size = UDim2.new(1, 0, 0, 50) }) end
            rows[#rows + 1] = r
        end
        empty.Visible = #wps == 0
    end
    build(false)
    SB.wpBuild = build
end)()

------------------------------------------------------------------ MUSIC PAGE
;(function()
    local page = makePage("Music")
    local Music = new("Sound", { Name = "HH_Music", Volume = 0.5, Looped = true, Parent = SoundService })
    onCleanup(function() Music:Destroy() end)
    local tb = inputBox(page, "Paste a YouTube link (or a Roblox audio ID)")
    local np = new("Frame", { Size = UDim2.new(1, 0, 0, 74), BackgroundColor3 = Theme.Card, LayoutOrder = nextO(), Parent = page }, { corner(12), stroke(Theme.Stroke, 1, 0.35) })
    label(np, "NOW PLAYING", 10, Theme.Sub, Enum.Font.GothamBold, { Position = UDim2.fromOffset(14, 12), Size = UDim2.new(1, -100, 0, 12) })
    local title = label(np, "Nothing yet", 15, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(14, 28), Size = UDim2.new(1, -100, 0, 20), TextTruncate = Enum.TextTruncate.AtEnd })
    local state = label(np, "Paste a YouTube link or audio ID, then Play", 11, Theme.Sub, Enum.Font.Gotham, { Position = UDim2.fromOffset(14, 48), Size = UDim2.new(1, -100, 0, 14) })
    local bars = {}
    for i = 1, 5 do
        local b = new("Frame", { AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(1, -78 + i * 11, 1, -18), Size = UDim2.fromOffset(6, 4), BackgroundColor3 = Theme.Accent, BorderSizePixel = 0, Parent = np }, { corner(3) })
        bars[i] = b
    end
    onAccent(function(a) for _, b in ipairs(bars) do b.BackgroundColor3 = a end end)
    bind(RunService.RenderStepped, function()
        if CurrentTab ~= "Music" then return end
        local loud = Music.IsPlaying and math.clamp(Music.PlaybackLoudness / 300, 0, 1) or 0
        for i, b in ipairs(bars) do
            local hgt = 4 + loud * 34 * (0.55 + 0.45 * math.abs(math.sin(tick() * (3 + i) + i)))
            b.Size = b.Size:Lerp(UDim2.fromOffset(6, hgt), 0.35)
        end
    end)
    local controls = new("Frame", { Size = UDim2.new(1, 0, 0, 46), BackgroundTransparency = 1, LayoutOrder = nextO(), Parent = page })
    local function bigBtn(text, x, color, cb)
        local b = new("TextButton", { Text = text, AutoButtonColor = false, Position = UDim2.new(x, x > 0 and 4 or 0, 0, 0), Size = UDim2.new(0.5, -4, 1, 0),
            BackgroundColor3 = color, TextColor3 = Color3.new(1, 1, 1), Font = Enum.Font.GothamBold, TextSize = 14, Parent = controls }, { corner(12) })
        local sc = new("UIScale", { Parent = b })
        b.MouseEnter:Connect(function() play("hover") tw(sc, 0.18, { Scale = 1.03 }) end)
        b.MouseLeave:Connect(function() tw(sc, 0.2, { Scale = 1 }) end)
        b.MouseButton1Click:Connect(function() play("click") tw(sc, 0.07, { Scale = 0.95 }) task.delay(0.07, function() tw(sc, 0.3, { Scale = 1 }, Enum.EasingStyle.Back) end) cb() end)
        return b
    end
    -- ---- YouTube / direct-link playback: converter API -> mp3 -> writefile -> getcustomasset -> Sound.SoundId
    local REQ = (syn and syn.request) or (http and http.request) or http_request or request or (fluxus and fluxus.request)
    local loadAsset = getcustomasset or getsynasset
    local playToken = 0
    local COBALT = { "https://api.cobalt.tools/", "https://cobalt-api.kwiatekmiki.com/", "https://cobalt.canine.tools/", "https://nuko-c.meowing.de/", "https://cobalt-api.meowing.de/" } -- cobalt-compatible converters, tried in order (your own goes first)
    local function setStatus(t, bad) state.Text = t state.TextColor3 = bad and Theme.Bad or Theme.Sub end
    local function ytId(u)
        return u:match("youtu%.be/([%w_%-]+)") or u:match("[?&]v=([%w_%-]+)") or u:match("/shorts/([%w_%-]+)") or u:match("/embed/([%w_%-]+)") or u:match("/live/([%w_%-]+)")
    end
    local function fetchAudio(link, token) -- returns file path, display name  |  nil, error text
        local lastErr = "no converter answered"
        local list = {}
        if type(Saved.musicApi) == "string" and Saved.musicApi:match("^https?://") then list[1] = Saved.musicApi end
        for _, u in ipairs(COBALT) do list[#list + 1] = u end
        local direct = link:lower():match("%.mp3[%?#]?") or link:lower():match("%.ogg[%?#]?")
        local audioUrl, name
        if direct then audioUrl, name = link, "Audio file" end
        for i, api in ipairs(list) do
            if audioUrl then break end
            if token ~= playToken then return nil, "cancelled" end
            setStatus("Converting... (server " .. i .. "/" .. #list .. ")")
            local hdr = { ["Content-Type"] = "application/json", ["Accept"] = "application/json" }
            if type(Saved.musicKey) == "string" and Saved.musicKey ~= "" then hdr["Authorization"] = "Api-Key " .. Saved.musicKey end
            local ok, res = pcall(REQ, { Url = api, Method = "POST", Headers = hdr,
                Body = HttpService:JSONEncode({ url = link, downloadMode = "audio", audioFormat = "mp3", audioBitrate = "128" }) })
            if ok and res and res.Body then
                local okj, j = pcall(function() return HttpService:JSONDecode(res.Body) end)
                if okj and type(j) == "table" then
                    if (j.status == "tunnel" or j.status == "redirect" or j.status == "stream") and j.url then audioUrl, name = j.url, j.filename
                    elseif j.status == "picker" and j.audio then audioUrl, name = j.audio, j.filename
                    elseif j.status == "error" then lastErr = tostring(type(j.error) == "table" and j.error.code or j.error or "error"):gsub("^error%.api%.", "")
                    else lastErr = "unexpected reply (" .. tostring(res.StatusCode) .. ")" end
                else lastErr = "bad reply (" .. tostring(res.StatusCode) .. ")" end
            else lastErr = "server unreachable" end
        end
        if not audioUrl then return nil, lastErr end
        if token ~= playToken then return nil, "cancelled" end
        setStatus("Downloading...")
        local ok, res = pcall(REQ, { Url = audioUrl, Method = "GET" })
        if not ok or not res or not res.Body or #res.Body < 2000 then return nil, "download failed" end
        if res.StatusCode and res.StatusCode >= 400 then return nil, "download failed (" .. res.StatusCode .. ")" end
        local file = "HeadlessHub_music_" .. tostring(#res.Body) .. "_" .. tostring(os.time() % 100000) .. ".mp3"
        local okw = pcall(writefile, file, res.Body)
        if not okw then return nil, "couldn't save the file" end
        return file, name
    end
    local function ytTitle(link) -- nicer name via YouTube's public oEmbed (best effort)
        local ok, res = pcall(REQ, { Url = "https://www.youtube.com/oembed?format=json&url=" .. HttpService:UrlEncode(link), Method = "GET" })
        if ok and res and res.Body then
            local okj, j = pcall(function() return HttpService:JSONDecode(res.Body) end)
            if okj and type(j) == "table" and j.title then return j.title end
        end
    end
    local function playAssetId(id)
        Music:Stop()
        Music.SoundId = "rbxassetid://" .. id
        Music:Play()
        title.Text = "Loading..."
        setStatus("ID " .. id)
        task.spawn(function()
            local t0 = tick()
            while not Music.IsLoaded and tick() - t0 < 5 do task.wait(0.1) end
            if not Music.IsLoaded then
                title.Text = "Couldn't load"
                setStatus("This audio may be private or removed", true)
                notify("Couldn't load audio", "ID " .. id .. " may be private or removed.")
                return
            end
            local ok, info = pcall(function() return Marketplace:GetProductInfo(tonumber(id)) end)
            title.Text = ok and info and info.Name or ("Audio " .. id)
            setStatus("Playing · ID " .. id)
        end)
    end
    local playB = bigBtn("Play", 0, Theme.Accent, function()
        local txt = (tb.Text or ""):gsub("^%s+", ""):gsub("%s+$", "")
        if txt == "" then notify("Nothing to play", "Paste a YouTube link or an audio ID first.") return end
        playToken = playToken + 1
        local token = playToken
        if txt:match("^%d+$") or (not txt:match("^https?://") and not txt:lower():match("youtu") and txt:match("%d+")) then
            playAssetId(txt:match("%d+"))
            return
        end
        if not txt:match("^https?://") then txt = "https://" .. txt end
        if not (REQ and writefile and loadAsset) then
            title.Text = "Not supported"
            setStatus("Your executor needs request + writefile + getcustomasset", true)
            notify("YouTube not supported", "Your executor is missing request / writefile / getcustomasset.", 6)
            return
        end
        Music:Stop()
        title.Text = "Loading..."
        setStatus("Contacting converter...")
        task.spawn(function()
            local file, info = fetchAudio(txt, token)
            if token ~= playToken then return end
            if not file then
                title.Text = "Couldn't play that"
                setStatus("Failed: " .. tostring(info) .. " (try another link, or set a converter in Settings)", true)
                notify("Couldn't load song", tostring(info), 6)
                return
            end
            local okA, asset = pcall(loadAsset, file)
            if not okA or not asset then title.Text = "Couldn't play that" setStatus("Executor couldn't load the audio file", true) return end
            Music.SoundId = asset
            Music:Play()
            local t0 = tick()
            while not Music.IsLoaded and tick() - t0 < 8 do task.wait(0.1) end
            if token ~= playToken then return end
            if not Music.IsLoaded then title.Text = "Couldn't play that" setStatus("Audio file failed to load (format not supported?)", true) return end
            local nm = ytId(txt) and ytTitle(txt) or info
            title.Text = nm and tostring(nm):gsub("%.mp3$", "") or "YouTube audio"
            setStatus("Playing · " .. (Music.TimeLength > 0 and string.format("%d:%02d", Music.TimeLength // 60, Music.TimeLength % 60) or "streaming"))
            pcall(function() for _, f in ipairs(listfiles and listfiles("") or {}) do if f:match("HeadlessHub_music_") and not f:find(file, 1, true) and delfile then delfile(f) end end end) -- tidy older downloads
        end)
    end)
    onAccent(function(a) playB.BackgroundColor3 = a end)
    local stopB = bigBtn("Stop", 0.5, Theme.Card2, function() playToken = playToken + 1 Music:Stop() setStatus("Stopped") end)
    stopB.TextColor3 = Theme.Text
    slider(page, "Volume", 0, 100, 50, 1, "%", function(v) Music.Volume = v / 100 * 2 end)
    slider(page, "Speed", 0.5, 2, 1, 0.1, "x", function(v) Music.PlaybackSpeed = v end)
    toggle({ parent = page, text = "Loop", desc = "Repeat when it ends", default = true, silentDefault = true, cb = function(v) Music.Looped = v end })
end)()

------------------------------------------------------------------ SETTINGS PAGE
;(function() -- QUICK BAR: press ; anywhere, type a command, Tab completes, Enter runs
    local OPEN_KEY = function() return Saved.qkey or "Semicolon" end
    local bar = new("CanvasGroup", { AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0.32, 0), Size = UDim2.fromOffset(480, 60), AutomaticSize = Enum.AutomaticSize.Y,
        BackgroundColor3 = Theme.Bg, GroupTransparency = 1, Visible = false, ZIndex = 40, Parent = Gui }, { corner(18) })
    innerBorder(bar, 18, 0.05)
    glowBorder(bar, 18, 39)
    local sc = new("UIScale", { Parent = bar })
    local inner = new("Frame", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, Parent = bar }, {
        new("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }),
        new("UIPadding", { PaddingTop = UDim.new(0, 8), PaddingBottom = UDim.new(0, 8), PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8) }) })
    local top = new("Frame", { Size = UDim2.new(1, 0, 0, 44), BackgroundTransparency = 1, LayoutOrder = 0, Parent = inner })
    local ic = makeIcon("terminal", top, 20, Theme.Accent)
    ic.Position = UDim2.fromOffset(22, 22)
    onAccent(function(a) paint(ic, a, 0) end)
    local box = new("TextBox", { BackgroundTransparency = 1, Position = UDim2.fromOffset(44, 0), Size = UDim2.new(1, -110, 1, 0), Font = Enum.Font.GothamMedium, TextSize = 18,
        Text = "", PlaceholderText = "Type a command...", PlaceholderColor3 = Color3.fromRGB(100, 100, 112), TextColor3 = Theme.Text,
        TextXAlignment = Enum.TextXAlignment.Left, ClearTextOnFocus = false, Parent = top })
    do local lastLen = 0 box:GetPropertyChangedSignal("Text"):Connect(function() if box:IsFocused() and #box.Text ~= lastLen then play("type") end lastLen = #box.Text end) end
    new("TextLabel", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -6, 0.5, 0), Size = UDim2.fromOffset(58, 22), BackgroundColor3 = Theme.Card2,
        Text = "TAB ↹", TextColor3 = Theme.Sub, TextSize = 10, Font = Enum.Font.GothamBold, Parent = top }, { corner(7) })
    local rowsF = new("Frame", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, LayoutOrder = 1, Parent = inner },
        { new("UIListLayout", { Padding = UDim.new(0, 3), SortOrder = Enum.SortOrder.LayoutOrder }) })
    local items, selIdx, isOpen = {}, 1, false

    local function setSel(i)
        if #items == 0 then return end
        selIdx = ((i - 1) % #items) + 1
        for k, it in ipairs(items) do
            local on = k == selIdx
            tw(it.row, 0.15, { BackgroundTransparency = on and 0 or 1 })
            it.enter.Visible = on
        end
    end
    local function complete(it)
        if not it then return end
        if it.player then
            local c = parse(box.Text)
            box.Text = "!" .. c .. " " .. it.player.Name
        else
            box.Text = "!" .. it.cmd.name .. ((it.cmd.arg and not it.cmd.optional) and " " or "")
        end
        box.CursorPosition = #box.Text + 1
    end
    local close
    local function runIt(it)
        local text = box.Text
        if it and not it.player then
            local c, rest = parse(text)
            if c ~= it.cmd.name and not (findCommand(c) == it.cmd) then rest = "" end
            if it.cmd.arg and not it.cmd.optional and rest == "" then complete(it) task.defer(function() box:CaptureFocus() end) return end
            close()
            startCommand(it.cmd, rest)
            return
        end
        local c, rest = parse(text)
        local cmd = findCommand(c)
        if it and it.player then cmd = findCommand(c) rest = it.player end
        close()
        if cmd then startCommand(cmd, rest) elseif c ~= "" then notify("Unknown command", "!" .. c) end
    end
    local function rebuild()
        for _, it in ipairs(items) do it.row:Destroy() end
        items = {}
        local text = box.Text:gsub("\t", "")
        local c, rest = parse(text)
        local hasSpace = text:find("%s") ~= nil
        local cmd = hasSpace and findCommand(c)
        local function addRow(title, sub, data)
            local row = new("TextButton", { Text = "", AutoButtonColor = false, Size = UDim2.new(1, 0, 0, 40), BackgroundColor3 = Theme.Card2, BackgroundTransparency = 1,
                LayoutOrder = #items + 1, Parent = rowsF }, { corner(10) })
            local t1 = label(row, title, 14, Theme.Accent, Enum.Font.Code, { Position = UDim2.fromOffset(12, 3), Size = UDim2.new(1, -80, 0, 18), RichText = true })
            label(row, sub, 11, Theme.Sub, Enum.Font.Gotham, { Position = UDim2.fromOffset(12, 21), Size = UDim2.new(1, -80, 0, 14), TextTruncate = Enum.TextTruncate.AtEnd })
            local enter = new("TextLabel", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -8, 0.5, 0), Size = UDim2.fromOffset(54, 20), BackgroundColor3 = Theme.Accent,
                BackgroundTransparency = 0.8, Text = "ENTER", TextColor3 = Theme.Accent, TextSize = 10, Font = Enum.Font.GothamBold, Visible = false, Parent = row }, { corner(6) })
            local _ = t1
            data.row, data.enter = row, enter
            items[#items + 1] = data
            local idx = #items
            row.MouseEnter:Connect(function() play("hover") setSel(idx) end)
            row.MouseButton1Click:Connect(function() play("click") runIt(data) end)
        end
        if cmd and cmd.arg == "player" then
            local q = rest:lower()
            for _, p in ipairs(Players:GetPlayers()) do
                if #items >= 6 then break end
                if p ~= LP and (q == "" or p.Name:lower():find(q, 1, true) or p.DisplayName:lower():find(q, 1, true)) then
                    addRow(p.DisplayName, "@" .. p.Name .. " · !" .. cmd.name, { player = p })
                end
            end
        elseif c ~= "" then
            local pre, mid = {}, {}
            for _, cm in ipairs(Commands) do
                if cm.name:sub(1, #c) == c then pre[#pre + 1] = cm elseif cm.name:find(c, 1, true) or cm.desc:lower():find(c, 1, true) then mid[#mid + 1] = cm end
            end
            for _, list in ipairs({ pre, mid }) do
                for _, cm in ipairs(list) do
                    if #items >= 6 then break end
                    addRow("!" .. cm.name .. (cm.arg and (' <font color="#8a8a96">&lt;' .. (cm.usage or cm.arg) .. '&gt;</font>') or ""), cm.desc, { cmd = cm })
                end
            end
        end
        setSel(1)
    end
    close = function()
        if not isOpen then return end
        isOpen = false
        play("close")
        tw(bar, 0.2, { GroupTransparency = 1 })
        tw(sc, 0.2, { Scale = 0.96 })
        task.delay(0.21, function() if not isOpen then bar.Visible = false end end)
        if box:IsFocused() then box:ReleaseFocus() end
    end
    local function open()
        if isOpen then return end
        isOpen = true
        play("open")
        bar.Visible = true
        bar.GroupTransparency = 1
        sc.Scale = 0.92
        tw(bar, 0.25, { GroupTransparency = 0 })
        tw(sc, 0.4, { Scale = 1 }, Enum.EasingStyle.Back)
        task.defer(function()
            box:CaptureFocus()
            task.wait()
            box.Text = ""
            rebuild()
        end)
    end
    State.openQuickBar = open
    box:GetPropertyChangedSignal("Text"):Connect(function()
        if box.Text:find("\t") then
            box.Text = box.Text:gsub("\t", "")
            complete(items[selIdx])
            return
        end
        rebuild()
    end)
    box.FocusLost:Connect(function(enter)
        if enter then runIt(items[selIdx]) else task.delay(0.05, function() if isOpen and not box:IsFocused() then close() end end) end
    end)
    bind(UIS.InputBegan, function(i, gp)
        if i.UserInputType ~= Enum.UserInputType.Keyboard then return end
        if isOpen and box:IsFocused() then
            if i.KeyCode == Enum.KeyCode.Down then setSel(selIdx + 1)
            elseif i.KeyCode == Enum.KeyCode.Up then setSel(selIdx - 1)
            elseif i.KeyCode == Enum.KeyCode.Escape then close() end
            return
        end
        if gp or UIS:GetFocusedTextBox() then return end
        if i.KeyCode.Name == OPEN_KEY() then open() end
    end)
end)()

;(function() -- toggle keybinds: tap the key chip on any toggle, then press a key
    Saved.binds = Saved.binds or {}
    bind(UIS.InputBegan, function(i, gp)
        if i.UserInputType ~= Enum.UserInputType.Keyboard then return end
        local w = Registry.bindWaiting
        if w then
            Registry.bindWaiting = nil
            local k = i.KeyCode.Name
            if k == "Escape" or k == "Backspace" then
                Saved.binds[w.id] = nil
                notify("Keybind removed", w.text)
            elseif k == Saved.key then
                notify("That key is taken", k .. " shows / hides the hub")
            else
                for id, key in pairs(Saved.binds) do if key == k then Saved.binds[id] = nil end end
                Saved.binds[w.id] = k
                notify("Keybind set", w.text .. " → " .. k)
            end
            save()
            for _, f in pairs(Registry.chips or {}) do pcall(f) end
            return
        end
        if gp or UIS:GetFocusedTextBox() then return end
        local k = i.KeyCode.Name
        for id, key in pairs(Saved.binds) do
            if key == k and Toggles[id] then
                local t = Toggles[id]
                play(t.Value and "off" or "on")
                t:Set(not t.Value)
            end
        end
    end)
end)()

do local flyMenuOk, flyMenuErr = pcall(function() -- FLY MENU: opened by !fly or the Fly toggle on the Main tab
    local MINS, MAXS = 10, 500
    local W, H = 272, 348
    local function isFlying() return State.Fly == true end
    local function setFlying(v)
        if Toggles.Fly then Toggles.Fly:Set(v) else setFly(v) end
    end
    local win = new("Frame", { Name = "FlyMenu", AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 24, 0.5, 0), Size = UDim2.fromOffset(W, H),
        BackgroundColor3 = Theme.Bg, Visible = false, ZIndex = 40, Active = true, Parent = Gui }, { corner(16) })
    local isOpen = false
    local scale = new("UIScale", { Scale = 0.92, Parent = win })
    new("UIStroke", { Color = Theme.Accent, Thickness = 1.5, Transparency = 0.35, Parent = win })
    onAccent(function(a) local st = win:FindFirstChildOfClass("UIStroke") if st then st.Color = a end end)

    -- header (drag to move)
    local head = new("Frame", { Size = UDim2.new(1, 0, 0, 54), BackgroundColor3 = Theme.Bar, Parent = win })
    new("UIGradient", { Rotation = 90, Transparency = NumberSequence.new(0, 0.25), Parent = head })
    local badge = new("Frame", { Position = UDim2.fromOffset(14, 11), Size = UDim2.fromOffset(32, 32), BackgroundColor3 = Theme.Accent, Parent = head }, { corner(9) })
    onAccent(function(a) badge.BackgroundColor3 = a end)
    local bi = makeIcon("up2", badge, 16, Color3.new(1, 1, 1)) bi.Position = UDim2.fromScale(0.5, 0.5)
    label(head, "Sleigh Flight", 15, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(56, 11), Size = UDim2.fromOffset(160, 18) })
    local sub = label(head, "Grounded", 11, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(56, 29), Size = UDim2.fromOffset(160, 14) })
    local x = new("TextButton", { Text = "", AutoButtonColor = false, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -12, 0.5, 0), Size = UDim2.fromOffset(30, 30),
        BackgroundColor3 = Theme.Card2, BackgroundTransparency = 1, Parent = head }, { corner(8) })
    local xi = makeIcon("close", x, 14, Theme.Sub) xi.Position = UDim2.fromScale(0.5, 0.5)
    x.MouseEnter:Connect(function() tw(x, 0.15, { BackgroundTransparency = 0 }) end)
    x.MouseLeave:Connect(function() tw(x, 0.15, { BackgroundTransparency = 1 }) end)
    new("Frame", { Position = UDim2.new(0, 0, 1, -1), Size = UDim2.new(1, 0, 0, 1), BackgroundColor3 = Theme.Stroke, BorderSizePixel = 0, Parent = head })
    draggable(head, win)

    local function btn(text, xo, y, w, h, bg)
        local b = new("TextButton", { Text = text, AutoButtonColor = false, Position = UDim2.fromOffset(xo, y), Size = UDim2.fromOffset(w, h), BackgroundColor3 = bg or Theme.Card2,
            TextColor3 = Theme.Text, TextSize = 12, Font = Enum.Font.GothamBold, Parent = win }, { corner(10) })
        b.MouseEnter:Connect(function() play("hover") tw(b, 0.15, { BackgroundTransparency = 0.15 }) end)
        b.MouseLeave:Connect(function() tw(b, 0.15, { BackgroundTransparency = 0 }) end)
        return b
    end

    -- big take off / land button
    local go = btn("", 12, 66, W - 24, 48, Theme.Card2)
    local dot = new("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 16, 0.5, 0), Size = UDim2.fromOffset(10, 10), BackgroundColor3 = Theme.Sub, Parent = go }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
    local goT = label(go, "Take off", 14, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(36, 0), Size = UDim2.new(1, -48, 1, 0) })
    local goK = label(go, "click or !fly", 11, Theme.Sub, Enum.Font.GothamMedium, { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -14, 0, 0), Size = UDim2.fromOffset(110, 48), TextXAlignment = Enum.TextXAlignment.Right })
    go.MouseButton1Click:Connect(function() play(isFlying() and "off" or "on") pcall(ripple, go, UIS:GetMouseLocation().X, UIS:GetMouseLocation().Y) setFlying(not isFlying()) end)

    -- speed
    label(win, "SPEED", 11, Theme.Sub, Enum.Font.GothamBold, { Position = UDim2.fromOffset(16, 128), Size = UDim2.fromOffset(80, 14) })
    local spd = label(win, "70", 22, Theme.Text, Enum.Font.GothamBold, { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -66, 0, 122), Size = UDim2.fromOffset(80, 24), TextXAlignment = Enum.TextXAlignment.Right })
    label(win, "studs/s", 11, Theme.Sub, Enum.Font.GothamMedium, { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -16, 0, 130), Size = UDim2.fromOffset(48, 14), TextXAlignment = Enum.TextXAlignment.Right })
    local track = new("TextButton", { Text = "", AutoButtonColor = false, Position = UDim2.fromOffset(16, 158), Size = UDim2.fromOffset(W - 32, 10), BackgroundColor3 = Theme.Card2, Parent = win }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
    local fill = new("Frame", { Size = UDim2.fromScale(0.2, 1), BackgroundColor3 = Theme.Accent, Parent = track }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
    new("UIGradient", { Color = ColorSequence.new(Color3.new(1, 1, 1), Color3.fromRGB(255, 220, 140)), Parent = fill })
    local knob = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.2, 0.5), Size = UDim2.fromOffset(18, 18), BackgroundColor3 = Color3.new(1, 1, 1), ZIndex = 3, Parent = track },
        { new("UICorner", { CornerRadius = UDim.new(1, 0) }), new("UIStroke", { Color = Theme.Accent, Thickness = 2 }) })
    onAccent(function(a) fill.BackgroundColor3 = a local st = knob:FindFirstChildOfClass("UIStroke") if st then st.Color = a end end)
    local chips = {}
    local function setSpeed(v, instant)
        v = math.clamp(math.floor(v + 0.5), MINS, MAXS)
        State.FlySpeed = v
        local a = (v - MINS) / (MAXS - MINS)
        tw(fill, instant and 0 or 0.12, { Size = UDim2.fromScale(a, 1) })
        tw(knob, instant and 0 or 0.12, { Position = UDim2.fromScale(a, 0.5) })
        spd.Text = tostring(v)
        for _, c in ipairs(chips) do
            local on = c.v == v
            tw(c.b, 0.15, { BackgroundColor3 = on and Theme.Accent or Theme.Card2 })
            c.b.TextColor3 = on and Color3.new(1, 1, 1) or Theme.Text
        end
    end
    State.setFlySpeed = setSpeed
    local dragging = false
    local function fromX(px) setSpeed(MINS + math.clamp((px - track.AbsolutePosition.X) / track.AbsoluteSize.X, 0, 1) * (MAXS - MINS), true) end
    track.InputBegan:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
            dragging = true fromX(i.Position.X) tw(knob, 0.12, { Size = UDim2.fromOffset(22, 22) })
        end
    end)
    bind(UIS.InputChanged, function(i)
        if dragging and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then fromX(i.Position.X) end
    end)
    bind(UIS.InputEnded, function(i)
        if dragging and (i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch) then
            dragging = false play("click") tw(knob, 0.12, { Size = UDim2.fromOffset(18, 18) })
        end
    end)
    local PRESETS = { { "Slow", 30 }, { "Normal", 70 }, { "Fast", 150 }, { "Turbo", 300 } }
    local cw = math.floor((W - 32 - 18) / 4)
    for i, pr in ipairs(PRESETS) do
        local b = btn(pr[1], 16 + (i - 1) * (cw + 6), 182, cw, 30)
        b.TextSize = 11
        chips[#chips + 1] = { b = b, v = pr[2] }
        b.MouseButton1Click:Connect(function() play("click") setSpeed(pr[2]) end)
    end

    -- hold to go up / down (works on PC and phone)
    local function holdBtn(text, xo, flag, rot)
        local b = btn("", xo, 224, (W - 32 - 8) / 2, 42)
        local ic = makeIcon("chev", b, 16, Theme.Text) ic.Position = UDim2.new(0, 22, 0.5, 0) ic.Rotation = rot
        label(b, text, 13, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(38, 0), Size = UDim2.new(1, -44, 1, 0) })
        b.InputBegan:Connect(function(i) if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then State[flag] = true tw(b, 0.1, { BackgroundColor3 = Theme.Accent }) end end)
        b.InputEnded:Connect(function(i) if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then State[flag] = false tw(b, 0.2, { BackgroundColor3 = Theme.Card2 }) end end)
    end
    holdBtn("Hold: Up", 16, "flyUp", -90)
    holdBtn("Hold: Down", 16 + (W - 32 - 8) / 2 + 8, "flyDown", 90)

    -- options
    local function switch(text, xo, key)
        local b = btn("", xo, 276, (W - 32 - 8) / 2, 34)
        label(b, text, 12, Theme.Text, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(12, 0), Size = UDim2.new(1, -60, 1, 0) })
        local pillF = new("Frame", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -10, 0.5, 0), Size = UDim2.fromOffset(34, 18), BackgroundColor3 = Theme.Stroke, Parent = b }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        local k = new("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 2, 0.5, 0), Size = UDim2.fromOffset(14, 14), BackgroundColor3 = Color3.new(1, 1, 1), Parent = pillF }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        local function draw() local on = State[key] ~= false
            tw(pillF, 0.15, { BackgroundColor3 = on and Theme.Accent or Theme.Stroke })
            tw(k, 0.15, { Position = on and UDim2.new(1, -16, 0.5, 0) or UDim2.new(0, 2, 0.5, 0) })
        end
        b.MouseButton1Click:Connect(function() State[key] = State[key] == false play(State[key] and "on" or "off") draw() end)
        draw()
    end
    switch("Smooth", 16, "FlySmooth")
    switch("Tilt", 16 + (W - 32 - 8) / 2 + 8, "FlyTilt")
    label(win, "WASD move · Space/E up · Q/Ctrl down · [ ] speed", 10, Theme.Sub, Enum.Font.GothamMedium,
        { Position = UDim2.fromOffset(12, 318), Size = UDim2.new(1, -24, 0, 22), TextXAlignment = Enum.TextXAlignment.Center, TextWrapped = true })

    -- [ and ] change speed while flying
    bind(UIS.InputBegan, function(i, gp)
        if gp or not isFlying() or UIS:GetFocusedTextBox() then return end
        if i.KeyCode == Enum.KeyCode.RightBracket then setSpeed(State.FlySpeed + 10) play("click")
        elseif i.KeyCode == Enum.KeyCode.LeftBracket then setSpeed(State.FlySpeed - 10) play("click") end
    end)

    -- keep the menu in step with fly being turned on/off anywhere else
    local wasFly
    task.spawn(function()
        local t = 0
        while Gui.Parent do
            local f = isFlying()
            if f ~= wasFly then
                if f and wasFly ~= nil and State.openFlyGui then State.openFlyGui(false) end
                wasFly = f
                tw(go, 0.2, { BackgroundColor3 = f and Theme.Accent or Theme.Card2 })
                goT.Text = f and "Flying · click to land" or "Take off"
                goK.Text = f and "or !unfly" or "click or !fly"
                goK.TextColor3 = f and Color3.new(1, 1, 1) or Theme.Sub
                dot.BackgroundColor3 = f and Color3.new(1, 1, 1) or Theme.Sub
            end
            if win.Visible then
                t = t + 0.1
                if f then
                    dot.BackgroundTransparency = 0.5 + math.sin(t * 4) * 0.5
                    local root = getRoot()
                    local v = root and root.AssemblyLinearVelocity.Magnitude or 0
                    sub.Text = ("Flying · %d studs/s"):format(math.floor(v + 0.5))
                else
                    dot.BackgroundTransparency = 0
                    sub.Text = "Grounded"
                end
                if not dragging and State.FlySpeed and spd.Text ~= tostring(State.FlySpeed) then setSpeed(State.FlySpeed, true) end
            end
            task.wait(0.1)
        end
    end)

    function State.closeFlyGui()
        if not isOpen then return end
        isOpen = false
        tw(scale, 0.16, { Scale = 0.85 })
        task.delay(0.17, function() if not isOpen then win.Visible = false end end)
    end
    function State.openFlyGui(startFlying)
        setSpeed(State.FlySpeed or 70, true)
        if not isOpen then
            isOpen = true
            win.Visible = true
            scale.Scale = 0.85
            tw(scale, 0.35, { Scale = 1 }, Enum.EasingStyle.Back)
        end
        if startFlying and not isFlying() then setFlying(true) end
    end
    x.MouseButton1Click:Connect(function() play("click") State.closeFlyGui() end)
end)
if not flyMenuOk then
    task.defer(function() notify("Fly menu failed to load", (tostring(flyMenuErr):gsub("^.-:%d+: ", "")), 8) end)
end end

do local ncMenuOk, ncMenuErr = pcall(function() -- GHOST MODE (noclip) menu: opened by !noclip or the Noclip toggle
    Saved.noclipKey = Saved.noclipKey or "V"
    State.NoclipGhost = Saved.noclipGhost ~= false
    State.NoclipHold = Saved.noclipHold == true
    local W, H = 272, 330
    local GHOST = Color3.fromRGB(150, 215, 255)
    local function isOn() return State.Noclip == true end
    local function setOn(v) if Toggles.Noclip then Toggles.Noclip:Set(v) else setNoclip(v) end end
    local win = new("Frame", { Name = "NoclipMenu", AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -24, 0.5, 0), Size = UDim2.fromOffset(W, H),
        BackgroundColor3 = Theme.Bg, Visible = false, ZIndex = 40, Active = true, Parent = Gui }, { corner(16) })
    local isOpen = false
    local scale = new("UIScale", { Scale = 0.85, Parent = win })
    local wst = new("UIStroke", { Color = GHOST, Thickness = 1.5, Transparency = 0.4, Parent = win })

    local head = new("Frame", { Size = UDim2.new(1, 0, 0, 54), BackgroundColor3 = Theme.Bar, Parent = win }, { corner(16) })
    new("Frame", { Position = UDim2.new(0, 0, 1, -16), Size = UDim2.new(1, 0, 0, 16), BackgroundColor3 = Theme.Bar, BorderSizePixel = 0, Parent = head })
    local badge = new("Frame", { Position = UDim2.fromOffset(14, 11), Size = UDim2.fromOffset(32, 32), BackgroundColor3 = GHOST, Parent = head }, { corner(9) })
    local bi = makeIcon("layers", badge, 16, Color3.fromRGB(10, 20, 30)) bi.Position = UDim2.fromScale(0.5, 0.5)
    label(head, "Ghost Mode", 15, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(56, 11), Size = UDim2.fromOffset(160, 18) })
    local sub = label(head, "Solid", 11, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(56, 29), Size = UDim2.fromOffset(170, 14) })
    local x = new("TextButton", { Text = "", AutoButtonColor = false, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -12, 0.5, 0), Size = UDim2.fromOffset(30, 30),
        BackgroundColor3 = Theme.Card2, BackgroundTransparency = 1, Parent = head }, { corner(8) })
    local xi = makeIcon("close", x, 14, Theme.Sub) xi.Position = UDim2.fromScale(0.5, 0.5)
    x.MouseEnter:Connect(function() play("hover") tw(x, 0.15, { BackgroundTransparency = 0 }) end)
    x.MouseLeave:Connect(function() tw(x, 0.15, { BackgroundTransparency = 1 }) end)
    draggable(head, win)

    local function btn(text, xo, y, w, h)
        local b = new("TextButton", { Text = text, AutoButtonColor = false, Position = UDim2.fromOffset(xo, y), Size = UDim2.fromOffset(w, h), BackgroundColor3 = Theme.Card2,
            TextColor3 = Theme.Text, TextSize = 12, Font = Enum.Font.GothamBold, Parent = win }, { corner(10) })
        local sc = new("UIScale", { Parent = b })
        b.MouseEnter:Connect(function() play("hover") tw(sc, 0.18, { Scale = 1.03 }) end)
        b.MouseLeave:Connect(function() tw(sc, 0.22, { Scale = 1 }) end)
        b.MouseButton1Down:Connect(function() tw(sc, 0.08, { Scale = 0.96 }) end)
        b.MouseButton1Up:Connect(function() tw(sc, 0.35, { Scale = 1 }, Enum.EasingStyle.Back) end)
        return b
    end

    -- main button
    local go = btn("", 12, 66, W - 24, 48)
    local dot = new("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 16, 0.5, 0), Size = UDim2.fromOffset(10, 10), BackgroundColor3 = Theme.Sub, Parent = go }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
    local goT = label(go, "Go ghost", 14, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(36, 0), Size = UDim2.new(1, -48, 1, 0) })
    local goK = label(go, "click or !noclip", 11, Theme.Sub, Enum.Font.GothamMedium, { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -14, 0, 0), Size = UDim2.fromOffset(120, 48), TextXAlignment = Enum.TextXAlignment.Right })
    go.MouseButton1Click:Connect(function() play(isOn() and "off" or "on") setOn(not isOn()) end)

    -- mode: always / hold key
    label(win, "MODE", 11, Theme.Sub, Enum.Font.GothamBold, { Position = UDim2.fromOffset(16, 128), Size = UDim2.fromOffset(80, 14) })
    local seg = new("Frame", { Position = UDim2.fromOffset(16, 148), Size = UDim2.fromOffset(W - 32, 36), BackgroundColor3 = Theme.Card, Parent = win }, { corner(10) })
    local knob = new("Frame", { Position = UDim2.fromOffset(3, 3), Size = UDim2.new(0.5, -4, 1, -6), BackgroundColor3 = GHOST, Parent = seg }, { corner(8) })
    local function segBtn(text, xs)
        return new("TextButton", { Text = text, AutoButtonColor = false, BackgroundTransparency = 1, Position = UDim2.fromScale(xs, 0), Size = UDim2.fromScale(0.5, 1),
            TextColor3 = Theme.Text, TextSize = 12, Font = Enum.Font.GothamBold, ZIndex = 2, Parent = seg })
    end
    local sA, sH = segBtn("Always on", 0), segBtn("Hold " .. Saved.noclipKey, 0.5)
    local function drawSeg()
        local hold = State.NoclipHold
        tw(knob, 0.3, { Position = hold and UDim2.new(0.5, 1, 0, 3) or UDim2.fromOffset(3, 3) }, Enum.EasingStyle.Quint)
        sA.TextColor3 = hold and Theme.Sub or Color3.fromRGB(10, 20, 30)
        sH.TextColor3 = hold and Color3.fromRGB(10, 20, 30) or Theme.Sub
        sH.Text = "Hold " .. Saved.noclipKey
    end
    sA.MouseButton1Click:Connect(function() play("click") State.NoclipHold = false Saved.noclipHold = false save() drawSeg() end)
    sH.MouseButton1Click:Connect(function() play("click") State.NoclipHold = true Saved.noclipHold = true save() drawSeg() end)
    drawSeg()

    -- change the hold key + ghost look
    local keyB = btn("Change key: " .. Saved.noclipKey, 16, 194, (W - 40) / 2, 34)
    local waitingKey = false
    keyB.MouseButton1Click:Connect(function() play("click") waitingKey = true keyB.Text = "Press a key..." end)
    local look = btn("", 16 + (W - 40) / 2 + 8, 194, (W - 40) / 2, 34)
    label(look, "See-through", 12, Theme.Text, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(12, 0), Size = UDim2.new(1, -56, 1, 0) })
    local pillF = new("Frame", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -10, 0.5, 0), Size = UDim2.fromOffset(34, 18), BackgroundColor3 = Theme.Stroke, Parent = look }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
    local pk = new("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 2, 0.5, 0), Size = UDim2.fromOffset(14, 14), BackgroundColor3 = Color3.new(1, 1, 1), Parent = pillF }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
    local function drawLook()
        local on = State.NoclipGhost
        tw(pillF, 0.2, { BackgroundColor3 = on and GHOST or Theme.Stroke })
        tw(pk, 0.25, { Position = on and UDim2.new(1, -16, 0.5, 0) or UDim2.new(0, 2, 0.5, 0) }, Enum.EasingStyle.Back)
    end
    look.MouseButton1Click:Connect(function() State.NoclipGhost = not State.NoclipGhost Saved.noclipGhost = State.NoclipGhost save() play(State.NoclipGhost and "on" or "off") drawLook() end)
    drawLook()

    -- live stats
    local stats = new("Frame", { Position = UDim2.fromOffset(16, 240), Size = UDim2.fromOffset(W - 32, 48), BackgroundColor3 = Theme.Card, Parent = win }, { corner(10) })
    local wallDot = new("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 12, 0.5, 0), Size = UDim2.fromOffset(8, 8), BackgroundColor3 = Theme.Stroke, Parent = stats }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
    local wallT = label(stats, "Not inside anything", 12, Theme.Text, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(28, 6), Size = UDim2.new(1, -40, 0, 18) })
    local countT = label(stats, "Walls phased: 0", 11, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(28, 24), Size = UDim2.new(1, -40, 0, 16) })
    label(win, "Walk into walls to go through · !clip to stop", 10, Theme.Sub, Enum.Font.GothamMedium,
        { Position = UDim2.fromOffset(12, 298), Size = UDim2.new(1, -24, 0, 22), TextXAlignment = Enum.TextXAlignment.Center, TextWrapped = true })

    -- hold key
    bind(UIS.InputBegan, function(i, gp)
        if waitingKey and i.UserInputType == Enum.UserInputType.Keyboard then
            waitingKey = false
            Saved.noclipKey = i.KeyCode.Name save()
            keyB.Text = "Change key: " .. Saved.noclipKey
            drawSeg() play("click")
            return
        end
        if gp or UIS:GetFocusedTextBox() then return end
        if i.KeyCode.Name == Saved.noclipKey then State.NoclipHeld = true end
    end)
    bind(UIS.InputEnded, function(i) if i.KeyCode.Name == Saved.noclipKey then State.NoclipHeld = false end end)

    -- see-through look while phasing
    local faded = {}
    local function setLook(on)
        local ch = LP.Character
        if on and ch then
            for _, p in ipairs(ch:GetDescendants()) do
                if (p:IsA("BasePart") or p:IsA("Decal")) and p.Name ~= "HumanoidRootPart" then
                    if not faded[p] then faded[p] = p.LocalTransparencyModifier end
                    p.LocalTransparencyModifier = math.max(p.LocalTransparencyModifier, 0.5)
                end
            end
        else
            for p, v in pairs(faded) do if p.Parent then pcall(function() p.LocalTransparencyModifier = v end) end end
            faded = {}
        end
    end

    -- keep everything in step
    local params = OverlapParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    local wasOn, wasActive, inWall, walls, t = nil, nil, false, 0, 0
    task.spawn(function()
        while Gui.Parent do
            local on = isOn()
            local active = on and (not State.NoclipHold or State.NoclipHeld == true)
            if on ~= wasOn then
                if on and wasOn ~= nil and State.openNoclipGui then State.openNoclipGui(false) end
                wasOn = on
                tw(go, 0.25, { BackgroundColor3 = on and GHOST or Theme.Card2 })
                goT.Text = on and "Ghosting · click to stop" or "Go ghost"
                goT.TextColor3 = on and Color3.fromRGB(10, 20, 30) or Theme.Text
                goK.Text = on and "or !clip" or "click or !noclip"
                goK.TextColor3 = on and Color3.fromRGB(30, 50, 70) or Theme.Sub
                dot.BackgroundColor3 = on and Color3.fromRGB(10, 20, 30) or Theme.Sub
                if not on then walls = 0 countT.Text = "Walls phased: 0" end
            end
            if active ~= wasActive then wasActive = active setLook(active and State.NoclipGhost) end
            if active and State.NoclipGhost then setLook(true) elseif next(faded) then setLook(false) end
            local root = getRoot()
            local nowIn = false
            if active and root then
                params.FilterDescendantsInstances = { LP.Character }
                local ok, parts = pcall(function() return workspace:GetPartBoundsInBox(root.CFrame, root.Size, params) end)
                if ok then for _, p in ipairs(parts) do if p.CanCollide and p.Transparency < 1 then nowIn = true break end end end
            end
            if nowIn and not inWall then walls = walls + 1 countT.Text = "Walls phased: " .. walls end
            inWall = nowIn
            if win.Visible then
                t = t + 0.1
                wallT.Text = nowIn and "Inside a wall" or (active and "Phasing · not inside anything" or (on and ("Armed · hold " .. Saved.noclipKey) or "Not inside anything"))
                wallDot.BackgroundColor3 = nowIn and GHOST or (active and Theme.Good or Theme.Stroke)
                sub.Text = active and (nowIn and "Phasing · inside a wall" or "Phasing") or (on and "Armed" or "Solid")
                wst.Transparency = active and (0.2 + math.sin(t * 3) * 0.2) or 0.4
                if on then dot.BackgroundTransparency = 0.5 + math.sin(t * 4) * 0.5 else dot.BackgroundTransparency = 0 end
            end
            task.wait(0.1)
        end
    end)
    onCleanup(function() setLook(false) end)

    function State.closeNoclipGui()
        if not isOpen then return end
        isOpen = false
        tw(scale, 0.18, { Scale = 0.85 })
        tw(win, 0.18, { Position = UDim2.new(1, 6, 0.5, 0) })
        task.delay(0.19, function() if not isOpen then win.Visible = false end end)
    end
    function State.openNoclipGui(turnOn)
        if not isOpen then
            isOpen = true
            win.Visible = true
            scale.Scale = 0.85
            win.Position = UDim2.new(1, 20, 0.5, 0)
            tw(win, 0.45, { Position = UDim2.new(1, -24, 0.5, 0) }, Enum.EasingStyle.Quint)
            tw(scale, 0.45, { Scale = 1 }, Enum.EasingStyle.Back)
        end
        if turnOn and not isOn() then setOn(true) end
    end
    x.MouseButton1Click:Connect(function() play("click") State.closeNoclipGui() end)
end)
if not ncMenuOk then
    task.defer(function() notify("Noclip menu failed to load", (tostring(ncMenuErr):gsub("^.-:%d+: ", "")), 8) end)
end end


;(function() -- mobile fly buttons (up / down) while flying on a touch screen
    if not UIS.TouchEnabled then return end
    local holder = new("Frame", { AnchorPoint = Vector2.new(1, 1), Position = UDim2.new(1, -120, 1, -150), Size = UDim2.fromOffset(60, 132), BackgroundTransparency = 1, Visible = false, Parent = Gui })
    local function mk(y, rot, flag)
        local b = new("TextButton", { Text = "", AutoButtonColor = false, Position = UDim2.fromOffset(0, y), Size = UDim2.fromOffset(60, 60), BackgroundColor3 = Theme.Bar, BackgroundTransparency = 0.15, Parent = holder },
            { new("UICorner", { CornerRadius = UDim.new(1, 0) }), stroke(Theme.Accent, 1.5, 0.2) })
        local ic = makeIcon("chev", b, 22, Color3.new(1, 1, 1))
        ic.Position = UDim2.fromScale(0.5, 0.5)
        ic.Rotation = rot
        b.InputBegan:Connect(function(i) if i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1 then State[flag] = true tw(b, 0.1, { BackgroundColor3 = Theme.Accent }) end end)
        b.InputEnded:Connect(function(i) if i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1 then State[flag] = false tw(b, 0.2, { BackgroundColor3 = Theme.Bar }) end end)
    end
    mk(0, -90, "flyUp")
    mk(72, 90, "flyDown")
    task.spawn(function() while Gui.Parent do holder.Visible = State.Fly == true task.wait(0.2) end end)
end)()

;(function() -- Ctrl + Click teleport, anti-void, waypoint beacons
    bind(Mouse.Button1Down, function()
        if not State.CtrlTP or not (UIS:IsKeyDown(Enum.KeyCode.LeftControl) or UIS:IsKeyDown(Enum.KeyCode.RightControl)) then return end
        local root, hit = getRoot(), Mouse.Hit
        if not (root and hit) then return end
        State.LastPos = root.CFrame
        local pos = hit.Position + Vector3.new(0, 3, 0)
        local lv = root.CFrame.LookVector
        root.CFrame = CFrame.new(pos, pos + Vector3.new(lv.X, 0, lv.Z + 1e-3))
        root.AssemblyLinearVelocity = Vector3.new()
        tpEffect(hit.Position + Vector3.new(0, 0.1, 0))
    end)
    local safeT, lastSafe = 0, nil
    bind(RunService.Heartbeat, function(dt)
        if not State.AntiVoid then return end
        local root, hum = getRoot(), getHum()
        if not (root and hum) then return end
        safeT = safeT + dt
        if safeT > 0.5 then
            safeT = 0
            if hum.FloorMaterial ~= Enum.Material.Air then lastSafe = root.CFrame end
        end
        if root.Position.Y < workspace.FallenPartsDestroyHeight + 40 and lastSafe then
            root.AssemblyLinearVelocity = Vector3.new()
            root.CFrame = lastSafe + Vector3.new(0, 4, 0)
            notify("Anti-Void", "Caught you before you fell out of the map")
        end
    end)
    local beacons = {}
    local function clearBeacons() for _, b in pairs(beacons) do pcall(function() b.part:Destroy() end) end beacons = {} end
    onCleanup(clearBeacons)
    task.spawn(function()
        while Gui.Parent do
            if State.Beacons then
                local list = Saved.waypoints[tostring(game.PlaceId)] or {}
                local want = {}
                for i, w in ipairs(list) do
                    local key = i .. "|" .. w.n .. "|" .. math.floor(w.x) .. "|" .. math.floor(w.z)
                    want[key] = true
                    if not beacons[key] then
                        local p = new("Part", { Name = "HH_Beacon", Anchored = true, CanCollide = false, CanQuery = false, CanTouch = false, CastShadow = false,
                            Shape = Enum.PartType.Cylinder, Material = Enum.Material.Neon, Color = Theme.Accent, Transparency = 0.75, Size = Vector3.new(60, 1.2, 1.2),
                            CFrame = CFrame.new(w.x, w.y + 27, w.z) * CFrame.Angles(0, 0, math.pi / 2), Parent = workspace.CurrentCamera })
                        local bb = new("BillboardGui", { Adornee = p, Size = UDim2.fromOffset(160, 36), StudsOffsetWorldSpace = Vector3.new(0, 32, 0), AlwaysOnTop = true, Parent = WorldFolder })
                        label(bb, "📍 " .. w.n, 14, Color3.new(1, 1, 1), Enum.Font.GothamBold, { Size = UDim2.new(1, 0, 0, 18), TextXAlignment = Enum.TextXAlignment.Center, TextStrokeTransparency = 0.4 })
                        local d = label(bb, "", 11, Theme.Accent, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(0, 18), Size = UDim2.new(1, 0, 0, 14), TextXAlignment = Enum.TextXAlignment.Center, TextStrokeTransparency = 0.5 })
                        beacons[key] = { part = p, bb = bb, d = d, pos = Vector3.new(w.x, w.y, w.z) }
                    end
                end
                for key, b in pairs(beacons) do
                    if not want[key] then pcall(function() b.part:Destroy() b.bb:Destroy() end) beacons[key] = nil end
                end
                local root = getRoot()
                for _, b in pairs(beacons) do
                    if root then b.d.Text = math.floor((b.pos - root.Position).Magnitude) .. " studs" end
                    b.part.Transparency = 0.7 + math.sin(tick() * 2) * 0.1
                end
            elseif next(beacons) then
                for _, b in pairs(beacons) do pcall(function() b.part:Destroy() b.bb:Destroy() end) end
                beacons = {}
            end
            task.wait(0.3)
        end
    end)
end)()

;(function() -- SHOW-OFF PACK: auras, cursor sparkles, rainbow mode, screen snow, profile cards, live graph
    local WHITE = Color3.new(1, 1, 1)
    Stat.start = Stat.start or tick()

    ------------------------------------------------------------ AURAS (other hub users see yours too)
    local AURAS = {
        { "none", "Off", "🚫" }, { "snow", "Snow", "❄️" }, { "stars", "Stars", "✨" },
        { "fire", "Fire", "🔥" }, { "galaxy", "Galaxy", "🌌" }, { "xmas", "Christmas", "🎄" },
    }
    local function cs(...) local c, kp = { ... }, {} for i, v in ipairs(c) do kp[i] = ColorSequenceKeypoint.new((i - 1) / (#c - 1), v) end return ColorSequence.new(kp) end
    local SPARK = "rbxasset://textures/particles/sparkles_main.dds"
    local FIRE = "rbxasset://textures/particles/fire_main.dds"
    local AURA_FX = {
        snow   = { tex = SPARK, color = cs(WHITE, Color3.fromRGB(190, 225, 255)), rate = 30, life = 2.5, speed = 1, acc = Vector3.new(0, -3, 0), size = 0.35, y = 3, light = Color3.fromRGB(190, 225, 255) },
        stars  = { tex = SPARK, color = cs(Color3.fromRGB(255, 230, 120), WHITE, Color3.fromRGB(255, 190, 60)), rate = 35, life = 1.6, speed = 3, acc = Vector3.new(0, 1, 0), size = 0.55, y = 0, light = Color3.fromRGB(255, 210, 100), spin = true },
        fire   = { tex = FIRE, color = cs(Color3.fromRGB(255, 220, 90), Color3.fromRGB(255, 110, 30), Color3.fromRGB(200, 30, 20)), rate = 45, life = 0.9, speed = 4, acc = Vector3.new(0, 4, 0), size = 1.6, y = -2.6, light = Color3.fromRGB(255, 120, 40) },
        galaxy = { tex = SPARK, color = cs(Color3.fromRGB(150, 90, 255), Color3.fromRGB(80, 200, 255), Color3.fromRGB(255, 120, 220)), rate = 45, life = 3, speed = 0.6, acc = Vector3.new(0, 0.4, 0), size = 0.45, y = 0, light = Color3.fromRGB(140, 110, 255), spin = true },
        xmas   = { tex = SPARK, color = cs(Color3.fromRGB(230, 40, 55), WHITE, Color3.fromRGB(40, 180, 90)), rate = 40, life = 2.2, speed = 1.5, acc = Vector3.new(0, -1.5, 0), size = 0.5, y = 2.5, light = Color3.fromRGB(255, 120, 120), spin = true },
    }
    local applied = {}
    local function clearAura(plr) local a = applied[plr] if a then for _, o in ipairs(a.objs) do pcall(function() o:Destroy() end) end applied[plr] = nil end end
    local function applyAura(plr, kind)
        local root = plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
        local cur = applied[plr]
        if cur and cur.kind == kind and cur.root == root and root then return end
        clearAura(plr)
        local F = AURA_FX[kind]
        if not (F and root) then return end
        local att = new("Attachment", { Name = "HH_Aura", Position = Vector3.new(0, F.y, 0), Parent = root })
        local pe = new("ParticleEmitter", { Texture = F.tex, Color = F.color, Rate = F.rate, Lifetime = NumberRange.new(F.life * 0.7, F.life), Speed = NumberRange.new(F.speed * 0.5, F.speed),
            Acceleration = F.acc, SpreadAngle = Vector2.new(180, 180), LightEmission = 0.8, LightInfluence = 0, Drag = 1,
            Size = NumberSequence.new({ NumberSequenceKeypoint.new(0, F.size), NumberSequenceKeypoint.new(1, 0) }),
            Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.1), NumberSequenceKeypoint.new(1, 1) }),
            RotSpeed = F.spin and NumberRange.new(-180, 180) or NumberRange.new(0, 0), Rotation = NumberRange.new(0, 360), Parent = att })
        local light = new("PointLight", { Color = F.light, Brightness = 1.2, Range = 10, Shadows = false, Parent = root })
        applied[plr] = { kind = kind, root = root, objs = { att, pe, light } }
    end
    Saved.aura = Saved.aura or "none"
    State.myAura = Saved.aura
    task.spawn(function()
        while Gui.Parent do
            local online = State.getOnline and State.getOnline() or {}
            for _, plr in ipairs(Players:GetPlayers()) do
                local kind = plr == LP and State.myAura or (online[plr.UserId] and online[plr.UserId].j == game.JobId and online[plr.UserId].a)
                if kind and kind ~= "none" and not Hidden[plr] then applyAura(plr, kind) else clearAura(plr) end
            end
            for plr in pairs(applied) do if not plr.Parent then clearAura(plr) end end
            task.wait(1)
        end
    end)
    onCleanup(function() for plr in pairs(applied) do clearAura(plr) end end)

    ------------------------------------------------------------ cursor sparkles + screen snow
    local sparks, lastM = {}, nil
    local sparkLayer = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, ZIndex = 60, Parent = Gui })
    bind(RunService.RenderStepped, function(dt)
        if State.CursorTrail then
            local m = UIS:GetMouseLocation()
            if not lastM or (m - lastM).Magnitude > 5 then
                lastM = m
                if #sparks < 70 then
                    local cols = { Theme.Accent, WHITE, Theme.Green or WHITE, Theme.Gold or WHITE }
                    local sz = 3 + math.random() * 5
                    local f = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(m.X, m.Y), Size = UDim2.fromOffset(sz, sz), Rotation = 45,
                        BackgroundColor3 = cols[math.random(#cols)], BorderSizePixel = 0, ZIndex = 60, Parent = sparkLayer }, { corner(2) })
                    sparks[#sparks + 1] = { f = f, life = 0.6, vx = (math.random() - 0.5) * 40, vy = 20 + math.random() * 40, x = m.X, y = m.Y, sz = sz }
                end
            end
        end
        for i = #sparks, 1, -1 do
            local s = sparks[i]
            s.life = s.life - dt
            if s.life <= 0 then s.f:Destroy() table.remove(sparks, i)
            else
                s.x, s.y = s.x + s.vx * dt, s.y + s.vy * dt
                local k = s.life / 0.6
                s.f.Position = UDim2.fromOffset(s.x, s.y)
                s.f.Size = UDim2.fromOffset(s.sz * k, s.sz * k)
                s.f.BackgroundTransparency = 1 - k
                s.f.Rotation = s.f.Rotation + 200 * dt
            end
        end
    end)
    local snow = new("CanvasGroup", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, GroupTransparency = 1, Visible = false, ZIndex = 1, Parent = Gui })
    local flakes = {}
    for i = 1, 55 do
        local sz = 2 + math.random() * 4
        flakes[i] = { f = new("Frame", { Size = UDim2.fromOffset(sz, sz), BackgroundColor3 = WHITE, BackgroundTransparency = 0.2 + math.random() * 0.5, BorderSizePixel = 0, Parent = snow },
            { new("UICorner", { CornerRadius = UDim.new(1, 0) }) }), x = math.random(), y = math.random(), s = 0.05 + math.random() * 0.1, w = math.random() * 6 }
    end
    bind(RunService.RenderStepped, function(dt)
        if not snow.Visible then return end
        local t = tick()
        for _, fl in ipairs(flakes) do
            fl.y = fl.y + fl.s * dt
            if fl.y > 1.03 then fl.y = -0.03 fl.x = math.random() end
            fl.f.Position = UDim2.fromScale(fl.x + math.sin(t * 0.8 + fl.w) * 0.012, fl.y)
        end
    end)
    local function setSnow(v)
        if v then snow.Visible = true tw(snow, 0.8, { GroupTransparency = 0 })
        else tw(snow, 0.6, { GroupTransparency = 1 }) task.delay(0.61, function() if snow.GroupTransparency > 0.9 then snow.Visible = false end end) end
    end

    ------------------------------------------------------------ rainbow mode
    local rainbowBase
    task.spawn(function()
        while Gui.Parent do
            if State.Rainbow then
                Theme.Accent = Color3.fromHSV((tick() * 0.08) % 1, 0.65, 1)
                for _, f in ipairs(AccentHooks) do pcall(f, Theme.Accent) end
            end
            task.wait(0.12)
        end
    end)

    ------------------------------------------------------------ profile card (tap a player's picture/name)
    local prof
    function Registry.openProfile(plr)
        if prof then prof:Destroy() end
        play("open")
        prof = new("CanvasGroup", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(320, 420), BackgroundColor3 = Theme.Bg,
            GroupTransparency = 1, ZIndex = 50, Parent = Gui }, { corner(22) })
        local card = prof
        innerBorder(card, 22, 0.1)
        local sc = new("UIScale", { Scale = 0.85, Parent = card })
        local banner = new("Frame", { Size = UDim2.new(1, 0, 0, 120), BackgroundColor3 = Theme.Accent, BorderSizePixel = 0, Parent = card },
            { new("UIGradient", { Rotation = 30, Color = ColorSequence.new(WHITE, Color3.fromRGB(40, 40, 50)) }) })
        addMotes(card, 120, 14)
        local body = new("ImageLabel", { AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 30), Size = UDim2.fromOffset(170, 170), BackgroundTransparency = 1, ZIndex = 3, Parent = card })
        task.spawn(function()
            local ok, img = pcall(function() return Players:GetUserThumbnailAsync(plr.UserId, Enum.ThumbnailType.AvatarThumbnail, Enum.ThumbnailSize.Size420x420) end)
            if ok and body.Parent then body.Image = img end
        end)
        local hub = Registry.hub[plr.UserId]
        label(card, plr.DisplayName, 20, Theme.Text, Enum.Font.GothamBlack, { Position = UDim2.fromOffset(0, 204), Size = UDim2.new(1, 0, 0, 24), TextXAlignment = Enum.TextXAlignment.Center })
        label(card, "@" .. plr.Name .. (hub and "  ·  HUB USER" or ""), 12, hub and Theme.Accent or Theme.Sub, Enum.Font.GothamBold, { Position = UDim2.fromOffset(0, 228), Size = UDim2.new(1, 0, 0, 16), TextXAlignment = Enum.TextXAlignment.Center })
        local stats = new("Frame", { Position = UDim2.fromOffset(16, 254), Size = UDim2.new(1, -32, 0, 56), BackgroundTransparency = 1, Parent = card },
            { new("UIGridLayout", { CellSize = UDim2.new(1 / 3, -6, 1, 0), CellPadding = UDim2.fromOffset(8, 0) }) })
        local age = plr.AccountAge
        for _, st in ipairs({ { "ACCOUNT", age >= 365 and (string.format("%.1f", age / 365) .. " yrs") or (age .. " days") }, { "USER ID", tostring(plr.UserId) },
            { "TEAM", plr.Team and plr.Team.Name or "None" } }) do
            local t = new("Frame", { BackgroundColor3 = Theme.Card, Parent = stats }, { corner(12) })
            label(t, st[1], 9, Theme.Sub, Enum.Font.GothamBlack, { Position = UDim2.fromOffset(0, 9), Size = UDim2.new(1, 0, 0, 12), TextXAlignment = Enum.TextXAlignment.Center })
            label(t, st[2], 12, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(4, 26), Size = UDim2.new(1, -8, 0, 18), TextXAlignment = Enum.TextXAlignment.Center, TextScaled = true })
        end
        local btns = new("Frame", { Position = UDim2.fromOffset(16, 322), Size = UDim2.new(1, -32, 0, 82), BackgroundTransparency = 1, Parent = card },
            { new("UIGridLayout", { CellSize = UDim2.new(0.5, -4, 0, 37), CellPadding = UDim2.fromOffset(8, 8) }) })
        local function close()
            play("close")
            tw(card, 0.2, { GroupTransparency = 1 })
            tw(sc, 0.2, { Scale = 0.9 })
            task.delay(0.21, function() card:Destroy() end)
        end
        local function b(text, color, cb)
            local x = new("TextButton", { Text = text, AutoButtonColor = false, BackgroundColor3 = color, TextColor3 = WHITE, Font = Enum.Font.GothamBold, TextSize = 13, Parent = btns }, { corner(11) })
            local bs = new("UIScale", { Parent = x })
            x.MouseEnter:Connect(function() play("hover") tw(bs, 0.15, { Scale = 1.04 }) end)
            x.MouseLeave:Connect(function() tw(bs, 0.15, { Scale = 1 }) end)
            x.MouseButton1Click:Connect(function() play("click") cb() end)
        end
        b("Teleport", Theme.Accent, function() close() tpTo(plr) end)
        b("Spectate", Theme.Card2, function() close() spectate(plr) end)
        b(FriendCache[plr.UserId] and "Friends ✓" or "Add Friend", Theme.Good, function() if sendFriend(plr) then SentTo[plr.UserId] = true notify("Friend request sent", plr.DisplayName) end end)
        b("Close", Theme.Card2, close)
        local x = new("TextButton", { Text = "", AutoButtonColor = false, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -12, 0, 12), Size = UDim2.fromOffset(30, 30),
            BackgroundColor3 = Color3.new(0, 0, 0), BackgroundTransparency = 0.5, ZIndex = 4, Parent = card }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        local xi = makeIcon("close", x, 12, WHITE)
        xi.Position = UDim2.fromScale(0.5, 0.5)
        x.MouseButton1Click:Connect(close)
        draggable(banner, card)
        banner.Active = true
        tw(card, 0.3, { GroupTransparency = 0 })
        tw(sc, 0.5, { Scale = 1 }, Enum.EasingStyle.Back)
    end

    ------------------------------------------------------------ add the controls to the tabs
    local vis = Pages.Visuals
    section(vis, "IMMERSIVE")
    button(vis, "New Year's Eve", "Times Square countdown and the ball drop", function() if State.NYE then State.NYE.open() end end, "globe")
    button(vis, "Cinematic Mode", "Movie bars, no UI, film colours · F1 exits · O orbits", function() if State.Imm then State.Imm.cinematic(true) end end, "eye")
    toggle({ parent = vis, id = "Snowstorm", text = "Snowstorm", desc = "3D snow all around you with winter haze (only you see it)", cb = function(v) if State.Imm then State.Imm.snowstorm(v) end end })
    toggle({ parent = vis, text = "Footstep Puffs", desc = "Little bursts of " .. ((SEASON == "Fall" or SEASON == "Thanksgiving") and "leaves" or "snow") .. " as you walk", default = Saved.puffs == true, silentDefault = true,
        cb = function(v) if State.Imm then State.Imm.setPuffs(v) end end })
    section(vis, "SHOW-OFF")
    toggle({ parent = vis, id = "ScreenSnow", text = "Screen Snow", desc = "Gentle snowfall over your screen", cb = setSnow })
    toggle({ parent = vis, id = "CursorTrail", text = "Cursor Sparkles", desc = "Sparkle trail behind your mouse", cb = function(v) State.CursorTrail = v end })
    section(vis, "AURA · OTHER HUB USERS SEE IT TOO")
    local agrid = new("Frame", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, LayoutOrder = nextO(), Parent = vis },
        { new("UIGridLayout", { CellSize = UDim2.new(1 / 3, -6, 0, 66), CellPadding = UDim2.fromOffset(8, 8), SortOrder = Enum.SortOrder.LayoutOrder }) })
    local achips = {}
    local function markAura()
        for k, c in pairs(achips) do
            local on = k == State.myAura
            tw(c.st, 0.2, { Color = on and Theme.Accent or Theme.Stroke, Transparency = on and 0 or 0.35, Thickness = on and 2 or 1 })
            tw(c.b, 0.2, { BackgroundColor3 = on and Theme.Card2 or Theme.Card })
        end
    end
    local lastAnn = 0
    for i, a in ipairs(AURAS) do
        local bt = new("TextButton", { Text = "", AutoButtonColor = false, BackgroundColor3 = Theme.Card, LayoutOrder = i, Parent = agrid }, { corner(14) })
        local st = stroke(Theme.Stroke, 1, 0.35)
        st.Parent = bt
        label(bt, a[3], 22, WHITE, Enum.Font.GothamBold, { Position = UDim2.fromOffset(0, 8), Size = UDim2.new(1, 0, 0, 28), TextXAlignment = Enum.TextXAlignment.Center })
        label(bt, a[2], 11, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(0, 42), Size = UDim2.new(1, 0, 0, 14), TextXAlignment = Enum.TextXAlignment.Center })
        local bs = new("UIScale", { Parent = bt })
        bt.MouseEnter:Connect(function() play("hover") tw(bs, 0.2, { Scale = 1.06 }, Enum.EasingStyle.Back) end)
        bt.MouseLeave:Connect(function() tw(bs, 0.2, { Scale = 1 }) end)
        bt.MouseButton1Click:Connect(function()
            play(a[1] == "none" and "off" or "on")
            tw(bs, 0.07, { Scale = 0.9 })
            task.delay(0.07, function() tw(bs, 0.45, { Scale = 1 }, Enum.EasingStyle.Elastic) end)
            State.myAura, Saved.aura = a[1], a[1]
            save()
            markAura()
            if a[1] ~= "none" then
                Active.add("aura", a[3] .. " " .. a[2] .. " aura", function() State.myAura, Saved.aura = "none", "none" save() markAura() end)
            else
                Active.remove("aura")
            end
            if tick() - lastAnn > 15 and State.announceNow then lastAnn = tick() State.announceNow() end
        end)
        achips[a[1]] = { b = bt, st = st }
    end
    markAura()
    if State.myAura ~= "none" then
        for _, a in ipairs(AURAS) do if a[1] == State.myAura then Active.add("aura", a[3] .. " " .. a[2] .. " aura", function() State.myAura, Saved.aura = "none", "none" save() markAura() end) end end
    end
    toggle({ parent = Pages.Settings, id = "Rainbow", text = "Rainbow Mode", desc = "The whole hub cycles through colors", cb = function(v)
        State.Rainbow = v
        if v then rainbowBase = Saved.accent else setAccent(rainbowBase or Saved.accent or 1) end
    end })

    ------------------------------------------------------------ live performance graph (Server tab)
    local srv = Pages.Server
    local gcard = new("Frame", { Size = UDim2.new(1, 0, 0, 110), BackgroundColor3 = Theme.Card, LayoutOrder = -1, Parent = srv }, { corner(12), stroke(Theme.Stroke, 1, 0.35) })
    label(gcard, "LIVE FPS", 10, Theme.Sub, Enum.Font.GothamBlack, { Position = UDim2.fromOffset(12, 10), Size = UDim2.fromOffset(100, 12) })
    local gval = label(gcard, "", 11, Theme.Text, Enum.Font.GothamBold, { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -12, 0, 9), Size = UDim2.fromOffset(160, 14), TextXAlignment = Enum.TextXAlignment.Right })
    local area = new("Frame", { Position = UDim2.fromOffset(12, 30), Size = UDim2.new(1, -24, 0, 68), BackgroundTransparency = 1, Parent = gcard })
    local N = 40
    local bars, hist = {}, {}
    for i = 1, N do
        bars[i] = new("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.new((i - 1) / N, 1, 1, 0), Size = UDim2.new(1 / N, -2, 0, 2), BackgroundColor3 = Theme.Accent,
            BorderSizePixel = 0, Parent = area }, { corner(2) })
        hist[i] = 0
    end
    task.spawn(function()
        while Gui.Parent do
            table.remove(hist, 1)
            hist[N] = Stat.fps
            if CurrentTab == "Server" then
                local mx = 60
                for _, v in ipairs(hist) do if v > mx then mx = v end end
                for i, v in ipairs(hist) do
                    local k = v / mx
                    tw(bars[i], 0.25, { Size = UDim2.new(1 / N, -2, math.max(k, 0.03), 0),
                        BackgroundColor3 = v < 30 and Theme.Bad or (v < 50 and (Theme.Gold or Theme.Accent) or Theme.Accent) })
                end
                gval.Text = Stat.fps .. " fps  ·  " .. getPing() .. " ms"
            end
            task.wait(0.5)
        end
    end)
end)()

;(function() -- !char: wear any Roblox user's avatar (client side, synced to everyone running the hub)
    local Char = {}
    State.Char = Char
    State.myChar, State.myCharName = 0, nil
    local KINDS = { Accessory = true, Hat = true, Shirt = true, Pants = true, ShirtGraphic = true, BodyColors = true, CharacterMesh = true }
    local cache, failed, busy, worn = {}, {}, {}, {}

    -- build an appearance model: the normal way first, then piece by piece from the avatar's description
    local function fromDescription(uid)
        local desc
        pcall(function() desc = Players:GetHumanoidDescriptionFromUserId(uid) end)
        if not desc or not game.GetObjects then return nil end
        local m = Instance.new("Model")
        local function grab(id)
            id = tonumber(id)
            if not id or id == 0 then return end
            pcall(function() for _, o in ipairs(game:GetObjects("rbxassetid://" .. id)) do o.Parent = m end end)
        end
        for _, field in ipairs({ "HatAccessory", "HairAccessory", "FaceAccessory", "NeckAccessory", "ShouldersAccessory", "FrontAccessory", "BackAccessory", "WaistAccessory" }) do
            for id in tostring(desc[field] or ""):gmatch("%d+") do grab(id) end
        end
        pcall(function() for _, a in ipairs(desc:GetAccessories(true)) do if a.IsLayered then grab(a.AssetId) end end end)
        grab(desc.Shirt) grab(desc.Pants) grab(desc.GraphicTShirt) grab(desc.Face)
        local bc = Instance.new("BodyColors")
        bc.HeadColor3, bc.TorsoColor3 = desc.HeadColor, desc.TorsoColor
        bc.LeftArmColor3, bc.RightArmColor3 = desc.LeftArmColor, desc.RightArmColor
        bc.LeftLegColor3, bc.RightLegColor3 = desc.LeftLegColor, desc.RightLegColor
        bc.Parent = m
        return m
    end
    local function fetch(uid)
        if cache[uid] then return cache[uid] end
        if failed[uid] and tick() - failed[uid] < 60 then return nil end
        local m
        pcall(function() m = Players:GetCharacterAppearanceAsync(uid) end)
        if not m or #m:GetChildren() == 0 then m = fromDescription(uid) end
        if m then cache[uid] = m else failed[uid] = tick() end
        return m
    end

    local function weld(char, acc)
        local handle = acc:FindFirstChild("Handle")
        if not handle then return end
        handle.CanCollide, handle.Anchored = false, false
        pcall(function() handle.Massless = true handle.CanQuery = false handle.CanTouch = false end)
        local hum = char:FindFirstChildOfClass("Humanoid")
        acc.Parent = char
        if hum then pcall(function() hum:AddAccessory(acc) end) end
        if handle:FindFirstChildWhichIsA("JointInstance") or handle:FindFirstChildWhichIsA("WeldConstraint") then return end
        for _, att in ipairs(handle:GetChildren()) do
            if att:IsA("Attachment") then
                local target = char:FindFirstChild(att.Name, true)
                if target and target:IsA("Attachment") and target.Parent ~= handle then
                    local w = Instance.new("Weld")
                    w.Name, w.Part0, w.Part1 = "AccessoryWeld", handle, target.Parent
                    w.C0, w.C1 = att.CFrame, target.CFrame
                    w.Parent = handle
                    return
                end
            end
        end
        local head = char:FindFirstChild("Head")
        if head then
            local w = Instance.new("Weld")
            w.Part0, w.Part1, w.C1 = handle, head, CFrame.new(0, 0.6, 0)
            w.Parent = handle
        end
    end

    local function restore(plr)
        local r = worn[plr]
        if not r then return end
        worn[plr] = nil
        for _, o in ipairs(r.added) do pcall(function() o:Destroy() end) end
        if r.char and r.char.Parent then
            for _, o in ipairs(r.stash) do pcall(function() o.Parent = r.char end) end
            for part, col in pairs(r.colors) do pcall(function() part.Color = col end) end
            if r.face and r.faceTex then pcall(function() r.face.Texture = r.faceTex end) end
        end
    end
    Char.restore = restore

    local function apply(plr, uid)
        local char = plr.Character
        if not char or not char:FindFirstChildOfClass("Humanoid") then return false end
        local m = fetch(uid)
        if not m or plr.Character ~= char then return false end
        restore(plr)
        local r = { uid = uid, char = char, stash = {}, added = {}, colors = {} }
        worn[plr] = r
        for _, o in ipairs(char:GetChildren()) do
            if KINDS[o.ClassName] then r.stash[#r.stash + 1] = o o.Parent = nil
            elseif o:IsA("BasePart") then r.colors[o] = o.Color end
        end
        local head = char:FindFirstChild("Head")
        r.face = head and head:FindFirstChildOfClass("Decal")
        r.faceTex = r.face and r.face.Texture
        for _, o in ipairs(m:GetDescendants()) do
            if o:IsA("Decal") and (o.Name == "face" or o.Parent == m) and r.face then r.face.Texture = o.Texture end
        end
        for _, o in ipairs(m:GetChildren()) do
            if o:IsA("Accoutrement") then
                local c = o:Clone() weld(char, c) r.added[#r.added + 1] = c
            elseif KINDS[o.ClassName] then
                local c = o:Clone() c.Parent = char r.added[#r.added + 1] = c
                if o:IsA("BodyColors") then
                    local map = { Head = "HeadColor3", Torso = "TorsoColor3", UpperTorso = "TorsoColor3", LowerTorso = "TorsoColor3",
                        ["Left Arm"] = "LeftArmColor3", LeftUpperArm = "LeftArmColor3", LeftLowerArm = "LeftArmColor3", LeftHand = "LeftArmColor3",
                        ["Right Arm"] = "RightArmColor3", RightUpperArm = "RightArmColor3", RightLowerArm = "RightArmColor3", RightHand = "RightArmColor3",
                        ["Left Leg"] = "LeftLegColor3", LeftUpperLeg = "LeftLegColor3", LeftLowerLeg = "LeftLegColor3", LeftFoot = "LeftLegColor3",
                        ["Right Leg"] = "RightLegColor3", RightUpperLeg = "RightLegColor3", RightLowerLeg = "RightLegColor3", RightFoot = "RightLegColor3" }
                    for part in pairs(r.colors) do local k = map[part.Name] if k then pcall(function() part.Color = o[k] end) end end
                end
            end
        end
        return true
    end

    function Char.wear(name)
        name = tostring(name or ""):gsub("^%s*@?", ""):gsub("%s+$", "")
        if name == "" then notify("Usage", "!char <username>  (their username, not display name)") return end
        local uid
        pcall(function() uid = Players:GetUserIdFromNameAsync(name) end)
        if not uid then notify("User not found", "No Roblox account has the username \"" .. name .. "\". Use their username, not their display name.", 5) return end
        local real = name
        pcall(function() real = Players:GetNameFromUserIdAsync(uid) end)
        notify("Loading avatar…", "@" .. real, 2)
        failed[uid] = nil
        if not fetch(uid) then notify("Couldn't load that avatar", "Roblox didn't send @" .. real .. "'s avatar. Try again in a minute.", 5) return end
        State.myChar, State.myCharName = uid, real
        apply(LP, uid)
        Active.add("char", "Wearing @" .. real, function() Char.unwear(true) end)
        if State.announceNow then State.announceNow() end
        notify("Avatar changed", "You're wearing @" .. real .. "'s avatar. Hub users see it too. Say !unchar to go back.", 5)
    end
    function Char.unwear(fromPill)
        if State.myChar == 0 then if not fromPill then notify("You're already in your own avatar") end return end
        State.myChar, State.myCharName = 0, nil
        restore(LP)
        Active.remove("char")
        if State.announceNow then State.announceNow() end
        notify("Back to your avatar", "You're wearing your own avatar again.")
    end

    -- keep everyone in sync: you, plus every hub user in this server who is wearing someone (respawns included)
    task.spawn(function()
        while Gui.Parent do
            local online = State.getOnline and State.getOnline() or {}
            for _, plr in ipairs(Players:GetPlayers()) do
                local want = 0
                if plr == LP then want = State.myChar or 0
                else
                    local e = online[plr.UserId]
                    if e and e.j == game.JobId then want = tonumber(e.c) or 0 end
                end
                local r = worn[plr]
                if Hidden[plr] then
                    -- leave hidden players alone; they get their outfit once you unhide them
                elseif want == 0 then
                    if r then restore(plr) end
                elseif not busy[plr] and (not r or r.uid ~= want or r.char ~= plr.Character) and plr.Character then
                    busy[plr] = true
                    task.spawn(function() pcall(apply, plr, want) busy[plr] = nil end)
                end
            end
            for plr in pairs(worn) do if not plr.Parent then worn[plr] = nil end end
            task.wait(1)
        end
    end)
    onCleanup(function() for plr in pairs(worn) do pcall(restore, plr) end end)
end)()

;(function() -- COUNTRY SPOOFER: !countryspoof
    local LS = game:GetService("LocalizationService")
    local LIST = {}
    for cc, name in ("AF:Afghanistan|AL:Albania|DZ:Algeria|AD:Andorra|AO:Angola|AI:Anguilla|AQ:Antarctica|AG:Antigua and Barbuda|AR:Argentina|AM:Armenia|AW:Aruba|AU:Australia|AT:Austria|AZ:Azerbaijan|BS:Bahamas|BH:Bahrain|BD:Bangladesh|BB:Barbados|BY:Belarus|BE:Belgium|BZ:Belize|BJ:Benin|BM:Bermuda|BT:Bhutan|BO:Bolivia|BA:Bosnia and Herzegovina|BW:Botswana|BV:Bouvet Island|BR:Brazil|IO:British Indian Ocean Territory|BN:Brunei|BG:Bulgaria|BF:Burkina Faso|BI:Burundi|KH:Cambodia|CM:Cameroon|CA:Canada|CV:Cape Verde|BQ:Caribbean NL|KY:Cayman Islands|CF:Central African Rep.|TD:Chad|CL:Chile|CN:China|CX:Christmas Island|CC:Cocos (Keeling) Islands|CO:Colombia|KM:Comoros|CG:Congo|CD:Congo (DRC)|CK:Cook Islands|CR:Costa Rica|HR:Croatia|CU:Cuba|CW:Curaçao|CY:Cyprus|CZ:Czechia|CI:Côte d’Ivoire|DK:Denmark|DJ:Djibouti|DM:Dominica|DO:Dominican Republic|TL:East Timor|EC:Ecuador|EG:Egypt|SV:El Salvador|GQ:Equatorial Guinea|ER:Eritrea|EE:Estonia|SZ:Eswatini (Swaziland)|ET:Ethiopia|FK:Falkland Islands|FO:Faroe Islands|FJ:Fiji|FI:Finland|FR:France|GF:French Guiana|PF:French Polynesia|TF:French S. Terr.|GA:Gabon|GM:Gambia|GE:Georgia|DE:Germany|GH:Ghana|GI:Gibraltar|GR:Greece|GL:Greenland|GD:Grenada|GP:Guadeloupe|GU:Guam|GT:Guatemala|GG:Guernsey|GN:Guinea|GW:Guinea-Bissau|GY:Guyana|HT:Haiti|HM:Heard Island and McDonald Islands|HN:Honduras|HK:Hong Kong|HU:Hungary|IS:Iceland|IN:India|ID:Indonesia|IR:Iran|IQ:Iraq|IE:Ireland|IM:Isle of Man|IL:Israel|IT:Italy|JM:Jamaica|JP:Japan|JE:Jersey|JO:Jordan|KZ:Kazakhstan|KE:Kenya|KI:Kiribati|KW:Kuwait|KG:Kyrgyzstan|LA:Laos|LV:Latvia|LB:Lebanon|LS:Lesotho|LR:Liberia|LY:Libya|LI:Liechtenstein|LT:Lithuania|LU:Luxembourg|MO:Macau|MG:Madagascar|MW:Malawi|MY:Malaysia|MV:Maldives|ML:Mali|MT:Malta|MH:Marshall Islands|MQ:Martinique|MR:Mauritania|MU:Mauritius|YT:Mayotte|MX:Mexico|FM:Micronesia|MD:Moldova|MC:Monaco|MN:Mongolia|ME:Montenegro|MS:Montserrat|MA:Morocco|MZ:Mozambique|MM:Myanmar (Burma)|NA:Namibia|NR:Nauru|NP:Nepal|NL:Netherlands|NC:New Caledonia|NZ:New Zealand|NI:Nicaragua|NE:Niger|NG:Nigeria|NU:Niue|NF:Norfolk Island|KP:North Korea|MK:North Macedonia|MP:Northern Mariana Islands|NO:Norway|OM:Oman|PK:Pakistan|PW:Palau|PS:Palestine|PA:Panama|PG:Papua New Guinea|PY:Paraguay|PE:Peru|PH:Philippines|PN:Pitcairn|PL:Poland|PT:Portugal|PR:Puerto Rico|QA:Qatar|RO:Romania|RU:Russia|RW:Rwanda|RE:Réunion|AS:Samoa (American)|WS:Samoa (western)|SM:San Marino|ST:Sao Tome and Principe|SA:Saudi Arabia|SN:Senegal|RS:Serbia|SC:Seychelles|SL:Sierra Leone|SG:Singapore|SK:Slovakia|SI:Slovenia|SB:Solomon Islands|SO:Somalia|ZA:South Africa|GS:South Georgia and the South Sandwich Islands|KR:South Korea|SS:South Sudan|ES:Spain|LK:Sri Lanka|BL:St Barthelemy|SH:St Helena|KN:St Kitts and Nevis|LC:St Lucia|SX:St Maarten (Dutch)|MF:St Martin (French)|PM:St Pierre and Miquelon|VC:St Vincent|SD:Sudan|SR:Suriname|SJ:Svalbard and Jan Mayen|SE:Sweden|CH:Switzerland|SY:Syria|TW:Taiwan|TJ:Tajikistan|TZ:Tanzania|TH:Thailand|TG:Togo|TK:Tokelau|TO:Tonga|TT:Trinidad and Tobago|TN:Tunisia|TR:Turkey|TM:Turkmenistan|TC:Turks and Caicos Is|TV:Tuvalu|UM:US minor outlying islands|UG:Uganda|UA:Ukraine|AE:United Arab Emirates|GB:United Kingdom|US:United States|UY:Uruguay|UZ:Uzbekistan|VU:Vanuatu|VA:Vatican City|VE:Venezuela|VN:Vietnam|VG:Virgin Islands (UK)|VI:Virgin Islands (US)|WF:Wallis and Futuna|EH:Western Sahara|YE:Yemen|ZM:Zambia|ZW:Zimbabwe|AX:Åland Islands"):gmatch("(%u%u):([^|]+)") do LIST[#LIST + 1] = { cc = cc, name = name } end
    local NAMES = {}
    for _, c in ipairs(LIST) do NAMES[c.cc] = c.name end
    local function flag(cc)
        if type(cc) ~= "string" or #cc ~= 2 then return "" end
        cc = cc:upper()
        local ok, s = pcall(utf8.char, 0x1F1E6 + cc:byte(1) - 65, 0x1F1E6 + cc:byte(2) - 65)
        return ok and s or ""
    end
    State.countryFlag = flag

    -- your real country (asked before any spoof is active)
    local real, realLocale
    pcall(function() realLocale = LS.RobloxLocaleId end)
    pcall(function() real = LS:GetCountryRegionForPlayerAsync(LP) end)
    if type(real) ~= "string" or #real ~= 2 then real = realLocale and realLocale:match("%-(%a%a)$") end
    real = real and real:upper() or nil

    -- hooks: games that look up your country on YOUR device get the spoofed one (installed once, even if the hub is re-run)
    ENV.HH_Spoof = Saved.country
    local hooked = ENV.HH_SpoofHooked == true
    if not hooked and hookmetamethod and getnamecallmethod and checkcaller then
        local ok = pcall(function()
            local oldNC
            oldNC = hookmetamethod(game, "__namecall", function(self, ...)
                if ENV.HH_Spoof and self == LS and not checkcaller() and getnamecallmethod() == "GetCountryRegionForPlayerAsync" then
                    return ENV.HH_Spoof
                end
                return oldNC(self, ...)
            end)
            local oldIdx
            oldIdx = hookmetamethod(game, "__index", function(self, key)
                if ENV.HH_Spoof and self == LS and (key == "RobloxLocaleId" or key == "SystemLocaleId") and not checkcaller() then
                    local v = oldIdx(self, key)
                    return (tostring(v):match("^(%a+)") or "en") .. "-" .. ENV.HH_Spoof:lower()
                end
                return oldIdx(self, key)
            end)
        end)
        if ok then ENV.HH_SpoofHooked = true hooked = true end
    end
    onCleanup(function() ENV.HH_Spoof = nil end)

    function State.myCountry() return Saved.country or real end
    function State.flagFor(plr)
        if plr == LP then return flag(State.myCountry()) end
        local e = State.getOnline and State.getOnline()[plr.UserId]
        return e and e.f and flag(e.f) or nil
    end

    ------------------------------------------------------------ window
    local W, H = 320, 452
    local win = new("Frame", { Name = "CountrySpoofer", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.52), Size = UDim2.fromOffset(W, H),
        BackgroundColor3 = Theme.Bg, Visible = false, ZIndex = 41, Active = true, Parent = Gui }, { corner(16) })
    local scale = new("UIScale", { Scale = 0.85, Parent = win })
    local wst = new("UIStroke", { Color = Theme.Accent, Thickness = 1.5, Transparency = 0.35, Parent = win })
    onAccent(function(a) wst.Color = a end)
    local isOpen = false
    local head = new("Frame", { Size = UDim2.new(1, 0, 0, 54), BackgroundColor3 = Theme.Bar, Parent = win }, { corner(16) })
    new("Frame", { Position = UDim2.new(0, 0, 1, -16), Size = UDim2.new(1, 0, 0, 16), BackgroundColor3 = Theme.Bar, BorderSizePixel = 0, Parent = head })
    local badge = new("Frame", { Position = UDim2.fromOffset(14, 11), Size = UDim2.fromOffset(32, 32), BackgroundColor3 = Theme.Accent, Parent = head }, { corner(9) })
    onAccent(function(a) badge.BackgroundColor3 = a end)
    local bi = makeIcon("globe", badge, 16, Color3.new(1, 1, 1)) bi.Position = UDim2.fromScale(0.5, 0.5)
    label(head, "Country Spoofer", 15, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(56, 11), Size = UDim2.fromOffset(200, 18) })
    label(head, "Real: " .. (real and (flag(real) .. " " .. (NAMES[real] or real)) or "unknown"), 11, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(56, 29), Size = UDim2.fromOffset(210, 14), TextTruncate = Enum.TextTruncate.AtEnd })
    local x = new("TextButton", { Text = "", AutoButtonColor = false, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -12, 0.5, 0), Size = UDim2.fromOffset(30, 30),
        BackgroundColor3 = Theme.Card2, BackgroundTransparency = 1, Parent = head }, { corner(8) })
    local xi = makeIcon("close", x, 14, Theme.Sub) xi.Position = UDim2.fromScale(0.5, 0.5)
    x.MouseEnter:Connect(function() play("hover") tw(x, 0.15, { BackgroundTransparency = 0 }) end)
    x.MouseLeave:Connect(function() tw(x, 0.15, { BackgroundTransparency = 1 }) end)
    draggable(head, win)

    -- current
    local cur = new("Frame", { Position = UDim2.fromOffset(12, 64), Size = UDim2.fromOffset(W - 24, 64), BackgroundColor3 = Theme.Card, Parent = win }, { corner(12) })
    local bigFlag = label(cur, "", 34, Color3.new(1, 1, 1), Enum.Font.GothamBold, { Position = UDim2.fromOffset(12, 0), Size = UDim2.fromOffset(52, 64), TextXAlignment = Enum.TextXAlignment.Center })
    local flagScale = new("UIScale", { Parent = bigFlag })
    local curT = label(cur, "", 15, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(70, 13), Size = UDim2.new(1, -170, 0, 18), TextTruncate = Enum.TextTruncate.AtEnd })
    local curS = label(cur, "", 11, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(70, 33), Size = UDim2.new(1, -170, 0, 14) })
    local reset = new("TextButton", { Text = "Use real", AutoButtonColor = false, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -10, 0.5, 0), Size = UDim2.fromOffset(84, 32),
        BackgroundColor3 = Theme.Card2, TextColor3 = Theme.Text, Font = Enum.Font.GothamBold, TextSize = 12, Parent = cur }, { corner(9) })

    -- search
    local sb = new("Frame", { Position = UDim2.fromOffset(12, 138), Size = UDim2.fromOffset(W - 24, 36), BackgroundColor3 = Theme.Card, Parent = win }, { corner(10) })
    local sst = stroke(Theme.Stroke, 1, 0.3) sst.Parent = sb
    local sic = makeIcon("search", sb, 14, Theme.Sub) sic.Position = UDim2.new(0, 18, 0.5, 0)
    local search = new("TextBox", { BackgroundTransparency = 1, Position = UDim2.fromOffset(34, 0), Size = UDim2.new(1, -44, 1, 0), Font = Enum.Font.GothamMedium, TextSize = 13, Text = "",
        PlaceholderText = "Search " .. #LIST .. " countries...", PlaceholderColor3 = Theme.Sub, TextColor3 = Theme.Text, TextXAlignment = Enum.TextXAlignment.Left, ClearTextOnFocus = false, Parent = sb })
    search.Focused:Connect(function() tw(sst, 0.2, { Color = Theme.Accent, Transparency = 0 }) end)
    search.FocusLost:Connect(function() tw(sst, 0.2, { Color = Theme.Stroke, Transparency = 0.3 }) end)

    -- list
    local scroll = new("ScrollingFrame", { Position = UDim2.fromOffset(12, 182), Size = UDim2.fromOffset(W - 24, H - 182 - 44), BackgroundTransparency = 1, BorderSizePixel = 0,
        ScrollBarThickness = 3, ScrollBarImageColor3 = Theme.Sub, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y, ScrollingDirection = Enum.ScrollingDirection.Y, Parent = win },
        { new("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }), new("UIPadding", { PaddingRight = UDim.new(0, 6) }) })
    label(win, "Shows on your hub nametag for every hub user, and in games that check your country on your own device.", 10, Theme.Sub, Enum.Font.GothamMedium,
        { Position = UDim2.fromOffset(14, H - 40), Size = UDim2.new(1, -28, 0, 32), TextWrapped = true, TextXAlignment = Enum.TextXAlignment.Center })

    local rows = {}
    local function paintRows()
        local sel = Saved.country
        for _, r in ipairs(rows) do
            local on = r.cc == sel
            r.b.BackgroundColor3 = on and Theme.Accent or Theme.Card
            r.code.TextColor3 = on and Color3.new(1, 1, 1) or Theme.Sub
        end
    end
    local function drawCurrent(pop)
        local cc = State.myCountry()
        bigFlag.Text = flag(cc)
        curT.Text = cc and (NAMES[cc] or cc) or "Unknown"
        curS.Text = Saved.country and "Spoofed" or "Your real country"
        curS.TextColor3 = Saved.country and Theme.Accent or Theme.Sub
        reset.Visible = Saved.country ~= nil
        if pop then flagScale.Scale = 0.5 tw(flagScale, 0.45, { Scale = 1 }, Enum.EasingStyle.Back) end
    end
    local function choose(cc)
        Saved.country = (cc and cc ~= real) and cc or nil
        ENV.HH_Spoof = Saved.country
        save()
        drawCurrent(true)
        paintRows()
        if State.announceNow then State.announceNow() end
        if Saved.country then
            Active.add("country", flag(cc) .. " " .. (NAMES[cc] or cc), function() choose(nil) end)
            notify("Country spoofed", flag(cc) .. " " .. (NAMES[cc] or cc) .. (hooked and "" or " · your executor can't hook games, so only hub users will see it"), 5)
        else
            Active.remove("country")
            notify("Country reset", "Back to " .. (real and (flag(real) .. " " .. (NAMES[real] or real)) or "your real country"))
        end
    end
    State.setCountry = choose
    reset.MouseButton1Click:Connect(function() play("click") choose(nil) end)
    for i, c in ipairs(LIST) do
        local b = new("TextButton", { Text = "", AutoButtonColor = false, Size = UDim2.new(1, 0, 0, 34), BackgroundColor3 = Theme.Card, LayoutOrder = i, Parent = scroll }, { corner(8) })
        label(b, flag(c.cc), 18, Color3.new(1, 1, 1), Enum.Font.GothamBold, { Position = UDim2.fromOffset(8, 0), Size = UDim2.fromOffset(28, 34), TextXAlignment = Enum.TextXAlignment.Center })
        label(b, c.name, 13, Theme.Text, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(42, 0), Size = UDim2.new(1, -90, 1, 0), TextTruncate = Enum.TextTruncate.AtEnd })
        local code = label(b, c.cc, 11, Theme.Sub, Enum.Font.GothamBold, { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -10, 0, 0), Size = UDim2.fromOffset(30, 34), TextXAlignment = Enum.TextXAlignment.Right })
        b.MouseEnter:Connect(function() play("hover") if c.cc ~= Saved.country then tw(b, 0.15, { BackgroundColor3 = Theme.Card2 }) end end)
        b.MouseLeave:Connect(function() if c.cc ~= Saved.country then tw(b, 0.2, { BackgroundColor3 = Theme.Card }) end end)
        b.MouseButton1Click:Connect(function() play("click") choose(c.cc) end)
        rows[#rows + 1] = { b = b, code = code, cc = c.cc, key = (c.name .. " " .. c.cc):lower() }
    end
    search:GetPropertyChangedSignal("Text"):Connect(function()
        if search:IsFocused() then play("type") end
        local q = search.Text:lower():gsub("^%s+", ""):gsub("%s+$", "")
        for _, r in ipairs(rows) do r.b.Visible = q == "" or r.key:find(q, 1, true) ~= nil end
        scroll.CanvasPosition = Vector2.new()
    end)
    drawCurrent(false)
    paintRows()
    if Saved.country then Active.add("country", flag(Saved.country) .. " " .. (NAMES[Saved.country] or Saved.country), function() choose(nil) end) end

    function State.closeCountryGui()
        if not isOpen then return end
        isOpen = false
        tw(scale, 0.16, { Scale = 0.85 })
        task.delay(0.17, function() if not isOpen then win.Visible = false end end)
    end
    function State.openCountryGui()
        if isOpen then return end
        isOpen = true
        win.Visible = true
        scale.Scale = 0.85
        tw(scale, 0.4, { Scale = 1 }, Enum.EasingStyle.Back)
        -- jump the list to the selected country
        task.defer(function()
            for _, r in ipairs(rows) do
                if r.cc == State.myCountry() and r.b.Visible then
                    scroll.CanvasPosition = Vector2.new(0, math.max(0, r.b.AbsolutePosition.Y - scroll.AbsolutePosition.Y + scroll.CanvasPosition.Y - 80))
                    break
                end
            end
        end)
    end
    x.MouseButton1Click:Connect(function() play("click") State.closeCountryGui() end)
end)()

do local funOk, funErr = pcall(function() -- FUN PACK: movement toys, tools, effects (trails / fireworks / confetti / entrances synced to hub users)
    local F = {}
    State.Fun = F
    local WHITE = Color3.new(1, 1, 1)
    local SPARK = "rbxasset://textures/particles/sparkles_main.dds"
    local FX = new("Folder", { Name = "HH_FX", Parent = workspace })
    onCleanup(function() pcall(function() FX:Destroy() end) end)
    local function rootOf(plr) local c = plr and plr.Character return c and c:FindFirstChild("HumanoidRootPart") end
    local function seqOf(cols)
        local kp = {}
        for i, c in ipairs(cols) do kp[i] = ColorSequenceKeypoint.new((i - 1) / math.max(#cols - 1, 1), c) end
        if #kp == 1 then kp[2] = ColorSequenceKeypoint.new(1, cols[1]) end
        return ColorSequence.new(kp)
    end
    local function anchorAt(pos)
        return new("Part", { Anchored = true, CanCollide = false, CanQuery = false, CanTouch = false, Transparency = 1, Size = Vector3.new(0.2, 0.2, 0.2), CFrame = CFrame.new(pos), Parent = FX })
    end
    local function burst(pos, cols, count, speed, size, life)
        local p = anchorAt(pos)
        local e = new("ParticleEmitter", { Texture = SPARK, Color = seqOf(cols), Rate = 0, Speed = NumberRange.new(speed * 0.6, speed), SpreadAngle = Vector2.new(180, 180),
            Lifetime = NumberRange.new(life * 0.7, life), Size = NumberSequence.new({ NumberSequenceKeypoint.new(0, size), NumberSequenceKeypoint.new(1, 0) }),
            Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0), NumberSequenceKeypoint.new(1, 1) }), LightEmission = 1, Drag = 2.5,
            Acceleration = Vector3.new(0, -12, 0), Parent = p })
        e:Emit(count)
        game:GetService("Debris"):AddItem(p, life + 0.5)
    end
    local function ring(pos, col, size, t)
        local r = new("Part", { Anchored = true, CanCollide = false, CanQuery = false, CanTouch = false, Material = Enum.Material.Neon, Color = col, Shape = Enum.PartType.Cylinder,
            Size = Vector3.new(0.3, 2, 2), CFrame = CFrame.new(pos) * CFrame.Angles(0, 0, math.rad(90)), Transparency = 0.2, Parent = FX })
        tw(r, t, { Size = Vector3.new(0.15, size, size), Transparency = 1 }, Enum.EasingStyle.Quint)
        game:GetService("Debris"):AddItem(r, t + 0.1)
    end
    local function beam(pos, col, h, t)
        local b = new("Part", { Anchored = true, CanCollide = false, CanQuery = false, CanTouch = false, Material = Enum.Material.Neon, Color = col, Shape = Enum.PartType.Cylinder,
            Size = Vector3.new(h, 0.4, 0.4), CFrame = CFrame.new(pos + Vector3.new(0, h / 2 - 3, 0)) * CFrame.Angles(0, 0, math.rad(90)), Transparency = 0.15, Parent = FX })
        tw(b, 0.25, { Size = Vector3.new(h, 4, 4) }, Enum.EasingStyle.Back)
        task.delay(0.25, function() tw(b, t, { Size = Vector3.new(h, 0.1, 0.1), Transparency = 1 }, Enum.EasingStyle.Quint) end)
        game:GetService("Debris"):AddItem(b, t + 0.4)
    end

    ------------------------------------------------------------ effects (also played for other hub users)
    local PARTY = { Color3.fromRGB(255, 80, 90), Color3.fromRGB(255, 210, 80), Color3.fromRGB(80, 220, 140), Color3.fromRGB(80, 160, 255), Color3.fromRGB(200, 120, 255) }
    function F.fireworks(plr)
        local r = rootOf(plr)
        if not r then return end
        for i = 1, 5 do
            task.delay((i - 1) * 0.35, function()
                local base = r.Parent and r.Position or nil
                if not base then return end
                local pos = base + Vector3.new(math.random(-10, 10), math.random(14, 22), math.random(-10, 10))
                local c = PARTY[math.random(#PARTY)]
                local trailP = anchorAt(base)
                tw(trailP, 0.35, { CFrame = CFrame.new(pos) }, Enum.EasingStyle.Quad)
                local te = new("ParticleEmitter", { Texture = SPARK, Color = ColorSequence.new(c), Rate = 120, Lifetime = NumberRange.new(0.3), Speed = NumberRange.new(0),
                    Size = NumberSequence.new(0.5, 0), LightEmission = 1, Parent = trailP })
                task.delay(0.35, function()
                    te.Enabled = false
                    burst(pos, { c, WHITE, c }, 90, 30, 1.1, 1.4)
                    ring(pos, c, 14, 0.7)
                end)
                game:GetService("Debris"):AddItem(trailP, 1.2)
            end)
        end
    end
    function F.confetti(plr)
        local r = rootOf(plr)
        if not r then return end
        burst(r.Position + Vector3.new(0, 3, 0), PARTY, 160, 26, 0.6, 2.2)
        if plr == LP then -- screen confetti too
            for _ = 1, 70 do
                local c = PARTY[math.random(#PARTY)]
                local f = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(math.random(), 0, 0, -20), Size = UDim2.fromOffset(math.random(6, 11), math.random(10, 16)),
                    Rotation = math.random(0, 360), BackgroundColor3 = c, BorderSizePixel = 0, ZIndex = 90, Parent = Gui })
                local tt = 1.6 + math.random() * 1.4
                tw(f, tt, { Position = UDim2.new(math.random(), 0, 1, 30), Rotation = f.Rotation + math.random(-540, 540) }, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
                game:GetService("Debris"):AddItem(f, tt + 0.1)
            end
        end
    end
    function F.combo(plr)
        local r = rootOf(plr)
        if not r then return end
        if plr == LP then
            local hum = getHum()
            if hum then hum.Jump = true end
            task.delay(0.15, function()
                local t0 = tick()
                local cn
                cn = RunService.Heartbeat:Connect(function(dt)
                    local rr = getRoot()
                    if not rr or tick() - t0 > 0.9 then cn:Disconnect() return end
                    rr.CFrame = rr.CFrame * CFrame.Angles(0, dt * math.pi * 4.4, 0)
                end)
            end)
        end
        task.delay(0.5, function() F.confetti(plr) end)
        task.delay(0.9, function() F.fireworks(plr) end)
    end
    local ENTRANCES = {
        snow = { Color3.fromRGB(235, 245, 255), Color3.fromRGB(140, 200, 255) },
        lightning = { Color3.fromRGB(255, 240, 120), Color3.fromRGB(255, 255, 255) },
        portal = { Color3.fromRGB(170, 90, 255), Color3.fromRGB(80, 220, 255) },
        fire = { Color3.fromRGB(255, 150, 40), Color3.fromRGB(255, 60, 40) },
        candy = { Color3.fromRGB(230, 40, 60), Color3.fromRGB(255, 255, 255) },
    }
    F.ENTRANCES = ENTRANCES
    function F.entrance(plr, style)
        local cols = ENTRANCES[style or ""] or ENTRANCES.snow
        local r = rootOf(plr)
        if not r then return end
        local pos = r.Position
        beam(pos, cols[1], 60, 1.1)
        ring(pos - Vector3.new(0, 2.8, 0), cols[2], 26, 0.9)
        task.delay(0.15, function() ring(pos - Vector3.new(0, 2.8, 0), cols[1], 16, 0.8) end)
        burst(pos, { cols[1], WHITE, cols[2] }, 140, 28, 0.8, 1.6)
        local light = new("PointLight", { Color = cols[1], Brightness = 6, Range = 22, Parent = r })
        tw(light, 1.4, { Brightness = 0 })
        game:GetService("Debris"):AddItem(light, 1.5)
    end

    ------------------------------------------------------------ trails (hub users see each other's)
    local TRAILS = {
        rainbow = { Color3.fromRGB(255, 70, 90), Color3.fromRGB(255, 200, 70), Color3.fromRGB(90, 230, 120), Color3.fromRGB(70, 160, 255), Color3.fromRGB(190, 110, 255) },
        snow = { WHITE, Color3.fromRGB(170, 215, 255) },
        fire = { Color3.fromRGB(255, 220, 90), Color3.fromRGB(255, 120, 40), Color3.fromRGB(220, 40, 30) },
        gold = { Color3.fromRGB(255, 240, 170), Color3.fromRGB(240, 180, 50) },
        ocean = { Color3.fromRGB(120, 230, 255), Color3.fromRGB(40, 110, 230) },
        candy = { Color3.fromRGB(230, 40, 60), WHITE, Color3.fromRGB(40, 170, 90) },
        galaxy = { Color3.fromRGB(120, 70, 255), Color3.fromRGB(240, 110, 220), Color3.fromRGB(80, 200, 255) },
    }
    F.TRAILS = TRAILS
    State.myTrail = TRAILS[Saved.trail or ""] and Saved.trail or nil
    local trails = {}
    local function dropTrail(plr)
        local t = trails[plr]
        if t then for _, o in ipairs(t.objs) do pcall(function() o:Destroy() end) end trails[plr] = nil end
    end
    local function putTrail(plr, style)
        dropTrail(plr)
        local r = rootOf(plr)
        if not r then return end
        local a0 = new("Attachment", { Name = "HH_T0", Position = Vector3.new(0, 0.9, 0), Parent = r })
        local a1 = new("Attachment", { Name = "HH_T1", Position = Vector3.new(0, -1.3, 0), Parent = r })
        local tr = new("Trail", { Attachment0 = a0, Attachment1 = a1, Color = seqOf(TRAILS[style]), Lifetime = 0.7, LightEmission = 0.7, MinLength = 0.05, FaceCamera = true,
            Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.15), NumberSequenceKeypoint.new(1, 1) }),
            WidthScale = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(1, 0.2) }), Parent = r })
        trails[plr] = { style = style, root = r, objs = { a0, a1, tr } }
    end
    function F.setTrail(style)
        if style and not TRAILS[style] then return false end
        State.myTrail, Saved.trail = style, style or "none"
        save()
        if style then Active.add("trail", style:sub(1, 1):upper() .. style:sub(2) .. " trail", function() F.setTrail(nil) end) else Active.remove("trail") end
        if State.announceNow then State.announceNow() end
        return true
    end
    if State.myTrail then Active.add("trail", State.myTrail:sub(1, 1):upper() .. State.myTrail:sub(2) .. " trail", function() F.setTrail(nil) end) end
    task.spawn(function()
        while Gui.Parent do
            local online = State.getOnline and State.getOnline() or {}
            for _, plr in ipairs(Players:GetPlayers()) do
                local want
                if plr == LP then want = State.myTrail
                else local e = online[plr.UserId] if e and e.j == game.JobId and TRAILS[e.tr or ""] then want = e.tr end end
                if Hidden[plr] then want = nil end
                local t = trails[plr]
                if not want then if t then dropTrail(plr) end
                elseif not t or t.style ~= want or not t.root.Parent or t.root ~= rootOf(plr) then putTrail(plr, want) end
            end
            for plr in pairs(trails) do if not plr.Parent then dropTrail(plr) end end
            task.wait(1)
        end
    end)
    onCleanup(function() for plr in pairs(trails) do dropTrail(plr) end end)

    ------------------------------------------------------------ movement toys (each one is a toggle with a pill to stop it)
    local toys = {}
    local function toy(id, labelText, start)
        if toys[id] then toys[id]() return false end
        local stopFn = start()
        toys[id] = function()
            toys[id] = nil
            pcall(stopFn)
            Active.remove(id)
        end
        Active.add(id, labelText, function() if toys[id] then local f = toys[id] toys[id] = nil pcall(stopFn) end end)
        return true
    end
    F.toy = toy
    function F.jetpack()
        return toy("jetpack", "Jetpack · hold Space", function()
            local holding = false
            local fire
            local c1 = UIS.InputBegan:Connect(function(i, gp) if not gp and i.KeyCode == Enum.KeyCode.Space then holding = true end end)
            local c2 = UIS.InputEnded:Connect(function(i) if i.KeyCode == Enum.KeyCode.Space then holding = false end end)
            local c3 = RunService.Heartbeat:Connect(function()
                local r = getRoot()
                if not r then return end
                if not fire or fire.Parent ~= r then
                    if fire then fire:Destroy() end
                    fire = new("ParticleEmitter", { Texture = "rbxasset://textures/particles/fire_main.dds", Color = seqOf({ Color3.fromRGB(255, 220, 120), Color3.fromRGB(255, 90, 40) }),
                        Rate = 0, Lifetime = NumberRange.new(0.25, 0.4), Speed = NumberRange.new(10, 14), EmissionDirection = Enum.NormalId.Bottom, LightEmission = 1,
                        Size = NumberSequence.new(1.2, 0), Parent = r })
                end
                local up = holding or State.flyUp
                fire.Rate = up and 90 or 0
                if up then local v = r.AssemblyLinearVelocity r.AssemblyLinearVelocity = Vector3.new(v.X, math.max(v.Y, 38), v.Z) end
            end)
            return function() c1:Disconnect() c2:Disconnect() c3:Disconnect() if fire then fire:Destroy() end end
        end)
    end
    function F.float()
        return toy("float", "Floating", function()
            local r0 = getRoot()
            local y0 = r0 and r0.Position.Y or 0
            local c = RunService.Heartbeat:Connect(function()
                local r = getRoot()
                if not r then return end
                local v = r.AssemblyLinearVelocity
                r.AssemblyLinearVelocity = Vector3.new(v.X, (y0 - r.Position.Y) * 10, v.Z)
            end)
            return function() c:Disconnect() end
        end)
    end
    function F.doublejump()
        return toy("djump", "Double jump", function()
            local used = false
            local c1 = UIS.JumpRequest:Connect(function()
                local h, r = getHum(), getRoot()
                if not h or not r then return end
                local st = h:GetState()
                if (st == Enum.HumanoidStateType.Freefall or st == Enum.HumanoidStateType.Jumping) and not used then
                    used = true
                    local v = r.AssemblyLinearVelocity
                    r.AssemblyLinearVelocity = Vector3.new(v.X, 52, v.Z)
                    burst(r.Position - Vector3.new(0, 2.5, 0), { WHITE, Color3.fromRGB(170, 215, 255) }, 30, 10, 0.5, 0.6)
                end
            end)
            local c2 = RunService.Heartbeat:Connect(function()
                local h = getHum()
                if h and h.FloorMaterial ~= Enum.Material.Air then used = false end
            end)
            return function() c1:Disconnect() c2:Disconnect() end
        end)
    end
    function F.glide()
        return toy("glide", "Gliding", function()
            local c = RunService.Heartbeat:Connect(function()
                local r = getRoot()
                if not r then return end
                local v = r.AssemblyLinearVelocity
                if v.Y < -14 then r.AssemblyLinearVelocity = Vector3.new(v.X, -14, v.Z) end
            end)
            return function() c:Disconnect() end
        end)
    end
    function F.sprint()
        return toy("sprint", "Sprint · hold Shift", function()
            local held = false
            local c1 = UIS.InputBegan:Connect(function(i, gp) if not gp and (i.KeyCode == Enum.KeyCode.LeftShift or i.KeyCode == Enum.KeyCode.RightShift) then held = true end end)
            local c2 = UIS.InputEnded:Connect(function(i) if i.KeyCode == Enum.KeyCode.LeftShift or i.KeyCode == Enum.KeyCode.RightShift then held = false local h = getHum() if h then h.WalkSpeed = State.WS or 16 end end end)
            local c3 = RunService.Heartbeat:Connect(function() if held then local h = getHum() if h then h.WalkSpeed = (State.WS or 16) * 1.9 end end end)
            return function() c1:Disconnect() c2:Disconnect() c3:Disconnect() local h = getHum() if h then h.WalkSpeed = State.WS or 16 end end
        end)
    end
    function F.bounce()
        return toy("bounce", "Bouncing", function()
            local c = RunService.Heartbeat:Connect(function()
                local h = getHum()
                if h and h.FloorMaterial ~= Enum.Material.Air then h.Jump = true end
            end)
            return function() c:Disconnect() end
        end)
    end
    function F.earthquake()
        local t0 = tick()
        pcall(function() RunService:UnbindFromRenderStep("HH_Shake") end)
        RunService:BindToRenderStep("HH_Shake", Enum.RenderPriority.Camera.Value + 1, function()
            local k = 1 - (tick() - t0) / 4
            if k <= 0 then RunService:UnbindFromRenderStep("HH_Shake") return end
            local cam = workspace.CurrentCamera
            cam.CFrame = cam.CFrame * CFrame.new((math.random() - 0.5) * k * 0.9, (math.random() - 0.5) * k * 0.9, 0) * CFrame.Angles(0, 0, (math.random() - 0.5) * k * 0.03)
        end)
    end
    function F.rain()
        return toy("rain", "Rain", function()
            local p = anchorAt(workspace.CurrentCamera.CFrame.Position)
            p.Size = Vector3.new(80, 1, 80)
            new("ParticleEmitter", { Texture = SPARK, Color = ColorSequence.new(Color3.fromRGB(170, 200, 235)), Rate = 900, Lifetime = NumberRange.new(0.8, 1),
                Speed = NumberRange.new(70, 85), EmissionDirection = Enum.NormalId.Bottom, Size = NumberSequence.new(0.12), Transparency = NumberSequence.new(0.35),
                Squash = NumberSequence.new(-3.5), Orientation = Enum.ParticleOrientation.VelocityParallel, Shape = Enum.ParticleEmitterShape.Box, Parent = p })
            local c = RunService.RenderStepped:Connect(function() p.CFrame = CFrame.new(workspace.CurrentCamera.CFrame.Position + Vector3.new(0, 30, 0)) end)
            return function() c:Disconnect() p:Destroy() end
        end)
    end

    ------------------------------------------------------------ little tools
    function F.timer(sec)
        sec = math.clamp(math.floor(sec), 1, 86400)
        Active.remove("timer")
        local tok = {}
        F.timerTok = tok
        local endAt = tick() + sec
        local function fmt(s) s = math.max(0, math.ceil(s)) return s >= 3600 and ("%d:%02d:%02d"):format(s // 3600, s % 3600 // 60, s % 60) or ("%d:%02d"):format(s // 60, s % 60) end
        Active.add("timer", "Timer " .. fmt(sec), function() F.timerTok = nil end)
        task.spawn(function()
            while F.timerTok == tok do
                local left = endAt - tick()
                if left <= 0 then
                    Active.remove("timer")
                    for i = 1, 3 do task.delay(i * 0.25, function() play("on") end) end
                    notify("⏰ Timer done", fmt(sec) .. " is up!", 6)
                    F.timerTok = nil
                    return
                end
                Active.add("timer", "Timer " .. fmt(left), function() F.timerTok = nil end)
                task.wait(0.5)
            end
        end)
    end
    function F.stopwatch()
        if F.swTok then
            local t = tick() - F.swStart
            F.swTok = nil
            Active.remove("stopwatch")
            notify("⏱ Stopwatch", ("%d:%05.2f"):format(t // 60, t % 60), 6)
            return
        end
        local tok = {}
        F.swTok, F.swStart = tok, tick()
        task.spawn(function()
            while F.swTok == tok do
                local t = tick() - F.swStart
                Active.add("stopwatch", ("Stopwatch %d:%04.1f"):format(t // 60, t % 60), function() F.stopwatch() end)
                task.wait(0.1)
            end
        end)
    end

    ------------------------------------------------------------ chat log window
    local log = {}
    local function addLine(who, msg)
        log[#log + 1] = { who = who, msg = msg, t = os.date("%H:%M") }
        if #log > 150 then table.remove(log, 1) end
        if F.onLog then pcall(F.onLog) end
    end
    pcall(function()
        local TCS = game:GetService("TextChatService")
        bind(TCS.MessageReceived, function(m)
            local src = m.TextSource
            local plr = src and Players:GetPlayerByUserId(src.UserId)
            if plr then addLine(plr.DisplayName, m.Text) end
        end)
    end)
    local function hookLegacy(plr) bind(plr.Chatted, function(msg) if not game:GetService("TextChatService").ChatVersion.Name:find("TextChatService") then addLine(plr.DisplayName, msg) end end) end
    pcall(function() for _, p in ipairs(Players:GetPlayers()) do hookLegacy(p) end bind(Players.PlayerAdded, hookLegacy) end)
    function F.chatlogs()
        if F.logWin then F.logWin.Visible = not F.logWin.Visible return end
        local W, H = 340, 360
        local win = new("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 24, 0.5, 0), Size = UDim2.fromOffset(W, H), BackgroundColor3 = Theme.Bg, ZIndex = 42, Active = true, Parent = Gui },
            { corner(16), new("UIStroke", { Color = Theme.Stroke, Thickness = 1.2 }) })
        F.logWin = win
        local head = new("Frame", { Size = UDim2.new(1, 0, 0, 46), BackgroundColor3 = Theme.Bar, Parent = win }, { corner(16) })
        new("Frame", { Position = UDim2.new(0, 0, 1, -16), Size = UDim2.new(1, 0, 0, 16), BackgroundColor3 = Theme.Bar, BorderSizePixel = 0, Parent = head })
        label(head, "Chat Log", 15, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(16, 0), Size = UDim2.fromOffset(150, 46) })
        draggable(head, win)
        local cp = pill(head, "Copy all", -46, 70, Theme.Card2, function()
            local lines = {}
            for _, l in ipairs(log) do lines[#lines + 1] = "[" .. l.t .. "] " .. l.who .. ": " .. l.msg end
            copy(table.concat(lines, "\n")) notify("Copied", #log .. " messages")
        end)
        cp.TextColor3 = Theme.Text
        local x = pill(head, "X", -10, 30, Theme.Card2, function() win.Visible = false end)
        x.TextColor3 = Theme.Text
        local sc = new("ScrollingFrame", { Position = UDim2.fromOffset(10, 52), Size = UDim2.new(1, -20, 1, -60), BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 3,
            ScrollBarImageColor3 = Theme.Sub, AutomaticCanvasSize = Enum.AutomaticSize.Y, CanvasSize = UDim2.new(), Parent = win },
            { new("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }) })
        local n = 0
        local function render()
            for _, c in ipairs(sc:GetChildren()) do if c:IsA("GuiObject") then c:Destroy() end end
            for i, l in ipairs(log) do
                local t = label(sc, "<font color=\"#8a8a96\">" .. l.t .. "</font>  <b>" .. l.who:gsub("[<>&]", "") .. "</b>  " .. l.msg:gsub("[<>&]", ""), 12, Theme.Text, Enum.Font.Gotham,
                    { Size = UDim2.new(1, -6, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, TextWrapped = true, RichText = true, LayoutOrder = i })
                n = i
            end
            if #log == 0 then label(sc, "Messages people send will show up here.", 12, Theme.Sub, Enum.Font.GothamMedium, { Size = UDim2.new(1, 0, 0, 30) }) end
            task.defer(function() sc.CanvasPosition = Vector2.new(0, 1e6) end)
        end
        F.onLog = function() if win.Visible then render() end end
        render()
    end

    ------------------------------------------------------------ entrance when you load in (others with the hub see it too)
    Saved.entrance = Saved.entrance or (SEASON == "Christmas" and "candy" or "snow")
    task.delay(2.5, function()
        if Saved.entrance ~= "off" then
            local t0 = tick()
            while not State.loaderDone and Saved.loader ~= false and tick() - t0 < 12 do task.wait(0.2) end
            pcall(F.entrance, LP, Saved.entrance)
        end
    end)
end)
if not funOk then task.defer(function() notify("Fun pack failed to load", (tostring(funErr):gsub("^.-:%d+: ", "")), 8) end) end end

do local winsOk, winsErr = pcall(function() -- MENUS FOR COMMANDS: Movement (!speed !jumppower !gravity !fov), ESP (!esp), Avatar (!char), Spectate bar
    local AtEnd = Enum.TextTruncate.AtEnd
    Theme.Glow = Theme.Glow or Color3.new(1, 1, 1)
    -- slowly turning colour-fade border (your colour -> white -> dark grey)
    local flows = {}
    local function flowStroke(st)
        st.Color = Color3.new(1, 1, 1)
        local g = new("UIGradient", { Parent = st })
        flows[#flows + 1] = g
        return st
    end
    local function paintFlows(a)
        local cs = ColorSequence.new({ ColorSequenceKeypoint.new(0, a), ColorSequenceKeypoint.new(0.35, Color3.new(1, 1, 1)), ColorSequenceKeypoint.new(0.7, Color3.fromRGB(60, 60, 70)), ColorSequenceKeypoint.new(1, a) })
        for _, g in ipairs(flows) do g.Color = cs end
    end
    local facc = 0
    bind(RunService.RenderStepped, function(dt)
        facc = facc + dt
        if facc < 0.05 then return end -- 20 Hz: these are slow rim spins, no need to touch every gradient every frame
        local d = facc
        facc = 0
        for _, g in ipairs(flows) do if g.Parent and g.Parent.Parent and g.Parent.Parent.Parent then g.Rotation = (g.Rotation + d * 45) % 360 end end
    end)
    -- one window style shared by every menu here
    local function mkWin(title, icon, w, h, pos, anchor)
        local o = { pos = pos }
        local win = new("Frame", { AnchorPoint = anchor, Position = pos, Size = UDim2.fromOffset(w, h), BackgroundColor3 = Theme.Bg, Visible = false, ZIndex = 40, Active = true, Parent = Gui }, { corner(16) })
        local sc = new("UIScale", { Scale = 0.85, Parent = win })
        flowStroke(new("UIStroke", { Thickness = 1.6, Transparency = 0.15, Parent = win }))
        local head = new("Frame", { Size = UDim2.new(1, 0, 0, 54), BackgroundColor3 = Theme.Bar, Parent = win }, { corner(16) })
        new("Frame", { Position = UDim2.new(0, 0, 1, -16), Size = UDim2.new(1, 0, 0, 16), BackgroundColor3 = Theme.Bar, BorderSizePixel = 0, Parent = head })
        local badge = new("Frame", { Position = UDim2.fromOffset(14, 11), Size = UDim2.fromOffset(32, 32), BackgroundColor3 = Theme.Accent, Parent = head }, { corner(9) })
        new("UIGradient", { Rotation = 45, Color = ColorSequence.new(Color3.new(1, 1, 1), Color3.fromRGB(150, 150, 160)), Parent = badge })
        onAccent(function(a) badge.BackgroundColor3 = a end)
        local bi = makeIcon(icon, badge, 16, Color3.new(1, 1, 1)) bi.Position = UDim2.fromScale(0.5, 0.5)
        label(head, title, 15, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(56, 11), Size = UDim2.new(1, -110, 0, 18) })
        o.sub = label(head, "", 11, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(56, 29), Size = UDim2.new(1, -110, 0, 14), TextTruncate = AtEnd })
        local x = new("TextButton", { Text = "", AutoButtonColor = false, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -12, 0.5, 0), Size = UDim2.fromOffset(30, 30),
            BackgroundColor3 = Theme.Card2, BackgroundTransparency = 1, Parent = head }, { corner(8) })
        local xi = makeIcon("close", x, 14, Theme.Sub) xi.Position = UDim2.fromScale(0.5, 0.5)
        x.MouseEnter:Connect(function() play("hover") tw(x, 0.2, { BackgroundTransparency = 0 }) end)
        x.MouseLeave:Connect(function() tw(x, 0.3, { BackgroundTransparency = 1 }) end)
        draggable(head, win)
        o.body = new("Frame", { Position = UDim2.fromOffset(0, 54), Size = UDim2.new(1, 0, 1, -54), BackgroundTransparency = 1, Parent = win })
        o.win = win
        local isOpen = false
        function o.open()
            if o.onOpen then pcall(o.onOpen) end
            if isOpen then return end
            isOpen = true
            win.Visible = true
            sc.Scale = 0.85
            tw(sc, 0.45, { Scale = 1 }, Enum.EasingStyle.Back)
        end
        function o.close()
            if not isOpen then return end
            isOpen = false
            tw(sc, 0.18, { Scale = 0.85 })
            task.delay(0.19, function() if not isOpen then win.Visible = false end end)
        end
        function o.isOpen() return isOpen end
        x.MouseButton1Click:Connect(function() play("click") o.close() end)
        return o
    end
    -- buttons that light up on hover
    local function mkBtn(parent, text, xo, y, w, h, cb)
        local b = new("TextButton", { Text = text, AutoButtonColor = false, Position = UDim2.fromOffset(xo, y), Size = UDim2.fromOffset(w, h), BackgroundColor3 = Theme.Card2,
            TextColor3 = Theme.Text, TextSize = 12, Font = Enum.Font.GothamBold, Parent = parent }, { corner(10) })
        local st = new("UIStroke", { Color = Theme.Stroke, Transparency = 0.5, ApplyStrokeMode = Enum.ApplyStrokeMode.Border, Parent = b })
        local sc = new("UIScale", { Parent = b })
        b.MouseEnter:Connect(function() play("hover") tw(sc, 0.2, { Scale = 1.03 }) tw(st, 0.25, { Color = Theme.Glow, Transparency = 0.25 }) end)
        b.MouseLeave:Connect(function() tw(sc, 0.3, { Scale = 1 }) tw(st, 0.4, { Color = Theme.Stroke, Transparency = 0.5 }) end)
        b.MouseButton1Down:Connect(function() tw(sc, 0.08, { Scale = 0.95 }) end)
        b.MouseButton1Up:Connect(function() tw(sc, 0.35, { Scale = 1 }, Enum.EasingStyle.Back) end)
        if cb then b.MouseButton1Click:Connect(function() play("click") task.spawn(cb, b) end) end
        return b
    end
    -- slider row: title, value, track, reset
    local function mkSlider(parent, y, title, min, max, step, fmt, onSet)
        local s = { dragging = false }
        label(parent, title, 12, Theme.Text, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(16, y), Size = UDim2.fromOffset(150, 16) })
        local val = label(parent, "", 12, Theme.Sub, Enum.Font.GothamBold, { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -76, 0, y), Size = UDim2.fromOffset(90, 16), TextXAlignment = Enum.TextXAlignment.Right })
        local track = new("TextButton", { Text = "", AutoButtonColor = false, Position = UDim2.fromOffset(16, y + 24), Size = UDim2.new(1, -100, 0, 8), BackgroundColor3 = Theme.Card2, Parent = parent },
            { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        local fill = new("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = Theme.Accent, Parent = track }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        local fg = new("UIGradient", { Parent = fill })
        onAccent(function(a) fill.BackgroundColor3 = Color3.new(1, 1, 1) fg.Color = ColorSequence.new(a, Theme.Glow) end)
        local knob = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0, 0.5), Size = UDim2.fromOffset(16, 16), BackgroundColor3 = Color3.new(1, 1, 1), ZIndex = 3, Parent = track },
            { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        local kst = new("UIStroke", { Color = Theme.Accent, Thickness = 2, Parent = knob })
        onAccent(function(a) kst.Color = a end)
        s.reset = mkBtn(parent, "Reset", 0, y + 14, 56, 26)
        s.reset.AnchorPoint = Vector2.new(1, 0) s.reset.Position = UDim2.new(1, -14, 0, y + 14) s.reset.TextSize = 11
        function s.show(v, instant)
            local a = math.clamp((v - min) / (max - min), 0, 1)
            tw(fill, instant and 0 or 0.15, { Size = UDim2.fromScale(a, 1) })
            tw(knob, instant and 0 or 0.15, { Position = UDim2.fromScale(a, 0.5) })
            val.Text = fmt(v)
        end
        local function fromX(px)
            local a = math.clamp((px - track.AbsolutePosition.X) / math.max(track.AbsoluteSize.X, 1), 0, 1)
            local v = min + a * (max - min)
            v = math.floor(v / step + 0.5) * step
            s.show(v, true) onSet(v)
        end
        track.InputBegan:Connect(function(i)
            if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
                s.dragging = true fromX(i.Position.X) tw(knob, 0.15, { Size = UDim2.fromOffset(20, 20) })
            end
        end)
        bind(UIS.InputChanged, function(i) if s.dragging and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then fromX(i.Position.X) end end)
        bind(UIS.InputEnded, function(i)
            if s.dragging and (i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch) then
                s.dragging = false play("click") tw(knob, 0.2, { Size = UDim2.fromOffset(16, 16) })
            end
        end)
        return s
    end
    local function mkSwitch(parent, text, xo, y, w, get, set)
        local b = mkBtn(parent, "", xo, y, w, 34)
        label(b, text, 12, Theme.Text, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(12, 0), Size = UDim2.new(1, -56, 1, 0) })
        local pf = new("Frame", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -10, 0.5, 0), Size = UDim2.fromOffset(34, 18), BackgroundColor3 = Theme.Stroke, Parent = b }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        local k = new("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 2, 0.5, 0), Size = UDim2.fromOffset(14, 14), BackgroundColor3 = Color3.new(1, 1, 1), Parent = pf }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        local function draw()
            local on = get()
            tw(pf, 0.25, { BackgroundColor3 = on and Theme.Accent or Theme.Stroke })
            tw(k, 0.3, { Position = on and UDim2.new(1, -16, 0.5, 0) or UDim2.new(0, 2, 0.5, 0) }, Enum.EasingStyle.Back)
        end
        b.MouseButton1Click:Connect(function() set(not get()) play(get() and "on" or "off") draw() end)
        onAccent(function() draw() end)
        draw()
        return b
    end
    -- big on/off button used by ESP
    local function mkGo(parent, y, offText, onText, hint)
        local go = mkBtn(parent, "", 12, y, 0, 48)
        go.Size = UDim2.new(1, -24, 0, 48)
        local dot = new("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 16, 0.5, 0), Size = UDim2.fromOffset(10, 10), BackgroundColor3 = Theme.Sub, Parent = go }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        local t = label(go, offText, 14, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(36, 0), Size = UDim2.new(1, -48, 1, 0) })
        local k = label(go, hint, 11, Theme.Sub, Enum.Font.GothamMedium, { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -14, 0, 0), Size = UDim2.fromOffset(110, 48), TextXAlignment = Enum.TextXAlignment.Right })
        local g = { b = go }
        function g.set(on)
            tw(go, 0.3, { BackgroundColor3 = on and Theme.Accent or Theme.Card2 })
            t.Text = on and onText or offText
            dot.BackgroundColor3 = on and Color3.new(1, 1, 1) or Theme.Sub
            k.TextColor3 = on and Color3.new(1, 1, 1) or Theme.Sub
        end
        function g.pulse(tt, on) dot.BackgroundTransparency = on and (0.5 + math.sin(tt * 4) * 0.5) or 0 end
        return g
    end

    ------------------------------------------------------------ MOVEMENT
    do
        local M = mkWin("Movement", "up", 310, 54 + 12 + 4 * 58 + 52, UDim2.new(0, 24, 0.5, 0), Vector2.new(0, 0.5))
        M.sub.Text = "Speed, jump, gravity and view"
        local function resetHum(k) local h = getHum() if h then if k == "WS" then h.WalkSpeed = 16 else h.JumpPower = 50 end end end
        local ROWS = {
            { "Walk Speed", 0, 300, 1, 16, "WS", "speed", "Speed ", function() resetHum("WS") end },
            { "Jump Power", 0, 300, 1, 50, "JP", "jp", "Jump ", function() resetHum("JP") end },
            { "Gravity", 0, 400, 1, DefaultGravity, "Grav", "grav", "Gravity ", function() workspace.Gravity = DefaultGravity end },
            { "Field of View", 30, 120, 1, 70, "FOV", "fov", "FOV ", function() workspace.CurrentCamera.FieldOfView = 70 end },
        }
        local function setRow(r, v)
            if v == nil or math.abs(v - r[5]) < 0.5 then
                State[r[6]] = nil Active.remove(r[7]) pcall(r[9])
            else
                State[r[6]] = v
                Active.add(r[7], r[8] .. v, function() State[r[6]] = nil pcall(r[9]) end)
            end
        end
        State.setMove = function(key, v) for _, r in ipairs(ROWS) do if r[6] == key then setRow(r, v) end end end
        local sliders = {}
        for i, r in ipairs(ROWS) do
            local s = mkSlider(M.body, 12 + (i - 1) * 58, r[1], r[2], r[3], r[4], function(v) return math.abs(v - r[5]) < 0.5 and ("Normal · " .. math.floor(r[5] * 10 + 0.5) / 10) or tostring(v) end, function(v) setRow(r, v) end)
            s.reset.MouseButton1Click:Connect(function() play("click") setRow(r, nil) s.show(r[5]) end)
            sliders[i] = s
        end
        local PRESETS = { { "Normal", {} }, { "Sprint", { WS = 40 } }, { "Moon", { Grav = 40, JP = 70 } }, { "Super", { WS = 100, JP = 150 } } }
        local pw = (310 - 24 - 18) / 4
        for i, p in ipairs(PRESETS) do
            mkBtn(M.body, p[1], 12 + (i - 1) * (pw + 6), 12 + 4 * 58 + 4, pw, 32, function()
                for _, r in ipairs(ROWS) do setRow(r, p[2][r[6]]) end
                notify("Movement", p[1])
            end)
        end
        local function refresh(instant) for i, r in ipairs(ROWS) do if not sliders[i].dragging then sliders[i].show(State[r[6]] or r[5], instant) end end end
        M.onOpen = function() refresh(true) end
        task.spawn(function() while Gui.Parent do if M.isOpen() then refresh() end task.wait(0.3) end end)
        State.openMovement = M.open
    end

    ------------------------------------------------------------ ESP
    do
        local E = mkWin("Player ESP", "eye", 292, 54 + 12 + 48 + 14 + 2 * 42 + 70, UDim2.new(1, -24, 0.5, 0), Vector2.new(1, 0.5))
        E.sub.Text = "See players through walls"
        local op = ESP.opts
        local function saveOpts() Saved.espOpts = op save() end
        local function isOn() return ESP.on == true end
        local function setOn(v) if Toggles.ESP then Toggles.ESP:Set(v) else setESP(v) end end
        local go = mkGo(E.body, 12, "Turn ESP on", "ESP on · click to turn off", "or !esp")
        go.b.MouseButton1Click:Connect(function() setOn(not isOn()) end)
        local hw = (292 - 32 - 8) / 2
        local items = { { "Glow", "glow" }, { "Names", "names" }, { "Distance", "dist" }, { "Health bar", "hp" } }
        for i, it in ipairs(items) do
            local col, row = (i - 1) % 2, math.floor((i - 1) / 2)
            mkSwitch(E.body, it[1], 16 + col * (hw + 8), 74 + row * 42, hw, function() return op[it[2]] ~= false end, function(v) op[it[2]] = v saveOpts() end)
        end
        local maxS = mkSlider(E.body, 74 + 2 * 42 + 6, "Max distance", 0, 3000, 50, function(v) return v <= 0 and "Unlimited" or (v .. " studs") end, function(v) op.max = v saveOpts() end)
        maxS.reset.Text = "Any"
        maxS.reset.MouseButton1Click:Connect(function() play("click") op.max = 0 saveOpts() maxS.show(0) end)
        E.onOpen = function() maxS.show(op.max or 0, true) end
        local was, t = nil, 0
        task.spawn(function()
            while Gui.Parent do
                local on = isOn()
                if on ~= was then
                    if on and was ~= nil then E.open() end
                    was = on go.set(on)
                    local n = 0 for _ in pairs(ESP.objs) do n = n + 1 end
                end
                if E.isOpen() then
                    t = t + 0.1 go.pulse(t, on)
                    local n = 0 for _ in pairs(ESP.objs) do n = n + 1 end
                    E.sub.Text = on and ("Showing " .. n .. " player" .. (n == 1 and "" or "s")) or "See players through walls"
                end
                task.wait(0.1)
            end
        end)
        State.openESP = function(turnOn) E.open() if turnOn and not isOn() then setOn(true) end end
        State.closeESP = E.close
    end

    ------------------------------------------------------------ AVATAR (!char)
    do
        local A = mkWin("Avatar Copier", "user", 312, 54 + 12 + 38 + 10 + 40 + 12 + 18 + 74 + 8 + 18 + 74 + 10, UDim2.fromScale(0.5, 0.52), Vector2.new(0.5, 0.5))
        Saved.charRecent = type(Saved.charRecent) == "table" and Saved.charRecent or {}
        local box = new("Frame", { Position = UDim2.fromOffset(12, 12), Size = UDim2.new(1, -110, 0, 38), BackgroundColor3 = Theme.Card, Parent = A.body }, { corner(10) })
        local bst = new("UIStroke", { Color = Theme.Stroke, Transparency = 0.3, ApplyStrokeMode = Enum.ApplyStrokeMode.Border, Parent = box })
        local tb = new("TextBox", { BackgroundTransparency = 1, Position = UDim2.fromOffset(12, 0), Size = UDim2.new(1, -20, 1, 0), Font = Enum.Font.GothamMedium, TextSize = 13, Text = "",
            PlaceholderText = "Roblox username", PlaceholderColor3 = Theme.Sub, TextColor3 = Theme.Text, TextXAlignment = Enum.TextXAlignment.Left, ClearTextOnFocus = false, Parent = box })
        tb.Focused:Connect(function() tw(bst, 0.2, { Color = Theme.Glow, Transparency = 0 }) end)
        tb.FocusLost:Connect(function() tw(bst, 0.3, { Color = Theme.Stroke, Transparency = 0.3 }) end)
        do local lastLen = 0 tb:GetPropertyChangedSignal("Text"):Connect(function() if tb:IsFocused() and #tb.Text ~= lastLen then play("type") end lastLen = #tb.Text end) end
        local busy = false
        local function wear(name)
            if busy or not name or name == "" then return end
            busy = true
            A.sub.Text = "Loading @" .. name .. "..."
            pcall(State.Char.wear, name)
            busy = false
        end
        local wearB = mkBtn(A.body, "Wear", 0, 12, 86, 38, function() wear((tb.Text:gsub("%s", ""))) end)
        wearB.AnchorPoint = Vector2.new(1, 0) wearB.Position = UDim2.new(1, -12, 0, 12)
        tb.FocusLost:Connect(function(enter) if enter then wear((tb.Text:gsub("%s", ""))) end end)
        local nowF = new("Frame", { Position = UDim2.fromOffset(12, 60), Size = UDim2.new(1, -24, 0, 40), BackgroundColor3 = Theme.Card, Parent = A.body }, { corner(10) })
        local nowT = label(nowF, "", 12, Theme.Text, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(12, 0), Size = UDim2.new(1, -110, 1, 0), TextTruncate = AtEnd })
        local offB = mkBtn(nowF, "Take off", 0, 6, 84, 28, function() State.Char.unwear() end)
        offB.AnchorPoint = Vector2.new(1, 0) offB.Position = UDim2.new(1, -6, 0, 6)
        local function strip(y, title)
            label(A.body, title, 11, Theme.Sub, Enum.Font.GothamBold, { Position = UDim2.fromOffset(16, y), Size = UDim2.fromOffset(200, 14) })
            return new("ScrollingFrame", { Position = UDim2.fromOffset(12, y + 18), Size = UDim2.new(1, -24, 0, 74), BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 2,
                ScrollingDirection = Enum.ScrollingDirection.X, AutomaticCanvasSize = Enum.AutomaticSize.X, CanvasSize = UDim2.new(), Parent = A.body },
                { new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder }) })
        end
        local recentS = strip(112, "RECENT")
        local hereS = strip(112 + 18 + 74 + 8, "IN THIS SERVER")
        local function bubble(parent, name, uid, order)
            local b = new("TextButton", { Text = "", AutoButtonColor = false, Size = UDim2.fromOffset(58, 72), BackgroundTransparency = 1, LayoutOrder = order, Parent = parent })
            local ring = new("Frame", { AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 2), Size = UDim2.fromOffset(48, 48), BackgroundColor3 = Theme.Card2, Parent = b }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
            local rst = new("UIStroke", { Color = Theme.Stroke, Thickness = 2, Transparency = 0.2, Parent = ring })
            local img = new("ImageLabel", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(44, 44), BackgroundTransparency = 1, Parent = ring },
                { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
            if uid then pcall(headshot, img, uid) end
            label(b, name, 10, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(0, 54), Size = UDim2.new(1, 0, 0, 14), TextXAlignment = Enum.TextXAlignment.Center, TextTruncate = AtEnd })
            local sc = new("UIScale", { Parent = ring })
            b.MouseEnter:Connect(function() play("hover") tw(sc, 0.25, { Scale = 1.1 }, Enum.EasingStyle.Back) tw(rst, 0.25, { Color = Theme.Glow, Transparency = 0 }) end)
            b.MouseLeave:Connect(function() tw(sc, 0.3, { Scale = 1 }) tw(rst, 0.35, { Color = Theme.Stroke, Transparency = 0.2 }) end)
            b.MouseButton1Click:Connect(function() play("click") task.spawn(wear, name) end)
            return b
        end
        local function rebuild()
            for _, c in ipairs(recentS:GetChildren()) do if c:IsA("GuiObject") then c:Destroy() end end
            for _, c in ipairs(hereS:GetChildren()) do if c:IsA("GuiObject") then c:Destroy() end end
            for i, r in ipairs(Saved.charRecent) do bubble(recentS, r.n, r.id, i) end
            if #Saved.charRecent == 0 then label(recentS, "People you copy show up here", 11, Theme.Sub, Enum.Font.GothamMedium, { Size = UDim2.fromOffset(260, 60) }) end
            local n = 0
            for _, p in ipairs(Players:GetPlayers()) do if p ~= LP then n = n + 1 bubble(hereS, p.Name, p.UserId, n) end end
            if n == 0 then label(hereS, "Nobody else is here", 11, Theme.Sub, Enum.Font.GothamMedium, { Size = UDim2.fromOffset(260, 60) }) end
        end
        local lastWorn
        local function drawNow()
            local id = State.myChar or 0
            nowT.Text = id ~= 0 and ("Wearing @" .. tostring(State.myCharName)) or "Wearing your own avatar"
            offB.Visible = id ~= 0
            if not busy then A.sub.Text = id ~= 0 and ("Copying @" .. tostring(State.myCharName)) or "Wear anyone's avatar" end
            if id ~= 0 and id ~= lastWorn then
                for i = #Saved.charRecent, 1, -1 do if Saved.charRecent[i].id == id then table.remove(Saved.charRecent, i) end end
                table.insert(Saved.charRecent, 1, { n = State.myCharName, id = id })
                while #Saved.charRecent > 8 do table.remove(Saved.charRecent) end
                save()
                if A.isOpen() then rebuild() end
            end
            lastWorn = id
        end
        A.onOpen = function() rebuild() drawNow() end
        task.spawn(function() while Gui.Parent do drawNow() task.wait(0.3) end end)
        State.openAvatar = A.open
    end

    ------------------------------------------------------------ SPECTATE BAR (shows while you watch someone)
    do
        local bar = new("Frame", { AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, 40), Size = UDim2.fromOffset(330, 60), BackgroundColor3 = Theme.Bg, Visible = false, ZIndex = 40, Parent = Gui }, { corner(30) })
        flowStroke(new("UIStroke", { Thickness = 1.6, Transparency = 0.15, Parent = bar }))
        local function arrow(xo, rot)
            local b = new("TextButton", { Text = "", AutoButtonColor = false, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0, xo, 0.5, 0), Size = UDim2.fromOffset(40, 40), BackgroundColor3 = Theme.Card2, Parent = bar },
                { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
            local ic = makeIcon("chev", b, 16, Theme.Text) ic.Position = UDim2.fromScale(0.5, 0.5) ic.Rotation = rot
            local sc = new("UIScale", { Parent = b })
            b.MouseEnter:Connect(function() play("hover") tw(sc, 0.2, { Scale = 1.1 }, Enum.EasingStyle.Back) tw(b, 0.2, { BackgroundColor3 = Theme.Accent }) end)
            b.MouseLeave:Connect(function() tw(sc, 0.3, { Scale = 1 }) tw(b, 0.3, { BackgroundColor3 = Theme.Card2 }) end)
            return b
        end
        local prevB, nextB = arrow(30, 180), arrow(274, 0)
        local img = new("ImageLabel", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 58, 0.5, 0), Size = UDim2.fromOffset(38, 38), BackgroundColor3 = Theme.Card2, Parent = bar }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        local nm = label(bar, "", 13, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(104, 12), Size = UDim2.fromOffset(140, 18), TextTruncate = AtEnd })
        local info = label(bar, "", 11, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(104, 30), Size = UDim2.fromOffset(140, 14), TextTruncate = AtEnd })
        local stop = new("TextButton", { Text = "", AutoButtonColor = false, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(1, -14, 0, 14), Size = UDim2.fromOffset(24, 24), BackgroundColor3 = Theme.Card2, Parent = bar },
            { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        local si = makeIcon("close", stop, 10, Theme.Sub) si.Position = UDim2.fromScale(0.5, 0.5)
        stop.MouseEnter:Connect(function() play("hover") tw(stop, 0.2, { BackgroundColor3 = Theme.Bad }) end)
        stop.MouseLeave:Connect(function() tw(stop, 0.3, { BackgroundColor3 = Theme.Card2 }) end)
        stop.MouseButton1Click:Connect(function() play("off") spectate(nil) end)
        local function others()
            local list = {}
            for _, p in ipairs(Players:GetPlayers()) do if p ~= LP and p.Character and p.Character:FindFirstChildOfClass("Humanoid") then list[#list + 1] = p end end
            table.sort(list, function(a, b) return a.DisplayName:lower() < b.DisplayName:lower() end)
            return list
        end
        local function step(d)
            local list = others()
            if #list == 0 then return end
            local idx = 0
            for i, p in ipairs(list) do if p == Spectating then idx = i end end
            idx = (idx - 1 + d) % #list + 1
            play("click")
            spectate(list[idx])
        end
        prevB.MouseButton1Click:Connect(function() step(-1) end)
        nextB.MouseButton1Click:Connect(function() step(1) end)
        bind(UIS.InputBegan, function(i, gp)
            if gp or not Spectating or UIS:GetFocusedTextBox() then return end
            if i.KeyCode == Enum.KeyCode.Left then step(-1) elseif i.KeyCode == Enum.KeyCode.Right then step(1) end
        end)
        local shownFor
        task.spawn(function()
            while Gui.Parent do
                local p = Spectating
                if p ~= shownFor then
                    if p then
                        nm.Text = p.DisplayName
                        pcall(headshot, img, p.UserId)
                        if not shownFor then
                            bar.Visible = true
                            tw(bar, 0.5, { Position = UDim2.new(0.5, 0, 1, -86) }, Enum.EasingStyle.Quint)
                        end
                    else
                        tw(bar, 0.3, { Position = UDim2.new(0.5, 0, 1, 40) })
                        task.delay(0.31, function() if not Spectating then bar.Visible = false end end)
                    end
                    shownFor = p
                end
                if p then
                    local r, tr = getRoot(), p.Character and p.Character:FindFirstChild("HumanoidRootPart")
                    local hm = p.Character and p.Character:FindFirstChildOfClass("Humanoid")
                    info.Text = "@" .. p.Name .. (r and tr and (" · " .. math.floor((tr.Position - r.Position).Magnitude) .. " studs") or "") .. (hm and (" · " .. math.floor(hm.Health) .. " hp") or "")
                end
                task.wait(0.2)
            end
        end)
    end

    ------------------------------------------------------------ EFFECTS (!effects, or !trail with no name)
    do
        local F = State.Fun or {}
        local E = mkWin("Effects", "sun", 316, 54 + 12 + 18 + 2 * 46 + 14 + 18 + 2 * 40 + 14 + 44 + 12, UDim2.fromScale(0.5, 0.5), Vector2.new(0.5, 0.5))
        E.sub.Text = "Trails, entrances and celebrations"
        label(E.body, "TRAIL · hub users see it", 11, Theme.Sub, Enum.Font.GothamBold, { Position = UDim2.fromOffset(16, 12), Size = UDim2.fromOffset(250, 14) })
        local names = { "off", "rainbow", "snow", "fire", "gold", "ocean", "candy", "galaxy" }
        local cw = (316 - 32 - 18) / 4
        local trailBtns = {}
        for i, n in ipairs(names) do
            local col, row = (i - 1) % 4, math.floor((i - 1) / 4)
            local b = mkBtn(E.body, n:sub(1, 1):upper() .. n:sub(2), 16 + col * (cw + 6), 32 + row * 46, cw, 40, function()
                if n == "off" then F.setTrail(nil) else F.setTrail(n) end
            end)
            b.TextSize = 11
            local cols = F.TRAILS and F.TRAILS[n]
            if cols then
                local strip = new("Frame", { AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -5), Size = UDim2.new(1, -16, 0, 4), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, Parent = b }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
                local kp = {} for k, c in ipairs(cols) do kp[k] = ColorSequenceKeypoint.new((k - 1) / math.max(#cols - 1, 1), c) end
                if #kp == 1 then kp[2] = ColorSequenceKeypoint.new(1, cols[1]) end
                new("UIGradient", { Color = ColorSequence.new(kp), Parent = strip })
            end
            trailBtns[n] = b
        end
        local y2 = 32 + 2 * 46 + 6
        label(E.body, "ENTRANCE · plays when you load the hub", 11, Theme.Sub, Enum.Font.GothamBold, { Position = UDim2.fromOffset(16, y2), Size = UDim2.fromOffset(280, 14) })
        local ents = { "candy", "snow", "lightning", "portal", "fire", "off" }
        local ew = (316 - 32 - 12) / 3
        local entBtns = {}
        for i, n in ipairs(ents) do
            local col, row = (i - 1) % 3, math.floor((i - 1) / 3)
            entBtns[n] = mkBtn(E.body, n:sub(1, 1):upper() .. n:sub(2), 16 + col * (ew + 6), y2 + 20 + row * 40, ew, 34, function()
                Saved.entrance = n save()
                if n ~= "off" and F.entrance then F.entrance(LP, n) end
            end)
        end
        local y3 = y2 + 20 + 2 * 40 + 6
        local bw = (316 - 32 - 12) / 3
        for i, it in ipairs({ { "Fireworks", "fireworks" }, { "Confetti", "confetti" }, { "Combo", "combo" } }) do
            mkBtn(E.body, it[1], 16 + (i - 1) * (bw + 6), y3, bw, 40, function()
                if F[it[2]] then F[it[2]](LP) end
                if State.sendFx then State.sendFx(it[2]) end
            end)
        end
        local function mark()
            local cur = State.myTrail or "off"
            for n, b in pairs(trailBtns) do tw(b, 0.25, { BackgroundColor3 = n == cur and Theme.Accent or Theme.Card2 }) end
            for n, b in pairs(entBtns) do tw(b, 0.25, { BackgroundColor3 = n == (Saved.entrance or "snow") and Theme.Accent or Theme.Card2 }) end
        end
        E.onOpen = mark
        task.spawn(function() while Gui.Parent do if E.isOpen() then mark() end task.wait(0.4) end end)
        State.openEffects = E.open
    end

    paintFlows(Theme.Accent)
    onAccent(paintFlows)
end)
if not winsOk then
    task.defer(function() notify("Command menus failed to load", (tostring(winsErr):gsub("^.-:%d+: ", "")), 8) end)
end end

;(function() -- BAN MANAGER (!ban) · owner and co-owner only
    if not State.ADMINS[LP.UserId] then return end
    local RED = Color3.fromRGB(230, 60, 70)
    local W, H = 340, 560
    local win = new("Frame", { Name = "BanManager", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(W, H),
        BackgroundColor3 = Theme.Bg, Visible = false, ZIndex = 44, Active = true, Parent = Gui }, { corner(16) })
    local sc = new("UIScale", { Scale = 0.85, Parent = win })
    local wst = new("UIStroke", { Color = Color3.new(1, 1, 1), Thickness = 1.6, Parent = win })
    local wg = new("UIGradient", { Color = ColorSequence.new({ ColorSequenceKeypoint.new(0, RED), ColorSequenceKeypoint.new(0.4, Color3.new(1, 1, 1)), ColorSequenceKeypoint.new(0.75, Color3.fromRGB(60, 60, 70)), ColorSequenceKeypoint.new(1, RED) }), Parent = wst })
    bind(RunService.RenderStepped, function(dt) if win.Visible then wg.Rotation = (wg.Rotation + dt * 45) % 360 end end)
    local isOpen = false
    local head = new("Frame", { Size = UDim2.new(1, 0, 0, 54), BackgroundColor3 = Theme.Bar, Parent = win }, { corner(16) })
    new("Frame", { Position = UDim2.new(0, 0, 1, -16), Size = UDim2.new(1, 0, 0, 16), BackgroundColor3 = Theme.Bar, BorderSizePixel = 0, Parent = head })
    local badge = new("Frame", { Position = UDim2.fromOffset(14, 11), Size = UDim2.fromOffset(32, 32), BackgroundColor3 = RED, Parent = head }, { corner(9) })
    label(badge, "⛔", 16, Color3.new(1, 1, 1), Enum.Font.GothamBold, { Size = UDim2.fromScale(1, 1), TextXAlignment = Enum.TextXAlignment.Center })
    label(head, "Ban Manager", 15, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(56, 11), Size = UDim2.fromOffset(200, 18) })
    label(head, "Only you and the " .. (LP.UserId == 9755612419 and "co-owner" or "owner") .. " can see this", 11, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(56, 29), Size = UDim2.fromOffset(240, 14) })
    local x = new("TextButton", { Text = "", AutoButtonColor = false, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -12, 0.5, 0), Size = UDim2.fromOffset(30, 30),
        BackgroundColor3 = Theme.Card2, BackgroundTransparency = 1, Parent = head }, { corner(8) })
    local xi = makeIcon("close", x, 14, Theme.Sub) xi.Position = UDim2.fromScale(0.5, 0.5)
    x.MouseEnter:Connect(function() play("hover") tw(x, 0.2, { BackgroundTransparency = 0 }) end)
    x.MouseLeave:Connect(function() tw(x, 0.3, { BackgroundTransparency = 1 }) end)
    draggable(head, win)

    local function cap(t, y) label(win, t, 11, Theme.Sub, Enum.Font.GothamBold, { Position = UDim2.fromOffset(16, y), Size = UDim2.fromOffset(300, 14) }) end
    local function box(y, ph, h)
        local c = new("Frame", { Position = UDim2.fromOffset(12, y), Size = UDim2.new(1, -24, 0, h or 38), BackgroundColor3 = Theme.Card, Parent = win }, { corner(10) })
        local st = new("UIStroke", { Color = Theme.Stroke, Transparency = 0.3, ApplyStrokeMode = Enum.ApplyStrokeMode.Border, Parent = c })
        local tb = new("TextBox", { BackgroundTransparency = 1, Position = UDim2.fromOffset(12, 0), Size = UDim2.new(1, -24, 1, 0), Font = Enum.Font.GothamMedium, TextSize = 13, Text = "",
            PlaceholderText = ph, PlaceholderColor3 = Theme.Sub, TextColor3 = Theme.Text, TextXAlignment = Enum.TextXAlignment.Left, ClearTextOnFocus = false, TextWrapped = (h or 38) > 38,
            TextYAlignment = (h or 38) > 38 and Enum.TextYAlignment.Top or Enum.TextYAlignment.Center, Parent = c })
        if (h or 38) > 38 then tb.Position = UDim2.fromOffset(12, 9) tb.Size = UDim2.new(1, -24, 1, -18) end
        tb.Focused:Connect(function() tw(st, 0.2, { Color = RED, Transparency = 0 }) end)
        tb.FocusLost:Connect(function() tw(st, 0.3, { Color = Theme.Stroke, Transparency = 0.3 }) end)
        do local lastLen = 0 tb:GetPropertyChangedSignal("Text"):Connect(function() if tb:IsFocused() and #tb.Text ~= lastLen then play("type") end lastLen = #tb.Text end) end
        return tb, c
    end

    -- who
    cap("USER ID", 66)
    local idBox, idCard = box(84, "Paste their Roblox user ID")
    idBox.Size = UDim2.new(1, -70, 1, 0)
    local who = new("ImageLabel", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -6, 0.5, 0), Size = UDim2.fromOffset(28, 28), BackgroundColor3 = Theme.Card2, Parent = idCard }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
    local whoT = label(win, "", 11, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(16, 125), Size = UDim2.fromOffset(300, 14), TextTruncate = Enum.TextTruncate.AtEnd })
    local target, targetName = nil, nil
    local look = 0
    idBox:GetPropertyChangedSignal("Text"):Connect(function()
        local digits = idBox.Text:gsub("%D", "")
        if digits ~= idBox.Text then idBox.Text = digits return end
        look = look + 1
        local my = look
        target, targetName = nil, nil
        who.Image = ""
        whoT.Text, whoT.TextColor3 = "", Theme.Sub
        local id = tonumber(digits)
        if not id or #digits < 3 then return end
        task.delay(0.4, function()
            if my ~= look then return end
            if State.ADMINS[id] then whoT.Text, whoT.TextColor3 = "You can't ban the owner or co-owner.", RED return end
            local ok, name = pcall(function() return Players:GetNameFromUserIdAsync(id) end)
            if my ~= look then return end
            if ok and name then
                target, targetName = id, name
                pcall(headshot, who, id)
                whoT.Text, whoT.TextColor3 = "@" .. name, Theme.Text
            else
                whoT.Text, whoT.TextColor3 = "No Roblox account has that ID.", RED
            end
        end)
    end)

    -- how long (dropdown)
    cap("HOW LONG", 146)
    local LENGTHS = { { "1 day", 1 }, { "3 days", 3 }, { "1 week", 7 }, { "2 weeks", 14 }, { "1 month", 30 }, { "3 months", 90 }, { "6 months", 182 }, { "Permanent", 0 } }
    local choice = 3
    local dd = new("TextButton", { Text = "", AutoButtonColor = false, Position = UDim2.fromOffset(12, 164), Size = UDim2.new(1, -24, 0, 38), BackgroundColor3 = Theme.Card, Parent = win }, { corner(10) })
    local ddSt = new("UIStroke", { Color = Theme.Stroke, Transparency = 0.3, ApplyStrokeMode = Enum.ApplyStrokeMode.Border, Parent = dd })
    local ddT = label(dd, "", 13, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(12, 0), Size = UDim2.new(1, -40, 1, 0) })
    local arrow = makeIcon("chev", dd, 12, Theme.Sub) arrow.Position = UDim2.new(1, -16, 0.5, 0) arrow.Rotation = 90
    local list = new("Frame", { Position = UDim2.fromOffset(12, 206), Size = UDim2.new(1, -24, 0, 0), BackgroundColor3 = Theme.Card, ClipsDescendants = true, ZIndex = 50, Visible = false, Parent = win },
        { corner(10), new("UIStroke", { Color = Theme.Stroke, Transparency = 0.2 }), new("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder }) })
    local opts = {}
    local function drawChoice()
        ddT.Text = LENGTHS[choice][1]
        ddT.TextColor3 = LENGTHS[choice][2] == 0 and RED or Theme.Text
        for i, o in ipairs(opts) do o.BackgroundTransparency = i == choice and 0 or 1 end
    end
    local function setList(open)
        if open then
            list.Visible = true
            tw(list, 0.3, { Size = UDim2.new(1, -24, 0, #LENGTHS * 32) }, Enum.EasingStyle.Quint)
        else
            tw(list, 0.2, { Size = UDim2.new(1, -24, 0, 0) })
            task.delay(0.21, function() if list.Size.Y.Offset < 2 then list.Visible = false end end)
        end
        tw(arrow, 0.25, { Rotation = open and -90 or 90 })
        tw(ddSt, 0.2, { Color = open and RED or Theme.Stroke, Transparency = open and 0 or 0.3 })
    end
    for i, l in ipairs(LENGTHS) do
        local o = new("TextButton", { Text = "   " .. l[1], AutoButtonColor = false, Size = UDim2.new(1, 0, 0, 32), BackgroundColor3 = Theme.Card2, BackgroundTransparency = 1,
            TextColor3 = l[2] == 0 and RED or Theme.Text, Font = Enum.Font.GothamMedium, TextSize = 13, TextXAlignment = Enum.TextXAlignment.Left, LayoutOrder = i, ZIndex = 51, Parent = list })
        o.MouseEnter:Connect(function() play("hover") if i ~= choice then tw(o, 0.15, { BackgroundTransparency = 0.5 }) end end)
        o.MouseLeave:Connect(function() if i ~= choice then tw(o, 0.2, { BackgroundTransparency = 1 }) end end)
        o.MouseButton1Click:Connect(function() play("click") choice = i drawChoice() setList(false) end)
        opts[i] = o
    end
    dd.MouseButton1Click:Connect(function() play("click") setList(not list.Visible or list.Size.Y.Offset < 2) end)
    drawChoice()

    -- why
    cap("REASON (they'll see this)", 214)
    local whyBox = box(232, "Why are they being banned?", 64)
    do local function clamp() if #whyBox.Text > 140 then whyBox.Text = whyBox.Text:sub(1, 140) end end whyBox:GetPropertyChangedSignal("Text"):Connect(clamp) end

    -- ban button
    local banB = new("TextButton", { Text = "BAN FROM HEADLESS HUB", AutoButtonColor = false, Position = UDim2.fromOffset(12, 308), Size = UDim2.new(1, -24, 0, 44), BackgroundColor3 = RED,
        TextColor3 = Color3.new(1, 1, 1), Font = Enum.Font.GothamBlack, TextSize = 14, Parent = win }, { corner(12) })
    local bsc = new("UIScale", { Parent = banB })
    banB.MouseEnter:Connect(function() play("hover") tw(bsc, 0.2, { Scale = 1.03 }) end)
    banB.MouseLeave:Connect(function() tw(bsc, 0.3, { Scale = 1 }) end)
    local confirmAt = 0
    banB.MouseButton1Click:Connect(function()
        play("click")
        if not target then notify("Pick someone first", "Paste a valid user ID.") return end
        if tick() - confirmAt > 3 then
            confirmAt = tick()
            banB.Text = "CLICK AGAIN TO BAN @" .. targetName:upper()
            task.delay(3, function() if tick() - confirmAt >= 3 then banB.Text = "BAN FROM HEADLESS HUB" end end)
            return
        end
        confirmAt = 0
        banB.Text = "BAN FROM HEADLESS HUB"
        local l = LENGTHS[choice]
        State.sendBan(target, l[2], whyBox.Text, targetName)
        notify("⛔ Banned @" .. targetName, l[1] .. (whyBox.Text ~= "" and (" · " .. whyBox.Text) or ""), 6)
        idBox.Text, whyBox.Text = "", ""
    end)

    -- active bans
    cap("ACTIVE BANS", 366)
    local bl = new("ScrollingFrame", { Position = UDim2.fromOffset(12, 384), Size = UDim2.new(1, -24, 1, -396), BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 3,
        ScrollBarImageColor3 = Theme.Sub, AutomaticCanvasSize = Enum.AutomaticSize.Y, CanvasSize = UDim2.new(), Parent = win },
        { new("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }) })
    local function left(b)
        if (b.untilT or 0) == 0 then return "Permanent" end
        local s = math.max(0, b.untilT - os.time())
        return s >= 86400 and (math.floor(s / 86400) .. "d " .. math.floor(s % 86400 / 3600) .. "h left") or (math.floor(s / 3600) .. "h " .. math.floor(s % 3600 / 60) .. "m left")
    end
    function State.refreshBans()
        for _, c in ipairs(bl:GetChildren()) do if c:IsA("GuiObject") then c:Destroy() end end
        local n = 0
        for k, b in pairs(State.getBans and State.getBans() or {}) do
            if not b.off and (b.untilT == 0 or b.untilT > os.time()) then
                n = n + 1
                local r = new("Frame", { Size = UDim2.new(1, -4, 0, 52), BackgroundColor3 = Theme.Card, LayoutOrder = -(b.t or 0), Parent = bl }, { corner(10) })
                local av = new("ImageLabel", { Position = UDim2.fromOffset(8, 9), Size = UDim2.fromOffset(34, 34), BackgroundColor3 = Theme.Card2, Parent = r }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
                pcall(headshot, av, b.to)
                label(r, "@" .. tostring(b.nm ~= "" and b.nm or b.to) .. "  ·  " .. left(b), 12, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(50, 8), Size = UDim2.new(1, -130, 0, 16), TextTruncate = Enum.TextTruncate.AtEnd })
                label(r, b.why ~= "" and b.why or "No reason", 11, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(50, 27), Size = UDim2.new(1, -130, 0, 14), TextTruncate = Enum.TextTruncate.AtEnd })
                local ub = pill(r, "Unban", -10, 64, Theme.Card2, function()
                    State.sendBan(b.to, nil)
                    notify("Unbanned @" .. tostring(b.nm ~= "" and b.nm or b.to), "They can use the hub again.")
                end)
                ub.TextColor3 = Theme.Text
            end
        end
        if n == 0 then label(bl, "Nobody is banned.", 12, Theme.Sub, Enum.Font.GothamMedium, { Size = UDim2.new(1, 0, 0, 30), TextXAlignment = Enum.TextXAlignment.Center }) end
    end

    function State.openBan()
        if isOpen then return end
        isOpen = true
        win.Visible = true
        sc.Scale = 0.85
        tw(sc, 0.45, { Scale = 1 }, Enum.EasingStyle.Back)
        State.refreshBans()
    end
    local function close()
        isOpen = false
        setList(false)
        tw(sc, 0.18, { Scale = 0.85 })
        task.delay(0.19, function() if not isOpen then win.Visible = false end end)
    end
    x.MouseButton1Click:Connect(function() play("click") close() end)
end)()

do local immOk, immErr = pcall(function() -- IMMERSIVE PACK: cinematic mode, snowstorm, footstep puffs, !vibe
    local I = {}
    State.Imm = I
    local StarterGui = game:GetService("StarterGui")
    local WHITE = Color3.new(1, 1, 1)
    local SNOWTEX = "rbxasset://textures/particles/sparkles_main.dds"

    ------------------------------------------------------------ CINEMATIC MODE (letterbox, no UI, movie colour grade, optional orbit camera)
    local cineGui = new("ScreenGui", { Name = "HH_Cine", IgnoreGuiInset = true, DisplayOrder = 998, ResetOnSpawn = false, Enabled = false })
    pcall(function() cineGui.Parent = (gethui and gethui()) or game:GetService("CoreGui") end)
    if not cineGui.Parent then cineGui.Parent = Gui.Parent end
    onCleanup(function() pcall(function() cineGui:Destroy() end) end)
    local topBar = new("Frame", { Size = UDim2.new(1, 0, 0, 0), BackgroundColor3 = Color3.new(0, 0, 0), BorderSizePixel = 0, Parent = cineGui })
    local botBar = new("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.fromScale(0, 1), Size = UDim2.new(1, 0, 0, 0), BackgroundColor3 = Color3.new(0, 0, 0), BorderSizePixel = 0, Parent = cineGui })
    local hint = label(botBar, "CINEMATIC  ·  F1 to exit  ·  O to orbit the camera", 13, Color3.fromRGB(200, 200, 210), Enum.Font.GothamMedium,
        { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.new(1, 0, 0, 20), TextXAlignment = Enum.TextXAlignment.Center, TextTransparency = 1 })
    local fx = {}
    local orbiting, orbitA, prevCamType = false, 0, nil
    local function setOrbit(on)
        local cam = workspace.CurrentCamera
        if on and not orbiting then
            prevCamType = cam.CameraType
            local r = getRoot()
            if r then local lv = (cam.CFrame.Position - r.Position) orbitA = math.atan2(lv.Z, lv.X) end
            cam.CameraType = Enum.CameraType.Scriptable
        elseif not on and orbiting then
            cam.CameraType = prevCamType or Enum.CameraType.Custom
        end
        orbiting = on
    end
    bind(RunService.RenderStepped, function(dt)
        if not orbiting then return end
        local r = getRoot()
        if not r then return end
        orbitA = orbitA + dt * 0.18
        local p = r.Position + Vector3.new(math.cos(orbitA) * 16, 4 + math.sin(orbitA * 0.7) * 1.5, math.sin(orbitA) * 16)
        local cam = workspace.CurrentCamera
        cam.CFrame = cam.CFrame:Lerp(CFrame.lookAt(p, r.Position + Vector3.new(0, 1.5, 0)), math.clamp(dt * 3, 0, 1))
    end)
    function I.cinematic(on)
        if on == nil then on = not I.cine end
        if on == I.cine then return end
        I.cine = on
        local vp = workspace.CurrentCamera.ViewportSize
        local h = math.floor(vp.Y * 0.11)
        if on then
            cineGui.Enabled = true
            Gui.Enabled = false
            pcall(function() StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.All, false) end)
            pcall(function() StarterGui:SetCore("TopbarEnabled", false) end)
            tw(topBar, 0.9, { Size = UDim2.new(1, 0, 0, h) }, Enum.EasingStyle.Quint)
            tw(botBar, 0.9, { Size = UDim2.new(1, 0, 0, h) }, Enum.EasingStyle.Quint)
            fx.cc = new("ColorCorrectionEffect", { Name = "HH_CineGrade", Contrast = 0, Saturation = 0, TintColor = WHITE, Parent = Lighting })
            fx.bl = new("BloomEffect", { Name = "HH_CineBloom", Intensity = 0, Size = 30, Threshold = 0.9, Parent = Lighting })
            fx.dof = new("DepthOfFieldEffect", { Name = "HH_CineDOF", FarIntensity = 0, FocusDistance = 22, InFocusRadius = 28, NearIntensity = 0, Parent = Lighting })
            tw(fx.cc, 1.2, { Contrast = 0.12, Saturation = 0.12, TintColor = Color3.fromRGB(255, 246, 236) })
            tw(fx.bl, 1.2, { Intensity = 0.35 })
            tw(fx.dof, 1.2, { FarIntensity = 0.28 })
            task.delay(0.6, function() if I.cine then tw(hint, 0.6, { TextTransparency = 0 }) task.delay(4, function() if I.cine then tw(hint, 1, { TextTransparency = 1 }) end end) end end)
        else
            setOrbit(false)
            tw(hint, 0.2, { TextTransparency = 1 })
            tw(topBar, 0.6, { Size = UDim2.new(1, 0, 0, 0) }, Enum.EasingStyle.Quint)
            tw(botBar, 0.6, { Size = UDim2.new(1, 0, 0, 0) }, Enum.EasingStyle.Quint)
            for _, e in pairs(fx) do
                tw(e, 0.6, e:IsA("ColorCorrectionEffect") and { Contrast = 0, Saturation = 0, TintColor = WHITE } or (e:IsA("BloomEffect") and { Intensity = 0 } or { FarIntensity = 0 }))
                game:GetService("Debris"):AddItem(e, 0.7)
            end
            fx = {}
            task.delay(0.6, function()
                if I.cine then return end
                cineGui.Enabled = false
                Gui.Enabled = true
                pcall(function() StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.All, true) end)
                pcall(function() StarterGui:SetCore("TopbarEnabled", true) end)
            end)
        end
    end
    bind(UIS.InputBegan, function(i, gp)
        if not I.cine or UIS:GetFocusedTextBox() then return end
        if i.KeyCode == Enum.KeyCode.F1 then I.cinematic(false)
        elseif i.KeyCode == Enum.KeyCode.O then setOrbit(not orbiting) end
    end)
    onCleanup(function() if I.cine then I.cinematic(false) end end)

    ------------------------------------------------------------ SNOWSTORM (3D snow all around you + winter haze; only you see it)
    function I.snowstorm(on)
        if on == nil then on = not I.storm end
        if on == I.storm then return end
        I.storm = on
        if on then
            local p = new("Part", { Name = "HH_Storm", Anchored = true, CanCollide = false, CanQuery = false, CanTouch = false, Transparency = 1, Size = Vector3.new(120, 1, 120), Parent = workspace })
            local flake = SZN.flake or WHITE
            local e1 = new("ParticleEmitter", { Texture = SNOWTEX, Color = ColorSequence.new(flake), Rate = 0, Lifetime = NumberRange.new(5, 7), Speed = NumberRange.new(6, 12),
                EmissionDirection = Enum.NormalId.Bottom, SpreadAngle = Vector2.new(25, 25), Acceleration = Vector3.new(5, -3, 2), Size = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.25), NumberSequenceKeypoint.new(1, 0.15) }),
                Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(0.1, 0.1), NumberSequenceKeypoint.new(0.85, 0.2), NumberSequenceKeypoint.new(1, 1) }),
                Rotation = NumberRange.new(0, 360), RotSpeed = NumberRange.new(-60, 60), LightEmission = 0.4, Parent = p })
            local e2 = new("ParticleEmitter", { Texture = SNOWTEX, Color = ColorSequence.new(flake), Rate = 0, Lifetime = NumberRange.new(4, 6), Speed = NumberRange.new(10, 16),
                EmissionDirection = Enum.NormalId.Bottom, SpreadAngle = Vector2.new(35, 35), Acceleration = Vector3.new(8, -4, 3), Size = NumberSequence.new(0.5, 0.3),
                Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(0.15, 0.35), NumberSequenceKeypoint.new(1, 1) }), LightEmission = 0.3, Parent = p })
            tw(e1, 2, { Rate = 700 }) tw(e2, 2, { Rate = 120 })
            local atm = Lighting:FindFirstChildOfClass("Atmosphere")
            local made = false
            if not atm then atm = new("Atmosphere", { Name = "HH_StormAtmo", Density = 0, Haze = 0, Parent = Lighting }) made = true end
            local old = { Density = atm.Density, Haze = atm.Haze, Color = atm.Color, Decay = atm.Decay, Glare = atm.Glare }
            tw(atm, 3, { Density = math.max(old.Density, 0.42), Haze = math.max(old.Haze, 2.2), Color = Color3.fromRGB(215, 225, 240), Decay = Color3.fromRGB(150, 165, 185), Glare = 0 })
            local c = RunService.RenderStepped:Connect(function() p.CFrame = CFrame.new(workspace.CurrentCamera.CFrame.Position + Vector3.new(0, 35, 0)) end)
            I.stormStop = function()
                c:Disconnect()
                tw(e1, 1.5, { Rate = 0 }) tw(e2, 1.5, { Rate = 0 })
                if made then tw(atm, 2, { Density = 0, Haze = 0 }) game:GetService("Debris"):AddItem(atm, 2.2) else tw(atm, 2, old) end
                game:GetService("Debris"):AddItem(p, 8)
            end
            Active.add("storm", "Snowstorm", function() I.snowstorm(false) end)
        else
            if I.stormStop then pcall(I.stormStop) I.stormStop = nil end
            Active.remove("storm")
        end
    end
    onCleanup(function() if I.storm then I.snowstorm(false) end end)

    ------------------------------------------------------------ FOOTSTEP PUFFS (little bursts of snow / leaves as you walk; only you see them)
    I.puffs = Saved.puffs == true
    local last = 0
    bind(RunService.Heartbeat, function()
        if not I.puffs or tick() - last < 0.13 then return end
        local h, r = getHum(), getRoot()
        if not h or not r or h.FloorMaterial == Enum.Material.Air or h.MoveDirection.Magnitude < 0.1 then return end
        last = tick()
        local p = new("Part", { Anchored = true, CanCollide = false, CanQuery = false, CanTouch = false, Transparency = 1, Size = Vector3.new(0.2, 0.2, 0.2),
            CFrame = CFrame.new(r.Position - Vector3.new(0, h.HipHeight + r.Size.Y / 2 - 0.2, 0)), Parent = workspace })
        local e = new("ParticleEmitter", { Texture = SNOWTEX, Color = ColorSequence.new(SZN.flake or WHITE), Rate = 0, Lifetime = NumberRange.new(0.35, 0.6), Speed = NumberRange.new(2, 4),
            SpreadAngle = Vector2.new(70, 70), EmissionDirection = Enum.NormalId.Top, Acceleration = Vector3.new(0, -10, 0), Size = NumberSequence.new(0.3, 0),
            Transparency = NumberSequence.new(0.2, 1), Parent = p })
        e:Emit(5)
        game:GetService("Debris"):AddItem(p, 0.8)
    end)
    function I.setPuffs(v) I.puffs = v Saved.puffs = v save() end

    ------------------------------------------------------------ !vibe: cinematic + snowstorm + footstep puffs, all at once
    function I.vibe()
        local on = not (I.cine and I.storm)
        I.snowstorm(on)
        I.setPuffs(on)
        if on then task.delay(0.3, function() I.cinematic(true) end) else I.cinematic(false) end
    end
end)
if not immOk then task.defer(function() notify("Immersive pack failed to load", (tostring(immErr):gsub("^.-:%d+: ", "")), 8) end) end end

do local nyeOk, nyeErr = pcall(function() -- NEW YEAR'S EVE: Times Square countdown, the ball drop, midnight celebration
    local N = {}
    State.NYE = N
    local GOLD, GOLD2, NAVY, WHITE = Color3.fromRGB(255, 205, 80), Color3.fromRGB(255, 160, 40), Color3.fromRGB(10, 16, 40), Color3.new(1, 1, 1)
    local SILVER, ICE = Color3.fromRGB(220, 230, 245), Color3.fromRGB(120, 190, 255)
    Saved.nyeET = Saved.nyeET == true

    ------------------------------------------------------------ time
    local function nowYear()
        local ok, t = pcall(function() return DateTime.now():ToLocalTime() end)
        return ok and t.Year or tonumber(os.date("%Y"))
    end
    local function midnight(year) -- start of Jan 1 of `year`, in your time zone or Times Square time (ET)
        if Saved.nyeET then
            local ok, ts = pcall(function() return DateTime.fromUniversalTime(year, 1, 1, 5, 0, 0).UnixTimestamp end)
            if ok then return ts end
        end
        local ok, ts = pcall(function() return DateTime.fromLocalTime(year, 1, 1, 0, 0, 0).UnixTimestamp end)
        return ok and ts or os.time({ year = year, month = 1, day = 1, hour = 0 })
    end
    local function nextYear() local y = nowYear() + 1 if os.time() >= midnight(y) then y = y + 1 end return y end
    local preview -- { endAt = tick() + n, year = ... } while you're previewing the drop
    local DROP = 60 -- the real ball drops during the last 60 seconds
    local function left()
        if preview then return preview.endAt - tick(), preview.year, 20 end
        local y = nextYear()
        return midnight(y) - os.time() + (1 - (tick() % 1)) * 0, y, DROP
    end

    ------------------------------------------------------------ window
    local W, H = 430, 590
    local win = new("Frame", { Name = "TimesSquare", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.52), Size = UDim2.fromOffset(W, H),
        BackgroundColor3 = Color3.fromRGB(8, 10, 22), Visible = false, ZIndex = 45, Active = true, ClipsDescendants = true, Parent = Gui }, { corner(18) })
    local sc = new("UIScale", { Scale = 0.85, Parent = win })
    local ws = new("UIStroke", { Color = WHITE, Thickness = 1.6, Parent = win })
    local wg = new("UIGradient", { Color = ColorSequence.new({ ColorSequenceKeypoint.new(0, GOLD), ColorSequenceKeypoint.new(0.35, WHITE), ColorSequenceKeypoint.new(0.7, ICE), ColorSequenceKeypoint.new(1, GOLD) }), Parent = ws })
    local isOpen = false
    local head = new("Frame", { Size = UDim2.new(1, 0, 0, 56), BackgroundColor3 = Color3.fromRGB(14, 16, 32), Parent = win }, { corner(18) })
    new("Frame", { Position = UDim2.new(0, 0, 1, -18), Size = UDim2.new(1, 0, 0, 18), BackgroundColor3 = Color3.fromRGB(14, 16, 32), BorderSizePixel = 0, Parent = head })
    local badge = new("Frame", { Position = UDim2.fromOffset(14, 12), Size = UDim2.fromOffset(32, 32), BackgroundColor3 = GOLD, Parent = head }, { corner(9),
        new("UIGradient", { Rotation = 45, Color = ColorSequence.new(Color3.fromRGB(255, 235, 160), GOLD2) }) })
    label(badge, "✦", 16, NAVY, Enum.Font.GothamBlack, { Size = UDim2.fromScale(1, 1), TextXAlignment = Enum.TextXAlignment.Center })
    local title = label(head, "Times Square · New Year's Eve", 15, WHITE, Enum.Font.GothamBold, { Position = UDim2.fromOffset(56, 11), Size = UDim2.new(1, -110, 0, 18) })
    local sub = label(head, "", 11, Color3.fromRGB(170, 180, 210), Enum.Font.GothamMedium, { Position = UDim2.fromOffset(56, 30), Size = UDim2.new(1, -110, 0, 14) })
    local x = new("TextButton", { Text = "", AutoButtonColor = false, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -12, 0.5, 0), Size = UDim2.fromOffset(30, 30),
        BackgroundColor3 = Color3.fromRGB(30, 34, 60), BackgroundTransparency = 1, Parent = head }, { corner(8) })
    local xi = makeIcon("close", x, 14, Color3.fromRGB(170, 180, 210)) xi.Position = UDim2.fromScale(0.5, 0.5)
    x.MouseEnter:Connect(function() play("hover") tw(x, 0.2, { BackgroundTransparency = 0 }) end)
    x.MouseLeave:Connect(function() tw(x, 0.3, { BackgroundTransparency = 1 }) end)
    draggable(head, win)

    -- the scene: night sky, stars, skyline, billboards, the tower and the ball
    local scene = new("Frame", { Position = UDim2.fromOffset(0, 56), Size = UDim2.new(1, 0, 0, 300), BackgroundColor3 = WHITE, ClipsDescendants = true, Parent = win })
    new("UIGradient", { Rotation = 90, Color = ColorSequence.new({ ColorSequenceKeypoint.new(0, Color3.fromRGB(6, 8, 26)), ColorSequenceKeypoint.new(0.6, Color3.fromRGB(22, 24, 70)), ColorSequenceKeypoint.new(1, Color3.fromRGB(70, 40, 90)) }), Parent = scene })
    local stars = {}
    for i = 1, 40 do
        local s = math.random(1, 2)
        stars[i] = { f = new("Frame", { Position = UDim2.fromOffset(math.random(0, W), math.random(0, 150)), Size = UDim2.fromOffset(s, s), BackgroundColor3 = WHITE, BorderSizePixel = 0, Parent = scene }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) }), p = math.random() * 6 }
    end
    -- searchlights sweeping the sky
    local beams = {}
    for i, xo in ipairs({ 70, 360 }) do
        local b = new("Frame", { AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.fromOffset(xo, 300), Size = UDim2.fromOffset(26, 330), BackgroundColor3 = WHITE, BorderSizePixel = 0, ZIndex = 1, Parent = scene },
            { new("UIGradient", { Rotation = -90, Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.75), NumberSequenceKeypoint.new(1, 1) }) }) })
        beams[i] = { f = b, p = i * 1.7 }
    end
    -- skyline with flickering windows
    local wins = {}
    local function building(xo, w, h, col)
        local b = new("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.fromOffset(xo, 300), Size = UDim2.fromOffset(w, h), BackgroundColor3 = col, BorderSizePixel = 0, ZIndex = 2, Parent = scene })
        for wy = 10, h - 12, 12 do
            for wx = 6, w - 10, 10 do
                if math.random() < 0.55 then
                    local wf = new("Frame", { Position = UDim2.fromOffset(wx, wy), Size = UDim2.fromOffset(4, 5), BackgroundColor3 = math.random() < 0.8 and Color3.fromRGB(255, 220, 140) or ICE,
                        BackgroundTransparency = math.random() * 0.5, BorderSizePixel = 0, ZIndex = 3, Parent = b })
                    wins[#wins + 1] = wf
                end
            end
        end
        return b
    end
    local bx = 0
    while bx < W do
        local w = math.random(34, 60)
        if not (bx + w > W / 2 - 50 and bx < W / 2 + 50) then building(bx, w, math.random(70, 150), Color3.fromRGB(math.random(14, 22), math.random(16, 24), math.random(36, 50))) end
        bx = bx + w + 2
    end
    -- billboards with shifting colours
    local boards = {}
    for i, b in ipairs({ { 18, 190, 70, 40 }, { W - 92, 176, 74, 46 }, { 108, 220, 46, 30 }, { W - 160, 214, 50, 32 } }) do
        local f = new("Frame", { Position = UDim2.fromOffset(b[1], b[2]), Size = UDim2.fromOffset(b[3], b[4]), BackgroundColor3 = WHITE, BorderSizePixel = 0, ZIndex = 4, Parent = scene }, { corner(3) })
        local g = new("UIGradient", { Color = ColorSequence.new({ ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 60, 120)), ColorSequenceKeypoint.new(0.5, Color3.fromRGB(80, 160, 255)), ColorSequenceKeypoint.new(1, GOLD) }), Parent = f })
        label(f, ({ "2027", "HNY", "NYC", "✦" })[i], math.floor(b[4] * 0.5), WHITE, Enum.Font.GothamBlack, { Size = UDim2.fromScale(1, 1), TextXAlignment = Enum.TextXAlignment.Center, ZIndex = 5 })
        boards[i] = g
    end
    -- One Times Square: tower, pole, ball, and the year in lights on top
    local tower = new("Frame", { AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.fromOffset(W / 2, 300), Size = UDim2.fromOffset(84, 170), BackgroundColor3 = Color3.fromRGB(26, 28, 52), BorderSizePixel = 0, ZIndex = 3, Parent = scene },
        { new("UIGradient", { Rotation = 0, Color = ColorSequence.new(Color3.fromRGB(40, 44, 80), Color3.fromRGB(20, 22, 44)) }) })
    for i = 1, 5 do new("Frame", { Position = UDim2.fromOffset(6, 24 + i * 24), Size = UDim2.new(1, -12, 0, 14), BackgroundColor3 = WHITE, BorderSizePixel = 0, ZIndex = 4, Parent = tower },
        { new("UIGradient", { Color = ColorSequence.new(Color3.fromRGB(255, 80, 120), Color3.fromRGB(80, 170, 255)) }) }) end
    local yearSign = label(tower, "2027", 22, GOLD, Enum.Font.GothamBlack, { Position = UDim2.fromOffset(0, 2), Size = UDim2.new(1, 0, 0, 24), TextXAlignment = Enum.TextXAlignment.Center, ZIndex = 5 })
    new("UIStroke", { Color = GOLD2, Thickness = 1, Transparency = 0.3, Parent = yearSign })
    local POLE_TOP, POLE_BOT = 46, 128
    new("Frame", { AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.fromOffset(W / 2, POLE_TOP - 6), Size = UDim2.fromOffset(4, POLE_BOT - POLE_TOP + 8), BackgroundColor3 = SILVER, BorderSizePixel = 0, ZIndex = 3, Parent = scene })
    local ballGlow = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(W / 2, POLE_TOP), Size = UDim2.fromOffset(70, 70), BackgroundColor3 = GOLD, BackgroundTransparency = 0.8, ZIndex = 4, Parent = scene },
        { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
    local ball = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(W / 2, POLE_TOP), Size = UDim2.fromOffset(38, 38), BackgroundColor3 = WHITE, ZIndex = 6, Parent = scene },
        { new("UICorner", { CornerRadius = UDim.new(1, 0) }), new("UIStroke", { Color = WHITE, Thickness = 1.5, Transparency = 0.2 }) })
    local ballG = new("UIGradient", { Color = ColorSequence.new({ ColorSequenceKeypoint.new(0, SILVER), ColorSequenceKeypoint.new(0.25, GOLD), ColorSequenceKeypoint.new(0.5, ICE), ColorSequenceKeypoint.new(0.75, Color3.fromRGB(255, 120, 200)), ColorSequenceKeypoint.new(1, SILVER) }), Parent = ball })
    for i = 1, 3 do new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, i / 4), Size = UDim2.new(1, -math.abs(2 - i) * 12, 0, 1), BackgroundColor3 = WHITE, BackgroundTransparency = 0.55, BorderSizePixel = 0, ZIndex = 7, Parent = ball }) end
    new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.new(0, 1, 1, -6), BackgroundColor3 = WHITE, BackgroundTransparency = 0.55, BorderSizePixel = 0, ZIndex = 7, Parent = ball })
    local crowd = new("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.fromOffset(0, 300), Size = UDim2.new(1, 0, 0, 16), BackgroundColor3 = Color3.fromRGB(8, 8, 18), BorderSizePixel = 0, ZIndex = 8, Parent = scene })
    local heads = {}
    for hx = 4, W, 9 do heads[#heads + 1] = new("Frame", { AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.fromOffset(hx, 2), Size = UDim2.fromOffset(7, 7), BackgroundColor3 = Color3.fromRGB(8, 8, 18), ZIndex = 8, Parent = crowd }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) }) end

    -- countdown
    local cd = label(win, "", 46, GOLD, Enum.Font.GothamBlack, { Position = UDim2.fromOffset(0, 366), Size = UDim2.new(1, 0, 0, 52), TextXAlignment = Enum.TextXAlignment.Center })
    new("UIGradient", { Rotation = 90, Color = ColorSequence.new(Color3.fromRGB(255, 240, 190), GOLD2), Parent = cd })
    local cdSub = label(win, "", 12, Color3.fromRGB(170, 180, 210), Enum.Font.GothamBold, { Position = UDim2.fromOffset(0, 418), Size = UDim2.new(1, 0, 0, 16), TextXAlignment = Enum.TextXAlignment.Center })
    local function btn(text, xo, y, w, cb)
        local b = new("TextButton", { Text = text, AutoButtonColor = false, Position = UDim2.fromOffset(xo, y), Size = UDim2.fromOffset(w, 38), BackgroundColor3 = Color3.fromRGB(24, 28, 54),
            TextColor3 = WHITE, Font = Enum.Font.GothamBold, TextSize = 12, Parent = win }, { corner(10) })
        local st = new("UIStroke", { Color = Color3.fromRGB(60, 66, 110), Transparency = 0.2, ApplyStrokeMode = Enum.ApplyStrokeMode.Border, Parent = b })
        local s = new("UIScale", { Parent = b })
        b.MouseEnter:Connect(function() play("hover") tw(s, 0.2, { Scale = 1.04 }) tw(st, 0.25, { Color = GOLD, Transparency = 0 }) end)
        b.MouseLeave:Connect(function() tw(s, 0.3, { Scale = 1 }) tw(st, 0.3, { Color = Color3.fromRGB(60, 66, 110), Transparency = 0.2 }) end)
        b.MouseButton1Click:Connect(function() play("click") tw(s, 0.07, { Scale = 0.95 }) task.delay(0.07, function() tw(s, 0.35, { Scale = 1 }, Enum.EasingStyle.Back) end) cb(b) end)
        return b
    end
    local bw = (W - 24 - 16) / 3
    local prevB = btn("▶  Preview the drop", 12, 446, bw, function() N.preview() end)
    btn("Fireworks", 12 + bw + 8, 446, bw, function()
        if State.Fun then State.Fun.fireworks(LP) State.Fun.confetti(LP) end
        if State.sendFx then State.sendFx("fireworks") end
    end)
    local etB
    etB = btn("", 12 + 2 * (bw + 8), 446, bw, function() Saved.nyeET = not Saved.nyeET save() etB.Text = Saved.nyeET and "Time: New York" or "Time: Mine" end)
    etB.Text = Saved.nyeET and "Time: New York" or "Time: Mine"
    -- resolution
    local rc = new("Frame", { Position = UDim2.fromOffset(12, 494), Size = UDim2.new(1, -24, 0, 80), BackgroundColor3 = Color3.fromRGB(16, 20, 42), Parent = win }, { corner(12) })
    local rst = new("UIStroke", { Color = Color3.fromRGB(60, 66, 110), Transparency = 0.3, ApplyStrokeMode = Enum.ApplyStrokeMode.Border, Parent = rc })
    local resTitle = label(rc, "MY 2027 RESOLUTION", 10, GOLD, Enum.Font.GothamBlack, { Position = UDim2.fromOffset(12, 9), Size = UDim2.fromOffset(300, 12) })
    local res = new("TextBox", { BackgroundTransparency = 1, Position = UDim2.fromOffset(12, 26), Size = UDim2.new(1, -24, 1, -34), Font = Enum.Font.GothamMedium, TextSize = 13, Text = Saved.resolution or "",
        PlaceholderText = "This year I'm going to...", PlaceholderColor3 = Color3.fromRGB(110, 118, 150), TextColor3 = WHITE, TextWrapped = true,
        TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top, ClearTextOnFocus = false, Parent = rc })
    res.Focused:Connect(function() tw(rst, 0.2, { Color = GOLD, Transparency = 0 }) end)
    res.FocusLost:Connect(function() tw(rst, 0.3, { Color = Color3.fromRGB(60, 66, 110), Transparency = 0.3 }) Saved.resolution = res.Text:sub(1, 160) save() end)
    do local lastLen = #res.Text res:GetPropertyChangedSignal("Text"):Connect(function() if res:IsFocused() and #res.Text ~= lastLen then play("type") end lastLen = #res.Text end) end

    ------------------------------------------------------------ full-screen final 10 seconds + midnight
    local big = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(0, 0, 0), BackgroundTransparency = 1, Visible = false, ZIndex = 300, Parent = Gui })
    local bigN = label(big, "", 220, WHITE, Enum.Font.GothamBlack, { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.48), Size = UDim2.fromOffset(600, 260), TextXAlignment = Enum.TextXAlignment.Center, ZIndex = 301 })
    local bigG = new("UIGradient", { Rotation = 90, Color = ColorSequence.new(Color3.fromRGB(255, 245, 200), GOLD2), Parent = bigN })
    local bigS = new("UIScale", { Parent = bigN })
    local bigSub = label(big, "", 26, WHITE, Enum.Font.GothamBold, { AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0.48, 120), Size = UDim2.fromOffset(700, 34), TextXAlignment = Enum.TextXAlignment.Center, ZIndex = 301, TextTransparency = 1 })
    local lastShown, celebrated = nil, {}
    local function showNumber(n)
        if lastShown == n then return end
        lastShown = n
        if not big.Visible then big.Visible = true tw(big, 0.6, { BackgroundTransparency = 0.55 }) end
        bigN.Text = tostring(n)
        bigN.TextTransparency = 0
        bigS.Scale = 1.6
        tw(bigS, 0.85, { Scale = 0.9 }, Enum.EasingStyle.Quint)
        task.delay(0.55, function() if lastShown == n then tw(bigN, 0.4, { TextTransparency = 0.6 }) end end)
        play(n <= 3 and "on" or "click")
    end
    function N.celebrate(year)
        if celebrated[year] then return end
        celebrated[year] = true
        lastShown = nil
        big.Visible = true
        big.BackgroundTransparency = 0.55
        bigN.Text = "HAPPY NEW YEAR"
        bigN.TextSize = 92
        bigN.TextTransparency = 0
        bigS.Scale = 0.6
        tw(bigS, 0.9, { Scale = 1 }, Enum.EasingStyle.Back)
        bigSub.Text = "✦  WELCOME TO " .. year .. "  ✦"
        tw(bigSub, 0.8, { TextTransparency = 0 })
        for i = 1, 4 do task.delay(i * 0.2, function() play("on") end) end
        local F = State.Fun
        if F then
            for i = 0, 3 do task.delay(i * 1.2, function() pcall(F.fireworks, LP) end) end
            task.delay(0.2, function() pcall(F.confetti, LP) end)
            task.delay(2.6, function() pcall(F.confetti, LP) end)
        end
        if State.sendFx and not preview then State.sendFx("combo") end
        notify("🎆 Happy New Year!", "Welcome to " .. year .. (Saved.resolution and Saved.resolution ~= "" and (" · your resolution: " .. Saved.resolution) or ""), 10)
        task.delay(7, function()
            tw(big, 1.2, { BackgroundTransparency = 1 }) tw(bigN, 1.2, { TextTransparency = 1 }) tw(bigSub, 1.2, { TextTransparency = 1 })
            task.delay(1.25, function() big.Visible = false bigN.TextSize = 220 end)
        end)
    end
    function N.preview()
        if preview then return end
        preview = { endAt = tick() + 21, year = nextYear() }
        celebrated[preview.year] = nil
        prevB.Text = "Previewing..."
        notify("Ball drop preview", "A 20-second version of the real thing", 4)
    end

    ------------------------------------------------------------ the clock (always running, so midnight finds you even with the window closed)
    local openedForDrop = {}
    local function fmt(s)
        s = math.max(0, math.floor(s))
        local d, h, m, ss = s // 86400, s % 86400 // 3600, s % 3600 // 60, s % 60
        if d > 0 then return ("%dd %02d:%02d:%02d"):format(d, h, m, ss) end
        return ("%02d:%02d:%02d"):format(h, m, ss)
    end
    task.spawn(function()
        while Gui.Parent do
            local l, year, window = left()
            if preview and l <= -1 then preview = nil prevB.Text = "▶  Preview the drop" end
            if not preview and l <= DROP and l > DROP - 1.2 and not openedForDrop[year] then
                openedForDrop[year] = true
                notify("🎆 The ball is dropping!", "One minute to " .. year, 6)
                N.open()
            end
            if l <= 10.5 and l > 0.5 then showNumber(math.ceil(l - 0.5))
            elseif l <= 0.5 and l > -2 then N.celebrate(year) end
            if win.Visible then
                cd.Text = l > 0 and fmt(l) or "00:00:00"
                cdSub.Text = l > 0 and ("UNTIL " .. year .. (preview and "  ·  PREVIEW" or "")) or ("HAPPY " .. year .. "!")
                yearSign.Text = tostring(year)
                resTitle.Text = "MY " .. year .. " RESOLUTION"
                sub.Text = l > 0 and ("Midnight " .. (Saved.nyeET and "in New York (ET)" or "in your time zone") .. "  ·  " .. os.date("%I:%M %p")) or "Happy New Year!"
            end
            task.wait(0.1)
        end
    end)
    -- animation
    bind(RunService.RenderStepped, function(dt)
        if not win.Visible then return end
        local t = tick()
        wg.Rotation = (wg.Rotation + dt * 40) % 360
        ballG.Rotation = (ballG.Rotation + dt * 90) % 360
        for _, s in ipairs(stars) do s.f.BackgroundTransparency = 0.25 + (math.sin(t * 2 + s.p) + 1) * 0.3 end
        for i, b in ipairs(beams) do b.f.Rotation = math.sin(t * 0.5 + b.p) * 28 end
        for i, g in ipairs(boards) do g.Offset = Vector2.new(math.sin(t * 0.8 + i) * 0.5, 0) end
        if math.random() < 0.2 then local w = wins[math.random(#wins)] if w then w.BackgroundTransparency = math.random() < 0.5 and 0.1 or 0.7 end end
        local l, _, window = left()
        local p = (l <= window) and math.clamp(1 - l / window, 0, 1) or 0
        local y = POLE_TOP + (POLE_BOT - POLE_TOP) * p
        ball.Position = UDim2.fromOffset(W / 2, y)
        ballGlow.Position = ball.Position
        local pulse = (math.sin(t * 3) + 1) / 2
        ballGlow.Size = UDim2.fromOffset(58 + pulse * 18 + p * 30, 58 + pulse * 18 + p * 30)
        ballGlow.BackgroundTransparency = 0.82 - p * 0.3
        local hype = l <= window and 1 or 0.15
        for i, h in ipairs(heads) do h.Position = UDim2.fromOffset(h.Position.X.Offset, 2 - math.max(0, math.sin(t * (6 + i % 5) + i)) * 4 * hype) end
    end)

    function N.open()
        if isOpen then return end
        isOpen = true
        win.Visible = true
        sc.Scale = 0.85
        tw(sc, 0.5, { Scale = 1 }, Enum.EasingStyle.Back)
    end
    function N.close()
        if not isOpen then return end
        isOpen = false
        tw(sc, 0.2, { Scale = 0.85 })
        task.delay(0.21, function() if not isOpen then win.Visible = false end end)
    end
    x.MouseButton1Click:Connect(function() play("click") N.close() end)
end)
if not nyeOk then task.defer(function() notify("New Year's Eve failed to load", (tostring(nyeErr):gsub("^.-:%d+: ", "")), 8) end) end end

;(function() -- SEARCH: find any setting or command
    local page = makePage("Search")
    local tb = inputBox(page, "Search settings & commands...")
    local info = section(page, "TRY: fly, shaders, speed, friend, volume")
    local list = listFrame(page, 6)
    local empty = emptyLabel(list, "Nothing found. Try another word.")
    local rows = {}
    local function pageOf(c) for id, pg in pairs(Pages) do if c:IsDescendantOf(pg) then return id end end end
    local function flash(c)
        local st = c:FindFirstChildOfClass("UIStroke")
        if not st then return end
        local c0, t0, tr0 = st.Color, st.Thickness, st.Transparency
        for _ = 1, 2 do
            tw(st, 0.18, { Color = Theme.Accent, Thickness = 2.4, Transparency = 0 })
            task.wait(0.25)
            tw(st, 0.25, { Color = c0, Thickness = t0, Transparency = tr0 })
            task.wait(0.25)
        end
    end
    local function jump(e)
        local pid = pageOf(e.card)
        if not pid then
            if e.card:IsDescendantOf(ShaderWin) then openShaders() task.delay(0.3, flash, e.card) end
            return
        end
        openTab(pid)
        task.delay(0.15, function()
            local pg = Pages[pid]
            pg.CanvasPosition = Vector2.new(0, math.max(0, e.card.AbsolutePosition.Y - pg.AbsolutePosition.Y + pg.CanvasPosition.Y - 14))
            flash(e.card)
        end)
    end
    local function build()
        for _, r in ipairs(rows) do r:Destroy() end
        rows = {}
        local q = (tb.Text:lower():gsub("^%s+", ""):gsub("%s+$", ""))
        if q == "" then info.Text = "TRY: fly, shaders, speed, friend, volume" empty.Visible = false return end
        local qc = (q:gsub("^!", ""))
        local n = 0
        local function addRow(title, sub, chip, cb)
            n = n + 1
            local c = card(list, 52, n)
            c.ClipsDescendants = true
            hoverable(c)
            label(c, title, 14, Theme.Text, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(14, 9), Size = UDim2.new(1, -120, 0, 18), TextTruncate = Enum.TextTruncate.AtEnd })
            label(c, sub, 11, Theme.Sub, Enum.Font.Gotham, { Position = UDim2.fromOffset(14, 28), Size = UDim2.new(1, -120, 0, 14), TextTruncate = Enum.TextTruncate.AtEnd })
            new("TextLabel", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -12, 0.5, 0), Size = UDim2.fromOffset(0, 22), AutomaticSize = Enum.AutomaticSize.X,
                BackgroundColor3 = Theme.Accent, BackgroundTransparency = 0.8, Text = chip, TextColor3 = Theme.Accent, TextSize = 10, Font = Enum.Font.GothamBold, Parent = c },
                { corner(7), new("UIPadding", { PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8) }) })
            c.MouseButton1Click:Connect(function() play("click") press(c) cb() end)
            rows[#rows + 1] = c
            c.Size = UDim2.new(1, 0, 0, 0)
            task.delay(math.min(n, 12) * 0.02, function() if c.Parent then tw(c, 0.3, { Size = UDim2.new(1, 0, 0, 52) }) end end)
        end
        for _, e in ipairs(Registry) do
            if n >= 25 then break end
            if e.card.Parent and (e.text:lower():find(qc, 1, true) or e.desc:lower():find(qc, 1, true)) then
                addRow(e.text, e.desc, pageOf(e.card) or "Shaders", function() jump(e) end)
            end
        end
        for _, cmd in ipairs(Commands) do
            if n >= 45 then break end
            if cmd.name:find(qc, 1, true) or cmd.desc:lower():find(qc, 1, true) then
                addRow("!" .. cmd.name, cmd.desc, "Command", function()
                    if cmd.arg and not cmd.optional then
                        openTab("Commands")
                        if SB.cmdBox then SB.cmdBox.Text = "!" .. cmd.name .. " " end
                    else
                        cmd.run("")
                    end
                end)
            end
        end
        info.Text = n .. " RESULT" .. (n == 1 and "" or "S")
        empty.Visible = n == 0
    end
    tb:GetPropertyChangedSignal("Text"):Connect(build)
    PageHooks.Search = function()
        task.wait(0.1)
        if not UIS.TouchEnabled then tb:CaptureFocus() end
    end
end)()

local StatsPill
;(function()
    local page = makePage("Settings")
    local UGS
    pcall(function() UGS = UserSettings():GetService("UserGameSettings") end)

    section(page, "PERFORMANCE")
    do -- FPS cap: pick from a dropdown instead of a slider
        local OPTS = { 5, 30, 60, 80, 120, 140, 180, 240 }
        local function nearest(v) local best = OPTS[1] for _, o in ipairs(OPTS) do if math.abs(o - v) < math.abs(best - v) then best = o end end return best end
        local c = card(page, 52)
        c.ClipsDescendants = true
        hoverable(c)
        label(c, "FPS Cap", 14, Theme.Text, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(14, 0), Size = UDim2.new(1, -140, 0, 52) })
        local pick = new("TextButton", { Text = "", AutoButtonColor = false, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -12, 0, 11), Size = UDim2.fromOffset(104, 30),
            BackgroundColor3 = Theme.Card2, Parent = c }, { corner(8), stroke(Theme.Stroke, 1, 0.3) })
        local pickT = label(pick, "", 12, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(10, 0), Size = UDim2.new(1, -30, 1, 0) })
        local arrow = makeIcon("chev", pick, 12, Theme.Sub)
        arrow.Position = UDim2.new(1, -14, 0.5, 0) arrow.Rotation = 90
        local grid = new("Frame", { Position = UDim2.fromOffset(12, 56), Size = UDim2.new(1, -24, 0, 76), BackgroundTransparency = 1, Parent = c },
            { new("UIGridLayout", { CellSize = UDim2.new(0.25, -6, 0, 34), CellPadding = UDim2.fromOffset(8, 8), SortOrder = Enum.SortOrder.LayoutOrder }) })
        local chips, open = {}, false
        local function draw()
            local cur = Saved.fpsCap
            pickT.Text = cur and (cur .. " fps") or "Not set"
            for _, ch in ipairs(chips) do
                local on = ch.v == cur
                tw(ch.b, 0.2, { BackgroundColor3 = on and Theme.Accent or Theme.Card2 })
                ch.b.TextColor3 = on and Color3.new(1, 1, 1) or Theme.Text
            end
        end
        local function setOpen(v)
            open = v
            tw(c, 0.35, { Size = UDim2.new(1, 0, 0, v and 142 or 52) })
            tw(arrow, 0.3, { Rotation = v and -90 or 90 })
        end
        function State.setFpsCap(v, quiet)
            v = nearest(v)
            if not setfpscap then if not quiet then notify("Not supported", "Your executor can't cap FPS") end return end
            pcall(setfpscap, v)
            Saved.fpsCap = v save()
            draw()
            if not quiet then notify("FPS cap", v .. " fps") end
        end
        for i, v in ipairs(OPTS) do
            local b = new("TextButton", { Text = v .. "", AutoButtonColor = false, BackgroundColor3 = Theme.Card2, TextColor3 = Theme.Text, Font = Enum.Font.GothamBold, TextSize = 12,
                LayoutOrder = i, Parent = grid }, { corner(8) })
            local sc = new("UIScale", { Parent = b })
            b.MouseEnter:Connect(function() play("hover") tw(sc, 0.2, { Scale = 1.06 }, Enum.EasingStyle.Back) end)
            b.MouseLeave:Connect(function() tw(sc, 0.25, { Scale = 1 }) end)
            b.MouseButton1Click:Connect(function() play("click") State.setFpsCap(v) setOpen(false) end)
            chips[#chips + 1] = { b = b, v = v }
        end
        pick.MouseButton1Click:Connect(function() play("click") setOpen(not open) end)
        draw()
        if Saved.fpsCap and setfpscap then pcall(setfpscap, Saved.fpsCap) end
    end
    button(page, "FPS Boost", "Strips textures & particles (rejoin to undo)", function()
        local n = 0
        for _, d in ipairs(workspace:GetDescendants()) do
            if not (LP.Character and d:IsDescendantOf(LP.Character)) then
                if d:IsA("BasePart") then d.Material = Enum.Material.SmoothPlastic d.Reflectance = 0 n = n + 1
                elseif d:IsA("Decal") or d:IsA("Texture") then d.Transparency = 1
                elseif d:IsA("ParticleEmitter") or d:IsA("Trail") or d:IsA("Smoke") or d:IsA("Fire") or d:IsA("Sparkles") then d.Enabled = false end
            end
        end
        Lighting.GlobalShadows = false
        pcall(function() workspace.Terrain.WaterWaveSize = 0 workspace.Terrain.WaterReflectance = 0 end)
        notify("FPS Boost applied", n .. " parts simplified.")
    end)
    toggle({ parent = page, text = "FPS & Ping Counter", desc = "Small overlay in the top-left", cb = function(v)
        StatsPill.Visible = true
        tw(StatsPill, 0.3, { GroupTransparency = v and 0 or 1 })
        if not v then task.delay(0.31, function() if StatsPill.GroupTransparency > 0.9 then StatsPill.Visible = false end end) end
    end })

    section(page, "INTERFACE")
    toggle({ parent = page, text = "Remember Toggles", desc = "Turn your toggles back on next time you load", default = Saved.remember ~= false, silentDefault = true,
        cb = function(v) Saved.remember = v save() end })
    do
        local kc2 = card(page, 46)
        hoverable(kc2)
        label(kc2, "Quick Bar Key", 14, Theme.Text, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(14, 0), Size = UDim2.new(1, -100, 1, 0) })
        local kp2 = new("TextLabel", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -14, 0.5, 0), Size = UDim2.fromOffset(84, 26), BackgroundColor3 = Theme.Card2,
            Text = Saved.qkey or "Semicolon", TextColor3 = Theme.Text, Font = Enum.Font.GothamBold, TextSize = 11, Parent = kc2 }, { corner(8) })
        local waiting2 = false
        kc2.MouseButton1Click:Connect(function() play("click") waiting2 = true kp2.Text = "press..." end)
        bind(UIS.InputBegan, function(i)
            if waiting2 and i.UserInputType == Enum.UserInputType.Keyboard then
                waiting2 = false
                Saved.qkey = i.KeyCode.Name
                kp2.Text = Saved.qkey
                save()
            end
        end)
    end
    toggle({ parent = page, text = "Christmas Intro Song", desc = "Jingle Bells when the hub loads, then fades out", default = Saved.xmasSong ~= false, silentDefault = true,
        cb = function(v) Saved.xmasSong = v save() end })
    toggle({ parent = page, text = "Loading Screen", desc = "Snow, lights and a Christmas countdown when the hub loads", default = Saved.loader ~= false, silentDefault = true,
        cb = function(v) Saved.loader = v save() end })
    toggle({ parent = page, text = "UI Sounds", desc = "Hover, click, tab and notification sounds", default = Saved.uiSounds, silentDefault = true, cb = function(v) Saved.uiSounds = v save() if v then play("on") end end })
    slider(page, "UI Sound Volume", 0, 100, Saved.uiVol * 100, 1, "%", function(v) Saved.uiVol = v / 100 play("click") save() end)
    slider(page, "Side Bar Size", 50, 110, math.floor((tonumber(Saved.dockSize) or 0.8) * 100 + 0.5), 1, "%", function(v) Saved.dockSize = v / 100 save() if State.fitDock then State.fitDock() end end)
    toggle({ parent = page, text = "Troll Tools", desc = "Turns the Troll window and the troll commands on or off", default = Saved.trollOn ~= false, silentDefault = true,
        cb = function(v) Saved.trollOn = v save() if not v and State.Troll then State.Troll.panic() end end })

    local kc = card(page, 46)
    hoverable(kc)
    label(kc, "Hide / Show Key", 14, Theme.Text, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(14, 0), Size = UDim2.new(1, -100, 1, 0) })
    local kp = new("TextLabel", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -14, 0.5, 0), Size = UDim2.fromOffset(70, 26), BackgroundColor3 = Theme.Card2,
        Text = Saved.key, TextColor3 = Theme.Text, Font = Enum.Font.GothamBold, TextSize = 12, Parent = kc }, { corner(8), stroke(Theme.Stroke, 1, 0.2) })
    local waiting = false
    kc.MouseButton1Click:Connect(function()
        play("click")
        waiting = true
        kp.Text = "press..."
        tw(kp, 0.2, { BackgroundColor3 = Theme.Accent })
    end)
    bind(UIS.InputBegan, function(i)
        if waiting and i.UserInputType == Enum.UserInputType.Keyboard then
            waiting = false
            Saved.key = i.KeyCode.Name
            kp.Text = Saved.key
            tw(kp, 0.2, { BackgroundColor3 = Theme.Card2 })
            save()
            notify("Keybind set", "Press " .. Saved.key .. " to hide / show the hub.")
        end
    end)
    SB.keyWaiting = function() return waiting end

    section(page, "HUB")
    local unload = button(page, "Unload Hub", "Turns everything off and removes the UI", function()
        notify("Unloading...")
        task.wait(0.4)
        if ENV.HeadlessHubCleanup then ENV.HeadlessHubCleanup() end
    end)
    unload:FindFirstChildOfClass("TextLabel").TextColor3 = Theme.Bad
end)()

-- stats overlay
do
StatsPill = new("CanvasGroup", { Position = UDim2.fromOffset(16, 64), Size = UDim2.fromOffset(150, 30), BackgroundColor3 = Theme.Bar, GroupTransparency = 1, Visible = false, Parent = Gui }, { corner(15) })
innerBorder(StatsPill, 15, 0.2)
local statDot = new("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 12, 0.5, 0), Size = UDim2.fromOffset(8, 8), BackgroundColor3 = Theme.Accent, Parent = StatsPill }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
onAccent(function(a) statDot.BackgroundColor3 = a end)
local statTxt = label(StatsPill, "", 12, Theme.Text, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(28, 0), Size = UDim2.new(1, -34, 1, 0) })
task.spawn(function()
    while Gui.Parent do
        if StatsPill.Visible then statTxt.Text = Stat.fps .. " FPS  ·  " .. getPing() .. " ms" end
        task.wait(0.5)
    end
end)
end

------------------------------------------------------------------ HUB NAMETAGS (auto-synced) + HUB USERS + OWNER NAMETAG STUDIO
;(function()
    local OWNER_ID = 9755612419
    local IS_OWNER = State.ADMINS[LP.UserId] ~= nil -- owner or co-owner: can give tags and ban
    local LIVE = "https://ntfy.sh/hh5live" .. OWNER_ID     -- presence + instant tag updates (everyone, every server)
    local GRANTS = "https://ntfy.sh/hh5tags" .. OWNER_ID   -- custom tag history (so new people get tags too)
    local FAR = 90
    local ANNOUNCE_EVERY, WINDOW = 240, "600s"             -- stays under ntfy's free daily message limit
    local PRESENCE_TTL = 500                                -- seconds without a heartbeat before someone's hub tag disappears (heartbeat = every 240s)
    local Tags, Cards = {}, {}
    local HubUsers = { [LP.UserId] = true }
    local Online = {}
    if State.TagsOn == nil then State.TagsOn = true end
    Saved.tags = Saved.tags or {}
    local C3 = Color3.fromRGB
    local WHITE = Color3.new(1, 1, 1)
    local function seq(...)
        local cols, kp = { ... }, {}
        for i, c in ipairs(cols) do kp[i] = ColorSequenceKeypoint.new((i - 1) / (#cols - 1), c) end
        return ColorSequence.new(kp)
    end
    local THEMES = {
        owner        = { label = "Owner", grad = seq(C3(235, 40, 60), WHITE, C3(235, 40, 60)), bg = C3(40, 10, 16), fx = "snow", emoji = "👑" },
        classic      = { label = "Classic", grad = seq(C3(30, 30, 34), C3(205, 205, 212), C3(30, 30, 34)), bg = C3(9, 9, 11), emoji = "✨",
                         tag = seq(C3(150, 150, 158), WHITE, C3(150, 150, 158)) },
        christmas    = { label = "Christmas", grad = seq(C3(215, 35, 50), WHITE, C3(40, 170, 90), C3(215, 35, 50)), bg = C3(26, 8, 10), fx = "snow", emoji = "🎄" },
        fall         = { label = "Fall", grad = seq(C3(225, 105, 30), C3(255, 205, 95), C3(150, 65, 25)), bg = C3(34, 16, 6), fx = "leaves", emoji = "🍂",
                         leaf = { C3(230, 110, 30), C3(200, 60, 30), C3(240, 180, 60), C3(150, 80, 30) } },
        thanksgiving = { label = "Thanksgiving", grad = seq(C3(165, 80, 30), C3(255, 228, 175), C3(225, 145, 40)), bg = C3(36, 20, 10), fx = "leaves", emoji = "🦃",
                         leaf = { C3(235, 145, 40), C3(175, 70, 30), C3(245, 205, 115) }, slow = true },
        summer       = { label = "Summer", grad = seq(C3(40, 200, 230), C3(255, 225, 90), C3(255, 120, 110)), bg = C3(6, 30, 40), fx = "bubbles", emoji = "☀️" },
        user         = { label = "Hub User", grad = seq(C3(120, 120, 130), WHITE, C3(120, 120, 130)), bg = C3(22, 22, 27) },
    }
    local THEME_ORDER = { "classic", "christmas", "fall", "thanksgiving", "summer" }
    -- the default hub-user nametag follows YOUR hub theme (live): tinted card, border and ring in the theme colour
    onAccent(function(a)
        THEMES.user.grad = seq(a:Lerp(C3(0, 0, 0), 0.25), a:Lerp(WHITE, 0.7), a:Lerp(C3(0, 0, 0), 0.25))
        THEMES.user.bg = C3(20, 21, 26):Lerp(a, 0.22)
    end)

    -- custom nametag colours: top + bottom colour typed as #hex, "r,g,b" or a colour name -> a vertical two-colour gradient
    local COLOR_NAMES = { red = "FF2D3C", orange = "FF8A1F", yellow = "FFE24A", gold = "FFC400", green = "2ECC71", lime = "9BFF3C", mint = "7DFFC4", teal = "14B8A6", cyan = "22E5FF", aqua = "22E5FF",
        sky = "5CC8FF", blue = "2F6BFF", navy = "10246B", indigo = "4B2DBB", purple = "8A3CFF", violet = "B07CFF", lavender = "C9B8FF", magenta = "FF2DDC", pink = "FF7AC8", hotpink = "FF3D9A",
        coral = "FF6F61", salmon = "FF9A8A", peach = "FFC2A1", crimson = "DC143C", maroon = "7A1020", brown = "8B5A2B", white = "FFFFFF", black = "000000", gray = "8C8C96", grey = "8C8C96", silver = "C9CCD6" }
    local function parseColor(str)
        if type(str) ~= "string" then return nil end
        str = str:gsub("^%s+", ""):gsub("%s+$", ""):lower()
        if str == "" then return nil end
        local hex = COLOR_NAMES[str] or str:match("^#?(%x%x%x%x%x%x)$")
        if not hex then local h3 = str:match("^#?(%x%x%x)$") if h3 then hex = h3:gsub(".", "%0%0") end end
        if not hex and str:match("^0x%x%x%x%x%x%x$") then hex = str:sub(3) end
        if hex then return Color3.fromRGB(tonumber(hex:sub(1, 2), 16), tonumber(hex:sub(3, 4), 16), tonumber(hex:sub(5, 6), 16)) end
        local r, g, b = str:match("^(%d+)%s*[, ]%s*(%d+)%s*[, ]%s*(%d+)$")
        if r and tonumber(r) <= 255 and tonumber(g) <= 255 and tonumber(b) <= 255 then return Color3.fromRGB(tonumber(r), tonumber(g), tonumber(b)) end
        return nil
    end
    local function hexOf(c) return string.format("#%02X%02X%02X", math.floor(c.R * 255 + 0.5), math.floor(c.G * 255 + 0.5), math.floor(c.B * 255 + 0.5)) end
    local function normColor(str) local c = parseColor(str) return c and hexOf(c) or nil end
    local function deriveTheme(base, ca, cb) -- returns a theme key whose gradient is ca (top) -> cb (bottom); falls back to base
        local A, B = parseColor(ca), parseColor(cb)
        if not (A and B) then return base end
        local key = base .. "~" .. hexOf(A) .. "~" .. hexOf(B)
        if not THEMES[key] then
            local t = {}
            for k, v in pairs(THEMES[base] or THEMES.classic) do t[k] = v end
            t.grad = ColorSequence.new(A, B)
            t.tag = t.grad
            t.bg = A:Lerp(B, 0.5):Lerp(Color3.new(0, 0, 0), 0.86)
            t.rot, t.ovl, t.ovl2 = 90, 0.4, 0.6 -- vertical, and a clearly visible tint on the card
            THEMES[key] = t
        end
        return key
    end

    -- custom profile pictures from any image link (PNG or JPG). Roblox can't load web images directly,
    -- so each hub user's executor downloads it once, saves it as a file and loads that file as the picture.
    local picCache, picWaiters, picWarned = {}, {}, false
    local function picFor(uid)
        local g = uid and Saved.tags[tostring(uid)]
        return (g and not g.off and type(g.p) == "string" and g.p:match("^https?://")) and g.p or nil
    end
    local function urlPic(url, img, onFail)
        if not url or not img then return end
        local function put(id) if img.Parent then
            img.Image = id img.ScaleType = Enum.ScaleType.Crop img.ImageTransparency = 0 img.ImageRectOffset = Vector2.zero img.ImageRectSize = Vector2.zero
            pcall(function() img.ResampleMode = Enum.ResamplerMode.Default end)
        end end
        local c = picCache[url]
        if c then put(c) return end
        if c == false then if onFail then onFail() end return end
        local loadAsset = getcustomasset or getsynasset
        if not (loadAsset and writefile) then
            picCache[url] = false
            if not picWarned then picWarned = true notify("Custom pictures", "Your executor can't load pictures from links, so you'll see Roblox headshots.") end
            if onFail then onFail() end
            return
        end
        if picWaiters[url] then table.insert(picWaiters[url], { put, onFail }) return end
        picWaiters[url] = { { put, onFail } }
        task.spawn(function()
            local data
            pcall(function() data = game:HttpGet(url) end)
            local ext = type(data) == "string" and ((data:sub(1, 8) == "\137PNG\r\n\26\n" and "png") or (data:sub(1, 3) == "\255\216\255" and "jpg")) or nil
            local id
            if ext then
                local h = 0
                for i = 1, #url do h = (h * 31 + url:byte(i)) % 2147483647 end
                local file = "HeadlessHub_pic_" .. h .. "." .. ext
                pcall(function() writefile(file, data) id = loadAsset(file) end)
            end
            picCache[url] = id or false
            for _, w in ipairs(picWaiters[url]) do if id then w[1](id) elseif w[2] then w[2]() end end
            picWaiters[url] = nil
        end)
    end
    State.urlPic, State.picFor = urlPic, picFor

    -- what tag should this person have? -> theme, top line, bottom line
    local function tagBase(uid, display)
        local g = Saved.tags[tostring(uid)]
        if g and not g.off then
            local th = THEMES[g.th or ""] and g.th or (uid == OWNER_ID and "owner" or "classic")
            if g.ca and g.cb then th = deriveTheme(th, g.ca, g.cb) end
            local n = (g.n and g.n ~= "") and g.n or display
            local r = (g.r and g.r ~= "") and g.r or (uid == OWNER_ID and "Owner" or "User")
            return th, n, r
        end
        if uid == OWNER_ID then return "owner", display, "Owner" end
        if State.ADMINS[uid] then return "owner", display, State.ADMINS[uid] end
        return "user", display, "Hub User"
    end
    -- the owner's badge emoji goes right after their name (State.OWNER_BADGE at the top of the script)
    local function tagFor(uid, display)
        local th, n, r = tagBase(uid, display)
        local badge = State.OWNER_BADGE
        if uid == OWNER_ID and type(badge) == "string" and badge ~= "" then n = n .. " " .. badge end
        return th, n, r
    end

    -- the tag card (world tags + studio preview)
    local function makeCard(parent, theme, name, role, userId, picUrl)
        local S = THEMES[theme] or THEMES.classic
        local c = { alive = true, parts = {}, fx = S.fx, slow = S.slow, world = parent:IsA("BillboardGui") }
        local full = new("CanvasGroup", { AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, 0), Size = UDim2.fromOffset(270, 78),
            BackgroundColor3 = S.bg, Parent = parent }, { corner(16) })
        new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = WHITE, BorderSizePixel = 0, Parent = full },
            { corner(16), new("UIGradient", { Color = S.grad, Rotation = S.rot or 20, Transparency = NumberSequence.new(S.ovl or 0.8, S.ovl2 or 0.95) }) })
        local fb = new("Frame", { Name = "Border", BackgroundTransparency = 1, Position = UDim2.fromOffset(1, 1), Size = UDim2.new(1, -2, 1, -2), ZIndex = 9, Parent = full }, { corner(15) })
        local fbs = new("UIStroke", { Color = WHITE, Thickness = 1.5, Parent = fb })
        c.fbg = new("UIGradient", { Color = S.grad, Rotation = S.rot or 0, Parent = fbs })
        c.fsc = new("UIScale", { Parent = full })
        local av = new("ImageLabel", { Position = UDim2.fromOffset(10, 10), Size = UDim2.fromOffset(58, 58), BackgroundColor3 = C3(40, 40, 48), ScaleType = Enum.ScaleType.Crop, ZIndex = 3, Parent = full },
            { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        local avs = new("UIStroke", { Color = WHITE, Thickness = 2.2, Parent = av })
        new("UIGradient", { Color = S.grad, Rotation = S.rot or 0, Parent = avs })
        if userId then headshot(av, userId) end
        local pu = picUrl
        if pu == nil then pu = picFor(userId) end
        if pu ~= "" then urlPic(pu, av) end
        c.nameL = label(full, name, 16, WHITE, Enum.Font.GothamBold, { Position = UDim2.fromOffset(78, 15), Size = UDim2.new(1, -112, 0, 20), TextTruncate = Enum.TextTruncate.AtEnd, ZIndex = 3 })
        local roleL = label(full, "", 13, WHITE, Enum.Font.GothamBlack, { Position = UDim2.fromOffset(78, 39), Size = UDim2.new(1, -86, 0, 18), ZIndex = 3 })
        c.tagG = new("UIGradient", { Color = S.tag or S.grad, Parent = roleL })
        if S.emoji then
            label(full, S.emoji, 13, WHITE, Enum.Font.GothamBold, { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -10, 0, 9), Size = UDim2.fromOffset(22, 20),
                TextXAlignment = Enum.TextXAlignment.Center, ZIndex = 4 })
        end
        -- particles: snow falls, leaves tumble, bubbles rise
        if S.fx then
            for i = 1, 12 do
                local p = { x = math.random(), y = math.random(), s = (S.slow and 0.12 or 0.22) + math.random() * 0.3, w = math.random() * 6, rs = (math.random() - 0.5) * 240 }
                if S.fx == "leaves" then
                    p.f = new("Frame", { Size = UDim2.fromOffset(5, 3), Rotation = math.random(0, 180), BackgroundColor3 = S.leaf[(i - 1) % #S.leaf + 1], BorderSizePixel = 0, ZIndex = 2, Parent = full }, { corner(2) })
                elseif S.fx == "bubbles" then
                    local sz = 3 + math.random() * 4
                    p.f = new("Frame", { Size = UDim2.fromOffset(sz, sz), BackgroundColor3 = WHITE, BackgroundTransparency = 0.85, BorderSizePixel = 0, ZIndex = 2, Parent = full },
                        { new("UICorner", { CornerRadius = UDim.new(1, 0) }), new("UIStroke", { Color = WHITE, Thickness = 1, Transparency = 0.3 }) })
                    p.up = true
                else
                    local sz = 1.5 + math.random() * 2
                    p.f = new("Frame", { Size = UDim2.fromOffset(sz, sz), BackgroundColor3 = WHITE, BorderSizePixel = 0, ZIndex = 2, Parent = full }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
                end
                c.parts[i] = p
            end
        end
        -- role types itself out, waits, deletes, repeats
        task.spawn(function()
            local word = role
            if theme == "user" or S.rot then roleL.Text = word return end -- (custom-colour tags show the role text steadily)
            while c.alive do
                for i = 1, #word do if not c.alive then return end roleL.Text = word:sub(1, i) .. "|" task.wait(0.11) end
                for k = 1, 6 do if not c.alive then return end roleL.Text = word .. ((k % 2 == 0) and "|" or " ") task.wait(0.3) end
                for i = #word - 1, 0, -1 do if not c.alive then return end roleL.Text = word:sub(1, i) .. "|" task.wait(0.06) end
                task.wait(0.35)
            end
        end)
        c.full = full
        c.fsc.Scale = 0.4
        full.GroupTransparency = 1
        tw(c.fsc, 0.5, { Scale = 1 }, Enum.EasingStyle.Back)
        tw(full, 0.3, { GroupTransparency = 0 })
        Cards[c] = true
        function c.destroy() c.alive = false Cards[c] = nil pcall(function() full:Destroy() end) end
        return c
    end

    local function removeTag(plr)
        local t = Tags[plr]
        if not t then return end
        Tags[plr] = nil
        t.card.destroy()
        pcall(function() t.bb:Destroy() end)
        if t.hum and t.hum.Parent and t.oldDisp and not Hidden[plr] then pcall(function() t.hum.DisplayDistanceType = t.oldDisp end) end
    end
    local function build(plr, head, hum, theme, name, role)
        local S = THEMES[theme]
        local t = { head = head, hum = hum, far = false, sig = theme .. "|" .. name .. "|" .. role .. "|" .. (picFor(plr.UserId) or "") .. (theme == "user" and ("|" .. tostring(Saved.accent) .. tostring(seasonOn())) or "") }
        local bb = new("BillboardGui", { Name = "HH_Tag", Adornee = head, Size = UDim2.fromOffset(290, 104), StudsOffsetWorldSpace = Vector3.new(0, 3.2, 0),
            AlwaysOnTop = true, MaxDistance = math.huge, Active = true, ResetOnSpawn = false, ClipsDescendants = false, Parent = WorldFolder })
        t.bb = bb
        t.card = makeCard(bb, theme, name, role, plr.UserId)
        local bub = new("CanvasGroup", { AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, 0), Size = UDim2.fromOffset(100, 100), BackgroundTransparency = 1,
            GroupTransparency = 1, Visible = false, Parent = bb })
        local bsc = new("UIScale", { Parent = bub })
        local ring = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(98, 98), BackgroundColor3 = WHITE, Parent = bub },
            { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        t.ringG = new("UIGradient", { Color = S.grad, Parent = ring })
        local pic = new("ImageButton", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(88, 88), BackgroundColor3 = C3(30, 30, 36), ScaleType = Enum.ScaleType.Crop,
            AutoButtonColor = false, Parent = bub }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        headshot(pic, plr.UserId)
        urlPic(picFor(plr.UserId), pic)
        local cap = label(bb, name, 14, WHITE, Enum.Font.GothamBold, { AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 1, 4),
            Size = UDim2.fromOffset(220, 20), TextXAlignment = Enum.TextXAlignment.Center, TextStrokeTransparency = 0.4, TextTransparency = 1, Visible = false })
        t.bub, t.bsc, t.cap = bub, bsc, cap
        if plr ~= LP then
            pic.MouseEnter:Connect(function() play("hover") tw(bsc, 0.25, { Scale = 1.15 }, Enum.EasingStyle.Back) end)
            pic.MouseLeave:Connect(function() tw(bsc, 0.25, { Scale = 1 }) end)
            pic.MouseButton1Click:Connect(function()
                if not t.far then return end
                play("click")
                tw(bsc, 0.07, { Scale = 0.85 })
                task.delay(0.07, function() tw(bsc, 0.4, { Scale = 1 }, Enum.EasingStyle.Elastic) end)
                tpTo(plr)
            end)
        end
        if hum then
            t.oldDisp = hum.DisplayDistanceType
            pcall(function() hum.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None end)
        end
        Tags[plr] = t
    end
    local function setFar(t, far)
        if t.far == far then return end
        t.far = far
        local full, fsc = t.card.full, t.card.fsc
        if far then
            tw(full, 0.25, { GroupTransparency = 1 })
            tw(fsc, 0.25, { Scale = 0.6 })
            t.bub.Visible, t.cap.Visible = true, true
            t.bsc.Scale = 0.3
            tw(t.bub, 0.3, { GroupTransparency = 0 })
            tw(t.bsc, 0.5, { Scale = 1 }, Enum.EasingStyle.Back)
            tw(t.cap, 0.3, { TextTransparency = 0 })
            task.delay(0.26, function() if t.far then full.Visible = false end end)
        else
            full.Visible = true
            tw(full, 0.3, { GroupTransparency = 0 })
            tw(fsc, 0.45, { Scale = 1 }, Enum.EasingStyle.Back)
            tw(t.bub, 0.2, { GroupTransparency = 1 })
            tw(t.bsc, 0.2, { Scale = 0.5 })
            tw(t.cap, 0.2, { TextTransparency = 1 })
            task.delay(0.21, function() if not t.far then t.bub.Visible = false t.cap.Visible = false end end)
        end
    end

    local acc = 0
    bind(RunService.Heartbeat, function(dt)
        acc = acc + dt
        if acc < 0.25 then return end
        acc = 0
        local camPos = workspace.CurrentCamera.CFrame.Position
        for _, plr in ipairs(Players:GetPlayers()) do
            local ch = plr.Character
            local head = ch and ch:FindFirstChild("Head")
            local hum = ch and ch:FindFirstChildOfClass("Humanoid")
            local theme, name, role = tagFor(plr.UserId, plr.DisplayName)
            local oe = plr == LP and { afk = State.afk } or Online[plr.UserId]
            if oe and oe.afk and (plr == LP or oe.j == game.JobId) then role = "💤 AFK" end
            local fl = State.flagFor and State.flagFor(plr)
            if fl and fl ~= "" then name = fl .. " " .. name end
            -- a hub nametag ONLY for people who are running the hub right now (live presence in this server).
            -- Saved/backup custom tags and owner/admin status no longer make a tag appear by themselves.
            local want = State.TagsOn and head and not Hidden[plr] and HubUsers[plr.UserId]
            local t = Tags[plr]
            if want then
                if not t or t.head ~= head or not t.bb.Parent or t.sig ~= theme .. "|" .. name .. "|" .. role .. "|" .. (picFor(plr.UserId) or "") .. (theme == "user" and ("|" .. tostring(Saved.accent) .. tostring(seasonOn())) or "") then
                    removeTag(plr)
                    build(plr, head, hum, theme, name, role)
                    t = Tags[plr]
                end
                if t and plr ~= LP then setFar(t, (head.Position - camPos).Magnitude > FAR) end
            elseif t then
                removeTag(plr)
            end
        end
        for plr in pairs(Tags) do if not plr.Parent then removeTag(plr) end end
    end)
    bind(RunService.RenderStepped, function(dt)
        local now = tick()
        local panelOpen = Panel.Visible
        for c in pairs(Cards) do
            -- world nametags ALWAYS animate (they used to freeze whenever the hub panel was hidden: opening/closing tabs, windows, Shaders...);
            -- only the Nametag Studio preview card waits for the panel to be open
            if not c.world and not panelOpen then continue end
            c.tagG.Offset = Vector2.new(math.sin(now * 1.6) * 0.6, 0)
            c.fbg.Rotation = (now * 70) % 360
            if c.full.Visible then
                for _, p in ipairs(c.parts) do
                    if p.up then
                        p.y = p.y - p.s * dt
                        if p.y < 0 then p.y = 1 p.x = math.random() end
                    else
                        p.y = p.y + p.s * dt
                        if p.y > 1 then p.y = 0 p.x = math.random() end
                    end
                    local sway = c.fx == "leaves" and 0.05 or 0.02
                    p.f.Position = UDim2.new(p.x + math.sin(now * 1.5 + p.w) * sway, 0, p.y, 0)
                    if c.fx == "leaves" then
                        p.f.Rotation = p.f.Rotation + p.rs * dt
                        p.f.BackgroundTransparency = 0.05 + p.y * 0.5
                    elseif c.fx == "snow" then
                        p.f.BackgroundTransparency = 0.15 + p.y * 0.6
                    end
                end
            end
        end
        for _, t in pairs(Tags) do t.ringG.Rotation = (now * 120) % 360 end
    end)
    bind(Players.PlayerRemoving, removeTag)

    ---------------------------------------------------------------- network (ntfy.sh, no account)
    local REQ = (syn and syn.request) or (http and http.request) or http_request or request or (fluxus and fluxus.request)
    local Sync = { ok = false, msg = "Connecting...", count = 1, online = 1, code = "-" }
    State.Sync = Sync
    local function bust(url) return url .. (url:find("?", 1, true) and "&" or "?") .. "_=" .. math.random(1, 999999999) end
    local function get(url)
        url = bust(url)
        if REQ then
            local ok, res = pcall(REQ, { Url = url, Method = "GET", Headers = { ["Cache-Control"] = "no-cache" } })
            if ok and type(res) == "table" then
                local code = tonumber(res.StatusCode) or (res.Success == false and 0 or 200)
                if code < 300 and type(res.Body) == "string" then return true, res.Body, code end
                if code >= 300 then return false, nil, code end
            end
        end
        local ok, body = pcall(function() return game:HttpGet(url, true) end)
        return ok, ok and body or nil, ok and 200 or "error"
    end
    local function publish(topicUrl, msg)
        if REQ then
            local ok, res = pcall(REQ, { Url = topicUrl, Method = "POST", Body = msg, Headers = { ["Content-Type"] = "text/plain", ["Cache-Control"] = "no-cache" } })
            if ok and type(res) == "table" then
                local code = tonumber(res.StatusCode) or 200
                if code < 300 then return true, code end
                if code == 429 then return false, code end
            end
        end
        local ok, _, code = get(topicUrl .. "/publish?message=" .. HttpService:UrlEncode(msg))
        return ok, code
    end
    local function messages(body)
        local out = {}
        for line in tostring(body):gmatch("[^\r\n]+") do
            local ok, m = pcall(function() return HttpService:JSONDecode(line) end)
            if ok and type(m) == "table" and m.event == "message" and type(m.message) == "string" then
                local ok2, d = pcall(function() return HttpService:JSONDecode(m.message) end)
                if ok2 and type(d) == "table" then d.time = m.time or 0 out[#out + 1] = d end
            end
        end
        return out
    end

    -- custom tag grants
    local function applyGrant(uid, e)
        uid = tonumber(uid)
        if not uid or type(e) ~= "table" then return false end
        local key = tostring(uid)
        local cur = Saved.tags[key]
        if cur and (cur.t or 0) >= (tonumber(e.t) or 0) then return false end
        local pic = type(e.p) == "string" and e.p:match("^https?://%S+$") and e.p:sub(1, 500) or nil
        Saved.tags[key] = { n = tostring(e.n or ""):sub(1, 24), r = tostring(e.r or ""):sub(1, 20), th = tostring(e.th or "classic"), t = tonumber(e.t) or 0, off = e.off and true or nil, p = pic, ca = normColor(e.ca), cb = normColor(e.cb) }
        if uid == LP.UserId and not IS_OWNER then
            if e.off then notify("Custom nametag removed", "Your tag is back to normal.")
            else notify((THEMES[e.th or ""] and THEMES[e.th].emoji or "✨") .. " You got a custom nametag!", "\"" .. tostring(e.n) .. "\" · " .. tostring(e.r ~= "" and e.r or "User"), 6) end
        end
        return true
    end
    Saved.bans = type(Saved.bans) == "table" and Saved.bans or {}
    local function banned(to) -- applies a ban to you right away
        if tonumber(to) ~= LP.UserId or State.ADMINS[LP.UserId] then return end
        local b = Saved.bans[tostring(to)]
        Saved.myBan = { untilT = b.untilT, why = b.why, t = b.t }
        save()
        State.showBan(Saved.myBan)
        task.delay(0.5, function() if ENV.HeadlessHubCleanup then pcall(ENV.HeadlessHubCleanup) end end)
    end
    local function applyBan(r)
        local to = tonumber(r.to)
        if not to or State.ADMINS[to] then return false end
        local key = tostring(to)
        local cur = Saved.bans[key]
        if cur and (cur.t or 0) >= (tonumber(r.t) or 0) then return false end
        if r.k == "unban" then
            Saved.bans[key] = { off = true, t = tonumber(r.t) or 0 }
            if to == LP.UserId then Saved.myBan = nil end
        else
            local untilT = tonumber(r.untilT) or 0
            if untilT ~= 0 and untilT < os.time() then return false end
            Saved.bans[key] = { to = to, untilT = untilT, why = tostring(r.why or ""):sub(1, 140), by = tonumber(r.by), t = tonumber(r.t) or 0, nm = tostring(r.nm or ""):sub(1, 40) }
            banned(to)
        end
        save()
        if State.refreshBans then pcall(State.refreshBans) end
        return true
    end
    local function handleGrant(d)
        local changed = false
        if d.k == "g" then changed = applyGrant(d.u, d)
        elseif d.k == "r" then changed = applyGrant(d.u, { t = d.t, off = true })
        elseif d.k == "ban" or d.k == "unban" then applyBan(d)
        elseif d.k == "all" and type(d.g) == "table" then
            for uid, e in pairs(d.g) do if applyGrant(uid, e) then changed = true end end
        end
        if d.k == "all" and type(d.bans) == "table" then for _, r in pairs(d.bans) do pcall(applyBan, r) end end
        return changed
    end
    local function rebuildHubSet()
        local set, here, all = { [LP.UserId] = true }, 1, 1
        for uid, p in pairs(Online) do
            if uid ~= LP.UserId then
                all = all + 1
                if p.j == game.JobId then set[uid] = true here = here + 1 end
            end
        end
        HubUsers = set
        Registry.hub = set
        Sync.count, Sync.online = here, all
    end
    local Seen, LOADED_AT = {}, os.time()
    local firstPoll = true
    -- top-right card: "<Display> (@username) executed Headless Hub"
    local joinStack = {}
    local function restack()
        for i, c in ipairs(joinStack) do tw(c, 0.3, { Position = UDim2.new(1, -16, 0, 16 + (i - 1) * 76) }) end
    end
    local function joinToast(uid, display, username)
        play("on")
        local card = new("Frame", { AnchorPoint = Vector2.new(1, 0), Size = UDim2.fromOffset(270, 66), Position = UDim2.new(1, 300, 0, 16 + #joinStack * 76),
            BackgroundColor3 = Theme.Panel or Theme.Card, ZIndex = 50, Parent = Gui }, { corner(14), stroke(Theme.Accent, 1.5, 0.2) })
        new("ImageLabel", { Size = UDim2.fromOffset(46, 46), Position = UDim2.fromOffset(10, 10), BackgroundColor3 = Theme.Card2 or Theme.Card, ZIndex = 51,
            Image = "rbxthumb://type=AvatarHeadShot&id=" .. tostring(uid) .. "&w=150&h=150", Parent = card }, { corner(23) })
        label(card, tostring(display), 14, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(66, 9), Size = UDim2.new(1, -76, 0, 18), ZIndex = 51, TextTruncate = Enum.TextTruncate.AtEnd })
        label(card, "@" .. tostring(username), 12, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(66, 27), Size = UDim2.new(1, -76, 0, 15), ZIndex = 51, TextTruncate = Enum.TextTruncate.AtEnd })
        label(card, "executed Headless Hub", 12, Theme.Accent, Enum.Font.GothamBold, { Position = UDim2.fromOffset(66, 43), Size = UDim2.new(1, -76, 0, 15), ZIndex = 51 })
        table.insert(joinStack, card)
        restack()
        task.delay(6, function()
            tw(card, 0.35, { Position = card.Position + UDim2.fromOffset(320, 0) })
            task.wait(0.4)
            for i, c in ipairs(joinStack) do if c == card then table.remove(joinStack, i) break end end
            card:Destroy()
            restack()
        end)
    end
    State.joinToast = joinToast
    local activity
    local function pollLive()
        local ok, body, code = get(LIVE .. "/json?poll=1&since=" .. WINDOW)
        Sync.code = tostring(code)
        if not ok then
            Sync.ok = false
            Sync.msg = (tostring(code) == "429") and "ntfy says slow down (rate limit) · retrying" or ("Offline · can't reach ntfy.sh (" .. tostring(code) .. ")")
            return
        end
        local fresh, byes, changed = {}, {}, false
        for _, d in ipairs(messages(body)) do
            local u = tonumber(d.u)
            if d.k == "p" and u then
                if not fresh[u] or fresh[u].time < d.time then fresh[u] = d end
            elseif d.k == "bye" and u then byes[u] = math.max(byes[u] or 0, d.time)
            elseif d.k == "fx" or d.k == "ping" then
                local key = d.k .. tostring(d.u) .. "|" .. tostring(d.time) .. "|" .. tostring(d.fx or d.to)
                if not Seen[key] and (d.time or 0) >= LOADED_AT - 5 and u ~= LP.UserId then
                    Seen[key] = true
                    if d.k == "fx" and d.j == game.JobId then
                        local plr = Players:GetPlayerByUserId(u)
                        local F = State.Fun
                        if plr and F and F[d.fx] and not Hidden[plr] and (d.fx == "fireworks" or d.fx == "confetti" or d.fx == "combo") then task.spawn(F[d.fx], plr) end
                    elseif d.k == "ping" and tonumber(d.to) == LP.UserId then
                        play("on") task.delay(0.15, function() play("on") end)
                        local plr = Players:GetPlayerByUserId(u)
                        notify("📣 " .. tostring(d.d or "A hub user") .. " pinged you!", plr and "They're in your server" or "From another server", 6)
                        if plr and plr.Character then
                            local hl = new("Highlight", { FillTransparency = 0.6, OutlineColor = Color3.new(1, 1, 1), FillColor = Theme.Accent, Adornee = plr.Character, Parent = WorldFolder })
                            game:GetService("Debris"):AddItem(hl, 5)
                        end
                    end
                end
            else changed = handleGrant(d) or changed end
        end
        for u, b in pairs(byes) do if fresh[u] and fresh[u].time <= b then fresh[u] = nil end end
        -- live heartbeat check: presence is re-announced every ANNOUNCE_EVERY seconds, so anyone whose last
        -- announcement is older than PRESENCE_TTL is treated as NOT running the hub (no tag, not in the lists)
        do
            local cutoff = os.time() - PRESENCE_TTL
            for u, e in pairs(fresh) do if (tonumber(e.time) or 0) < cutoff then fresh[u] = nil end end
        end
        -- someone with the hub just loaded into this server: top-right card + their entrance.
        -- Their nametag shows right away because they join the hub-user list below (no rejoin needed).
        for u2, e in pairs(fresh) do
            local justLoaded = e.hi and os.time() - (e.time or 0) < 60
            if u2 ~= LP.UserId and e.j == game.JobId and not Online[u2] and not Seen["j" .. u2] and (justLoaded or not firstPoll) then
                Seen["j" .. u2] = true
                local plr = Players:GetPlayerByUserId(u2)
                pcall(joinToast, u2, e.d or (plr and plr.DisplayName) or "?", e.nm or (plr and plr.Name) or "?")
                if justLoaded and plr and State.Fun and e.en ~= "off" then task.spawn(State.Fun.entrance, plr, e.en) end
            end
        end
        for k in pairs(Seen) do
            local ju = type(k) == "string" and tonumber(k:match("^j(%d+)$"))
            if ju and not (fresh[ju] and fresh[ju].j == game.JobId) then Seen[k] = nil end -- left: show them again next time
        end
        firstPoll = false
        Online = fresh
        Online[LP.UserId] = { u = LP.UserId, d = LP.DisplayName, nm = LP.Name, pl = game.PlaceId, j = game.JobId, time = os.time(), s = (Saved.status ~= "" and Saved.status) or nil, afk = State.afk and (State.afkWhy ~= "" and State.afkWhy or true) or nil, act = activity(), tr = State.myTrail }
        if changed then save() end
        rebuildHubSet()
        Sync.ok = true
        Sync.msg = ("Connected · %d here · %d online"):format(Sync.count, Sync.online)
        if State.refreshHubPage then State.refreshHubPage() end
    end
    local function pollGrants(since)
        local ok, body = get(GRANTS .. "/json?poll=1&since=" .. since)
        if not ok then return end
        local changed = false
        for _, d in ipairs(messages(body)) do changed = handleGrant(d) or changed end
        if changed then save() end
    end
    local firstAnnounce = true
    activity = function()
        if State.afk then return nil end
        if State.Fly then return "Flying" end
        if State.Noclip then return "Ghosting through walls" end
        if (State.myChar or 0) ~= 0 then return "Wearing @" .. tostring(State.myCharName) end
        return nil
    end
    local function announce()
        local hi = firstAnnounce
        firstAnnounce = false
        local ok, code = publish(LIVE, HttpService:JSONEncode({ k = "p", u = LP.UserId, d = LP.DisplayName, nm = LP.Name, pl = game.PlaceId, j = game.JobId, a = State.myAura or "none", c = State.myChar or 0, f = State.myCountry and State.myCountry() or nil,
            tr = State.myTrail, s = (Saved.status ~= "" and Saved.status) or nil, afk = State.afk and (State.afkWhy ~= "" and State.afkWhy or true) or nil, act = activity(), hi = hi or nil, en = Saved.entrance }))
        Sync.pub = ok and "ok" or tostring(code)
        return ok
    end
    local function rebroadcast()
        local all, n = {}, 0
        for k, e in pairs(Saved.tags) do if n < 40 then all[k] = e n = n + 1 end end
        local bans, nb = {}, 0
        for k, b in pairs(Saved.bans) do
            if b.off then if nb < 40 then bans[k] = { k = "unban", to = tonumber(k), t = b.t } nb = nb + 1 end
            elseif b.untilT == 0 or b.untilT > os.time() then if nb < 40 then bans[k] = { k = "ban", to = b.to, untilT = b.untilT, why = b.why, by = b.by, t = b.t, nm = b.nm } nb = nb + 1 end
            else Saved.bans[k] = nil end
        end
        if n > 0 or nb > 0 then publish(GRANTS, HttpService:JSONEncode({ k = "all", g = all, bans = bans })) end
    end
    State.getOnline = function() return Online end
    State.tagDebug = function()
        local hub, drawn = 0, 0
        for _ in pairs(HubUsers) do hub = hub + 1 end
        for _ in pairs(Tags) do drawn = drawn + 1 end
        return { hub = hub, drawn = drawn }
    end
    -- permanent backup: a nametags.json file next to the script on GitHub. Everyone reads it when they load,
    -- so custom tags never get lost (even after updates, or if nobody has been online for days).
    local TAG_BACKUP = "https://raw.githubusercontent.com/johnnyhuanry-cmd/scripts/refs/heads/main/nametags.json"
    function State.loadTagBackup()
        local ok, body = pcall(function() return game:HttpGet(TAG_BACKUP .. "?_=" .. math.random(1, 1e9)) end)
        if not ok or type(body) ~= "string" or body:sub(1, 1) ~= "{" then return end
        local ok2, d = pcall(HttpService.JSONDecode, HttpService, body)
        if not ok2 or type(d) ~= "table" then return end
        local changed = false
        for uid, e in pairs(type(d.tags) == "table" and d.tags or d) do
            if type(e) == "table" and applyGrant(uid, e) then changed = true end
        end
        if changed then save() end
    end
    function State.exportTags()
        local out = {}
        for k, e in pairs(Saved.tags) do if not e.off then out[k] = { n = e.n, r = e.r, th = e.th, t = e.t, p = e.p, ca = e.ca, cb = e.cb } end end
        return HttpService:JSONEncode({ tags = out })
    end
    function State.sendBan(to, days, why, nm) -- days: number, or 0 for permanent; nil = unban
        local r
        if days == nil then r = { k = "unban", to = to, t = os.time(), by = LP.UserId }
        else r = { k = "ban", to = to, untilT = days == 0 and 0 or (os.time() + math.floor(days * 86400)), why = why, by = LP.UserId, t = os.time(), nm = nm } end
        applyBan(r)
        local msg = HttpService:JSONEncode(r)
        task.spawn(publish, LIVE, msg)   -- reaches them in ~10 seconds if they're online
        task.spawn(publish, GRANTS, msg) -- and when they load the hub later
    end
    State.getBans = function() return Saved.bans end
    local lastFx, lastPing, annTok = 0, {}, 0
    function State.sendFx(kind)
        if tick() - lastFx < 6 then return end
        lastFx = tick()
        task.spawn(publish, LIVE, HttpService:JSONEncode({ k = "fx", u = LP.UserId, fx = kind, j = game.JobId }))
    end
    local function announceSoon() -- groups quick changes into one message (ntfy has a daily limit)
        annTok = annTok + 1
        local my = annTok
        task.delay(3, function() if my == annTok then pcall(announce) end end)
    end
    function State.pingHub(uid, dname)
        uid = tonumber(uid)
        if not uid or uid == LP.UserId then return end
        if tick() - (lastPing[uid] or 0) < 10 then notify("Slow down", "You can ping " .. tostring(dname or "them") .. " again in a few seconds.") return end
        lastPing[uid] = tick()
        task.spawn(publish, LIVE, HttpService:JSONEncode({ k = "ping", u = LP.UserId, d = LP.DisplayName, to = uid }))
        notify("📣 Pinged " .. tostring(dname or uid), "They'll get it within about 10 seconds.")
    end
    function State.pingHubByName(q)
        q = tostring(q or ""):lower()
        if q == "" then openTab("Hub") return end
        for uid, e in pairs(Online) do
            if uid ~= LP.UserId and (tostring(e.d):lower():find(q, 1, true) or tostring(e.nm):lower():find(q, 1, true)) then State.pingHub(uid, e.d) return end
        end
        notify("No hub user found", "Nobody running the hub matches \"" .. q .. "\"")
    end
    Saved.status = type(Saved.status) == "string" and Saved.status or ""
    function State.setStatus(t)
        t = tostring(t or ""):gsub("[\r\n]", " "):sub(1, 40)
        Saved.status = t save()
        notify(t ~= "" and "Status set" or "Status cleared", t ~= "" and ("\"" .. t .. "\" · hub users see it") or nil)
        if State.refreshHubPage then State.refreshHubPage() end
        announceSoon()
    end
    function State.setAfk(on, why)
        State.afk, State.afkWhy = on and true or nil, on and tostring(why or ""):sub(1, 30) or nil
        if on then Active.add("afk", "AFK" .. ((why and why ~= "") and (" · " .. why) or ""), function() State.setAfk(false) end) else Active.remove("afk") end
        notify(on and "💤 You're AFK" or "Welcome back!", on and "Shows on your hub nametag" or nil)
        if State.refreshHubPage then State.refreshHubPage() end
        announceSoon()
    end
    State.announceNow = function() task.spawn(function() pcall(announce) end) end
    function State.syncNow()
        task.spawn(function() pcall(announce) task.wait(1) pcall(pollLive) pcall(pollGrants, "5m") end)
    end

    task.spawn(function()
        if not pcall(announce) or Sync.pub ~= "ok" then -- show up for everyone the moment you load
            task.delay(4, function()
                notify("⚠️ Nametag sync problem", "Couldn't reach the sync server (" .. tostring(Sync.pub) .. "). Other hub users won't see your nametag until it connects.", 8)
            end)
        end
        pcall(pollGrants, "12h")
        pcall(State.loadTagBackup)
        local lastAnnounce, lastShare = tick(), tick() + math.random(0, 600)
        while Gui.Parent do
            pcall(pollLive)
            if tick() - lastAnnounce > ANNOUNCE_EVERY then lastAnnounce = tick() pcall(announce) end
            if tick() - lastShare > (IS_OWNER and 600 or 1800) then lastShare = tick() pcall(rebroadcast) end
            task.wait(7)
        end
    end)
    onCleanup(function()
        task.spawn(publish, LIVE, HttpService:JSONEncode({ k = "bye", u = LP.UserId }))
        for plr in pairs(Tags) do removeTag(plr) end
        for c in pairs(Cards) do c.destroy() end
    end)

    ---------------------------------------------------------------- HUB USERS tab: everyone running the hub right now
    local hubPage = makePage("Hub")
    local hubInfo = label(new("Frame", { Size = UDim2.new(1, 0, 0, 36), BackgroundTransparency = 1, LayoutOrder = nextO(), Parent = hubPage }), "", 12, Theme.Sub, Enum.Font.GothamMedium,
        { Position = UDim2.fromOffset(4, 0), Size = UDim2.new(1, -8, 1, 0), TextWrapped = true, TextYAlignment = Enum.TextYAlignment.Center })
    do
        local me = new("Frame", { Size = UDim2.new(1, 0, 0, 52), BackgroundColor3 = Theme.Card, LayoutOrder = nextO(), Parent = hubPage }, { corner(12), stroke(Theme.Stroke, 1, 0.35) })
        local tb = new("TextBox", { BackgroundTransparency = 1, Position = UDim2.fromOffset(14, 0), Size = UDim2.new(1, -110, 1, 0), Font = Enum.Font.GothamMedium, TextSize = 13,
            Text = Saved.status or "", PlaceholderText = "Set a status hub users can see...", PlaceholderColor3 = Theme.Sub, TextColor3 = Theme.Text,
            TextXAlignment = Enum.TextXAlignment.Left, ClearTextOnFocus = false, Parent = me })
        tb.FocusLost:Connect(function() if tb.Text ~= (Saved.status or "") then State.setStatus(tb.Text) end end)
        do local lastLen = #tb.Text tb:GetPropertyChangedSignal("Text"):Connect(function() if tb:IsFocused() and #tb.Text ~= lastLen then play("type") end lastLen = #tb.Text if #tb.Text > 40 then tb.Text = tb.Text:sub(1, 40) end end) end
        local afkB
        afkB = pill(me, "AFK", -10, 76, Theme.Card2, function() State.setAfk(not State.afk) afkB.Text = State.afk and "I'm back" or "AFK" end)
        afkB.TextColor3 = Theme.Text
    end
    local secHere = section(hubPage, "IN THIS SERVER")
    local listHere = listFrame(hubPage, 6)
    local secAll = section(hubPage, "ONLINE IN OTHER SERVERS")
    local listAll = listFrame(hubPage, 6)
    local gameNames = {}
    local function gameName(pl)
        pl = tonumber(pl)
        if not pl then return "Unknown game" end
        if gameNames[pl] == nil then
            gameNames[pl] = false
            task.spawn(function()
                local ok, info = pcall(function() return Marketplace:GetProductInfo(pl) end)
                gameNames[pl] = ok and info and info.Name or ("Place " .. pl)
            end)
        end
        return gameNames[pl] or "Loading game..."
    end
    local function hubRow(parent, p, order, here)
        local uid = tonumber(p.u)
        local theme, name, role = tagFor(uid, p.d or "?")
        local r = new("Frame", { Size = UDim2.new(1, 0, 0, 56), BackgroundColor3 = Theme.Card, LayoutOrder = order, ClipsDescendants = true, Parent = parent },
            { corner(12), stroke(Theme.Stroke, 1, 0.35) })
        local av = new("ImageLabel", { Position = UDim2.fromOffset(9, 10), Size = UDim2.fromOffset(36, 36), BackgroundColor3 = Theme.Card2, Parent = r }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        local avs = new("UIStroke", { Color = WHITE, Thickness = 1.6, Parent = av })
        new("UIGradient", { Color = THEMES[theme].grad, Parent = avs })
        headshot(av, uid)
        local reserve = IS_OWNER and 176 or (uid ~= LP.UserId and 70 or 20)
        label(r, name .. "  " .. (THEMES[theme].emoji or ""), 14, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(54, 9), Size = UDim2.new(1, -60 - reserve, 0, 18), TextTruncate = Enum.TextTruncate.AtEnd })
        local sub = role .. " · @" .. tostring(p.nm or "?")
        if not here then sub = IS_OWNER and (role .. " · " .. gameName(p.pl)) or (role .. " · in another server") end
        if p.afk then sub = "💤 AFK" .. (type(p.afk) == "string" and (" · " .. p.afk) or "") .. " · " .. sub
        elseif p.s then sub = "“" .. tostring(p.s) .. "” · " .. sub
        elseif p.act then sub = tostring(p.act) .. " · " .. sub end
        label(r, sub, 11, Theme.Sub, Enum.Font.Gotham, { Position = UDim2.fromOffset(54, 29), Size = UDim2.new(1, -60 - reserve, 0, 14), TextTruncate = Enum.TextTruncate.AtEnd })
        if uid ~= LP.UserId then
            local pg = pill(r, "Ping", IS_OWNER and -118 or -10, 52, Theme.Card2, function() State.pingHub(uid, p.d) end)
            pg.TextColor3 = Theme.Text
        end
        if IS_OWNER then
            pill(r, "Tag", -10, 46, C3(235, 40, 60), function() if State.openStudio then State.openStudio(uid) end end)
            if not here and p.j and p.pl then
                local jb = pill(r, "Join", -62, 50, Theme.Card2, function()
                    notify("Joining " .. name, gameName(p.pl))
                    pcall(function() TeleportService:TeleportToPlaceInstance(tonumber(p.pl), tostring(p.j), LP) end)
                end)
                jb.TextColor3 = Theme.Text
            elseif here and uid ~= LP.UserId then
                local plr = Players:GetPlayerByUserId(uid)
                if plr then
                    local tb2 = pill(r, "TP", -62, 40, Theme.Card2, function() tpTo(plr) end)
                    tb2.TextColor3 = Theme.Text
                end
            end
        end
        return r
    end
    function State.refreshHubPage()
        if CurrentTab ~= "Hub" then return end
        for _, l in ipairs({ listHere, listAll }) do for _, ch in ipairs(l:GetChildren()) do if ch:IsA("GuiObject") then ch:Destroy() end end end
        local nh, na = 0, 0
        local sorted = {}
        for _, p in pairs(Online) do sorted[#sorted + 1] = p end
        table.sort(sorted, function(a, b) return tostring(a.d) < tostring(b.d) end)
        for _, p in ipairs(sorted) do
            if p.j == game.JobId then nh = nh + 1 hubRow(listHere, p, nh, true) else na = na + 1 hubRow(listAll, p, na, false) end
        end
        secHere.Text = "IN THIS SERVER · " .. nh
        secAll.Text = "ONLINE IN OTHER SERVERS · " .. na
        hubInfo.Text = (Sync.ok and "🟢 " or "🔴 ") .. Sync.msg .. "\nEveryone who runs the hub shows up here automatically."
    end
    PageHooks.Hub = function() rebuildHubSet() State.refreshHubPage() end

    ---------------------------------------------------------------- owner: give / remove
    if not IS_OWNER then return end
    local function giveTag(uid, name, role, theme, pic, ca, cb)
        local e = { k = "g", u = uid, n = name, r = role, th = theme, t = os.time(), p = pic, ca = ca, cb = cb }
        applyGrant(uid, e)
        save()
        local msg = HttpService:JSONEncode(e)
        task.spawn(publish, LIVE, msg)
        task.spawn(publish, GRANTS, msg)
    end
    local function removeGrant(uid)
        local e = { k = "r", u = uid, t = os.time() }
        applyGrant(uid, { t = e.t, off = true })
        save()
        local msg = HttpService:JSONEncode(e)
        task.spawn(publish, LIVE, msg)
        task.spawn(publish, GRANTS, msg)
    end

    ---------------------------------------------------------------- NAMETAG STUDIO (owner only)
    local Studio
    local UserService = game:GetService("UserService")
    function State.openStudio(prefill)
        if Studio and Studio.win.Parent then
            Studio.win.Visible = true
            tw(Studio.win, 0.3, { GroupTransparency = 0 })
            Studio.sc.Scale = 0.88
            tw(Studio.sc, 0.5, { Scale = 1 }, Enum.EasingStyle.Back)
            play("open")
            if prefill then Studio.idBox.Text = tostring(prefill) end
            return
        end
        Studio = {}
        local RED = C3(235, 40, 60)
        local vp = workspace.CurrentCamera.ViewportSize
        local win = new("CanvasGroup", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(math.min(400, vp.X - 30), math.min(660, vp.Y - 30)),
            BackgroundColor3 = Theme.Bg, GroupTransparency = 1, ZIndex = 8, Parent = Gui }, { corner(22) })
        innerBorder(win, 22, 0.1)
        local sc = new("UIScale", { Scale = 0.85, Parent = win })
        Studio.win, Studio.sc = win, sc
        glowBorder(win, 22, 7)
        new("Frame", { Size = UDim2.new(1, 0, 0, 200), BackgroundColor3 = RED, BorderSizePixel = 0, Parent = win }, { new("UIGradient", { Rotation = 90, Transparency = NumberSequence.new(0.8, 1) }) })
        addMotes(win, 200, 18)

        local head = new("Frame", { Size = UDim2.new(1, 0, 0, 72), BackgroundTransparency = 1, Active = true, Parent = win })
        local ib = new("Frame", { Position = UDim2.fromOffset(16, 16), Size = UDim2.fromOffset(40, 40), BackgroundColor3 = RED, Parent = head },
            { corner(12), new("UIGradient", { Rotation = 45, Color = ColorSequence.new(WHITE, C3(150, 150, 160)) }) })
        local ic = makeIcon("user", ib, 21, WHITE)
        ic.Position = UDim2.fromScale(0.5, 0.5)
        label(head, "Nametag Studio", 19, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(66, 16), Size = UDim2.fromOffset(200, 22) })
        label(head, "Name, role and theme for anyone", 12, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(66, 38), Size = UDim2.fromOffset(240, 16) })
        new("TextLabel", { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -56, 0, 24), Size = UDim2.fromOffset(LP.UserId == 9755612419 and 58 or 74, 22), BackgroundColor3 = RED,
            Text = LP.UserId == 9755612419 and "OWNER" or "CO-OWNER", TextColor3 = WHITE, TextSize = 10, Font = Enum.Font.GothamBlack, Parent = head }, { corner(8) })
        local close = new("TextButton", { Text = "", AutoButtonColor = false, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -14, 0, 20), Size = UDim2.fromOffset(32, 32),
            BackgroundColor3 = Theme.Card, Parent = head }, { corner(10) })
        local ci = makeIcon("close", close, 13, Theme.Sub)
        ci.Position = UDim2.fromScale(0.5, 0.5)
        close.MouseEnter:Connect(function() play("hover") tw(close, 0.15, { BackgroundColor3 = Theme.Bad }) paint(ci, WHITE) end)
        close.MouseLeave:Connect(function() tw(close, 0.2, { BackgroundColor3 = Theme.Card }) paint(ci, Theme.Sub) end)
        close.MouseButton1Click:Connect(function()
            play("close")
            tw(win, 0.25, { GroupTransparency = 1 })
            tw(sc, 0.25, { Scale = 0.9 })
            task.delay(0.26, function() if win.GroupTransparency > 0.9 then win.Visible = false end end)
        end)
        draggable(head, win)

        local body = new("ScrollingFrame", { Position = UDim2.fromOffset(0, 74), Size = UDim2.new(1, 0, 1, -74), BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 3,
            ScrollBarImageColor3 = Theme.Stroke, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y, Parent = win }, {
            new("UIListLayout", { Padding = UDim.new(0, 10), SortOrder = Enum.SortOrder.LayoutOrder }),
            new("UIPadding", { PaddingLeft = UDim.new(0, 16), PaddingRight = UDim.new(0, 16), PaddingTop = UDim.new(0, 2), PaddingBottom = UDim.new(0, 18) }),
        })

        -- preview stage
        local stage = new("Frame", { Size = UDim2.new(1, 0, 0, 150), BackgroundColor3 = C3(8, 8, 10), LayoutOrder = 1, ClipsDescendants = true, Parent = body }, { corner(16), stroke(Theme.Stroke, 1, 0.2) })
        local spot = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.62), Size = UDim2.fromOffset(300, 300), BackgroundColor3 = WHITE,
            BackgroundTransparency = 0.95, Parent = stage }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        addMotes(stage, 150, 14)
        label(stage, "LIVE PREVIEW", 10, Theme.Sub, Enum.Font.GothamBlack, { Position = UDim2.fromOffset(14, 12), Size = UDim2.fromOffset(120, 12) })
        local stageStatus = label(stage, "", 10, Theme.Sub, Enum.Font.GothamMedium, { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -14, 0, 12), Size = UDim2.fromOffset(220, 12), TextXAlignment = Enum.TextXAlignment.Right })
        local holder = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.58), Size = UDim2.fromOffset(270, 78), BackgroundTransparency = 1, Parent = stage })
        new("UIScale", { Scale = 1.05, Parent = holder })
        bind(RunService.RenderStepped, function()
            if not win.Visible then return end
            spot.BackgroundTransparency = 0.94 + math.sin(tick() * 1.5) * 0.015
            holder.Position = UDim2.new(0.5, 0, 0.58, math.sin(tick() * 1.4) * 3)
        end)

        local function field(order, title, placeholder)
            local f = new("Frame", { Size = UDim2.new(1, 0, 0, 58), BackgroundColor3 = Theme.Card, LayoutOrder = order, Parent = body }, { corner(12) })
            local st = stroke(Theme.Stroke, 1, 0.2)
            st.Parent = f
            label(f, title, 10, Theme.Sub, Enum.Font.GothamBlack, { Position = UDim2.fromOffset(14, 9), Size = UDim2.new(1, -28, 0, 12) })
            local tb = new("TextBox", { BackgroundTransparency = 1, Position = UDim2.fromOffset(14, 24), Size = UDim2.new(1, -28, 0, 26), Font = Enum.Font.GothamMedium, TextSize = 16,
                Text = "", PlaceholderText = placeholder, PlaceholderColor3 = C3(95, 95, 105), TextColor3 = Theme.Text, TextXAlignment = Enum.TextXAlignment.Left, ClearTextOnFocus = false, Parent = f })
            tb.Focused:Connect(function() play("click") tw(st, 0.2, { Color = RED, Thickness = 1.6, Transparency = 0 }) end)
            tb.FocusLost:Connect(function() tw(st, 0.25, { Color = Theme.Stroke, Thickness = 1, Transparency = 0.2 }) end)
            f.MouseEnter:Connect(function() play("hover") tw(f, 0.18, { BackgroundColor3 = Theme.Card2 }) end)
            f.MouseLeave:Connect(function() tw(f, 0.25, { BackgroundColor3 = Theme.Card }) end)
            return tb
        end
        local idBox = field(2, "USER ID", "e.g. 1234567890")
        Studio.idBox = idBox
        local who = new("Frame", { Size = UDim2.new(1, 0, 0, 54), BackgroundColor3 = Theme.Card, LayoutOrder = 3, Parent = body }, { corner(12), stroke(Theme.Stroke, 1, 0.35) })
        local whoAv = new("ImageLabel", { Position = UDim2.fromOffset(10, 10), Size = UDim2.fromOffset(34, 34), BackgroundColor3 = Theme.Card2, Parent = who }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        local whoName = label(who, "No player selected", 14, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(54, 10), Size = UDim2.new(1, -64, 0, 18), TextTruncate = Enum.TextTruncate.AtEnd })
        local whoSub = label(who, "Type a user ID above", 11, Theme.Sub, Enum.Font.Gotham, { Position = UDim2.fromOffset(54, 28), Size = UDim2.new(1, -64, 0, 14), TextTruncate = Enum.TextTruncate.AtEnd })
        local nameBox = field(4, "DISPLAY NAME (top line)", "Their display name")
        local roleBox = field(5, "ROLE (bottom line)", "User")
        local picBox = field(6, "PROFILE PICTURE LINK (optional)", "https://... a .png or .jpg image")
        picBox.TextSize = 13
        picBox.TextTruncate = Enum.TextTruncate.AtEnd
        local picNote = label(picBox.Parent, "", 10, Theme.Sub, Enum.Font.GothamMedium, { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -14, 0, 9), Size = UDim2.fromOffset(160, 12), TextXAlignment = Enum.TextXAlignment.Right })

        -- custom gradient colours (top -> bottom): hex like #FF3366, "255,51,102" or a name like hotpink; live swatch + live nametag preview
        section(body, "NAMETAG COLORS (top to bottom)").Parent.LayoutOrder = 9
        local function trim_(s2) return (tostring(s2):gsub("^%s+", ""):gsub("%s+$", "")) end
        local function colorField(order, title, placeholder, saveKey)
            local tbx = field(order, title, placeholder)
            local f = tbx.Parent
            tbx.Size = UDim2.new(1, -70, 0, 26)
            local sw = new("Frame", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -12, 0.5, 0), Size = UDim2.fromOffset(34, 34), BackgroundColor3 = Theme.Card2, Parent = f }, { corner(10), stroke(Theme.Stroke, 1, 0.2) })
            local function upd()
                local c = parseColor(tbx.Text)
                if c then sw.BackgroundColor3 = c tw(sw.UIStroke, 0.15, { Color = WHITE, Transparency = 0.2 })
                else sw.BackgroundColor3 = Theme.Card2 tw(sw.UIStroke, 0.15, { Color = (trim_ and trim_(tbx.Text) ~= "") and Theme.Bad or Theme.Stroke, Transparency = 0.2 }) end
            end
            tbx:GetPropertyChangedSignal("Text"):Connect(upd)
            tbx.Text = type(Saved[saveKey]) == "string" and Saved[saveKey] or ""
            upd()
            return tbx, upd
        end
        local topBox = colorField(10, "TOP COLOR", "#FF3366  ·  255,51,102  ·  hotpink", "studioTop")
        local botBox = colorField(11, "BOTTOM COLOR", "#3366FF  ·  51,102,255  ·  blue", "studioBot")
        local colorNote = label(body, "Fill both boxes to use a custom gradient. Leave empty to use the theme below.", 10, Theme.Sub, Enum.Font.GothamMedium, { LayoutOrder = 12, Size = UDim2.new(1, 0, 0, 14), TextWrapped = true })

        -- theme picker
        section(body, "THEME").Parent.LayoutOrder = 7
        local tgrid = new("Frame", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, LayoutOrder = 8, Parent = body },
            { new("UIGridLayout", { CellSize = UDim2.new(1 / 3, -6, 0, 62), CellPadding = UDim2.fromOffset(8, 8), SortOrder = Enum.SortOrder.LayoutOrder }) })
        local sel = { id = nil, display = nil, user = nil, theme = "christmas" }
        local chips = {}
        local refreshPreview
        local function markTheme()
            for k, ch in pairs(chips) do
                local on = k == sel.theme
                tw(ch.st, 0.2, { Transparency = on and 0 or 1 })
                tw(ch.dim, 0.2, { BackgroundTransparency = on and 1 or 0.45 })
            end
        end
        for i, k in ipairs(THEME_ORDER) do
            local T = THEMES[k]
            local b = new("TextButton", { Text = "", AutoButtonColor = false, BackgroundColor3 = WHITE, LayoutOrder = i, ClipsDescendants = true, Parent = tgrid },
                { corner(12), new("UIGradient", { Color = T.grad, Rotation = 30 }) })
            local st = new("UIStroke", { Color = WHITE, Thickness = 2, Transparency = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border, Parent = b })
            local dim = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(0, 0, 0), BackgroundTransparency = 0.45, BorderSizePixel = 0, Parent = b }, { corner(12) })
            label(b, T.emoji or "", 18, WHITE, Enum.Font.GothamBold, { Position = UDim2.fromOffset(0, 6), Size = UDim2.new(1, 0, 0, 24), TextXAlignment = Enum.TextXAlignment.Center, ZIndex = 2 })
            label(b, T.label, 11, WHITE, Enum.Font.GothamBlack, { Position = UDim2.fromOffset(0, 36), Size = UDim2.new(1, 0, 0, 16), TextXAlignment = Enum.TextXAlignment.Center, ZIndex = 2, TextStrokeTransparency = 0.6 })
            local bs = new("UIScale", { Parent = b })
            b.MouseEnter:Connect(function() play("hover") tw(bs, 0.2, { Scale = 1.05 }, Enum.EasingStyle.Back) end)
            b.MouseLeave:Connect(function() tw(bs, 0.2, { Scale = 1 }) end)
            b.MouseButton1Click:Connect(function()
                play("click")
                tw(bs, 0.07, { Scale = 0.9 })
                task.delay(0.07, function() tw(bs, 0.4, { Scale = 1 }, Enum.EasingStyle.Elastic) end)
                sel.theme = k
                markTheme()
                refreshPreview()
            end)
            chips[k] = { st = st, dim = dim }
        end

        local function bigButton(order, text, color, ghost)
            local b = new("TextButton", { Text = "", AutoButtonColor = false, Size = UDim2.new(1, 0, 0, ghost and 42 or 50), BackgroundColor3 = color, BackgroundTransparency = ghost and 0.88 or 0,
                LayoutOrder = order, ClipsDescendants = true, Parent = body }, { corner(14) })
            if ghost then stroke(color, 1.2, 0.3).Parent = b
            else new("UIGradient", { Rotation = 90, Color = ColorSequence.new(WHITE, C3(175, 175, 185)) }).Parent = b end
            local l = label(b, text, ghost and 13 or 15, ghost and color or WHITE, Enum.Font.GothamBlack, { Size = UDim2.fromScale(1, 1), TextXAlignment = Enum.TextXAlignment.Center, ZIndex = 3 })
            if not ghost then
                local shine = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(-0.3, 0, 0.5, 0), Size = UDim2.new(0, 50, 2, 0), Rotation = 20, BackgroundColor3 = WHITE,
                    BorderSizePixel = 0, ZIndex = 2, Parent = b }, { new("UIGradient", { Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(0.5, 0.6), NumberSequenceKeypoint.new(1, 1) }) }) })
                task.spawn(function()
                    while b.Parent do
                        shine.Position = UDim2.new(-0.3, 0, 0.5, 0)
                        tw(shine, 1.1, { Position = UDim2.new(1.3, 0, 0.5, 0) }, Enum.EasingStyle.Sine)
                        task.wait(3)
                    end
                end)
            end
            local bs = new("UIScale", { Parent = b })
            b.MouseEnter:Connect(function() play("hover") tw(bs, 0.2, { Scale = 1.02 }, Enum.EasingStyle.Back) end)
            b.MouseLeave:Connect(function() tw(bs, 0.2, { Scale = 1 }) end)
            return b, l, bs
        end
        local giveB, giveL, giveS = bigButton(13, "GIVE CUSTOM NAMETAG", RED, false)
        local remB = bigButton(14, "Remove their custom tag", Theme.Bad, true)
        local saveB = bigButton(15, "COPY BACKUP FOR GITHUB", C3(60, 150, 255), true)
        saveB.MouseButton1Click:Connect(function()
            play("click")
            local json = State.exportTags()
            copy(json)
            notify("Backup copied", "Paste it into nametags.json on your GitHub (next to headlesshub.lua) and commit.", 8)
        end)
        section(body, "GIVEN TAGS").Parent.LayoutOrder = 16
        local listF = new("Frame", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, LayoutOrder = 100, Parent = body },
            { new("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }) })

        local preview
        local function trim(s2) return (s2:gsub("^%s+", ""):gsub("%s+$", "")) end
        local function curName() local n = trim(nameBox.Text) if n == "" then n = sel.display or "Display Name" end return n:sub(1, 24) end
        local function curRole() local r = trim(roleBox.Text) if r == "" then r = "User" end return r:sub(1, 20) end
        local function curPic() local u = trim(picBox.Text) return u:match("^https?://%S+$") and u:sub(1, 500) or nil end
        local function curColors() -- both boxes must parse; returns "#RRGGBB", "#RRGGBB" or nil
            local a, b = normColor(topBox.Text), normColor(botBox.Text)
            if a and b then return a, b end
            return nil
        end
        local function curTheme() local a, b = curColors() return a and deriveTheme(sel.theme, a, b) or sel.theme end
        refreshPreview = function()
            if preview then preview.destroy() end
            local pu = curPic()
            local ca0, cb0 = curColors()
            local anyC = trim(topBox.Text) ~= "" or trim(botBox.Text) ~= ""
            colorNote.Text = ca0 and ("Using " .. ca0 .. " → " .. cb0 .. " (top → bottom)") or (anyC and "Both boxes need a valid color (hex like #FF3366, r,g,b or a name)." or "Fill both boxes to use a custom gradient. Leave empty to use the theme below.")
            colorNote.TextColor3 = (anyC and not ca0) and Theme.Bad or Theme.Sub
            Saved.studioTop, Saved.studioBot = trim(topBox.Text), trim(botBox.Text)
            preview = makeCard(holder, curTheme(), curName(), curRole(), sel.id, pu or "")
            if pu then
                picNote.Text, picNote.TextColor3 = "loading...", Theme.Sub
                urlPic(pu, Instance.new("ImageLabel"), function() if curPic() == pu then picNote.Text, picNote.TextColor3 = "not a PNG/JPG image", Theme.Bad end end)
                task.delay(0.1, function() if picCache[pu] and curPic() == pu then picNote.Text, picNote.TextColor3 = "picture ready", Theme.Good end end)
                task.spawn(function()
                    for _ = 1, 40 do
                        if picCache[pu] ~= nil then break end
                        task.wait(0.25)
                    end
                    if curPic() == pu and picCache[pu] then picNote.Text, picNote.TextColor3 = "picture ready", Theme.Good end
                end)
            else
                picNote.Text = trim(picBox.Text) ~= "" and "link must start with https://" or ""
                picNote.TextColor3 = Theme.Bad
            end
            local g = sel.id and Saved.tags[tostring(sel.id)]
            stageStatus.Text = (g and not g.off) and ("CURRENT: " .. g.n .. " · " .. (g.r ~= "" and g.r or "User")) or (sel.id and "NO CUSTOM TAG YET" or "")
        end
        local token = 0
        local function lookup()
            token = token + 1
            local my = token
            local id = tonumber(idBox.Text:match("%d+") or "")
            if not id then
                sel.id, sel.display, sel.user = nil, nil, nil
                whoAv.Image = ""
                whoName.Text, whoSub.Text = "No player selected", "Type a user ID above"
                refreshPreview()
                return
            end
            whoName.Text, whoSub.Text = "Looking up...", "ID " .. id
            task.delay(0.4, function()
                if my ~= token then return end
                local okU, uname = pcall(function() return Players:GetNameFromUserIdAsync(id) end)
                if my ~= token then return end
                if not okU then sel.id = nil whoName.Text, whoSub.Text = "User not found", "Double-check the ID" refreshPreview() return end
                local display = uname
                pcall(function()
                    local info = UserService:GetUserInfosByUserIdsAsync({ id })
                    if info and info[1] and info[1].DisplayName then display = info[1].DisplayName end
                end)
                if my ~= token then return end
                sel.id, sel.user, sel.display = id, uname, display
                headshot(whoAv, id)
                whoName.Text = display
                local online = Online[id]
                whoSub.Text = "@" .. uname .. " · " .. id .. (Players:GetPlayerByUserId(id) and " · in your server" or (online and " · using the hub now" or ""))
                nameBox.PlaceholderText = display .. " (their display name)"
                local g = Saved.tags[tostring(id)]
                if g and not g.off then
                    nameBox.Text, roleBox.Text, picBox.Text = g.n or "", g.r or "", g.p or ""
                    if g.ca and g.cb then topBox.Text, botBox.Text = g.ca, g.cb else topBox.Text, botBox.Text = "", "" end
                    if THEMES[g.th or ""] and g.th ~= "owner" then sel.theme = g.th markTheme() end
                end
                refreshPreview()
            end)
        end
        idBox:GetPropertyChangedSignal("Text"):Connect(lookup)
        local picTok = 0
        picBox:GetPropertyChangedSignal("Text"):Connect(function()
            picTok = picTok + 1
            local my = picTok
            task.delay(0.5, function() if my == picTok then refreshPreview() end end)
        end)
        nameBox:GetPropertyChangedSignal("Text"):Connect(function() if preview then preview.nameL.Text = curName() end end)
        do
            local colTok = 0
            local function onColor() colTok = colTok + 1 local my = colTok task.delay(0.3, function() if my == colTok then refreshPreview() save() end end) end
            topBox:GetPropertyChangedSignal("Text"):Connect(onColor)
            botBox:GetPropertyChangedSignal("Text"):Connect(onColor)
        end
        local roleTok = 0
        roleBox:GetPropertyChangedSignal("Text"):Connect(function()
            roleTok = roleTok + 1
            local my = roleTok
            task.delay(0.35, function() if my == roleTok then refreshPreview() end end)
        end)

        local function rebuildList()
            for _, ch in ipairs(listF:GetChildren()) do if ch:IsA("GuiObject") then ch:Destroy() end end
            local i = 0
            for key, e in pairs(Saved.tags) do
                if not e.off then
                    i = i + 1
                    local uid = tonumber(key)
                    local T = THEMES[e.th or ""] or THEMES.classic
                    if e.ca and e.cb then T = THEMES[deriveTheme(e.th or "classic", e.ca, e.cb)] or T end
                    local r = new("TextButton", { Text = "", AutoButtonColor = false, Size = UDim2.new(1, 0, 0, 52), BackgroundColor3 = Theme.Card, LayoutOrder = i, Parent = listF },
                        { corner(12), stroke(Theme.Stroke, 1, 0.35) })
                    local a = new("ImageLabel", { Position = UDim2.fromOffset(9, 9), Size = UDim2.fromOffset(34, 34), BackgroundColor3 = Theme.Card2, Parent = r }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
                    local as = new("UIStroke", { Color = WHITE, Thickness = 1.6, Parent = a })
                    new("UIGradient", { Color = T.grad, Rotation = T.rot or 0, Parent = as })
                    headshot(a, uid)
                    label(r, e.n .. "  " .. (T.emoji or ""), 14, Theme.Text, Enum.Font.GothamBold, { Position = UDim2.fromOffset(52, 8), Size = UDim2.new(1, -140, 0, 18), TextTruncate = Enum.TextTruncate.AtEnd })
                    label(r, (e.r ~= "" and e.r or "User") .. " · " .. T.label .. " · " .. key, 11, Theme.Sub, Enum.Font.Gotham, { Position = UDim2.fromOffset(52, 28), Size = UDim2.new(1, -140, 0, 14), TextTruncate = Enum.TextTruncate.AtEnd })
                    r.MouseEnter:Connect(function() play("hover") tw(r, 0.18, { BackgroundColor3 = Theme.Card2 }) end)
                    r.MouseLeave:Connect(function() tw(r, 0.25, { BackgroundColor3 = Theme.Card }) end)
                    r.MouseButton1Click:Connect(function() play("click") idBox.Text = key end)
                    local p = pill(r, "Remove", -10, 64, Theme.Card2, function()
                        removeGrant(uid)
                        notify("Tag removed", e.n)
                        rebuildList()
                        refreshPreview()
                    end)
                    p.TextColor3 = Theme.Bad
                end
            end
            if i == 0 then
                local f = new("Frame", { Size = UDim2.new(1, 0, 0, 44), BackgroundTransparency = 1, Parent = listF })
                label(f, "No custom tags given yet.", 12, Theme.Sub, Enum.Font.GothamMedium, { Size = UDim2.fromScale(1, 1), TextXAlignment = Enum.TextXAlignment.Center })
            end
        end
        local function confetti(btn)
            local T = THEMES[curTheme()]
            for i = 1, 22 do
                local f = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(6, 6), Rotation = math.random(0, 90),
                    BackgroundColor3 = T.grad.Keypoints[(i % #T.grad.Keypoints) + 1].Value, BorderSizePixel = 0, ZIndex = 5, Parent = btn }, { corner(2) })
                local ang = math.random() * math.pi * 2
                local dist = 60 + math.random() * 120
                tw(f, 0.7 + math.random() * 0.3, { Position = UDim2.new(0.5, math.cos(ang) * dist, 0.5, math.sin(ang) * dist * 0.4), BackgroundTransparency = 1,
                    Rotation = math.random(180, 540), Size = UDim2.fromOffset(3, 3) })
                task.delay(1.1, function() f:Destroy() end)
            end
        end
        giveB.MouseButton1Click:Connect(function()
            if not sel.id then play("off") notify("Pick a player", "Type a valid user ID first.") return end
            local name, role = curName(), curRole()
            play("on")
            tw(giveS, 0.07, { Scale = 0.95 })
            task.delay(0.07, function() tw(giveS, 0.5, { Scale = 1 }, Enum.EasingStyle.Elastic) end)
            confetti(giveB)
            local gca, gcb = curColors()
            giveTag(sel.id, name, role, sel.theme, curPic(), gca, gcb)
            giveL.Text = "GIVEN!"
            task.delay(1.4, function() giveL.Text = "GIVE CUSTOM NAMETAG" end)
            notify((THEMES[sel.theme].emoji or "") .. " Nametag given", "\"" .. name .. "\" · " .. role .. " → shows for everyone within ~10s", 5)
            rebuildList()
            refreshPreview()
        end)
        remB.MouseButton1Click:Connect(function()
            if not sel.id then notify("Pick a player", "Type a valid user ID first.") return end
            play("off")
            removeGrant(sel.id)
            notify("Tag removed", tostring(sel.display or sel.id))
            nameBox.Text, roleBox.Text, picBox.Text = "", "", ""
            topBox.Text, botBox.Text = "", ""
            rebuildList()
            refreshPreview()
        end)

        markTheme()
        refreshPreview()
        rebuildList()
        if prefill then idBox.Text = tostring(prefill) end
        tw(win, 0.35, { GroupTransparency = 0 })
        tw(sc, 0.55, { Scale = 1 }, Enum.EasingStyle.Back)
        play("open")
        onCleanup(function() pcall(function() win:Destroy() end) end)
    end
end)()

------------------------------------------------------------------ respawn handling
bind(LP.CharacterAdded, function(ch)
    ch:WaitForChild("HumanoidRootPart", 10)
    task.wait(0.3)
    noclipped = {}
    if State.Fly then startFly() end
    if State.ClickTP then giveClickTool() end
    if Spectating then spectate(nil) end
end)

------------------------------------------------------------------ show / hide (K)
local function setVisible(v)
    SB.Visible = v
    if v then
        tw(SideWrap, 0.55, { Position = UDim2.new(1, -SB.MARGIN, 0.5, 0) }, Enum.EasingStyle.Back)
    else
        closePanel()
        hideTip()
        if ShaderWin.Visible then closeShaders() end
        tw(SideWrap, 0.4, { Position = UDim2.new(1, 160, 0.5, 0) })
    end
end
SB.setVisible = setVisible
bind(UIS.InputBegan, function(i, gp)
    if gp or UIS:GetFocusedTextBox() then return end
    if SB.keyWaiting and SB.keyWaiting() then return end
    if i.KeyCode.Name == Saved.key then play("click") setVisible(not SB.Visible) end
end)

------------------------------------------------------------------ cleanup
local function cleanup()
    pcall(setFly, false)
    pcall(setNoclip, false)
    pcall(removeClickTool)
    pcall(setESP, false)
    pcall(setFullbright, false)
    pcall(Shader.disable)
    pcall(spectate, nil)
    for p in pairs(Hidden) do pcall(unhidePlayer, p, true) end
    if State.Grav then pcall(function() workspace.Gravity = DefaultGravity end) end
    for _, c in ipairs(Conns) do pcall(function() c:Disconnect() end) end
    for _, f in ipairs(Cleanups) do pcall(f) end
    for _, s in pairs(SFX) do pcall(function() s:Destroy() end) end
    pcall(function() WorldFolder:Destroy() end)
    pcall(function() Gui:Destroy() end)
    ENV.HeadlessHubCleanup = nil
end
ENV.HeadlessHubCleanup = cleanup

------------------------------------------------------------------ intro
-- christmas song: plays while the hub loads, then slowly fades out
if Saved.xmasSong ~= false and SZN.song then
    task.spawn(function()
        local song = new("Sound", { Name = "HH_XmasSong", Volume = 0, Looped = false, Parent = SoundService })
        local IDS = { 1836605892, 1839945406, 1837467036, 9038467424 } -- Jingle Bells versions from Roblox's licensed library
        for _, id in ipairs(IDS) do
            song.SoundId = "rbxassetid://" .. id
            local t0 = tick()
            while not song.IsLoaded and tick() - t0 < 2.5 do task.wait(0.05) end
            if song.IsLoaded then break end
        end
        if not song.IsLoaded then song:Destroy() return end
        song:Play()
        State.introSong = song
        tw(song, 1.2, { Volume = 0.55 }, Enum.EasingStyle.Sine)
        local t0 = tick()
        if Saved.loader ~= false then
            while not State.loaderDone and tick() - t0 < 15 do task.wait(0.1) end
            task.wait(1.5)
        else
            task.wait(6.5)
        end
        tw(song, 4, { Volume = 0 }, Enum.EasingStyle.Sine)
        task.wait(4.1)
        song:Destroy()
    end)
end
for _, b in pairs(TabBtns) do b.icScale.Scale = 0 end
LogoScale.Scale = 0
;(function() if Saved.loader ~= false then
do -- LOADING SCREEN: full screen, snow, lights, animated logo, Christmas countdown
    local WHITE = Color3.new(1, 1, 1)
    local RED, GREEN, GOLD = SZN.lights[1] or Theme.Accent, SZN.lights[2] or Color3.fromRGB(150, 150, 160), SZN.lights[3] or Color3.fromRGB(200, 200, 210)
    local TS = game:GetService("TextService")
    local conns = {}
    local root = new("TextButton", { Name = "HH_Loader", Text = "", AutoButtonColor = false, Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.fromRGB(6, 10, 18),
        BackgroundTransparency = 1, ZIndex = 100, Parent = Gui })
    local bgG = new("UIGradient", { Color = ColorSequence.new({ ColorSequenceKeypoint.new(0, Color3.fromRGB(8, 12, 28)), ColorSequenceKeypoint.new(0.55, Color3.fromRGB(6, 10, 18)),
        ColorSequenceKeypoint.new(1, Color3.fromRGB(8, 26, 20)) }), Rotation = 70, Parent = root })
    local function z(o, n) o.ZIndex = 100 + (n or 1) return o end
    -- custom background picture (downloaded once, cached on disk, falls back to the gradient if the executor can't)
    local LOAD_BG_URL = "https://pixelz.cc/wp-content/uploads/2024/02/gta-6-teaser-palm-trees-uhd-4k-wallpaper.jpg"
    local LOAD_BG_FILE = "HeadlessHub_loadbg.jpg"
    local bgHolder = new("Frame", { Name = "BgPic", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, BorderSizePixel = 0, ClipsDescendants = true, ZIndex = 100, Parent = root })
    local bgImg = new("ImageLabel", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromScale(1.12, 1.12), BackgroundTransparency = 1,
        BorderSizePixel = 0, Image = "", ImageTransparency = 1, ScaleType = Enum.ScaleType.Crop, ZIndex = 100, Parent = bgHolder })
    local bgShade = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.fromRGB(4, 6, 12), BackgroundTransparency = 1, BorderSizePixel = 0, ZIndex = 100, Parent = bgHolder },
        { new("UIGradient", { Rotation = 90, Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.35), NumberSequenceKeypoint.new(0.5, 0.55), NumberSequenceKeypoint.new(1, 0.25) }) }) })
    task.spawn(function()
        local loadAsset = getcustomasset or getsynasset
        if not (loadAsset and writefile) then return end
        local okf, have = pcall(function() return isfile and isfile(LOAD_BG_FILE) and #readfile(LOAD_BG_FILE) > 10000 end)
        if not (okf and have) then
            local ok, body = pcall(function() return game:HttpGet(LOAD_BG_URL) end)
            if not (ok and type(body) == "string" and #body > 10000) then return end
            if not pcall(writefile, LOAD_BG_FILE, body) then return end
        end
        local ok, id = pcall(loadAsset, LOAD_BG_FILE)
        if not (ok and id and id ~= "") or not bgImg.Parent then return end
        bgImg.Image = id
        bgShade.BackgroundTransparency = 0
        tw(bgImg, 1.2, { ImageTransparency = 0 }, Enum.EasingStyle.Sine)
        local t0_ = tick() -- slow zoom + drift so the picture feels alive
        local c
        c = RunService.RenderStepped:Connect(function()
            if not bgImg.Parent then c:Disconnect() return end
            local t = tick() - t0_
            local sc = 1.12 - math.min(t / 40, 1) * 0.07
            bgImg.Size = UDim2.fromScale(sc, sc)
            bgImg.Position = UDim2.fromScale(0.5 + math.sin(t * 0.15) * 0.008, 0.5 + math.cos(t * 0.12) * 0.006)
        end)
    end)
    -- soft colored glows drifting in the background
    local blobs = {}
    for i, c in ipairs({ RED, GREEN, GOLD }) do
        blobs[i] = z(new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Size = UDim2.fromOffset(620, 620), BackgroundColor3 = c, BackgroundTransparency = 1, Parent = root },
            { new("UICorner", { CornerRadius = UDim.new(1, 0) }), new("UIGradient", { Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.86), NumberSequenceKeypoint.new(0.5, 0.93), NumberSequenceKeypoint.new(1, 1) }), Rotation = 90 }) }), 1)
    end
    -- stars
    local stars = {}
    for i = 1, 46 do
        local s = math.random(1, 3)
        stars[i] = { f = z(new("Frame", { Position = UDim2.fromScale(math.random(), math.random() * 0.6), Size = UDim2.fromOffset(s, s), BackgroundColor3 = WHITE, BackgroundTransparency = 1, BorderSizePixel = 0, Parent = root },
            { new("UICorner", { CornerRadius = UDim.new(1, 0) }) }), 1), p = math.random() * 6, sp = 1 + math.random() * 2 }
    end
    -- three layers of snow (far, middle, near)
    local flakes = {}
    for layer, cfg in ipairs({ { n = 55, s = { 2, 3 }, v = { 0.04, 0.07 }, a = 0.55 }, { n = 40, s = { 3, 5 }, v = { 0.08, 0.12 }, a = 0.3 }, { n = 18, s = { 6, 9 }, v = { 0.14, 0.2 }, a = 0.15 } }) do
        for _ = 1, cfg.n do
            local sz = math.random(cfg.s[1], cfg.s[2])
            flakes[#flakes + 1] = { f = z(new("Frame", { Size = UDim2.fromOffset(sz, sz), BackgroundColor3 = SZN.flake, BackgroundTransparency = 1, BorderSizePixel = 0, Parent = root },
                { new("UICorner", { CornerRadius = UDim.new(1, 0) }) }), 1 + layer), x = math.random(), y = math.random() * 1.1 - 0.1, v = cfg.v[1] + math.random() * (cfg.v[2] - cfg.v[1]),
                w = math.random() * 6, a = cfg.a + math.random() * 0.15, amp = 0.004 * layer }
        end
    end
    -- string of lights across the top
    local bulbs = {}
    local bcols = SZN.lights
    local NB = #bcols > 0 and 26 or 0
    for i = 1, NB do
        local fx = (i - 0.5) / NB
        local y = 6 + math.sin(fx * math.pi * 2 % math.pi) * 22
        local c = bcols[(i - 1) % #bcols + 1]
        local glow = z(new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(fx, 0, 0, y + 10), Size = UDim2.fromOffset(26, 26), BackgroundColor3 = c, BackgroundTransparency = 1, Parent = root },
            { new("UICorner", { CornerRadius = UDim.new(1, 0) }) }), 2)
        local bulb = z(new("Frame", { AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(fx, 0, 0, y), Size = UDim2.fromOffset(9, 14), BackgroundColor3 = c, BackgroundTransparency = 1, Parent = root }, { corner(5) }), 3)
        bulbs[i] = { b = bulb, g = glow, p = i * 1.7 }
    end

    -- centre content (scaled down on small screens)
    local center = z(new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.47), Size = UDim2.fromOffset(640, 420), BackgroundTransparency = 1, Parent = root }), 5)
    local csc = new("UIScale", { Parent = center })
    local function fit() local vp = workspace.CurrentCamera.ViewportSize csc.Scale = math.clamp(math.min(vp.X / 700, vp.Y / 560), 0.45, 1.15) end
    fit()
    conns[#conns + 1] = workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(fit)
    local function L(parent, text, size, color, font, props)
        local l = label(parent, text, size, color, font, props) l.TextTransparency = 1 l.ZIndex = 110 return l
    end
    local tag = L(center, "★   W E L C O M E   T O   ★", 12, GOLD, Enum.Font.GothamBold, { Position = UDim2.fromOffset(0, 0), Size = UDim2.new(1, 0, 0, 16), TextXAlignment = Enum.TextXAlignment.Center })
    -- the logo, one letter at a time
    local TITLE, TS_SIZE = "HEADLESS HUB", 66
    local widths, total = {}, 0
    for i = 1, #TITLE do
        local ch = TITLE:sub(i, i)
        local w = ch == " " and TS_SIZE * 0.32 or (pcall(function() widths[i] = TS:GetTextSize(ch, TS_SIZE, Enum.Font.GothamBlack, Vector2.new(400, 200)).X end) and widths[i] or TS_SIZE * 0.7)
        widths[i] = w total = total + w + 2
    end
    local titleGlow = z(new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0.5, 0, 0, 64), Size = UDim2.fromOffset(total + 80, 90), BackgroundColor3 = RED, BackgroundTransparency = 1, Parent = center },
        { new("UICorner", { CornerRadius = UDim.new(1, 0) }) }), 6)
    local letters = {}
    local lx = (640 - total) / 2
    for i = 1, #TITLE do
        local ch = TITLE:sub(i, i)
        local a = (i - 1) / (#TITLE - 1)
        local col = a < 0.5 and RED:Lerp(WHITE, a * 2) or WHITE:Lerp(GREEN, (a - 0.5) * 2)
        local holder = z(new("Frame", { Position = UDim2.fromOffset(lx, 26), Size = UDim2.fromOffset(widths[i], 76), BackgroundTransparency = 1, Parent = center }), 7)
        local l = L(holder, ch, TS_SIZE, col, Enum.Font.GothamBlack, { Position = UDim2.fromOffset(0, -40), Size = UDim2.fromScale(1, 1), TextXAlignment = Enum.TextXAlignment.Center })
        local st = new("UIStroke", { Color = col, Thickness = 2, Transparency = 1, Parent = l })
        letters[i] = { l = l, st = st, base = col }
        lx = lx + widths[i] + 2
    end
    local hello = L(center, "", 17, Color3.fromRGB(200, 205, 220), Enum.Font.GothamMedium, { Position = UDim2.fromOffset(0, 110), Size = UDim2.new(1, 0, 0, 22), TextXAlignment = Enum.TextXAlignment.Center })

    -- countdown
    local function today()
        local ok, t = pcall(function() return DateTime.now():ToLocalTime() end)
        if ok and t then return t.Year, t.Month, t.Day end
        local d = os.date("*t") return d.year, d.month, d.day
    end
    local function at(y, m, d)
        local ok, ts = pcall(function() return DateTime.fromLocalTime(y, m, d, 0, 0, 0).UnixTimestamp end)
        return ok and ts or os.time({ year = y, month = m, day = d, hour = 0 })
    end
    local function eventDay(y) -- month and day of this season's big day in year y
        if SZN.thanksgiving then -- 4th Thursday of November
            for d = 22, 28 do if os.date("*t", at(y, 11, d) + 43200).wday == 5 then return 11, d end end
            return 11, 26
        end
        return SZN.month, SZN.day
    end
    local Y, M, D = today()
    local hasCount = SZN.month ~= nil or SZN.thanksgiving == true
    local isXmas, target = false, 0
    if hasCount then
        local em, ed = eventDay(Y)
        isXmas = M == em and D == ed
        if M > em or (M == em and D > ed) then em, ed = eventDay(Y + 1) target = at(Y + 1, em, ed) else target = at(Y, em, ed) end
    end
    local function spaced(t) return (t:upper():gsub(".", "%0 "):gsub("%s+$", "")) end
    local cdTitle = L(center, not hasCount and "" or (isXmas and ("IT'S " .. SZN.event:upper() .. "!") or (spaced(SZN.event) .. "   C O U N T D O W N")), isXmas and 22 or 12, GOLD, Enum.Font.GothamBold,
        { Position = UDim2.fromOffset(0, 162), Size = UDim2.new(1, 0, 0, 26), TextXAlignment = Enum.TextXAlignment.Center })
    local cards = {}
    if hasCount and not isXmas then
        local CW, GAPC = 104, 14
        local startX = (640 - (CW * 4 + GAPC * 3)) / 2
        for i, unit in ipairs({ "DAYS", "HOURS", "MINUTES", "SECONDS" }) do
            local c = z(new("Frame", { Position = UDim2.fromOffset(startX + (i - 1) * (CW + GAPC), 230), Size = UDim2.fromOffset(CW, 100), BackgroundColor3 = Color3.fromRGB(16, 20, 30), BackgroundTransparency = 1, Parent = center },
                { corner(16) }), 7)
            local cst = new("UIStroke", { Color = i % 2 == 1 and RED or GREEN, Thickness = 1.5, Transparency = 1, Parent = c })
            local stripe = z(new("Frame", { Size = UDim2.new(1, 0, 0, 5), BackgroundColor3 = i % 2 == 1 and RED or GREEN, BackgroundTransparency = 1, Parent = c }, { corner(3) }), 8)
            local win = z(new("Frame", { Position = UDim2.fromOffset(0, 12), Size = UDim2.new(1, 0, 0, 54), BackgroundTransparency = 1, ClipsDescendants = true, Parent = c }), 8)
            local num = L(win, "--", 42, WHITE, Enum.Font.GothamBlack, { Size = UDim2.fromScale(1, 1), TextXAlignment = Enum.TextXAlignment.Center })
            local u = L(c, unit, 10, Color3.fromRGB(150, 155, 170), Enum.Font.GothamBold, { Position = UDim2.fromOffset(0, 70), Size = UDim2.new(1, 0, 0, 14), TextXAlignment = Enum.TextXAlignment.Center })
            cards[i] = { c = c, st = cst, stripe = stripe, win = win, num = num, u = u, val = nil }
        end
    end
    local shown = false
    local function setNum(card, v)
        if card.val == v then return end
        card.val = v
        if not shown then card.num.Text = v return end
        local old = card.num
        local new_ = label(card.win, v, 42, WHITE, Enum.Font.GothamBlack, { Position = UDim2.fromOffset(0, 40), Size = UDim2.fromScale(1, 1), TextXAlignment = Enum.TextXAlignment.Center, ZIndex = 110, TextTransparency = 1 })
        tw(old, 0.35, { Position = UDim2.fromOffset(0, -40), TextTransparency = 1 })
        tw(new_, 0.4, { Position = UDim2.fromOffset(0, 0), TextTransparency = 0 }, Enum.EasingStyle.Back)
        task.delay(0.36, function() old:Destroy() end)
        card.num = new_
    end
    local function tickCountdown()
        if isXmas or not hasCount then return end
        local left = math.max(0, target - os.time())
        setNum(cards[1], tostring(math.floor(left / 86400)))
        setNum(cards[2], ("%02d"):format(math.floor(left / 3600) % 24))
        setNum(cards[3], ("%02d"):format(math.floor(left / 60) % 60))
        setNum(cards[4], ("%02d"):format(left % 60))
    end
    tickCountdown()

    -- progress bar (candy cane) + status
    local status = L(center, "Warming up the cocoa...", 12, Color3.fromRGB(170, 175, 190), Enum.Font.GothamMedium, { Position = UDim2.fromOffset(120, 356), Size = UDim2.fromOffset(300, 16) })
    local pct = L(center, "0%", 12, WHITE, Enum.Font.GothamBold, { Position = UDim2.fromOffset(420, 356), Size = UDim2.fromOffset(100, 16), TextXAlignment = Enum.TextXAlignment.Right })
    local track = z(new("Frame", { Position = UDim2.fromOffset(120, 378), Size = UDim2.fromOffset(400, 10), BackgroundColor3 = Color3.fromRGB(26, 30, 40), BackgroundTransparency = 1, Parent = center }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) }), 7)
    local fill = z(new("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = WHITE, BackgroundTransparency = 1, ClipsDescendants = true, Parent = track }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) }), 8)
    local caneG
    do
        local kp = {}
        for i = 0, 9 do
            local c = i % 2 == 0 and RED or WHITE
            kp[#kp + 1] = ColorSequenceKeypoint.new(i / 10, c)
            kp[#kp + 1] = ColorSequenceKeypoint.new(math.min((i + 1) / 10 - 0.001, 1), c)
        end
        kp[#kp] = ColorSequenceKeypoint.new(1, kp[#kp].Value)
        local ok, cs = pcall(ColorSequence.new, kp)
        if ok then caneG = new("UIGradient", { Color = cs, Rotation = 20, Parent = fill }) end
    end
    local shine = z(new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0, 0.5), Size = UDim2.fromOffset(22, 22), BackgroundColor3 = WHITE, BackgroundTransparency = 1, Parent = track },
        { new("UICorner", { CornerRadius = UDim.new(1, 0) }) }), 9)
    -- song chip + skip hint
    local songChip = z(new("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 20, 1, -20), Size = UDim2.fromOffset(150, 34), BackgroundColor3 = Color3.fromRGB(16, 20, 30), BackgroundTransparency = 1, Parent = root }, { corner(17) }), 6)
    local songT = L(songChip, "Jingle Bells", 12, WHITE, Enum.Font.GothamBold, { Position = UDim2.fromOffset(40, 0), Size = UDim2.new(1, -48, 1, 0) })
    local eq = {}
    for i = 1, 3 do eq[i] = z(new("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 12 + (i - 1) * 6, 1, -10), Size = UDim2.fromOffset(4, 6), BackgroundColor3 = GREEN, BackgroundTransparency = 1, BorderSizePixel = 0, Parent = songChip }, { corner(2) }), 7) end
    local skip = L(root, "click anywhere to skip", 11, Color3.fromRGB(130, 135, 150), Enum.Font.GothamMedium, { AnchorPoint = Vector2.new(1, 1), Position = UDim2.new(1, -20, 1, -28), Size = UDim2.fromOffset(200, 14), TextXAlignment = Enum.TextXAlignment.Right })

    -- per-frame animation
    local t0 = tick()
    local progress = 0
    conns[#conns + 1] = RunService.RenderStepped:Connect(function(dt)
        local t = tick() - t0
        bgG.Rotation = 70 + math.sin(t * 0.3) * 15
        for i, b in ipairs(blobs) do b.Position = UDim2.fromScale(0.5 + math.sin(t * 0.25 + i * 2.1) * 0.32, 0.5 + math.cos(t * 0.2 + i * 1.3) * 0.28) end
        for _, s in ipairs(stars) do if s.on then s.f.BackgroundTransparency = 0.35 + (math.sin(t * s.sp + s.p) + 1) * 0.3 end end
        for _, f in ipairs(flakes) do
            f.y = f.y + f.v * dt
            if f.y > 1.05 then f.y = -0.05 f.x = math.random() end
            f.f.Position = UDim2.fromScale(f.x + math.sin(t * 0.9 + f.w) * f.amp * 4, f.y)
        end
        for _, b in ipairs(bulbs) do
            if b.on then
                local k = (math.sin(t * 2.4 + b.p) + 1) / 2
                b.b.BackgroundTransparency = 0.05 + (1 - k) * 0.35
                b.g.BackgroundTransparency = 0.7 + (1 - k) * 0.25
            end
        end
        if shown then
            titleGlow.BackgroundTransparency = 0.9 + math.sin(t * 1.6) * 0.04
            for i, l in ipairs(letters) do l.l.Rotation = math.sin(t * 2 + i * 0.6) * 1.5 end
            if caneG then caneG.Offset = Vector2.new((t * 0.25) % 0.2, 0) end
            for i, e in ipairs(eq) do e.Size = UDim2.fromOffset(4, 5 + math.abs(math.sin(t * (5 + i) + i)) * 12) end
        end
        fill.Size = fill.Size:Lerp(UDim2.fromScale(progress, 1), math.clamp(dt * 6, 0, 1))
        shine.Position = UDim2.fromScale(fill.Size.X.Scale, 0.5)
    end)
    local done = false
    local function finish()
        if done then return end
        done = true
        State.loaderDone = true
        play("open")
        tw(csc, 0.7, { Scale = csc.Scale * 1.06 }, Enum.EasingStyle.Sine)
        for _, d in ipairs(root:GetDescendants()) do
            if d:IsA("GuiObject") then
                local props = { BackgroundTransparency = 1 }
                if d:IsA("TextLabel") or d:IsA("TextButton") then props.TextTransparency = 1 end
                if d:IsA("ImageLabel") then props.ImageTransparency = 1 end
                tw(d, 0.7, props, Enum.EasingStyle.Sine)
            elseif d:IsA("UIStroke") then tw(d, 0.7, { Transparency = 1 }, Enum.EasingStyle.Sine) end
        end
        tw(root, 0.9, { BackgroundTransparency = 1 }, Enum.EasingStyle.Sine)
        task.delay(0.95, function()
            for _, c in ipairs(conns) do c:Disconnect() end
            root:Destroy()
        end)
    end
    root.MouseButton1Click:Connect(function() if shown then finish() end end)
    conns[#conns + 1] = UIS.InputBegan:Connect(function(i) if shown and (i.KeyCode == Enum.KeyCode.Space or i.KeyCode == Enum.KeyCode.Return) then finish() end end)

    -- intro choreography
    tw(root, 0.6, { BackgroundTransparency = 0 }, Enum.EasingStyle.Sine)
    for _, f in ipairs(flakes) do tw(f.f, 1.2, { BackgroundTransparency = f.a }, Enum.EasingStyle.Sine) end
    for _, s in ipairs(stars) do task.delay(math.random() * 1.2, function() s.on = true end) end
    for i, b in ipairs(bulbs) do task.delay(0.3 + i * 0.04, function() b.on = true end) end
    task.wait(0.45)
    tw(tag, 0.6, { TextTransparency = 0 })
    for i, l in ipairs(letters) do
        task.delay(0.15 + i * 0.055, function()
            if done then return end
            play("hover")
            tw(l.l, 0.6, { Position = UDim2.fromOffset(0, 0), TextTransparency = 0 }, Enum.EasingStyle.Back)
            tw(l.st, 0.6, { Transparency = 0.75 })
        end)
    end
    task.delay(1.1, function() tw(titleGlow, 0.8, { BackgroundTransparency = 0.9 }) end)
    task.wait(1.0)
    shown = true
    task.spawn(function() -- typewriter greeting
        local msg = SZN.greet .. ", " .. LP.DisplayName .. "!"
        hello.TextTransparency = 0
        for i = 1, #msg do if done then return end hello.Text = msg:sub(1, i) if i % 2 == 0 then play("type") end task.wait(0.035) end
    end)
    tw(cdTitle, 0.6, { TextTransparency = 0 })
    for i, c in ipairs(cards) do
        c.c.Position = c.c.Position + UDim2.fromOffset(0, 24)
        task.delay(0.1 + i * 0.09, function()
            if done then return end
            tw(c.c, 0.6, { BackgroundTransparency = 0.15, Position = c.c.Position - UDim2.fromOffset(0, 24) }, Enum.EasingStyle.Back)
            tw(c.st, 0.6, { Transparency = 0.4 })
            tw(c.stripe, 0.6, { BackgroundTransparency = 0 })
            tw(c.num, 0.6, { TextTransparency = 0 })
            tw(c.u, 0.6, { TextTransparency = 0 })
        end)
    end
    task.spawn(function() while not done do tickCountdown() task.wait(0.25) end end)
    task.delay(0.5, function()
        if done then return end
        tw(track, 0.5, { BackgroundTransparency = 0 }) tw(fill, 0.5, { BackgroundTransparency = 0 }) tw(shine, 0.5, { BackgroundTransparency = 0.75 })
        tw(status, 0.5, { TextTransparency = 0 }) tw(pct, 0.5, { TextTransparency = 0 })
        if State.introSong then
            tw(songChip, 0.5, { BackgroundTransparency = 0.2 }) tw(songT, 0.5, { TextTransparency = 0 })
            for _, e in ipairs(eq) do tw(e, 0.5, { BackgroundTransparency = 0 }) end
        end
        tw(skip, 0.8, { TextTransparency = 0 })
    end)
    local STEPS = { SZN.steps[1], "Loading " .. #Commands .. " commands...", "Finding hub users..." }
    for i = 2, #SZN.steps do STEPS[#STEPS + 1] = SZN.steps[i] end
    STEPS[#STEPS + 1] = "Ready!"
    for i, s in ipairs(STEPS) do
        if done then break end
        status.Text = s
        local target_ = i / #STEPS
        local from = progress
        for k = 1, 10 do
            if done then break end
            progress = from + (target_ - from) * (k / 10)
            pct.Text = math.floor(progress * 100 + 0.5) .. "%"
            task.wait(0.06)
        end
        task.wait(0.12)
    end
    if not done then
        status.Text = isXmas and (SZN.greet .. "!") or (hasCount and ("Ready! See you on " .. SZN.event) or "Ready!")
        task.wait(1.1)
    end
    finish()
    task.wait(0.5)
end
else
do
    local splash = new("CanvasGroup", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(300, 128),
        BackgroundColor3 = Theme.Bg, GroupTransparency = 1, ZIndex = 30, Parent = Gui }, { corner(20) })
    innerBorder(splash, 20, 0.1)
    local ss = new("UIScale", { Scale = 0.8, Parent = splash })
    local tint = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = Theme.Accent, BorderSizePixel = 0, Parent = splash },
        { new("UIGradient", { Rotation = 90, Transparency = NumberSequence.new(0.75, 1) }) })
    addMotes(splash, 128, 14)
    local title = label(splash, "HEADLESS HUB", 28, Color3.new(1, 1, 1), Enum.Font.GothamBlack, { Position = UDim2.fromOffset(0, 26), Size = UDim2.new(1, 0, 0, 32), TextXAlignment = Enum.TextXAlignment.Center })
    local tg = new("UIGradient", { Color = ColorSequence.new({ ColorSequenceKeypoint.new(0, Color3.fromRGB(215, 35, 50)), ColorSequenceKeypoint.new(0.5, Color3.new(1, 1, 1)), ColorSequenceKeypoint.new(1, Theme.Green) }), Parent = title })
    label(splash, (SZN.off and "Welcome, " or (SZN.greet .. ", ")) .. LP.DisplayName .. (SZN.off and "" or "!"), 13, Theme.Sub, Enum.Font.GothamMedium, { Position = UDim2.fromOffset(0, 62), Size = UDim2.new(1, 0, 0, 16), TextXAlignment = Enum.TextXAlignment.Center })
    local track = new("Frame", { AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 94), Size = UDim2.new(1, -80, 0, 4), BackgroundColor3 = Theme.Card2, Parent = splash }, { corner(2) })
    track.Size = UDim2.new(1, -80, 0, 8)
    local fill = new("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, ClipsDescendants = true, Parent = track }, { corner(4) })
    do -- candy cane stripes
        local kp = {}
        for i = 0, 7 do
            local red = i % 2 == 0
            kp[#kp + 1] = ColorSequenceKeypoint.new(i / 8, red and Color3.fromRGB(215, 35, 50) or Color3.new(1, 1, 1))
            kp[#kp + 1] = ColorSequenceKeypoint.new(math.min((i + 1) / 8 - 0.001, 1), red and Color3.fromRGB(215, 35, 50) or Color3.new(1, 1, 1))
        end
        kp[#kp] = ColorSequenceKeypoint.new(1, kp[#kp].Value)
        local okKp, cs = pcall(ColorSequence.new, kp)
        if okKp then
            local g = new("UIGradient", { Color = cs, Rotation = 0, Parent = fill })
            tw(g, 1.4, { Offset = Vector2.new(0.25, 0) }, Enum.EasingStyle.Linear)
        else
            fill.BackgroundColor3 = Color3.fromRGB(215, 35, 50)
        end
    end
    -- gentle full-screen snowfall while loading
    local snowLayer = new("CanvasGroup", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, GroupTransparency = 1, ZIndex = 29, Parent = Gui })
    local flakes = {}
    for i = 1, 70 do
        local sz = 2 + math.random() * 4
        flakes[i] = { f = new("Frame", { Size = UDim2.fromOffset(sz, sz), BackgroundColor3 = Color3.new(1, 1, 1), BackgroundTransparency = 0.1 + math.random() * 0.4, BorderSizePixel = 0,
            ZIndex = 29, Parent = snowLayer }, { new("UICorner", { CornerRadius = UDim.new(1, 0) }) }), x = math.random(), y = math.random() - 0.2, s = 0.12 + math.random() * 0.2, w = math.random() * 6 }
    end
    local snowConn = RunService.RenderStepped:Connect(function(dt)
        local t = tick()
        for _, fl in ipairs(flakes) do
            fl.y = fl.y + fl.s * dt
            if fl.y > 1.05 then fl.y = -0.05 fl.x = math.random() end
            fl.f.Position = UDim2.fromScale(fl.x + math.sin(t + fl.w) * 0.01, fl.y)
        end
    end)
    tw(snowLayer, 0.6, { GroupTransparency = 0 })
    State.endSnow = function()
        tw(snowLayer, 1.5, { GroupTransparency = 1 })
        task.delay(1.6, function() snowConn:Disconnect() snowLayer:Destroy() end)
    end
    tw(splash, 0.35, { GroupTransparency = 0 })
    tw(ss, 0.55, { Scale = 1 }, Enum.EasingStyle.Back)
    tg.Offset = Vector2.new(-1, 0)
    tw(tg, 1.3, { Offset = Vector2.new(1, 0) }, Enum.EasingStyle.Sine)
    tw(fill, 1.1, { Size = UDim2.fromScale(1, 1) }, Enum.EasingStyle.Quad, Enum.EasingDirection.InOut)
    play("open")
    task.wait(2.2)
    tw(splash, 0.35, { GroupTransparency = 1 })
    if State.endSnow then State.endSnow() end
    tw(ss, 0.35, { Scale = 1.08 })
    task.delay(0.36, function() splash:Destroy() end)
    local _ = tint
end
end end)()
tw(SideWrap, 0.75, { Position = UDim2.new(1, -SB.MARGIN, 0.5, 0) }, Enum.EasingStyle.Back)
task.delay(0.25, function()
    tw(LogoScale, 0.5, { Scale = 1 }, Enum.EasingStyle.Back)
    local i = 0
    for _, t in ipairs(TABS) do
        if type(t) == "table" then
            i = i + 1
            local b = TabBtns[t.id]
            task.delay(i * 0.04, function() tw(b.icScale, 0.45, { Scale = b.base }, Enum.EasingStyle.Back) play("hover") end)
        end
    end
end)
if Saved.streakNew then task.delay(4, function() notify("🔥 " .. Saved.streak .. "-day streak!", "You've opened Headless Hub " .. Saved.streak .. " days in a row.", 6) end) end
notify("🎄 Headless Hub v13.3 loaded", "Press " .. Saved.key .. " to hide · ; for Quick Bar", 5)
Registry.loaded = true
if Saved.remember ~= false and type(Saved.on) == "table" then
    task.delay(1.2, function()
        local n = 0
        for id in pairs(Saved.on) do
            if Toggles[id] and not Toggles[id].Value then Toggles[id]:Set(true) n = n + 1 end
        end
        if n > 0 then notify("Restored " .. n .. " toggle" .. (n == 1 and "" or "s"), "Turn off \"Remember Toggles\" in Settings to stop this") end
    end)
end
