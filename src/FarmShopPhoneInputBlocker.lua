--[=[
Файл: FarmShopPhoneInputBlocker.lua
Назначение: запретить открытие общего ShopMenu из удалённой точки без разрешённого
основания, сохранив физическое открытие и вызов через телефон.
Подсистема: защита входа в стандартный магазин; загружается отдельно из modDesc.
Точки интеграции: ShopTrigger.triggerCallback отслеживает enter/leave, activatable.run
фиксирует физическую активацию, g_gui.changeScreen решает разрешить/отклонить ShopMenu.
Игровые API: Utils.overwrittenFunction, ShopMenu/ShopConfigScreen, g_gui, ShopTrigger,
ShopTriggerActivatable, FarmShopPhone.getPlayerPosition, Input-independent callback state.
Состояние в таблице модуля: внутри каких триггеров игрок, разовые phoneAllow/physicalAllow,
активная shopSession, таймер выхода, оригинальные функции и установленные wrappers.
Устанавливает перехваты при запуске, снимает их только если глобальные функции всё ещё
равны собственным wrappers; не меняет input bindings и не перехватывает клавиши.
]=]

FarmShopPhoneInputBlocker = {}

local TAG = "[FarmShopPhone][ShopBlock]"

-- Форматирует сообщение с общим TAG-префиксом; дополнительные аргументы соответствуют fmt.
local function log(fmt, ...)
    -- Назначение: добавить единый префикс и форматировать запись диагностики.
    -- fmt и дополнительные аргументы передаются string.format; результат не возвращает.
    print(TAG .. " " .. string.format(fmt, ...))
end

local function isShopMenuCall(...)
    -- Назначение: проверить, содержит ли varargs целевой объект ShopMenu.
    -- Возвращает bool; nil ShopMenu всегда даёт false. Используется screen gate до вызова API.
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

-- Ищет ближайший магазин по x/z к позиции игрока; возвращает метры или nil.
local function nearestStoreDistance()
    -- Назначение: найти горизонтальную дистанцию от текущего игрока до ближайшей записи.
    -- Возвращает метры либо nil, если координаты игрока недоступны; используется только в логе.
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

-- Назначение: выдать одноразовый токен screen gate для удалённого вызова ShopMenu.
-- Аргумент self; нет результата. Флаг снимается при первом разрешённом вызове.
function FarmShopPhoneInputBlocker:allowNextShopMenu()
    self.phoneAllow = true
end

-- Сбрасывает неиспользованное одноразовое разрешение телефона.
function FarmShopPhoneInputBlocker:clearShopMenuPermission()
    -- Назначение: отозвать неиспользованное одноразовое разрешение телефона.
    -- Нет параметров кроме self и результата; защищает от пропуска разрешения на следующий вызов.
    self.phoneAllow = false
end

-- Назначение: ответить, зарегистрирован ли текущий игрок внутри любого ShopTrigger.
-- Основание — наблюдённые onEnter/onLeave, не дистанция. Возвращает bool.
function FarmShopPhoneInputBlocker:isInsideShopTrigger()
    for trigger, inside in pairs(self.insideTriggers or {}) do
        if trigger ~= nil and inside == true then
            return true
        end
    end
    return false
end

-- Назначение: установить обёртку callback триггера, чтобы вести insideTriggers.
-- Аргумент self; нет результата. Сохраняет оригинал и wrapper, не меняет его решение:
-- при совпадении otherId с rootNode игрока отмечает enter/leave и вызывает superFunc.
function FarmShopPhoneInputBlocker:installTriggerProbe()
    if self.triggerWrapped or ShopTrigger == nil or ShopTrigger.triggerCallback == nil then
        return
    end

    local module = self
    local original = ShopTrigger.triggerCallback
    -- Utils.overwrittenFunction передаёт (self, superFunc, ...): подтверждено
    -- базовыми скриптами (PlaceableAnimatedObjects.lua:94) и по логу.
    local function wrapped(selfTrigger, superFunc, triggerId, otherId, onEnter, onLeave, onStay)
        -- Callback движка: обновить только факт нахождения игрока, затем передать
        -- исходные аргументы оригинальной trigger-функции без изменения результата.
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
        -- Fallback wrapper сохраняет callback signature, когда helper GIANTS отсутствует.
        result = function(selfTrigger, triggerId, otherId, onEnter, onLeave, onStay)
            -- Совместимый wrapper, если штатный helper GIANTS отсутствует.
            return wrapped(selfTrigger, original, triggerId, otherId, onEnter, onLeave, onStay)
        end
    end

    self.originalTriggerCallback = original
    self.triggerWrapper = result
    ShopTrigger.triggerCallback = result
    self.triggerWrapped = true
    log("trigger probe installed on ShopTrigger:triggerCallback")
