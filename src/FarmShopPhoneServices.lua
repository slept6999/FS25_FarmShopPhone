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

--- Проверяет, свободна ли позиция с учётом 3D габаритов.
-- occupied: точки с полями x,y,z, size={width,height,length}
-- clearance применяется только горизонтально (X/Z), вертикально не влияет
local function isFree3D(x, y, z, size, occupied, clearance)
    local hw, hh, hl = (size.width or 1) * 0.5, (size.height or 1) * 0.5, (size.length or 1) * 0.5
    local clr = clearance or 0
    for _, point in ipairs(occupied or {}) do
        local px, py, pz = point.x or 0, point.y or 0, point.z or 0
        local phw = (point.size and point.size.width or 1) * 0.5
        local phh = (point.size and point.size.height or 1) * 0.5
        local phl = (point.size and point.size.length or 1) * 0.5
        local dx = math.abs(x - px)
        local dy = math.abs(y - py)
        local dz = math.abs(z - pz)
        if dx <= hw + phw + clr
           and dy <= hh + phh  -- вертикально clearance НЕ добавляем
           and dz <= hl + phl + clr then
            return false
        end
    end
    return true
end

--- Построение прямоугольной сетки спереди игрока.
-- Возвращает таблицу баз: {x,y,z,dx,dz,row,col}
local function buildRectGrid(player, dirX, dirZ, perpX, perpZ, radii, slots, terrainHeightFn, maxSize, occupied, clearance, needed)
    -- radii[1] = расстояние до первого ряда (~4.5м)
    -- slots[1] = количество позиций в ряду (ширина)
    -- Для прямоугольной сетки используем:
    -- rowDistance = radii[1] (расстояние между рядами)
    -- colSpacing = (2 * radii[1]) / (slots[1] - 1)  -- распределяем по ширине первого кольца
    local rowDistance = radii[1] or 4.5
    local cols = slots[1] or 8
    local maxRows = #radii  -- количество рядов = количество радиусов
    local colSpacing = (rowDistance * 2) / math.max(1, cols - 1)
    local startOffset = -rowDistance  -- центрируем относительно игрока по перпендикуляру

    local bases = {}
    local points = {}

    -- Приоритет: ряд 1 земля, ряд 1 слой 2, ряд 2 земля, ряд 2 слой 2, ..., ряд 5 слой 2, затем слой 3 для всех рядов
    -- Сначала собираем все позиции Layer 0 по рядам (ряд 1, ряд 2, ...)
    local layer0Bases = {}  -- {row, col, x, y, z, dx, dz}

    for row = 1, maxRows do
        if #points >= needed then break end
        local radius = radii[row] or (rowDistance * row)
        for col = 1, cols do
            if #points >= needed then break end
            local dx = dirX
            local dz = dirZ
            local x = player.x + dx * radius + perpX * (startOffset + (col - 1) * colSpacing)
            local z = player.z + dz * radius + perpZ * (startOffset + (col - 1) * colSpacing)
            local y = (terrainHeightFn ~= nil and terrainHeightFn(x, z)) or player.y or 0
            layer0Bases[#layer0Bases + 1] = { x = x, y = y, z = z, dx = dx, dz = dz, row = row, col = col }
            if isFree3D(x, y, z, maxSize, occupied, clearance) then
                points[#points + 1] = { x = x, y = y, z = z, dx = dx, dz = dz, rotX = 0, rotY = 0, rotZ = 0, size = maxSize, row = row, col = col, layer = 0 }
            end
        end
    end

    -- Теперь стэкинг: слой 1 (layer=1) для ряда 1, слой 1 для ряда 2, ... слой 1 для ряда N,
    -- потом слой 2 для ряда 1, слой 2 для ряда 2, ...
    local maxLayers = 4  -- будет переопределено из layout
    return points, layer0Bases
end

--- Чистый planner: строит точки размещения, не меняя состояние игры.
--- @param ctx table {player={x,y,z,dirX,dirZ,dirPerpX,dirPerpZ}, items, layout, occupied, clearance, terrainHeightFn}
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
    local radii = layout.radii or DEFAULT_RADII
    local slots = layout.slots or DEFAULT_SLOTS
    local occupied = ctx.occupied or {}
    local clearance = ctx.clearance or 0
    local terrainHeightFn = ctx.terrainHeightFn

    -- Размер для проверки коллизий (берём максимальный по заказу)
    local maxSize = { width = 1, height = 1, length = 1 }
    for _, item in ipairs(ctx.items or {}) do
        local size = item.size
        if size ~= nil then
            maxSize.width = math.max(maxSize.width, size.width or size.w or 1)
            maxSize.height = math.max(maxSize.height, size.height or size.h or size.y or 1)
            maxSize.length = math.max(maxSize.length, size.length or size.l or 1)
        end
    end

    local maxLayers = layout.maxLayers or 4
    local layerHeight = layout.layerHeight or computeMaxItemHeight(ctx.items)

    -- Считаем нужное количество палет
    local needed = 0
    for _, item in ipairs(ctx.items or {}) do
        needed = needed + math.max(1, math.floor(tonumber(item.count) or 1))
    end

    local points = {}
    local layer0Bases = {}  -- все Layer 0 позиции для стэкинга

    -- Прямоугольная сетка: rowDistance = radii[1], cols = slots[1]
    local rowDistance = radii[1] or 4.5
    local cols = slots[1] or 8
    local maxRows = math.min(#radii, 5)  -- максимум 5 рядов как в ТЗ
    local colSpacing = (rowDistance * 2) / math.max(1, cols - 1)
    -- Центрируем сетку: при cols=1 offset=0 (прямо перед игроком), при cols>1 симметрично
    local startOffset = -((cols - 1) * colSpacing) / 2

    -- 1. Layer 0: все ряды по земле (ряд 1, ряд 2, ..., ряд N)
    for row = 1, maxRows do
        if #points >= needed then break end
        local radius = radii[row] or (rowDistance * row)
        for col = 1, cols do
            if #points >= needed then break end
            local dx = dirX
            local dz = dirZ
            local x = player.x + dx * radius + perpX * (startOffset + (col - 1) * colSpacing)
            local z = player.z + dz * radius + perpZ * (startOffset + (col - 1) * colSpacing)
            local y = (terrainHeightFn ~= nil and terrainHeightFn(x, z)) or player.y or 0
            layer0Bases[#layer0Bases + 1] = { x = x, y = y, z = z, dx = dx, dz = dz, row = row, col = col }
            if isFree3D(x, y, z, maxSize, occupied, clearance) then
                points[#points + 1] = { x = x, y = y, z = z, dx = dx, dz = dz, rotX = 0, rotY = 0, rotZ = 0, size = maxSize, row = row, col = col, layer = 0 }
            end
        end
    end

    -- 2. Слэкинг по приоритету: 
    -- Layer 1 для ряда 1, Layer 1 для ряда 2, ... Layer 1 для ряда N
    -- Layer 2 для ряда 1, Layer 2 для ряда 2, ...
    -- Layer 3 для ряда 1, ...
    for layer = 1, maxLayers do
        if #points >= needed then break end
        for row = 1, maxRows do
            if #points >= needed then break end
            -- Находим базы для этого ряда
            for _, base in ipairs(layer0Bases) do
                if #points >= needed then break end
                if base.row ~= row then
                    -- skip
                else
                    local y = base.y + layer * layerHeight
                    local supportY = base.y + (layer - 1) * layerHeight
                    local hasSupport = false
                    for _, p in ipairs(points) do
                        if math.abs(p.x - base.x) < 0.01 and math.abs(p.z - base.z) < 0.01
                           and math.abs(p.y - supportY) < 0.01 then
                            hasSupport = true
                            break
                        end
                    end
                    if not hasSupport then
                        for _, p in ipairs(occupied) do
                            if math.abs(p.x - base.x) < 0.01 and math.abs(p.z - base.z) < 0.01
                               and math.abs(p.y - supportY) < 0.01 then
                                hasSupport = true
                                break
                            end
                        end
                    end
                    if hasSupport and isFree3D(base.x, y, base.z, maxSize, occupied, clearance) then
                        points[#points + 1] = { x = base.x, y = y, z = base.z, dx = base.dx, dz = base.dz, rotX = 0, rotY = 0, rotZ = 0, size = maxSize, row = base.row, col = base.col, layer = layer }
                    end
                end
            end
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
