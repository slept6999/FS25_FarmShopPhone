import os
import unittest

from lupa import LuaRuntime


ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "src")


def load_lua(*filenames):
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("FarmShopPhone = {}")
    for filename in filenames:
        with open(os.path.join(SRC, filename), encoding="utf-8-sig") as handle:
            lua.execute(handle.read())
    return lua


class TestAutomaticDeliveryPlacement(unittest.TestCase):
    def test_target_uses_current_camera_position_each_time(self):
        lua = load_lua("FarmShopPhoneDelivery.lua")
        lua.execute("""
            cameraX, cameraY, cameraZ = 100, 70, 200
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
            function getWorldTranslation()
                return cameraX, cameraY, cameraZ
            end

            FarmShopPhone:prepareDeliveryTarget(nil)
            firstX, firstZ = FarmShopPhone.deliveryTarget[1], FarmShopPhone.deliveryTarget[3]
            firstSampledY = sampledY
            cameraX, cameraY, cameraZ = 130, 80, 240
            FarmShopPhone:prepareDeliveryTarget(nil)
            secondX, secondZ = FarmShopPhone.deliveryTarget[1], FarmShopPhone.deliveryTarget[3]
            secondSampledY = sampledY
        """)

        self.assertAlmostEqual(lua.eval("firstX"), 97.55)
        self.assertAlmostEqual(lua.eval("firstZ"), 190)
        self.assertEqual(lua.eval("firstSampledY"), 70)
        self.assertAlmostEqual(lua.eval("secondX"), 127.55)
        self.assertAlmostEqual(lua.eval("secondZ"), 230)
        self.assertEqual(lua.eval("secondSampledY"), 80)

    def test_each_shop_open_applies_the_players_latest_position(self):
        lua = load_lua(
            "FarmShopPhoneDelivery.lua",
            "FarmShopPhonePlacement.lua",
            "FarmShopPhoneShop.lua",
        )
        lua.execute("""
            cameraX, cameraY, cameraZ = 100, 70, 200
            g_currentMission = {
                terrainRootNode = "terrain",
                storeSpawnPlaces = {{startX = 0, startY = 0, startZ = 0}}
            }
            g_gui = {}
            function getCamera() return "camera" end
            function localToWorld(_, x, y, z)
                return cameraX + x, cameraY + y, cameraZ + z
            end
            function getTerrainHeightAtWorldPos() return 4 end
            function localDirectionToWorld() return 0.6, 0, 0.8 end
            function getWorldRotation() return 0.1, 0.2, 0.3 end
            function getWorldTranslation()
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
            FarmShopPhone.isSpawnOverrideActive = function()
                return FarmShopPhonePlacement.isActive()
            end
            FarmShopPhone.restoreSpawnPlaces = function()
                FarmShopPhonePlacement.restore()
            end
            FarmShopPhone.closePhone = function() end
            FarmShopPhone.openStoreInterface = function() return true end
            FarmShopPhone.chargeCallFee = function() return true, "ok", 10 end
            FarmShopPhone.getCurrentFarmBalance = function() return 1000 end

            firstOpened = FarmShopPhone:openShop()
            firstX = g_currentMission.storeSpawnPlaces[1].startX
            cameraX, cameraY, cameraZ = 130, 80, 240
            secondOpened = FarmShopPhone:openShop()
            secondX = g_currentMission.storeSpawnPlaces[1].startX
        """)

        self.assertTrue(lua.eval("firstOpened"))
        self.assertTrue(lua.eval("secondOpened"))
        self.assertAlmostEqual(lua.eval("firstX"), 97.55)
        self.assertAlmostEqual(lua.eval("secondX"), 127.55)

    def test_restore_recovers_pallet_spawn_coordinates_including_nil(self):
        lua = load_lua("FarmShopPhonePlacement.lua")
        lua.execute("""
            FarmShopPhone = {}
            g_currentMission = {storeSpawnPlaces = {}}
            placeWithCoordinates = {x = 10, y = 20, z = 30}
            placeWithoutCoordinates = {}
            spawner = {spawnPlaces = {placeWithCoordinates, placeWithoutCoordinates}}
            store = {
                kind = "palletBuying",
                placeable = {
                    spec_palletBuyingStation = {palletSpawner = spawner}
                }
            }
            target = {1, 2, 3, 0, 0, 0, 0, 0, 1, 1, 0, 0, 4, 5, 6}
            applied = FarmShopPhonePlacement.apply(store, target)
            movedX = placeWithCoordinates.x
            newX = placeWithoutCoordinates.x
            FarmShopPhonePlacement.restore()
            restoredX, restoredY, restoredZ =
                placeWithCoordinates.x, placeWithCoordinates.y, placeWithCoordinates.z
            clearedMissingX = placeWithoutCoordinates.x == nil
            clearedMissingY = placeWithoutCoordinates.y == nil
            clearedMissingZ = placeWithoutCoordinates.z == nil
        """)

        self.assertTrue(lua.eval("applied"))
        self.assertEqual(lua.eval("movedX"), 1)
        self.assertEqual(lua.eval("newX"), 1)
        self.assertEqual(
            (lua.eval("restoredX"), lua.eval("restoredY"), lua.eval("restoredZ")),
            (10, 20, 30),
        )
        self.assertTrue(lua.eval("clearedMissingX"))
        self.assertTrue(lua.eval("clearedMissingY"))
        self.assertTrue(lua.eval("clearedMissingZ"))

    def test_missing_pallet_spawn_places_rolls_back_shared_places(self):
        lua = load_lua("FarmShopPhonePlacement.lua")
        lua.execute("""
            FarmShopPhone = {}
            sharedPlace = {startX = 10, startY = 20, startZ = 30}
            g_currentMission = {storeSpawnPlaces = {sharedPlace}}
            store = {
                kind = "palletBuying",
                placeable = {
                    spec_palletBuyingStation = {
                        palletSpawner = {spawnPlaces = {}}
                    }
                }
            }
            applied, reason = FarmShopPhonePlacement.apply(
                store, {1, 2, 3, 0, 0, 0, 0, 0, 1, 1, 0, 0})
            restoredX, restoredY, restoredZ =
                sharedPlace.startX, sharedPlace.startY, sharedPlace.startZ
        """)

        self.assertFalse(lua.eval("applied"))
        self.assertEqual(
            (lua.eval("restoredX"), lua.eval("restoredY"), lua.eval("restoredZ")),
            (10, 20, 30),
        )

    def test_failed_placement_falls_back_to_pickup(self):
        lua = load_lua("FarmShopPhoneShop.lua")
        lua.execute("""
            FarmShopPhone.fulfillment = "delivery"
            FarmShopPhone.deliveryTarget = {1, 2, 3}
            FarmShopPhone.DELIVERY_SAFETY = {defaultSize = {}}
            FarmShopPhone.prepareDeliveryTarget = function() return true end
            restored = false
            FarmShopPhonePlacement = {
                apply = function() return false, "missing spawn places" end,
                restore = function() restored = true end
            }
            result = FarmShopPhone:prepareDelivery({})
        """)

        self.assertFalse(lua.eval("result"))
        self.assertEqual(lua.eval("FarmShopPhone.fulfillment"), "pickup")
        self.assertIsNone(lua.eval("FarmShopPhone.deliveryTarget"))
        self.assertTrue(lua.eval("restored"))


if __name__ == "__main__":
    unittest.main()
