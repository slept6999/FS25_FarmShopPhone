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

--- Чистый planner: строит точки размещения, не меняя состояние игры.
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

    local function isFree(x, y, z)
        for _, point in ipairs(occupied) do
            local dx = x - (point.x or 0)
            local dy = y - (point.y or 0)
            local dz = z - (point.z or 0)
            if (dx * dx + dy * dy + dz * dz) ^ 0.5 <= clearance then
                return false
            end
        end
        return true
    end

    -- Стратегия: максимизируем заполнение ближайшего кольца (ring 1, ~4.5м)
    -- перед переходом к дальним кольцам. 4-5 палет ≈ 5-6м.
    -- Ring 1 заполняем полностью по земле, затем сткуем слоями вверх.
    -- Ring 2/3 используем только если ring 1 + слои исчерпаны.

    local points = {}
    local ring1Bases = {}  -- позиции ring 1 для стэкинга
    local maxLayers = layout.maxLayers or 4
    local layerHeight = layout.layerHeight
        or (ctx.items ~= nil and ctx.items[1] ~= nil and ctx.items[1].size ~= nil and ctx.items[1].size.h) or 1.2

    -- Считаем нужное количество палет
    local needed = 0
    for _, item in ipairs(ctx.items or {}) do
        needed = needed + math.max(1, math.floor(tonumber(item.count) or 1))
    end

    -- Ring 1 (ближайшее, ~4.5м) — заполняем по земле
    local ring1Radius = radii[1] or 4.5
    local ring1Slots = slots[1] or 8
    for i = 1, ring1Slots do
        if #points >= needed then break end
        local angle = (2 * math.pi * (i - 1)) / ring1Slots
        local cosA, sinA = math.cos(angle), math.sin(angle)
        local dx = dirX * cosA + perpX * sinA
        local dz = dirZ * cosA + perpZ * sinA
        local x = player.x + dx * ring1Radius
        local y = player.y or 0
        local z = player.z + dz * ring1Radius
        ring1Bases[#ring1Bases + 1] = { x = x, y = y, z = z, dx = dx, dz = dz }
        if isFree(x, y, z) then
            points[#points + 1] = { x = x, y = y, z = z, dx = dx, dz = dz, rotX = 0, rotY = 0, rotZ = 0 }
        end
    end

    -- Стэкинг на ring 1: слои 1..maxLayers (над землёй)
    for layer = 1, maxLayers do
        if #points >= needed then break end
        for _, base in ipairs(ring1Bases) do
            if #points >= needed then break end
            local y = base.y + layer * layerHeight
            if isFree(base.x, y, base.z) then
                points[#points + 1] = { x = base.x, y = y, z = base.z, dx = base.dx, dz = base.dz, rotX = 0, rotY = 0, rotZ = 0 }
            end
        end
    end

    -- Ring 2 и далее (7м, 9.5м...) — только если всё ещё нужно
    if #points < needed then
        for ring = 2, #radii do
            if #points >= needed then break end
            local radius = radii[ring]
            local count = slots[ring] or 8
            for i = 1, count do
                if #points >= needed then break end
                local angle = (2 * math.pi * (i - 1)) / count + (ring - 1) * 0.35
                local cosA, sinA = math.cos(angle), math.sin(angle)
                local dx = dirX * cosA + perpX * sinA
                local dz = dirZ * cosA + perpZ * sinA
                local x = player.x + dx * radius
                local y = player.y or 0
                local z = player.z + dz * radius
                if isFree(x, y, z) then
                    points[#points + 1] = { x = x, y = y, z = z, dx = dx, dz = dz, rotX = 0, rotY = 0, rotZ = 0 }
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
