from summarize import summarize

# A long action starts during preparation but finishes after it. A second
# action starts after prep; a menu touch changes no page. Arrival is out of order.
data = {"state": {"peakRss": 123}, "events": [
    {"kind": "run", "us": 0, "fixture": "test", "mode": "on", "format": "cbr"},
    {"kind": "prep-start", "us": 100},
    {"kind": "pointer-down", "us": 200, "page": 0},
    {"kind": "paint", "us": 400200, "page": 1},
    {"kind": "prep-complete", "us": 300000, "bytes": 456},
    {"kind": "pointer-down", "us": 600000, "page": 1},
    {"kind": "paint", "us": 650000, "page": 2},
    {"kind": "pointer-down", "us": 900000, "page": 2},
], "frames": [
    {"vsync": 399000, "buildStart": 400000, "buildFinish": 400500,
     "rasterFinish": 440200, "totalUs": 41200},
    {"vsync": 649000, "buildStart": 649900, "buildFinish": 650500,
     "rasterFinish": 651000, "totalUs": 2000},
]}
out = summarize(data)
assert out["groups"]["all"]["paintMs"] == {"n": 2, "median": 225.0, "p95NearestRank": 400.0, "worst": 400.0}
assert out["groups"]["duringPrep"]["paintMs"]["n"] == 1
assert out["groups"]["outsidePrep"]["paintMs"]["median"] == 50.0
assert out["groups"]["all"]["touchesWithoutPageChange"] == 1
assert out["actions"][0]["rasterMs"] == 440.0
assert out["actions"][0]["framesOver33_3ms"] == 1
assert out["actions"][1]["framesOver33_3ms"] == 0
assert out["cacheBytes"] == 456
assert out["prepSeconds"] == 0.2999
data["frames"][0]["buildStart"] += 1000000
assert "rasterMs" not in summarize(data)["actions"][0]
print("PASS: out-of-order events, overlap boundaries, stalls, menu touches and clock mismatch")
