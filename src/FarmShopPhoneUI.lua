-- FarmShopPhoneUI.lua — модуль интерфейса FS25 Farm Shop Phone.
-- Использует общий объект FarmShopPhone.

--- Загружает текстуры интерфейса из папки мода (палитра UI Kit).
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
        -- Сначала пробуем сжатый DDS (нет предупреждений о размере), затем PNG как запасной вариант.
        local ok, overlay = pcall(function()
            return Overlay.new(dir .. name .. ".dds", 0, 0, 0.1, 0.1)
        end)
        if not (ok and overlay ~= nil and overlay.overlayId ~= 0) then
            ok, overlay = pcall(function()
                return Overlay.new(dir .. name .. ".png", 0, 0, 0.1, 0.1)
            end)
        end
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

--- Освобождает загруженные текстуры интерфейса.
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


--- Рисует текстуру из UI Kit в заданных нормализованных координатах.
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

--- Поддерживает выбранную строку в видимой области списка.
function FarmShopPhone:keepSelectionVisible()
    local rows = FarmShopPhone.UI.rows
    if self.selectedStore < self.storeScrollOffset then
        self.storeScrollOffset = self.selectedStore
    elseif self.selectedStore >= self.storeScrollOffset + rows then
        self.storeScrollOffset = math.max(1, self.selectedStore - rows + 1)
    end
end

--- Рисует квадратную иконку с учётом соотношения сторон экрана.
function FarmShopPhone:drawIconSquare(name, x, y, size)
    local aspect = g_screenAspectRatio or (16.0 / 9.0)
    return self:drawTexture(name, x, y, size / aspect, size)
end

--- Рисует текст строго по центру заданного прямоугольника.
-- В FS25 вертикальное выравнивание задаётся отдельно от горизонтального
-- (см. dataS/scripts/gui/base/ButtonOverlay.lua:120-148).
function FarmShopPhone:drawCenteredText(value, x, y, w, h, size, r, g, b, a)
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
    setTextColor(r, g, b, a)
    setTextAlignment(RenderText.ALIGN_RIGHT)
    setTextVerticalAlignment(RenderText.VERTICAL_ALIGN_MIDDLE)
    renderText(x + w, y + h * 0.5 + size * 0.15, size, value)
    setTextVerticalAlignment(RenderText.VERTICAL_ALIGN_BASELINE)
    setTextAlignment(RenderText.ALIGN_LEFT)
    setTextColor(1, 1, 1, 1)
end

--- Форматирует деньги для таблицы истории: «54 608,00 €» (без двойного символа валюты).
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

--- Локализует причину, переданную как ключ FSP_*, либо возвращает текст как есть.
local function localizeReason(reason)
    if type(reason) == "string" and reason:sub(1, 4) == "FSP_" then
        return FarmShopPhone:getText(reason)
    end
    return reason or ""
end

--- Показывает уведомление об ошибке доставки.
function FarmShopPhone:showDeliveryError(reason)
    if g_currentMission ~= nil and g_currentMission.hud ~= nil then
        local text = reason ~= nil and localizeReason(reason)
            or FarmShopPhone:getText("FSP_DELIVERY_UNSAFE")
        g_currentMission.hud:addSideNotification(FSBaseMission.INGAME_NOTIFICATION_CRITICAL,
            text, nil, GuiSoundPlayer.SOUND_SAMPLES.ERROR)
    end
end

--- Показывает уведомление об успешном выборе/размещении доставки.
function FarmShopPhone:showDeliverySuccess(key)
    if g_currentMission ~= nil and g_currentMission.hud ~= nil then
        local text = localizeReason(key)
        g_currentMission.hud:addSideNotification(FSBaseMission.INGAME_NOTIFICATION_INFO,
            text, nil, GuiSoundPlayer.SOUND_SAMPLES.NOTIFICATION)
    end
end

--- Показывает итоговое уведомление заказа (ТЗ §2, экран 5).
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



--- Иконка типа поставщика для строки списка.
local function storeIconName(kind)
    if kind == "palletBuying" then
        return "package_grey"
    elseif kind == "vehicleBuying" or kind == "vehicleSelling" then
        return "tractor_grey"
    end
    return "store_grey"
end

