-- FarmShopPhoneInputBlocker.lua — FS25 Farm Shop Phone.
-- Точечная блокировка стандартного удалённого открытия общего ShopMenu.
-- Точка контроля: g_gui.changeScreen(nil, ShopMenu) — подтверждена в игре 28.11.2026.
-- Разрешены только: физический ShopTrigger (по фактe onEnter/onLeave) и явный
-- одноразовый обход от телефона мода. Никаких InputBinding/ACTIVATE_OBJECT/actionEvents.

FarmShopPhoneInputBlocker = {}

local TAG = "[FarmShopPhone][ShopBlock]"

local function log(fmt, ...)
    print(TAG .. " " .. string.format(fmt, ...))
end

-- ВРЕМЕННАЯ read-only диагностика: удалить после контрольного прогона.
local DIAGNOSTIC = true

local function shortText(value, maxChars)
    if value == nil then
        return "-"
    end
    local text = tostring(value):gsub("[\r\n]", " ")
    if #text > maxChars then
        text = text:sub(1, maxChars) .. "..."
    end
    return text
end

local function screenKey(screen)
    if screen == nil then
        return "-"
    end
    local raw = screen.name or screen.className or screen.profile
        or (screen.target ~= nil and screen.target.name) or ""
    return string.lower(tostring(raw))
end

local function diagnosticLine(source)
    if not DIAGNOSTIC then
        return nil
    end
    local mission = g_currentMission
    local system = mission ~= nil and mission.activatableObjectsSystem or nil
    local obj = system ~= nil and system.currentActivatableObject or nil

    local seconds = 0
    if type(g_time) == "number" and g_time >= 0 then
        seconds = g_time / 1000
    elseif os ~= nil and type(os.clock) == "function" then
        local ok, value = pcall(os.clock)
        if ok and type(value) == "number" then
            seconds = value
        end
    end

    local gui = g_gui ~= nil and screenKey(g_gui.currentGui) or "-"
    local listener = g_gui ~= nil and screenKey(g_gui.currentListener) or "-"
    local guiName = g_gui ~= nil and tostring(g_gui.currentGuiName or "-") or "-"

    return string.format(
        "DIAG t=%.3f source=%s actObj=%s hasShopTrigger=%s actType=%s actText=%s actAddr=%s gui=%s listener=%s guiName=%s",
        seconds, tostring(source),
        obj ~= nil and "yes" or "no",
        obj ~= nil and obj.shopTrigger ~= nil and "yes" or "no",
        shortText(obj ~= nil and (obj.className or obj.activatableType) or nil, 28),
        shortText(obj ~= nil and (obj.activateText or obj.name) or nil, 36),
        obj ~= nil and shortText(tostring(obj), 24) or "-",
        shortText(gui, 24), shortText(listener, 24), shortText(guiName, 24))
end

local function isShopMenuCall(...)
    if ShopMenu == nil then
        return false
    end
    for i = 1, select("#", ...) do
        if select(i, ...) == ShopMenu then
            return true
        end
    end
    return false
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

--- Одноразовое разрешение на открытие ShopMenu из телефона мода.
function FarmShopPhoneInputBlocker:allowNextShopMenu()
    local line = diagnosticLine("pre-phone")
    if line ~= nil then
        log("%s", line)
    end
    self.phoneAllow = true
end

function FarmShopPhoneInputBlocker:clearShopMenuPermission()
    self.phoneAllow = false
end

--- Игрок физически находится хотя бы в одном ShopTrigger.
-- Основание — факт onEnter/onLeave для g_localPlayer.rootNode, не расстояние
-- и не getIsActivatable().
function FarmShopPhoneInputBlocker:isInsideShopTrigger()
    for trigger, inside in pairs(self.insideTriggers or {}) do
        if trigger ~= nil and inside == true then
            return true
        end
    end
    return false
end

