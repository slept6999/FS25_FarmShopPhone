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
переносит штатные прямоугольники и per-fillType зоны; во время длинной очереди временно
удлиняет каждую существующую строку на число заказанных палет. Нативный FindPlaceTask
сохраняет поиск свободного места и проверку коллизий. Исходные зоны/размеры восстанавливаются.
Состояние модуля: savedPalletSpawnAreas и activeKind; состояние FarmShopPhone.patchedSpawners
используется для ожидания незавершённого спавна. Сам предмет здесь не создаётся.
]=]

FarmShopPhonePlacement = {}

local savedPalletSpawnAreas = {}
local activeKind = nil
local expandedRowWidths = {}
local expandedQueueCounts = {}
local spawnRequestCounts = {}
local rowResizeDiagnostics = {}
local savedPackagingNorms = {}

-- Нормы упаковки по fillType для паллетных станций: файл объекта и его размер.
-- Применяются только к объектам HofBergmann (folder в исходном пути объекта):
-- на других картах чужие объекты не затрагиваются.
local PACKAGING_NORMS = {
    FISHFEED = { folder = "fishFood/", filename = "objects/pallets/fishFood/fishFood.xml", size = { width = 0.4, length = 0.4, height = 0.53 } },
    PIGLETFOOD = { folder = "pigletFoodSack/", filename = "objects/pallets/pigletFoodSack/pigletFoodSack.xml", size = { width = 0.782, length = 0.482, height = 0.134 } },
    MILKPOWDER = { folder = "milkPowderSack/", filename = "objects/pallets/milkPowderSack/milkPowderSack.xml", size = { width = 0.782, length = 0.482, height = 0.134 } },
    DOGFOOD = { folder = "dogFood/", filename = "objects/pallets/dogFood/dogFood.xml", size = { width = 0.782, length = 0.482, height = 0.134 } },
    CATFOOD = { folder = "catFoodPallet/", filename = "objects/pallets/catFoodPallet/catFoodPallet.xml", size = { width = 0.6, length = 0.41, height = 0.15 } },
}

