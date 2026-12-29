import sys
import json

state = json.loads(sys.argv[1])
mode = sys.argv[2]

if mode == "black":
    ok = True
    for d in state:
        for k in ("rMax", "gMax", "bMax"):
            if abs(d[k]) > 0.001:
                ok = False
        if d["builtin"] and abs(d["brightness"]) > 0.001:
            ok = False
    summary = ", ".join(
        f"id={d['id']}(builtin={d['builtin']}) gamma=({d['rMax']},{d['gMax']},{d['bMax']}) bright={d['brightness']}"
        for d in state
    )
    print(("OK " if ok else "MISMATCH ") + summary)
    sys.exit(0 if ok else 1)

elif mode == "restored":
    baseline = {d["id"]: d for d in json.loads(sys.argv[3])}
    ok = True
    diffs = []
    for d in state:
        b = baseline.get(d["id"])
        if not b:
            diffs.append(f"新显示器id={d['id']}")
            continue
        for k in ("rMax", "gMax", "bMax"):
            if abs(d[k] - b[k]) > 0.002:
                ok = False
                diffs.append(f"id={d['id']}.{k}:{d[k]}!={b[k]}")
        if d["builtin"] and abs(d["brightness"] - b["brightness"]) > 0.002:
            ok = False
            diffs.append(f"亮度:{d['brightness']}!={b['brightness']}")
    summary = ", ".join(
        f"id={d['id']} gammaMax=({d['rMax']},{d['gMax']},{d['bMax']}) bright={d['brightness']:.4f}"
        for d in state
    )
    print(("OK " if ok else "MISMATCH " + ";".join(diffs)) + " | " + summary)
    sys.exit(0 if ok else 1)

sys.exit(2)
