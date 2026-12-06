--[=[
Файл: FarmShopPhonePlacement.lua
Назначение: временно перенести игровые loading/spawn-зоны к автоматически рассчитанной
точке перед игроком и вернуть исходные данные после завершения заказа.
Подсистема: интеграция геометрии доставки с двумя штатными путями игры:
mission.storeSpawnPlaces для стандартной покупки и PalletSpawner для паллетных станций.
Зависимости: FarmShopPhoneDelivery формирует target; FarmShopPhoneOrders вызывает apply,
следит за очередью и вызывает restoreIfIdle; магазинная запись несёт placeable/spec.
Игровые структуры: g_currentMission.storeSpawnPlaces; placeable.spec_palletBuyingStation.palletSpawner;
spawnPlaces/fillTypeToSpawnPlaces/spawnQueue/currentObjectToSpawn.
Вход: store и 15-значный target pose. Выход: bool, optional error. Для PalletSpawner
переносит все штатные прямоугольники и per-fillType зоны, сохраняя размеры/взаимные
смещения, затем восстанавливает исходные ссылки после окончания очереди загрузки.
Состояние модуля: savedPalletSpawnAreas и activeKind; состояние FarmShopPhone.patchedSpawners
используется для ожидания незавершённого спавна. Сам предмет здесь не создаётся.
]=]

FarmShopPhonePlacement = {}

local savedPalletSpawnAreas = {}
local activeKind = nil

-- Форматирует отладочный текст с x/y/z игрока и расстоянием до target; возвращает "" при пропусках.
local function getPlayerOffsetText(target)
    -- Назначение: сформировать отладочный суффикс с расстоянием от персонажа до зоны.
    -- Параметр target — pose-массив; возвращает пустую строку при неполных координатах,
    -- иначе форматированную строку. Геометрию и состояние не меняет.
    if type(target[1]) ~= "number" or type(target[3]) ~= "number"
            or type(target[13]) ~= "number" or type(target[14]) ~= "number"
            or type(target[15]) ~= "number" then
        return ""
    end
    local dx = target[1] - target[13]
    local dz = target[3] - target[15]
    return string.format(" player=(%.1f, %.1f, %.1f) offset=%.1fm",
        target[13], target[14], target[15], math.sqrt(dx * dx + dz * dz))
end

-- Поверхностно копирует все поля одной spawn-zone, не меняя исходную таблицу.
local function copyPlace(sourcePlace)
    -- Назначение: сделать поверхностную копию описания spawn-зоны, чтобы перенос не
    -- изменял исходную таблицу. Поля вложенных объектов намеренно копируются по ссылке.
    -- Параметр sourcePlace — таблица зоны; результат — новая таблица с теми же полями.
    local place = {}
    for field, value in pairs(sourcePlace) do
        place[field] = value
    end
    return place
end

-- Пересчитывает start position и базис одной spawn-zone относительно нового delivery pose.
local function relocateSpawnPlace(sourcePlace, sourceOrigin, target)
    -- Назначение: скопировать одну зону и преобразовать её позицию из базиса исходной
    -- станции в базис доставки. Параметры: зона, первая штатная зона как начало базиса,
    -- target — 15 чисел (позиция, rotation, оси, позиция игрока). Возвращает копию либо
    -- nil для не-таблицы. Размеры и прочие поля сохраняются; старт и оси заменяются.
    if type(sourcePlace) ~= "table" then
        return nil
    end
    local place = copyPlace(sourcePlace)
    local dx = (tonumber(sourcePlace.startX) or sourceOrigin.startX) - sourceOrigin.startX
    local dz = (tonumber(sourcePlace.startZ) or sourceOrigin.startZ) - sourceOrigin.startZ
    local sourceDirX = tonumber(sourceOrigin.dirX) or 0
    local sourceDirZ = tonumber(sourceOrigin.dirZ) or 1
    local sourcePerpX = tonumber(sourceOrigin.dirPerpX) or sourceDirZ
    local sourcePerpZ = tonumber(sourceOrigin.dirPerpZ) or -sourceDirX
    local rightOffset = dx * sourceDirX + dz * sourceDirZ
    local forwardOffset = dx * sourcePerpX + dz * sourcePerpZ

    place.startX = target[1] + rightOffset * target[7] + forwardOffset * target[10]
    local sourceY = tonumber(sourceOrigin.startY) or target[2]
    place.startY = target[2] + (tonumber(sourcePlace.startY) or sourceY) - sourceY
    place.startZ = target[3] + rightOffset * target[9] + forwardOffset * target[12]
    place.rotX, place.rotY, place.rotZ = target[4], target[5], target[6]
    place.dirX, place.dirY, place.dirZ = target[7], target[8], target[9]
    place.dirPerpX, place.dirPerpY, place.dirPerpZ = target[10], target[11], target[12]
    return place