-- Увеличивает две (или иное исходное число) существующие строки под всю очередь.
-- Аргумент spawner — экземпляр PalletSpawner. Меняет только временные delivery-place
-- width/start координаты; при опустевшей очереди возвращает геометрию этих копий.
local function resizeRowsForQueue(spawner, requestedFillType)
    local queue = spawner.spawnQueue
    if type(queue) ~= "table" or #queue == 0 then
        if spawner.currentObjectToSpawn == nil then
            local saved = expandedRowWidths[spawner]
            if saved ~= nil then
                for place, geometry in pairs(saved) do
                    place.width = geometry.width
                    place.startX, place.startY, place.startZ =
                        geometry.startX, geometry.startY, geometry.startZ
                end
                expandedRowWidths[spawner] = nil
                expandedQueueCounts[spawner] = nil
            end
        end
        return
    end

    local pending = spawner.currentObjectToSpawn or queue[1]
    local fillType = pending ~= nil and pending.fillType or requestedFillType
    local palletSize = pending ~= nil and pending.pallet ~= nil and pending.pallet.size or nil
    if palletSize == nil and fillType ~= nil and spawner.fillTypeIdToPallet ~= nil then
        local palletInfo = spawner.fillTypeIdToPallet[fillType]
        palletSize = palletInfo ~= nil and palletInfo.size or nil
    end
    local palletWidth = palletSize ~= nil
        and math.max(tonumber(palletSize.width) or 0, tonumber(palletSize.length) or 0) or 0
    if palletWidth <= 0 then
        if rowResizeDiagnostics[spawner] ~= "missingSize" then
            rowResizeDiagnostics[spawner] = "missingSize"
            print(string.format(
                "[FarmShopPhone][Placement] Cannot extend pallet rows: queue=%d pallet size unavailable",
                #queue))
        end
        return
    end
    rowResizeDiagnostics[spawner] = "active"

    local rowCount = math.max(1, #(spawner.spawnPlaces or {}))
    expandedQueueCounts[spawner] = math.max(expandedQueueCounts[spawner] or 0,
        #queue, spawnRequestCounts[spawner] or 0)
    local slotsPerRow = math.ceil(expandedQueueCounts[spawner] / rowCount)
    local desiredWidth = slotsPerRow * (palletWidth + 0.12)
    local saved = expandedRowWidths[spawner]
    if saved == nil then
        saved = {}
        expandedRowWidths[spawner] = saved
    end

    local function expandList(places)
        for _, place in ipairs(type(places) == "table" and places or {}) do
            if type(place) == "table" and type(place.width) == "number" then
                if saved[place] == nil then
                    saved[place] = {
                        width = place.width,
                        startX = place.startX,
                        startY = place.startY,
                        startZ = place.startZ
                    }
                end
                local original = saved[place]
                place.width = math.max(original.width, desiredWidth)
                local extension = place.width - original.width
                local startX = tonumber(original.startX)
                local startY = tonumber(original.startY)
                local startZ = tonumber(original.startZ)
                if startX ~= nil then
                    place.startX = startX
                end
                place.startY = startY
                if startZ ~= nil then
                    place.startZ = startZ
                end
                if extension > 0 and not original.loggedExpansion then
                    original.loggedExpansion = true
                    print(string.format(
                        "[FarmShopPhone][Placement] Extended pallet row: queued=%d rows=%d width=%.2fm",
                        expandedQueueCounts[spawner], rowCount, place.width))
                end
            end
        end
    end

    expandList(spawner.spawnPlaces)
    for _, places in pairs(spawner.fillTypeToSpawnPlaces or {}) do
        expandList(places)
    end
end

-- Оборачивает update одного перенесённого PalletSpawner и расширяет строки перед
-- штатным поиском очередного объекта. Оригинальный метод сохраняется для restore().
local function installQueueResizeHook(spawner)
    if spawner == nil then
        return
    end
    if spawner.fspQueueResizeOriginal == nil then
        if type(spawner.update) == "function" then
            local originalUpdate = spawner.update
            spawner.fspQueueResizeOriginal = originalUpdate
            spawner.update = function(instance, dt, ...)
                resizeRowsForQueue(instance)
                return originalUpdate(instance, dt, ...)
            end
        else
            print("[FarmShopPhone][Placement] PalletSpawner.update unavailable")
        end
    end
    if spawner.fspSpawnPalletOriginal == nil then
        if type(spawner.spawnPallet) == "function" then
            local originalSpawnPallet = spawner.spawnPallet
            spawner.fspSpawnPalletOriginal = originalSpawnPallet
            spawner.spawnPallet = function(instance, farmId, fillType, ...)
                spawnRequestCounts[instance] = (spawnRequestCounts[instance] or 0) + 1
                local results = { originalSpawnPallet(instance, farmId, fillType, ...) }
                resizeRowsForQueue(instance, fillType)
                return unpack(results)
            end
        else
            print("[FarmShopPhone][Placement] PalletSpawner.spawnPallet unavailable")
        end
    end
    print("[FarmShopPhone][Placement] PalletSpawner queue/request hooks installed")
end

-- Применяет нормы упаковки к спавнеру точки продажи на время доставки:
-- для fillType из PACKAGING_NORMS подменяет запись fillTypeIdToPallet на копию
-- с нужным файлом объекта и размером. Исходные записи сохраняются для restore().
local function applyPackagingNorms(spawner)
    if spawner == nil or type(spawner.fillTypeIdToPallet) ~= "table"
            or g_fillTypeManager == nil or g_fillTypeManager.getFillTypeByName == nil then
        return 0
    end
    local applied = 0
    for fillTypeName, norm in pairs(PACKAGING_NORMS) do
        local fillTypeId = g_fillTypeManager:getFillTypeByName(fillTypeName)
        local original = fillTypeId ~= nil and spawner.fillTypeIdToPallet[fillTypeId] or nil
        local originalFilename = type(original) == "table" and original.filename or nil
        -- Только объекты HofBergmann (папка продукта в исходном пути):
        -- на других картах/станциях чужие объекты не трогаем.
        if type(original) == "table"
                and type(originalFilename) == "string"
                and string.find(originalFilename, norm.folder, 1, true) ~= nil
                and originalFilename ~= norm.filename then
            local entry = {}
            for field, value in pairs(original) do
                entry[field] = value
            end
            entry.filename = norm.filename
            entry.size = { width = norm.size.width, length = norm.size.length, height = norm.size.height }
            savedPackagingNorms[spawner] = savedPackagingNorms[spawner] or {}
            if savedPackagingNorms[spawner][fillTypeId] == nil then
                savedPackagingNorms[spawner][fillTypeId] = original
            end
            spawner.fillTypeIdToPallet[fillTypeId] = entry
            applied = applied + 1
            print(string.format(
                "[FarmShopPhone][Placement] Packaging norm: %s -> %s (was %s)",
                fillTypeName, norm.filename, tostring(original.filename)))
        end
    end
    return applied
end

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
        local widths = expandedRowWidths[spawner]
        if widths ~= nil then
            for place, geometry in pairs(widths) do
                place.width = geometry.width
                place.startX, place.startY, place.startZ =
                    geometry.startX, geometry.startY, geometry.startZ
            end
        end
        if spawner.fspQueueResizeOriginal ~= nil then
            spawner.update = spawner.fspQueueResizeOriginal
            spawner.fspQueueResizeOriginal = nil
        end
        if spawner.fspSpawnPalletOriginal ~= nil then
            spawner.spawnPallet = spawner.fspSpawnPalletOriginal
            spawner.fspSpawnPalletOriginal = nil
        end
        -- Восстанавливаем исходные привязки упаковки точки продажи.
        local savedNorms = savedPackagingNorms[spawner]
        if savedNorms ~= nil and type(spawner.fillTypeIdToPallet) == "table" then
            for fillTypeId, original in pairs(savedNorms) do
                spawner.fillTypeIdToPallet[fillTypeId] = original
            end
        end
        spawner.spawnPlaces = saved.spawnPlaces
        spawner.fillTypeToSpawnPlaces = saved.fillTypeToSpawnPlaces
        count = count + 1
    end
    savedPalletSpawnAreas = {}
    expandedRowWidths = {}
    expandedQueueCounts = {}
    spawnRequestCounts = {}
    savedPackagingNorms = {}
    rowResizeDiagnostics = {}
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
        installQueueResizeHook(spawner)
        local normsApplied = applyPackagingNorms(spawner)
        if normsApplied > 0 then
            print(string.format("[FarmShopPhone][Placement] Packaging norms applied: %d", normsApplied))
        end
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
