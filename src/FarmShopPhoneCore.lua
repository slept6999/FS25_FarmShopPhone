--[=[
Файл: FarmShopPhoneCore.lua
Назначение: общие операции жизненного цикла заказа и безопасная очистка временного состояния.
Подсистема: ядро заказа; связывает UI/магазин с доставкой, размещением и уведомлениями.
Состав: перевод автомата состояний, сброс контекста, фиксация позиции звонка,
диагностика проверок, игровые уведомления и безопасный запрос высоты рельефа.
Зависимости: FarmShopPhone.lua создаёт таблицу FarmShopPhone, константы и состояние;
FarmShopPhonePlacement.lua предоставляет restore(); UI и Orders вызывают методы этого файла.
Игровые API: g_i18n:getText, FSBaseMission notification type, HUD:addSideNotification,
GuiSoundPlayer, getTerrainHeightAtWorldPos и terrainRootNode.
Входящие данные: состояние FarmShopPhone, идентификатор строки локализации,
позиция игрока, координаты мира и причина завершения заказа.
Исходящие данные: изменённое состояние заказа, bool/error status, уведомление HUD
или высота рельефа; внешние системы сами решают дальнейший переход.
Общее состояние: FarmShopPhone.orderState/orderActive, evidence*, pendingLoads,
deliveryTarget, deliverySize, orderStoreName и chargeVerifyPending.
Выполнение: функции вызываются из обработчиков UI, загрузки миссии, Order update
и процедур завершения/отмены; файл сам не регистрирует игровые события.
]=]

-- Возвращает локализованную строку по ключу name через игровой i18n manager.
local function getText(name)
    -- Назначение: запросить локализованную строку по ключу, сохраняя короткий
    -- вызов внутри ядра. Параметр name — строковый ключ из lang_*.xml; результат
    -- возвращается без преобразования. Побочных эффектов, кроме обращения к i18n, нет.
    return g_i18n:getText(name)
end

-- Назначение: перевести автомат заказа в state и записать фактический переход в лог.
-- Параметры: self — общее состояние FarmShopPhone; state — новое значение из ORDER_STATE.
-- Результат: ничего. Повторная установка того же состояния ничего не меняет и не логируется.
-- Связи: вызывается магазином/UI/Order lifecycle; читает и меняет orderState.
function FarmShopPhone:setOrderState(state)
    if FarmShopPhone.orderState == state then
        return
    end
    print(string.format("[FarmShopPhone][Order] State: %s -> %s", FarmShopPhone.orderState, state))
    FarmShopPhone.orderState = state
end

-- Назначение: сбросить временные поля текущего заказа к исходным значениям перед
-- новым заказом или после его завершения. self — FarmShopPhone; аргументов нет.
-- Результат: ничего. Очищаются pending-загрузки, начисления, ошибки, позиция и ссылки;
-- игровые объекты и постоянная история покупок не удаляются. Повторные присваивания
-- некоторых полей сохранены как часть исходной логики и отдельно отмечены в отчёте.
function FarmShopPhone:resetOrderContext()
    FarmShopPhone.orderState = FarmShopPhone.ORDER_STATE.IDLE
    FarmShopPhone.purchaseConfirmed = false
    FarmShopPhone.pendingDelivery = false
    self.orderActive = false
    self.shopWasVisible = false
    self.catalogOpenedByUs = false
    self.orderSettled = true
    self.settleTimer = 0
    self.evidenceObjects = 0
    self.evidenceItems = {}
    self.evidenceSpent = 0
    self.purchaseSnapshots = {}
    self.lastPurchaseBalance = nil
    self.pendingLoads = {}
    self.pendingLoadCount = 0
    self.expectedLoads = {}
    self.deliveredLoads = {}
    self.mipQuantitiesBySource = {}
    self.refundIssued = false
    self.partialOrdered = nil
    self.partialDelivered = nil
    self.expectedLoads = {}
    self.deliveredLoads = {}
    self.refundIssued = false
    self.partialOrdered = nil
    self.partialDelivered = nil
    self.expectedLoads = {}
    self.deliveredLoads = {}
    self.refundIssued = false
    self.partialOrdered = nil
    self.partialDelivered = nil
    self.pendingWaitTimer = 0
    self.callFeeCharged = false
    self.callFeeAmount = 0
    self.deliveryFailure = nil
    self.deliveryPartial = false
    FarmShopPhone.deliveryTotalCharges = 0
    FarmShopPhone.deliveryFarmId = nil
    self.callPosition = nil
    self.deliveryTarget = nil
    self.deliverySize = nil
    self.orderStoreName = nil
    self.debugPlayerBefore = nil
    FarmShopPhone.chargeVerifyPending = nil
