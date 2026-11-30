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

    local function isFree(x, z)
        for _, point in ipairs(occupied) do
            local dx = x - (point.x or 0)
            local dz = z - (point.z or 0)
            if (dx * dx + dz * dz) ^ 0.5 <= clearance then
                return false
            end
        end
        return true
    end

    local points = {}
    for ring, radius in ipairs(radii) do
        local count = slots[ring] or 8
        for i = 1, count do
            local angle = (2 * math.pi * (i - 1)) / count + (ring - 1) * 0.35
            local cosA, sinA = math.cos(angle), math.sin(angle)
            local dx = dirX * cosA + perpX * sinA
            local dz = dirZ * cosA + perpZ * sinA
            local x = player.x + dx * radius
            local z = player.z + dz * radius
            if isFree(x, z) then
                points[#points + 1] = {
                    x = x,
                    y = player.y or 0,
                    z = z,
                    dx = dx,
                    dz = dz,
                    rotX = 0,
                    rotY = 0,
                    rotZ = 0
                }
            end
        end
    end

    return { mode = "delivery", points = points }
end

local function copyValue(value)
    if type(value) ~= "table" then
        return value
    end
    local result = {}
    for key, item in pairs(value) do
        result[key] = copyValue(item)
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

    -- Золотой путь самовывоза: никаких резолверов, планировщиков и спавнеров.
    if ctx.fulfillment == "pickup" then
        return {
            ok = true,
            mode = "pickup",
            deliveryFee = 0,
            plan = { mode = "pickup", points = {} }
        }
    end

    local resolved = nil
    if adapters ~= nil and adapters.resolveStore ~= nil then
        local rok, result = pcall(adapters.resolveStore, ctx)
        if not rok or result == false or (type(result) == "table" and result.ok == false) then
            return { ok = false, reason = "не удалось определить магазин" }
        end
        resolved = result
    end

    local plan = FarmShopPhoneServices.plan(ctx)
    local token = nil
    if adapters ~= nil and adapters.apply ~= nil then
        local aok, result = pcall(adapters.apply, plan)
        if not aok then
            return { ok = false, reason = tostring(result) }
        end
        token = result
    end

    return {
        ok = true,
        mode = "delivery",
        deliveryFee = fee,
        plan = plan,
        token = token,
        resolved = resolved
    }
end