end

-- Назначение: установить перехват физического activatable.run, используемый как
-- надёжный сигнал взаимодействия, если callback был связан движком до загрузки мода.
-- Аргумент self; результата нет. Флаг physicalAllow живёт только на время superFunc;
-- ошибки после сброса флага пробрасываются без изменения.
function FarmShopPhoneInputBlocker:installActivatableProbe()
    if self.activatableWrapped or ShopTriggerActivatable == nil
            or ShopTriggerActivatable.run == nil then
        return
    end

    local module = self
    local original = ShopTriggerActivatable.run
    -- Callback физической активации: permission действует только вокруг исходного run.
    local function wrapped(selfActivatable, superFunc, ...)
        -- Callback: временно дать physical permission, безопасно выполнить оригинал,
        -- сбросить permission даже при ошибке и вернуть все исходные значения результата.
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
        -- Fallback адаптер передаёт все varargs оригинальному activatable.run.
        result = function(selfActivatable, ...)
            -- Fallback wrapper сохраняет varargs и вызывает исходный run через wrapped().
            return wrapped(selfActivatable, original, ...)
        end
    end

    self.originalActivatableRun = original
    self.activatableWrapper = result
    ShopTriggerActivatable.run = result
    self.activatableWrapped = true
    log("activatable probe installed on ShopTriggerActivatable:run")
end

-- Назначение: определить, что переход остаётся внутри ShopMenu/ShopConfigScreen.
-- Любые positional arguments проверяются как объекты, строки или таблицы с именем;
-- возвращает bool, чтобы gate не завершал сессию при переходе к настройке покупки.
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

-- Назначение: заменить g_gui.changeScreen контролем доступа к ShopMenu.
-- Аргумент self; нет результата установки. Wrapper разрешает активную сессию, одноразовый
-- телефонный токен, физическую активацию либо нахождение в trigger; иначе возвращает false.
-- Остальные экраны передаются оригиналу. Сохраняет исходную функцию для uninstall().
function FarmShopPhoneInputBlocker:installScreenGate()
    if self.screenWrapped or g_gui == nil or g_gui.changeScreen == nil then
        return
    end

    local module = self
    local original = g_gui.changeScreen
    local wrapper = function(selfGui, ...)
        -- Callback перехвата: классифицировать переход; блокированный ShopMenu не доходит
        -- до оригинала. Разрешённые и прочие экраны вызывают original под pcall.
        if isShopMenuCall(...) then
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

-- Инициализирует session flags и ставит доступные probes/gate; false при повторной
-- установке, true при первой. Возврата исходных функций здесь нет.
function FarmShopPhoneInputBlocker:install()
    -- Назначение: инициализировать флаги и установить все доступные перехваты.
    -- Возвращает false при повторной установке, true при первой; не падает из-за
    -- отсутствующего конкретного API — отдельные probes сами завершаются без установки.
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

-- Назначение: снять свои wrappers и вернуть исходные callbacks без затирания чужих модов.
-- Аргумент self; false если не установлен, true после очистки. Перед восстановлением
-- сравнивает текущую функцию с wrapper; сохраняет чужую замену и пишет предупреждение.
function FarmShopPhoneInputBlocker:uninstall()
    if not self.installed then
        return false
    end

    if self.triggerWrapped then
        if ShopTrigger ~= nil and ShopTrigger.triggerCallback == self.triggerWrapper then
            local okRestore = pcall(function()
                -- Setter защищён на случай изменения/удаления класса между install/uninstall.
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
                -- Восстановление original только если wrapper всё ещё наш.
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
                -- Не перезаписываем чужой screen gate, установленный после нашего.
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

-- Назначение: обнаружить закрытие магазина, которое не прошло через наш screen wrapper.
-- dt — миллисекунды кадра. Пока видим ShopMenu/Config, обнуляет таймер; после скрытия GUI
-- или 500 мс вне экранов завершает shopSession и очищает разрешения. Возврата нет.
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

-- Возвращает normalized bool флага installed.
function FarmShopPhoneInputBlocker:isInstalled()
    -- Назначение: сообщить, завершилась ли установка набора перехватов.
    -- Возвращает нормализованный bool; аргументов нет.
    return self.installed == true
end
