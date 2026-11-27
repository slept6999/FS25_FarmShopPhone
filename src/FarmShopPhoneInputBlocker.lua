-- FarmShopPhoneInputBlocker.lua — ДИАГНОСТИЧЕСКИЙ модуль FS25 Farm Shop Phone.
-- Блокировки НЕТ. Модуль логирует:
--   1) состояние InputAction.TOGGLE_STORE и его actionEvents (только чтение);
--   2) вызовы g_currentMission.onToggleStore, если метод существует;
--   3) каждый переход в ShopMenu через g_gui.changeScreen со стеком вызова.
-- Оригинальные функции ВСЕГДА вызываются; интерфейс модуль не открывает и не закрывает.
-- Не трогает inputBinding/actionEvents (только читает), ACTIVATE_OBJECT,
-- ShopTriggerActivatable:run(), покупательные станции и телефонную логику.

FarmShopPhoneInputBlocker = {}

local TAG = "[FarmShopPhone][ShopBlock]"

local function log(fmt, ...)
    print(TAG .. " " .. string.format(fmt, ...))
end

local function traceLines(limit)
    if debug == nil or debug.traceback == nil then
        return { "<debug.traceback unavailable>" }
    end
    local ok, raw = pcall(debug.traceback, "", 2)
    if not ok or raw == nil then
        return { "<traceback failed>" }
    end
    local lines = {}
    for line in tostring(raw):gmatch("[^\r\n]+") do
        if #lines >= limit then break end
        local trimmed = line:match("^%s*(.-)%s*$")
        if trimmed ~= "" and trimmed ~= "stack traceback:" then
            table.insert(lines, trimmed)
        end
    end
    return lines
end

local function guiState()
    local name = "<nil>"
    local visible = false
    if g_gui ~= nil then
        name = tostring(g_gui.currentGuiName or "<none>")
        if g_gui.getIsGuiVisible ~= nil then
            local ok, value = pcall(g_gui.getIsGuiVisible, g_gui)
            if ok then visible = value == true end
        end
    end
    return name, visible
end

local function nearestStoreDistance()
    if FarmShopPhone == nil or FarmShopPhone.getPlayerPosition == nil then
        return nil
    end
    local okPos, pos = pcall(FarmShopPhone.getPlayerPosition, FarmShopPhone)
    if not okPos or pos == nil or pos[1] == nil or pos[3] == nil then
        return nil
    end
    local best = nil
    for _, store in ipairs(FarmShopPhone.stores or {}) do
        if store ~= nil and store.posX ~= nil and store.posZ ~= nil then
            local d = math.sqrt((pos[1] - store.posX) ^ 2 + (pos[3] - store.posZ) ^ 2)
            if best == nil or d < best then best = d end
        end
    end
    return best
end

