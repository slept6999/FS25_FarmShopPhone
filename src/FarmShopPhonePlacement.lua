-- FarmShopPhonePlacement.lua — модуль подмены места спавна для доставки.
-- Подход storeDeliveries: модифицируем поля существующей записи спавна IN PLACE.
-- Игра сама размещает паллеты/технику в пределах указанной области.
-- НЕ создаём новых таблиц, НЕ очищаем списки, НЕ подставляем свои узлы.

FarmShopPhonePlacement = {}

-- Хранилище оригинальных значений полей для восстановления
local savedFields = {}  -- [spawnPlaceTable] = { startX=..., startY=..., ... }
local active = false
local activeKind = nil

-- Поля, которые модифицируем при подмене
local OVERRIDABLE_FIELDS = {
    "startX", "startY", "startZ",
    "rotX", "rotY", "rotZ",
    "dirX", "dirY", "dirZ",
    "dirPerpX", "dirPerpY", "dirPerpZ",
}

local function saveFields(place)
    if savedFields[place] ~= nil then return end
    local saved = {}
    for _, field in ipairs(OVERRIDABLE_FIELDS) do
        saved[field] = place[field]
    end
    savedFields[place] = saved
end

local function restoreFields(place)
    local saved = savedFields[place]
    if saved == nil then return end
    for field, value in pairs(saved) do
        place[field] = value
    end
    savedFields[place] = nil
end

--- Восстанавливает все модифицированные точки спавна. Идемпотентно.
function FarmShopPhonePlacement.restore()
    local count = 0
    for place, _ in pairs(savedFields) do
        restoreFields(place)
        count = count + 1
    end
    savedFields = {}
    active = false
    activeKind = nil
    if FarmShopPhone ~= nil then FarmShopPhone.patchedSpawners = {} end
    if count > 0 then
        print("[FarmShopPhone][Placement] Restored " .. tostring(count) .. " spawn place(s).")
    end
    return true
end

function FarmShopPhonePlacement.isActive() return active end
function FarmShopPhonePlacement.getKind() return activeKind end

