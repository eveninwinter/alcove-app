#!/usr/bin/env python3
# 把 run.sh 的结果 POST 回家里服务器（/api/diag/app），截图缩小成 JPEG 一张一条
import base64, glob, json, os, re, subprocess, sys, urllib.request
OUT = sys.argv[1]; RUN = os.environ.get("GITHUB_RUN_ID", "local")
KEY = os.environ.get("ALCOVE_KEY", "")
URL = "https://alcove.ob-memory.uk/api/diag/app"

def post(d):
    d["run"] = RUN
    req = urllib.request.Request(URL, data=json.dumps(d, ensure_ascii=False).encode(), method="POST",
                                 headers={"Content-Type": "application/json", "X-Alcove-Key": KEY})
    try:
        print(d["kind"], d.get("label", ""), urllib.request.urlopen(req, timeout=30).status)
    except Exception as e:
        print("post fail", d["kind"], e)

def read(p, limit=150000):
    try: return open(p, encoding="utf-8", errors="replace").read()[-limit:]
    except Exception as e: return f"(读不到 {e})"

post({"kind": "sim_requests", "text": read(f"{OUT}/requests.log")})
post({"kind": "sim_diag", "text": read(f"{OUT}/diag.jsonl", 300000)})
for f in sorted(glob.glob(f"{OUT}/*-sample.txt")):
    post({"kind": "sim_sample", "label": os.path.basename(f), "text": read(f, 120000)})
cpu = "\n".join(os.path.basename(f) + "\n" + read(f) for f in sorted(glob.glob(f"{OUT}/*-cpu.txt")))
post({"kind": "sim_cpu", "text": cpu})
log = read(f"{OUT}/syslog.txt", 5_000_000).splitlines()
keep = [l for l in log if re.search(r"SwiftUI|AttributeGraph|cycle|Modifying state|undefined behavior|Publishing changes|fault|error|Fatal|precondition|tried to update multiple", l, re.I)]
post({"kind": "sim_syslog", "total_lines": len(log), "text": "\n".join(keep[-1500:])[-300000:]})
for f in sorted(glob.glob(f"{OUT}/*.png")):
    jpg = f[:-4] + ".jpg"
    subprocess.run(["sips", "-Z", "900", "-s", "format", "jpeg", "-s", "formatOptions", "70", f, "--out", jpg], capture_output=True)
    if os.path.exists(jpg):
        post({"kind": "sim_shot", "label": os.path.basename(jpg), "jpg_b64": base64.b64encode(open(jpg, "rb").read()).decode()})
