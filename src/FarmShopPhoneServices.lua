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

    local points = {}
    for ring, radius in ipairs(radii) do
        local count = slots[ring] or 8
        for i = 1, count do
            local angle = (2 * math.pi * (i - 1)) / count + (ring - 1) * 0.35
            local cosA, sinA = math.cos(angle), math.sin(angle)
            local dx = dirX * cosA + perpX * sinA
            local dz = dirZ * cosA + perpZ * sinA
            points[#points + 1] = {
                x = player.x + dx * radius,
                y = player.y or 0,
                z = player.z + dz * radius,
                dx = dx,
                dz = dz,
                rotX = 0,
                rotY = 0,
                rotZ = 0
            }
        end
    end

    return { mode = "delivery", points = points }
end
