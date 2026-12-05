import os
import unittest

from lupa import LuaRuntime


ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "src")


def load_lua(*filenames):
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("FarmShopPhone = {}; addModEventListener = function() end")
    for filename in filenames:
        with open(os.path.join(SRC, filename), encoding="utf-8-sig") as handle:
            lua.execute(handle.read())
    return lua


class TestAutomaticDeliveryPlacement(unittest.TestCase):
    def test_pallet_spawner_count_scales_with_any_batch_size(self):
        lua = load_lua("FarmShopPhone.lua", "FarmShopPhoneOrders.lua")
        lua.execute("""
            print = function() end
            FarmShopPhone.fulfillment = "delivery"
            FarmShopPhone.setOrderState = function() end
            FarmShopPhone.getCurrentGameTime = function() return 2026, 12, 2, 15, 0 end
            local failures = {}
            for expected = 1, 100 do
                FarmShopPhone.orderActive = true
                FarmShopPhone.orderSettled = false
                FarmShopPhone.orderToken = 7
                FarmShopPhone.orderState = FarmShopPhone.ORDER_STATE.PURCHASE_PENDING
                FarmShopPhone.purchaseSnapshots = {
                    {items = {}, objectsCount = 0, hasObjects = false, closed = false}
                }
                FarmShopPhone.evidenceItems = {}
                FarmShopPhone.evidenceObjects = 0
                FarmShopPhone.deliveredLoads = {}
                for _ = 1, expected do
                    local object = {getName = function() return "Dry milk" end}
                    FarmShopPhone:onOrderObjectsCreated({object}, {
                        storeItem = {
                            xmlFilename = "ceramicTiles.xml",
                            name = "Dry milk"
                        },
                        customParameters = {spawnEmpty = true}
                    })
                end
                local snapshot = FarmShopPhone.purchaseSnapshots[1]
                local entries = FarmShopPhone:normalizePurchase({snapshot}, {delivery=0, call=0})
                FarmShopPhone.orderSettled = true
                FarmShopPhone.purchaseHistory = {}
                FarmShopPhone:addPurchaseHistoryEntry(entries[1])
                local history = FarmShopPhone.purchaseHistory[1]
                if entries[1].quantity ~= expected
                        or history.itemCount ~= tostring(expected)
                        or history.packageType ~= "pallet" then
                    table.insert(failures, expected)
                end
            end
            failureCount = #failures
        """)

        self.assertEqual(lua.eval("failureCount"), 0)

    def test_standard_store_count_and_history_display_scale_with_any_batch_size(self):
        lua = load_lua("FarmShopPhone.lua", "FarmShopPhoneOrders.lua")
        lua.execute("""
            print = function() end
            FarmShopPhone.fulfillment = "pickup"
            FarmShopPhone.orderStoreName = "Test shop"
            FarmShopPhone.orderToken = 7
            FarmShopPhone.setOrderState = function() end
            FarmShopPhone.getCurrentGameTime = function() return 2026, 12, 2, 15, 0 end
            local failures = {}
            for expected = 1, 100 do
                FarmShopPhone.orderActive = true
                FarmShopPhone.orderSettled = false
                FarmShopPhone.orderState = FarmShopPhone.ORDER_STATE.PURCHASE_PENDING
                FarmShopPhone.purchaseSnapshots = {
                    {items = {}, objectsCount = 0, hasObjects = false, closed = false}
                }
                FarmShopPhone.evidenceItems = {}
                FarmShopPhone.evidenceObjects = 0
                FarmShopPhone.deliveredLoads = {}
                for _ = 1, expected * 2 do
                    local object = {getName = function() return "Dry milk" end}
                    FarmShopPhone:onOrderObjectsCreated({object}, {
                        storeItem = {
                            xmlFilename = "milkPowderSackPallet.xml",
                            name = "Dry milk"
                        }
                    })
                end
                local snapshot = FarmShopPhone.purchaseSnapshots[1]
                local entries = FarmShopPhone:normalizePurchase({snapshot}, {delivery=0, call=0})
                FarmShopPhone.orderSettled = true
                FarmShopPhone.purchaseHistory = {}
                FarmShopPhone:addPurchaseHistoryEntry(entries[1])
                local historyCount = FarmShopPhone.purchaseHistory[1].itemCount
                if entries[1].quantity ~= expected or historyCount ~= tostring(expected) then
                    table.insert(failures, expected)
                end
            end
            failureCount = #failures
        """)

        self.assertEqual(lua.eval("failureCount"), 0)

    def test_history_keeps_bag_and_pallet_counts_separate(self):
        lua = load_lua("FarmShopPhone.lua")
        lua.execute("""
            FarmShopPhone.fulfillment = "pickup"
            FarmShopPhone.orderSettled = true
            FarmShopPhone.orderStoreName = "Test shop"
            FarmShopPhone.orderToken = 8
            FarmShopPhone.getCurrentGameTime = function() return 2026, 12, 2, 15, 0 end
            local raw = {{
                items = {
                    {name = "Feed", package = "pallet", count = 1},
                    {name = "Feed", package = "bag", count = 10}
                },
                purchaseAmount = 250
            }}
            local entries = FarmShopPhone:normalizePurchase(raw, {delivery=0, call=0})
            FarmShopPhone:addPurchaseHistoryEntry(entries[1])
            local entry = FarmShopPhone.purchaseHistory[1]
            historyCount = entry.itemCount
            historyPackages = entry.packageType
            historyNames = entry.itemNames
            historyQuantity = entries[1].quantity
        """)

        self.assertEqual(lua.eval("historyCount"), "1, 10")
        self.assertEqual(lua.eval("historyPackages"), "pallet, bag")
        self.assertEqual(lua.eval("historyNames"), "Feed, Feed")
        self.assertEqual(lua.eval("historyQuantity"), 11)

    def test_history_keeps_each_purchase_in_one_delivery_session(self):
        lua = load_lua("FarmShopPhone.lua")
        lua.execute("""
            FarmShopPhone.fulfillment = "delivery"
            FarmShopPhone.orderSettled = true
            FarmShopPhone.orderStoreName = "Test shop"
            FarmShopPhone.orderToken = 9
            FarmShopPhone.deliveryRate = 0.025
            FarmShopPhone.deliveryMinCharge = 100
            FarmShopPhone.deliveryMaxCharge = 5000
            FarmShopPhone.getCurrentGameTime = function() return 2026, 12, 2, 15, 0 end
            local raw = {
                {items={{name="Feed", package="bag", count=10}}, purchaseAmount=250},
                {items={{name="Feed", package="pallet", count=1}}, purchaseAmount=560},
                {items={{name="Feed", package="bag", count=10}}, purchaseAmount=500}
            }
            local entries = FarmShopPhone:normalizePurchase(raw, {delivery=100, call=10})
            entryCount = #entries
            FarmShopPhone.purchaseHistory = {}
            for _, entry in ipairs(entries) do
                FarmShopPhone:addPurchaseHistoryEntry(entry)
            end
            first = FarmShopPhone.purchaseHistory[1]
            second = FarmShopPhone.purchaseHistory[2]
            third = FarmShopPhone.purchaseHistory[3]
        """)

        self.assertEqual(lua.eval("entryCount"), 3)
        self.assertEqual(lua.eval("first.itemCount"), "10")
        self.assertEqual(lua.eval("first.packageType"), "bag")
        self.assertEqual(lua.eval("second.itemCount"), "1")
        self.assertEqual(lua.eval("second.packageType"), "pallet")
        self.assertEqual(lua.eval("third.itemCount"), "10")
        self.assertEqual(lua.eval("third.packageType"), "bag")
        self.assertEqual(lua.eval("first.purchaseAmount + second.purchaseAmount + third.purchaseAmount"), 1310)
        self.assertEqual(lua.eval("first.deliveryFee + second.deliveryFee + third.deliveryFee"), 100)
        self.assertEqual(lua.eval("first.callFee + second.callFee + third.callFee"), 10)
        self.assertEqual(lua.eval("first.sessionOrderId"), 9)
        self.assertEqual(lua.eval("second.sessionOrderId"), 9)
        self.assertEqual(lua.eval("third.sessionOrderId"), 9)
        self.assertFalse(lua.eval("first.deliveryContinuation"))
        self.assertTrue(lua.eval("second.deliveryContinuation"))
        self.assertTrue(lua.eval("third.deliveryContinuation"))
        self.assertFalse(lua.eval("first.callContinuation"))
        self.assertTrue(lua.eval("second.callContinuation"))
        self.assertTrue(lua.eval("third.callContinuation"))

    def test_target_keeps_player_outside_area_near_middle_of_long_edge(self):
        lua = load_lua("FarmShopPhoneDelivery.lua")
        lua.execute("""
            cameraX, cameraY, cameraZ = 100, 70, 200
            playerX, playerY, playerZ = 100, 70, 200
            g_localPlayer = {rootNode = "playerRoot"}
            g_currentMission = {terrainRootNode = "terrain"}
            function getCamera() return "camera" end
            function localToWorld(_, x, y, z)
                return cameraX + x, cameraY + y, cameraZ + z
            end
            function getTerrainHeightAtWorldPos(_, x, y, z)
                sampledY = y
                return 4
            end
            function localDirectionToWorld() return 0.6, 0, 0.8 end
            function getWorldRotation() return 0.1, 0.2, 0.3 end
            function getWorldTranslation(node)
                if node == "playerRoot" then
                    return playerX, playerY, playerZ
                end
                return cameraX, cameraY, cameraZ
            end

            FarmShopPhone:prepareDeliveryTarget(nil)
            firstX, firstZ = FarmShopPhone.deliveryTarget[1], FarmShopPhone.deliveryTarget[3]
            firstWidth, firstLength = FarmShopPhone.deliveryTarget[16], FarmShopPhone.deliveryTarget[17]
            local dx, dz = 0.6, 0.8
            local dirX, dirZ, perpX, perpZ = dz, -dx, dx, dz
            local edgeCenterX = firstX + dirX * firstWidth/2 + perpX * firstLength
            local edgeCenterZ = firstZ + dirZ * firstWidth/2 + perpZ * firstLength
            firstEdgeGap = math.sqrt((playerX-edgeCenterX)^2 + (playerZ-edgeCenterZ)^2)
            firstCenteredAcrossLongEdge = math.abs(
                (playerX-firstX)*dirX + (playerZ-firstZ)*dirZ - firstWidth/2) < 0.001
            firstSampledY = sampledY
            cameraX, cameraY, cameraZ = 130, 80, 240
            playerX, playerY, playerZ = 130, 80, 240
            FarmShopPhone:prepareDeliveryTarget(nil)
            secondX, secondZ = FarmShopPhone.deliveryTarget[1], FarmShopPhone.deliveryTarget[3]
            secondSampledY = sampledY
        """)

        self.assertAlmostEqual(lua.eval("firstX"), 93.6)
        self.assertAlmostEqual(lua.eval("firstZ"), 195.55)
        self.assertAlmostEqual(lua.eval("firstEdgeGap"), 2.5)
        self.assertTrue(lua.eval("firstCenteredAcrossLongEdge"))
        self.assertEqual(lua.eval("firstSampledY"), 70)
        self.assertAlmostEqual(lua.eval("secondX"), 123.6)
        self.assertAlmostEqual(lua.eval("secondZ"), 235.55)
        self.assertEqual(lua.eval("secondSampledY"), 80)

    def test_selecting_delivery_and_opening_shop_apply_latest_player_position(self):
        lua = load_lua(
            "FarmShopPhoneDelivery.lua",
            "FarmShopPhonePlacement.lua",
            "FarmShopPhoneShop.lua",
        )
        lua.execute("""
            cameraX, cameraY, cameraZ = 100, 70, 200
            playerX, playerY, playerZ = 100, 70, 200
            g_localPlayer = {rootNode = "playerRoot"}
            g_currentMission = {
                terrainRootNode = "terrain",
                storeSpawnPlaces = {
                    {startX = 0, startY = 0, startZ = 0},
                    {startX = 50, startY = 0, startZ = 60}
                }
            }
            g_gui = {}
            function getCamera() return "camera" end
            function localToWorld(_, x, y, z)
                return cameraX + x, cameraY + y, cameraZ + z
            end
            function getTerrainHeightAtWorldPos() return 4 end
            function localDirectionToWorld() return 0.6, 0, 0.8 end
            function getWorldRotation() return 0.1, 0.2, 0.3 end
            function getWorldTranslation(node)
                if node == "playerRoot" then
                    return playerX, playerY, playerZ
                end
                return cameraX, cameraY, cameraZ
            end

            FarmShopPhone.ORDER_STATE = {CANCELLED = "CANCELLED", SHOP_OPENING = "SHOP_OPENING",
                DELIVERY_PENDING = "DELIVERY_PENDING", SHOP_OPEN = "SHOP_OPEN"}
            FarmShopPhone.DELIVERY_SAFETY = {defaultSize = {}}
            FarmShopPhone.CALL_FEE = 10
            FarmShopPhone.stores = {{
                name = "Test shop", kind = "vehicleBuying",
                openMode = "vehicle", canOpenInterface = true
            }}
            FarmShopPhone.selectedStore = 1
            FarmShopPhone.fulfillment = "delivery"
            FarmShopPhone.orderToken = 0
            FarmShopPhone.setOrderState = function() end
            FarmShopPhone.canAffordCallFee = function() return true, "ok" end
            FarmShopPhone.closePhone = function() end
            FarmShopPhone.openStoreInterface = function() return true end
            FarmShopPhone.chargeCallFee = function() return true, "ok", 10 end
            FarmShopPhone.getCurrentFarmBalance = function() return 1000 end

            selectedDelivery = FarmShopPhone:selectDelivery()
            selectedX = g_currentMission.storeSpawnPlaces[1].startX
            firstOpened = FarmShopPhone:openShop()
            firstX = g_currentMission.storeSpawnPlaces[1].startX
            secondStoreX = g_currentMission.storeSpawnPlaces[2].startX
            cameraX, cameraY, cameraZ = 130, 80, 240
            playerX, playerY, playerZ = 130, 80, 240
            secondOpened = FarmShopPhone:openShop()
            secondX = g_currentMission.storeSpawnPlaces[1].startX
        """)

        self.assertTrue(lua.eval("selectedDelivery"))
        self.assertTrue(lua.eval("firstOpened"))
        self.assertTrue(lua.eval("secondOpened"))
        self.assertAlmostEqual(lua.eval("selectedX"), 93.6)
        self.assertAlmostEqual(lua.eval("firstX"), 93.6)
        self.assertAlmostEqual(lua.eval("secondX"), 123.6)
        self.assertEqual(lua.eval("secondStoreX"), 50)

    def test_pallet_shop_uses_the_native_store_delivery_area(self):
        lua = load_lua(
            "FarmShopPhoneDelivery.lua",
            "FarmShopPhonePlacement.lua",
            "FarmShopPhoneShop.lua",
        )
        lua.execute("""
            cameraX, cameraY, cameraZ = 100, 70, 200
            playerX, playerY, playerZ = 100, 70, 200
            g_localPlayer = {rootNode = "playerRoot"}
            sharedStorePlace = {
                startX = -1, startY = 2, startZ = -3,
                rotX = 0, rotY = 0, rotZ = 0,
                dirX = 1, dirY = 0, dirZ = 0,
                dirPerpX = 0, dirPerpY = 0, dirPerpZ = 1,
                width = 8, length = 6
            }
            first = {startX = -130, startY = 48, startZ = 11,
                dirX = 1, dirY = 0, dirZ = 0, dirPerpX = 0, dirPerpY = 0, dirPerpZ = 1,
                width = 10, length = 7}
            second = {startX = -133, startY = 48, startZ = 11,
                dirX = 1, dirY = 0, dirZ = 0, dirPerpX = 0, dirPerpY = 0, dirPerpZ = 1,
                width = 10, length = 7}
            third = {startX = -130, startY = 48, startZ = 15,
                dirX = 1, dirY = 0, dirZ = 0, dirPerpX = 0, dirPerpY = 0, dirPerpZ = 1,
                width = 10, length = 7}
            originalSpawnPlaces = {first, second}
            milkSecond = {startX = -133, startY = 48, startZ = 11,
                dirX = 1, dirY = 0, dirZ = 0, dirPerpX = 0, dirPerpY = 0, dirPerpZ = 1,
                width = 10, length = 7}
            originalMilkPlaces = {first, milkSecond}
            originalFeedPlaces = {third}
            spawner = {
                spawnPlaces = originalSpawnPlaces,
                fillTypeToSpawnPlaces = {
                    MILKPOWDER = originalMilkPlaces,
                    FEED = originalFeedPlaces
                },
                spawnQueue = {}
            }
            g_currentMission = {
                terrainRootNode = "terrain",
                storeSpawnPlaces = {sharedStorePlace}
            }
            g_gui = {}
            function getCamera() return "camera" end
            function getTerrainHeightAtWorldPos() return 4 end
            function localDirectionToWorld() return 0.6, 0, 0.8 end
            function getWorldRotation() return 0.1, 0.2, 0.3 end
            function getWorldTranslation(node)
                if node == "playerRoot" then
                    return playerX, playerY, playerZ
                end
                return cameraX, cameraY, cameraZ
            end

            FarmShopPhone.ORDER_STATE = {CANCELLED = "CANCELLED", SHOP_OPENING = "SHOP_OPENING",
                DELIVERY_PENDING = "DELIVERY_PENDING", SHOP_OPEN = "SHOP_OPEN"}
            FarmShopPhone.DELIVERY_SAFETY = {defaultSize = {}}
            FarmShopPhone.CALL_FEE = 10
            FarmShopPhone.stores = {{
                name = "Pallet shop", kind = "palletBuying", openMode = "pallet",
                canOpenInterface = true,
                placeable = {
                    spec_palletBuyingStation = {palletSpawner = spawner}
                }
            }}
            FarmShopPhone.selectedStore = 1
            FarmShopPhone.fulfillment = "delivery"
            FarmShopPhone.orderToken = 0
            FarmShopPhone.setOrderState = function() end
            FarmShopPhone.canAffordCallFee = function() return true, "ok" end
            FarmShopPhone.closePhone = function() end
            FarmShopPhone.openStoreInterface = function() return true end
            FarmShopPhone.chargeCallFee = function() return true, "ok", 10 end
            FarmShopPhone.getCurrentFarmBalance = function() return 1000 end

            opened = FarmShopPhone:openShop()
            deliveryPlaces = spawner.spawnPlaces
            gridCount = #deliveryPlaces
            milkPlaces = spawner.fillTypeToSpawnPlaces.MILKPOWDER
            feedPlaces = spawner.fillTypeToSpawnPlaces.FEED
            baseArea, milkArea, feedArea = deliveryPlaces[1], milkPlaces[1], feedPlaces[1]
            baseAreaWidth, baseAreaLength = baseArea.width, baseArea.length
            milkAreaWidth, milkAreaLength = milkArea.width, milkArea.length
            feedAreaWidth, feedAreaLength = feedArea.width, feedArea.length
            areaDirX, areaDirZ = baseArea.dirX, baseArea.dirZ
            areaPerpX, areaPerpZ = baseArea.dirPerpX, baseArea.dirPerpZ
            separateFillTypeLists = milkPlaces ~= feedPlaces and milkPlaces ~= deliveryPlaces
                and feedPlaces ~= deliveryPlaces
            sourceAreasUnchanged = first.startX == -130 and second.startX == -133
                and third.startX == -130 and milkSecond.startX == -133
                and originalMilkPlaces[1] == first and originalFeedPlaces[1] == third
            sharedDeliveryGeometry = #deliveryPlaces == 1
                and milkPlaces[1].startX == deliveryPlaces[1].startX
                and feedPlaces[1].startX == deliveryPlaces[1].startX
                and deliveryPlaces[1].startX == 91.7
            originalAreasUnchanged = first.startX == -130 and second.startX == -133
                and third.startX == -130 and milkSecond.startX == -133
            sharedStoreX = sharedStorePlace.startX
            sharedStoreZ = sharedStorePlace.startZ
        """)

        self.assertTrue(lua.eval("opened"))
        self.assertEqual((lua.eval("sharedStoreX"), lua.eval("sharedStoreZ")), (-1, -3))
        self.assertEqual(lua.eval("gridCount"), 1)
        self.assertEqual((lua.eval("baseAreaWidth"), lua.eval("baseAreaLength")), (8, 6))
        self.assertEqual((lua.eval("milkAreaWidth"), lua.eval("milkAreaLength")), (8, 6))
        self.assertEqual((lua.eval("feedAreaWidth"), lua.eval("feedAreaLength")), (8, 6))
        self.assertAlmostEqual(lua.eval("areaDirX"), 0.8)
        self.assertAlmostEqual(lua.eval("areaDirZ"), -0.6)
        self.assertAlmostEqual(lua.eval("areaPerpX"), 0.6)
        self.assertAlmostEqual(lua.eval("areaPerpZ"), 0.8)
        self.assertTrue(lua.eval("separateFillTypeLists"))
        self.assertTrue(lua.eval("sharedDeliveryGeometry"))
        self.assertTrue(lua.eval("sourceAreasUnchanged"))

    def test_vehicle_store_uses_global_spawn_place_without_touching_pallet_spawner(self):
        lua = load_lua("FarmShopPhonePlacement.lua")
        lua.execute("""
            FarmShopPhone = {}
            storePlace = {
                startX = -1, startY = 2, startZ = -3,
                width = 28, length = 24
            }
            g_currentMission = {storeSpawnPlaces = {storePlace}}
            first = {x = -130, y = 48, z = 11}
            spawner = {spawnPlaces = {first}}
            store = {
                kind = "vehicleBuying",
                placeable = {
                    spec_palletBuyingStation = {palletSpawner = spawner}
                }
            }
            target = {100, 5, 200, 0, 0, 0, 0, 0, 1, 1, 0, 0}
            applied = FarmShopPhonePlacement.apply(store, target)
            targetX, targetY, targetZ =
                storePlace.startX, storePlace.startY, storePlace.startZ
            dimensionsPreserved = storePlace.width == 28 and storePlace.length == 24
            palletX, palletZ = first.x, first.z
        """)

        self.assertTrue(lua.eval("applied"))
        self.assertEqual(
            (lua.eval("targetX"), lua.eval("targetY"), lua.eval("targetZ")),
            (100, 5, 200),
        )
        self.assertTrue(lua.eval("dimensionsPreserved"))
        self.assertEqual((lua.eval("palletX"), lua.eval("palletZ")), (-130, 11))

    def test_pallet_store_uses_store_delivery_geometry_without_mutating_sources(self):
        lua = load_lua("FarmShopPhonePlacement.lua")
        lua.execute("""
            FarmShopPhone = {}
            spawnerPlace = {startX = 10, startY = 20, startZ = 30}
            spawner = {spawnPlaces = {spawnerPlace}}
            storePlace = {startX = -1, startY = -2, startZ = -3}
            g_currentMission = {storeSpawnPlaces = {storePlace}}
            store = {
                kind = "palletBuying",
                placeable = {
                    spec_palletBuyingStation = {palletSpawner = spawner}
                }
            }
            applied, reason = FarmShopPhonePlacement.apply(
                store, {1, 2, 3, 0, 0, 0, 0, 0, 1, 1, 0, 0})
            movedX, movedY, movedZ = spawner.spawnPlaces[1].startX,
                spawner.spawnPlaces[1].startY, spawner.spawnPlaces[1].startZ
            sharedStoreUntouched = storePlace.startX == -1 and storePlace.startY == -2
                and storePlace.startZ == -3
            sourcePlaceUntouched = spawnerPlace.startX == 10
        """)

        self.assertTrue(lua.eval("applied"))
        self.assertEqual(
            (lua.eval("movedX"), lua.eval("movedY"), lua.eval("movedZ")),
            (1, 2, 3),
        )
        self.assertTrue(lua.eval("sharedStoreUntouched"))
        self.assertTrue(lua.eval("sourcePlaceUntouched"))

    def test_pallet_delivery_restores_native_lists_after_area_redirect(self):
        lua = load_lua("FarmShopPhonePlacement.lua")
        lua.execute("""
            FarmShopPhone = {}
            g_currentMission = {storeSpawnPlaces = {{
                startX = -1, startY = 2, startZ = -3,
                width = 6, length = 6
            }}}
            first = {startX = 10, startY = 20, startZ = 30}
            first.dirX, first.dirY, first.dirZ = 1, 0, 0
            first.dirPerpX, first.dirPerpY, first.dirPerpZ = 0, 0, 1
            first.width, first.length = 6, 5
            second = {startX = 13, startY = 20, startZ = 30,
                dirX = 1, dirY = 0, dirZ = 0, dirPerpX = 0, dirPerpY = 0, dirPerpZ = 1,
                width = 6, length = 5}
            originalSpawnPlaces = {first, second}
            originalMilkPlaces = {first, second}
            spawner = {
                spawnPlaces = originalSpawnPlaces,
                fillTypeToSpawnPlaces = {MILK = originalMilkPlaces},
                spawnQueue = {}
            }
            store = {
                kind = "palletBuying",
                placeable = {spec_palletBuyingStation = {palletSpawner = spawner}}
            }
            applied = FarmShopPhonePlacement.apply(
                store, {100, 5, 200, 0, 0, 0, 1, 0, 0, 0, 0, 1})
            redirected = spawner.spawnPlaces ~= originalSpawnPlaces
                and spawner.fillTypeToSpawnPlaces.MILK ~= originalMilkPlaces
            spawner.spawnQueue[1] = {}
            pending = FarmShopPhonePlacement.hasPendingPalletSpawns()
            FarmShopPhonePlacement.restore()
            restoredLists = spawner.spawnPlaces == originalSpawnPlaces
                and spawner.fillTypeToSpawnPlaces.MILK == originalMilkPlaces
            restoredFirstX, restoredSecondX = first.startX, second.startX
        """)

        self.assertTrue(lua.eval("applied"))
        self.assertTrue(lua.eval("redirected"))
        self.assertTrue(lua.eval("pending"))
        self.assertTrue(lua.eval("restoredLists"))
        self.assertEqual((lua.eval("restoredFirstX"), lua.eval("restoredSecondX")), (10, 13))

    def test_restore_timer_waits_for_native_spawner_queue_and_loads(self):
        lua = load_lua("FarmShopPhonePlacement.lua", "FarmShopPhoneOrders.lua")
        lua.execute("""
            FarmShopPhone.orderActive = false
            FarmShopPhone.pendingLoadCount = 0
            FarmShopPhone.PALLET_SPAWN_RESTORE_DELAY_MS = 1500
            g_currentMission = {storeSpawnPlaces = {{startX = -1, startY = 2, startZ = -3}}}
            first = {startX = 10, startY = 20, startZ = 30,
                dirX = 1, dirY = 0, dirZ = 0, dirPerpX = 0, dirPerpY = 0, dirPerpZ = 1,
                width = 6, length = 5}
            originalSpawnPlaces = {first}
            spawner = {spawnPlaces = originalSpawnPlaces, spawnQueue = {{}}}
            store = {kind = "palletBuying", placeable = {
                spec_palletBuyingStation = {palletSpawner = spawner}}}
            FarmShopPhonePlacement.apply(
                store, {100, 5, 200, 0, 0, 0, 1, 0, 0, 0, 0, 1})
            FarmShopPhone.restoreTimer = FarmShopPhone.PALLET_SPAWN_RESTORE_DELAY_MS
            FarmShopPhone:processPalletSpawnRestore(2000)
            heldForQueue = FarmShopPhone.restoreTimer
            spawner.spawnQueue = {}
            FarmShopPhone.pendingLoadCount = 1
            FarmShopPhone:processPalletSpawnRestore(2000)
            heldForLoad = FarmShopPhone.restoreTimer
            FarmShopPhone.pendingLoadCount = 0
            FarmShopPhone:processPalletSpawnRestore(1000)
            beforeRestore = spawner.spawnPlaces ~= originalSpawnPlaces
            FarmShopPhone:processPalletSpawnRestore(600)
            restored = spawner.spawnPlaces == originalSpawnPlaces
        """)

        self.assertEqual(lua.eval("heldForQueue"), 1500)
        self.assertEqual(lua.eval("heldForLoad"), 1500)
        self.assertTrue(lua.eval("beforeRestore"))
        self.assertTrue(lua.eval("restored"))

    def test_failed_placement_falls_back_to_pickup(self):
        lua = load_lua("FarmShopPhoneShop.lua")
        lua.execute("""
            FarmShopPhone.fulfillment = "delivery"
            FarmShopPhone.deliveryTarget = {1, 2, 3}
            FarmShopPhone.DELIVERY_SAFETY = {defaultSize = {}}
            FarmShopPhone.prepareDeliveryTarget = function() return true end
            restored = false
            FarmShopPhonePlacement = {
                apply = function() return false, "missing spawn places" end
            }
            result = FarmShopPhone:prepareDelivery({})
        """)

        self.assertFalse(lua.eval("result"))
        self.assertEqual(lua.eval("FarmShopPhone.fulfillment"), "pickup")
        self.assertIsNone(lua.eval("FarmShopPhone.deliveryTarget"))


if __name__ == "__main__":
    unittest.main()
