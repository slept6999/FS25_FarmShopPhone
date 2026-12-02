-- FarmShopPhoneServices.lua — сервисный слой с явным контрактом данных.
--
-- Модуль не знает ни о конкретном магазине, ни о глобальных списках спавна.
-- Все решения принимаются по переданному shopContext и возвращаются как данные.

FarmShopPhoneServices = {}

--- Стратегия оплаты доставки. Самовывоз всегда даёт 0.
--- @return number
function FarmShopPhoneServices.deliveryFee(ctx)
    if ctx == nil or ctx.fulfillment ~= "delivery" then
        return 0
    end

    local fees = ctx.fees or {}
    local rate = fees.rate or 0.025
    local minFee = fees.min or 100
    local maxFee = fees.max or 5000
    local total = ctx.goodsTotal or 0

    local fee = math.floor(total * rate + 0.5)
    if fee < minFee then fee = minFee end
    if fee > maxFee then fee = maxFee end
    return fee
end

local DEFAULT_RADII = { 4.5, 7.0, 9.5 }
local DEFAULT_SLOTS = { 8, 14, 20 }

-- ============================================================
-- 1. SAT / OBB ПРОВЕРКА ПЕРЕСЕЧЕНИЯ ДВУХ ПОВЕРНУТЫХ ПРЯМОУГОЛЬНИКОВ
-- ============================================================

--- Проекция точки на ось
local function projectPointOnAxis(px, pz, axisX, axisZ)
    return px * axisX + pz * axisZ
end

--- Получение 4-х углов OBB (центр x,z, полуширины hw,hl, оси dirX/dirZ, dirPerpX/dirPerpZ)
local function getOBBCorners(centerX, centerZ, halfW, halfL, dirX, dirZ, dirPerpX, dirPerpZ)
    -- Поддержка вызова с таблицей как первым аргументом: getOBBCorners(pallet, halfW, halfL)
    local cx, cz
    if type(centerX) == "table" then
        cx = centerX.x
        cz = centerX.z
        -- Извлекаем направления из таблицы
        dirX = dirX or centerX.dirX or centerX.dx or 1
        dirZ = dirZ or centerX.dirZ or centerX.dz or 0
        dirPerpX = dirPerpX or centerX.dirPerpX or centerX.dirPerpX or -dirZ
        dirPerpZ = dirPerpZ or centerX.dirPerpZ or centerX.dirPerpZ or dirX
    else
        cx = centerX
        cz = centerZ
        dirX = dirX or 1
        dirZ = dirZ or 0
        dirPerpX = dirPerpX or -dirZ
        dirPerpZ = dirPerpZ or dirX
    end

    local corners = {}
    -- 4 угла в локальных координатах (±halfW по dirPerp, ±halfL по dir)
    local localCorners = {
        { -halfW, -halfL }, { halfW, -halfL },
        { halfW,  halfL }, { -halfW,  halfL }
    }
    for _, c in ipairs(localCorners) do
        local wx = cx + c[1] * dirPerpX + c[2] * dirX
        local wz = cz + c[1] * dirPerpZ + c[2] * dirZ
        table.insert(corners, { x = wx, z = wz })
    end
    return corners
end

