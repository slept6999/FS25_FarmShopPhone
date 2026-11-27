-- FarmShopPhoneInputBlocker.lua — ДИАГНОСТИЧЕСКИЙ модуль FS25 Farm Shop Phone.
-- ВНИМАНИЕ: блокировки НЕТ. Модуль только логирует вызовы штатного действия
-- открытия общего ShopMenu и состояние интерфейса до/после оригинального вызова.
-- Оригинальная функция ВСЕГДА вызывается; интерфейс модуль не открывает и не закрывает.
-- Не трогает InputBinding, actionEvents, назначения клавиш, ACTIVATE_OBJECT,
-- ShopTriggerActivatable:run() и методы покупательных станций.

FarmShopPhoneInputBlocker = {}

local TAG = "[FarmShopPhone][ShopBlock]"

local function log(fmt, ...)
    print(TAG .. " " .. string.format(fmt, ...))
end

local function guiState()
    local name = "<nil>"
    local visible = false
    if g_gui ~= nil then
        name = tostring(g_gui.currentGuiName or "<none>")
        if g_gui.getIsGuiVisible ~= nil then
            local ok, value = pcall(g_gui.getIsGuiVisible, g_gui)
            if ok then
                visible = value == true
            end
        end
    end
    return name, visible
end

--- Расстояние до ближайшей известной модом торговой точки (только для диагностики).
-- Возвращает nil, если позиция игрока или список точек недоступны.
local function nearestStoreDistance()
    if FarmShopPhone == nil or FarmShopPhone.getPlayerPosition == nil then
        return nil
    end
    local okPos, pos = pcall(FarmShopPhone.getPlayerPosition, FarmShopPhone)
    if not okPos or pos == nil or pos[1] == nil or pos[3] == nil then
        return nil
    end
    local best = nil
    local stores = FarmShopPhone.stores or {}
    for _, store in ipairs(stores) do
        if store ~= nil and store.posX ~= nil and store.posZ ~= nil then
            local d = math.sqrt((pos[1] - store.posX) ^ 2 + (pos[3] - store.posZ) ^ 2)
            if best == nil or d < best then
                best = d
            end
        end
    end
    return best
end

--- Устанавливает диагностическую обёртку на g_currentMission.onToggleStore.
-- Повторная установка не создаёт вторую обёртку.
function FarmShopPhoneInputBlocker:install(silent)
    if self.installed then
        log("already installed; skipping")
        return false
    end

    local mission = g_currentMission
    if mission == nil then
        if not silent then
            log("WARNING: g_currentMission is nil; diagnostic wrapper NOT installed")
        end
        return false
    end

    local original = mission.onToggleStore
    if original == nil then
        if not silent then
            log("WARNING: g_currentMission.onToggleStore is nil; diagnostic wrapper NOT installed")
        end
        return false
    end

    -- Запоминаем, было ли поле собственным: если нет, при снятии удалим его,
    -- чтобы снова был виден унаследованный метод.
    local hadOwnField = false
    local okRaw, ownValue = pcall(rawget, mission, "onToggleStore")
    if okRaw then
        hadOwnField = ownValue ~= nil
    end

    local module = self
    local wrapper = function(selfMission, ...)
        module.callCount = module.callCount + 1
        local beforeName, beforeVisible = guiState()
        local distance = nearestStoreDistance()
        log("CALL #%d: guiBefore=%s visibleBefore=%s shopMenuClass=%s nearestStore=%s",
            module.callCount, beforeName, tostring(beforeVisible), tostring(ShopMenu ~= nil),
            distance ~= nil and string.format("%.1fm", distance) or "n/a")

        -- Диагностический режим: оригинальное действие выполняется без изменений.
        local results = {pcall(module.original, selfMission, ...)}
        if not results[1] then
            local afterName, afterVisible = guiState()
            log("ERROR #%d: guiAfter=%s visibleAfter=%s err=%s",
                module.callCount, afterName, tostring(afterVisible), tostring(results[2]))
            error(results[2], 0)
        end

        local afterName, afterVisible = guiState()
        log("RETURN #%d: guiAfter=%s visibleAfter=%s changed=%s",
            module.callCount, afterName, tostring(afterVisible),
            tostring(beforeName ~= afterName or beforeVisible ~= afterVisible))
        return unpack(results, 2)
    end

    self.mission = mission
    self.original = original
    self.hadOwnField = hadOwnField
    self.wrapper = wrapper
    self.callCount = 0
    mission.onToggleStore = wrapper
    self.installed = true

    log("installed: onToggleStore wrapped (diagnostic only, original will be called)")
    return true
end

--- Снимает обёртку. Оригинал восстанавливается ТОЛЬКО если поле всё ещё
-- содержит именно нашу обёртку (иначе перехват мог заменить другой мод).
function FarmShopPhoneInputBlocker:uninstall()
    if not self.installed then
        return false
    end

    local mission = self.mission
    if mission ~= nil then
        if mission.onToggleStore == self.wrapper then
            local restored = false
            if self.hadOwnField then
                local okSet = pcall(function()
                    mission.onToggleStore = self.original
                end)
                restored = okSet
            else
                local okSet = pcall(function()
                    mission.onToggleStore = nil
                end)
                restored = okSet
            end
            if restored then
                log("uninstalled: original onToggleStore restored (%d call(s) observed)", self.callCount)
            else
                log("WARNING: could not restore onToggleStore; check log")
            end
        else
            log("WARNING: our wrapper is no longer installed; original NOT restored (another owner?)")
        end
    else
        log("WARNING: mission is nil; nothing to restore")
    end

    self.mission = nil
    self.original = nil
    self.wrapper = nil
    self.installed = false
    return true
end

--- Возвращает true, если диагностическая обёртка сейчас установлена.
function FarmShopPhoneInputBlocker:isInstalled()
    return self.installed == true
end
