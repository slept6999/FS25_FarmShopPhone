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
                layout={radii={4,7}, slots={4,6}}
            }
            plan = FarmShopPhoneServices.plan(ctx)
        """)
        self.assertEqual(self.lua.eval("plan.mode"), "delivery")
        self.assertEqual(self.lua.eval("#plan.points"), 10)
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
                layout={radii={4}, slots={1}},
                occupied={{x=14,y=0,z=20}},
                clearance=1.0
            }
            plan = FarmShopPhoneServices.plan(ctx)
        """)
        self.assertEqual(self.lua.eval("#plan.points"), 0)


if __name__ == "__main__":
    unittest.main()