--- Применяет подмену точек спавна для доставки (подход storeDeliveries).
-- Модифицирует поля существующих записей IN PLACE, по одной записи на каждую точку плана.
-- Для vehicleBuying/vehicleSelling: модифицирует записи g_currentMission.storeSpawnPlaces
-- Для palletBuying: модифицирует palletSpawner.spawnPlaces и fillTypeToSpawnPlaces[*]
-- Если записей спавна меньше, чем точек в плане — добавляет новые записи в список.
--- @param store table
--- @param plan table -- план спавна: {mode="delivery", points={{x,y,z, rotX,rotY,rotZ, dirX,dirZ, dirPerpX,dirPerpZ, ...}, ...}}
--- @return boolean ok, string|nil reason
function FarmShopPhonePlacement.apply(store, plan)
    -- Повторное применение всегда начинается с восстановления
    FarmShopPhonePlacement.restore()

    local points = nil
    if plan ~= nil and plan.points ~= nil and #plan.points > 0 then
        -- Новый формат: план с массивом точек {mode="delivery", points={...}}
        points = plan.points
    elseif type(plan) == "table" and plan[1] ~= nil and type(plan[1]) == "number" then
        -- Старый формат: target как массив из 12 чисел {x,y,z, rotX,rotY,rotZ, dirX,dirY,dirZ, dirPerpX,dirPerpY,dirPerpZ}
        points = {{
            x = plan[1], y = plan[2], z = plan[3],
            rotX = plan[4], rotY = plan[5], rotZ = plan[6],
            dirX = plan[7], dirZ = plan[9],
            dirPerpX = plan[10], dirPerpZ = plan[12],
        }}
    end

    if points == nil or #points == 0 then
        return false, "нет точек в плане доставки"
    end

    local kind = store ~= nil and store.kind or nil
    local places = {}  -- все записи спавна, которые нужно модифицировать

    local spawner = nil
    local station = nil

    if kind == "palletBuying" then
        local placeable = store.placeable
        if placeable == nil then return false, "паллетная станция недоступна" end
        station = placeable.spec_palletBuyingStation
        if station == nil then return false, "нет специализации паллетной станции" end
        spawner = station.palletSpawner
        if spawner == nil then return false, "у станции нет PalletSpawner" end

        -- Собираем все существующие записи из списков спавна
        if spawner.spawnPlaces ~= nil then
            for _, p in ipairs(spawner.spawnPlaces) do
                places[#places + 1] = p
            end
        end
        for _, list in pairs(spawner.fillTypeToSpawnPlaces or {}) do
            if list ~= nil then
                for _, p in ipairs(list) do
                    local alreadyAdded = false
                    for _, existing in ipairs(places) do
                        if existing == p then alreadyAdded = true; break end
                    end
                    if not alreadyAdded then
                        places[#places + 1] = p
                    end
                end
            end
        end

        FarmShopPhone.patchedSpawners = FarmShopPhone.patchedSpawners or {}
        FarmShopPhone.patchedSpawners[spawner] = true
    else
        -- vehicleBuying / vehicleSelling / иные — storeSpawnPlaces (как storeDeliveries)
        local mission = g_currentMission
        if mission ~= nil and mission.storeSpawnPlaces ~= nil then
            for _, p in ipairs(mission.storeSpawnPlaces) do
                places[#places + 1] = p
            end
        end
    end

    local needed = #points

    -- Если записей спавна меньше, чем точек в плане — добавляем новые записи
    while #places < needed do
        local newPlace = {}
        places[#places + 1] = newPlace
        if kind == "palletBuying" and spawner ~= nil then
            spawner.spawnPlaces = spawner.spawnPlaces or {}
            table.insert(spawner.spawnPlaces, newPlace)
        elseif kind ~= "palletBuying" and g_currentMission ~= nil then
            g_currentMission.storeSpawnPlaces = g_currentMission.storeSpawnPlaces or {}
            table.insert(g_currentMission.storeSpawnPlaces, newPlace)
        end
    end

    if #places == 0 then
        return false, "нет точек спавна для модификации"
    end

    -- Модифицируем поля существующих записей IN PLACE (подход storeDeliveries)
    -- по одной записи на каждую точку плана
    for i, point in ipairs(points) do
        local place = places[i]
        if place == nil then break end
        saveFields(place)
        place.startX = point.x
        place.startY = point.y
        place.startZ = point.z
        place.rotX = point.rotX or 0
        place.rotY = point.rotY or 0
        place.rotZ = point.rotZ or 0
        place.dirX = point.dirX or 0
        place.dirY = 0
        place.dirZ = point.dirZ or 0
        place.dirPerpX = point.dirPerpX or 0
        place.dirPerpY = 0
        place.dirPerpZ = point.dirPerpZ or 0
    end

    active = true
    activeKind = kind
    print(string.format(
        "[FarmShopPhone][Placement] Delivery override: kind=%s, places=%d, points=%d",
        tostring(kind), #places, needed
    ))
    -- Сохраняем точки плана для перемещения созданных паллет через хук onSpawnSearchFinished.
    -- PalletSpawner использует только spawnPlaces[1], поэтому остальные паллеты
    -- нужно переместить в позиции из плана после создания объектом.
    if FarmShopPhone ~= nil then
        FarmShopPhone.deliveryPlanPoints = {}
        for _, p in ipairs(points) do
            table.insert(FarmShopPhone.deliveryPlanPoints, {
                x = p.x, y = p.y, z = p.z,
                dirX = p.dirX, dirZ = p.dirZ,
                dirPerpX = p.dirPerpX, dirPerpZ = p.dirPerpZ,
            })
        end
    end
    return true, nil
end

--- Совместимость со старым API: принимает план и применяет все его точки.
function FarmShopPhonePlacement.applyWithPlan(store, plan, _ignored)
    return FarmShopPhonePlacement.apply(store, plan)
end
