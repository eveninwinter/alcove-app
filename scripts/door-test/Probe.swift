

// ===== 只有试包的那条流水线会把这段接到 HomeDoor.swift 后面，正式包里没有 =====
import AVFoundation
import WebKit

@MainActor enum DoorProbe {
    static let t0 = Date()
    static var out: [String: Any] = [:]
    static let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    static func now() -> Double { (Date().timeIntervalSince(t0) * 10).rounded() / 10 }
    static func save() {
        let d = try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys])
        try? d?.write(to: docs.appendingPathComponent("probe.json"), options: .atomic)
    }
    static func has(_ f: String) -> Bool { FileManager.default.fileExists(atPath: docs.appendingPathComponent(f).path) }
    static func wait(_ secs: Double, _ ok: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(secs)
        while Date() < end { if ok() { return true }; try? await Task.sleep(nanoseconds: 100_000_000) }
        return ok()
    }

    static func start() {
        _ = t0
        let phase = ProcessInfo.processInfo.arguments.last ?? ""
        out["phase"] = phase
        out["doorAtLaunch"] = HomeDoor.isSide ? "side" : "home"
        NotificationCenter.default.addObserver(forName: HomeDoor.switched, object: nil, queue: .main) { _ in
            Task { @MainActor in
                out["switches"] = (out["switches"] as? [String] ?? []) + ["\(now()) \(HomeDoor.isSide ? "side" : "home")"]
                save()
            }
        }
        Task { @MainActor in
            let h = try? await AlcoveAPI.history(limit: 300)
            out["historyAt"] = now(); out["historyCount"] = h?.count ?? -1
            if phase == "cold" { _ = await wait(12) { HomeDoor.isSide } }
            if phase == "back" { _ = await wait(12) { !HomeDoor.isSide } }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            out["door"] = HomeDoor.isSide ? "side" : "home"
            out["checks"] = await checks()
            save()
            if phase == "cut" {
                try? Data().write(to: docs.appendingPathComponent("ready"))
                guard await wait(60, { has("cut") }) else { out["error"] = "没等到掐断"; finish(); return }
                let c = Date()
                async let sent: Bool = {
                    ((try? await AlcoveAPI.send(text: "掐断那一下发的", cid: "cut-send"))?.record) != nil
                }()
                async let img: Bool = { await ImageDiskCache.shared.image(for: AlcoveAPI.attachmentURL("/attachments/b.jpg?x=1")) != nil }()
                _ = await wait(30) { HomeDoor.isSide }
                out["cutToSide"] = (Date().timeIntervalSince(c) * 10).rounded() / 10
                out["door2"] = HomeDoor.isSide ? "side" : "home"
                out["cutSendOK"] = await sent
                out["cutSendSecs"] = (Date().timeIntervalSince(c) * 10).rounded() / 10
                out["cutImageOK"] = await img
                out["checksAfterCut"] = await checks()
            }
            finish()
        }
    }
    static func finish() { out["doorEnd"] = HomeDoor.isSide ? "side" : "home"; out["done"] = true; save() }

    static func checks() async -> [String: Any] {
        var r: [String: Any] = [:]
        r["api"] = ((try? await AlcoveAPI.getRaw("/api/held"))?["held"] as? Int) == 0
        r["house"] = (try? await NativeHouseAPI.object("/api/t")) != nil
        let ck = try? await URLSession.shared.data(from: AlcoveAPI.fullURL("/t/cookie.json"))
        r["cookieShared"] = (ck?.1 as? HTTPURLResponse)?.statusCode ?? -1
        let stored = "https://" + (HomeDoor.home.host ?? "") + (HomeDoor.home.port.map { ":\($0)" } ?? "") + "/t/cookie.json"
        let ab = try? await URLSession.shared.data(from: AlcoveAPI.fullURL(stored))
        r["storedURL"] = (ab?.1 as? HTTPURLResponse)?.statusCode ?? -1
        r["image"] = await ImageDiskCache.shared.image(for: AlcoveAPI.attachmentURL("/attachments/c.jpg?r=\(Int.random(in: 0...999999))")) != nil
        r["upload"] = (try? await AlcoveAPI.upload(data: Data(count: 200_000), filename: "t.jpg", caption: "")) != nil
        var q = URLRequest(url: QipaiAPI.base.appendingPathComponent("cards/api/rooms")); QipaiAPI.addKey(&q)
        if HomeDoor.isSide { r["qipai"] = ((try? await URLSession.shared.data(for: q))?.1 as? HTTPURLResponse)?.statusCode ?? -1 }
        let item = AVPlayerItem(asset: HomeDoor.asset(AlcoveAPI.fullURL("/t/tone.m4a")))
        let player = AVPlayer(playerItem: item)
        r["audio"] = await wait(12) { item.status == .readyToPlay }
        if let e = item.error { r["audioError"] = e.localizedDescription }
        player.pause()
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        web.load(HomeDoor.request(AlcoveAPI.fullURL("/t/page.html")))
        _ = await wait(12) { (web.title ?? "").hasPrefix("sub") }
        r["web"] = web.title ?? ""
        return r
    }
}
