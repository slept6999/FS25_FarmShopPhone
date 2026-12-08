-------------------------------------------------------------------------------
-- FarmShopPhone - фермерский телефон для FS25 (Farm Shop Phone for FS25)
--
-- Назначение: через телефонный оверлей звонить на торговые точки карты,
-- открывать стандартный каталог магазина, выбирать самовывоз или разовую
-- доставку и получать покупку в выбранном месте.
--
-- Архитектура:
--   1. discoverStores()   - многоступенчатое обнаружение торговых точек:
--      placeableSystem.placeables, mapHotspots типа SHOP и ShopTrigger.
--      Дедупликация по ссылке на объект, а не по названию/координатам. Точки
--      приёма сыпучих товаров, животные и собственные мастерские
--      отфильтровываются по специализациям.
--   2. drawPhone()        - отрисовывает оверлей со списком поставщиков, способом
--      получения и кнопкой вызова; состояния normal/hover/pressed/selected/
--      disabled/focused.
--   3. openShop()         - открывает штатный activatable vehicle/pallet buying
--      interface или ShopMenu для стандартного ShopTrigger. Точка без доступного
--      интерфейса не открывается: заказ отменяется, чужой ShopMenu не подбирается.
--   4. Машина состояний заказа (ORDER_STATE): переходы только по подтверждённым
--      событиям; факт покупки фиксируется реальным созданием объекта
--      (VehicleLoadingData/PlaceableLoadingData), а не закрытием каталога.
--      Финансовые события используются только для расчёта платы за доставку.
--   5. Доставка            - зона вычисляется по позиции персонажа и yaw камеры.
--      Стандартная покупка перенаправляет primary storeSpawnPlaces; отдельный
--      palletBuying переносит родные зоны станции и per-fillType списки. Игровые
--      loading APIs/PalletSpawner создают и размещают товары. Заказ
--      завершается успехом только после завершения ВСЕХ его загрузок; плата
--      2.5% списывается при успешном завершении; при выгрузке карты
--      отложенные платежи не создаются.
--
-- Ограничения: каталог остаётся общим (ассортимент не фильтруется по точке);
-- размещение подтверждается реальным созданием объекта через хуки
-- VehicleLoadingData/PlaceableLoadingData; только одиночная игра.
-------------------------------------------------------------------------------

--[=[
Подробная карта главного модуля FarmShopPhone.
Назначение: создать singleton-состояние, тарифы, UI layout и историю; реализовать
жизненный цикл миссии/телефона, геометрию экрана, подтверждение/нормализацию чека
и сериализацию истории. Другие файлы FarmShopPhone*.lua расширяют эту таблицу.
Порядок загрузки задан modDesc.xml: этот файл первый, затем Services, Core, Stores,
Placement, Shop, Delivery, Finance, Orders, UI, Input и InputBlocker. В конце таблица
регистрируется как addModEventListener; loadMap/deleteMap — точки жизни миссии.
Связи подсистем: Stores наполняет stores; Shop выбирает и открывает исходный GUI;
Delivery/Placement готовят зоны; Orders/Finance создают snapshots и evidence;
UI/Input читают layout/history и управляют телефоном.
Игровые API: addModEventListener, ShopTrigger.new, g_currentMission/g_gui,
savegame XML functions, FSBaseMission.saveSavegame. Hooks на покупки/финансы
находятся в Orders.lua; render/Overlay API находятся в UI.lua.
Состояние разделено на: конфигурацию и ORDER_STATE; stores/selection/fulfillment;
orderToken и подтверждения/ожидания; UI focus/scroll/cache; snapshots/evidence;
purchaseHistory и month-collapse/scroll cache. Комментарии около групп описывают поля.
Вход: mission lifecycle, пользовательские действия и события загрузки/финансов.
Выход: вызовы соседних модулей, сохранение purchase_history.xml только при Save Game,
исторические записи и UI state. Мод не реализует каталог или ручное создание товаров.
Только одиночная игра; покупки происходят через оригинальный магазинный интерфейс.
]=]

FarmShopPhone = {}


-- Перечень строковых состояний автомата заказа; соседние модули сравнивают эти значения
-- и меняют их через setOrderState(). Отдельные статусы отражают выбор, открытие каталога,
-- подтверждение создания товара, результат доставки и отмену.
FarmShopPhone.ORDER_STATE = {
    IDLE                = "IDLE",
    SHOP_SELECTED       = "SHOP_SELECTED",
    FULFILLMENT_SELECTED= "FULFILLMENT_SELECTED",
    SHOP_OPENING        = "SHOP_OPENING",
    SHOP_OPEN           = "SHOP_OPEN",
    PURCHASE_PENDING    = "PURCHASE_PENDING",
    PURCHASE_CONFIRMED  = "PURCHASE_CONFIRMED",
    DELIVERY_PENDING    = "DELIVERY_PENDING",
    DELIVERY_COMPLETED  = "DELIVERY_COMPLETED",
    DELIVERY_FAILED     = "DELIVERY_FAILED",
    CANCELLED           = "CANCELLED",
    COMPLETED           = "COMPLETED"
}
FarmShopPhone.orderState = FarmShopPhone.ORDER_STATE.IDLE
-- Поколение/ID заказа; асинхронные callbacks сохраняют значение запуска и игнорируют
-- события, пришедшие после перехода на следующий orderToken.
FarmShopPhone.orderToken = 0

-- UX-конфигурация. Все временные значения заданы в миллисекундах игрового времени,
-- цветовые массивы — RGBA; history clear hold определяется Input.lua.
-- Окно подтверждения очистки истории покупок (мс игрового времени).
FarmShopPhone.HISTORY_CLEAR_CONFIRM_MS = 3000
FarmShopPhone.HISTORY_CLEAR_HOLD_MS = 1500
FarmShopPhone.HISTORY_CLEAR_HINT_MS = 3000
-- Один и тот же красный для обеих кнопок футера истории.
FarmShopPhone.HISTORY_BUTTON_RED = { 0.86, 0.16, 0.13, 1 }
FarmShopPhone.HISTORY_BUTTON_RED_HOVER = { 0.98, 0.22, 0.18, 1 }
FarmShopPhone.HISTORY_BUTTON_RED_PRESSED = { 0.98, 0.22, 0.18, 1 }

FarmShopPhone.SETTLE_TIMEOUT_MS = 4000     -- окно ожидания реального создания объекта после закрытия каталога

-- Shared financial/order state: финансовые callbacks добавляют сумму, purchase callbacks
-- подтверждают объекты, а Orders финализирует сессию. Hook booleans предотвращают повторную регистрацию.
FarmShopPhone.purchaseConfirmed = false
FarmShopPhone.pendingDelivery = false
FarmShopPhone.deliveryTotalCharges = 0
FarmShopPhone.deliveryFarmId = nil
FarmShopPhone.deliveryRate = 0.025
FarmShopPhone.deliveryMinCharge = 100
FarmShopPhone.deliveryMaxCharge = 5000
FarmShopPhone.financeHookInstalled = false
FarmShopPhone.purchaseHooksInstalled = false

-- Центральные параметры геометрии/ограничений доставки; defaultSize передаётся подготовителю,
-- debug включает диагностические логи, пороги читают safety-checks.
FarmShopPhone.DELIVERY_SAFETY = {
    debug = false,
    defaultSize = { width = 2.5, length = 3.0, height = 2.0 },
    radii = { 0, 3, 6, 10, 15, 20 },
    directions = 12,
    maxSlopeDeg = 8.0,
    preferredSlopeDeg = 3.0,
    maxHeightDiff = 0.8,
    minPlayerClearance = 2.0,
    maxScoreDistance = 20.0
}


-- Имя мода, под которым загружен скрипт (необходимо для g_currentModName).
FarmShopPhone.MOD_DIRECTORY = g_currentModDirectory or ''


