-- FarmShopPhoneOrders.lua — модуль FS25 Farm Shop Phone.
-- Использует общий объект FarmShopPhone, не создаёт своё состояние заказа.

--[=[
Файл: FarmShopPhoneOrders.lua
Назначение: связать игровые загрузки объектов, финансовые события и историю с активной
сессией заказа, а затем завершить её только по проверенным результатам.
Подсистема: учёт покупки/доставки. Shop начинает сессию; Finance списывает комиссии;
Placement обслуживает зоны; FarmShopPhone.lua хранит состояние и историю.
Игровые точки: BuyVehicleData.buy/setLoadingPlace для компактной зоны обычных покупок,
VehicleLoadingData.load и PlaceableLoadingData.load подтверждают создание объектов,
FarmStats.changeFinanceStats сообщает цену, GUI visibility определяет закрытие каталога.
Данные: orderToken, orderActive/orderSettled, storeItem/loadData, callback objects,
customParameters, финансовые типы, состояние очередей PalletSpawner и баланс фермы.
Выход: purchaseSnapshots/evidence*, order states/history entries, fee/refund notifications,
ожидание и восстановление spawn-зон. Модуль не формирует каталог и не создаёт товар вручную.
Компактный hook относится к BuyVehicleData; отдельный palletBuying путь обслуживает PalletSpawner.
]=]

-- Возвращает локализованную строку по ключу для UI/финансовых уведомлений.
local function getText(name)
    -- Возвращает локализованную строку по ключу; accessor оставлен в общем стиле модулей.
    return g_i18n:getText(name)
end

FarmShopPhone.PALLET_SPAWN_RESTORE_DELAY_MS = 1500

local deliveryUsedPlaces = {}
local deliveryUsedPlacesToken = nil
-- Общая таблица занятых мест для товаров одного заказа и токен её поколения; на новый
-- orderToken таблица сбрасывается, чтобы прошлый заказ не резервировал клетки.

local function callWithCompactDeliveryPlacement(superFunc, buyData, storePlaces, usedStorePlaces,
        callback, callbackTarget, callbackArguments)
    -- Временный адаптер подтверждённого BuyVehicleData.buy: delivery заказа получает одну
    -- точку игрока и штатный fit по реальным габаритам; остальные покупки проходят без изменений.
    -- Сохраняет/восстанавливает VehicleLoadingData.setLoadingPlace даже при Lua-ошибке.
    local mission = g_currentMission
    if FarmShopPhone.fulfillment ~= "delivery" or not FarmShopPhone.orderActive
            or FarmShopPhone.orderStore == nil or FarmShopPhone.orderStore.kind == "palletBuying"
            or mission == nil or mission.storeSpawnPlaces == nil
            or mission.storeSpawnPlaces[1] == nil or VehicleLoadingData == nil
            or VehicleLoadingData.setLoadingPlace == nil then
        return superFunc(buyData, storePlaces, usedStorePlaces,
            callback, callbackTarget, callbackArguments)
    end

    if deliveryUsedPlacesToken ~= FarmShopPhone.orderToken then
        deliveryUsedPlaces = {}
        deliveryUsedPlacesToken = FarmShopPhone.orderToken
    end

    -- BuyVehicleData.buy creates VehicleLoadingData and calls setLoadingPlace
    -- synchronously. Restrict only that purchase to the nearby area and use
    -- the native compact-fit mode; restore the engine method immediately after.
    local places = { mission.storeSpawnPlaces[1] }
    local originalSetLoadingPlace = VehicleLoadingData.setLoadingPlace
    VehicleLoadingData.setLoadingPlace = function(data, _places, _usedPlaces,
            spawnOffset, ignoreMinSpawnItemSize)
        if _places == places then
            local placed = originalSetLoadingPlace(data, places,
                deliveryUsedPlaces, 0, true)
            if placed and type(data.position) == "table" then
                local filename = data.storeItem ~= nil and data.storeItem.xmlFilename or "?"
                print(string.format(
                    "[FarmShopPhone][Placement] Purchase item packed: file=%s pos=(%.1f, %.1f, %.1f)",
                    tostring(filename), tonumber(data.position[1]) or 0,
                    tonumber(data.position[2]) or 0, tonumber(data.position[3]) or 0))
            end
            return placed
        end
        return originalSetLoadingPlace(data, _places, _usedPlaces,
            spawnOffset, ignoreMinSpawnItemSize)
    end

    local results = { pcall(superFunc, buyData, places, deliveryUsedPlaces,
        callback, callbackTarget, callbackArguments) }
    VehicleLoadingData.setLoadingPlace = originalSetLoadingPlace
    if not results[1] then
        error(results[2])
    end
    table.remove(results, 1)
    return unpack(results)
