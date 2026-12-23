--[=[
Файл: FarmShopPhoneDelivery.lua
Назначение: вычислять автоматическую зону доставки относительно игрока и направления камеры.
Подсистема: геометрия доставки; результат потребляют FarmShopPhonePlacement и Orders.
Состав: локализационный accessor, построение pose-вектора точки, обновление позиции.
Зависимости: основное состояние/параметры определены в FarmShopPhone.lua; вызывается
при выборе доставки, открытии магазина и обновлении заказа; Placement применяет результат.
Игровые API: getCamera/localDirectionToWorld/getWorldTranslation/getWorldRotation,
getTerrainHeightAtWorldPos, g_localPlayer.rootNode и mission.terrainRootNode.
Вход: выбранный магазин и размер зоны (сейчас размер хранится, но координаты вычисляются
фиксированными расстояниями); выход: deliveryTarget из 15 чисел — положение, вращение,
оси зоны и позиция персонажа. Функция не создаёт игровых предметов.
Состояние: FarmShopPhone.deliverySize и deliveryTarget. Выполняется синхронно при
подготовке и повторно при перемещении игрока; камера используется только для yaw-проекции.
]=]

-- Возвращает строку по l10n ключу; helper оставлен для общего стиля модулей.
local function getText(name)
    -- Назначение: вернуть локализованный текст по ключу; параметр name — ключ l10n,
    -- результат — строка g_i18n. В текущем файле accessor оставлен для общего стиля,
    -- но напрямую ниже не вызывается.
    return g_i18n:getText(name)
end

-- Назначение: собрать 15-компонентную позу автоматической зоны перед игроком.
-- Параметры: self — состояние мода; store — выбранная запись магазина (пока не читается);
-- size — необязательная таблица размеров, иначе {width=2,height=1.2,length=2.4}.
-- Результат bool: false при отсутствии камеры/игрока/terrain или вырожденном направлении;
-- true при записи self.deliveryTarget. Логика берёт горизонтальное направление камеры,
-- смещает начало зоны на 2.5 м вперёд и 2.45 м влево, затем берёт высоту terrain.
-- Затрагивает deliverySize/deliveryTarget; вызывается Shop и повторяется Orders:update.
function FarmShopPhone:prepareDeliveryTarget(store, size)
    size = size or { width = 2.0, height = 1.2, length = 2.4 }
    self.deliverySize = size

    local cam = getCamera()
    local playerNode = g_localPlayer ~= nil and g_localPlayer.rootNode or nil
    local terrainRootNode = g_currentMission ~= nil and g_currentMission.terrainRootNode or nil
    if cam == nil or playerNode == nil or terrainRootNode == nil then
        return false
    end

    -- StoreDeliveries uses camera local -Z as forward and -2.45 on local X
    -- for the left edge of a 4.9 m long side. Normalize on the ground plane
    -- so looking up/down cannot skew the spawn area's axes.
    local backX, _, backZ = localDirectionToWorld(cam, 0, 0, 1)
    local horizontalLength = math.sqrt(backX * backX + backZ * backZ)
    if horizontalLength <= 0 then
        return false
    end
    backX, backZ = backX / horizontalLength, backZ / horizontalLength
    local forwardX, forwardZ = -backX, -backZ
    local rightX, rightZ = backZ, -backX

    local playerX, playerY, playerZ = getWorldTranslation(playerNode)
    local forwardDistance = 2.5
    local halfLongSide = 2.45
    local x = playerX + forwardX * forwardDistance - rightX * halfLongSide
    local y = playerY
    local z = playerZ + forwardZ * forwardDistance - rightZ * halfLongSide
    y = getTerrainHeightAtWorldPos(terrainRootNode, x, y, z)

    local rx, ry, rz = getWorldRotation(cam)

    self.deliveryTarget = {
        x, y, z,
        rx, ry, rz,
        rightX, 0, rightZ, -- длинная сторона зоны направлена вправо от камеры
        backX, 0, backZ,   -- dirPerpX, dirPerpY, dirPerpZ
        playerX, playerY, playerZ -- телепортация/ориентир от позиции персонажа
    }

    return true
end

-- Назначение: пересчитать точку доставки для текущего игрока в активном режиме delivery.
-- Параметр self — FarmShopPhone. Возвращает false при неподходящем состоянии, иначе
-- результат prepareDeliveryTarget(store, deliverySize). Обновляет deliveryTarget.
function FarmShopPhone:refreshDeliveryPlacement()
    if self.fulfillment ~= "delivery" or self.orderStore == nil then return false end
    return self:prepareDeliveryTarget(self.orderStore, self.deliverySize)
end
