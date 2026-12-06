--[=[
Файл: FarmShopPhoneUI.lua
Назначение: отрисовать телефон, список поставщиков, переключатели и журнал покупок.
Подсистема: визуальный слой; геометрию предоставляет FarmShopPhone:getUILayout,
а интерактивные прямоугольники и действия — FarmShopPhoneInput:getInteractiveElements.
Зависимости: общее состояние/локализация из FarmShopPhone.lua, история из того же ядра,
интерактивная навигация и список магазинов из Input/Stores.
Игровые API: Overlay, Utils.getFilename, renderText, setText*, drawFilledRect,
RenderText alignments, g_screenAspectRatio, HUD notifications, g_i18n.
Входные данные: phoneOpen, uiAssets, выбранный магазин, tab, history rows/scroll,
hover/pressed/focus и таблицы UI layout. Функции не меняют финансы и объекты игры.
Загрузка/удаление текстур управляет ресурсами; drawPhone вызывается каждый кадр,
прочие renderer helpers вызываются из него и переводят данные в графические команды.
]=]

-- Создаёт Overlay для каждого DDS в ui/textures. Возвращает true, если весь набор
-- доступен, false при недоступных API/ошибке хотя бы одной текстуры; повторный вызов
-- возвращает текущий uiAssetsReady. Создаёт self.uiAssets для последующего удаления.
function FarmShopPhone:loadUiAssets()
    if self.uiAssets ~= nil then
        return self.uiAssetsReady
    end

    self.uiAssets = {}
    self.uiAssetsReady = false

    if Overlay == nil or Utils == nil then
        return false
    end

    local dir = Utils.getFilename("ui/textures/", self.MOD_DIRECTORY)
    local names = {
        "tablet_frame_blue", "phone_screen_background", "phone_header_panel", "phone_content_panel", "phone_footer_panel", "phone_32",
        "call_button_wide", "call_button_red", "package_grey", "store_grey", "tractor_grey", "store_lime", "truck_lime", "check_lime",
        "history_lime", "history_grey"
    
    }

    local loaded = true
    for _, name in ipairs(names) do
        -- Только DDS: сжатые текстуры без предупреждений о размере.
        local ok, overlay = pcall(function()
            return Overlay.new(dir .. name .. ".dds", 0, 0, 0.1, 0.1)
        end)
        if ok and overlay ~= nil and overlay.overlayId ~= 0 then
            self.uiAssets[name] = overlay
        else
            loaded = false
        end
    end

    self.uiAssetsReady = loaded
    if not loaded then
        print("[FarmShopPhone] Some UI textures are missing; fallback drawing is used.")
    end
    return loaded
end

-- Удаляет overlays из self.uiAssets и сбрасывает ссылку/флаг готовности; нет результата.
-- Если набор не создан, безопасно завершает работу. Вызывается при выгрузке мода.
function FarmShopPhone:deleteUiAssets()
    if self.uiAssets == nil then
        return
    end

    for _, overlay in pairs(self.uiAssets) do
        if overlay ~= nil and overlay.delete ~= nil then
            overlay:delete()
        end
    end

    self.uiAssets = nil
    self.uiAssetsReady = false
end


-- Рисует overlay name в нормализованном прямоугольнике x/y/w/h. Возвращает false,
-- если ресурс отсутствует, иначе true после render(); вызывается всеми секциями UI.
function FarmShopPhone:drawTexture(name, x, y, w, h)
    local overlay = self.uiAssets ~= nil and self.uiAssets[name] or nil
    if overlay == nil or overlay.overlayId == 0 then
        return false
    end

    overlay:setPosition(x, y)
    overlay:setDimension(w, h)
    overlay:render()
    return true
end

-- Сдвигает storeScrollOffset, чтобы selectedStore был внутри числа видимых UI.rows.
-- Нет результата; меняет только прокрутку списка.
function FarmShopPhone:keepSelectionVisible()
    local rows = FarmShopPhone.UI.rows
    if self.selectedStore < self.storeScrollOffset then
        self.storeScrollOffset = self.selectedStore
    elseif self.selectedStore >= self.storeScrollOffset + rows then
        self.storeScrollOffset = math.max(1, self.selectedStore - rows + 1)
    end
end

-- Рисует квадратную иконку name в x/y с заданной высотой size; компенсирует aspect
-- отношением ширины size/aspect. Возвращает результат drawTexture.
function FarmShopPhone:drawIconSquare(name, x, y, size)
    local aspect = g_screenAspectRatio or (16.0 / 9.0)
    return self:drawTexture(name, x, y, size / aspect, size)
end