--- SAT проверка пересечения двух OBB по 4 осям (2 уникальные оси каждого)
local function obbIntersects(a, b, clearance)
    -- a, b = { x,z, hw,hl, dirX,dirZ, dirPerpX,dirPerpZ }
    -- Поддержка полей width/length вместо hw/hl, и dx/dz вместо dirX/dirZ
    local hw_a = a.hw or (a.width or 1) * 0.5
    local hl_a = a.hl or (a.length or 1) * 0.5
    local hw_b = b.hw or (b.width or 1) * 0.5
    local hl_b = b.hl or (b.length or 1) * 0.5
    local clr = clearance or 0

    -- Направления: dirX/dirZ или dx/dz, dirPerpX/dirPerpZ
    local axes = {
        { a.dirX or a.dx or 1, a.dirZ or a.dz or 0 },
        { a.dirPerpX or a.perpX or -(a.dirZ or a.dz or 0), a.dirPerpZ or a.perpZ or (a.dirX or a.dx or 1) },
        { b.dirX or b.dx or 1, b.dirZ or b.dz or 0 },
        { b.dirPerpX or b.perpX or -(b.dirZ or b.dz or 0), b.dirPerpZ or b.perpZ or (b.dirX or b.dx or 1) }
    }

    for _, axis in ipairs(axes) do
        local ax, az = axis[1], axis[2]

        -- Проекция углов A
        local minA, maxA = math.huge, -math.huge
        local cornersA = getOBBCorners(a.x, a.z, hw_a + clr, hl_a + clr, a.dirX or a.dx or 1, a.dirZ or a.dz or 0, a.dirPerpX or a.perpX or -(a.dirZ or a.dz or 0), a.dirPerpZ or a.perpZ or (a.dirX or a.dx or 1))
        for _, c in ipairs(cornersA) do
            local proj = projectPointOnAxis(c.x, c.z, ax, az)
            minA = math.min(minA, proj)
            maxA = math.max(maxA, proj)
        end

        -- Проекция углов B
        local minB, maxB = math.huge, -math.huge
        local cornersB = getOBBCorners(b.x, b.z, hw_b + clr, hl_b + clr, b.dirX or b.dx or 1, b.dirZ or b.dz or 0, b.dirPerpX or b.perpX or -(b.dirZ or b.dz or 0), b.dirPerpZ or b.perpZ or (b.dirX or b.dx or 1))
        for _, c in ipairs(cornersB) do
            local proj = projectPointOnAxis(c.x, c.z, ax, az)
            minB = math.min(minB, proj)
            maxB = math.max(maxB, proj)
        end

        -- Разделение по этой оси?
        if maxA < minB or maxB < minA then
            return false  -- нет пересечения
        end
    end

    return true  -- пересечение есть по всем 4 осям
end

--- Проверка вертикального пересечения (просто AABB по Y, паллеты не наклонены)
local function verticalOverlap(y1, h1, y2, h2)
    local hy1 = (h1 or 1.0) * 0.5
    local hy2 = (h2 or 1.0) * 0.5
    -- y = центр или низ? В FS25 startY = terrainHeight = НИЗ паллеты
    -- Тогда верха: y1 + h1, y2 + h2
    return not (y1 + (h1 or 1.0) <= y2 or y2 + (h2 or 1.0) <= y1)
end

--- Полная 3D проверка: OBB по X/Z + AABB по Y
local function isFree3D_OBB(newPallet, existingPallets, clearance)
    for _, p in ipairs(existingPallets) do
        -- Быстрая проверка по Y
        if verticalOverlap(newPallet.y, newPallet.height, p.y, p.height) then
            -- OBB по X/Z
            if obbIntersects(newPallet, p, clearance) then
                return false
            end
        end
    end
    return true
end

-- ============================================================
-- 2. ПРОВЕРКА ВЕРТИКАЛЬНОЙ ОПОРЫ (консервативная)
-- ============================================================

--- Ищет опору для верхней паллеты.
-- Возвращает объект-опору или nil.
-- Правило: центры совпадают (eps), нижняя палета >= верхней по ширине И длине
local function findVerticalSupport(x, z, upperPallet, points, occupied)
    local eps = 0.05  -- допуск по горизонтали

    -- 1. Ищем в уже размещённых points (текущий заказ)
    for _, p in ipairs(points) do
        if math.abs(p.x - x) <= 0.01
            and math.abs(p.z - z) <= 0.01
            and p.width >= upperPallet.width - 0.001
            and p.length >= upperPallet.length - 0.001 then
            return p
        end
    end

    -- 2. Ищем в occupied (внешние объекты)
    -- Предполагаем высоту 1.2 для занятых точек без явной высоты (стандартная паллета)
    local defaultHeight = 1.2
    for _, p in ipairs(occupied or {}) do
        if math.abs(p.x - x) <= 0.01
            and math.abs(p.z - z) <= 0.01
            and (p.width or 1) >= upperPallet.width - 0.001
            and (p.length or 1) >= upperPallet.length - 0.001 then
            -- Добавляем высоту по умолчанию для occupied точек
            p.height = p.height or 1.2
            return p
        end
    end

    return nil
end

