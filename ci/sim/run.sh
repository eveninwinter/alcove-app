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

# 我自己生成一张超大壁纸（4000×8700，跟相册原图一个量级），糖玻璃白天黑夜都放上。她手机里那张不拿
python3 - "$OUT/big.ppm" <<'PY'
import sys
w,h=1000,2175
with open(sys.argv[1],"wb") as f:
    f.write(f"P6 {w} {h} 255\n".encode())
    for y in range(h):
        f.write(bytes(v for x in range(w) for v in ((200+x*55//w)%256,(150+y*80//h)%256,(190+(x+y)%40))))
PY
sips -s format jpeg "$OUT/big.ppm" --out "$OUT/big1.jpg" >/dev/null && sips -z 8700 4000 "$OUT/big1.jpg" --out "$OUT/big.jpg" >/dev/null
DOCS="$(xcrun simctl get_app_container "$UDID" "$BID" data)/Documents"; mkdir -p "$DOCS"
# 黑夜那张换深蓝（看玻璃卡夜里变没变色、有没有光边）
python3 - "$OUT/dark.ppm" <<'PY'
import sys
w,h=600,1300
with open(sys.argv[1],"wb") as f:
    f.write(f"P6 {w} {h} 255\n".encode())
    for y in range(h):
        f.write(bytes(v for x in range(w) for v in (10+x*20//w, 18+y*30//h, 40+(x*y)%50)))
PY
sips -s format jpeg "$OUT/dark.ppm" --out "$OUT/dark.jpg" >/dev/null
cp "$OUT/big.jpg" "$DOCS/chatwall_sugar.jpg"; cp "$OUT/dark.jpg" "$DOCS/chatwall_sugar_dark.jpg"; rm -f "$OUT/dark.ppm" "$OUT/dark.jpg"
ls -la "$DOCS" | head; rm -f "$OUT/big.ppm" "$OUT/big1.jpg" "$OUT/big.jpg"

run() {   # 标签 主题 黑夜? 变体（nofix 原样 / defer 玻璃卡晚挂 / const 常数边距）
  local label=$1 theme=$2 dark=$3 variant=${4:-defer}
  xcrun simctl terminate "$UDID" "$BID" 2>/dev/null; sleep 1
  # 第二轮白跑：defaults 写到模拟器全局去了，App 读的是自己容器里那份。按容器里的路径写（走模拟器的 cfprefsd）
  local PREF; PREF="$(xcrun simctl get_app_container "$UDID" "$BID" data)/Library/Preferences/$BID"
  xcrun simctl spawn "$UDID" defaults write "$PREF" alcoveTheme -string "$theme"
  xcrun simctl spawn "$UDID" defaults write "$PREF" houseInterfaceAppearance -string "$dark"
  xcrun simctl spawn "$UDID" defaults write "$PREF" appDiagProbe1130done -bool false
  xcrun simctl spawn "$UDID" defaults delete "$PREF" appDiagSugarDetour 2>/dev/null
  echo "$label 读回来：$(xcrun simctl spawn "$UDID" defaults read "$PREF" alcoveTheme 2>&1) / $(xcrun simctl spawn "$UDID" defaults read "$PREF" houseInterfaceAppearance 2>&1)" >> "$OUT/requests.log"
  echo "=== $label $(date +%s)" >> "$OUT/requests.log"
  echo "=== $label" >> "$OUT/diag.jsonl"
  SIMCTL_CHILD_ALCOVE_BASE=http://127.0.0.1:18999 SIMCTL_CHILD_ALCOVE_SPLASH_ENTER=3 SIMCTL_CHILD_ALCOVE_VARIANT=$variant \
    xcrun simctl launch --stdout="$OUT/$label.stdout" --stderr="$OUT/$label.stdout" "$UDID" "$BID" > "$OUT/$label.launch" 2>&1
  local pid; pid=$(awk -F': ' '{print $2}' "$OUT/$label.launch" | tr -d ' ')
  sleep 9
  xcrun simctl io "$UDID" screenshot "$OUT/$label-9s.png" >/dev/null 2>&1
  [ -n "$pid" ] && sample "$pid" 2 -file "$OUT/$label-sample.txt" >/dev/null 2>&1
  [ -n "$pid" ] && ps -o pid,%cpu,rss -p "$pid" > "$OUT/$label-cpu.txt" 2>&1
  sleep 14
  xcrun simctl io "$UDID" screenshot "$OUT/$label-25s.png" >/dev/null 2>&1
}

run 1-糖玻璃白天 sugar light
run 2-糖玻璃黑夜 sugar-dark dark
xcrun simctl spawn "$UDID" log show --last 15m --style compact --predicate 'process == "App"' > "$OUT/syslog.txt" 2>&1
kill $MOCK 2>/dev/null
ls -la "$OUT"
