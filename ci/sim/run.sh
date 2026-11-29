#!/bin/bash
# 1130 #6499 在云端 Mac 的模拟器里复现「糖玻璃冷启动卡在回家中」：
# 天使主题开一次当对照，糖玻璃（白天 / 黑夜）冷启动各两次；每次截图、抓主线程栈（sample）、记假后台收到的请求。
# 结果全部 POST 回家里服务器 /api/diag/app（kind=sim*），不传 GitHub（仓库是公开的）。
set -u
APP="$1"; OUT="$2"; mkdir -p "$OUT"
BID=com.luna.alcove
UDID=$(xcrun simctl list devices available -j | python3 -c '
import json,sys
d=json.load(sys.stdin)["devices"]
best=None
for rt,devs in d.items():
    if "iOS" not in rt: continue
    v=tuple(int(x) for x in rt.split("iOS-")[-1].split("-") if x.isdigit())
    for x in devs:
        if x["name"].startswith("iPhone") and "Pro" in x["name"]:
            if best is None or v>best[0]: best=(v,x["udid"],x["name"],rt)
print(best[1]); print(best[2],best[3],file=sys.stderr)')
echo "sim $UDID"
xcrun simctl boot "$UDID" 2>/dev/null; xcrun simctl bootstatus "$UDID" -b >/dev/null
xcrun simctl install "$UDID" "$APP"
xcrun simctl privacy "$UDID" grant all "$BID" 2>/dev/null || true
python3 ci/sim/mock_server.py 18999 "$OUT/requests.log" "$OUT/diag.jsonl" &
MOCK=$!; sleep 1

run() {   # 标签 主题 黑夜?
  local label=$1 theme=$2 dark=$3
  xcrun simctl terminate "$UDID" "$BID" 2>/dev/null; sleep 1
  xcrun simctl spawn "$UDID" defaults write "$BID" alcoveTheme -string "$theme"
  xcrun simctl spawn "$UDID" defaults write "$BID" houseInterfaceAppearance -string "$dark"
  xcrun simctl spawn "$UDID" defaults write "$BID" appDiagProbe1130done -bool false
  xcrun simctl spawn "$UDID" defaults delete "$BID" appDiagSugarDetour 2>/dev/null
  echo "=== $label $(date +%s)" >> "$OUT/requests.log"
  echo "=== $label" >> "$OUT/diag.jsonl"
  SIMCTL_CHILD_ALCOVE_BASE=http://127.0.0.1:18999 SIMCTL_CHILD_ALCOVE_SPLASH_ENTER=3 \
    xcrun simctl launch "$UDID" "$BID" > "$OUT/$label.launch" 2>&1
  local pid; pid=$(awk -F': ' '{print $2}' "$OUT/$label.launch" | tr -d ' ')
  sleep 9
  xcrun simctl io "$UDID" screenshot "$OUT/$label-9s.png" >/dev/null 2>&1
  [ -n "$pid" ] && sample "$pid" 2 -file "$OUT/$label-sample.txt" >/dev/null 2>&1
  [ -n "$pid" ] && ps -o pid,%cpu,rss -p "$pid" > "$OUT/$label-cpu.txt" 2>&1
  sleep 14
  xcrun simctl io "$UDID" screenshot "$OUT/$label-25s.png" >/dev/null 2>&1
}

run 1-天使对照 treehouse light
run 2-糖玻璃冷启动 sugar light
run 3-糖玻璃再冷启动 sugar light
run 4-糖玻璃黑夜冷启动 sugar-dark dark
xcrun simctl spawn "$UDID" log show --last 15m --style compact --predicate 'process == "App"' > "$OUT/syslog.txt" 2>&1
kill $MOCK 2>/dev/null
ls -la "$OUT"