--- Рисует текст строго по центру заданного прямоугольника.
-- В FS25 вертикальное выравнивание задаётся отдельно от горизонтального
-- (см. dataS/scripts/gui/base/ButtonOverlay.lua:120-148).
function FarmShopPhone:drawCenteredText(value, x, y, w, h, size, r, g, b, a)
    -- value — текст; x/y/w/h — прямоугольник; size и RGBA — стиль. Рисует по центру,
    -- временно настраивает RenderText и затем восстанавливает alignment/color defaults.
    setTextColor(r, g, b, a)
    setTextAlignment(RenderText.ALIGN_CENTER)
    setTextVerticalAlignment(RenderText.VERTICAL_ALIGN_MIDDLE)
    -- Компенсация базовой линии, как в ButtonOverlay.lua:128 (textYOffsetFactor = 0.17).
    renderText(x + w * 0.5, y + h * 0.5 + size * 0.15, size, value)
    setTextVerticalAlignment(RenderText.VERTICAL_ALIGN_BASELINE)
    setTextAlignment(RenderText.ALIGN_LEFT)
    setTextColor(1, 1, 1, 1)
end

--- Рендерит текст, выровненный по левому краю с вертикальным центрированием.
function FarmShopPhone:drawLeftAlignedText(value, x, y, w, h, size, r, g, b, a)
    -- Та же сигнатура, что drawCenteredText; привязывает текст к левому краю и центру
    -- по вертикали. Возврата нет, состояние рендерера восстанавливается.
    setTextColor(r, g, b, a)
    setTextAlignment(RenderText.ALIGN_LEFT)
    setTextVerticalAlignment(RenderText.VERTICAL_ALIGN_MIDDLE)
    renderText(x, y + h * 0.5 + size * 0.15, size, value)
    setTextVerticalAlignment(RenderText.VERTICAL_ALIGN_BASELINE)
    setTextAlignment(RenderText.ALIGN_LEFT)
    setTextColor(1, 1, 1, 1)
end

--- Рендерит текст, выровненный по правому краю с вертикальным центрированием.
function FarmShopPhone:drawRightAlignedText(value, x, y, w, h, size, r, g, b, a)
    -- Та же сигнатура, что drawCenteredText; привязывает текст к правому краю и центру
    -- по вертикали. Возврата нет, состояние рендерера восстанавливается.
    setTextColor(r, g, b, a)
    setTextAlignment(RenderText.ALIGN_RIGHT)
    setTextVerticalAlignment(RenderText.VERTICAL_ALIGN_MIDDLE)
    renderText(x + w, y + h * 0.5 + size * 0.15, size, value)
    setTextVerticalAlignment(RenderText.VERTICAL_ALIGN_BASELINE)
    setTextAlignment(RenderText.ALIGN_LEFT)
    setTextColor(1, 1, 1, 1)
end

--- Подпись типа упаковки для колонки истории.
local PACKAGE_KEYS = {
    -- Соответствие стабильных package type из истории локализационным ключам.
    -- Неизвестный тип не теряется: packageLabel вернёт его как исходный текст.
    bag = "FSP_UI_PACKAGE_BAG",
    pallet = "FSP_UI_PACKAGE_PALLET",
    bigbag = "FSP_UI_PACKAGE_BIGBAG",
    piece = "FSP_UI_PACKAGE_PIECE"
}
-- Локализует список типов упаковки; неизвестные значения сохраняются исходным текстом,
-- nil/пустая строка отображаются как тире.
local function packageLabel(value)
    -- Преобразует comma-separated типы упаковки в локализованные подписи; nil/пусто -> "-".
    -- Возвращает строку для истории, не меняя исходную запись.
    if value == nil or value == "" then
        return "-"
    end
    local labels = {}
    for package in tostring(value):gmatch("[^,]+") do
        package = package:match("^%s*(.-)%s*$")
        local key = PACKAGE_KEYS[package]
        table.insert(labels, key ~= nil and FarmShopPhone:getText(key) or package)
    end
    return table.concat(labels, ", ")
end

-- Форматирует число с пробелами тысяч, запятой, двумя десятичными знаками и евро.
-- Некорректное/отсутствующее число трактуется как 0; отрицательная сумма сохраняет знак.
local function formatHistoryMoney(value)
    local v = tonumber(value) or 0
    local sign = v < 0 and "-" or ""
    v = math.abs(v)
    local intPart = math.floor(v)
    local frac = math.floor((v - intPart) * 100 + 0.5)
    if frac >= 100 then
        intPart = intPart + 1
        frac = 0
    end
    local digits = tostring(intPart)
    local grouped = digits:reverse():gsub("(%d%d%d)", "%1 "):reverse():gsub("^ ", "")
    return string.format("%s%s,%02d €", sign, grouped, frac)
end

-- Локализует строковый ключ FSP_*; обычное сообщение возвращает как есть, nil -> "".
-- Результат — строка, игровое состояние не меняется.
local function localizeReason(reason)
    if type(reason) == "string" and reason:sub(1, 4) == "FSP_" then
        return FarmShopPhone:getText(reason)
    end
    return reason or ""
end

-- Показывает критическое уведомление для reason (ключ FSP_* или текст); nil заменяется
-- FSP_DELIVERY_UNSAFE. При отсутствующем HUD ничего не делает.
function FarmShopPhone:showDeliveryError(reason)
    if g_currentMission ~= nil and g_currentMission.hud ~= nil then
        local text = reason ~= nil and localizeReason(reason)
            or FarmShopPhone:getText("FSP_DELIVERY_UNSAFE")
        g_currentMission.hud:addSideNotification(FSBaseMission.INGAME_NOTIFICATION_CRITICAL,
            text, nil, GuiSoundPlayer.SOUND_SAMPLES.ERROR)
    end