--- Read-only снимок состояния действия TOGGLE_STORE.
function FarmShopPhoneInputBlocker:probeInputBinding()
    local action = InputAction ~= nil and InputAction.TOGGLE_STORE or nil
    log("PROBE InputAction.TOGGLE_STORE=%s g_inputBinding=%s",
        tostring(action), tostring(g_inputBinding ~= nil))
    if action == nil or g_inputBinding == nil then
        return
    end

    local nameAction, events
    pcall(function()
        nameAction = g_inputBinding.nameActions ~= nil
            and g_inputBinding.nameActions[action] or nil
        events = g_inputBinding.actionEvents ~= nil
            and g_inputBinding.actionEvents[action] or nil
    end)
    log("PROBE nameAction=%s actionEvents=%s", tostring(nameAction),
        events ~= nil and tostring(#events) or "nil")

    if events == nil then
        return
    end
    for i, event in ipairs(events) do
        local callback = event ~= nil and event.callback or nil
        local source = "?"
        if callback ~= nil and debug ~= nil and debug.getinfo ~= nil then
            local ok, info = pcall(debug.getinfo, callback, "nSl")
            if ok and info ~= nil then
                source = tostring(info.short_src) .. ":" .. tostring(info.linedefined)
            end
        end
        log("PROBE event[%d] callback=%s source=%s target=%s", i,
            tostring(callback), source, tostring(event ~= nil and event.targetObject or nil))
    end
end

--- Диагностическая обёртка перехода в ShopMenu: логирует стек вызова.
function FarmShopPhoneInputBlocker:installScreenProbe()
    if self.screenWrapped or g_gui == nil or g_gui.changeScreen == nil then
        return
    end
    local module = self
    local original = g_gui.changeScreen
    local wrapper = function(selfGui, ...)
        local isShop = false
        for i = 1, select("#", ...) do
            local value = select(i, ...)
            if ShopMenu ~= nil and value == ShopMenu then
                isShop = true
            end
        end
        if isShop then
            local beforeName, beforeVisible = guiState()
            local distance = nearestStoreDistance()
            log("SCREEN ShopMenu requested: guiBefore=%s visibleBefore=%s nearestStore=%s",
                beforeName, tostring(beforeVisible),
                distance ~= nil and string.format("%.1fm", distance) or "n/a")
            for _, line in ipairs(traceLines(8)) do
                log("  TRACE %s", line)
            end
        end

        local results = { pcall(original, selfGui, ...) }
        if not results[1] then
            if isShop then
                log("SCREEN ERROR: %s", tostring(results[2]))
            end
            error(results[2], 0)
        end

        if isShop then
            local afterName, afterVisible = guiState()
            log("SCREEN ShopMenu opened: guiAfter=%s visibleAfter=%s",
                afterName, tostring(afterVisible))
        end
        return unpack(results, 2)
    end

    self.guiOriginal = original
    self.guiWrapper = wrapper
    g_gui.changeScreen = wrapper
    self.screenWrapped = true
    log("screen probe installed on g_gui.changeScreen")
end

--- Диагностическая обёртка onToggleStore, если метод доступен на миссии.
function FarmShopPhoneInputBlocker:wrapMissionToggle()
    local mission = g_currentMission
    if self.missionWrapped or mission == nil or mission.onToggleStore == nil then
        return
    end
    local hadOwnField = false
    local okRaw, ownValue = pcall(rawget, mission, "onToggleStore")
    if okRaw then hadOwnField = ownValue ~= nil end

    local module = self
    local original = mission.onToggleStore
    local wrapper = function(selfMission, ...)
        module.toggleCalls = (module.toggleCalls or 0) + 1
        local beforeName, beforeVisible = guiState()
        log("CALL #%d: guiBefore=%s visibleBefore=%s",
            module.toggleCalls, beforeName, tostring(beforeVisible))
        local results = { pcall(original, selfMission, ...) }
        if not results[1] then
            log("ERROR #%d: %s", module.toggleCalls, tostring(results[2]))
            error(results[2], 0)
        end
        local afterName, afterVisible = guiState()
        log("RETURN #%d: guiAfter=%s visibleAfter=%s",
            module.toggleCalls, afterName, tostring(afterVisible))
        return unpack(results, 2)
    end

    self.mission = mission
    self.original = original
    self.hadOwnField = hadOwnField
    self.wrapper = wrapper
    mission.onToggleStore = wrapper
    self.missionWrapped = true
    log("mission probe installed on onToggleStore")
end

function FarmShopPhoneInputBlocker:install()
    if self.installed then
        log("already installed; skipping")
        return false
    end
    self:probeInputBinding()
    self:installScreenProbe()
    self:wrapMissionToggle()
    self.installed = true
    log("installed (diagnostic only, originals always called)")
    return true
end

--- Снимает только те обёртки, которые всё ещё принадлежат модулю.
function FarmShopPhoneInputBlocker:uninstall()
    if not self.installed then
        return false
    end

    if self.missionWrapped then
        local mission = self.mission
        if mission ~= nil and mission.onToggleStore == self.wrapper then
            local okRestore = pcall(function()
                mission.onToggleStore = self.hadOwnField and self.original or nil
            end)
            log("mission probe %s (%d call(s))",
                okRestore and "restored" or "restore FAILED", self.toggleCalls or 0)
        else
            log("WARNING: mission wrapper no longer ours; original NOT restored")
        end
    end

    if self.screenWrapped then
        if g_gui ~= nil and g_gui.changeScreen == self.guiWrapper then
            local okRestore = pcall(function()
                g_gui.changeScreen = self.guiOriginal
            end)
            log("screen probe %s", okRestore and "restored" or "restore FAILED")
        else
            log("WARNING: screen wrapper no longer ours; original NOT restored")
        end
    end

    self.mission = nil
    self.original = nil
    self.wrapper = nil
    self.guiOriginal = nil
    self.guiWrapper = nil
    self.missionWrapped = false
    self.screenWrapped = false
    self.installed = false
    return true
end

function FarmShopPhoneInputBlocker:isInstalled()
    return self.installed == true
end