--- Перехват ShopTrigger:triggerCallback только для отслеживания состояния игрока.
-- Сигнатура проверена по dataS/scripts/triggers/ShopTrigger.lua (скрипт v1.20.0.0):
-- triggerCallback(triggerId, otherId, onEnter, onLeave, onStay).
function FarmShopPhoneInputBlocker:installTriggerProbe()
    if self.triggerWrapped or ShopTrigger == nil or ShopTrigger.triggerCallback == nil then
        return
    end

    local module = self
    local original = ShopTrigger.triggerCallback
    -- Utils.overwrittenFunction передаёт (self, superFunc, ...): подтверждено
    -- базовыми скриптами (PlaceableAnimatedObjects.lua:94) и по логу.
    local function wrapped(selfTrigger, superFunc, triggerId, otherId, onEnter, onLeave, onStay)
        if g_localPlayer ~= nil and otherId == g_localPlayer.rootNode then
            if onEnter then
                module.insideTriggers[selfTrigger] = true
            elseif onLeave then
                module.insideTriggers[selfTrigger] = nil
            end
        end
        return superFunc(selfTrigger, triggerId, otherId, onEnter, onLeave, onStay)
    end

    local result
    if Utils ~= nil and Utils.overwrittenFunction ~= nil then
        result = Utils.overwrittenFunction(original, wrapped)
    else
        result = function(selfTrigger, triggerId, otherId, onEnter, onLeave, onStay)
            return wrapped(selfTrigger, original, triggerId, otherId, onEnter, onLeave, onStay)
        end
    end

    self.originalTriggerCallback = original
    self.triggerWrapper = result
    ShopTrigger.triggerCallback = result
    self.triggerWrapped = true
    log("trigger probe installed on ShopTrigger:triggerCallback")
end

--- Фолбэк физического разрешения: вызов activatable триггера магазина.
-- Практика FS25 показала, что ShopTrigger:triggerCallback связывается движком
-- при создании триггера (до загрузки мода), поэтому наш перехват может не вызываться.
-- ShopTriggerActivatable:run() вызывается динамически через activatableObjectsSystem,
-- то есть точно в момент физической активации триггера игроком.
function FarmShopPhoneInputBlocker:installActivatableProbe()
    if self.activatableWrapped or ShopTriggerActivatable == nil
            or ShopTriggerActivatable.run == nil then
        return
    end

    local module = self
    local original = ShopTriggerActivatable.run
    local function wrapped(selfActivatable, superFunc, ...)
        module.physicalAllow = true
        log("physical ShopTrigger activatable run detected")
        local results = { pcall(superFunc, selfActivatable, ...) }
        module.physicalAllow = false
        if not results[1] then
            error(results[2], 0)
        end
        return unpack(results, 2)
    end

    local result
    if Utils ~= nil and Utils.overwrittenFunction ~= nil then
        result = Utils.overwrittenFunction(original, wrapped)
    else
        result = function(selfActivatable, ...)
            return wrapped(selfActivatable, original, ...)
        end
    end

    self.originalActivatableRun = original
    self.activatableWrapper = result
    ShopTriggerActivatable.run = result
    self.activatableWrapped = true
    log("activatable probe installed on ShopTriggerActivatable:run")
end

--- Внутренние экраны магазина: возврат в ShopMenu из них не является
-- удалённым входом и должен разрешаться в течение активной сессии.
local function isShopInternalScreen(...)
    for i = 1, select("#", ...) do
        local target = select(i, ...)
        if target == ShopMenu or target == ShopConfigScreen then
            return true
        end
        if type(target) == "string" and (target == "ShopMenu" or target == "ShopConfigScreen") then
            return true
        end
        if type(target) == "table" and (target.name == "ShopMenu" or target.name == "ShopConfigScreen") then
            return true
        end
    end
    return false
end

--- Перехват g_gui.changeScreen: блокирует только ShopMenu без разрешённого основания.
function FarmShopPhoneInputBlocker:installScreenGate()
    if self.screenWrapped or g_gui == nil or g_gui.changeScreen == nil then
        return
    end

    local module = self
    local original = g_gui.changeScreen
    local wrapper = function(selfGui, ...)
        if isShopMenuCall(...) then
            local source = "external"
            if module.phoneAllow then
                source = "phone"
            elseif module.physicalAllow or module:isInsideShopTrigger() then
                source = "physical"
            elseif module.shopSession then
                source = "session"
            end
            local line = diagnosticLine(source)
            if line ~= nil then
                log("%s", line)
            end

            local allowed, reason = false, "no_permission"
            if module.shopSession then
                -- Возврат из внутреннего экрана покупки в уже открытый магазин.
                -- Одноразовые флаги больше не нужны: снимаем их, иначе они
                -- просочатся в следующий удалённый вызов после закрытия магазина.
                module.phoneAllow = false
                module.physicalAllow = false
                allowed, reason = true, "active_shop_session"
            elseif module.phoneAllow then
                allowed, reason = true, "phone"
                module.phoneAllow = false
            elseif module.physicalAllow then
                allowed, reason = true, "physical_trigger"
                module.physicalAllow = false
            elseif module:isInsideShopTrigger() then
                allowed, reason = true, "physical_trigger"
            end

            if not allowed then
                local distance = nearestStoreDistance()
                log("BLOCKED ShopMenu: nearestStore=%s",
                    distance ~= nil and string.format("%.1fm", distance) or "n/a")
                return false
            end
            module.shopSession = true
            log("ALLOWED ShopMenu: %s", reason)
        elseif not isShopInternalScreen(...) then
            -- Выход во внешний экран завершает сессию магазина.
            module.shopSession = false
        end

        local results = { pcall(original, selfGui, ...) }
        if not results[1] then
            error(results[2], 0)
        end
        return unpack(results, 2)
    end

    self.guiOriginal = original
    self.guiWrapper = wrapper
    g_gui.changeScreen = wrapper
    self.screenWrapped = true
    log("screen gate installed on g_gui.changeScreen")
