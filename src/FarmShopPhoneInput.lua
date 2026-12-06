--[=[
Файл: FarmShopPhoneInput.lua
Назначение: собрать кликабельные области телефона и обрабатывать ввод мышью/клавиатурой.
Подсистема: управление интерфейсом; FarmShopPhone.lua регистрирует update/draw, UI рисует
те же области, Shop/Orders выполняют действия callbacks.
Состав: блокировка управления персонажем, переходные состояния клавиш, реестр элементов,
фокус, hover/press/release, прокрутка магазинов и истории, удержание очистки истории.
Игровые API: Input, g_inputBinding, player.inputComponent lock/unlock, FarmShopPhone.UI.
Данные: геометрия из getUILayout; selection, tabs, scroll offsets, история, состояние заказа.
Изменяет только UI/input state и вызывает операции другого слоя; покупку сам не выполняет.
]=]

-- Возвращает строку по локализационному ключу; общий helper UI/input модулей.
local function getText(name)
    -- Назначение: локализовать строку по ключу; возвращает g_i18n:getText(name).
    return g_i18n:getText(name)
end

local function inRect(x, y, rx, ry, w, h)
    -- Назначение: проверить, попадает ли точка мыши (x,y) в прямоугольник rx,ry,w,h.
    -- Возвращает bool; границы включительные. Чистая геометрическая проверка.
    return x >= rx and x <= rx + w and y >= ry and y <= ry + h
end

-- Назначение: заблокировать игровые действия персонажа на время открытого телефона
-- и сохранить/временно включить системный курсор. Аргумент self; результат отсутствует.
-- Хранит исходную inputComponent и видимость курсора для unlockPlayerInput().
function FarmShopPhone:lockPlayerInput()
    local player = g_localPlayer or (g_currentMission ~= nil and g_currentMission.player) or nil
    local input = player ~= nil and player.inputComponent or nil

    if input ~= nil and input.lock ~= nil and not input.locked then
        input:lock()
        self.lockedInput = input
    end

    if g_inputBinding ~= nil and g_inputBinding.setShowMouseCursor ~= nil then
        if self.previousCursorVisibility == nil then
            self.previousCursorVisibility = g_inputBinding:getShowMouseCursor()
        end
        g_inputBinding:setShowMouseCursor(true)
    end
end

-- Назначение: снять lock с сохранённого inputComponent и вернуть предыдущую видимость
-- курсора. Аргумент self; результата нет; nil-ссылки обрабатываются без ошибки.
function FarmShopPhone:unlockPlayerInput()
    if self.lockedInput ~= nil then
        if self.lockedInput.unlock ~= nil then
            self.lockedInput:unlock()
        end
        self.lockedInput = nil
    end

    if g_inputBinding ~= nil and g_inputBinding.setShowMouseCursor ~= nil then
        g_inputBinding:setShowMouseCursor(self.previousCursorVisibility == true)
        self.previousCursorVisibility = nil
    end
end

-------------------------------------------------------------------------------
-- Жизненный цикл мода (события addModEventListener)
-------------------------------------------------------------------------------


function FarmShopPhone:handleKey(keyCode, callback)
    -- Назначение: вызвать callback только на фронте нажатия, а не каждый кадр удержания.
    -- keyCode — код Input; callback получает self. keyStates хранит предыдущее bool-состояние.
    -- Возврата нет; callback исполняется синхронно только при pressed and not wasPressed.
    if keyCode == nil then
        return
    end
    local pressed = Input.isKeyPressed(keyCode)
    local key = tostring(keyCode)
    local wasPressed = self.keyStates[key]
    self.keyStates[key] = pressed
    if pressed and not wasPressed then
        callback(self)
    end
end

-------------------------------------------------------------------------------
-- Реестр интерактивных элементов и навигация (ТЗ s3, s4)
-------------------------------------------------------------------------------

