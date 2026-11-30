#!/usr/bin/env python3
# 1130 #6499 云端模拟器复现用的假后台：消息全是编的，不碰家里任何真数据。
# 每个请求记一行（几秒、方法、路径），App 自己报的 /api/diag/app 另存一份。
import json, sys, time, threading
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

T0 = time.time()
LOG = open(sys.argv[2] if len(sys.argv) > 2 else "requests.log", "a", buffering=1)
DIAG = open(sys.argv[3] if len(sys.argv) > 3 else "diag.jsonl", "a", buffering=1)
TZ = timezone(timedelta(hours=8))

LINES = ["今天风有点大", "你吃饭了吗", "刚才那个我想了一下，觉得还是先放着", "好呀", "嗯嗯",
         "我在看一本讲灯塔的书，写守塔人每天记天气，一记就是三十年，字越写越小",
         "晚点再说", "这个按钮颜色好看", "测试一下长一点的句子，看看换行以后气泡会不会撑开到第二行第三行，顺便看看时间那一行的位置对不对",
         "哈哈哈", "睡了吗", "没有", "那我也不睡"]

def records(n=300):
    base = datetime.now(TZ) - timedelta(hours=n // 6)
    out = []
    for i in range(n):
        role = "user" if i % 2 == 0 else "assistant"
        r = {"ts": (base + timedelta(minutes=10 * i)).isoformat(timespec="milliseconds"),
             "role": role, "text": f"{LINES[i % len(LINES)]}（{i}）", "source": "cli"}
        if role == "assistant" and i % 5 == 1:
            r["thinking"] = "想一下怎么回。"
            r["turn_id"] = f"t{i}"
        out.append(r)
    return out

RECS = records()

def reply(path):
    p = path.split("?")[0]
    if p == "/api/history":
        return {"records": [] if "before=" in path else RECS}
    if p == "/api/poll":
        return {"records": [], "last_ts": RECS[-1]["ts"], "is_typing": False}
    if p == "/api/sdk-shadow/status":
        return {"channel": "cli"}
    if p.startswith("/api/sleep") or p.startswith("/api/status/sleep"):
        return {"asleep": False, "her_asleep": False}
    if p == "/api/cc/model":
        return {"label": "Opus 5", "model": "opus"}
    if p == "/api/held":
        return {"count": 0}
    return {}

class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def _send(self, obj, code=200):
        b = json.dumps(obj, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)
    def do_GET(self):
        LOG.write(f"{time.time()-T0:7.2f} GET {self.path}\n")
        if self.path.startswith("/api/live") or "stream" in self.path:
            # 长连接：别让它一直重连刷屏，挂住 30 秒什么都不说
            self.send_response(200); self.send_header("Content-Type", "text/event-stream"); self.end_headers()
            try: time.sleep(30)
            except Exception: pass
            return
        if self.path.startswith("/api/history") and "before=" not in self.path:
            time.sleep(3)   # 陈璟：别秒回，跟家里一样隔一会儿才到
        self._send(reply(self.path))
    def do_POST(self):
        n = int(self.headers.get("Content-Length", 0) or 0)
        body = self.rfile.read(n) if n else b""
        LOG.write(f"{time.time()-T0:7.2f} POST {self.path}\n")
        if self.path.startswith("/api/diag/app"):
            try:
                d = json.loads(body); d["mock_t"] = round(time.time() - T0, 2)
                DIAG.write(json.dumps(d, ensure_ascii=False) + "\n")
            except Exception:
                DIAG.write(json.dumps({"raw": body[:2000].decode("utf-8", "replace")}) + "\n")
        self._send({"ok": True})
    do_PUT = do_POST

ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1] if len(sys.argv) > 1 else 18999)), H).serve_forever()