end

function FarmShopPhoneInputBlocker:install()
    if self.installed then
        log("already installed; skipping")
        return false
    end
    if self.insideTriggers == nil then
        self.insideTriggers = {}
    end
    self.phoneAllow = false
    self.physicalAllow = false
    self.shopSession = false
    self.sessionExitTimer = 0
    self:installTriggerProbe()
    self:installActivatableProbe()
    self:installScreenGate()
    self.installed = true
    log("installed: remote ShopMenu blocked, phone and physical triggers allowed")
    return true
end

--- Восстанавливаем только те перехваты, которые всё ещё принадлежат модулю.
function FarmShopPhoneInputBlocker:uninstall()
    if not self.installed then
        return false
    end

    if self.triggerWrapped then
        if ShopTrigger ~= nil and ShopTrigger.triggerCallback == self.triggerWrapper then
            local okRestore = pcall(function()
                ShopTrigger.triggerCallback = self.originalTriggerCallback
            end)
            log("trigger probe %s", okRestore and "restored" or "restore FAILED")
        else
            log("WARNING: trigger probe no longer ours; original NOT restored")
        end
    end

    if self.activatableWrapped then
        if ShopTriggerActivatable ~= nil and ShopTriggerActivatable.run == self.activatableWrapper then
            local okRestore = pcall(function()
                ShopTriggerActivatable.run = self.originalActivatableRun
            end)
            log("activatable probe %s", okRestore and "restored" or "restore FAILED")
        else
            log("WARNING: activatable probe no longer ours; original NOT restored")
        end
    end

    if self.screenWrapped then
        if g_gui ~= nil and g_gui.changeScreen == self.guiWrapper then
            local okRestore = pcall(function()
                g_gui.changeScreen = self.guiOriginal
            end)
            log("screen gate %s", okRestore and "restored" or "restore FAILED")
        else
            log("WARNING: screen gate no longer ours; original NOT restored")
        end
    end

    self.insideTriggers = {}
    self.phoneAllow = false
    self.originalTriggerCallback = nil
    self.triggerWrapper = nil
    self.originalActivatableRun = nil
    self.activatableWrapper = nil
    self.activatableWrapped = false
    self.physicalAllow = false
    self.shopSession = false
    self.sessionExitTimer = 0
    self.guiOriginal = nil
    self.guiWrapper = nil
    self.triggerWrapped = false
    self.screenWrapped = false
    self.installed = false
    return true
end

--- Сбрасывает сессию, если магазин закрылся не через changeScreen (Esc, скрытие GUI).
function FarmShopPhoneInputBlocker:update(dt)
    if not self.installed or not self.shopSession then
        return
    end
    if g_gui == nil then
        self.shopSession = false
        self.phoneAllow = false
        self.physicalAllow = false
        return
    end

    local name = tostring(g_gui.currentGuiName or "")
    local visible = true
    if g_gui.getIsGuiVisible ~= nil then
        local ok, value = pcall(g_gui.getIsGuiVisible, g_gui)
        if ok then
            visible = value == true
        end
    end

    local insideShop = (name == "ShopMenu" or name == "ShopConfigScreen")
    if insideShop and visible then
        self.sessionExitTimer = 0
        return
    end

    self.sessionExitTimer = (self.sessionExitTimer or 0) + (tonumber(dt) or 0)
    if self.sessionExitTimer >= 0.5 or not visible then
        self.shopSession = false
        self.phoneAllow = false
        self.physicalAllow = false
        self.sessionExitTimer = 0
        log("shop session closed (gui=%s visible=%s)", name, tostring(visible))
    end
end

function FarmShopPhoneInputBlocker:isInstalled()
    return self.installed == true
end
