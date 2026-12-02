-- FarmShopPhoneOrders.lua — модуль FS25 Farm Shop Phone.
-- Использует общий объект FarmShopPhone, не создаёт своё состояние заказа.

local function getText(name)
    return g_i18n:getText(name)
end

--- Устанавливает перехват статистики финансов для начисления платы за доставку.
function FarmShopPhone:installFinanceHook()
    if self.financeHookInstalled or FarmStats == nil or FarmStats.changeFinanceStats == nil then
        if not self.financeHookInstalled then
            print("[FarmShopPhone] WARNING: FarmStats.changeFinanceStats is unavailable; delivery fee is disabled.")
        end
        return
    end

    self.financeHookInstalled = true

    -- Соглашение вызова changeFinanceStats различается (метод с self или статическая
    -- функция), поэтому аргументы разбираем устойчиво по их типам.
    FarmStats.changeFinanceStats = Utils.appendedFunction(FarmStats.changeFinanceStats, function(...)
        local args = {...}
        local amount, statType
        if type(args[1]) == "number" then
            amount, statType = args[1], args[2]
        else
            amount, statType = args[2], args[3]
        end
        FarmShopPhone:handleFinanceStats(amount, statType)
    end)

    print("[FarmShopPhone] Finance hook installed (delivery fee).")
end

-------------------------------------------------------------------------------
-- Подтверждение покупки реальным созданием объекта (ТЗ §5)
-------------------------------------------------------------------------------

local function expectedLoadQuantity(loadData)
    if loadData == nil then return 1 end
    local filename = loadData.storeItem ~= nil and loadData.storeItem.xmlFilename or ""
    if string.lower(tostring(filename)):find("_mip%.xml", 1, false) ~= nil then
        return 0  -- служебная обёртка MultipleItemPurchase, не отдельный товар
    end
    local configs = loadData.configurations or loadData.boughtConfigurations or {}
    local amount = tonumber(configs["multipleItemPurchaseAmount"] or configs.multipleItemPurchaseAmount)
    if amount ~= nil and amount > 0 then return math.floor(amount) end
    return 1
end

--- Регистрирует операцию загрузки объекта, запущенную внутри текущего заказа.
function FarmShopPhone:registerPendingLoad(loadData)
    if loadData == nil then
        return
    end
    self.pendingLoads = self.pendingLoads or {}
    if self.pendingLoads[loadData] ~= FarmShopPhone.orderToken then
        self.pendingLoads[loadData] = FarmShopPhone.orderToken
        self.pendingLoadCount = (self.pendingLoadCount or 0) + 1
        self.expectedLoads = self.expectedLoads or {}
        if self.expectedLoads[loadData] == nil then
            self.expectedLoads[loadData] = expectedLoadQuantity(loadData)
        end
    end
end

--- Отмечает завершение операции загрузки; возвращает true, если это был груз заказа.
function FarmShopPhone:unregisterPendingLoad(loadData, loadToken)
    if self.pendingLoads == nil or loadData == nil then
        return false
    end
    local token = loadToken or FarmShopPhone.orderToken
    if self.pendingLoads[loadData] == token then
        self.pendingLoads[loadData] = nil
        self.pendingLoadCount = math.max(0, (self.pendingLoadCount or 0) - 1)
        return true
    end
    return false
end

--- Можно ли завершать заказ: каталог был открыт модом и уже закрыт.
function FarmShopPhone:canSettleOrder()
    if self.orderSettled or not self.orderActive then
        return false
    end
    if not self.catalogOpenedByUs then
        return false
    end
    if g_gui ~= nil and g_gui.getIsGuiVisible ~= nil and g_gui:getIsGuiVisible() then
        return false
    end
    return true
end

--- Вызывается после завершения каждой зарегистрированной загрузки.
function FarmShopPhone:onPendingLoadFinished()
    -- Неудача размещения и все загрузки завершены: безопасно завершаем заказ ошибкой.
    if self.deliveryFailure ~= nil and self.orderActive and not self.orderSettled
            and (self.pendingLoadCount or 0) <= 0 then
        self:settleDeliveryFailure()
        return
    end

    -- Покупка подтверждена, загрузок больше нет: завершаем заказ,
    -- но только после закрытия каталога (чтобы уведомления не шли поверх него).
    if FarmShopPhone.purchaseConfirmed and self.orderActive and not self.orderSettled
            and (self.pendingLoadCount or 0) <= 0 and self.deliveryFailure == nil
            and self:canSettleOrder() then
        self:finalizeOrderSuccess()
    end
end