--- Вычисляет Y для верхней паллеты от верха опоры
local function getSupportedY(support, upperPallet, verticalClearance)
    -- support.y = низ опоры, support.height = высота опоры
    -- Верхняя палета стоит на верху опоры + зазор
    return support.y + support.height + (verticalClearance or 0.1)
end

-- ============================================================
-- 3. ВСПОМОГАТЕЛЬНЫЕ ФУНКЦИИ PLANNER
-- ============================================================

--- Вычисляет максимальную высоту товара в заказе.
local function computeMaxItemHeight(items)
    local maxH = 1.2
    for _, item in ipairs(items or {}) do
        local size = item.size
        if size ~= nil then
            local h = size.h or size.height or size.y or 1.2
            if h > maxH then maxH = h end
        end
    end
    return maxH
end

--- Строит общий список слотов для текущего радиуса (одинаковый для всех типов палет)
local function buildRingSlots(player, R, dirX, dirZ, perpX, perpZ, terrainHeightFn, maxPalletWidth, clearance, slotCount)
    local slots = {}
    -- Если задано количество слотов, используем его; иначе вычисляем автоматически
    local maxSlots, angleStep
    if slotCount and slotCount > 0 then
        maxSlots = slotCount
        angleStep = 2 * math.pi / maxSlots
    else
        -- Используем минимальную ширину среди палет для расчёта углового шага
        -- (чтобы гарантировать, что ЛЮБАЯ палета влезет в слот)
        local minChord = maxPalletWidth + clearance
        angleStep = 2 * math.asin(math.min(1, minChord / (2 * R)))
        maxSlots = math.floor(2 * math.pi / angleStep)
    end

    for slot = 0, maxSlots - 1 do
        local angle = slot * angleStep
        local x = player.x + math.cos(angle) * R
        local z = player.z + math.sin(angle) * R
        local groundY = (terrainHeightFn and terrainHeightFn(x, z)) or player.y or 0
        -- Ориентация: dir = тангенс (по часовой), dirPerp = радиально наружу
        local dx = -math.sin(angle)
        local dz = math.cos(angle)
        local perpX = math.cos(angle)
        local perpZ = math.sin(angle)
        table.insert(slots, {
            angle = angle, x = x, z = z, groundY = groundY,
            dx = dx, dz = dz, perpX = perpX, perpZ = perpZ
        })
    end
    return slots
end

--- Пытается разместить паллету в слоте (layer 0 или upper)
local function tryPlaceInSlot(slot, pallet, layer, points, occupied, clearance, verticalClearance)
    local x, z = slot.x, slot.z
    local y, support

    if layer == 0 then
        y = slot.groundY
    else
        -- Для верхних слоёв: ищем опору и ставим паллету НА НЕЁ
        -- bottomY = ожидаемая высота низа новой паллеты
        -- Она должна совпадать с верхом опоры + зазор
        support = findVerticalSupport(x, z, pallet, points, occupied, verticalClearance)
        if not support then return nil end
        y = getSupportedY(support, pallet, verticalClearance)
    end

    -- Строим OBB структуру для проверки
    local newPallet = {
        x = x, z = z, y = y,
        hw = pallet.width * 0.5,
        hl = pallet.length * 0.5,
        height = pallet.height,
        dirX = slot.dx, dirZ = slot.dz,
        dirPerpX = slot.perpX, dirPerpZ = slot.perpZ
    }

    -- Проверка коллизий
    if not isFree3D_OBB(newPallet, points, clearance) then return nil end
    if not isFree3D_OBB(newPallet, occupied, clearance) then return nil end

    -- Успех - возвращаем точку плана
    return {
        x = x, y = y, z = z,
        dx = slot.dx, dz = slot.dz,
        dirPerpX = slot.perpX, dirPerpZ = slot.perpZ,
        width = pallet.width, height = pallet.height, length = pallet.length,
        layer = layer, ring = slot.ring or 0, angle = slot.angle
    }
end