-- Назначение: построить плоский реестр интерактивных областей текущего экрана.
-- Возвращает элементы {id,rect={x,y,w,h},enabled,action(self)}; кеширует список по
-- signature UI state. Действия меняют выбранный магазин/способ/вкладку/историю либо
-- вызывают открытие магазина. Геометрия синхронизирована с getUILayout() и drawPhone().
function FarmShopPhone:getInteractiveElements()
    -- Элементы создаются при каждом кадре; кэшируем по компактной подписи состояния.
    local signature = table.concat({
        self.phoneOpen and "1" or "0",
        self.activeTab or "",
        tostring(self.selectedStore or 0),
        tostring(self.storeScrollOffset or 1),
        self.fulfillment or "",
        tostring(#self.stores),
        tostring(#(self.purchaseHistory or {})),
        tostring(self.historyScrollOffset or 0),
        tostring(self.historyRevision or 0)
    }, "|")
    if self.uiElementsSignature == signature and self.uiElementsCache ~= nil then
        return self.uiElementsCache
    end

    local ui = FarmShopPhone.UI
    local layout = self:getUILayout()
    local main = layout.left
    local hist = layout.hist
    local ctl = layout.controls
    local elements = {}
    local hasStore = #self.stores > 0

    -- === ЛЕВЫЙ ЭКРАН: СПИСОК МАГАЗИНОВ ===
    local firstIndex = self.storeScrollOffset
    local lastIndex = math.min(#self.stores, firstIndex + ui.rows - 1)
    local rowH = ui.rowH
    local listX = main.innerX + 0.006
    local listContentW = main.innerW - 0.012

    for i = firstIndex, lastIndex do
        local rowY = ctl.listTop - (i - firstIndex + 1) * rowH
        local storeIndex = i
        table.insert(elements, {
            id = "store_" .. storeIndex,
            rect = {listX, rowY, listContentW, rowH - 0.003},
            enabled = true,
            -- Callback выбирает storeIndex и переводит order flow в SHOP_SELECTED.
            action = function(self)
                -- Callback строки магазина: выбрать индекс и перевести автомат в SHOP_SELECTED.
                self.selectedStore = storeIndex
                self:setOrderState(FarmShopPhone.ORDER_STATE.SHOP_SELECTED)
            end
        })
    end

    -- === ПЕРЕКЛЮЧАТЕЛЬСПОСОБА ПОЛУЧЕНИЯ ===
    local cardX, cardY = ctl.cardX, ctl.cardY
    local cardW, cardH = ctl.cardW, ctl.cardH
    local deliveryX = cardX + cardW + ctl.cardGap

    table.insert(elements, {
        id = "pickup",
        rect = {cardX, cardY, cardW, cardH},
        enabled = hasStore,
        -- Callback pickup: выставить режим, восстановить зоны если безопасно и обновить state.
        action = function(self)
            -- Callback самовывоза: восстановить зоны (если очередь позволяет) и сменить режим.
            self.fulfillment = "pickup"
            if FarmShopPhonePlacement ~= nil then
                FarmShopPhonePlacement.restoreIfIdle()
            end
            self:setOrderState(FarmShopPhone.ORDER_STATE.FULFILLMENT_SELECTED)
        end
    })

    table.insert(elements, {
        id = "delivery",
        rect = {deliveryX, cardY, cardW, cardH},
        enabled = hasStore,
        -- Callback delivery: передать выбор методу подготовки доставки.
        action = function(self)
            -- Callback доставки: выполнить полный selectDelivery/prepareDelivery.
            self:selectDelivery()
        end
    })

    -- === КНОПКА ВЫЗОВА ===
    table.insert(elements, {
        id = "call",
        rect = {ctl.buttonX, ctl.buttonY, ctl.buttonW, ctl.buttonH},
        enabled = hasStore,
        -- Callback кнопки вызова: открыть интерфейс текущего магазина.
        action = function(self)
            -- Callback главной кнопки: открыть оригинальный интерфейс выбранного магазина.
            self:openShop()
        end
    })

    -- === ИКОНКА ИСТОРИИ (под кнопкой вызова) ===
    table.insert(elements, {
        id = "history_icon",
        rect = {ctl.histIconX, ctl.histIconY, ctl.histIconSize, ctl.histIconSize},
        enabled = true,
        -- Callback значка: активировать вкладку истории на правой панели.
        action = function(self)
            -- Callback значка истории: переключить правую панель на историю покупок.
            self.activeTab = "history"
        end
    })

    -- === ПРАВЫЙ ЭКРАН: ИСТОРИЯ ===
    if layout.isHistory and hist ~= nil then
        local hf = layout.histFooter

        -- Красная кнопка "Закрыть": скрываем правое окно и возвращаем телефон в центр.
        table.insert(elements, {
            id = "history_close",
            rect = {hf.closeX, hf.closeY, hf.closeW, hf.closeH},
            enabled = true,
            -- Callback: вернуться к экрану магазинов и сбросить индекс фокуса.
            action = function(self)
                -- Callback кнопки закрытия истории: вернуться к магазинам и сбросить фокус.
                self.activeTab = "shops"
                self.focusIndex = 0
            end
        })

        -- Круглая кнопка очистки: действие выполняется удержанием в updatePhoneInput,
        -- поэтому короткий клик ничего не удаляет.
        table.insert(elements, {
            id = "history_clear",
            rect = {hf.clearX, hf.clearY, hf.clearW, hf.clearH},
            enabled = true,
            -- Пустой callback намеренный: очистка выполняется только при длительном удержании.
            -- Намеренно пусто: краткий клик показывает подсказку, удержание обрабатывает update.
            action = function(self) end
        })

        -- Строки истории и плашки месяцев - те же координаты, что в UI.
        local hasHist = (self.purchaseHistory and #self.purchaseHistory > 0)
        if hasHist and layout.histList ~= nil then
            local hl = layout.histList
            local rows = FarmShopPhone:buildHistoryRows()
            -- Одна строка в виде "воздуха": исключаем её из числа видимых.
            local maxVisible = math.max(1, math.floor((hl.topY - hl.bottomY) / hl.rowH) - 1)
            FarmShopPhone:clampHistoryScroll(maxVisible, #rows)
            local offset = FarmShopPhone.historyScrollOffset or 0
            local visibleCount = math.min(maxVisible, #rows - offset)
            local topPad = hl.rowH * 0.5
            for vi = 0, visibleCount - 1 do
                local row = rows[offset + vi + 1]
                if row ~= nil then
                    local entryY = hl.topY - topPad - (vi + 1) * hl.rowH
                    local rect = {hist.innerX + 0.005, entryY, hist.innerW - 0.01, hl.rowH - 0.002}
                    if row.kind == "month" then
                        local key = row.key
                        table.insert(elements, {
                            id = "history_month_" .. key,
                            rect = rect,
                            enabled = true,
                            -- Callback toggles month accordion и ограничивает history scroll.
                            action = function(self)
                                -- Callback заголовка месяца: свернуть/развернуть группу и
                                -- зажать прокрутку в новых границах списка.
                                self:toggleHistoryMonth(key)
                                FarmShopPhone:clampHistoryScroll(maxVisible, #FarmShopPhone:buildHistoryRows())
                            end
                        })
                    else
                        local index = row.index
                        table.insert(elements, {
                            id = "history_" .. index,
                            rect = rect,
                            enabled = true,
                            -- Entry row только подсвечивается, действие не требуется.
                            action = function(self)
                                -- Строка покупки только подсвечивается; действие пустое.
                                -- Наведение для подсветки - пустое действие.
                            end
                        })
                    end
                end
            end
        end
    end

    self.uiElementsCache = elements
    self.uiElementsSignature = signature
    return elements
end

-- Назначение: найти включённый элемент по id и сделать его текущим keyboard focus.
-- Возвращает true при совпадении, иначе false; меняет focusIndex.
function FarmShopPhone:focusById(id)
    local elements = self:getInteractiveElements()
    for index, element in ipairs(elements) do
        if element.id == id and element.enabled then
            self.focusIndex = index
            return true
        end
    end
    return false
end

-- Назначение: после выбора магазина направить фокус на pickup, после способа получения
-- на кнопку вызова. id — идентификатор элемента; результата нет, недоступный id игнорируется.
function FarmShopPhone:afterElementAction(id)
    if id:sub(1, 6) == "store_" then
        self:focusById("pickup")
    elseif id == "pickup" or id == "delivery" then
        self:focusById("call")
    end
end

-- Назначение: выполнить action текущего включённого элемента в фокусе.
-- Возвращает false при пустом/disabled элементе, иначе true после callback и переноса фокуса.
function FarmShopPhone:activateFocus()
    local elements = self:getInteractiveElements()
    local element = elements[self.focusIndex]
    if element == nil or not element.enabled then
        return false
    end

    element.action(self)
    self:afterElementAction(element.id)
    return true
end

-- Назначение: передвинуть фокус на delta элементов, пропуская disabled controls.
-- delta обычно +1/-1; циклически обходит список. Нет элементов — focusIndex=0.
function FarmShopPhone:stepFocus(delta)
    local elements = self:getInteractiveElements()
    if #elements == 0 then
        self.focusIndex = 0
        return
    end

    local index = self.focusIndex
    for _ = 1, #elements do
        index = ((index - 1 + delta) % #elements) + 1
        if elements[index].enabled then
            self.focusIndex = index
            return
        end
    end
end

--- Находит элемент под курсором.
local function elementAt(elements, x, y)
    -- Параметры: список реестра и координаты. Возвращает index,element первой попавшей
    -- области либо nil,nil; использует FarmShopPhone:inRect для общей геометрии.
    for index, element in ipairs(elements) do
        local r = element.rect
        if FarmShopPhone:inRect(x, y, r[1], r[2], r[3], r[4]) then
            return index, element
        end
    end
    return nil, nil
end

-- Кадровая обработка input: hover, edge detection, press/release мыши, удержание очистки,
-- колесо, клавиатурная навигация и выбор получения. dt — миллисекунды.
function FarmShopPhone:updatePhoneInput(dt)
    -- Назначение: один кадр обработки ввода открытого телефона.
    -- dt — миллисекунды игрового кадра. Обновляет hover и edge state клавиш; исполняет
    -- клик при отпускании над той же областью, прокрутку списков, навигацию/активацию,
    -- выбор fulfillment и длительное удержание очистки истории. Не читает ввод, пока
    -- открыт оригинальный GUI магазина. Все изменения — только UI state/вызовы методов.
    if not self.phoneOpen or g_gui == nil then
        return
    end

    -- Если открыт каталог магазина (ShopMenu), не обрабатываем ввод телефона:
    -- клавиши оригинального интерфейса не перехватываются (ТЗ s4).
    if self.orderActive and g_gui:getIsGuiVisible() then
        return
    end

    local ui = FarmShopPhone.UI
    local mouseX = g_inputBinding ~= nil and g_inputBinding.mousePosXLast or nil
    local mouseY = g_inputBinding ~= nil and g_inputBinding.mousePosYLast or nil
    local elements = self:getInteractiveElements()

    -- Hover: обновляется при перемещении мыши и не вызывает выбор элемента.
    self.hoverId = nil
    if mouseX ~= nil and mouseY ~= nil then
        local _, element = elementAt(elements, mouseX, mouseY)
        if element ~= nil and element.enabled then
            self.hoverId = element.id
        end
    end

    -- ESC: закрыть телефон (модальных окон у мода нет).
    self:handleKey(Input.KEY_esc, function(phone)
        phone:closePhone()
    end)

    -- BACKSPACE: вернуться назад - в одноэкранной схеме закрывает телефон.
    self:handleKey(Input.KEY_backspace, function(phone)
        phone:closePhone()
    end)

    -- ENTER: активирует только элемент в фокусе (без автоматического перескакивания).
    self:handleKey(Input.KEY_return, function(phone)
        if phone.focusIndex == 0 then
            phone:stepFocus(1)
        end
        phone:activateFocus()
    end)

    -- Мышь: нажатие лишь помечает элемент как pressed; действие выполняется
    -- по ОТПУСКАНИЮ, если курсор остался над тем же элементом.
    local mousePressed = Input.isMouseButtonPressed(Input.MOUSE_BUTTON_LEFT)
    local mouseWasPressed = self.keyStates["MOUSE_LEFT"]
    self.keyStates["MOUSE_LEFT"] = mousePressed

    -- Очистка удержанием: короткий клик только показывает предупреждение.
    local layout = FarmShopPhone:getUILayout()
    local hf = layout ~= nil and layout.histFooter or nil
    if hf ~= nil and mouseX ~= nil and mouseY ~= nil then
        local overClear = FarmShopPhone:inRect(mouseX, mouseY,
            hf.clearX, hf.clearY, hf.clearW, hf.clearH)
        if mousePressed and overClear then
            if not self.historyHoldDone then
                self.historyHoldMs = (self.historyHoldMs or 0) + (tonumber(dt) or 0)
                if self.historyHoldMs >= FarmShopPhone.HISTORY_CLEAR_HOLD_MS then
                    self.historyHoldDone = true
                    self.historyHoldMs = 0
                    self.historyClearHintUntil = nil
                    self:clearPurchaseHistory()
                end
            end
        elseif not mousePressed then
            if (self.historyHoldMs or 0) > 0 and not self.historyHoldDone then
                self.historyClearHintUntil = (g_currentMission ~= nil and g_currentMission.time or 0)
                    + FarmShopPhone.HISTORY_CLEAR_HINT_MS
            end
            self.historyHoldMs = 0
            self.historyHoldDone = false
        else
            -- Кнопка отпущена раньше времени или курсор ушёл - сбрасываем удержание.
            self.historyHoldMs = 0
        end
    end

    if mousePressed and not mouseWasPressed and mouseX ~= nil and mouseY ~= nil then
        local index, element = elementAt(elements, mouseX, mouseY)
        if element ~= nil and element.enabled then
            self.pressedId = element.id
            self.focusIndex = index
        else
            self.pressedId = nil
        end
    elseif not mousePressed and mouseWasPressed then
        if self.pressedId ~= nil and self.hoverId == self.pressedId then
            local _, element = elementAt(elements, mouseX, mouseY)
            if element ~= nil and element.enabled then
                element.action(self)
                self:afterElementAction(element.id)
            end
        end
        self.pressedId = nil
    end

    -- Колесо мыши: прокрутка списка с реальными границами содержимого.
    local overList = mouseX ~= nil and mouseY ~= nil
            and FarmShopPhone:inRect(mouseX, mouseY, ui.listX,
                ui.listTop - ui.rows * ui.rowH, ui.listW, ui.rows * ui.rowH)
    local wheelUp = Input.isMouseButtonPressed(Input.MOUSE_BUTTON_WHEEL_UP)
    local wheelDown = Input.isMouseButtonPressed(Input.MOUSE_BUTTON_WHEEL_DOWN)
    local upWas = self.keyStates["WHEEL_UP"]
    local downWas = self.keyStates["WHEEL_DOWN"]
    self.keyStates["WHEEL_UP"] = wheelUp
    self.keyStates["WHEEL_DOWN"] = wheelDown
    local maxOffset = math.max(1, #self.stores - ui.rows + 1)

    if self.activeTab == "history" then
        -- История: колесо прокручивает сгруппированный список.
        local layout = self:getUILayout()
        local hl = layout.histList
        local rows = self:buildHistoryRows()
        if hl ~= nil and #rows > 0 then
            -- Одна строка в виде "воздуха": исключаем её из числа видимых.
            local maxVisible = math.max(1, math.floor((hl.topY - hl.bottomY) / hl.rowH) - 1)
            if wheelUp and not upWas then
                self.historyScrollOffset = math.max(0, (self.historyScrollOffset or 0) - 1)
                self:clampHistoryScroll(maxVisible, #rows)
            elseif wheelDown and not downWas then
                self.historyScrollOffset = (self.historyScrollOffset or 0) + 1
                self:clampHistoryScroll(maxVisible, #rows)
            end
        end
    elseif overList and wheelUp and not upWas then
        self.storeScrollOffset = math.max(1, self.storeScrollOffset - 1)
        self.focusIndex = 0
    elseif overList and wheelDown and not downWas then
        self.storeScrollOffset = math.min(maxOffset, self.storeScrollOffset + 1)
        self.focusIndex = 0
    end

    -- Стрелки вверх/вниз: выбор магазина (обычный режим) / прокрутка истории (режим истории)
    self:handleKey(Input.KEY_up, function(phone)
        if phone.activeTab == "history" and phone.purchaseHistory and #phone.purchaseHistory > 0 then
            phone.historyScrollOffset = math.max(0, (phone.historyScrollOffset or 0) - 1)
        else
            -- Обычный режим: выбор магазина
            if #phone.stores > 0 then
                phone.selectedStore = ((phone.selectedStore - 2) % #phone.stores) + 1
                phone:keepSelectionVisible()
                phone:setOrderState(FarmShopPhone.ORDER_STATE.SHOP_SELECTED)
                phone:afterElementAction("store_" .. phone.selectedStore)
            end
        end
    end)
    self:handleKey(Input.KEY_down, function(phone)
        if phone.activeTab == "history" and phone.purchaseHistory and #phone.purchaseHistory > 0 then
            phone.historyScrollOffset = (phone.historyScrollOffset or 0) + 1
            local rows = phone:buildHistoryRows()
            local layout = phone:getUILayout()
            local hl = layout.histList
            if hl ~= nil then
                -- Одна строка в виде "воздуха": исключаем её из числа видимых.
            local maxVisible = math.max(1, math.floor((hl.topY - hl.bottomY) / hl.rowH) - 1)
                phone:clampHistoryScroll(maxVisible, #rows)
            end
        else
            -- Обычный режим: выбор магазина
            if #phone.stores > 0 then
                phone.selectedStore = (phone.selectedStore % #phone.stores) + 1
                phone:keepSelectionVisible()
                phone:setOrderState(FarmShopPhone.ORDER_STATE.SHOP_SELECTED)
                phone:afterElementAction("store_" .. phone.selectedStore)
            end
        end
    end)

    -- A/D и стрелки влево/вправо: способ получения; фокус уходит к кнопке вызова.
    self:handleKey(Input.KEY_a, function(phone)
        phone.fulfillment = "pickup"
        phone:setOrderState(FarmShopPhone.ORDER_STATE.FULFILLMENT_SELECTED)
        phone:afterElementAction("pickup")
    end)
    self:handleKey(Input.KEY_d, function(phone)
        phone:selectDelivery()
        phone:afterElementAction("delivery")
    end)
    self:handleKey(Input.KEY_left, function(phone)
        phone.fulfillment = "pickup"
        phone:setOrderState(FarmShopPhone.ORDER_STATE.FULFILLMENT_SELECTED)
        phone:afterElementAction("pickup")
    end)
    self:handleKey(Input.KEY_right, function(phone)
        phone:selectDelivery()
        phone:afterElementAction("delivery")
    end)

    -- TAB: в истории - возврат к магазинам, иначе - навигация по фокусу
    self:handleKey(Input.KEY_tab, function(phone)
        if phone.activeTab == "history" then
            phone.activeTab = "shops"
            phone.focusIndex = 0
        else
            local shift = false
            if Input.KEY_lshift ~= nil and Input.isKeyPressed(Input.KEY_lshift) then
                shift = true
            end
            if Input.KEY_rshift ~= nil and Input.isKeyPressed(Input.KEY_rshift) then
                shift = true
            end
            phone:stepFocus(shift and -1 or 1)
        end
    end)

end