end

-- Один раз подписывает FarmStats.changeFinanceStats через appendedFunction. Сигнатура
-- callback может включать self; разбирает amount/statType и передаёт их handleFinanceStats.
-- Аргумент self; результата нет, при недоступном API выводит предупреждение.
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
        -- Callback события финансов: извлечь параметры обеих наблюдаемых форм сигнатуры;
        -- исходный FarmStats callback сохраняется appendedFunction.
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
    -- Возвращает ожидаемое количество загружаемых единиц: MIP wrapper=0,
    -- multipleItemPurchaseAmount>0 округляется вниз, обычная загрузка=1.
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

-- Регистрирует loadData с текущим orderToken ровно один раз и увеличивает pendingLoadCount.
-- nil игнорируется; expectedLoads получает ожидаемое количество для контроля частичных заказов.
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

-- Удаляет регистрацию loadData только при совпадении token; pendingLoadCount не опускается
-- ниже нуля. Возвращает true при снятой записи, иначе false.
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

-- Проверяет активность, catalogOpenedByUs, незавершённость заказа и закрытие GUI.
-- Возвращает bool; не меняет состояние и предотвращает раннее уведомление поверх магазина.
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

-- Переоткрывает каталог той же точки после покупки: игра закрывает ShopMenu
-- после каждой покупки паллет/trigger-товаров. Если покупки с момента открытия
-- не было, штатно завершает заказ. Плата за звонок уже списана при открытии
-- и повторно не взимается; доставка списывается только при финализации.
function FarmShopPhone:reopenCatalogAfterPurchase()
    if (self.pendingLoadCount or 0) > 0 or self.deliveryFailure ~= nil then
        return false
    end
    self.shopWasVisible = false
    if self.orderStore ~= nil then
        local ok, opened = pcall(function() return self:openStoreInterface(self.orderStore) end)
        if ok and opened then
            self.lastCatalogEvidence = self.evidenceObjects or 0
            print("[FarmShopPhone][Order] Catalog reopened after purchase.")
            return true
        end
    end
    self:finalizeOrderSuccess()
    return false
end

-- После callback загрузки завершает накопленную ошибку либо запускает финализацию,
-- когда все loads учтены, покупка подтверждена и каталог закрыт. Результата нет.
function FarmShopPhone:onPendingLoadFinished()
    -- Неудача размещения и все загрузки завершены: безопасно завершаем заказ ошибкой.
    if self.deliveryFailure ~= nil and self.orderActive and not self.orderSettled
            and (self.pendingLoadCount or 0) <= 0 then
        self:settleDeliveryFailure()
        return
    end

    -- Покупка подтверждена, загрузок больше нет: если с момента открытия были
    -- покупки, переоткрываем каталог для продолжения того же заказа; иначе
    -- завершаем заказ только после закрытия каталога (чтобы уведомления не шли поверх него).
    if FarmShopPhone.purchaseConfirmed and self.orderActive and not self.orderSettled
            and (self.pendingLoadCount or 0) <= 0 and self.deliveryFailure == nil
            and self:canSettleOrder() then
        if (self.evidenceObjects or 0) > (self.lastCatalogEvidence or 0) then
            self:reopenCatalogAfterPurchase()
        else
            self:finalizeOrderSuccess()
        end
    end