function FarmShopPhone:drawPhone()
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

    -- Рамка левого экрана — штатная текстура планшета.
    if textured then
        self:drawTexture("tablet_frame_blue", main.frameX, main.frameY, main.frameW, main.frameH)
    else
        drawFilledRect(main.frameX, main.frameY, main.frameW, main.frameH, 0.10, 0.13, 0.16, 1)
    end

    -- Правый экран — НЕ vtoroy планшет: отдельный независимый контейнер с собственной рамкой.
    if isHistory and hist ~= nil then
        if textured then
            self:drawTexture("phone_screen_background", hist.frameX, hist.frameY, hist.frameW, hist.frameH)
        else
            drawFilledRect(hist.frameX, hist.frameY, hist.frameW, hist.frameH, 0.10, 0.13, 0.16, 1)
        end
        -- Внешняя обводка отдельного окна (4 полосы — аналог 9-slice без новых ассетов).
        local b = 0.0025
        drawFilledRect(hist.frameX, hist.frameY + hist.frameH - b, hist.frameW, b, 0.30, 0.36, 0.40, 1)
        drawFilledRect(hist.frameX, hist.frameY, hist.frameW, b, 0.30, 0.36, 0.40, 1)
        drawFilledRect(hist.frameX, hist.frameY, b, hist.frameH, 0.30, 0.36, 0.40, 1)
        drawFilledRect(hist.frameX + hist.frameW - b, hist.frameY, b, hist.frameH, 0.30, 0.36, 0.40, 1)
    end

    -- Фон экрана и три панели (шапка / контент / подвал) для левого окна.
    local function drawShell(p, withPhoneIcon)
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

    local function drawCard(x, selected, hovered, pressed, focused, enabled)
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

    -- Комиссия — строго под переключателем.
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

    -- Иконка истории — под кнопкой вызова.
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

    -- Подсказки — в самом низу левого футера (кнопки там больше нет, наложений нет).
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

        -- Фон шапки таблицы (контрастный)
        drawFilledRect(hh.colX, hh.headerY - 0.006, hh.colW, hh.headerH + 0.006, 0.12, 0.16, 0.18, 1)
        -- Разделительная линия под шапкой
        drawFilledRect(hh.colX, hh.headerY + hh.headerH - 0.001, hh.colW, 0.0015, 0.3, 0.5, 0.55, 1)

        local cols = {
            -- key, start, span, align ("left" or "right")
            { key = "FSP_UI_HISTORY_STORE",       start = 0.000, span = 0.28, align = "left" },
            { key = "FSP_UI_HISTORY_FULFILLMENT", start = 0.280, span = 0.16, align = "left" },
            { key = "FSP_UI_HISTORY_AMOUNT",      start = 0.440, span = 0.16, align = "right" },
            { key = "FSP_UI_HISTORY_DELIVERY",    start = 0.600, span = 0.13, align = "right" },
            { key = "FSP_UI_HISTORY_CALL",        start = 0.730, span = 0.11, align = "right" },
            { key = "FSP_UI_HISTORY_TOTAL",       start = 0.840, span = 0.16, align = "right" }
        }
        -- Рисуем заголовки колонок
        for _, col in ipairs(cols) do
            local x = hh.colX + hh.colW * col.start
            local w = hh.colW * col.span
            local label = FarmShopPhone:getText(col.key)
            if col.align == "left" then
                self:drawLeftAlignedText(label, x + 0.004, hh.headerY, w - 0.008, hh.headerH, 0.0125, 0.85, 0.95, 0.45, 1)
            else
                self:drawRightAlignedText(label, x, hh.headerY, w - 0.004, hh.headerH, 0.0125, 0.85, 0.95, 0.45, 1)
            end
        end

        -- 2. СРЕДНЯЯ ОБЛАСТЬ: скроллируемый список покупок.
        local hasHist = (self.purchaseHistory and #self.purchaseHistory > 0)
        if not hasHist then
            -- Пустое состояние: центрируем в области списка
            local emptyY = hl.topY - (hl.topY - hl.bottomY) * 0.5
            self:drawCenteredText(FarmShopPhone:getText("FSP_UI_HISTORY_EMPTY"),
                hh.colX + hh.colW * 0.5, emptyY, hh.colW, 0.03, 0.016, 0.62, 0.62, 0.62, 1)
        else
            local showCount = math.min(hl.maxRows, #self.purchaseHistory)
            local startIdx = math.max(1, #self.purchaseHistory - showCount + 1)
            local rowH = hl.rowH
            -- Строим сверху вниз: первая строка сразу под шапкой, остальные ниже.
            local firstRowY = hl.topY - rowH - 0.002

            for i = startIdx, #self.purchaseHistory do
                local entry = self.purchaseHistory[i]
                local entryY = firstRowY - (i - startIdx) * rowH
                local hovered = self.hoverId == "history_" .. i

                -- Обрезаем строки, выходящие за пределы области списка (простой клиппинг через проверку Y)
                if entryY >= hl.bottomY - 0.002 then
                    -- Зебра: чередующийся фон строк
                    local isEven = ((i - startIdx) % 2 == 0)
                    local bgR, bgG, bgB = 0.08, 0.10, 0.11
                    if not isEven then
                        bgR, bgG, bgB = 0.10, 0.12, 0.14
                    end
                    if hovered then
                        bgR, bgG, bgB = 0.16, 0.20, 0.22
                    end
                    drawFilledRect(hist.innerX + 0.005, entryY - 0.002, hist.innerW - 0.01,
                        rowH - 0.002, bgR, bgG, bgB, 1)

                    local rowX = hl.rowX
                    local rowW = hl.rowW

                    -- Магазин (левая колонка)
                    setTextColor(hovered and 0.72 or 1, hovered and 0.95 or 1,
                        hovered and 0.29 or 1, 1)
                    self:drawLeftAlignedText(
                        FarmShopPhone:limitUtf8(entry.store or "", 26),
                        rowX, entryY + 0.006, hh.colW * 0.28 - 0.008, rowH, 0.012,
                        1, 1, 1, 1)

                    -- Способ получения (левая колонка)
                    local fulfillmentText = entry.fulfillment == "pickup"
                        and FarmShopPhone:getText("FSP_UI_HISTORY_PICKUP")
                        or FarmShopPhone:getText("FSP_UI_HISTORY_DELIVERY_TYPE")
                    self:drawLeftAlignedText(
                        fulfillmentText,
                        rowX + hh.colW * 0.280 + 0.004, entryY + 0.006, hh.colW * 0.16 - 0.008, rowH, 0.011,
                        0.85, 0.9, 0.95, 1)

                    -- Колонка "Товар" (кол=2) — наименования предметов; финансовые — справа.
                    local itemNames = entry.itemNames or ""
                    local cells = {
                        { value = itemNames ~= "" and itemNames or "—", col = 2, align = "left" }, -- Item names
                        { value = (entry.deliveryFee and entry.deliveryFee > 0)
                                    and formatHistoryMoney(entry.deliveryFee) or "", col = 3 }, -- Delivery
                        { value = (entry.callFee and entry.callFee > 0)
                                    and formatHistoryMoney(entry.callFee) or "", col = 4 }, -- Call
                        { value = formatHistoryMoney(entry.total or 0), col = 5 } -- Total
                    }
                    for _, cell in ipairs(cells) do
                        local col = cols[cell.col + 1]  -- +1 because cols[0] is store
                        local x = hh.colX + hh.colW * col.start
                        local w = hh.colW * col.span
                        local align = cell.align or "right"
                        if cell.col == 5 then
                            -- Итого: акцентный цвет, полужирный
                            self:drawRightAlignedText(cell.value, x, entryY + 0.006, w - 0.004, rowH, 0.0125,
                                0.95, 0.85, 0.20, 1)
                        elseif cell.col == 2 and align == "left" then
                            -- Товар (наименования): выравнивание по левому краю, чуть меньше шрифт
                            self:drawLeftAlignedText(cell.value, x + 0.004, entryY + 0.006, w - 0.008, rowH, 0.0105,
                                hovered and 0.72 or 0.9, hovered and 0.95 or 0.95, hovered and 0.29 or 0.9, 1)
                        else
                            self:drawRightAlignedText(cell.value, x, entryY + 0.006, w - 0.004, rowH, 0.011,
                                hovered and 0.72 or 0.9, hovered and 0.95 or 0.95, hovered and 0.29 or 0.9, 1)
                        end
                    end
                    setTextColor(1, 1, 1, 1)
                end
            end
        end

        -- 3. НИЖНЯЯ ПЛАШКА (ФУТЕР): подсказки + кнопка закрытия.
        setTextColor(0.62, 0.62, 0.62, 1)
        renderText(hist.innerX + 0.02, hf.hint1Y, 0.011,
            FarmShopPhone:getText("FSP_UI_HINT_HISTORY_1"))
        renderText(hist.innerX + 0.02, hf.hint2Y, 0.011,
            FarmShopPhone:getText("FSP_UI_HINT_HISTORY_2"))
        setTextColor(1, 1, 1, 1)

        -- Классическая красная кнопка закрытия (чистый фон + текст «Закрыть» по центру).
        -- call_button_red содержит иконку трубки — рисуем поверх чистый прямоугольник.
        local xHovered = self.hoverId == "history_close"
        local xPressed = self.pressedId == "history_close"
        -- Не используем текстуру call_button_red: в ней запечена иконка трубки.
        -- Чистый сплошной красный прямоугольник + белый текст.
        if xPressed then
            drawFilledRect(hf.closeX, hf.closeY, hf.closeW, hf.closeH, 0.98, 0.22, 0.18, 1)
        else
            drawFilledRect(hf.closeX, hf.closeY, hf.closeW, hf.closeH,
                xHovered and 0.98 or 0.86, xHovered and 0.22 or 0.16,
                xHovered and 0.18 or 0.13, 1)
        end
        self:drawCenteredText(FarmShopPhone:getText("FSP_UI_HISTORY_CLOSE"),
            hf.closeX, hf.closeY + 0.002, hf.closeW, hf.closeH - 0.004, 0.014, 1, 1, 1, 1)
    end
end