end

-- Показывает информационное уведомление по key; без HUD пропускает вызов, результата нет.
function FarmShopPhone:showDeliverySuccess(key)
    if g_currentMission ~= nil and g_currentMission.hud ~= nil then
        local text = localizeReason(key)
        g_currentMission.hud:addSideNotification(FSBaseMission.INGAME_NOTIFICATION_INFO,
            text, nil, GuiSoundPlayer.SOUND_SAMPLES.NOTIFICATION)
    end
end

-- Показывает итог для kind=delivery или pickup и orderStoreName; warningKey добавляет
-- локализованное предупреждение. Без миссии/HUD прекращает работу.
function FarmShopPhone:notifyOrderResult(kind, warningKey)
    if g_currentMission == nil or g_currentMission.hud == nil then
        return
    end

    local text
    if kind == "delivery" then
        text = FarmShopPhone:getText("FSP_DELIVERY_DONE")
    else
        text = string.format(FarmShopPhone:getText("FSP_ORDER_PICKUP_DONE"), self.orderStoreName or "")
    end

    if warningKey ~= nil then
        text = text .. " (" .. FarmShopPhone:getText(warningKey) .. ")"
    end

    g_currentMission.hud:addSideNotification(FSBaseMission.INGAME_NOTIFICATION_INFO,
        text, nil, GuiSoundPlayer.SOUND_SAMPLES.NOTIFICATION)
end



-- Возвращает ключ иконки по kind: package для паллетной точки, tractor для техники,
-- store для остальных типов; вызывается при рисовании строк магазинов.
local function storeIconName(kind)
    if kind == "palletBuying" then
        return "package_grey"
    elseif kind == "vehicleBuying" or kind == "vehicleSelling" then
        return "tractor_grey"
    end
    return "store_grey"
end