end

-- Назначение: завершить очистку временного состояния на выгрузке миссии.
-- Параметры: self — FarmShopPhone. Результат: ничего. Сбрасывает заказ,
-- восстанавливает перехваченные зоны PalletSpawner и закрывает телефон; вызывается
-- из жизненного цикла миссии, не удаляет сохранённую историю.
function FarmShopPhone:cleanupDeliveryContext()
    self:resetOrderContext()
    if FarmShopPhonePlacement ~= nil then
        FarmShopPhonePlacement.restore()
    end
    FarmShopPhone.deliveryTotalCharges = 0
    FarmShopPhone.deliveryFarmId = nil
    self.phoneOpen = false
    print("[FarmShopPhone] Delivery context cleaned up on mission unload.")
end

-- Сохраняет позицию игрока в callPosition; true при успехе и false при недоступном игроке.
function FarmShopPhone:captureCallPosition()
    -- Назначение: зафиксировать мировую позицию игрока на момент начала заказа.
    -- Параметры: self — FarmShopPhone; результат bool: true при доступном игроке,
    -- иначе false и лог. Позиция записывается в self.callPosition через getPlayerPosition().
    self.callPosition = FarmShopPhone:getPlayerPosition()
    if self.callPosition == nil then
        print("[FarmShopPhone] Cannot capture the order position: local player is unavailable.")
        return false
    end
    return true
end

-- Назначение: условно записать диагностическое сообщение проверки доставки.
-- Параметры: self и message (любое значение, приводимое к строке). Результат: нет.
-- Печатает только при FarmShopPhone.DELIVERY_SAFETY.debug; данные заказа не меняет.
function FarmShopPhone:logValidation(message)
    if FarmShopPhone.DELIVERY_SAFETY.debug then
        print("[FarmShopPhone][DeliveryValidation] " .. tostring(message))
    end
end

-- Назначение: показать игроку локализованную причину ошибки доставки.
-- Параметры: self и key — ключ перевода. Результат: нет; при отсутствии миссии/HUD
-- тихо завершает работу, иначе вызывает HUD:addSideNotification.
function FarmShopPhone:notifyDeliveryError(key)
    if g_currentMission == nil or g_currentMission.hud == nil then
        return
    end

    g_currentMission.hud:addSideNotification(FSBaseMission.INGAME_NOTIFICATION_INFO,
        FarmShopPhone:getText(key), nil, GuiSoundPlayer.SOUND_SAMPLES.NOTIFICATION)
end

-- Назначение: безопасно получить высоту terrain для координаты x/z доставки.
-- Параметры: x,z — числа в мировых координатах. Результат: число высоты либо nil,
-- если terrain node отсутствует, вызов API завершился ошибкой или вернул sentinel ниже -1000.
-- Сначала выбирает mission.terrainRootNode, затем g_terrainNode; API защищён pcall.
function FarmShopPhone.deliveryTerrainHeight(x, z)
    local node = g_currentMission ~= nil and g_currentMission.terrainRootNode or g_terrainNode
    if node == nil then
        return nil
    end

    local ok, height = pcall(getTerrainHeightAtWorldPos, node, x, 0, z)
    if not ok or height == nil or height < -1000 then
        return nil
    end

    return height
end