-- Перехват устанавливается до загрузки карты: ShopTrigger создаются раньше loadMap().
-- overwrittenFunction сохраняет цепочку совместимости с другими модами.
if ShopTrigger ~= nil and ShopTrigger.new ~= nil and Utils ~= nil
        and Utils.overwrittenFunction ~= nil
        and not FarmShopPhone.shopTriggerInterceptorInstalled then
    FarmShopPhone.shopTriggerInterceptorInstalled = true

    ShopTrigger.new = Utils.overwrittenFunction(ShopTrigger.new, function(node, superFunc)
        -- Конструкторный callback: делегирует создание движку и сохраняет созданный
        -- trigger instance для последующего discoverStores(); возвращает тот же объект.
        local instance = superFunc(node)

        if instance ~= nil then
            FarmShopPhone.shopTriggers = FarmShopPhone.shopTriggers or {}
            table.insert(FarmShopPhone.shopTriggers, instance)
        end

        return instance
    end)
end

-- Lifecycle/UI flags: isInitialized отражает карту, phoneOpen — видимость overlay.
FarmShopPhone.isInitialized = false
FarmShopPhone.phoneOpen = false          -- телефон открыт

-- stores — записи из Stores.lua; selectedStore — 1-based индекс выбранной записи.
FarmShopPhone.stores = {}
FarmShopPhone.selectedStore = 1

-- Режим получения текущей операции; openPhone сбрасывает его в pickup.
FarmShopPhone.fulfillment = "pickup"

-- Геометрия в долях экрана: UI использует её для render, Input для совпадающего hit-test.
FarmShopPhone.UI = {
    -- Радиус поиска безопасной точки доставки (м). Читается в FarmShopPhoneDelivery.
    deliveryCheckRadius = 3.0,

    -- Базовые размеры панели (телефон)
    x = 0.365, y = 0.08, w = 0.27, h = 0.86,
    pad = 0.014,
    innerX = 0.383, innerW = 0.234,
    headerY = 0.805, headerH = 0.08,
    contentY = 0.235, contentH = 0.57,
    footerY = 0.145, footerH = 0.088,
    listX = 0.389, listTop = 0.76, listW = 0.222, rowH = 0.045, rows = 6,
    listContentW = 0.214, scrollW = 0.0022,
    cardX = 0.389, cardW = 0.107, cardH = 0.05,
    deliveryX = 0.504, fulfillmentY = 0.375,
    buttonX = 0.41, buttonY = 0.29, buttonW = 0.18, buttonH = 0.06,
    -- История: отдельное окно вдвое шире левого телефона, с видимым зазором
    histWidthFactor = 2.0,
    histGap = 0.045
}

--- Единая сетка таблицы истории покупок.
-- Шапка и строки данных используют ТОЛЬКО этот массив: координаты и ширины
-- не могут разойтись при изменении пропорций колонок.
-- start/span - доли от histHeader.colW; pad - внутренний отступ ячейки.
FarmShopPhone.HISTORY_COLUMNS = {
    -- Единая таблица сетки: key=l10n header, start/span=доля ширины, align=выравнивание,
    -- pad=внутренний отступ, headerSize=размер шрифта. UI использует эти поля для header/data.
    { key = "FSP_UI_HISTORY_STORE",       start = 0.00, span = 0.18, align = "left",   pad = 0.004, headerSize = 0.0120 },
    { key = "FSP_UI_HISTORY_FULFILLMENT", start = 0.18, span = 0.10, align = "left",   pad = 0.002, headerSize = 0.0090 },
    { key = "FSP_UI_HISTORY_AMOUNT",      start = 0.28, span = 0.24, align = "left",   pad = 0.004, headerSize = 0.0120 },
    { key = "FSP_UI_HISTORY_COUNT",       start = 0.52, span = 0.08, align = "center", pad = 0.002, headerSize = 0.0100 },
    { key = "FSP_UI_HISTORY_PACKAGE",     start = 0.60, span = 0.12, align = "left",   pad = 0.002, headerSize = 0.0100 },
    { key = "FSP_UI_HISTORY_DELIVERY",    start = 0.72, span = 0.09, align = "right",  pad = 0.004, headerSize = 0.0100 },
    { key = "FSP_UI_HISTORY_CALL",        start = 0.81, span = 0.08, align = "right",  pad = 0.004, headerSize = 0.0100 },
    { key = "FSP_UI_HISTORY_TOTAL",       start = 0.89, span = 0.11, align = "right",  pad = 0.004, headerSize = 0.0110 }
}

--- Единый расчёт геометрии обеих панелей. Используется и отрисовкой (UI), и хит-тестом (Input),
--- чтобы клики всегда совпадали с видимыми элементами.
function FarmShopPhone:getUILayout()
    -- Возвращает таблицу координат левой панели, опциональной истории, controls и заголовков.
    -- Кэш разделён на shops/history; локальный panel вычисляет frame/screen/inner и полосы.
    -- Результат читают Input (hit-test) и UI (отрисовка), сам метод не меняет бизнес-состояния.
    local ui = FarmShopPhone.UI
    local isHistory = self.activeTab == "history"

    -- Макет зависит только от активной вкладки; пересоздавать его каждый кадр не нужно.
    local cacheKey = isHistory and "history" or "shops"
    self.uiLayoutCache = self.uiLayoutCache or {}
    if self.uiLayoutCache[cacheKey] ~= nil then
        return self.uiLayoutCache[cacheKey]
    end
    local baseW = ui.w
    local histW = baseW * ui.histWidthFactor
    local gap = ui.histGap

    -- При истории центрируем связку [левый | зазор | правый] по экрану.
    local baseX
    if isHistory then
        baseX = 0.5 - (baseW + gap + histW) * 0.5
    else
        baseX = ui.x
    end

    -- Строит panel layout для px/pw и optional inner width; возвращает координаты
    -- frame/screen/inner/header/content/footer без побочных эффектов.
    local function panel(px, pw, customInnerW)
        -- Локальный конструктор геометрии одного экрана: px/pw и необязательная внутренняя
        -- ширина задают frame, screen, header/content/footer и inner bounds.
        local frameX = px - 0.014
        local frameY = ui.y - 0.012
        local frameW = pw + 0.028
        local frameH = ui.h + 0.024
        local screenX = frameX + frameW * 0.057
        local screenY = frameY + frameH * 0.058
        local screenW = frameW * 0.886
        local screenH = frameH * 0.884
        local innerW = customInnerW or (pw - 0.036)
        local innerX = screenX + (pw - innerW) * 0.5
        local headerY = screenY + screenH - ui.headerH - 0.008
        local footerY = screenY + 0.008
        local contentY = footerY + ui.footerH + 0.008
        return {
            frameX = frameX, frameY = frameY, frameW = frameW, frameH = frameH,
            screenX = screenX, screenY = screenY, screenW = screenW, screenH = screenH,
            innerX = innerX, innerW = innerW,
            headerY = headerY, headerH = ui.headerH,
            footerY = footerY, footerH = ui.footerH,
            contentY = contentY, contentH = headerY - contentY - 0.008
        }
    end

    local left = panel(baseX, baseW)
    local hist = nil
    if isHistory then
        hist = panel(baseX + baseW + gap, histW)
    end

    -- Левый экран: список сверху, затем вплотную переключатель, комиссия, кнопка и иконка истории.
    local listTop = left.contentY + left.contentH - 0.055
    local listBottom = listTop - ui.rows * ui.rowH
    local cardW, cardH, cardGap = ui.cardW, ui.cardH, 0.01
    local cardY = listBottom - 0.014 - cardH
    local feeY = cardY - 0.026
    local buttonW, buttonH = ui.buttonW, ui.buttonH
    local buttonY = feeY - 0.014 - buttonH
    local histIconSize = 0.032

    local controls = {
        listTop = listTop, listBottom = listBottom,
        cardW = cardW, cardH = cardH, cardGap = cardGap,
        cardX = left.innerX + (left.innerW - cardW * 2 - cardGap) * 0.5,
        cardY = cardY,
        feeY = feeY,
        buttonW = buttonW, buttonH = buttonH,
        buttonX = left.innerX + (left.innerW - buttonW) * 0.5,
        buttonY = buttonY,
        histIconSize = histIconSize,
        histIconX = left.innerX + 0.004,
        -- Часы в нижнем блоке экрана, рядом с футером (не в пустоте под кнопкой).
        histIconY = left.contentY + 0.012,
        hint1Y = left.footerY + 0.062,
        hint2Y = left.footerY + 0.038,
        hint3Y = left.footerY + 0.014
    }

    -- Правый экран: отдельная структура - заголовок сверху, список посередине, футер снизу.
    local histHeader = nil
    local histList = nil
    local histFooter = nil
    if hist ~= nil then
        -- Верхняя плашка: заголовок + шапка таблицы.
        local titleH = 0.036
        local headerH = 0.028
        local headerGap = 0.006
        histHeader = {
            titleY = hist.screenY + hist.screenH - titleH - 0.008,  -- сразу под верхом экрана
            headerY = hist.screenY + hist.screenH - titleH - headerGap - headerH,  -- под заголовком
            headerH = headerH,
            colX = hist.innerX + 0.01,
            colW = hist.innerW - 0.02
        }

        -- Нижняя плашка (футер): подсказки + кнопка закрытия.
        local closeW, closeH = 0.06, 0.044
        local footerPad = 0.008
        local footerH = ui.footerH
        local footerTopY = hist.footerY + footerH  -- верхняя граница футера
        local centerY = hist.footerY + footerH * 0.5
        histFooter = {
            hint1Y = centerY + 0.004,
            hint2Y = centerY - 0.014,
            closeW = closeW, closeH = closeH,
            closeX = hist.innerX + (hist.innerW - closeW) * 0.5,
            closeY = centerY - closeH * 0.5,
            clearW = closeW, clearH = closeH,
            clearX = hist.innerX + hist.innerW - closeW - 0.02,
            clearY = centerY - closeH * 0.5
        }

        -- Область списка: между шапкой таблицы и футером.
        local listTop = histHeader.headerY - 0.004  -- чуть ниже линии под шапкой
        local listBottom = footerTopY + 0.004  -- чуть выше футера
        histList = {
            topY = listTop,
            bottomY = listBottom,
            height = listTop - listBottom,
            rowH = 0.055,
            maxRows = 8,
            rowX = hist.innerX + 0.015,
            rowW = hist.innerW - 0.03
        }
    end

    local layout = {
        isHistory = isHistory, baseX = baseX, baseW = baseW, histW = histW, gap = gap,
        left = left, hist = hist, controls = controls,
        histHeader = histHeader, histList = histList, histFooter = histFooter
    }
    self.uiLayoutCache[cacheKey] = layout
    return layout