-- ============================================================
-- 4. ОСНОВНОЙ PLANNER: КОЛЬЦЕВОЕ ЗАПОЛНЕНИЕ С ОБЩИМИ СЛОТАМИ
-- ============================================================
--- Чистый planner: строит точки размещения, не меняя состояние игры.
--- @param ctx table {player={x,y,z,dirX,dirZ,dirPerpX,dirPerpZ}, items, layout, occupied, clearance, terrainHeightFn, maxLayers, maxRadius, verticalClearance}
--- @return table plan {mode="pickup"|"delivery", points={...}}
function FarmShopPhoneServices.plan(ctx)
    if ctx == nil or ctx.fulfillment ~= "delivery" or ctx.player == nil then
        return { mode = "pickup", points = {} }
    end

    local player = ctx.player
    local dirX = player.dirX or 1
    local dirZ = player.dirZ or 0
    local perpX = player.dirPerpX or -dirZ
    local perpZ = player.dirPerpZ or dirX
    local layout = ctx.layout or {}
    local occupied = ctx.occupied or {}
    local clearance = ctx.clearance or 0
    local verticalClearance = ctx.verticalClearance or 0
    local maxLayers = layout.maxLayers or 3
    local maxRadius = ctx.maxRadius or 15.0
    local terrainHeightFn = ctx.terrainHeightFn

    -- Группируем паллеты по типам (габариты)
    local types = {}
    local needed = 0
    local maxWidth = 0
    for _, item in ipairs(ctx.items or {}) do
        local sz = item.size or {}
        local w = sz.width or sz.w or 1.2
        local h = sz.height or sz.h or sz.y or 1.0
        local l = sz.length or sz.l or 2.4
        local cnt = math.max(1, math.floor(tonumber(item.count) or 1))
        needed = needed + cnt
        local key = string.format("%.2fx%.2fx%.2f", w, h, l)
        if not types[key] then
            types[key] = { width = w, height = h, length = l, count = cnt, remaining = cnt }
        else
            types[key].count = types[key].count + cnt
            types[key].remaining = types[key].remaining + cnt
        end
        maxWidth = math.max(maxWidth, w)
    end

    -- Сортируем: крупные сначала (они ограничивают плотность)
    local typeList = {}
    for _, t in pairs(types) do table.insert(typeList, t) end
    table.sort(typeList, function(a,b) return (a.width*a.length) > (b.width*b.length) end)

    -- Если нет товаров для размещения, возвращаем пустой план
    if #typeList == 0 then
        return { mode = "delivery", points = {} }
    end

    local points = {}

    -- 1. Собираем ВСЕ кольца до maxRadius
    local allRings = {}

    -- Используем radii из layout, если заданы, иначе вычисляем автоматически
    local radii = layout.radii
    local slots = layout.slots
    local maxRadius = ctx.maxRadius or 15.0

    if radii and #radii > 0 then
        -- Используем заданные радиусы
        for i, R in ipairs(radii) do
            if R > maxRadius then break end
            local slotCount = nil
            if slots then
                if type(slots) == "table" then
                    slotCount = slots[i] or slots[1]
                else
                    slotCount = slots
                end
            end
            local ringSlots = buildRingSlots(player, R, dirX, dirZ, perpX, perpZ, terrainHeightFn, maxWidth, clearance, slotCount)
            for _, slot in ipairs(ringSlots) do slot.ring = R end
            table.insert(allRings, { radius = R, slots = ringSlots })
        end
    else
        -- Автоматический расчёт радиусов (как было раньше)
        local R = math.sqrt(typeList[1].width^2 + typeList[1].length^2) * 0.5 + 1.0
        local ringStep = math.max(typeList[1].width, typeList[1].length) + clearance

        while R <= maxRadius do
            local slotCount = nil
            if slots then
                if type(slots) == "table" then
                    -- Для автоматического режима используем первый элемент или значение по умолчанию
                    slotCount = slots[1]
                else
                    slotCount = slots
                end
            end
            local ringSlots = buildRingSlots(player, R, dirX, dirZ, perpX, perpZ, terrainHeightFn, maxWidth, clearance, slotCount)
            for _, slot in ipairs(ringSlots) do slot.ring = R end
            table.insert(allRings, { radius = R, slots = ringSlots })
            R = R + ringStep
        end
    end

    -- 1. СНАЧАЛА размещаем на земле (Layer 0) во ВСЕХ кольцах
    local placedOnGround = 0
    for _, ring in ipairs(allRings) do
        if #points >= needed then break end

        for _, ptype in ipairs(typeList) do
            if ptype.remaining <= 0 then
                -- goto next_type_ground (replaced with flag for Lua compatibility)
            else
                if #points >= needed then break end

                for _, slot in ipairs(ring.slots) do
                    if ptype.remaining <= 0 then break end
                    if #points >= needed then break end

                    local placed = tryPlaceInSlot(slot, ptype, 0, points, occupied, clearance, verticalClearance)
                    if placed then
                        table.insert(points, placed)
                        ptype.remaining = ptype.remaining - 1
                    end
                end
            end
        end
    end

    -- 2. Проходим по верхним слоям 1, 2, ... maxLayers
    for layer = 1, maxLayers do
        if #points >= needed then break end

        local placedInLayer = 0

        for _, ring in ipairs(allRings) do
            if #points >= needed then break end

            for _, ptype in ipairs(typeList) do
                if ptype.remaining <= 0 then
                    -- goto next_type_upper (replaced with flag for Lua compatibility)
                else
                    if #points >= needed then break end

                    for _, slot in ipairs(ring.slots) do
                        if ptype.remaining <= 0 then break end
                        if #points >= needed then break end

                        local placed = tryPlaceInSlot(slot, ptype, layer, points, occupied, clearance, verticalClearance)
                        if placed then
                            table.insert(points, placed)
                            ptype.remaining = ptype.remaining - 1
                            placedInLayer = placedInLayer + 1
                        end
                    end
                end
            end
        end

        if placedInLayer == 0 then
            break
        end
    end

    return { mode = "delivery", points = points }
