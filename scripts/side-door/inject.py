#!/usr/bin/env python3
"""打包时把侧门地址写进三个 Info.plist（AlcoveSideDoor）。这个仓库是公开的，地址不明写：MASK 是地址跟钥匙（ALCOVE_LOC_TOKEN）
搅过的，没有钥匙解不出来。换钥匙、换服务器都要重算：ALCOVE_LOC_TOKEN=新钥匙 python3 scripts/side-door/inject.py mask 服务器地址
解出来对不上就直接报错停包，不打一个没有侧门的包出来。"""
import hashlib, hmac, ipaddress, os, plistlib, sys

MASK = "4d6c2a44890c175c"
PLISTS = ["ios/App/App/Info.plist", "ios/App/CapabilityExtensions/Broadcast/Info.plist",
          "ios/App/CapabilityExtensions/Widget/Info.plist"]


def pad(key):
    return hmac.new(key.encode(), b"alcove side door", hashlib.sha256).digest()


def mask(ip, key):
    raw = ipaddress.IPv4Address(ip).packed
    tag = hmac.new(key.encode(), b"check" + raw, hashlib.sha256).digest()[:4]
    return bytes(a ^ b for a, b in zip(raw + tag, pad(key))).hex()


def unmask(key):
    b = bytes(x ^ y for x, y in zip(bytes.fromhex(MASK), pad(key)))
    raw, tag = b[:4], b[4:]
    if hmac.new(key.encode(), b"check" + raw, hashlib.sha256).digest()[:4] != tag:
        sys.exit("侧门地址解不出来：钥匙换过了，MASK 没跟着重算")
    return str(ipaddress.IPv4Address(raw))


key = "".join(os.environ.get("ALCOVE_LOC_TOKEN", "").split())
if len(key) < 16:
    sys.exit("没拿到 ALCOVE_LOC_TOKEN")
if sys.argv[1:2] == ["mask"]:
    print(mask(sys.argv[2], key))
    sys.exit()
ip = unmask(key)
if os.environ.get("GITHUB_ACTIONS"):
    print("::add-mask::" + ip)
if sys.argv[1:2] == ["show"]:       # 试包用：只把地址交给后面的步骤
    with open(os.environ["GITHUB_ENV"], "a") as f:
        f.write("SIDE_IP=%s\n" % ip)
    sys.exit()
for p in PLISTS:
    with open(p, "rb") as f:
        d = plistlib.load(f)
    d["AlcoveSideDoor"] = "https://" + ip
    d["AlcoveLocToken"] = key
    with open(p, "wb") as f:
        plistlib.dump(d, f, sort_keys=False)
print("侧门地址写好了，%d 个 Info.plist" % len(PLISTS))