end

-- Идемпотентно устанавливает hooks BuyVehicleData.buy, VehicleLoadingData.load и
-- PlaceableLoadingData.load. Фактическое создание объекта подтверждает покупку; финансы
-- служат только учётом цены. Требует Utils.overwrittenFunction; результата нет.
function FarmShopPhone:installPurchaseHooks()
    if self.purchaseHooksInstalled then
        return
    end
    if Utils == nil or Utils.overwrittenFunction == nil then
        print("[FarmShopPhone] WARNING: Utils.overwrittenFunction is unavailable; purchase confirmation is disabled.")
        return
    end
    self.purchaseHooksInstalled = true

    -- BuyVehicleData.buy is the confirmed shop-purchase path. Its preview UI
    -- does not call buy(), so previews remain at their original screen anchor.
    if BuyVehicleData ~= nil and BuyVehicleData.buy ~= nil then
        BuyVehicleData.buy = Utils.overwrittenFunction(BuyVehicleData.buy,
                function(buyData, superFunc, storePlaces, usedStorePlaces,
                        callback, callbackTarget, callbackArguments)
            -- Callback покупки: временно ограничивает загрузку одной зоной только для delivery.
            return callWithCompactDeliveryPlacement(superFunc, buyData,
                storePlaces, usedStorePlaces, callback, callbackTarget, callbackArguments)
        end)
        print("[FarmShopPhone][Placement] Hook installed: BuyVehicleData.buy")
    end

    -- Транспорт и паллеты (паллеты тоже загружаются через VehicleLoadingData).
    if VehicleLoadingData ~= nil and VehicleLoadingData.load ~= nil
            and VehicleLoadingState ~= nil and VehicleLoadingState.OK ~= nil then
        local vehicleOkState = VehicleLoadingState.OK
        VehicleLoadingData.load = Utils.overwrittenFunction(VehicleLoadingData.load,
                function(loadData, superFunc, callback, callbackTarget, callbackArguments)
            -- Wrapper VehicleLoadingData.load: фиксирует token/pending и оборачивает async callback.
            -- Связываем операцию загрузки с заказом, активным на момент её старта.
            local belongsToOrder = false
            local loadToken = FarmShopPhone.orderToken
            if FarmShopPhone.orderActive and not FarmShopPhone.orderSettled then
                FarmShopPhone:registerPendingLoad(loadData)
                belongsToOrder = true
            end

            local wrapped = function(cbTarget, objects, loadingState, cbArgs)
                -- Async callback: регистрирует созданные объекты только при OK, вызывает
                -- исходный callback и снимает pending даже если объектный обработчик ошибся.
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
            -- Wrapper PlaceableLoadingData.load: та же привязка к заказу для строений/производств.
            local belongsToOrder = false
            local loadToken = FarmShopPhone.orderToken
            if FarmShopPhone.orderActive and not FarmShopPhone.orderSettled then
                FarmShopPhone:registerPendingLoad(loadData)
                belongsToOrder = true
            end

            local wrapped = function(cbTarget, result, loadingState, cbArgs)
                -- Async callback: приводит одиночный/списочный placeable к массиву,
                -- передаёт результат заказу и затем завершает pending load.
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

end

-- Классифицирует basename входной строки как bigbag/pallet/bag/piece. Путь каталога
-- намеренно исключён; неизвестный предмет считается piece. Возвращает строку категории.
local function detectPackageFromText(value)
    local lower = string.lower(tostring(value or ""))
    -- Только имя файла: каталог "objects/pallets/" не должен превращать мешок в паллету.
    lower = string.match(lower, "([^/]+)$") or lower
    if lower:find("bigbag", 1, true) ~= nil then return "bigbag" end
    if lower:find("pallet", 1, true) ~= nil then return "pallet" end
    if lower:find("sack", 1, true) ~= nil or lower:find("bag", 1, true) ~= nil then return "bag" end
    return "piece"
end

-- Классифицирует объект по typeName/configFileName, если имя файла не дало тип упаковки.
local function detectPackageType(object)
    -- По typeName/configFileName игрового объекта определяет тип упаковки через общий parser.
    -- Собирает typeName и configFileName игрового объекта и делегирует классификацию;
    -- возвращает категорию упаковки, используется при недостаточном имени файла.
    local text = tostring(object ~= nil and object.typeName or "")
        .. " " .. tostring(object ~= nil and object.configFileName or "")
    return detectPackageFromText(text)
end

-- Читает multipleItemPurchaseAmount из configurations/boughtConfigurations; возвращает
-- положительное целое или nil, если параметр не задан/невалиден.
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

-- Normalizes the selected StoreItem identity; quantity aggregation does not depend
-- on pallet, bag, crate, or other packaging names.
local function getStoreItemKey(name)
    if name == nil then return nil end
    local key = string.lower(tostring(name))
    key = key:gsub("^%s+", ""):gsub("%s+$", "")
    return key ~= "" and key or nil
end

--- Вызывается при фактическом создании объектов в рамках активного заказа.
-- Не завершает заказ сразу: в одном открытом каталоге игрок может купить
-- несколько позиций, поэтому доказательства накапливаются до закрытия каталога.
function FarmShopPhone:onOrderObjectsCreated(objects, loadData)
    -- Учёт подтверждённого создания. objects — список созданных игровых объектов,
    -- loadData — источник/configuration/customParameters. Извлекает имя/количество/упаковку,
    -- связывает объекты с финансовым snapshot, дедуплицирует парные загрузки техники и
    -- стандартных паллет, но оставляет каждый мешок/PalletSpawner-палету отдельной единицей.
    -- Накопленные evidence/deliveredLoads и purchaseConfirmed читаются финализатором/историей.
    if not self.orderActive or self.orderSettled then
        return
    end

    local quantity = getLoadQuantity(loadData)
    local sourceFile = loadData ~= nil and loadData.storeItem ~= nil
        and loadData.storeItem.xmlFilename or nil
    local storeName = loadData ~= nil and loadData.storeItem ~= nil
        and (loadData.storeItem.name or loadData.storeItem.title) or nil
    local storeItemKey = getStoreItemKey(storeName)
    local params = loadData ~= nil and loadData.customParameters or nil
    local palletSpawnerLoad = params ~= nil and params.spawnEmpty == true
    print(string.format("[FarmShopPhone][Purchase] Load data: file=%s qty=%s spawnEmpty=%s",
        tostring(sourceFile), tostring(quantity), tostring(params ~= nil and params.spawnEmpty)))

    local lowerFile = string.lower(tostring(sourceFile or ""))
    if quantity ~= nil and storeItemKey ~= nil then
        -- multipleItemPurchaseAmount is the quantity selected in the shop UI.
        -- Use the StoreItem identity and this transaction's snapshot as the source of truth.
        self.purchaseSnapshots = self.purchaseSnapshots or {}
        local snap = nil
        for i = #self.purchaseSnapshots, 1, -1 do
            if not self.purchaseSnapshots[i].closed then
                snap = self.purchaseSnapshots[i]
                break
            end
        end
        if snap == nil then
            snap = self:attachPurchaseObjects({}, 0)
        end
        snap.storeQuantities = snap.storeQuantities or {}
        local shopQuantity = math.max(snap.storeQuantities[storeItemKey] or 0, quantity)
        snap.storeQuantities[storeItemKey] = shopQuantity

        local baseItem = nil
        local duplicates = {}
        local previousCount = 0
        for _, item in ipairs(snap.items or {}) do
            local key = item.storeItemKey or getStoreItemKey(item.name)
            if key == storeItemKey then
                if baseItem == nil then baseItem = item
                else duplicates[#duplicates + 1] = item end
                previousCount = previousCount + (tonumber(item.count) or 1)
            end
        end
        for _, duplicate in ipairs(duplicates) do
            for i = #snap.items, 1, -1 do
                if snap.items[i] == duplicate then
                    table.remove(snap.items, i)
                    break
                end
            end
            for i = #(self.evidenceItems or {}), 1, -1 do
                if self.evidenceItems[i] == duplicate then
                    table.remove(self.evidenceItems, i)
                    break
                end
            end
        end
        if baseItem == nil then
            baseItem = {
                name = storeName,
                package = self.orderStore ~= nil and self.orderStore.kind == "palletBuying"
                    and "piece" or detectPackageFromText(sourceFile),
                count = shopQuantity,
                sourceFile = sourceFile,
                storeItemKey = storeItemKey,
                quantityFromConfig = true
            }
            table.insert(snap.items, baseItem)
            self.evidenceItems = self.evidenceItems or {}
            table.insert(self.evidenceItems, baseItem)
        else
            baseItem.count = shopQuantity
            baseItem.storeItemKey = storeItemKey
            baseItem.quantityFromConfig = true
        end
        snap.objectsCount = math.max(0, (tonumber(snap.objectsCount) or 0)
            - previousCount + shopQuantity)
        print(string.format(
            "[FarmShopPhone][Purchase] Store quantity applied: item=%s count=%d",
            tostring(storeName), shopQuantity))
        return
    end
    local count = 0
    local batchItems = {}
    local itemAdded = false
    for _, object in ipairs(objects) do
        if object ~= nil then
            count = count + 1
            if self.fulfillment == "delivery" and object.rootNode ~= nil then
                local positionOk, x, y, z = pcall(getWorldTranslation, object.rootNode)
                if positionOk then
                    print(string.format(
                        "[FarmShopPhone][Placement] Created delivery object: file=%s pos=(%.1f, %.1f, %.1f)",
                        tostring(sourceFile), x, y, z))
                end
            end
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
                                if palletSpawnerLoad then
                                    package = "pallet"
                                end
                                if package == "piece" then
                                    package = detectPackageType(object)
                                end
                                -- История: покупки на паллетных станциях учитываются в штуках;
                                -- стандартный магазин (trigger/vehicleBuying) не затрагивается;
                                -- внутренняя классификация для дедупликации/подсчёта не меняется.
                                local historyPackage = package
                                if self.orderStore ~= nil and self.orderStore.kind == "palletBuying" then
                                    historyPackage = "piece"
                                end
                                -- Движок может загружать один файл несколько раз (паллеты, техника).
                                -- Мешки без MIP — реальные отдельные единицы, их не схлопываем.
                                -- В обычном магазине base+load идут парой для одной паллеты;
                                -- PalletSpawner (spawnEmpty=true) выдаёт отдельную загрузку на паллету.
                                -- Только "piece" (база+груз техники) схлопываем как 1 объект.
                                local duplicate = false
                                local existingList = batchItems
                                self.purchaseSnapshots = self.purchaseSnapshots or {}
                                local openSnap = self.purchaseSnapshots[#self.purchaseSnapshots]
                                if openSnap ~= nil and not openSnap.closed then
                                    existingList = openSnap.items or {}
                                end
                                local shopQuantity = openSnap ~= nil
                                    and openSnap.storeQuantities ~= nil and storeItemKey ~= nil
                                    and openSnap.storeQuantities[storeItemKey] or nil
                                if shopQuantity ~= nil and not palletSpawnerLoad then
                                    local existing = nil
                                    for _, candidate in ipairs(existingList) do
                                        if (candidate.storeItemKey or getStoreItemKey(candidate.name)) == storeItemKey then
                                            existing = candidate
                                            break
                                        end
                                    end
                                    if existing ~= nil then
                                        existing.count = shopQuantity
                                        existing.quantityFromConfig = true
                                        duplicate = true
                                    else
                                        local item = {
                                            name = itemName, package = historyPackage,
                                            count = shopQuantity, sourceFile = sourceFile,
                                            storeItemKey = storeItemKey,
                                            quantityFromConfig = true
                                        }
                                        self.evidenceItems = self.evidenceItems or {}
                                        table.insert(self.evidenceItems, item)
                                        table.insert(batchItems, item)
                                        itemAdded = true
                                        duplicate = true
                                    end
                                end
                                if not duplicate and package == "piece" then
                                    -- Техника: base+load = 1 техника, дедуплицируем по sourceFile
                                    for _, existing in ipairs(existingList) do
                                        if existing.name == itemName
                                                and tostring(existing.sourceFile) == tostring(sourceFile) then
                                            duplicate = true
                                            break
                                        end
                                    end
                                elseif not duplicate and package == "pallet" then
                                    for _, existing in ipairs(existingList) do
                                        if duplicate then break end
                                        if existing.name == itemName
                                                and tostring(existing.sourceFile) == tostring(sourceFile)
                                                and existing.package == "pallet" then
                                            if quantity ~= nil then
                                                existing.count = math.max(
                                                    tonumber(existing.count) or 0, quantity)
                                                existing.quantityFromConfig = true
                                                if not palletSpawnerLoad then
                                                    existing.standardPalletLoadCount = quantity * 2
                                                end
                                            elseif not existing.quantityFromConfig then
                                                if palletSpawnerLoad then
                                                    existing.count = (tonumber(existing.count) or 0) + 1
                                                else
                                                    existing.standardPalletLoadCount =
                                                        (tonumber(existing.standardPalletLoadCount) or 1) + 1
                                                    existing.count = math.floor(
                                                        (existing.standardPalletLoadCount + 1) / 2)
                                                end
                                            end
                                            duplicate = true
                                            break
                                        end
                                    end
                                end
                                -- Мешки (bag) и прочие: не дедуплицируем, каждый объект = отдельная единица
                                if not duplicate then
                                    local item = {
                                        name = itemName, package = historyPackage,
                                        count = quantity or 1,
                                        sourceFile = sourceFile,
                                        storeItemKey = storeItemKey
                                    }
                                    if package == "pallet" and quantity ~= nil then
                                        item.quantityFromConfig = true
                                        if not palletSpawnerLoad then
                                            item.standardPalletLoadCount = quantity * 2
                                        end
                                    elseif package == "pallet" and not palletSpawnerLoad then
                                        item.standardPalletLoadCount = 1
                                    end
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
        if FarmShopPhonePlacement ~= nil
                and FarmShopPhonePlacement.getKind() == "palletBuying" then
            self.restoreTimer = FarmShopPhone.PALLET_SPAWN_RESTORE_DELAY_MS
        end
    end
end

-- Выдерживает безопасное окно после закрытия каталога, ожидает VehicleLoadingData и
-- очередь PalletSpawner, затем восстанавливает исходные spawn areas. dt в миллисекундах;
-- активный GUI и незавершённые очереди сбрасывают/перезапускают таймер.
function FarmShopPhone:processPalletSpawnRestore(dt)
    if self.restoreTimer == nil or self.restoreTimer <= 0 then
        return
    end
    if self.orderActive and g_gui ~= nil and g_gui.getIsGuiVisible ~= nil
            and g_gui:getIsGuiVisible() then
        return
    end
    if (self.pendingLoadCount or 0) > 0
            or (FarmShopPhonePlacement ~= nil
                and FarmShopPhonePlacement.hasPendingPalletSpawns()) then
        self.restoreTimer = FarmShopPhone.PALLET_SPAWN_RESTORE_DELAY_MS
        return
    end
    self.restoreTimer = self.restoreTimer - dt
    if self.restoreTimer <= 0 then
        self.restoreTimer = 0
        if FarmShopPhonePlacement ~= nil then
            FarmShopPhonePlacement.restore()
        end
    end
end

-- Финализирует сессию после закрытия каталога и всех загрузок: определяет цену, списывает
-- delivery fee, нормализует snapshot в history и очищает order evidence.
function FarmShopPhone:finalizeOrderSuccess()
    -- Финализирует успешную сессию только после закрытия каталога и всех async loads.
    -- При placement failure вызывает failure path; иначе получает цену из event/balance delta,
    -- списывает delivery fee, строит нормализованные history entries и очищает evidence.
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

-- Страховочный таймаут: если покупка подтверждалась, но loads не закончились,
-- устанавливает loads_timeout и завершает заказ как ошибку, не заявляя успех.
function FarmShopPhone:settleDeliveryInconclusive()
    if self.orderSettled or not FarmShopPhone.purchaseConfirmed then
        return
    end

    print("[FarmShopPhone][Delivery] Не удалось дождаться завершения загрузок — заказ закрыт как ошибочный.")
    self.deliveryFailure = self.deliveryFailure or "loads_timeout"
    self:settleDeliveryFailure()
end

-- Обрабатывает отказ размещения: при частично созданных товарах ждёт итогового расчёта,
-- при ещё активных loads ждёт callback, иначе немедленно завершает неудачу.
-- reason сохраняется для диагностики; повторную покупку не инициирует.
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

-- Закрывает ошибочную/частичную доставку, уведомляет игрока, пропорционально возвращает
-- оплату за недоставленные единицы (если можно определить farmId) и сохраняет историю.
-- Изменяет orderSettled/orderActive/evidence/partial counters; двойной refund блокирует флаг.
function FarmShopPhone:settleDeliveryFailure()
    if self.orderSettled or self.deliveryFailure == nil then
        return
    end

    self:setOrderState(FarmShopPhone.ORDER_STATE.DELIVERY_FAILED)
    self:notifyDeliveryError(self.deliveryPartial and "FSP_DELIVERY_PARTIAL" or "FSP_DELIVERY_FAILED")

    -- Повторную покупку не создаём, плату за доставку не списываем.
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

-- Фильтрует финансовые события и копит только подтверждённые категории расходов текущего
-- заказа; на delivery их сумма становится базой комиссии. Не подтверждает факт покупки.
function FarmShopPhone:handleFinanceStats(amount, statType)
    -- Учитывает только отрицательные расходы активного заказа и типы из PURCHASE_STAT_TYPES.
    -- Исключает animal screen для statType=other; создаёт snapshot и копит delivery base,
    -- но само финансовое событие не считается подтверждением созданного товара.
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

-- Пересчитывает deliveryTarget и повторно применяет Placement для текущего игрока.
-- Возвращает false при неверном режиме/API/ошибке или true при успехе; обновляет deliveryAnchor.
function FarmShopPhone:refreshDeliveryPlacement()
    if self.fulfillment ~= "delivery" or self.orderStore == nil or FarmShopPhonePlacement == nil then
        return false
    end
    if not self:prepareDeliveryTarget(self.orderStore,
            self.deliverySize or FarmShopPhone.DELIVERY_SAFETY.defaultSize) then
        return false
    end
    local ok, result = pcall(FarmShopPhonePlacement.apply, self.orderStore, self.deliveryTarget)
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

-- Покадрово ведёт input blocker, GUI session, подтверждения, отложенные проверки баланса,
-- таймауты ожиданий, доступность магазинов и восстановление зон. dt — игровые миллисекунды.
function FarmShopPhone:update(dt)
    -- Кадровый координатор модуля: обновляет блокировщик, клавишу O и ввод; отслеживает
    -- открытие/закрытие каталога, проверяет отложенные балансы, settle/load таймауты,
    -- доступность магазинов и restoreTimer паллетного спавнера. dt — миллисекунды.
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
                if (self.evidenceObjects or 0) > (self.lastCatalogEvidence or 0) then
                    self:reopenCatalogAfterPurchase()
                else
                    self:finalizeOrderSuccess()
                end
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
    self:processPalletSpawnRestore(dt)
end

-- Listener draw entrypoint; делегирует отрисовку UI-модулю drawPhone().
function FarmShopPhone:draw()
    -- Точка входа listener draw; делегирует визуальную работу FarmShopPhoneUI:drawPhone().
    -- Возврата нет, модель данных не меняется.
    self:drawPhone()
end

addModEventListener(FarmShopPhone)