end

local OPAQUE_REQUEST_KEYS = {
    ref = true,
    placeable = true,
    triggerObject = true,
    rootNode = true
}

local function copyValue(value, depth)
    if type(value) ~= "table" then
        return value
    end
    if depth ~= nil and depth > 4 then
        return value
    end
    local result = {}
    for key, item in pairs(value) do
        -- Игровые объекты содержат циклы и не являются данными контракта.
        if OPAQUE_REQUEST_KEYS[key] then
            result[key] = item
        else
            result[key] = copyValue(item, (depth or 0) + 1)
        end
    end
    return result
end

--- Проверяет контракт запроса, не изменяя его.
--- @return boolean ok, string|nil reason
function FarmShopPhoneServices.validateRequest(request)
    if type(request) ~= "table" then
        return false, "request не является таблицей"
    end
    if request.fulfillment ~= "pickup" and request.fulfillment ~= "delivery" then
        return false, "неизвестный fulfillment: " .. tostring(request.fulfillment)
    end
    if type(request.shop) ~= "table" then
        return false, "не указан shop"
    end
    if request.fulfillment == "delivery" and type(request.player) ~= "table" then
        return false, "для доставки нужны координаты игрока"
    end
    return true, nil
end

--- Фасад: собирает Resolver → Planner → Applier по явному запросу.
--- Не открывает UI сам: адаптеры передаются вызывающим кодом.
function FarmShopPhoneServices.openShop(request, adapters)
    local ok, reason = FarmShopPhoneServices.validateRequest(request)
    if not ok then
        return { ok = false, reason = reason }
    end

    local ctx = copyValue(request)
    local fee = FarmShopPhoneServices.deliveryFee(ctx)
    local fsm = (adapters ~= nil and adapters.fsm) or FarmShopPhoneServices.newOrderFSM()
    local moved, moveReason = fsm:transition("resolving")
    if not moved then
        return { ok = false, reason = moveReason, fsm = fsm }
    end

    -- Золотой путь самовывоза: никаких резолверов, планировщиков и спавнеров.
    if ctx.fulfillment == "pickup" then
        fsm:transition("settled")
        return {
            ok = true,
            mode = "pickup",
            deliveryFee = 0,
            plan = { mode = "pickup", points = {} },
            fsm = fsm
        }
    end

    local resolved = nil
    if adapters ~= nil and adapters.resolveStore ~= nil then
        local rok, result = pcall(adapters.resolveStore, ctx)
        if not rok or result == false or (type(result) == "table" and result.ok == false) then
            fsm:transition("failed")
            return { ok = false, reason = "не удалось определить магазин", fsm = fsm }
        end
        resolved = result
    end

    fsm:transition("planning")
    if ctx.occupied == nil then
        ctx.occupied = FarmShopPhoneServices.Occupancy.snapshot()
    end
    local plan = FarmShopPhoneServices.plan(ctx)
    fsm:transition("executing")
    local token = nil
    if adapters ~= nil and adapters.apply ~= nil then
        local aok, result = pcall(adapters.apply, plan)
        if not aok then
            fsm:transition("failed")
            return { ok = false, reason = tostring(result), fsm = fsm }
        end
        token = result
    end
    fsm:transition("settled")

    return {
        ok = true,
        mode = "delivery",
        deliveryFee = fee,
        plan = plan,
        token = token,
        resolved = resolved,
        fsm = fsm
    }
