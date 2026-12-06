--[=[
Файл: FarmShopPhoneServices.lua
Назначение: чистая функция расчёта комиссии доставки без работы с игровым UI или балансом.
Подсистема: тарифная логика, используемая Finance и экраном подтверждения заказа.
Зависимости: вызывающий код передаёт контекст; глобальная таблица создаётся здесь.
Входная структура ctx: fulfillment, fees{rate,min,max}, goodsTotal. Выход — число денег,
округлённое до целого и ограниченное снизу/сверху. Состояние игрока не меняется.
Загрузка происходит через modDesc до UI/Finance; сама функция вызывается явно.
]=]

FarmShopPhoneServices = {}

-- Назначение: вычислить фиксируемую для данного заказа цену доставки.
-- Параметры: ctx — таблица контекста; fulfillment отличает доставку от самовывоза,
-- fees может переопределить ставку и границы, goodsTotal — сумма товаров в валюте игры.
-- Результат: целое число; 0 для nil/самовывоза, иначе round(total*rate), ограниченный
-- [min,max]. Функция чистая: не списывает деньги и не меняет ctx.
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
