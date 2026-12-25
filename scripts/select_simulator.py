import json, subprocess
d=json.loads(subprocess.check_output(["xcrun","simctl","list","devices","available","-j"]))
for runtime,devices in sorted(d["devices"].items(),reverse=True):
    if "iOS" not in runtime: continue
    for device in devices:
        if device.get("isAvailable") and device["name"].startswith("iPhone"):
            print(device["udid"])
            raise SystemExit(0)
raise SystemExit("No iPhone simulator available")