end

-- 1-based индекс первой видимой строки списка магазинов; колесо и keepSelectionVisible меняют его.
FarmShopPhone.storeScrollOffset = 1

-- Возвращает включительную проверку попадания (x,y) в rect rx,ry,w,h; используется Input.
function FarmShopPhone:inRect(x, y, rx, ry, w, h)
    return x >= rx and x <= rx + w and y >= ry and y <= ry + h
end

-- Ограничивает длину value числом maxChars UTF-8 последовательностей, не отрезая середину
-- многобайтового кода; при превышении добавляет "...", nil -> "". Не учитывает grapheme clusters.
function FarmShopPhone:limitUtf8(value, maxChars)
    if value == nil then
        return ""
    end

    local i, count = 1, 0
    while i <= string.len(value) do
        count = count + 1
        if count > maxChars then
            return string.sub(value, 1, i - 1) .. "..."
        end

        local byte = string.byte(value, i)
        local charLen = 1
        if byte >= 0xF0 then
            charLen = 4
        elseif byte >= 0xE0 then
            charLen = 3
        elseif byte >= 0xC0 then
            charLen = 2
        end
        i = i + charLen
    end

    return value
end


-- Точка доставки: позиция игрока в момент вызова каталога.
-- Ручной выбор точки на карте не поддерживается.
FarmShopPhone.callPosition = nil

-- Выбранное автоматически безопасное место доставки.
FarmShopPhone.deliveryTarget = nil

-- Флаг того, что каталог магазина открыт и заказ ожидает завершения.
FarmShopPhone.orderActive = false
FarmShopPhone.shopWasVisible = false
FarmShopPhone.orderSettled = true       -- заказ полностью разрешён (успех/отмена/ошибка)
FarmShopPhone.settleTimer = 0           -- окно ожидания реального создания объекта после закрытия каталога
FarmShopPhone.evidenceObjects = 0       -- сколько объектов создано в рамках заказа
FarmShopPhone.evidenceSpent = 0         -- сумма списаний в рамках заказа (для платы за доставку)
FarmShopPhone.pendingLoads = {}         -- loading data, запущенные внутри заказа (токен -> заказ)
FarmShopPhone.pendingLoadCount = 0      -- сколько таких загрузок ещё не завершилось
FarmShopPhone.pendingWaitTimer = 0      -- страховочный таймаут ожидания загрузок перед завершением заказа
FarmShopPhone.chargeVerifyPending = nil -- отложенная проверка списания (асинхронный баланс)
FarmShopPhone.deliveryFailure = nil     -- причина неудачи размещения ("no_space", ...)
FarmShopPhone.deliveryPartial = false   -- часть товара не удалось разместить

-- Плата за телефонный звонок (открытие магазина через телефон).
FarmShopPhone.CALL_FEE = 10

-- История нажатий клавиш для определения одиночных нажатий ( edge detection ).
FarmShopPhone.keyStates = {}
FarmShopPhone.storeAvailabilityTimer = 0
FarmShopPhone.historyRevision = 0

-- Состояния интерактивных элементов (ТЗ s3, s4).
FarmShopPhone.focusIndex = 0     -- индекс элемента в фокусе (0 - фокуса нет)
FarmShopPhone.hoverId = nil      -- элемент под курсором
FarmShopPhone.pressedId = nil    -- элемент, который сейчас нажат мышью

-- Состояние блокировки ввода игрока, пока открыт телефон.
FarmShopPhone.lockedInput = nil
FarmShopPhone.previousCursorVisibility = nil

-- Стандартные торговые точки-триггеры карты (ShopTrigger).
FarmShopPhone.shopTriggers = {}

-------------------------------------------------------------------------------
-- Вспомогательные функции
-------------------------------------------------------------------------------

--- Возвращает локализованную строку по имени ключа из modDesc.xml (секция <l10n>).
function FarmShopPhone:getText(name)
    -- name — ключ из translations/lang_*.xml. Возвращает g_i18n:getText(name);
    -- соседние модули используют этот метод для единообразной локализации.
    return g_i18n:getText(name)
end

--- Расстояние, на которое переместился игрок (для диагностики телепорта).
function FarmShopPhone:playerMovedDistance(before)
    -- before — снимок {x,y,z}; возвращает дистанцию в метрах либо -1, если снимка/игрока нет.
    -- Используется для диагностики нежелательного телепорта при открытии магазина.
    if before == nil then
        return -1
    end
    if g_localPlayer == nil or g_localPlayer.rootNode == nil then
        return -1
    end
    local x, y, z = getWorldTranslation(g_localPlayer.rootNode)
    return math.sqrt((x - before[1]) ^ 2 + (y - before[2]) ^ 2 + (z - before[3]) ^ 2)
end

--- Возвращает текущие мировые координаты локального игрока (x, y, z).
-- @return таблица {x, y, z} или nil, если игрок недоступен.
function FarmShopPhone:getPlayerPosition()
    -- Считывает мировой translation rootNode игрока; возвращает {x,y,z} или nil.
    if g_localPlayer == nil or g_localPlayer.rootNode == nil then
        return nil
    end
    return {getWorldTranslation(g_localPlayer.rootNode)}
end

