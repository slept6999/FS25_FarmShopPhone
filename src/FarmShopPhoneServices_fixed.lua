-- FarmShopPhoneServices_fixed.lua — исправленный planner с учетом всех 6 правок
-- НЕ ЗАМЕНЯЕТ оригинал, служит эталоном для согласования

FarmShopPhoneServices = {}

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
    local hy1 = h1 * 0.5
    local hy2 = h2 * 0.5
    -- y = центр или низ? В FS25 startY = terrainHeight = НИЗ паллеты
    -- Тогда верха: y1 + h1, y2 + h2
    return not (y1 + h1 <= y2 or y2 + h2 <= y1)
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
local function findVerticalSupport(x, z, bottomY, upperPallet, points, occupied, eps)
    eps = eps or 0.05  -- допуск по вертикали между верхом опоры и низом верхней
    
    -- 1. Ищем в уже размещённых points (текущий заказ)
    for _, p in ipairs(points) do
        local supportTop = p.y + p.height
        if math.abs(supportTop - bottomY) <= eps
            and math.abs(p.x - x) <= 0.01
            and math.abs(p.z - z) <= 0.01
            and p.width >= upperPallet.width - 0.001
            and p.length >= upperPallet.length - 0.001 then
            return p
        end
    end
    
    -- 2. Ищем в occupied (внешние объекты)
    for _, p in ipairs(occupied or {}) do
        local supportTop = p.y + p.height
        if math.abs(supportTop - bottomY) <= eps
            and math.abs(p.x - x) <= 0.01
            and math.abs(p.z - z) <= 0.01
            and (p.width or 1) >= upperPallet.width - 0.001
            and (p.length or 1) >= upperPallet.length - 0.001 then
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
-- 3. ОСНОВНОЙ PLANNER: КОЛЬЦЕВОЕ ЗАПОЛНЕНИЕ С ОБЩИМИ СЛОТАМИ
-- ============================================================

--- Строит общий список слотов для текущего радиуса (одинаковый для всех типов палет)
local function buildRingSlots(player, R, dirX, dirZ, perpX, perpZ, terrainHeightFn, maxPalletWidth, clearance)
    local slots = {}
    -- Используем минимальную ширину среди палет для расчёта углового шага
    -- (чтобы гарантировать, что ЛЮБАЯ палета влезет в слот)
    local minChord = maxPalletWidth + clearance
    local angleStep = 2 * math.asin(math.min(1, minChord / (2 * R)))
    local maxSlots = math.floor(2 * math.pi / angleStep)
    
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
        -- Нужен bottomY для поиска опоры
        local bottomY = slot.groundY + (layer - 1) * (pallet.height + verticalClearance)
        support = findVerticalSupport(x, z, bottomY, pallet, points, occupied)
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

--- Главная функция planner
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
    local verticalClearance = ctx.verticalClearance or 0.1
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
    
    local points = {}
    
    -- 1. Собираем ВСЕ кольца до maxRadius
    local allRings = {}
    local R = math.sqrt(typeList[1].width^2 + typeList[1].length^2) * 0.5 + 1.0
    local ringStep = math.max(typeList[1].width, typeList[1].length) + clearance
    
    while R <= maxRadius do
        local ringSlots = buildRingSlots(player, R, dirX, dirZ, perpX, perpZ, terrainHeightFn, maxWidth, clearance)
        for _, slot in ipairs(ringSlots) do slot.ring = R end
        table.insert(allRings, { radius = R, slots = ringSlots })
        R = R + ringStep
    end
    
    -- 2. Проходим по слоям 0, 1, 2... и для КАЖДОГО слоя пробуем ВСЕ кольца
    for layer = 0, maxLayers - 1 do
        if #points >= needed then break end
        
        local placedInLayer = 0
        
        -- Внутри слоя пробуем разместить оставшиеся паллеты во ВСЕХ кольцах
        for _, ring in ipairs(allRings) do
            if #points >= needed then break end
            
            for _, ptype in ipairs(typeList) do
                if ptype.remaining <= 0 then goto next_type end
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
                ::next_type::
            end
        end
        
        -- Если в этом слое ничего не разместили по всем кольцам - дальше нет смысла
        if placedInLayer == 0 then
            break
        end
    end
    
    return { mode = "delivery", points = points }
end

-- ============================================================
-- 4. ЭКСПОРТ ВСПОМОГАТЕЛЬНЫХ ФУНКЦИЙ ДЛЯ ТЕСТОВ
-- ============================================================

FarmShopPhoneServices._internal = {
    obbIntersects = obbIntersects,
    isFree3D_OBB = isFree3D_OBB,
    findVerticalSupport = findVerticalSupport,
    getSupportedY = getSupportedY,
    buildRingSlots = buildRingSlots,
    tryPlaceInSlot = tryPlaceInSlot
}

return FarmShopPhoneServices