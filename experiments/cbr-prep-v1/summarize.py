"""Summarize raw /results JSON; keep per-action data beside aggregates."""
import json
import math
import pathlib
import statistics
import sys


def distribution(values):
    values = sorted(values)
    if not values:
        return {"n": 0}
    return {
        "n": len(values),
        "median": statistics.median(values),
        "p95NearestRank": values[math.ceil(0.95 * len(values)) - 1],
        "worst": values[-1],
    }


def summarize(data):
    # Isolate messages can arrive late; worker and UI timestamps share a process.
    events = sorted(data["events"], key=lambda e: e["us"])
    frames = data["frames"]
    prep_start = next((e for e in events if e["kind"] == "prep-start"), None)
    prep_end = next((e for e in events if e["kind"] == "prep-complete"), None)
    run = next(e for e in events if e["kind"] == "run")
    actions = []
    for i, down in enumerate(events):
        if down["kind"] != "pointer-down":
            continue
        later = events[i + 1:]
        next_touch = next((e["us"] for e in later if e["kind"] == "pointer-down"), math.inf)
        paint = next((e for e in later if e["kind"] == "paint"
                      and e["page"] != down["page"] and e["us"] < next_touch), None)
        mark = next((e.get("label") for e in reversed(events[:i])
                     if e["kind"] == "driver-mark"), None)
        overlapping = bool(prep_start and prep_start["us"] <= down["us"]
                           and (not prep_end or down["us"] < prep_end["us"]))
        action = {"label": mark, "fromPage": down["page"], "pointerUs": down["us"],
                  "duringPrep": overlapping, "toPage": paint["page"] if paint else None}
        if paint:
            action["paintMs"] = (paint["us"] - down["us"]) / 1000
            matching = [f for f in frames if "buildStart" in f
                        and f["buildStart"] <= paint["us"] <= f["buildFinish"]]
            action["matchingFrames"] = len(matching)
            if len(matching) == 1:
                action["rasterMs"] = (matching[0]["rasterFinish"] - down["us"]) / 1000
            # Include the following transition/animation but not another input.
            end = min(next_touch, paint["us"] + 500000)
            active_frames = [f for f in frames if down["us"] <= f["vsync"] <= end]
            action["frames"] = len(active_frames)
            action["framesOver16_7ms"] = sum(f["totalUs"] > 16700 for f in active_frames)
            action["framesOver33_3ms"] = sum(f["totalUs"] > 33300 for f in active_frames)
            action["worstFrameMs"] = max((f["totalUs"] / 1000 for f in active_frames), default=None)
        actions.append(action)
    groups = {}
    for name, subset in [("all", actions), ("duringPrep", [a for a in actions if a["duringPrep"]]),
                         ("outsidePrep", [a for a in actions if not a["duringPrep"]])]:
        groups[name] = {"paintMs": distribution([a["paintMs"] for a in subset if "paintMs" in a]),
                        "rasterMs": distribution([a["rasterMs"] for a in subset if "rasterMs" in a]),
                        "touchesWithoutPageChange": sum(a["toPage"] is None for a in subset)}
    return {"fixture": run["fixture"], "mode": run["mode"], "format": run["format"],
            "prepSeconds": (prep_end["us"] - prep_start["us"]) / 1e6 if prep_start and prep_end else None,
            "cacheBytes": prep_end.get("bytes") if prep_end else None,
            "peakRssBytes": data["state"]["peakRss"], "groups": groups, "actions": actions,
            "errors": [e for e in events if e["kind"] in ("prep-error", "host-error")
                       or (e["kind"] == "model" and e.get("error"))]}


if __name__ == "__main__":
    print(json.dumps([{ "file": str(path), **summarize(json.loads(path.read_text())) }
                      for path in map(pathlib.Path, sys.argv[1:])], indent=2))
