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

--- Применяет подмену точки спавна для доставки (подход storeDeliveries).
-- Модифицирует поля существующих записей IN PLACE, не создавая новых таблиц.
-- Для vehicleBuying/vehicleSelling: модифицирует g_currentMission.storeSpawnPlaces[1]
-- Для palletBuying: модифицирует palletSpawner.spawnPlaces[1] и fillTypeToSpawnPlaces
--- @param store table
--- @param target table -- deliveryTarget: {x,y,z, rotX,rotY,rotZ, dirX,dirY,dirZ, dirPerpX,dirPerpY,dirPerpZ}
--- @return boolean ok, string|nil reason
function FarmShopPhonePlacement.apply(store, target)
    -- Повторное применение всегда начинается с восстановления
    FarmShopPhonePlacement.restore()

    if target == nil then
        return false, "нет точки доставки"
    end

    local kind = store ~= nil and store.kind or nil
    local places = {}  -- все записи спавна, которые нужно модифицировать

    if kind == "palletBuying" then
        local placeable = store.placeable
        if placeable == nil then return false, "паллетная станция недоступна" end
        local station = placeable.spec_palletBuyingStation
        if station == nil then return false, "нет специализации паллетной станции" end
        local spawner = station.palletSpawner
        if spawner == nil then return false, "у станции нет PalletSpawner" end

        -- Собираем все первые записи из всех списков спавна
        if spawner.spawnPlaces ~= nil and #spawner.spawnPlaces > 0 then
            places[#places + 1] = spawner.spawnPlaces[1]
        end
        for _, list in pairs(spawner.fillTypeToSpawnPlaces or {}) do
            if list ~= nil and #list > 0 then
                local p = list[1]
                -- избегаем дублирования
                local alreadyAdded = false
                for _, existing in ipairs(places) do
                    if existing == p then alreadyAdded = true; break end
                end
                if not alreadyAdded then
                    places[#places + 1] = p
                end
            end
        end

        FarmShopPhone.patchedSpawners = FarmShopPhone.patchedSpawners or {}
        FarmShopPhone.patchedSpawners[spawner] = true
    else
        -- vehicleBuying / vehicleSelling / иные — storeSpawnPlaces[1] (как storeDeliveries)
        local mission = g_currentMission
        if mission ~= nil and mission.storeSpawnPlaces ~= nil and #mission.storeSpawnPlaces > 0 then
            places[#places + 1] = mission.storeSpawnPlaces[1]
        end
    end

    if #places == 0 then
        return false, "нет точек спавна для модификации"
    end

    -- Модифицируем поля существующих записей IN PLACE (подход storeDeliveries)
    for _, place in ipairs(places) do
        saveFields(place)
        place.startX, place.startY, place.startZ = target[1], target[2], target[3]
        place.rotX, place.rotY, place.rotZ = target[4], target[5], target[6]
        place.dirX, place.dirY, place.dirZ = target[7], target[8], target[9]
        place.dirPerpX, place.dirPerpY, place.dirPerpZ = target[10], target[11], target[12]
    end

    active = true
    activeKind = kind
    print(string.format("[FarmShopPhone][Placement] Delivery override: kind=%s, places=%d, at X=%.1f Y=%.1f Z=%.1f",
        tostring(kind), #places, target[1], target[2], target[3]))
    return true, nil
end

--- Совместимость со старым API: принимает план, но игнорирует его.
function FarmShopPhonePlacement.applyWithPlan(store, target, plan)
    return FarmShopPhonePlacement.apply(store, target)
end