end

-- Преобразует список зон и пропускает некорректные элементы; возвращает новую таблицу.
local function relocateSpawnPlaces(sourcePlaces, sourceOrigin, target)
    -- Назначение: перенести последовательность зон тем же преобразованием.
    -- Параметры: исходный список, начало базиса, target; результат — новый список,
    -- пропускающий не-табличные записи. Исходные зоны не мутируются.
    local places = {}
    for _, sourcePlace in ipairs(type(sourcePlaces) == "table" and sourcePlaces or {}) do
        local place = relocateSpawnPlace(sourcePlace, sourceOrigin, target)
        if place ~= nil then
            table.insert(places, place)
        end
    end
    return places
end

-- Преобразует per-fillType массивы, сохраняя соответствие fillType -> список зон.
local function relocateFillTypeSpawnLists(sourceLists, sourceOrigin, target)
    -- Назначение: перенести списки зон каждого fillType, сохраняя ключи соответствия.
    -- Возвращает новую таблицу и число ключей; используется PalletSpawner, чтобы выбранный
    -- тип товара искал место в своей исходной геометрии, уже перемещённой к доставке.
    local lists = {}
    local count = 0
    for fillType, sourcePlaces in pairs(type(sourceLists) == "table" and sourceLists or {}) do
        lists[fillType] = relocateSpawnPlaces(sourcePlaces, sourceOrigin, target)
        count = count + 1
    end
    return lists, count
end

-- Возвращает исходные spawnPlaces/fillTypeToSpawnPlaces и очищает transient state.
function FarmShopPhonePlacement.restore()
    -- Назначение: восстановить исходные списки зон у каждого временно изменённого
    -- PalletSpawner. Аргументов нет; возвращает true. Сбрасывает локальный кэш,
    -- patchedSpawners и activeKind; безопасно вызывается повторно.
    local count = 0
    for spawner, saved in pairs(savedPalletSpawnAreas) do
        spawner.spawnPlaces = saved.spawnPlaces
        spawner.fillTypeToSpawnPlaces = saved.fillTypeToSpawnPlaces
        count = count + 1
    end
    savedPalletSpawnAreas = {}
    activeKind = nil
    if FarmShopPhone ~= nil then
        FarmShopPhone.patchedSpawners = {}
    end
    if count > 0 then
        print(string.format("[FarmShopPhone][Placement] Restored native PalletSpawner lists: %d", count))
    end
    return true
end