-- Читает settings.xml из корня мода и применяет настройки вместо значений по умолчанию в коде.
-- При отсутствии файла или некорректных значениях остаются дефолты (CALL_FEE, deliveryRate и т.д.).
function FarmShopPhone:loadSettings()
    local settingsPath = "settings.xml"
    if g_currentModDirectory ~= nil and Utils ~= nil and Utils.getFilename ~= nil then
        settingsPath = Utils.getFilename("settings.xml", g_currentModDirectory)
    end
    local xmlFile = loadXMLFile("farmShopPhoneSettings", settingsPath)
    if xmlFile == nil then
        print("[FarmShopPhone][Settings] settings.xml not found, using defaults")
        return
    end

    local function getSettingNumber(path)
        local value = getXMLFloat(xmlFile, path)
        return value
    end

    local callFee = getSettingNumber("farmShopPhoneSettings.general.callFee#value")
    if callFee ~= nil and callFee >= 0 then
        FarmShopPhone.CALL_FEE = callFee
    end
    local ratePercent = getSettingNumber("farmShopPhoneSettings.general.deliveryRatePercent#value")
    if ratePercent ~= nil and ratePercent > 0 then
        FarmShopPhone.deliveryRate = ratePercent / 100
    end
    local minCharge = getSettingNumber("farmShopPhoneSettings.general.deliveryMinCharge#value")
    if minCharge ~= nil and minCharge >= 0 then
        FarmShopPhone.deliveryMinCharge = minCharge
    end
    local maxCharge = getSettingNumber("farmShopPhoneSettings.general.deliveryMaxCharge#value")
    if maxCharge ~= nil and maxCharge > 0 then
        FarmShopPhone.deliveryMaxCharge = maxCharge
    end
    local keyName = getXMLString(xmlFile, "farmShopPhoneSettings.general.openPhoneKey#value")
    if keyName ~= nil and keyName ~= "" and Input ~= nil then
        -- Комбинация вида Alt+O: последняя часть — основная клавиша, предыдущие — модификаторы.
        -- Имена полей Input для модификаторов зависят от сборки; пробуем кандидатов по очереди.
        local modifierCandidates = {
            alt = { "KEY_lalt", "KEY_ralt", "KEY_alt" },
            lalt = { "KEY_lalt", "KEY_alt" },
            ralt = { "KEY_ralt", "KEY_lalt", "KEY_alt" },
            ctrl = { "KEY_lctrl", "KEY_rctrl", "KEY_ctrl" },
            lctrl = { "KEY_lctrl", "KEY_ctrl" },
            rctrl = { "KEY_rctrl", "KEY_lctrl", "KEY_ctrl" },
            shift = { "KEY_lshift", "KEY_rshift", "KEY_shift" },
            lshift = { "KEY_lshift", "KEY_shift" },
            rshift = { "KEY_rshift", "KEY_lshift", "KEY_shift" },
        }
        local function resolveModifier(token)
            local candidates = modifierCandidates[string.lower(token)]
            if candidates == nil then
                return nil
            end
            for _, fieldName in ipairs(candidates) do
                if Input[fieldName] ~= nil then
                    return Input[fieldName]
                end
            end
            return nil
        end
        local tokens = {}
        for token in string.gmatch(keyName, "[^+%s]+") do
            table.insert(tokens, token)
        end
        if #tokens > 0 then
            local mainCode = Input["KEY_" .. string.lower(tokens[#tokens])]
            local modifiers = {}
            local comboValid = mainCode ~= nil
            for i = 1, #tokens - 1 do
                local modifierCode = resolveModifier(tokens[i])
                if modifierCode == nil then
                    comboValid = false
                else
                    table.insert(modifiers, modifierCode)
                end
            end
            if comboValid then
                self.openPhoneKeyCode = mainCode
                self.openPhoneModifierCodes = modifiers
                self.openPhoneKeyName = keyName
                self.cachedOKey = nil
            else
                print("[FarmShopPhone][Settings] WARNING: openPhoneKey '" .. keyName
                    .. "' unresolved, using O")
            end
        end
    end

    delete(xmlFile)
    print(string.format(
        "[FarmShopPhone][Settings] callFee=%s rate=%.4f min=%s max=%s key=%s",
        tostring(FarmShopPhone.CALL_FEE), FarmShopPhone.deliveryRate or 0.025,
        tostring(FarmShopPhone.deliveryMinCharge), tostring(FarmShopPhone.deliveryMaxCharge),
        tostring(self.openPhoneKeyName or "O")))
end

-- Инициализация после загрузки карты: восстановить историю, assets/hooks, discovery,
-- input blocker и начальное состояние заказа IDLE.
function FarmShopPhone:loadMap()
    -- Lifecycle callback загрузки миссии: восстанавливает историю, ставит save/finance/
    -- purchase hooks, загружает UI assets, пересканирует магазины и ставит input blocker.
    -- Нет аргументов/результата; сбрасывает runtime order flags.
    self.isInitialized = true
    self:loadSettings()
    self.phoneOpen = false
    self.activeTab = "shops"
    self.orderActive = false
    self.shopWasVisible = false
    self.deliveryTotalCharges = 0
    self.deliveryFarmId = nil
    self.storeAvailabilityTimer = 0
    -- История покупок: создаём таблицу до первого вызова и восстанавливаем из сейва.
    self.purchaseHistory = {}
    local okLoad, loaded = pcall(function() return self:loadPurchaseHistory() end)
    if not okLoad or not loaded then
    else
    end
    self:installSaveHook()
    self:loadUiAssets()
    self:installFinanceHook()
    self:installPurchaseHooks()
    self:discoverStores()
    -- Диагностический перехват onToggleStore: только логирование, без блокировки.
    if FarmShopPhoneInputBlocker ~= nil then
        FarmShopPhoneInputBlocker:install()
    end
    FarmShopPhone.orderState = FarmShopPhone.ORDER_STATE.IDLE
end

-------------------------------------------------------------------------------

function FarmShopPhone:deleteMap()
    -- Lifecycle callback выгрузки миссии: снимает собственные wrappers, удаляет UI assets,
    -- очищает заказ/списки и возвращает управление игроку. Не списывает отложенные платежи.
    -- Снимаем диагностическую обёртку до прочей очистки.
    if FarmShopPhoneInputBlocker ~= nil then
        FarmShopPhoneInputBlocker:uninstall()
    end
    self:deleteUiAssets()
    self.isInitialized = false
    self.phoneOpen = false
    self.orderActive = false
    self.shopWasVisible = false
    self.callPosition = nil
    self.stores = {}
    FarmShopPhone.shopTriggers = {}

    -- Безопасно завершаем незавершённый заказ.
    -- Выгрузка карты не инициирует списание и не создаёт отложенных платежей.
    self.pendingWaitTimer = 0
    self:resetOrderContext()

    -- Разблокируем движение при выгрузке карты
    if g_localPlayer ~= nil then
        g_localPlayer.isControlEnabled = true
    end
    self:unlockPlayerInput()
end

-- Переключает overlay; новое открытие пересканирует магазины и фокусирует выбор,
-- закрытие возвращает управление игроку и не сбрасывает активный заказ.
function FarmShopPhone:openPhone()
    -- Открывает/закрывает overlay с проверками миссии, guided tour, магазина и spawn queue.
    -- Новое открытие сбрасывает режим на pickup, пересканирует stores, ставит фокус и блокирует
    -- управление/cursor; повторный вызов закрывает телефон. Результата нет.
    if g_currentMission == nil or g_gui == nil then
        return
    end

    if g_guidedTourManager ~= nil and g_guidedTourManager:getIsTourRunning() then
        return
    end

    -- Нельзя открывать телефон поверх активного каталога магазина: это отменило бы
    -- подмену мест спавна и нарушило бы заказ (ТЗ s4, s6).
    if self.orderActive and g_gui:getIsGuiVisible() then
        print("[FarmShopPhone][UI] Phone cannot be reopened while the shop catalog is open.")
        return
    end

    if self.phoneOpen then
        self.phoneOpen = false
        if not self.orderActive and FarmShopPhonePlacement ~= nil then
            FarmShopPhonePlacement.restoreIfIdle()
        end
        -- Разблокируем движение при закрытии телефона
        if g_localPlayer ~= nil then
            g_localPlayer.isControlEnabled = true
        end
        self:unlockPlayerInput()
        return
    end

    if FarmShopPhonePlacement ~= nil then
        if not FarmShopPhonePlacement.restoreIfIdle() then
            print("[FarmShopPhone][UI] Phone cannot open while the previous order is still loading.")
            return
        end
    end

    -- Каждый раз при открытии телефона сбрасываем способ получения на "Самовывоз".
    self.fulfillment = "pickup"
    self.storeScrollOffset = 1
    self.activeTab = "shops"

    -- Новый заказ: сбрасываем состояние и проверяем актуальность списка.
    self:resetOrderContext()

    self:discoverStores()
    self.selectedStore = math.min(math.max(self.selectedStore, 1), math.max(#self.stores, 1))
    self.phoneOpen = true

    -- Фокус по умолчанию - на первой строке списка (без перескакивания к кнопке вызова).
    self.focusIndex = 0
    if #self.stores > 0 then
        if not self:focusById("store_" .. self.selectedStore) then
            self:stepFocus(1)
        end
    end

    -- Блокируем движение персонажа при открытом телефоне.
    if g_localPlayer ~= nil then
        g_localPlayer.isControlEnabled = false
    end

    -- Блокируем управление персонажем и включаем курсор, чтобы окном можно было пользоваться мышью
    self:lockPlayerInput()
end

--- Закрывает телефон (оверлей). Не трогает активный заказ.
function FarmShopPhone:closePhone()
    -- Закрывает только телефонный overlay и возвращает ввод/cursor/control игроку;
    -- не завершает и не сбрасывает активный заказ.
    self.phoneOpen = false
    -- Разблокируем движение при закрытии телефона
    if g_localPlayer ~= nil then
        g_localPlayer.isControlEnabled = true
    end
    -- Снимаем блокировку ввода
    self:unlockPlayerInput()
end

--- Принудительно отменяет текущий заказ и очищает контекст.
function FarmShopPhone:abortOrder(reason)
    -- Завершает сессию по причине reason: пытается восстановить зоны сразу или ставит
    -- отложенное восстановление, очищает контекст и фиксирует CANCELLED.
    if FarmShopPhonePlacement ~= nil then
        if FarmShopPhonePlacement.restoreIfIdle() then
            self.restoreTimer = 0
        else
            self.restoreTimer = FarmShopPhone.PALLET_SPAWN_RESTORE_DELAY_MS
        end
    end
    self:resetOrderContext()
    FarmShopPhone.orderState = FarmShopPhone.ORDER_STATE.CANCELLED
end
--- Открывает snapshot покупки на финансовое событие.
-- Если предыдущий snapshot ещё ждёт свои объекты - дописываем цену туда,
-- чтобы одна транзакция с несколькими списаниями дала одну запись.
function FarmShopPhone:openPurchaseSnapshot(price)
    -- Создаёт/переиспользует snapshot финансовой транзакции. price — сумма списания;
    -- если объекты ещё не пришли, агрегирует сумму; если объекты пришли первыми, закрывает
    -- этот snapshot ценой. Возвращает таблицу snapshot.
    self.purchaseSnapshots = self.purchaseSnapshots or {}
    local last = self.purchaseSnapshots[#self.purchaseSnapshots]
    if last ~= nil and not last.closed then
        if not last.hasObjects then
            -- Списание пришло раньше объектов: накапливаем цену в открытой покупке.
            last.purchaseAmount = (last.purchaseAmount or 0) + (price or 0)
            return last
        end
        if (last.purchaseAmount or 0) <= 0 then
            -- Объекты пришли раньше списания (FS25 pallet buying): цена относится к ним.
            last.purchaseAmount = price or 0
            last.closed = true
            return last
        end
        last.closed = true
    end
    local snap = {
        items = {},
        purchaseAmount = price or 0,
        objectsCount = 0,
        time = { self:getCurrentGameTime() },
        hasObjects = false,
        closed = false
    }
    table.insert(self.purchaseSnapshots, snap)
    return snap
end

--- Привязывает созданные объекты к открытой покупке, а не создаёт новую запись.
function FarmShopPhone:attachPurchaseObjects(items, count)
    -- Прикрепляет объектные свидетельства к последнему незакрытому snapshot или создаёт
    -- нулевой fallback, если финансового события не было. Обновляет objectsCount/hasObjects,
    -- возвращает snapshot.
    self.purchaseSnapshots = self.purchaseSnapshots or {}
    local snap = nil
    for i = #self.purchaseSnapshots, 1, -1 do
        local candidate = self.purchaseSnapshots[i]
        if not candidate.closed then
            snap = candidate
            break
        end
    end
    if snap == nil then
        -- Финансовое событие не пришло: создаём резервный snapshot по объектам.
        snap = {
            items = {}, purchaseAmount = 0, objectsCount = 0,
            time = { self:getCurrentGameTime() }, hasObjects = false, closed = false, fallback = true
        }
        table.insert(self.purchaseSnapshots, snap)
    end
    for _, item in ipairs(items or {}) do
        table.insert(snap.items, item)
    end
    snap.objectsCount = (snap.objectsCount or 0) + (count or 0)
    snap.hasObjects = true
    return snap
end

--- Распределяет комиссию доставки пропорционально сумме покупок.
-- Плата за звонок относится к звонку и пишется только в первую запись.
function FarmShopPhone:splitFeesAcrossSnapshots(snapshots, deliveryAmt, callAmt)
    -- Размещает общие delivery/call комиссии только в первой строке, continuation ставит
    -- на следующих. Аргументы — массив snapshot и две суммы; мутирует массив, ничего не возвращает.
    -- Доставка и звонок - две платы за весь сеанс звонка, а не за каждую строку.
    -- Первая строка несёт полную сумму, остальные помечаются как продолжение.
    for i, snap in ipairs(snapshots or {}) do
        snap.deliveryFee = (i == 1) and (deliveryAmt or 0) or 0
        snap.deliveryContinuation = (i > 1)
        snap.callFee = (i == 1) and (callAmt or 0) or 0
        snap.callContinuation = (i > 1)
    end
end

--- Нормализует сырые загрузки заказа в PurchaseEntry - единственный контракт истории.
-- Вход: rawLoads - снимки загрузок purchaseSnapshots; financeData - суммы комиссий.
-- Каждый snapshot соответствует покупке в открытом каталоге и остаётся отдельной строкой.
function FarmShopPhone:normalizePurchase(rawLoads, financeData)
    -- Переводит сырые snapshots в историю: группирует товары по имени+упаковке, рассчитывает
    -- quantity/price/store/time и общую комиссию (сервисная функция либо fallback).
    -- financeData={delivery,call}; возвращает массив PurchaseEntry.
    local entries = {}
    local stamps = { self:getCurrentGameTime() }

    for _, snap in ipairs(rawLoads or {}) do
        snap.purchaseAmount = snap.totalPrice or snap.purchaseAmount or 0
        local sourceItems = snap.items or {}
        local first = sourceItems[1] or {}
        local primaryName = snap.itemName or first.name or "unknown"
        local grouped, groupOrder = {}, {}

        -- Группирует одинаковые имя+упаковку и суммирует количество в стабильном порядке.
        local function addItem(itemName, unit, quantity)
            -- Локальная агрегация имени и упаковки: добавляет новую группу в стабильном порядке
            -- или увеличивает count существующей; пустое имя заменяется primaryName.
            if itemName == nil or itemName == "" then
                itemName = primaryName
            end
            local key = tostring(itemName) .. "\0" .. tostring(unit)
            local detail = grouped[key]
            if detail == nil then
                detail = { name = itemName, package = unit, count = 0 }
                grouped[key] = detail
                table.insert(groupOrder, key)
            end
            detail.count = detail.count + quantity
        end

        if #sourceItems == 0 then
            local quantity = tonumber(snap.quantity) or tonumber(snap.objectsCount) or 1
            addItem(primaryName, snap.unit or "piece", math.max(1, math.floor(quantity)))
        else
            for _, item in ipairs(sourceItems) do
                local unit = item.package or snap.unit or "piece"
                local quantity = math.max(1, math.floor(tonumber(item.count) or 1))
                if #sourceItems == 1 and tonumber(snap.quantity) ~= nil
                        and snap.quantity > 0 then
                    quantity = math.floor(snap.quantity)
                end
                addItem(item.name or primaryName, unit, quantity)
            end
        end

        local items, quantity = {}, 0
        for _, key in ipairs(groupOrder) do
            local detail = grouped[key]
            table.insert(items, detail)
            quantity = quantity + detail.count
        end
        table.insert(entries, {
            itemName = primaryName,
            quantity = quantity,
            unit = items[1] ~= nil and items[1].package or (snap.unit or "piece"),
            totalPrice = snap.purchaseAmount or 0,
            storeName = self.orderStoreName or "",
            timestamp = snap.time or stamps,
            purchaseAmount = snap.purchaseAmount or 0,
            items = items,
            objectsCount = quantity,
            time = snap.time or stamps
        })
    end

    -- 3. Минимальный тариф - один раз на сессию
    local sessionTotal = 0
    for _, entry in ipairs(entries) do
        sessionTotal = sessionTotal + (entry.totalPrice or 0)
    end

    local sessionFee = 0
    if FarmShopPhoneServices ~= nil and FarmShopPhoneServices.deliveryFee ~= nil then
        sessionFee = FarmShopPhoneServices.deliveryFee({
            fulfillment = self.fulfillment,
            goodsTotal = sessionTotal,
            fees = {
                rate = self.deliveryRate or 0.025,
                min = self.deliveryMinCharge or 100,
                max = self.deliveryMaxCharge or 5000
            }
        })
    else
        sessionFee = math.floor(sessionTotal * (self.deliveryRate or 0.025) + 0.5)
        local minFee = self.deliveryMinCharge or 100
        local capFee = self.deliveryMaxCharge or 5000
        if sessionFee < minFee then sessionFee = minFee end
        if sessionFee > capFee then sessionFee = capFee end
    end

    local charged = financeData and financeData.delivery or 0
    if self.fulfillment ~= "delivery" or charged <= 0 then
        charged = (self.fulfillment == "delivery") and sessionFee or 0
    end

    self:splitFeesAcrossSnapshots(entries, charged, financeData and financeData.call or 0)
    for _, entry in ipairs(entries) do
        entry.sessionOrderId = self.orderToken or 0
    end
    return entries
end

--- Добавляет запись о завершённой покупке в историю и сохраняет.
function FarmShopPhone:addPurchaseHistoryEntry(snapshot)
    -- Добавляет одну запись в память из snapshot или из текущих evidence; сгруппировывает
    -- повторяющиеся товары/упаковки, ставит дату, fees, количества и sessionOrderId.
    -- Инвалидирует UI cache; файл не пишет до Save Game.
    if not self.orderSettled and snapshot == nil then
        return
    end
    local year, month, day, hour, minute = self:getCurrentGameTime()
    local purchaseAmt, deliveryAmt, callAmt
    local items = self.evidenceItems or {}
    local objectsCount = self.evidenceObjects or 0
    if snapshot ~= nil then
        purchaseAmt = snapshot.totalPrice or snapshot.purchaseAmount or 0
        deliveryAmt = snapshot.deliveryFee or 0
        callAmt = snapshot.callFee or 0
        items = snapshot.items or {}
        if #items == 0 and snapshot.itemName ~= nil then
            items = {
                { name = snapshot.itemName, package = snapshot.unit, count = snapshot.quantity }
            }
        end
        objectsCount = snapshot.quantity or snapshot.objectsCount or 0
        if snapshot.time ~= nil then
            year, month, day, hour, minute = snapshot.time[1], snapshot.time[2],
                snapshot.time[3], snapshot.time[4], snapshot.time[5]
        end
    else
        -- Используем зафиксированные суммы (не флаги!), так как буферы обнуляются после истории.
        purchaseAmt = self.evidenceSpent or 0
        deliveryAmt = self.deliveryTotalCharges or 0
        callAmt = self.callFeeAmount or 0
    end
    local total = purchaseAmt + deliveryAmt + callAmt
    -- Группируем одинаковые товары: вместо "Корм, Корм, Корм" пишем
    -- название и упаковку отдельно, чтобы мешок не складывался с паллетой.
    local groups, order = {}, {}
    for _, item in ipairs(items) do
        local name = type(item) == "table" and item.name or item
        local package = type(item) == "table" and item.package or "piece"
        if name ~= nil and name ~= "" then
            local key = tostring(name) .. "\0" .. tostring(package)
            if groups[key] == nil then
                groups[key] = { name = name, count = 0, package = package }
                table.insert(order, key)
            end
            local count = type(item) == "table" and tonumber(item.count) or 1
            groups[key].count = groups[key].count + math.max(1, math.floor(count or 1))
        end
    end
    local names, counts, packages = {}, {}, {}
    for _, key in ipairs(order) do
        table.insert(names, groups[key].name)
        table.insert(counts, tostring(groups[key].count))
        table.insert(packages, groups[key].package)
    end
    local itemNames = table.concat(names, ", ")
    local itemCount = table.concat(counts, ", ")
    local packageType = table.concat(packages, ", ")
    local entry = {
        store = self.orderStoreName or "",
        fulfillment = self.fulfillment or "pickup",
        purchaseAmount = purchaseAmt,
        deliveryFee = deliveryAmt,
        callFee = callAmt,
        year = year,
        month = month,
        day = day,
        hour = hour,
        minute = minute,
        objectsCount = objectsCount,
        orderedQuantity = (snapshot ~= nil and snapshot.orderedQuantity)
            or self.partialOrdered or objectsCount,
        deliveredQuantity = (snapshot ~= nil and snapshot.deliveredQuantity)
            or self.partialDelivered or objectsCount,
        sessionOrderId = snapshot ~= nil and tonumber(snapshot.sessionOrderId) or (self.orderToken or 0),
        callContinuation = snapshot ~= nil and snapshot.callContinuation == true,
        deliveryContinuation = snapshot ~= nil and snapshot.deliveryContinuation == true,
        itemNames = itemNames,
        itemCount = itemCount,
        packageType = packageType,
        total = total,
    }
    self.purchaseHistory = self.purchaseHistory or {}
    table.insert(self.purchaseHistory, entry)
    self.historyRevision = (self.historyRevision or 0) + 1
    -- История живёт В ПАМЯТИ. На диск пишем только при сохранении игры
    -- (хук FSBaseMission.saveSavegame), чтобы не было рассинхрона
    -- при выходе игрока без сохранения.
end

--- Возвращает игровое время: год, месяц, день, час, минуту.
-- FS25: g_currentMission.environment даёт day, month, year, hour, minute.
function FarmShopPhone:getCurrentGameTime()
    -- Возвращает year,month,day,hour,minute из environment. currentPeriod трактуется как
    -- one-based period с марта (1=март, 7=сентябрь); daysPerPeriod не участвует в месяце.
    -- При отсутствии полей использует методы getYear/getMonth/getDay или безопасный fallback.
    local env = g_currentMission ~= nil and g_currentMission.environment or nil
    if env ~= nil then
        local year = tonumber(env.currentYear or env.year)
        if year == nil and env.getYear ~= nil then
            local ok, value = pcall(env.getYear, env)
            if ok then year = tonumber(value) end
        end
        if year == nil or year < 1 then year = 1 end

        -- FS25 currentPeriod is one-based and starts in March (1=March,
        -- 7=September). It advances once per month, regardless of daysPerPeriod.
        local period = tonumber(env.currentPeriod)
        local month = period ~= nil
            and ((math.floor(period) + 1) % 12) + 1 or nil
        if month == nil and env.getMonth ~= nil then
            local ok, value = pcall(env.getMonth, env)
            if ok then month = tonumber(value) end
        end
        month = month or 1

        local day = tonumber(env.currentDayInPeriod or env.dayInPeriod)
        if day == nil and env.getDay ~= nil then
            local ok, value = pcall(env.getDay, env)
            if ok then day = tonumber(value) end
        end
        day = day or 1
        local hour = tonumber(env.currentHour or env.hour) or 0
        local minute = tonumber(env.currentMinute or env.minute) or 0
        return year, month, day, hour, minute
    end
    return 1, 1, 1, 0, 0
end

--- Устанавливает хук сохранения игры: история пишется на диск ТОЛЬКО при Save Game.
-- FSBaseMission.saveSavegame - проверенный в FS25 паттерн (так сохраняет StoreDeliveries).
-- FSCareerMissionInfo.saveToXMLFile не подходит: при выходе с сохранением он не вызывается.
function FarmShopPhone:installSaveHook()
    -- Идемпотентно добавляет сохранение истории к FSBaseMission.saveSavegame.
    -- Если API отсутствует, пишет предупреждение и оставляет историю только в памяти.
    if self.saveHookInstalled then
        return
    end
    if FSBaseMission == nil or FSBaseMission.saveSavegame == nil or Utils == nil then
        print("[FarmShopPhone][History] WARNING: FSBaseMission.saveSavegame unavailable; " ..
            "history will not be persisted on save.")
        return
    end
    FSBaseMission.saveSavegame = Utils.appendedFunction(
        FSBaseMission.saveSavegame,
        function()
            -- Callback Save Game: сериализует актуальную историю в каталог текущего слота.
            FarmShopPhone:savePurchaseHistory()
        end)
    self.saveHookInstalled = true
end

--- История: состояние аккордеона и прокрутки (в памяти, не сохраняется на диск).
FarmShopPhone.historyCollapsed = FarmShopPhone.historyCollapsed or {}
FarmShopPhone.historyScrollOffset = 0

--- Возвращает локализованное название месяца.
function FarmShopPhone:getMonthName(month)
    -- Ограничивает номер календарного месяца диапазоном 1..12 и возвращает l10n-ключ.
    local m = math.max(1, math.min(12, math.floor(tonumber(month) or 1)))
    return FarmShopPhone:getText("FSP_UI_MONTH_" .. m)
end

--- Перестраивает плоский список истории в группы по месяцам.
-- Возвращает массив строк {kind="month"|"entry", key, entry, index, label}.
function FarmShopPhone:buildHistoryRows()
    -- Группирует purchaseHistory по YYYY-MM, суммирует месяцы и строит плоские header/entry
    -- rows для UI. Раскрытие управляет historyCollapsed; результат кешируется revision-ом.
    self.historyRevision = self.historyRevision or 0
    if self.historyRowsCache ~= nil and self.historyRowsRevision == self.historyRevision then
        return self.historyRowsCache
    end
    local rows = {}
    local groups = {}
    local history = self.purchaseHistory or {}
    for index, entry in ipairs(history) do
        local year = math.floor(tonumber(entry.year) or 0)
        local month = math.floor(tonumber(entry.month) or 0)
        local key = string.format("%04d-%02d", year, month)
        if groups[key] == nil then
            groups[key] = { year = year, month = month, entries = {}, total = 0 }
        end
        local g = groups[key]
        table.insert(g.entries, { index = index, entry = entry })
        g.total = g.total + (tonumber(entry.total) or 0)
    end
    local keys = {}
    for key in pairs(groups) do table.insert(keys, key) end
    table.sort(keys)
    for _, key in ipairs(keys) do
        local g = groups[key]
        local collapsed = self.historyCollapsed[key] == true
        local arrow = collapsed and "▶ " or "▼ "
        -- В плашке месяца только дата: сумма выводится отдельным правым блоком в UI.
        local label = string.format("%s%s, %s %d",
            arrow, self:getMonthName(g.month), FarmShopPhone:getText("FSP_UI_YEAR_SHORT"),
            g.year)
        table.insert(rows, { kind = "month", key = key, hoverId = "history_month_" .. key,
                             label = label, collapsed = collapsed,
                             total = g.total, month = g.month, year = g.year })
        if not collapsed then
            for _, item in ipairs(g.entries) do
                local itemText = (item.entry.itemNames ~= nil and item.entry.itemNames ~= "")
                    and item.entry.itemNames or "-"
                table.insert(rows, {
                    kind = "entry", key = key, index = item.index, entry = item.entry,
                    hoverId = "history_" .. tostring(item.index),
                    itemLines = self:wrapTextByChars(itemText, 32)
                })
            end
        end
    end
    self.historyRowsCache = rows
    self.historyRowsRevision = self.historyRevision
    return rows
end

--- Переключает раскрытие месяца.
function FarmShopPhone:toggleHistoryMonth(key)
    -- Инвертирует свёрнутость группы key (YYYY-MM) и увеличивает historyRevision для cache miss.
    self.historyCollapsed[key] = not (self.historyCollapsed[key] == true)
    self.historyRevision = (self.historyRevision or 0) + 1
end

--- Ограничивает смещение прокрутки истории.
function FarmShopPhone:clampHistoryScroll(maxVisible, totalRows)
    -- Ограничивает нулевой historyScrollOffset допустимым диапазоном, заданным количеством
    -- видимых и общим числом строк. Не меняет сами записи.
    local maxOffset = math.max(0, (totalRows or 0) - (maxVisible or 1))
    self.historyScrollOffset = math.max(0, math.min(maxOffset, self.historyScrollOffset or 0))
end

--- Разбивает текст по словам на строки (FS25 renderText не умеет wordWrap).
function FarmShopPhone:wrapTextByChars(value, maxChars)
    -- Разбивает товарные подписи по словам на строки длиной до maxChars UTF-8 code points;
    -- очень длинные слова разрезаются. Возвращает массив хотя бы из одной строки.
    local text = tostring(value or "")
    local words = {}
    for word in text:gmatch("%S+") do table.insert(words, word) end
    local lines, current = {}, ""
    -- Считает UTF-8 code points для контроля максимальной длины строки.
    local function utfLen(s)
        -- Подсчитывает UTF-8 кодовые точки в строке для проверки ширины строк.
        local n = 0
        for _ in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do n = n + 1 end
        return n
    end
    for _, word in ipairs(words) do
        local candidate = current == "" and word or (current .. " " .. word)
        if utfLen(candidate) <= maxChars then
            current = candidate
        else
            if current ~= "" then table.insert(lines, current) end
            current = word
            if utfLen(current) > maxChars then
                local part, count = "", 0
                for ch in current:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
                    part = part .. ch
                    count = count + 1
                    if count >= maxChars then
                        table.insert(lines, part)
                        part, count = "", 0
                    end
                end
                current = part
            end
        end
    end
    if current ~= "" then table.insert(lines, current) end
    if #lines == 0 then table.insert(lines, "") end
    return lines
end

--- Сохраняет историю покупок в папке сохранения игры (purchase_history.xml).
-- Используется штатный механизм FS25 (createXMLFile/saveXMLFile), а не require "json":
-- модуль json в FS25 недоступен как Lua-модуль, из-за чего запись молча не происходила.
function FarmShopPhone:savePurchaseHistory()
    -- Записывает purchaseHistory в purchase_history.xml текущего сейва штатными XML API.
    -- Нет результата; невалидная папка/ошибка логируется, запись не создаётся в другом слоте.
    local key = "purchaseHistory"
    local dir = FarmShopPhone:getSavegameDirectoryPath()
    if dir == nil or dir == "" then
        print("[FarmShopPhone][History] WARNING: savegame directory is unknown; history not saved.")
        return
    end
    local path = dir .. "/purchase_history.xml"
    local list = self.purchaseHistory or {}
    local ok, err = pcall(function()
        local xmlFile = createXMLFile(key, path, key)
        if xmlFile == nil or xmlFile == 0 then
            error("createXMLFile returned nil for " .. tostring(path))
        end
        setXMLInt(xmlFile, key .. "#count", #list)
        for i, entry in ipairs(list) do
            local p = string.format("%s.entry(%d)", key, i - 1)
            setXMLString(xmlFile, p .. "#store", tostring(entry.store or ""))
            setXMLString(xmlFile, p .. "#fulfillment", tostring(entry.fulfillment or ""))
            setXMLString(xmlFile, p .. "#itemNames", tostring(entry.itemNames or ""))
            setXMLString(xmlFile, p .. "#itemCount", tostring(entry.itemCount or ""))
            setXMLString(xmlFile, p .. "#packageType", tostring(entry.packageType or ""))
            setXMLFloat(xmlFile, p .. "#purchaseAmount", tonumber(entry.purchaseAmount) or 0)
            setXMLFloat(xmlFile, p .. "#deliveryFee", tonumber(entry.deliveryFee) or 0)
            setXMLFloat(xmlFile, p .. "#callFee", tonumber(entry.callFee) or 0)
            setXMLFloat(xmlFile, p .. "#total", tonumber(entry.total) or 0)
            setXMLInt(xmlFile, p .. "#year", math.floor(tonumber(entry.year) or 0))
            setXMLInt(xmlFile, p .. "#month", math.floor(tonumber(entry.month) or 0))
            setXMLInt(xmlFile, p .. "#day", math.floor(tonumber(entry.day) or 0))
            setXMLInt(xmlFile, p .. "#hour", math.floor(tonumber(entry.hour) or 0))
            setXMLInt(xmlFile, p .. "#minute", math.floor(tonumber(entry.minute) or 0))
            setXMLInt(xmlFile, p .. "#objectsCount", math.floor(tonumber(entry.objectsCount) or 0))
            setXMLInt(xmlFile, p .. "#orderedQuantity", math.floor(tonumber(entry.orderedQuantity) or 0))
            setXMLInt(xmlFile, p .. "#deliveredQuantity", math.floor(tonumber(entry.deliveredQuantity) or 0))
            setXMLInt(xmlFile, p .. "#sessionOrderId", math.floor(tonumber(entry.sessionOrderId) or 0))
            setXMLInt(xmlFile, p .. "#callContinuation", entry.callContinuation and 1 or 0)
            setXMLInt(xmlFile, p .. "#deliveryContinuation", entry.deliveryContinuation and 1 or 0)
        end
        saveXMLFile(xmlFile)
        delete(xmlFile)
    end)
    if ok then
    else
        print("[FarmShopPhone][History] ERROR: history not saved: " .. tostring(err))
    end
end

--- Загружает историю покупок из папки сохранения игры (purchase_history.xml).
-- Отсутствующий/битый файл не считается ошибкой: стартуем с пустой историей.
function FarmShopPhone:loadPurchaseHistory()
    -- Загружает XML в типизированные entries; повреждение/отсутствие даёт пустую историю.
    -- Исправляет известные legacy даты эвристикой, меняет historyRevision, возвращает bool.
    self.historyRevision = (self.historyRevision or 0) + 1
    local key = "purchaseHistory"
    local dir = FarmShopPhone:getSavegameDirectoryPath()
    if dir == nil or dir == "" then
        return false
    end
    local path = dir .. "/purchase_history.xml"
    if not fileExists(path) then
        self.purchaseHistory = {}
        return false
    end
    local xmlFile = loadXMLFile(key, path)
    if xmlFile == nil or xmlFile == 0 then
        print("[FarmShopPhone][History] Save file is corrupt; starting with empty history.")
        self.purchaseHistory = {}
        return false
    end
    local list = {}
    local i = 0
    while hasXMLProperty(xmlFile, string.format("%s.entry(%d)", key, i)) do
        local p = string.format("%s.entry(%d)", key, i)
        table.insert(list, {
            store = getXMLString(xmlFile, p .. "#store") or "",
            fulfillment = getXMLString(xmlFile, p .. "#fulfillment") or "pickup",
            itemNames = getXMLString(xmlFile, p .. "#itemNames") or "",
            itemCount = getXMLString(xmlFile, p .. "#itemCount") or "",
            packageType = getXMLString(xmlFile, p .. "#packageType") or "",
            purchaseAmount = getXMLFloat(xmlFile, p .. "#purchaseAmount") or 0,
            deliveryFee = getXMLFloat(xmlFile, p .. "#deliveryFee") or 0,
            callFee = getXMLFloat(xmlFile, p .. "#callFee") or 0,
            total = getXMLFloat(xmlFile, p .. "#total") or 0,
            year = getXMLInt(xmlFile, p .. "#year") or 0,
            month = getXMLInt(xmlFile, p .. "#month") or 0,
            day = getXMLInt(xmlFile, p .. "#day") or 0,
            hour = getXMLInt(xmlFile, p .. "#hour") or 0,
            minute = getXMLInt(xmlFile, p .. "#minute") or 0,
            objectsCount = getXMLInt(xmlFile, p .. "#objectsCount") or 0,
            orderedQuantity = getXMLInt(xmlFile, p .. "#orderedQuantity") or 0,
            deliveredQuantity = getXMLInt(xmlFile, p .. "#deliveredQuantity") or 0,
            sessionOrderId = getXMLInt(xmlFile, p .. "#sessionOrderId") or 0,
            callContinuation = (getXMLInt(xmlFile, p .. "#callContinuation") or 0) == 1,
            deliveryContinuation = (getXMLInt(xmlFile, p .. "#deliveryContinuation") or 0) == 1,
        })
        i = i + 1
    end
    delete(xmlFile)

    -- Older saves may contain undated purchases. A prior calendar bug also
    -- stored September purchases as October. Repair that known mixed legacy
    -- batch by purchase order: all but the latest three are August, latest
    -- three are September. This runs only when undated and next-month rows
    -- coexist; the corrected dates are persisted on the next game save.
    local currentYear, currentMonth = self:getCurrentGameTime()
    local undated = {}
    local nextMonth = currentMonth % 12 + 1
    local nextMonthYear = currentMonth == 12 and currentYear + 1 or currentYear
    local hasNextMonthRows = false
    for index, entry in ipairs(list) do
        if entry.month < 1 or entry.month > 12 then
            undated[#undated + 1] = index
        elseif entry.year < 1 then
            entry.year = currentYear
        end
        if entry.month == nextMonth and entry.year == nextMonthYear then
            hasNextMonthRows = true
        end
    end

    if #undated > 0 and hasNextMonthRows and #list >= 3 then
        local previousMonth = (currentMonth + 10) % 12 + 1
        local previousYear = currentMonth == 1 and currentYear - 1 or currentYear
        for index, entry in ipairs(list) do
            if index > #list - 3 then
                entry.month = currentMonth
                entry.year = currentYear
            else
                entry.month = previousMonth
                entry.year = previousYear
            end
            if entry.day < 1 then entry.day = 1 end
        end
    elseif #undated > 0 then
        local legacyMonth = currentMonth
        local legacyYear = currentYear
        if currentMonth == 9 and #undated >= 3 then
            legacyMonth = 8
        else
            legacyMonth = currentMonth - 1
            if legacyMonth == 0 then
                legacyMonth = 12
                legacyYear = math.max(1, currentYear - 1)
            end
        end
        local septemberCount = currentMonth == 9 and math.min(3, #undated) or 0
        for position, index in ipairs(undated) do
            local entry = list[index]
            if position > #undated - septemberCount then
                entry.month = currentMonth
                entry.year = currentYear
            else
                entry.month = legacyMonth
                entry.year = legacyYear
            end
            if entry.day < 1 then entry.day = 1 end
        end
    end

    self.purchaseHistory = list
    return #list > 0
end

--- Очищает историю покупок.
function FarmShopPhone:clearPurchaseHistory()
    -- Очищает память и инвалидирует UI rows; диск обновится только при следующем save hook.
    -- Очистка тоже только в памяти; на диск попадёт при следующем сохранении игры.
    self.purchaseHistory = {}
    self.historyRevision = (self.historyRevision or 0) + 1
end

--- Получает путь к папке сохранения игры для хранения истории.
-- Основной источник - missionInfo.savegameDirectory; запасной вариант считает номер
-- сохранения из missionInfo.savegameIndex (а не хардкод savegame1, иначе история
-- попадала бы в чужой слот при игре в savegame2/3/4).
function FarmShopPhone:getSavegameDirectoryPath()
    -- Возвращает directory активного сейва из missionInfo, запасной путь строит по index;
    -- нормализует separators и убирает конечные slash. Если путь неизвестен — nil.
    local info = g_currentMission ~= nil and g_currentMission.missionInfo or nil
    local dir = nil
    if info ~= nil then
        dir = info.savegameDirectory or info.savegameDirectoryPath
    end
    if (dir == nil or dir == "") and info ~= nil and info.savegameIndex ~= nil then
        dir = string.format("%ssavegame%d", getUserProfileAppPath(), info.savegameIndex)
    end
    if dir == nil or dir == "" then
        return nil
    end
    dir = tostring(dir):gsub("\\", "/")
    dir = dir:gsub("/+$", "")
    return dir
end


