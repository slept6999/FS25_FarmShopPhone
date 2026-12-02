-- FarmShopPhonePlacement.lua — подмена места спавна (подход storeDeliveres: IN PLACE, без проверок).
-- Модифицирует только одну запись storeSpawnPlaces[1] (как в модуле Store Deliveres).
-- Игра сама размещает паллеты/технику в указанной области.

FarmShopPhonePlacement = {}

local savedFields = {}
local active = false
local activeKind = nil

local OVERRIDABLE_FIELDS = {
    "startX", "startY", "startZ",
    "rotX", "rotY", "rotZ",
    "dirX", "dirY", "dirZ",
    "dirPerpX", "dirPerpY", "dirPerpZ",
    "teleportX", "teleportY", "teleportZ",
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

function FarmShopPhonePlacement.apply(store, target)
    FarmShopPhonePlacement.restore()

    if target == nil then
        return false, "нет точки доставки"
    end

    -- Подход storeDeliveres: модифицируем только g_currentMission.storeSpawnPlaces[1]
    -- для всех типов магазинов (техника и паллеты), без разделения по специализации.
    local mission = g_currentMission
    if mission == nil or mission.storeSpawnPlaces == nil or #mission.storeSpawnPlaces == 0 then
        return false, "нет storeSpawnPlaces"
    end

    local place = mission.storeSpawnPlaces[1]

    saveFields(place)
    -- Модифицируем поля существующей записи IN PLACE (подход storeDeliveres)
    place.startX, place.startY, place.startZ = target[1], target[2], target[3]
    place.rotX, place.rotY, place.rotZ = target[4], target[5], target[6]
    place.dirX, place.dirY, place.dirZ = target[7], target[8], target[9]
    place.dirPerpX, place.dirPerpY, place.dirPerpZ = target[10], target[11], target[12]
    if target[13] ~= nil then place.teleportX = target[13] end
    if target[14] ~= nil then place.teleportY = target[14] end
    if target[15] ~= nil then place.teleportZ = target[15] end

    active = true
    activeKind = store ~= nil and store.kind or nil
    print(string.format("[FarmShopPhone][Placement] Delivery override: place=1, at X=%.1f Y=%.1f Z=%.1f",
        target[1], target[2], target[3]))
    return true, nil
end
