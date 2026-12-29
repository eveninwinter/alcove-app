#!/bin/bash
set -uo pipefail
APP="$1"; KEY=$(cat scripts/door-test/key); H="$SIDE_IP:8444"; S="https://$SIDE_IP:8445"; ID=com.alcove.app
ID=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Info.plist")
UD=$(xcrun simctl list devices available -j | python3 -c 'import json,sys; d=json.load(sys.stdin)["devices"]; c=[(k,x["udid"]) for k,v in d.items() for x in v if x["name"].startswith("iPhone")]; print(sorted(c)[-1][1])')
xcrun simctl boot "$UD"; xcrun simctl bootstatus "$UD" -b >/dev/null
sudo dnctl pipe 1 config plr 1 >/dev/null 2>&1
cut()  { printf 'dummynet out quick proto tcp from any to %s port 8444 pipe 1\ndummynet in quick proto tcp from %s port 8444 to any pipe 1\n' "$SIDE_IP" "$SIDE_IP" | sudo pfctl -q -f - ; sudo pfctl -q -e 2>/dev/null; true; }
heal() { echo "" | sudo pfctl -q -f - ; sudo pfctl -q -d 2>/dev/null; true; }
reach() { curl -s -o /dev/null -m 5 -w '%{http_code}' -H "X-Alcove-Key: $KEY" "https://$1/api/held"; }
echo "::notice::没掐 老路=$(reach $H) 侧门=$(reach $SIDE_IP:8445)"
cut; echo "::notice::掐断 老路=$(reach $H) 侧门=$(reach $SIDE_IP:8445)"; heal
phase() {
  local p=$1 docs; docs="$(xcrun simctl get_app_container "$UD" "$ID" data)/Documents"
  rm -f "$docs/probe.json" "$docs/ready" "$docs/cut"
  xcrun simctl launch --terminate-running-process "$UD" "$ID" "$p" >/dev/null || { echo "::error::$p 没起来"; return; }
  for i in $(seq 1 110); do
    [ "$p" = cut ] && [ -f "$docs/ready" ] && [ ! -f "$docs/cut" ] && { cut; touch "$docs/cut"; }
    [ "$i" = 7 ] && [ "$p" != cut ] && { xcrun simctl io "$UD" screenshot /tmp/s.png >/dev/null 2>&1; curl -s -m 20 -X PUT -H "X-Alcove-Key: $KEY" --data-binary @/tmp/s.png "$S/shot/$p.png" >/dev/null; }
    grep -q '"done":true' "$docs/probe.json" 2>/dev/null && break; sleep 1
  done
  echo "::notice::$p $(cat "$docs/probe.json" 2>/dev/null || echo 没有结果)"
  xcrun simctl io "$UD" screenshot /tmp/s.png >/dev/null 2>&1; curl -s -m 20 -X PUT -H "X-Alcove-Key: $KEY" --data-binary @/tmp/s.png "$S/shot/$p-end.png" >/dev/null
  xcrun simctl terminate "$UD" "$ID"; xcrun simctl spawn "$UD" log show --last 3m --predicate 'eventMessage CONTAINS "Fatal error"' --style compact 2>/dev/null | grep -m2 "Fatal" | sed 's/^/::error::/'
}
xcrun simctl install "$UD" "$APP"
heal; phase cut          # 开着的时候老路忽然断
phase warm               # 老路还断着，划掉重开
xcrun simctl uninstall "$UD" "$ID"; xcrun simctl install "$UD" "$APP"
phase cold               # 老路断着，全新第一次开
heal; phase back         # 老路好了，重开应该回老路