-- Главный renderer телефона и панели истории; читает layout/model и отправляет команды
-- отрисовки, не меняя заказные данные.
function FarmShopPhone:drawPhone()
    -- Главный renderer кадра. Читает phoneOpen/UI state/layout, рисует рамки, магазины,
    -- fulfillment, кнопку вызова и при необходимости историю с месяцами/строками/суммами.
    -- Нет результата и не меняет бизнес-состояния; только отправляет команды рендереру.
    if not self.phoneOpen then
        return
    end

    local ui = FarmShopPhone.UI
    local textured = self.uiAssetsReady
    local layout = self:getUILayout()
    local main = layout.left
    local hist = layout.hist
    local ctl = layout.controls
    local isHistory = layout.isHistory

    -- Рамка левого экрана - штатная текстура планшета.
    if textured then
        self:drawTexture("tablet_frame_blue", main.frameX, main.frameY, main.frameW, main.frameH)
    else
        drawFilledRect(main.frameX, main.frameY, main.frameW, main.frameH, 0.10, 0.13, 0.16, 1)
    end

    -- Правый экран - НЕ vtoroy планшет: отдельный независимый контейнер с собственной рамкой.
    if isHistory and hist ~= nil then
        if textured then
            self:drawTexture("phone_screen_background", hist.frameX, hist.frameY, hist.frameW, hist.frameH)
        else
            drawFilledRect(hist.frameX, hist.frameY, hist.frameW, hist.frameH, 0.10, 0.13, 0.16, 1)
        end
        -- Рамка правого окна намеренно не рисуется (чистый фон без обводки).
    end

    -- Фон экрана и три панели (шапка / контент / подвал) для левого окна.
    local function drawShell(p, withPhoneIcon)
        -- Рисует контейнер p фоновыми цветами или DDS-панелями; опционально добавляет
        -- иконку телефона. Используется для основного экрана и правой панели истории.
        if not textured then
            drawFilledRect(p.screenX, p.screenY, p.screenW, p.screenH, 0.025, 0.035, 0.05, 0.96)
            drawFilledRect(p.innerX, p.headerY, p.innerW, p.headerH, 0.13, 0.16, 0.17, 1)
            drawFilledRect(p.innerX, p.contentY, p.innerW, p.contentH, 0.09, 0.11, 0.12, 1)
            drawFilledRect(p.innerX, p.footerY, p.innerW, p.footerH, 0.13, 0.16, 0.17, 1)
        else
            self:drawTexture("phone_screen_background", p.screenX, p.screenY, p.screenW, p.screenH)
            self:drawTexture("phone_header_panel", p.innerX, p.headerY, p.innerW, p.headerH)
            self:drawTexture("phone_content_panel", p.innerX, p.contentY, p.innerW, p.contentH)
            self:drawTexture("phone_footer_panel", p.innerX, p.footerY, p.innerW, p.footerH)
            if withPhoneIcon then
                self:drawIconSquare("phone_32", p.innerX + ui.pad, p.headerY + 0.018, 0.035)
            end
        end
    end

    drawShell(main, true)
    if isHistory and hist ~= nil then
        drawShell(hist, false)
    end

    -- === ЛЕВЫЙ ЭКРАН: ШАПКА ===
    self:drawCenteredText(FarmShopPhone:getText("FSP_UI_TITLE"),
        main.innerX, main.headerY + 0.036, main.innerW, 0.036, 0.021, 0.72, 0.95, 0.29, 1)
    self:drawCenteredText(FarmShopPhone:getText("FSP_UI_SUBTITLE"),
        main.innerX, main.headerY + 0.004, main.innerW, 0.03, 0.013, 0.62, 0.62, 0.62, 1)

    -- === СПИСОК ПОСТАВЩИКОВ ===
    self:drawCenteredText(FarmShopPhone:getText("FSP_UI_SHOPS"),
        main.innerX, main.contentY + main.contentH - 0.03, main.innerW, 0.026, 0.016, 0.72, 0.95, 0.29, 1)

    local firstIndex = self.storeScrollOffset
    local lastIndex = math.min(#self.stores, firstIndex + ui.rows - 1)
    local rowH = ui.rowH
    local listX = main.innerX + 0.006
    local listContentW = main.innerW - 0.012

    if #self.stores == 0 then
        setTextColor(0.94, 0.73, 0.29, 1)
        renderText(listX + 0.012, ctl.listTop - 0.022, 0.015, FarmShopPhone:getText("FSP_NO_STORES"))
        setTextColor(1, 1, 1, 1)
    else
        for i = firstIndex, lastIndex do
            local rowY = ctl.listTop - (i - firstIndex + 1) * rowH
            local selected = i == self.selectedStore
            local hovered = self.hoverId == "store_" .. i
            local focused = self.focusIndex == (i - firstIndex + 1)

            local r, g, b
            if selected then
                r, g, b = 0.17, 0.22, 0.13
            elseif self.pressedId == "store_" .. i then
                r, g, b = 0.20, 0.28, 0.12
            elseif hovered then
                r, g, b = 0.16, 0.20, 0.22
            else
                r, g, b = 0.13, 0.16, 0.17
            end

            drawFilledRect(listX, rowY, listContentW, rowH - 0.003, r, g, b, 1)
            if selected then
                drawFilledRect(listX, rowY, 0.004, rowH - 0.003, 0.72, 0.95, 0.29, 1)
            elseif focused then
                drawFilledRect(listX + listContentW - 0.004, rowY, 0.004, rowH - 0.003, 0.72, 0.95, 0.29, 1)
            end

            if textured then
                self:drawIconSquare(storeIconName(self.stores[i].kind),
                    listX + 0.008, rowY + (rowH - 0.022) * 0.5, 0.022)
            end
            if selected then
                setTextColor(0.72, 0.95, 0.29, 1)
            else
                setTextColor(1, 1, 1, 1)
            end
            renderText(listX + 0.036, rowY + 0.0195, 0.015,
                FarmShopPhone:limitUtf8(self.stores[i].name, 28))
            setTextColor(1, 1, 1, 1)
        end

        if #self.stores > ui.rows then
            local trackW = ui.scrollW
            local trackX = listX + listContentW - trackW - 0.003
            local trackH = ui.rows * rowH
            local trackY = ctl.listTop - trackH
            drawFilledRect(trackX, trackY, trackW, trackH, 0.16, 0.19, 0.20, 1)
            local thumbH = math.max(0.03, trackH * ui.rows / #self.stores)
            local progress = (self.storeScrollOffset - 1) / math.max(1, #self.stores - ui.rows)
            drawFilledRect(trackX, trackY + (trackH - thumbH) * (1.0 - progress), trackW, thumbH,
                0.72, 0.95, 0.29, 1)
        end
    end

    -- === ПЕРЕКЛЮЧАТЕЛЬСПОСОБА ПОЛУЧЕНИЯ (сразу под списком) ===
    local cardW, cardH, cardGap = ctl.cardW, ctl.cardH, ctl.cardGap
    local cardY = ctl.cardY
    local cardX = ctl.cardX
    local deliveryX = cardX + cardW + cardGap
    local hasStore = #self.stores > 0
    local pickupSelected = self.fulfillment == "pickup"
    local deliverySelected = self.fulfillment == "delivery"
    local rowsShown = math.max(0, lastIndex - firstIndex + 1)
    local focusPickup = self.focusIndex == rowsShown + 1
    local focusDelivery = self.focusIndex == rowsShown + 2

    -- Рисует pickup/delivery карточку с состояниями selection/hover/press/focus/disabled.
    local function drawCard(x, selected, hovered, pressed, focused, enabled)
        -- Рисует одну карточку pickup/delivery с цветом и маркером текущего состояния.
        -- Аргументы — координата x и пять bool-состояний; размеры берёт из внешнего layout.
        local r, g, b
        if not enabled then
            r, g, b = 0.10, 0.11, 0.12
        elseif selected then
            r, g, b = 0.17, 0.22, 0.13
        elseif pressed then
            r, g, b = 0.20, 0.28, 0.12
        elseif hovered then
            r, g, b = 0.16, 0.20, 0.22
        else
            r, g, b = 0.13, 0.16, 0.17
        end
        drawFilledRect(x, cardY, cardW, cardH, r, g, b, 1)
        if selected then
            drawFilledRect(x, cardY, 0.004, cardH, 0.72, 0.95, 0.29, 1)
        elseif focused and enabled then
            drawFilledRect(x + cardW - 0.004, cardY, 0.004, cardH, 0.72, 0.95, 0.29, 1)
        end
    end

    drawCard(cardX, pickupSelected, self.hoverId == "pickup", self.pressedId == "pickup", focusPickup, hasStore)
    drawCard(deliveryX, deliverySelected, self.hoverId == "delivery", self.pressedId == "delivery", focusDelivery, hasStore)

    if textured then
        self:drawIconSquare("store_lime", cardX + 0.006, cardY + 0.014, 0.022)
        self:drawIconSquare("truck_lime", deliveryX + 0.006, cardY + 0.014, 0.022)
        if pickupSelected then
            self:drawIconSquare("check_lime", cardX + cardW - 0.028, cardY + 0.015, 0.02)
        end
        if deliverySelected then
            self:drawIconSquare("check_lime", deliveryX + cardW - 0.028, cardY + 0.015, 0.02)
        end
    end

    local cardIconW = 0.022 / (g_screenAspectRatio or (16.0 / 9.0))
    setTextAlignment(RenderText.ALIGN_LEFT)
    setTextVerticalAlignment(RenderText.VERTICAL_ALIGN_MIDDLE)
    setTextColor(pickupSelected and 0.72 or 1, pickupSelected and 0.95 or 1,
        pickupSelected and 0.29 or 1, 1)
    renderText(cardX + 0.006 + cardIconW + 0.008, cardY + cardH * 0.5 + 0.005,
        0.011, FarmShopPhone:getText("FSP_UI_PICKUP_TINY"))
    setTextColor(deliverySelected and 0.72 or 1, deliverySelected and 0.95 or 1,
        deliverySelected and 0.29 or 1, 1)
    renderText(deliveryX + 0.006 + cardIconW + 0.008, cardY + cardH * 0.5 + 0.005,
        0.011, FarmShopPhone:getText("FSP_UI_DELIVERY_TINY"))
    setTextVerticalAlignment(RenderText.VERTICAL_ALIGN_BASELINE)
    setTextColor(1, 1, 1, 1)

    -- Комиссия - строго под переключателем.
    self:drawCenteredText(FarmShopPhone:getText("FSP_UI_FEE"),
        main.innerX, ctl.feeY, main.innerW, 0.02, 0.01, 0.94, 0.73, 0.29, 1)

    -- === ЗЕЛЁНАЯ КНОПКА ПОДТВЕРЖДЕНИЯ (в контенте, над футером) ===
    local buttonX, buttonY = ctl.buttonX, ctl.buttonY
    local buttonW, buttonH = ctl.buttonW, ctl.buttonH
    local callHovered = self.hoverId == "call"
    local callPressed = self.pressedId == "call"
    local callActive = callPressed and hasStore

    if textured then
        self:drawTexture(callActive and "call_button_red" or "call_button_wide",
            buttonX, buttonY, buttonW, buttonH)
    else
        if callActive then
            drawFilledRect(buttonX, buttonY, buttonW, buttonH, 0.95, 0.30, 0.25, 1)
        else
            drawFilledRect(buttonX, buttonY, buttonW, buttonH,
                hasStore and 0.72 or 0.35, hasStore and 0.95 or 0.40,
                hasStore and 0.29 or 0.20, 1)
        end
    end
    if not hasStore then
        drawFilledRect(buttonX, buttonY, buttonW, buttonH, 0.06, 0.07, 0.08, 0.55)
    elseif callHovered and not callActive then
        drawFilledRect(buttonX, buttonY, buttonW, buttonH, 1, 1, 1, 0.10)
    end

    -- Иконка истории - под кнопкой вызова.
    local histIconX, histIconY, histIconSize = ctl.histIconX, ctl.histIconY, ctl.histIconSize
    local histHovered = self.hoverId == "history_icon"
    local histPressed = self.pressedId == "history_icon"
    if textured then
        self:drawIconSquare(histHovered and "history_lime" or "history_grey",
            histIconX, histIconY, histIconSize)
    else
        if histPressed then
            drawFilledRect(histIconX, histIconY, histIconSize, histIconSize, 0.95, 0.30, 0.25, 1)
        else
            drawFilledRect(histIconX, histIconY, histIconSize, histIconSize,
                histHovered and 0.72 or 0.35, histHovered and 0.95 or 0.40,
                histHovered and 0.29 or 0.20, 1)
        end
    end

    -- Подсказки - в самом низу левого футера (кнопки там больше нет, наложений нет).
    self:drawCenteredText(FarmShopPhone:getText("FSP_UI_HINT_1"),
        main.innerX, ctl.hint1Y, main.innerW, 0.022, 0.011, 0.62, 0.62, 0.62, 1)
    self:drawCenteredText(FarmShopPhone:getText("FSP_UI_HINT_2"),
        main.innerX, ctl.hint2Y, main.innerW, 0.022, 0.011, 0.62, 0.62, 0.62, 1)
    self:drawCenteredText(FarmShopPhone:getText("FSP_UI_HINT_3"),
        main.innerX, ctl.hint3Y, main.innerW, 0.022, 0.011, 0.62, 0.62, 0.62, 1)

    -- === ПРАВЫЙ ЭКРАН: ИСТОРИЯ ===
    if isHistory and hist ~= nil and layout.histHeader ~= nil then
        local hh = layout.histHeader
        local hl = layout.histList
        local hf = layout.histFooter

        -- 1. ВЕРХНЯЯ ПЛАШКА: заголовок + шапка таблицы.
        self:drawCenteredText(FarmShopPhone:getText("FSP_UI_HISTORY_TITLE"),
            hh.colX, hh.titleY, hh.colW, 0.036, 0.021, 0.72, 0.95, 0.29, 1)

        -- Шапка использует ту же сетку, что и строки данных (HISTORY_COLUMNS).
        local columns = FarmShopPhone.HISTORY_COLUMNS
        for _, col in ipairs(columns) do
            local x = hh.colX + hh.colW * col.start
            local w = hh.colW * col.span
            local label = FarmShopPhone:getText(col.key)
            if col.align == "left" then
                self:drawLeftAlignedText(label, x + col.pad, hh.headerY,
                    w - col.pad * 2, hh.headerH, col.headerSize, 0.85, 0.95, 0.45, 1)
            elseif col.align == "center" then
                self:drawCenteredText(label, x, hh.headerY, w, hh.headerH,
                    col.headerSize, 0.85, 0.95, 0.45, 1)
            else
                self:drawRightAlignedText(label, x, hh.headerY,
                    w - col.pad, hh.headerH, col.headerSize, 0.85, 0.95, 0.45, 1)
            end
        end

        -- 2. СРЕДНЯЯ ОБЛАСТЬ: строки сгруппированы по месяцам (аккордеон).
        local rows = FarmShopPhone:buildHistoryRows()
        local hasHist = (self.purchaseHistory and #self.purchaseHistory > 0)
        if not hasHist then
            local emptyY = hl.topY - (hl.topY - hl.bottomY) * 0.5 - 0.015
            self:drawCenteredText(FarmShopPhone:getText("FSP_UI_HISTORY_EMPTY"),
                hh.colX, emptyY, hh.colW, 0.03, 0.016, 0.62, 0.62, 0.62, 1)
        else
            -- Одна строка в виде "воздуха": исключаем её из числа видимых.
            local maxVisible = math.max(1, math.floor((hl.topY - hl.bottomY) / hl.rowH) - 1)
            FarmShopPhone:clampHistoryScroll(maxVisible, #rows)
            local offset = FarmShopPhone.historyScrollOffset or 0
            local visibleCount = math.min(maxVisible, #rows - offset)
            local topPad = hl.rowH * 0.5
            local rowH = hl.rowH

            for vi = 0, visibleCount - 1 do
                local row = rows[offset + vi + 1]
                if row ~= nil then
                    local entryY = hl.topY - topPad - (vi + 1) * rowH
                    local hovered = false
                    if row.kind == "month" then
                        hovered = self.hoverId == row.hoverId
                        drawFilledRect(hist.innerX + 0.005, entryY, hist.innerW - 0.01,
                            rowH - 0.002, hovered and 0.20 or 0.14, hovered and 0.24 or 0.18,
                            hovered and 0.16 or 0.12, 1)
                        self:drawCenteredText(row.label, hist.innerX + 0.005, entryY,
                            hist.innerW - 0.01, rowH - 0.002, 0.012,
                            0.85, 0.95, 0.45, 1)
                        -- Сумма месяца строго по правому краю - синхронно с колонкой "Итого".
                        self:drawRightAlignedText(formatHistoryMoney(row.total),
                            hh.colX, entryY, hh.colW, rowH - 0.002, 0.012,
                            0.85, 0.95, 0.45, 1)
                    else
                        local entry = row.entry
                        hovered = self.hoverId == row.hoverId
                        local isEven = (vi % 2 == 0)
                        local bgR, bgG, bgB = 0.08, 0.10, 0.11
                        if not isEven then bgR, bgG, bgB = 0.10, 0.12, 0.14 end
                        if hovered then bgR, bgG, bgB = 0.16, 0.20, 0.22 end
                        drawFilledRect(hist.innerX + 0.005, entryY, hist.innerW - 0.01,
                            rowH - 0.002, bgR, bgG, bgB, 1)
                        if (entry.sessionOrderId or 0) > 0 then
                            -- Тонкая полоска слева объединяет строки одной сессии звонка.
                            local stripe = (entry.sessionOrderId % 2 == 0)
                                and 0.16 or 0.20
                            drawFilledRect(hist.innerX + 0.005, entryY, 0.003,
                                rowH - 0.002, stripe, stripe + 0.16, stripe + 0.13, 1)
                        end

                        -- Магазин
                        local cStore = columns[1]
                        local xStore = hh.colX + hh.colW * cStore.start
                        local wStore = hh.colW * cStore.span
                        self:drawLeftAlignedText(
                            FarmShopPhone:limitUtf8(entry.store or "", 22),
                            xStore + cStore.pad, entryY,
                            wStore - cStore.pad * 2, rowH, 0.011, 1, 1, 1, 1)
                        -- Способ получения
                        local fulfillmentText = entry.fulfillment == "pickup"
                            and FarmShopPhone:getText("FSP_UI_HISTORY_PICKUP")
                            or FarmShopPhone:getText("FSP_UI_HISTORY_DELIVERY_TYPE")
                        local cFul = columns[2]
                        local xFul = hh.colX + hh.colW * cFul.start
                        local wFul = hh.colW * cFul.span
                        self:drawLeftAlignedText(fulfillmentText,
                            xFul + cFul.pad, entryY,
                            wFul - cFul.pad * 2, rowH, 0.010, 0.85, 0.9, 0.95, 1)
                        -- Товар: перенос по словам, 3 строки максимум
                        local itemLines = row.itemLines or {}
                        local maxLines = math.min(2, #itemLines)
                        local lineH = 0.014
                        local blockH = maxLines * lineH
                        local blockY = entryY + (rowH - blockH) * 0.5
                        local cItems = columns[3]
                        local xItems = hh.colX + hh.colW * cItems.start
                        local wItems = hh.colW * cItems.span
                        -- Ось Y в GIANTS идёт снизу вверх: первая строка должна
                        -- быть самой ВЕРХНЕЙ, поэтому вычитаем шаг строки.
                        local baseY = blockY + blockH - lineH
                        for li = 1, maxLines do
                            self:drawLeftAlignedText(itemLines[li],
                                xItems + cItems.pad,
                                baseY - (li - 1) * lineH, wItems - cItems.pad * 2,
                                lineH, 0.0105,
                                hovered and 0.72 or 0.9, hovered and 0.95 or 0.95,
                                hovered and 0.29 or 0.9, 1)
                        end
                        -- Количество и упаковка (агрегированные при записи чека).
                        local cCount = columns[4]
                        local countText = tostring(entry.itemCount or "")
                        local ordered = tonumber(entry.orderedQuantity) or 0
                        local delivered = tonumber(entry.deliveredQuantity) or 0
                        if ordered > delivered and delivered > 0 then
                            countText = tostring(delivered) .. "/" .. tostring(ordered)
                        end
                        self:drawCenteredText(countText,
                            hh.colX + hh.colW * cCount.start, entryY,
                            hh.colW * cCount.span, rowH, 0.011, 0.9, 0.95, 0.9, 1)
                        local cPack = columns[5]
                        self:drawLeftAlignedText(packageLabel(entry.packageType),
                            hh.colX + hh.colW * cPack.start + cPack.pad, entryY,
                            hh.colW * cPack.span - cPack.pad * 2, rowH, 0.010,
                            0.85, 0.9, 0.95, 1)

                        -- Доставка / Звонок / Итого
                        local money = {
                            { col = columns[6], value = (entry.deliveryFee and entry.deliveryFee > 0)
                                and formatHistoryMoney(entry.deliveryFee)
                                or (entry.deliveryContinuation and "↑" or "") },
                            { col = columns[7], value = (entry.callFee and entry.callFee > 0)
                                and formatHistoryMoney(entry.callFee)
                                or (entry.callContinuation and "↑" or "") },
                            { col = columns[8], value = formatHistoryMoney(entry.total or 0) }
                        }
                        for mi, cell in ipairs(money) do
                            local x = hh.colX + hh.colW * cell.col.start
                            local w = hh.colW * cell.col.span
                            if mi == 3 then
                                self:drawRightAlignedText(cell.value, x, entryY, w - cell.col.pad, rowH, 0.012,
                                    0.95, 0.85, 0.20, 1)
                            else
                                self:drawRightAlignedText(cell.value, x, entryY, w - cell.col.pad, rowH, 0.011,
                                    0.9, 0.95, 0.9, 1)
                            end
                        end
                    end
                end
            end

            -- Полоса прокрутки: появляется только если строк больше, чем вмещает область.
            if #rows > maxVisible then
                local trackX = hh.colX + hh.colW - 0.004
                local trackY = hl.bottomY
                local trackH = hl.topY - hl.bottomY
                drawFilledRect(trackX, trackY, 0.002, trackH, 0.18, 0.22, 0.24, 1)
                local thumbH = math.max(0.03, trackH * maxVisible / #rows)
                local thumbY = trackY + (trackH - thumbH) * (offset / math.max(1, #rows - maxVisible))
                drawFilledRect(trackX, thumbY, 0.002, thumbH, 0.72, 0.95, 0.29, 1)
            end
        end

        
        -- 3. НИЖНЯЯ ПЛАШКА: подсказки слева, "Закрыть" по центру, очистка справа.
        setTextColor(0.62, 0.62, 0.62, 1)
        renderText(hist.innerX + 0.02, hf.hint1Y, 0.011,
            FarmShopPhone:getText("FSP_UI_HINT_HISTORY_1"))
        renderText(hist.innerX + 0.02, hf.hint2Y, 0.011,
            FarmShopPhone:getText("FSP_UI_HINT_HISTORY_2"))
        setTextColor(1, 1, 1, 1)

        -- Единая палитра для обеих кнопок. Резервные значения - на случай,
        -- если константы мода не загрузились.
        local red = FarmShopPhone.HISTORY_BUTTON_RED or { 0.86, 0.16, 0.13, 1 }
        local redHover = FarmShopPhone.HISTORY_BUTTON_RED_HOVER or { 0.98, 0.22, 0.18, 1 }
        local redPressed = FarmShopPhone.HISTORY_BUTTON_RED_PRESSED or { 0.98, 0.22, 0.18, 1 }

        -- Обе кнопки рисуются одним и тем же профилем: сплошной заливкой
        -- со скруглёнными углами, без текстур и иконок.
        -- Одна монолитная заливка: две перекрывающиеся полосы давали
        -- рваную нижнюю кромку из-за субпиксельного округления.
        local function drawButton(x, y, w, h, color)
            -- Вспомогательная заливка прямоугольной кнопки одним RGBA-цветом; действия
            -- нажатия находятся в Input, эта функция отвечает только за изображение.
            drawFilledRect(x, y, w, h, color[1], color[2], color[3], color[4])
        end

        local xHovered = self.hoverId == "history_close"
        local xPressed = self.pressedId == "history_close"
        local closeColor = xPressed and redPressed or (xHovered and redHover or red)
        drawButton(hf.closeX, hf.closeY, hf.closeW, hf.closeH, closeColor)
        self:drawCenteredText(FarmShopPhone:getText("FSP_UI_HISTORY_CLOSE"),
            hf.closeX, hf.closeY, hf.closeW, hf.closeH, 0.012, 1, 1, 1, 1)

        local cHovered = self.hoverId == "history_clear"
        local cPressed = self.pressedId == "history_clear"
        local clearColor = cPressed and redPressed or (cHovered and redHover or red)
        drawButton(hf.clearX, hf.clearY, hf.clearW, hf.clearH, clearColor)

        local now = g_currentMission ~= nil and g_currentMission.time or 0
        local holdMs = self.historyHoldMs or 0
        local hintActive = (self.historyClearHintUntil or 0) > now
        if holdMs > 0 or hintActive then
            self:drawCenteredText(FarmShopPhone:getText("FSP_UI_HISTORY_CLEAR_HOLDING"),
                hf.clearX, hf.clearY, hf.clearW, hf.clearH, 0.0095, 1, 1, 1, 1)
        else
            -- Верхняя и нижняя половины кнопки равны: отступы сверху и снизу симметричны.
            self:drawCenteredText(FarmShopPhone:getText("FSP_UI_HISTORY_CLEAR_LABEL"),
                hf.clearX, hf.clearY + hf.clearH * 0.5, hf.clearW, hf.clearH * 0.5, 0.0092, 1, 1, 1, 1)
            self:drawCenteredText(FarmShopPhone:getText("FSP_UI_HISTORY_CLEAR_LABEL_2"),
                hf.clearX, hf.clearY, hf.clearW, hf.clearH * 0.5, 0.0092, 1, 1, 1, 1)
        end

        if hintActive then
            -- Короткая подпись строго над кнопкой и внутри нижней плашки.
            local warnH = 0.018
            local buttonCenter = hf.clearX + hf.clearW * 0.5
            local minX = hist.innerX + 0.02
            local maxRight = hist.innerX + hist.innerW - 0.02
            local half = math.min(buttonCenter - minX, maxRight - buttonCenter)
            local warnW = math.min(0.30, math.max(hf.clearW, half * 2))
            local warnX = buttonCenter - warnW * 0.5
            local footerTop = hist.footerY + hist.footerH
            local warnY = math.min(hf.clearY + hf.clearH + 0.004,
                footerTop - warnH - 0.002)
            setTextColor(0.95, 0.85, 0.29, 1)
            self:drawCenteredText(FarmShopPhone:getText("FSP_UI_HISTORY_CLEAR_HOLD"),
                warnX, warnY, warnW, warnH, 0.0105, 0.95, 0.85, 0.29, 1)
            setTextColor(1, 1, 1, 1)
        end
        if holdMs > 0 then
            local progress = math.min(1, holdMs / FarmShopPhone.HISTORY_CLEAR_HOLD_MS)
            drawFilledRect(hf.clearX, hf.clearY - 0.006, hf.clearW * progress, 0.003,
                0.72, 0.95, 0.29, 1)
        end
    end
end
