"""Тесты сервисного слоя FS25_FarmShopPhone (TDD, RED→GREEN)."""
import os
import unittest

from lupa import LuaRuntime

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SERVICE = os.path.join(ROOT, "src", "FarmShopPhoneServices.lua")


def load_service():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        g_currentMission = nil
        function getTerrainHeightAtWorldPos(node, x, y, z) return 0 end
        function createTransformGroup(name) return {name=name} end
        function getRootNode() return 0 end
        function link(a, b) end
        function setTranslation(a, x, y, z) a.x = x end
        function setRotation(a, x, y, z) a.rx = x end
        function isAlive(a) return a ~= nil end
        function entityExists(a) return true end
        g_i18n = {getText=function(_, key) return key end}
        function addModEventListener() end
    """)
    for name in ("FarmShopPhone.lua", "FarmShopPhoneServices.lua"):
        with open(os.path.join(ROOT, "src", name), encoding="utf-8-sig") as handle:
            lua.execute(handle.read())
    return lua


class TestDeliveryFeeStrategy(unittest.TestCase):
    def setUp(self):
        self.lua = load_service()

    def test_pickup_never_charges_delivery(self):
        self.lua.execute("""
            ctx = {fulfillment="pickup", goodsTotal=300000, fees={rate=0.025,min=100,max=5000}}
            fee = FarmShopPhoneServices.deliveryFee(ctx)
        """)
        self.assertEqual(self.lua.eval("fee"), 0)

    def test_delivery_applies_session_minimum(self):
        self.lua.execute("""
            ctx = {fulfillment="delivery", goodsTotal=2000, fees={rate=0.025,min=100,max=5000}}
            fee = FarmShopPhoneServices.deliveryFee(ctx)
        """)
        self.assertEqual(self.lua.eval("fee"), 100)

    def test_delivery_applies_cap(self):
        self.lua.execute("""
            ctx = {fulfillment="delivery", goodsTotal=300000, fees={rate=0.025,min=100,max=5000}}
            fee = FarmShopPhoneServices.deliveryFee(ctx)
        """)
        self.assertEqual(self.lua.eval("fee"), 5000)


class TestFeeStrategyWiring(unittest.TestCase):
    def setUp(self):
        self.lua = load_service()

    def test_normalize_purchase_uses_fee_strategy(self):
        self.lua.execute("""
            FarmShopPhoneServices.deliveryFee = function(ctx)
                strategyCalled = true
                return 777
            end
            FarmShopPhone.fulfillment = "delivery"
            FarmShopPhone.orderToken = 9
            local raw = {{items={{name="test", count=1}}, purchaseAmount=2000}}
            entries = FarmShopPhone:normalizePurchase(raw, {delivery=0, call=10})
        """)
        self.assertTrue(self.lua.eval("strategyCalled"))
        self.assertEqual(self.lua.eval("entries[1].deliveryFee"), 777)


class TestPlacementPlan(unittest.TestCase):
    def setUp(self):
        self.lua = load_service()

    def test_pickup_plan_is_empty_and_never_touches_spawn_lists(self):
        self.lua.execute("""
            ctx = {fulfillment="pickup", player={x=10,y=0,z=20}, items={}}
            plan = FarmShopPhoneServices.plan(ctx)
        """)
        self.assertEqual(self.lua.eval("plan.mode"), "pickup")
        self.assertEqual(self.lua.eval("#plan.points"), 0)

    def test_delivery_plan_returns_ring_points_without_game_state(self):
        self.lua.execute("""
            ctx = {
                fulfillment="delivery",
                player={x=10,y=0,z=20,dirX=1,dirZ=0,dirPerpX=0,dirPerpZ=1},
                items={{size={w=2,h=1,l=2},count=4}},
                layout={radii={4,7}, slots={4,6}, maxLayers=1}
            }
            plan = FarmShopPhoneServices.plan(ctx)
        """)
        self.assertEqual(self.lua.eval("plan.mode"), "delivery")
        # New strategy: ring 1 (4 slots) filled first, no stacking (maxLayers=1)
        # so only 4 points on ring 1 ground
        self.assertEqual(self.lua.eval("#plan.points"), 4)
        self.assertGreater(self.lua.eval("plan.points[1].x"), self.lua.eval("ctx.player.x"))


class TestShopFacade(unittest.TestCase):
    def setUp(self):
        self.lua = load_service()

    def test_pickup_short_circuits_resolver_planner_and_applier(self):
        self.lua.execute("""
            called = {resolve=false, plan=false, apply=false}
            FarmShopPhoneServices.plan = function(ctx)
                called.plan = true
                return {mode="pickup", points={}}
            end
            request = {fulfillment="pickup", shop={kind="standard"}, player={x=1,y=0,z=2}}
            result = FarmShopPhoneServices.openShop(request, {
                resolveStore=function(ctx) called.resolve=true; return {ok=true} end,
                apply=function(plan) called.apply=true; return "token" end
            })
        """)
        self.assertEqual(self.lua.eval("result.mode"), "pickup")
        self.assertEqual(self.lua.eval("result.deliveryFee"), 0)
        self.assertFalse(self.lua.eval("called.resolve"))
        self.assertFalse(self.lua.eval("called.plan"))
        self.assertFalse(self.lua.eval("called.apply"))

    def test_delivery_composes_resolver_planner_and_applier_in_order(self):
        self.lua.execute("""
            seq = {}
            FarmShopPhoneServices.plan = function(ctx)
                seq[#seq+1] = "plan"
                return {mode="delivery", points={}}
            end
            request = {
                fulfillment="delivery",
                goodsTotal=2000,
                fees={rate=0.025,min=100,max=5000},
                shop={kind="standard"},
                player={x=1,y=0,z=2}
            }
            result = FarmShopPhoneServices.openShop(request, {
                resolveStore=function(ctx) seq[#seq+1]="resolve"; return {ok=true} end,
                apply=function(plan) seq[#seq+1]="apply"; return "tok" end
            })
            order = table.concat(seq, ",")
        """)
        self.assertEqual(self.lua.eval("order"), "resolve,plan,apply")
        self.assertEqual(self.lua.eval("result.token"), "tok")
        self.assertEqual(self.lua.eval("result.deliveryFee"), 100)

    def test_validate_request_rejects_missing_shop(self):
        self.lua.execute("""
            ok, reason = FarmShopPhoneServices.validateRequest({
                fulfillment="delivery", player={x=1,y=0,z=2}
            })
        """)
        self.assertFalse(self.lua.eval("ok"))
        self.assertIsNotNone(self.lua.eval("reason"))

    def test_facade_does_not_mutate_request(self):
        self.lua.execute("""
            request = {fulfillment="pickup", shop={kind="standard"}, player={x=1,y=0,z=2}}
            FarmShopPhoneServices.openShop(request, {})
            mutated = (request.__validated ~= nil) or (request.deliveryFee ~= nil)
        """)
        self.assertFalse(self.lua.eval("mutated"))


    def test_delivery_plan_skips_occupied_points(self):
        self.lua.execute("""
            ctx = {
                fulfillment="delivery",
                player={x=10,y=0,z=20,dirX=1,dirZ=0,dirPerpX=0,dirPerpZ=1},
                items={{size={w=2,h=1,l=2},count=1}},
                layout={radii={4}, slots={1}, maxLayers=0},
                occupied={{x=14,y=0,z=20, width=2, height=1, length=2}},
                clearance=1.0
            }
            plan = FarmShopPhoneServices.plan(ctx)
        """)
        self.assertEqual(self.lua.eval("#plan.points"), 0)


class TestOrderFSM(unittest.TestCase):
    def setUp(self):
        self.lua = load_service()

    def test_fsm_accepts_full_delivery_path(self):
        self.lua.execute("""
            fsm = FarmShopPhoneServices.newOrderFSM()
            a = fsm:transition("resolving")
            b = fsm:transition("planning")
            c = fsm:transition("executing")
            d = fsm:transition("settled")
            final = fsm:state()
        """)
        self.assertTrue(self.lua.eval("a"))
        self.assertTrue(self.lua.eval("b"))
        self.assertTrue(self.lua.eval("c"))
        self.assertTrue(self.lua.eval("d"))
        self.assertEqual(self.lua.eval("final"), "settled")

    def test_fsm_rejects_second_executing_transition(self):
        self.lua.execute("""
            fsm = FarmShopPhoneServices.newOrderFSM()
            fsm:transition("resolving")
            fsm:transition("planning")
            fsm:transition("executing")
            duplicate = fsm:transition("executing")
        """)
        self.assertFalse(self.lua.eval("duplicate"))


class TestSpawnerToken(unittest.TestCase):
    def setUp(self):
        self.lua = load_service()

    def test_release_is_idempotent(self):
        self.lua.execute("""
            calls = 0
            FarmShopPhoneServices.Spawner.track("tok", function() calls = calls + 1 end, {})
            r1 = FarmShopPhoneServices.Spawner.release("tok")
            r2 = FarmShopPhoneServices.Spawner.release("tok")
        """)
        self.assertTrue(self.lua.eval("r1"))
        self.assertFalse(self.lua.eval("r2"))
        self.assertEqual(self.lua.eval("calls"), 1)

    def test_apply_error_auto_releases(self):
        self.lua.execute("""
            released = false
            ok, err = FarmShopPhoneServices.Spawner.apply({}, function()
                error("boom")
            end, function() released = true end)
        """)
        self.assertFalse(self.lua.eval("ok"))
        self.assertTrue(self.lua.eval("released"))


    def test_facade_rejects_executing_when_fsm_is_busy(self):
        self.lua.execute("""
            applied = false
            fsm = FarmShopPhoneServices.newOrderFSM()
            fsm:transition("resolving")
            fsm:transition("planning")
            fsm:transition("executing")
            result = FarmShopPhoneServices.openShop({
                fulfillment="delivery",
                shop={kind="standard"},
                player={x=1,y=0,z=2},
                goodsTotal=2000,
                fees={rate=0.025,min=100,max=5000}
            }, {
                fsm=fsm,
                apply=function(plan) applied=true; return "tok" end
            })
        """)
        self.assertFalse(self.lua.eval("result.ok"))
        self.assertFalse(self.lua.eval("applied"))


class TestShopRequestBuilder(unittest.TestCase):
    def setUp(self):
        self.lua = load_service()
        for name in ("FarmShopPhoneCore.lua", "FarmShopPhoneShop.lua"):
            with open(os.path.join(ROOT, "src", name), encoding="utf-8-sig") as handle:
                self.lua.execute(handle.read())

    def test_build_shop_request_carries_explicit_context(self):
        self.lua.execute("""
            FarmShopPhone.stores = {{name="Зоомагазин", kind="palletBuying", placeable={}}}
            FarmShopPhone.selectedStore = 1
            FarmShopPhone.fulfillment = "delivery"
            FarmShopPhone.orderToken = 12
            FarmShopPhone.getPlayerPosition = function(self) return {10, 0, 20} end
            request = FarmShopPhone:buildShopRequest(FarmShopPhone.stores[1])
        """)
        self.assertEqual(self.lua.eval("request.shop.name"), "Зоомагазин")
        self.assertEqual(self.lua.eval("request.shop.kind"), "palletBuying")
        self.assertEqual(self.lua.eval("request.fulfillment"), "delivery")
        self.assertEqual(self.lua.eval("request.player.x"), 10)
        self.assertEqual(self.lua.eval("request.orderToken"), 12)


    def test_open_shop_delegates_to_facade_and_honors_rejection(self):
        self.lua.execute("""
            g_gui = {}
            FarmShopPhone.stores = {{name="Зоомагазин", kind="palletBuying", canOpenInterface=true}}
            FarmShopPhone.selectedStore = 1
            FarmShopPhone.fulfillment = "pickup"
            FarmShopPhone.orderToken = 3
            FarmShopPhone.canAffordCallFee = function() return true, nil end
            FarmShopPhone.setOrderState = function() end
            FarmShopPhone.notifyDeliveryError = function() end
            FarmShopPhone.restoreSpawnPlaces = function() end
            FarmShopPhone.isSpawnOverrideActive = function() return false end
            FarmShopPhone.getPlayerPosition = function() return {10, 0, 20} end
            FarmShopPhone.openStoreInterface = function() storeInterfaceCalled = true; return true end
            FarmShopPhone.chargeCallFee = function() return true, "ok", 10 end
            FarmShopPhone.unlockPlayerInput = function() end
            FarmShopPhone.playerMovedDistance = function() return 0 end
            FarmShopPhone.getCurrentFarmBalance = function() return 100000 end
            facadeCalled = false
            FarmShopPhoneServices.openShop = function(request, adapters)
                facadeCalled = true
                return {ok=false, reason="blocked"}
            end
            opened = FarmShopPhone:openShop()
        """)
        self.assertTrue(self.lua.eval("facadeCalled"))
        self.assertFalse(self.lua.eval("opened"))
        self.assertIsNone(self.lua.eval("storeInterfaceCalled"))


    def test_second_open_shop_resets_fsm(self):
        self.lua.execute("""
            g_gui = {}
            FarmShopPhone.stores = {{name="Зоомагазин", kind="palletBuying", canOpenInterface=true}}
            FarmShopPhone.selectedStore = 1
            FarmShopPhone.fulfillment = "pickup"
            FarmShopPhone.orderToken = 3
            FarmShopPhone.canAffordCallFee = function() return true, nil end
            FarmShopPhone.setOrderState = function() end
            FarmShopPhone.notifyDeliveryError = function() end
            FarmShopPhone.restoreSpawnPlaces = function() end
            FarmShopPhone.isSpawnOverrideActive = function() return false end
            FarmShopPhone.getPlayerPosition = function() return {10, 0, 20} end
            FarmShopPhone.openStoreInterface = function() return true end
            FarmShopPhone.chargeCallFee = function() return true, "ok", 10 end
            FarmShopPhone.unlockPlayerInput = function() end
            FarmShopPhone.playerMovedDistance = function() return 0 end
            FarmShopPhone.getCurrentFarmBalance = function() return 100000 end
            FarmShopPhone.orderFSM = nil
            first = FarmShopPhone:openShop()
            second = FarmShopPhone:openShop()
        """)
        self.assertTrue(self.lua.eval("first"))
        self.assertTrue(self.lua.eval("second"))


class TestOccupancyRegistry(unittest.TestCase):
    def setUp(self):
        self.lua = load_service()

    def test_apply_marks_plan_points_occupied(self):
        self.lua.execute("""
            plan = {mode="delivery", points={
                {x=10,y=0,z=10}, {x=14,y=0,z=10}
            }}
            ok, token = FarmShopPhoneServices.Spawner.apply(plan, function(p) return "tok" end, function() end)
            count = FarmShopPhoneServices.Occupancy.count()
        """)
        self.assertTrue(self.lua.eval("ok"))
        self.assertEqual(self.lua.eval("count"), 2)

    def test_release_removes_occupied_points(self):
        self.lua.execute("""
            plan = {mode="delivery", points={{x=10,y=0,z=10}}}
            FarmShopPhoneServices.Spawner.apply(plan, function() return "tok" end, function() end)
            FarmShopPhoneServices.Spawner.release("tok")
            count = FarmShopPhoneServices.Occupancy.count()
        """)
        self.assertEqual(self.lua.eval("count"), 0)

    def test_plan_uses_current_occupied_snapshot(self):
        self.lua.execute("""
            FarmShopPhoneServices.Occupancy.add({{x=14,y=0,z=20}})
            ctx = {
                fulfillment="delivery",
                player={x=10,y=0,z=20,dirX=1,dirZ=0,dirPerpX=0,dirPerpZ=1},
                layout={radii={4},slots={1}},
                occupied=FarmShopPhoneServices.Occupancy.snapshot(),
                clearance=1.0
            }
            plan = FarmShopPhoneServices.plan(ctx)
        """)
        self.assertEqual(self.lua.eval("#plan.points"), 0)


class TestHistoryCache(unittest.TestCase):
    def setUp(self):
        self.lua = load_service()

    def test_history_rows_are_prepared_and_cached(self):
        self.lua.execute("""
            FarmShopPhone.purchaseHistory = {{
                year=0, month=1, total=120, itemNames="Сухое молоко",
                itemCount=2, deliveryFee=10, callFee=10, total=120
            }}
            FarmShopPhone.historyCollapsed = {}
            FarmShopPhone.historyRevision = 1
            FarmShopPhone.historyRowsCache = nil
            FarmShopPhone.getMonthName = function() return "Январь" end
            FarmShopPhone.getText = function() return "Год" end
            rows1 = FarmShopPhone:buildHistoryRows()
            rows2 = FarmShopPhone:buildHistoryRows()
        """)
        self.assertTrue(self.lua.eval("rows1 == rows2"))
        self.assertEqual(self.lua.eval("rows1[1].hoverId"), "history_month_0000-01")
        self.assertEqual(self.lua.eval("rows1[2].hoverId"), "history_1")
        self.assertEqual(self.lua.eval("rows1[2].itemLines[1]"), "Сухое молоко")


class TestLegacyRemoval(unittest.TestCase):
    def setUp(self):
        self.lua = load_service()
        for name in ("FarmShopPhoneCore.lua", "FarmShopPhonePlacement.lua", "FarmShopPhoneSpawner.lua"):
            with open(os.path.join(ROOT, "src", name), encoding="utf-8-sig") as handle:
                self.lua.execute(handle.read())

    def test_restore_spawn_places_uses_only_placement_module(self):
        self.lua.execute("""
            placementCalled = false
            legacyCalled = false
            FarmShopPhonePlacement.restore = function() placementCalled = true; return true end
            FarmShopPhone.restoreSpawnPlaceToOriginal = function() legacyCalled = true; return true end
            FarmShopPhone.restorePalletSpawnPlaces = function() legacyCalled = true; return true end
            FarmShopPhone.deliveryApplied = false
            FarmShopPhone.palletDeliveryApplied = false
            FarmShopPhone:restoreSpawnPlaces()
        """)
        self.assertTrue(self.lua.eval("placementCalled"))
        self.assertFalse(self.lua.eval("legacyCalled"))

    def test_spawner_still_builds_ring_after_cleanup(self):
        self.lua.execute("""
            base = {startX=1,startY=0,startZ=1,rotX=0,rotY=0,rotZ=0,
                    dirX=1,dirY=0,dirZ=0,startNode=7,width=2,length=3}
            target = {10,0,20,dirX=1,dirZ=0,dirPerpX=0,dirPerpZ=1}
            points = FarmShopPhone:buildRingSpawnPlaces(base, target, 8)
            hasNode = points[1].startNode ~= nil
            x1, z1 = points[1].startX, points[1].startZ
            x2, z2 = points[2].startX, points[2].startZ
        """)
        self.assertEqual(self.lua.eval("#points"), 8)
        self.assertTrue(self.lua.eval("hasNode"))
        self.assertNotEqual(self.lua.eval("x1"), self.lua.eval("x2"))
        self.assertNotEqual(self.lua.eval("z1"), self.lua.eval("z2"))

    def test_build_ring_without_isAlive_global(self):
        self.lua.execute("""
            isAlive = nil
            FarmShopPhone.deliveryOriginNode = {name="existing"}
            base = {startX=1,startY=0,startZ=1,rotX=0,rotY=0,rotZ=0,
                    dirX=1,dirY=0,dirZ=0,startNode=7,width=2,length=3}
            target = {10,0,20,dirX=1,dirZ=0,dirPerpX=0,dirPerpZ=1}
            points = FarmShopPhone:buildRingSpawnPlaces(base, target, 4)
        """)
        self.assertEqual(self.lua.eval("#points"), 4)
        self.assertIsNotNone(self.lua.eval("points[1].startNode"))


class TestStackedPlacement(unittest.TestCase):
    def setUp(self):
        self.lua = load_service()

    def test_plan_stacks_when_ground_is_occupied(self):
        self.lua.execute("""
            ctx = {
                fulfillment="delivery",
                player={x=10,y=0,z=20,dirX=1,dirZ=0,dirPerpX=0,dirPerpZ=1},
                items={{size={w=2,h=1.2,l=2},count=2}},
                layout={radii={4},slots={1},maxLayers=2,layerHeight=1.2},
                occupied={{x=14,y=0,z=20, width=2, height=1.2, length=2}},
                clearance=1.0
            }
            plan = FarmShopPhoneServices.plan(ctx)
        """)
        self.assertEqual(self.lua.eval("#plan.points"), 2)
        # Ground occupied (y=0), so first item at layer 1 (y=1.2), second at layer 2 (y=2.4)
        self.assertEqual(self.lua.eval("plan.points[1].y"), 1.2)
        self.assertEqual(self.lua.eval("plan.points[2].y"), 2.4)
        self.assertEqual(self.lua.eval("plan.points[1].x"), self.lua.eval("plan.points[2].x"))

    def test_occupancy_distinguishes_layers(self):
        self.lua.execute("""
            FarmShopPhoneServices.Occupancy.add({{x=14,y=0,z=20, width=2, height=1.2, length=2}})
            ctx = {
                fulfillment="delivery",
                player={x=10,y=0,z=20,dirX=1,dirZ=0,dirPerpX=0,dirPerpZ=1},
                items={{size={w=2,h=1.2,l=2},count=1}},
                layout={radii={4},slots={1},maxLayers=1,layerHeight=1.2},
                occupied=FarmShopPhoneServices.Occupancy.snapshot(),
                clearance=1.0
            }
            plan = FarmShopPhoneServices.plan(ctx)
        """)
        self.assertEqual(self.lua.eval("#plan.points"), 1)
        # New algorithm: ground occupied, so item placed on layer 1 (y=1.2)
        self.assertEqual(self.lua.eval("plan.points[1].y"), 1.2)


class TestCyclicRequestRef(unittest.TestCase):
    def setUp(self):
        self.lua = load_service()

    def test_open_shop_survives_cyclic_shop_reference(self):
        self.lua.execute("""
            ref = {}
            ref.self = ref
            request = {
                fulfillment="pickup",
                shop={kind="standard", ref=ref},
                player={x=1,y=0,z=2}
            }
            result = FarmShopPhoneServices.openShop(request, {})
        """)
        self.assertTrue(self.lua.eval("result.ok"))
        self.assertEqual(self.lua.eval("result.mode"), "pickup")


class TestSessionDeliveryFee(unittest.TestCase):
    def setUp(self):
        self.lua = load_service()

    def test_delivery_fee_is_charged_once_per_session(self):
        self.lua.execute("""
            snaps = {
                {purchaseAmount=100},
                {purchaseAmount=200},
                {purchaseAmount=700}
            }
            FarmShopPhone:splitFeesAcrossSnapshots(snaps, 100, 10)
        """)
        self.assertEqual(self.lua.eval("snaps[1].deliveryFee"), 100)
        self.assertEqual(self.lua.eval("snaps[2].deliveryFee"), 0)
        self.assertEqual(self.lua.eval("snaps[3].deliveryFee"), 0)
        self.assertTrue(self.lua.eval("snaps[2].deliveryContinuation"))
        self.assertTrue(self.lua.eval("snaps[3].deliveryContinuation"))


class TestDeliveryTargetTracking(unittest.TestCase):
    def setUp(self):
        self.lua = load_service()
        for name in ("FarmShopPhoneCore.lua", "FarmShopPhonePlacement.lua", "FarmShopPhoneOrders.lua"):
            with open(os.path.join(ROOT, "src", name), encoding="utf-8-sig") as handle:
                self.lua.execute(handle.read())

    def test_refresh_delivery_placement_uses_current_player_position(self):
        self.lua.execute("""
            applied = false
            FarmShopPhone.fulfillment = "delivery"
            FarmShopPhone.orderStore = {kind="palletBuying"}
            FarmShopPhone.deliveryTarget = {1,0,1}
            FarmShopPhone.deliverySize = {width=2,height=1,length=2}
            FarmShopPhone.getPlayerPosition = function() return {50,0,70} end
            FarmShopPhone.prepareDeliveryTarget = function(self)
                self.deliveryTarget = {50,0,70}
                return true
            end
            FarmShopPhonePlacement.apply = function(store, target)
                applied = (target[1] == 50 and target[3] == 70)
                return true
            end
            ok = FarmShopPhone:refreshDeliveryPlacement()
            anchorX, anchorZ = FarmShopPhone.deliveryAnchor[1], FarmShopPhone.deliveryAnchor[3]
        """)
        self.assertTrue(self.lua.eval("ok"))
        self.assertTrue(self.lua.eval("applied"))
        self.assertEqual(self.lua.eval("anchorX"), 50)
        self.assertEqual(self.lua.eval("anchorZ"), 70)


if __name__ == "__main__":
    unittest.main()