-- Проверяет currentObjectToSpawn и spawnQueue каждого изменённого PalletSpawner.
function FarmShopPhonePlacement.hasPendingPalletSpawns()
    -- Назначение: определить, занят ли любой изменённый спавнер незавершённой загрузкой.
    -- Возвращает bool по currentObjectToSpawn или непустому spawnQueue; используется,
    -- чтобы не восстановить геометрию посреди очереди.
    for spawner in pairs(FarmShopPhone ~= nil and FarmShopPhone.patchedSpawners or {}) do
        local queue = spawner.spawnQueue
        if spawner.currentObjectToSpawn ~= nil
                or (type(queue) == "table" and #queue > 0) then
            return true
        end
    end
    return false
end

-- Вызывает restore только при нулевых pending loads и пустых очередях.
function FarmShopPhonePlacement.restoreIfIdle()
    -- Назначение: восстановить зоны лишь когда нет pendingLoadCount и активных очередей.
    -- Возвращает false при занятой загрузке, иначе результат restore().
    if FarmShopPhone ~= nil and ((FarmShopPhone.pendingLoadCount or 0) > 0
            or FarmShopPhonePlacement.hasPendingPalletSpawns()) then
        return false
    end
    return FarmShopPhonePlacement.restore()
end

-- Возвращает kind последнего применённого режима размещения или nil.
function FarmShopPhonePlacement.getKind()
    -- Назначение: вернуть тип последнего применённого режима размещения (или nil).
    -- Аргументов нет; используется другими частями мода для диагностики/ветвления.
    return activeKind
end

function FarmShopPhonePlacement.apply(store, target)
    -- Назначение: подготовить игровую зону к доставке для выбранного магазина.
    -- Параметры: store — запись магазина (kind/placeable); target — pose-массив.
    -- Сначала требует завершения предыдущей очереди и валидных координат. Для palletBuying
    -- переносит штатные зоны конкретного PalletSpawner; для обычного магазина перемещает
    -- mission.storeSpawnPlaces[1]. Результат bool,error; при успехе сохраняет ссылки для
    -- последующего восстановления, а при ошибке сообщает причину без частичной подмены.
    if not FarmShopPhonePlacement.restoreIfIdle() then
        return false, "предыдущая загрузка заказа ещё не завершена"
    end
    if type(target) ~= "table"
            or type(target[1]) ~= "number"
            or type(target[2]) ~= "number"
            or type(target[3]) ~= "number" then
        return false, "нет корректной точки доставки"
    end

    local kind = store ~= nil and store.kind or nil
    if kind == "palletBuying" then
        local placeable = store.placeable
        local station = placeable ~= nil and placeable.spec_palletBuyingStation or nil
        local spawner = station ~= nil and station.palletSpawner or nil
        if spawner == nil then
            return false, "у паллетной станции нет PalletSpawner"
        end
        local nativePlaces = spawner.spawnPlaces
        local sourceOrigin = type(nativePlaces) == "table" and nativePlaces[1] or nil
        if sourceOrigin == nil then
            return false, "у паллетной станции нет штатных зон спавна"
        end
        local deliveryPlaces = relocateSpawnPlaces(nativePlaces, sourceOrigin, target)
        if #deliveryPlaces == 0 then
            return false, "не удалось перенести штатные зоны спавна"
        end
        local deliveryFillTypeLists, fillTypeCount =
            relocateFillTypeSpawnLists(spawner.fillTypeToSpawnPlaces, sourceOrigin, target)

        savedPalletSpawnAreas[spawner] = {
            spawnPlaces = spawner.spawnPlaces,
            fillTypeToSpawnPlaces = spawner.fillTypeToSpawnPlaces
        }
        spawner.spawnPlaces = deliveryPlaces
        if deliveryFillTypeLists ~= nil then
            spawner.fillTypeToSpawnPlaces = deliveryFillTypeLists
        end
        FarmShopPhone.patchedSpawners = FarmShopPhone.patchedSpawners or {}
        FarmShopPhone.patchedSpawners[spawner] = true
        activeKind = kind
        print(string.format(
            "[FarmShopPhone][Placement] Store delivery area routed to PalletSpawner: places=%d fillTypes=%d target=(%.1f, %.1f, %.1f)%s",
            #deliveryPlaces, fillTypeCount, target[1], target[2], target[3],
            getPlayerOffsetText(target)))
        return true, nil
    end

    local mission = g_currentMission
    local place = mission ~= nil and mission.storeSpawnPlaces ~= nil
        and mission.storeSpawnPlaces[1] or nil
    if place == nil then
        return false, "нет основной точки спавна магазина"
    end
    place.startX, place.startY, place.startZ = target[1], target[2], target[3]
    place.rotX, place.rotY, place.rotZ = target[4], target[5], target[6]
    place.dirX, place.dirY, place.dirZ = target[7], target[8], target[9]
    place.dirPerpX, place.dirPerpY, place.dirPerpZ = target[10], target[11], target[12]
    place.teleportX, place.teleportY, place.teleportZ = target[13], target[14], target[15]
    activeKind = kind
    print(string.format("[FarmShopPhone][Placement] Store spawn location set: target=(%.1f, %.1f, %.1f)%s",
        target[1], target[2], target[3], getPlayerOffsetText(target)))
    return true, nil
end