end

local ALLOWED_TRANSITIONS = {
    idle = { resolving = true, settled = true, failed = true },
    resolving = { planning = true, settled = true, failed = true },
    planning = { executing = true, settled = true, failed = true },
    executing = { settled = true, failed = true },
    settled = { idle = true },
    failed = { idle = true }
}

--- Создаёт конечный автомат заказа. Повторный Executing запрещён.
function FarmShopPhoneServices.newOrderFSM()
    local state = "idle"
    local fsm = {}

    function fsm:state()
        return state
    end

    function fsm:transition(target)
        local allowed = ALLOWED_TRANSITIONS[state] or {}
        if not allowed[target] then
            return false, "недопустимый переход " .. state .. " -> " .. tostring(target)
        end
        state = target
        return true, nil
    end

    function fsm:reset()
        state = "idle"
    end

    return fsm
end

FarmShopPhoneServices.Occupancy = {}

local occupiedPoints = {}

function FarmShopPhoneServices.Occupancy.add(points)
    for _, point in ipairs(points or {}) do
        occupiedPoints[#occupiedPoints + 1] = point
    end
end

function FarmShopPhoneServices.Occupancy.remove(points)
    for _, point in ipairs(points or {}) do
        for i = #occupiedPoints, 1, -1 do
            local current = occupiedPoints[i]
            if current == point or (current.x == point.x and current.z == point.z) then
                table.remove(occupiedPoints, i)
                break
            end
        end
    end
end

function FarmShopPhoneServices.Occupancy.snapshot()
    local result = {}
    for i = 1, #occupiedPoints do
        result[i] = occupiedPoints[i]
    end
    return result
end

function FarmShopPhoneServices.Occupancy.count()
    return #occupiedPoints
end

function FarmShopPhoneServices.Occupancy.clear()
    for i = #occupiedPoints, 1, -1 do
        occupiedPoints[i] = nil
    end
end

FarmShopPhoneServices.Spawner = {}

local spawnerTokens = {}
local nextTokenId = 1

--- Регистрирует токен и функцию снятия брони. Повторная регистрация не перезаписывает.
function FarmShopPhoneServices.Spawner.track(token, releaseFn, plan)
    if token == nil then
        token = "fsp_token_" .. tostring(nextTokenId)
        nextTokenId = nextTokenId + 1
    end
    if spawnerTokens[token] == nil then
        spawnerTokens[token] = {
            releaseFn = releaseFn,
            plan = plan,
            released = false
        }
    end
    return token
end

--- Идемпотентно снимает бронь по токену.
function FarmShopPhoneServices.Spawner.release(token)
    local entry = spawnerTokens[token]
    if entry == nil or entry.released then
        return false, "токен уже освобождён или неизвестен"
    end
    entry.released = true
    spawnerTokens[token] = nil
    if entry.plan ~= nil then
        FarmShopPhoneServices.Occupancy.remove(entry.plan.points)
    end
    if entry.releaseFn == nil then
        return true, nil
    end
    local ok, err = pcall(entry.releaseFn, token)
    return ok, err
end

--- Выполняет применение через pcall; при ошибке сразу снимает бронь.
function FarmShopPhoneServices.Spawner.apply(plan, applyFn, releaseFn)
    local ok, token = pcall(applyFn, plan)
    if not ok then
        if releaseFn ~= nil then
            pcall(releaseFn, nil)
        end
        return false, tostring(token)
    end
    if token ~= nil and releaseFn ~= nil then
        FarmShopPhoneServices.Spawner.track(token, releaseFn, plan)
    end
    if plan ~= nil and plan.points ~= nil then
        FarmShopPhoneServices.Occupancy.add(plan.points)
    end
    return true, token
end