--- true, если загрузка была запущена именно в рамках текущего заказа.
--- Устанавливает хуки на классы загрузки FS25: покупка подтверждается только
-- при фактическом создании объекта (VehicleLoadingData/PlaceableLoadingData),
-- а не по финансовому событию.
function FarmShopPhone:installPurchaseHooks()
    if self.purchaseHooksInstalled then
        return
    end
    if Utils == nil or Utils.overwrittenFunction == nil then
        print("[FarmShopPhone] WARNING: Utils.overwrittenFunction is unavailable; purchase confirmation is disabled.")
        return
    end
    self.purchaseHooksInstalled = true

    -- Транспорт и паллеты (паллеты тоже загружаются через VehicleLoadingData).
    if VehicleLoadingData ~= nil and VehicleLoadingData.load ~= nil
            and VehicleLoadingState ~= nil and VehicleLoadingState.OK ~= nil then
        local vehicleOkState = VehicleLoadingState.OK
        VehicleLoadingData.load = Utils.overwrittenFunction(VehicleLoadingData.load,
                function(loadData, superFunc, callback, callbackTarget, callbackArguments)
            -- Связываем операцию загрузки с заказом, активным на момент её старта.
            local belongsToOrder = false
            local loadToken = FarmShopPhone.orderToken
            if FarmShopPhone.orderActive and not FarmShopPhone.orderSettled then
                FarmShopPhone:registerPendingLoad(loadData)
                belongsToOrder = true
            end

            local wrapped = function(cbTarget, objects, loadingState, cbArgs)
                if belongsToOrder and loadToken == FarmShopPhone.orderToken
                        and loadingState == vehicleOkState and objects ~= nil and #objects > 0 then
                    local ok = pcall(FarmShopPhone.onOrderObjectsCreated, FarmShopPhone, objects, loadData)
                    if not ok then
                        print("[FarmShopPhone][Purchase] ERROR in object-creation handler")
                    end
                end
                if callback ~= nil then
                    pcall(callback, cbTarget, objects, loadingState, cbArgs)
                end
                if belongsToOrder then
                    FarmShopPhone:unregisterPendingLoad(loadData, loadToken)
                    FarmShopPhone:onPendingLoadFinished()
                end
            end
            return superFunc(loadData, wrapped, callbackTarget, callbackArguments)
        end)
        print("[FarmShopPhone][Purchase] Hook installed: VehicleLoadingData.load")
    end

    -- Объекты (строения и производства).
    if PlaceableLoadingData ~= nil and PlaceableLoadingData.load ~= nil
            and PlaceableLoadingState ~= nil and PlaceableLoadingState.OK ~= nil then
        local placeableOkState = PlaceableLoadingState.OK
        PlaceableLoadingData.load = Utils.overwrittenFunction(PlaceableLoadingData.load,
                function(loadData, superFunc, callback, callbackTarget, callbackArguments)
            local belongsToOrder = false
            local loadToken = FarmShopPhone.orderToken
            if FarmShopPhone.orderActive and not FarmShopPhone.orderSettled then
                FarmShopPhone:registerPendingLoad(loadData)
                belongsToOrder = true
            end

            local wrapped = function(cbTarget, result, loadingState, cbArgs)
                if belongsToOrder and loadToken == FarmShopPhone.orderToken then
                    -- Движок может передать один объект или таблицу — приводим к списку.
                    local list = {}
                    if type(result) == "table" then
                        for _, item in ipairs(result) do
                            table.insert(list, item)
                        end
                        if #list == 0 and next(result) ~= nil then
                            table.insert(list, result)
                        end
                    elseif result ~= nil then
                        table.insert(list, result)
                    end

                    local okState = (loadingState == nil) or (loadingState == placeableOkState)
                    if okState and #list > 0 then
                        local ok = pcall(FarmShopPhone.onOrderObjectsCreated, FarmShopPhone, list, loadData)
                        if not ok then
                            print("[FarmShopPhone][Purchase] ERROR in object-creation handler")
                        end
                    end
                end
                if callback ~= nil then
                    pcall(callback, cbTarget, result, loadingState, cbArgs)
                end
                if belongsToOrder then
                    FarmShopPhone:unregisterPendingLoad(loadData, loadToken)
                    FarmShopPhone:onPendingLoadFinished()
                end
            end
            return superFunc(loadData, wrapped, callbackTarget, callbackArguments)
        end)
        print("[FarmShopPhone][Purchase] Hook installed: PlaceableLoadingData.load")
    end

    -- Паллеты: неудача поиска места (только для спавнеров, чьи места подменял мод).
    if PalletSpawner ~= nil and PalletSpawner.onSpawnSearchFinished ~= nil and Utils ~= nil then
        PalletSpawner.onSpawnSearchFinished = Utils.appendedFunction(PalletSpawner.onSpawnSearchFinished, function(self, location)
            -- Диагностика: записываем структуру игрового PalletSpawner в лог.
            -- Это нужно один раз при первом вызове, чтобы определить поля объекта.
            if FarmShopPhone._palletSpawnerDiagnosed ~= true then
                FarmShopPhone._palletSpawnerDiagnosed = true
                local diag = {}
                table.insert(diag, "[FarmShopPhone][Diag] PalletSpawner.onSpawnSearchFinished called")
                table.insert(diag, string.format("  location=%s", tostring(location)))
                if self ~= nil then
                    table.insert(diag, string.format("  self.type=%s", type(self)))
                    table.insert(diag, string.format("  self.class=%s", tostring(self.class)))
                    table.insert(diag, string.format("  self.typeName=%s", tostring(self.typeName)))
                    local fields = {}
                    for k, v in pairs(self) do
                        if type(v) ~= "function" and type(v) ~= "table" and type(v) ~= "userdata" then
                            table.insert(fields, string.format("    %s=%s", tostring(k), tostring(v)))
                        elseif type(v) == "table" then
                            table.insert(fields, string.format("    %s=<table %d entries>", tostring(k), #v))
                        end
                    end
                    table.sort(fields)
                    for _, f in ipairs(fields) do
                        table.insert(diag, f)
                    end
                    if self.spawnPlaces ~= nil then
                        table.insert(diag, string.format("  spawnPlaces.count=%d", #self.spawnPlaces))
                        for i = 1, math.min(3, #self.spawnPlaces) do
                            local p = self.spawnPlaces[i]
                            table.insert(diag, string.format("    spawnPlaces[%d]: x=%.1f y=%.1f z=%.1f", i,
                                p.startX or p.x or 0, p.startY or p.y or 0, p.startZ or p.z or 0))
                        end
                    end
                else
                    table.insert(diag, "  self=nil")
                end
                print(table.concat(diag, "\n"))
            end

            if location == nil and FarmShopPhone.patchedSpawners[self]
                    and FarmShopPhone.orderActive and not FarmShopPhone.orderSettled
                    and FarmShopPhone.fulfillment == "delivery" then
                -- Ошибка относится к паллетному спавнеру, подменённому для текущего
                -- заказа доставки. Посторонние вызовы состояние не меняют.
                FarmShopPhone:onDeliveryPlacementFailed("no_space")
            end

            -- Перемещаем созданную паллету в следующую точку из плана.
            -- PalletSpawner использует только spawnPlaces[1], поэтому остальные паллеты
            -- нужно переместить в позиции из плана (квадрат 4x4, 2 яруса) после создания.
            if FarmShopPhone.deliveryPlanPoints ~= nil and #FarmShopPhone.deliveryPlanPoints > 0
                    and FarmShopPhone.orderActive and not FarmShopPhone.orderSettled
                    and FarmShopPhone.fulfillment == "delivery" then
                local obj = nil
                if location ~= nil then
                    if type(location) == "table" then
                        obj = location.rootNode or location.node or location
                    else
                        obj = location
                    end
                end
                if obj == nil and self.currentObjectToSpawn ~= nil then
                    obj = self.currentObjectToSpawn
                end
                if obj ~= nil then
                    local point = table.remove(FarmShopPhone.deliveryPlanPoints, 1)
                    if point ~= nil then
                        local x = point.x or 0
                        local y = point.y or 0
                        local z = point.z or 0
                        if setWorldTranslation ~= nil then
                            setWorldTranslation(obj, x, y, z)
                        elseif setTranslation ~= nil then
                            setTranslation(obj, x, y, z)
                        end
                        print(string.format(
                            "[FarmShopPhone][Placement] Moved pallet to X=%.1f Y=%.1f Z=%.1f (plan points left=%d)",
                            x, y, z, #FarmShopPhone.deliveryPlanPoints))
                    end
                end
            end
        end)
        print("[FarmShopPhone][Purchase] Hook installed: PalletSpawner placement failure")
    end
end

--- Определяет тип упаковки по имени файла/типу товара.
local function detectPackageFromText(value)
    local lower = string.lower(tostring(value or ""))
    -- Только имя файла: каталог "objects/pallets/" не должен превращать мешок в паллету.
    lower = string.match(lower, "([^/]+)$") or lower
    if lower:find("bigbag", 1, true) ~= nil then return "bigbag" end
    if lower:find("pallet", 1, true) ~= nil then return "pallet" end
    if lower:find("sack", 1, true) ~= nil or lower:find("bag", 1, true) ~= nil then return "bag" end
    return "piece"
end

local function detectPackageType(object)
    local text = tostring(object ~= nil and object.typeName or "")
        .. " " .. tostring(object ~= nil and object.configFileName or "")
    return detectPackageFromText(text)
end

--- Количество купленных единиц из конфигурации покупки FS25.
local function getLoadQuantity(loadData)
    local configs = loadData ~= nil and (loadData.configurations or loadData.boughtConfigurations) or nil
    if configs == nil then
        return nil
    end
    local amount = tonumber(configs["multipleItemPurchaseAmount"] or configs.multipleItemPurchaseAmount)
    if amount == nil or amount <= 0 then
        return nil
    end
    return math.floor(amount)
end

--- Вызывается при фактическом создании объектов в рамках активного заказа.
-- Не завершает заказ сразу: в одном открытом каталоге игрок может купить
-- несколько позиций, поэтому доказательства накапливаются до закрытия каталога.
function FarmShopPhone:onOrderObjectsCreated(objects, loadData)
    if not self.orderActive or self.orderSettled then
        return
    end

    local quantity = getLoadQuantity(loadData)
    local sourceFile = loadData ~= nil and loadData.storeItem ~= nil
        and loadData.storeItem.xmlFilename or nil
    local storeName = loadData ~= nil and loadData.storeItem ~= nil
        and (loadData.storeItem.name or loadData.storeItem.title) or nil
    local params = loadData ~= nil and loadData.customParameters or nil
    print(string.format("[FarmShopPhone][Purchase] Load data: file=%s qty=%s spawnEmpty=%s",
        tostring(sourceFile), tostring(quantity), tostring(params ~= nil and params.spawnEmpty)))

    local lowerFile = string.lower(tostring(sourceFile or ""))
    if lowerFile:find("_mip%.xml", 1, false) ~= nil then
        -- Служебный объект MultipleItemPurchase: сам товар уже создан отдельными
        -- загрузками. берём только количество и не добавляем вторую позицию.
        local base = lowerFile:gsub("_mip%.xml$", ".xml")
        self.purchaseSnapshots = self.purchaseSnapshots or {}
        local snap = self.purchaseSnapshots[#self.purchaseSnapshots]
        if snap ~= nil and quantity ~= nil then
            local first = nil
            for i = #(snap.items or {}), 1, -1 do
                local item = snap.items[i]
                local itemFile = string.lower(tostring(item.sourceFile or ""))
                if itemFile == base then
                    first = item
                    if i > 1 then
                        table.remove(snap.items, i)
                        for j = #(self.evidenceItems or {}), 1, -1 do
                            if self.evidenceItems[j] == item then
                                table.remove(self.evidenceItems, j)
                                break
                            end
                        end
                    end
                end
            end
            if first ~= nil then
                first.count = quantity
                print(string.format("[FarmShopPhone][Purchase] MIP qty applied: %s -> %d",
                    base, quantity))
            end
        end
        return
    end

    local count = 0
    local batchItems = {}
    local itemAdded = false
    for _, object in ipairs(objects) do
        if object ~= nil then
            count = count + 1
            -- Попытка получить имя/тип купленного объекта для истории.
            local itemName = nil
            if object.getName ~= nil then
                local ok, name = pcall(object.getName, object)
                if ok and name and name ~= "" then
                    itemName = name
                end
            end
            if itemName == nil and object.configFileName ~= nil then
                itemName = object.configFileName
            end
            if itemName == nil and object.typeName ~= nil then
                itemName = object.typeName
            end
            if itemName == nil then
                itemName = storeName
            end
            if itemName ~= nil and (quantity == nil or not itemAdded) then
                                local package = detectPackageFromText(sourceFile)
                                if package == "piece" then
                                    package = detectPackageType(object)
                                end
                                -- Движок может загружать один файл несколько раз (паллеты, техника).
                                -- Мешки без MIP — реальные отдельные единицы, их не схлопываем.
                                -- Палеты: движок создаёт base+load для КАЖДОЙ паллеты (2 объекта на паллету).
                                -- НЕ схлопываем паллеты по sourceFile — используем quantity из конфига покупки.
                                -- Только "piece" (база+груз техники) схлопываем как 1 объект.
                                local duplicate = false
                                local existingList = batchItems
                                self.purchaseSnapshots = self.purchaseSnapshots or {}
                                local openSnap = self.purchaseSnapshots[#self.purchaseSnapshots]
                                if openSnap ~= nil and not openSnap.closed then
                                    existingList = openSnap.items or {}
                                end
                                if package == "piece" then
                                    -- Техника: base+load = 1 техника, дедуплицируем по sourceFile
                                    for _, existing in ipairs(existingList) do
                                        if existing.name == itemName
                                                and tostring(existing.sourceFile) == tostring(sourceFile) then
                                            duplicate = true
                                            break
                                        end
                                    end
                                elseif package == "pallet" then
                                    -- Палеты: НЕ дедуплицируем по sourceFile.
                                    -- Группируем по name+sourceFile, count = quantity из конфига покупки.
                                    -- Проверяем, есть ли уже такая позиция в batchItems
                                    for _, existing in ipairs(existingList) do
                                        if existing.name == itemName
                                                and tostring(existing.sourceFile) == tostring(sourceFile)
                                                and existing.package == "pallet" then
                                            -- Уже есть такая палета, обновляем count = quantity
                                            existing.count = quantity or existing.count
                                            duplicate = true
                                            break
                                        end
                                    end
                                end
                                -- Мешки (bag) и прочие: не дедуплицируем, каждый объект = отдельная единица
                                if not duplicate then
                                    local item = {
                                        name = itemName, package = package,
                                        count = quantity or 1, sourceFile = sourceFile
                                    }
                                    self.evidenceItems = self.evidenceItems or {}
                                    table.insert(self.evidenceItems, item)
                                    table.insert(batchItems, item)
                                    itemAdded = true
                                end
                            end
        end
    end
    if count == 0 then
        return
    end

    self.deliveredLoads = self.deliveredLoads or {}
        if loadData ~= nil then
            self.deliveredLoads[loadData] = math.max(self.deliveredLoads[loadData] or 0, quantity or count)
        end
        -- Объекты одной покупки могут прийти несколькими вызовами: attaching
        -- к уже открытому финансовому snapshot, а не создавать новую запись.
        -- Используем количество уникальных предметов (batchItems), а не сырой счётчик объектов.
        local effectiveCount = quantity or #batchItems
        if effectiveCount <= 0 then
            effectiveCount = count
        end
        self:attachPurchaseObjects(batchItems, effectiveCount)

        self.evidenceObjects = self.evidenceObjects + effectiveCount
    FarmShopPhone.purchaseConfirmed = true
    self:setOrderState(FarmShopPhone.ORDER_STATE.PURCHASE_PENDING)
    self:setOrderState(FarmShopPhone.ORDER_STATE.PURCHASE_CONFIRMED)

    print(string.format("[FarmShopPhone][Purchase] Purchase confirmed by object creation: %d object(s), items=%s, order #%d",
        count, (function()
            local names = {}
            for _, item in ipairs(self.evidenceItems or {}) do
                table.insert(names, type(item) == "table" and item.name or tostring(item))
            end
            return table.concat(names, ", ")
        end)(), FarmShopPhone.orderToken))

    if self.fulfillment == "delivery" then
        FarmShopPhone.pendingDelivery = true
        -- Отложенный возврат мест спавна: ждание опустошения очереди паллет.
        self.restoreTimer = FarmShopPhone.RESTORE_DEBOUNCE_MS
    end
end

--- Завершает заказ после закрытия каталога.
-- Успех подтверждается только при завершении ВСЕХ загрузок заказа:
-- иначе часть товара могла ещё не появиться.
function FarmShopPhone:finalizeOrderSuccess()
    if self.orderSettled then
        return
    end

    -- Полная или частичная неудача размещения: успех не показываем, плату не списываем.
    if self.fulfillment == "delivery" and self.deliveryFailure ~= nil then
        if (self.pendingLoadCount or 0) > 0 then
            -- Дадим незавершённым загрузкам создать объекты, чтобы не потерять товар.
            print("[FarmShopPhone][Delivery] Размещение не удалось, но есть незавершённые загрузки — ожидание.")
            return
        end
        self:settleDeliveryFailure()
        return
    end

    if (self.pendingLoadCount or 0) > 0 then
        if (self.pendingWaitTimer or 0) <= 0 then
            self.pendingWaitTimer = 15000
            print("[FarmShopPhone][Order] Ожидание завершения загрузок объектов...")
        end
        return
    end

    self.orderSettled = true
    self.settleTimer = 0
    self.pendingWaitTimer = 0

    -- Резерв: события changeFinanceStats приходят не для всех магазинов.
    -- Звонок уже списан, доставка ещё нет — дельта баланса это цена товара.
    if (self.evidenceSpent or 0) <= 0 and self.orderBalanceBefore ~= nil then
        local after = self:getCurrentFarmBalance()
        if after ~= nil then
            local spent = self.orderBalanceBefore - after
            if spent > 0 then
                self.evidenceSpent = spent
                print(string.format("[FarmShopPhone][Purchase] Price from balance delta: %.2f", spent))
            end
        end
    end
    self.orderBalanceBefore = nil

    if self.fulfillment == "delivery" then
        -- Результат списания платы проверяем явно. chargeDeliveryFee теперь возвращает (ok, status, fee).
        local okCall, charged, reason, fee = pcall(FarmShopPhone.chargeDeliveryFee, FarmShopPhone)
        if not okCall then
            print("[FarmShopPhone][Delivery] Ошибка Lua при списании платы: " .. tostring(charged))
            self:notifyOrderResult("delivery", "FSP_DELIVERY_FEE_FAILED")
        elseif charged == false then
            print("[FarmShopPhone][Delivery] WARNING: плата за доставку не списана (" ..
                tostring(reason) .. "); повторного списания не будет.")
            self:notifyOrderResult("delivery", "FSP_DELIVERY_FEE_FAILED")
        else
            -- Успешное списание (возможно, deferred). Сохраняем сумму для истории.
            FarmShopPhone.deliveryTotalCharges = tonumber(fee) or 0
            self:notifyOrderResult("delivery")
        end
        self:setOrderState(FarmShopPhone.ORDER_STATE.DELIVERY_COMPLETED)
    else
        self:restoreSpawnPlaces()
        self:setOrderState(FarmShopPhone.ORDER_STATE.COMPLETED)
        self:notifyOrderResult("pickup")
        FarmShopPhone.purchaseConfirmed = false
        FarmShopPhone.pendingDelivery = false
    end

    self.orderActive = false
    self.shopWasVisible = false
    if g_localPlayer ~= nil then
        g_localPlayer.isControlEnabled = true
    end
    -- Единая точка нормализации: сырые загрузки -> PurchaseEntry -> история.
    local snapshots = self.purchaseSnapshots or {}
    local entries = FarmShopPhone:normalizePurchase(snapshots, {
        delivery = FarmShopPhone.deliveryTotalCharges or 0,
        call = self.callFeeAmount or 0
    })
    for _, entry in ipairs(entries) do
        if (entry.totalPrice or 0) > 0 or (entry.quantity or 0) > 0 then
            FarmShopPhone:addPurchaseHistoryEntry(entry)
        end
    end
    if #entries == 0 then
        FarmShopPhone:addPurchaseHistoryEntry()
    end
    -- Теперь можно обнулить буферы, так как история уже зафиксирована.
    FarmShopPhone.evidenceSpent = 0
    FarmShopPhone.deliveryTotalCharges = 0
end

--- Страховочный таймаут ожидания загрузок: не дождались — не заявляем успешную доставку.
function FarmShopPhone:settleDeliveryInconclusive()
    if self.orderSettled or not FarmShopPhone.purchaseConfirmed then
        return
    end

    print("[FarmShopPhone][Delivery] Не удалось дождаться завершения загрузок — заказ закрыт как ошибочный.")
    self.deliveryFailure = self.deliveryFailure or "loads_timeout"
    self:settleDeliveryFailure()
end

--- Неудача размещения купленного товара.
function FarmShopPhone:onDeliveryPlacementFailed(reason)
    if not self.orderActive or self.orderSettled then
        return
    end

    self.deliveryFailure = reason
    print("[FarmShopPhone][Delivery] Placement failed: " .. tostring(reason))

    if FarmShopPhone.purchaseConfirmed then
        -- Частичная доставка: часть товара уже размещена, часть — нет.
        -- Окончательно решит finalizeOrderSuccess() при закрытии каталога.
        self.deliveryPartial = true
        self:setOrderState(FarmShopPhone.ORDER_STATE.DELIVERY_FAILED)
        print("[FarmShopPhone][Delivery] Частичная доставка: часть товара не размещена.")
        return
    end

    if (self.pendingLoadCount or 0) > 0 then
        -- Ещё есть запущенные асинхронные загрузки: они могут создать объекты.
        -- Даём им завершиться, чтобы не потерять товар; заказ завершим после этого.
        print("[FarmShopPhone][Delivery] Размещение не удалось, но есть незавершённые загрузки — ожидание.")
        self:setOrderState(FarmShopPhone.ORDER_STATE.DELIVERY_FAILED)
        return
    end

    self:settleDeliveryFailure()
end

--- Безопасное завершение заказа ошибкой размещения.
function FarmShopPhone:settleDeliveryFailure()
    if self.orderSettled or self.deliveryFailure == nil then
        return
    end

    self:setOrderState(FarmShopPhone.ORDER_STATE.DELIVERY_FAILED)
    self:notifyDeliveryError(self.deliveryPartial and "FSP_DELIVERY_PARTIAL" or "FSP_DELIVERY_FAILED")

    -- Повторную покупку не создаём, плату за доставку не списываем.
    self.restoreTimer = 0
    self:restoreSpawnPlaces()
    -- Частичная доставка: возвращаем деньги за неразмещённый товар и считаем
    -- доставку только по факту доставленного.
    local expected, delivered = 0, 0
    for _, value in pairs(self.expectedLoads or {}) do expected = expected + value end
    for _, value in pairs(self.deliveredLoads or {}) do delivered = delivered + value end
    if self.deliveryPartial and expected > delivered and not self.refundIssued then
        local paid = self.evidenceSpent or 0
        local perItem = expected > 0 and (paid / expected) or 0
        local refund = perItem * (expected - delivered)
        local farmId = FarmShopPhone.deliveryFarmId
            or (g_currentMission ~= nil and g_currentMission.getFarmId ~= nil
                and g_currentMission:getFarmId() or nil)
        if refund > 0 and farmId ~= nil and g_currentMission ~= nil
                and g_currentMission.addMoney ~= nil then
            g_currentMission:addMoney(refund, farmId, MoneyType.OTHER)
            self.refundIssued = true
            self.evidenceSpent = math.max(0, paid - refund)
            if g_currentMission.hud ~= nil then
                g_currentMission.hud:addSideNotification(FSBaseMission.INGAME_NOTIFICATION_INFO,
                    string.format(FarmShopPhone:getText("FSP_DELIVERY_PARTIAL_REFUND"),
                        delivered, expected), nil, GuiSoundPlayer.SOUND_SAMPLES.NOTIFICATION)
            end
            print(string.format("[FarmShopPhone][Delivery] Partial refund %.2f (%d of %d delivered)",
                refund, delivered, expected))
        end
        self.partialOrdered = expected
        self.partialDelivered = delivered
        FarmShopPhone.deliveryTotalCharges = FarmShopPhone:computeDeliveryFee(self.evidenceSpent or 0)
    else
        FarmShopPhone.deliveryTotalCharges = 0
    end
    FarmShopPhone.deliveryFarmId = nil
    self.orderSettled = true
    self.orderActive = false
    if g_localPlayer ~= nil then
        g_localPlayer.isControlEnabled = true
    end
    -- Запись в историю при частичной/неудачной доставке (при покупке деньги уже списаны).
    FarmShopPhone:addPurchaseHistoryEntry()
    FarmShopPhone.evidenceSpent = 0
end

--- Обработчик финансовых событий: только учёт стоимости покупок для платы за доставку.
-- Факт покупки НЕ определяется по финансовому событию (ТЗ §5). В расчёт платы
-- включаются только известные типы покупок; посторонние списания отфильтровываются.
-- Тип "other" легитимен (в FS25 он приходит на часть товаров), но списания из
-- экрана животных (ANIMALSCREEN) исключаются: к заказу через телефон они не относятся.
FarmShopPhone.PURCHASE_STAT_TYPES = {
    -- camelCase (как в StoreDeliveries) и snake_case — на случай иной формы события
    newVehiclesCost = true,
    new_vehicles_cost = true,
    vehicle_leasing_cost = true,
    other = true,
    purchase_pallets = true,
    purchase_seeds = true,
    purchase_fertilizer = true,
    purchase_saplings = true,
    vehicleLeasingCost = true,
    purchasePallets = true,
    purchaseSeeds = true,
    purchaseFertilizer = true,
    purchaseSaplings = true
}

function FarmShopPhone:handleFinanceStats(amount, statType)
    if not self.orderActive or self.orderSettled then
        return
    end
    if amount == nil or amount >= 0 then
        return
    end
    local statKey = statType ~= nil and tostring(statType) or nil
    -- statType "other" в FS25 выставляется и при покупке животных в экране животных
    -- (ANIMALSCREEN) — это не покупка через телефон, поэтому не должно раздувать
    -- базу для платы за доставку. Проверка повторяет поведение StoreDeliveries.
    if statKey == "other" and FocusManager ~= nil
        and string.upper(tostring(FocusManager.currentGui)) == "ANIMALSCREEN" then
        return
    end
    if statKey == nil or not FarmShopPhone.PURCHASE_STAT_TYPES[statKey] then
        print(string.format("[FarmShopPhone][Purchase] Списание не включено в плату за доставку (statType=%s)",
            tostring(statType)))
        return
    end

    local price = -amount
    self:openPurchaseSnapshot(price)
    print(string.format("[FarmShopPhone][Purchase] Finance snapshot: %.2f (statType=%s, mode=%s)",
        price, tostring(statType), tostring(self.fulfillment)))

    if self.fulfillment == "delivery" then
        self.evidenceSpent = self.evidenceSpent + price
        if g_currentMission ~= nil and g_currentMission.getFarmId ~= nil then
            FarmShopPhone.deliveryFarmId = g_currentMission:getFarmId()
        end
    end
    self:setOrderState(FarmShopPhone.ORDER_STATE.PURCHASE_PENDING)
end

--- Отложенный возврат мест спавна после появления объектов.
-- Не выполняется, пока каталог магазина открыт: игрок может докупить паллеты.
function FarmShopPhone:processRestoreTimer(dt)
    if self.restoreTimer > 0 then
        if self.orderActive and g_gui ~= nil and g_gui:getIsGuiVisible() then
            return
        end
        self.restoreTimer = self.restoreTimer - dt
        if self.restoreTimer <= 0 then
            self.restoreTimer = 0
            self:restoreSpawnPlaces()
        end
    end
end

--- Пересчитывает точку доставки по текущему положению игрока и повторно
--- накладывает кольцо. Вызывается во время активного заказа, если игрок ушёл
--- от точки, с которой делал звонок.
function FarmShopPhone:refreshDeliveryPlacement()
    if self.fulfillment ~= "delivery" or self.orderStore == nil or FarmShopPhonePlacement == nil then
        return false
    end
    if not self:prepareDeliveryTarget(self.orderStore,
            self.deliverySize or FarmShopPhone.DELIVERY_SAFETY.defaultSize) then
        return false
    end
    -- Используем первую точку из плана (если есть), иначе deliveryTarget (одна точка).
    local applyTarget = self.deliveryTarget
    if FarmShopPhone.deliveryPlanPoints ~= nil and #FarmShopPhone.deliveryPlanPoints > 0 then
        local p = FarmShopPhone.deliveryPlanPoints[1]
        applyTarget = {
            p.x, p.y, p.z,
            0, 0, 0,
            p.dirX or 1, 0, p.dirZ or 0,
            p.dirPerpX or 0, 0, p.dirPerpZ or 0
        }
    end
    local ok, result = pcall(FarmShopPhonePlacement.apply, self.orderStore, applyTarget)
    if not ok or result ~= true then
        return false
    end
    local pos = self:getPlayerPosition()
    if pos ~= nil then
        self.deliveryAnchor = { pos[1], pos[2], pos[3] }
    end
    print(string.format("[FarmShopPhone][Delivery] Target refreshed: X=%.1f Z=%.1f",
        self.deliveryTarget[1], self.deliveryTarget[3]))
    return true
end

function FarmShopPhone:update(dt)
    -- Блокировщик проверяет, закрылся ли ShopMenu минуя changeScreen.
    if FarmShopPhoneInputBlocker ~= nil and FarmShopPhoneInputBlocker.update ~= nil then
        FarmShopPhoneInputBlocker:update(dt)
    end

    -- Обработка клавиши O (открыть/закрыть телефон) через edge detection.
    -- Не используем перехват PlayerInputComponent, чтобы не конфликтовать с движением игрока и мышью.
    local oPressed = Input.isKeyPressed(Input.KEY_o)
    if self.cachedOKey == nil then
        self.cachedOKey = tostring(Input.KEY_o)
    end
    local oKey = self.cachedOKey
    local oWasPressed = self.keyStates[oKey]
    self.keyStates[oKey] = oPressed
    if oPressed and not oWasPressed then
        self:openPhone()
    end

    if self.phoneOpen then
            self:updatePhoneInput(dt)
        end

        -- Ожидание завершения заказа: доказательство — реальное создание объекта,
    -- а не закрытие каталога и не фиксированный таймер.
    if self.orderActive and not self.orderSettled and g_gui ~= nil then
        if g_gui:getIsGuiVisible() then
            if self.catalogOpenedByUs then
                self.shopWasVisible = true
            end
        elseif self.shopWasVisible then
            if FarmShopPhone.purchaseConfirmed then
                self:finalizeOrderSuccess()
            elseif self.settleTimer <= 0 then
                print("[FarmShopPhone][Order] Catalog closed; waiting for purchase confirmation...")
                self.settleTimer = FarmShopPhone.SETTLE_TIMEOUT_MS
            end
        end
    end

    -- Отложенная проверка списания: если баланс не изменился мгновенно.
    local pendingCharge = FarmShopPhone.chargeVerifyPending
    if pendingCharge ~= nil then
        pendingCharge.remaining = pendingCharge.remaining - dt
        if pendingCharge.remaining <= 0 then
            local okBalance, balanceNow = pcall(function() return pendingCharge.farm:getBalance() end)
            local confirmed = false
            if okBalance then
                confirmed = math.abs((pendingCharge.before - balanceNow) - pendingCharge.amount) <= 0.01
            end
            if confirmed then
                print(string.format("[FarmShopPhone][Delivery] Списание %s подтверждено при отложенной проверке.",
                    tostring(pendingCharge.amount)))
                -- Тип платежа передаётся явно при списании: сравнение сумм ненадёжно
                -- (комиссия доставки может составить ровно CALL_FEE).
                local fee = pendingCharge.amount
                if g_currentMission.hud ~= nil then
                    if pendingCharge.kind == "call" and not FarmShopPhone.callFeeCharged then
                        FarmShopPhone.callFeeCharged = true
                        FarmShopPhone.orderBalanceBefore = FarmShopPhone:getCurrentFarmBalance()
                        g_currentMission.hud:addSideNotification(FSBaseMission.INGAME_NOTIFICATION_INFO,
                            string.format("%s: -%s", FarmShopPhone:getText("FSP_CALL_FEE"), g_i18n:formatMoney(fee, 0, false, true)),
                            nil, GuiSoundPlayer.SOUND_SAMPLES.NOTIFICATION)
                    elseif pendingCharge.kind == "delivery" and FarmShopPhone.evidenceSpent > 0 then
                        g_currentMission.hud:addSideNotification(FSBaseMission.INGAME_NOTIFICATION_INFO,
                            string.format("%s: -%s", FarmShopPhone:getText("FSP_DELIVERY_FEE"), g_i18n:formatMoney(fee, 0, false, true)),
                            nil, GuiSoundPlayer.SOUND_SAMPLES.NOTIFICATION)
                        FarmShopPhone.evidenceSpent = 0
                        FarmShopPhone.deliveryTotalCharges = 0
                        FarmShopPhone.deliveryFarmId = nil
                        FarmShopPhone.purchaseConfirmed = false
                        FarmShopPhone.pendingDelivery = false
                    end
                end
            else
                print(string.format("[FarmShopPhone][Delivery] ERROR: списание %s НЕ подтвердилось за 3 с — деньги не списались.",
                    tostring(pendingCharge.amount)))
                -- CRITICAL notification visible to player
                if g_currentMission ~= nil and g_currentMission.hud ~= nil then
                    g_currentMission.hud:addSideNotification(FSBaseMission.INGAME_NOTIFICATION_CRITICAL,
                        FarmShopPhone:getText("FSP_DELIVERY_FEE_FAILED") .. " — списание не подтвердилось",
                        nil, GuiSoundPlayer.SOUND_SAMPLES.ERROR)
                end
                if pendingCharge.onUnconfirmed ~= nil then
                    pcall(pendingCharge.onUnconfirmed)
                end
            end
            FarmShopPhone.chargeVerifyPending = nil
        end
    end

    if self.settleTimer > 0 and not self.orderSettled then
        self.settleTimer = self.settleTimer - dt
        if self.settleTimer <= 0 then
            self.settleTimer = 0
            if not FarmShopPhone.purchaseConfirmed then
                print("[FarmShopPhone][Order] No purchase confirmed: order cancelled.")
                self.restoreTimer = 0
                self:restoreSpawnPlaces()
                self:setOrderState(FarmShopPhone.ORDER_STATE.CANCELLED)
                self.orderSettled = true
                self.orderActive = false
                self.shopWasVisible = false
                if g_localPlayer ~= nil then
                    g_localPlayer.isControlEnabled = true
                end
            end
        end
    end

    -- Отложенный возврат мест спавна после появления объектов.
    self:processRestoreTimer(dt)

    -- Страховочный таймаут ожидания загрузок: не дождались — не заявляем успешную доставку.
    if self.pendingWaitTimer > 0 and not self.orderSettled and self:canSettleOrder() then
        self.pendingWaitTimer = self.pendingWaitTimer - dt
        if self.pendingWaitTimer <= 0 then
            self.pendingWaitTimer = 0
            self:settleDeliveryInconclusive()
        end
    end

    -- Периодическая проверка нужна только при открытом телефоне.
    -- При закрытом — список всё равно пересоздаётся в openPhone().
    if self.phoneOpen then
        self.storeAvailabilityTimer = self.storeAvailabilityTimer + dt
        if self.storeAvailabilityTimer > 5000 then
            self.storeAvailabilityTimer = 0
            self:verifyStoreAvailability()
        end
    else
        self.storeAvailabilityTimer = 0
    end
end

function FarmShopPhone:draw()
    self:drawPhone()
end

addModEventListener(FarmShopPhone)

