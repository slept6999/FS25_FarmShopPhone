-- FarmShopPhonePlacement.lua — подмена места спавна (подход storeDeliveres: IN PLACE, без проверок).
-- Модифицирует все записи spawnPlaces / storeSpawnPlaces на координаты игрока.
-- Игра сама размещает паллеты/технику в указанной области.

FarmShopPhonePlacement = {}

local savedFields = {}
local active = false
local activeKind = nil

local OVERRIDABLE_FIELDS = {
    "x", "y", "z",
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
        saved[field] = { value = place[field] }
    end
    savedFields[place] = saved
end

local function restoreFields(place)
    local saved = savedFields[place]
    if saved == nil then return end
    for field, state in pairs(saved) do
        place[field] = state.value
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

    local kind = store ~= nil and store.kind or nil
    local modified = 0
    local palletModified = 0

    -- Подход storeDeliveres: модифицируем все записи g_currentMission.storeSpawnPlaces
    -- для всех типов магазинов (техника и паллеты), без разделения по специализации.
    local mission = g_currentMission
    if mission ~= nil and mission.storeSpawnPlaces ~= nil then
        for _, place in ipairs(mission.storeSpawnPlaces) do
            saveFields(place)
            place.startX, place.startY, place.startZ = target[1], target[2], target[3]
            place.rotX, place.rotY, place.rotZ = target[4], target[5], target[6]
            place.dirX, place.dirY, place.dirZ = target[7], target[8], target[9]
            place.dirPerpX, place.dirPerpY, place.dirPerpZ = target[10], target[11], target[12]
            if target[13] ~= nil then place.teleportX = target[13] end
            if target[14] ~= nil then place.teleportY = target[14] end
            if target[15] ~= nil then place.teleportZ = target[15] end
            modified = modified + 1
        end
    end

    -- Для паллетных магазинов также модифицируем все записи palletSpawner.spawnPlaces
    -- (PalletSpawner использует свой список, а не общий storeSpawnPlaces).
    -- Поля в spawnPlaces называются x/y/z (не startX/Y/Z как в storeSpawnPlaces).
    if kind == "palletBuying" then
        local placeable = store.placeable
        if placeable ~= nil then
            local station = placeable.spec_palletBuyingStation
            if station ~= nil then
                local spawner = station.palletSpawner
                if spawner ~= nil and spawner.spawnPlaces ~= nil then
                    for _, place in ipairs(spawner.spawnPlaces) do
                        saveFields(place)
                        place.x, place.y, place.z = target[1], target[2], target[3]
                        place.rotX, place.rotY, place.rotZ = target[4], target[5], target[6]
                        place.dirX, place.dirY, place.dirZ = target[7], target[8], target[9]
                        place.dirPerpX, place.dirPerpY, place.dirPerpZ = target[10], target[11], target[12]
                        if target[13] ~= nil then place.teleportX = target[13] end
                        if target[14] ~= nil then place.teleportY = target[14] end
                        if target[15] ~= nil then place.teleportZ = target[15] end
                        modified = modified + 1
                        palletModified = palletModified + 1
                    end
                    FarmShopPhone.patchedSpawners = FarmShopPhone.patchedSpawners or {}
                    FarmShopPhone.patchedSpawners[spawner] = true
                end
            end
        end
    end

    if kind == "palletBuying" and palletModified == 0 then
        FarmShopPhonePlacement.restore()
        return false, "нет точек спавна паллет для модификации"
    end

    if modified == 0 then
        return false, "нет точек спавна для модификации"
    end

    active = true
    activeKind = kind
    print(string.format("[FarmShopPhone][Placement] Delivery override: places=%d, at X=%.1f Y=%.1f Z=%.1f",
        modified, target[1], target[2], target[3]))
    return true, nil
end
