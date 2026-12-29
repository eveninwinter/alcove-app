import Foundation
import AVFoundation
import Network
import UIKit

// MARK: - 1230 #8411/#8417 两扇门
//
// 她：「我只要连 wifi 就变成这样，家里任何地方都这样，切换流量又好了」「修呀我不可能一直用流量」。
// 她家宽带走不到 Cloudflare，老域名那条路就全断。服务器上另开了一扇侧门（alcove-side-door，直接进服务器），App 自己挑：
//  · 老路永远排第一。每连上一个新的网先敲老路，三秒没应、侧门应了，才换侧门；换过去以后这个网里就待在侧门，不来回跳。
//  · 用流量的时候根本不敲、不换，跟以前一模一样。
//  · 换门那一下，卡在老路上还没送出去的请求掐掉，自己从新门再送一遍（见 again）；已经送出去半截的不掐，免得一句话送两遍。
// 全 App 的地址都从 AlcoveAPI.base / fullURL 出，那边问这里现在走哪扇。存东西的钥匙一律用老域名的网址（canon），换门不会丢缓存。
final class HomeDoor {
    static let shared = HomeDoor()

    /// 两个地址都能在 Info.plist 里换：侧门地址是打包时写进去的（scripts/side-door/inject.py，仓库公开，不明写）；
    /// 老路平时没有这一项，只有试包时指到假后台
    static let home = plist("AlcoveHomeDoor") ?? URL(string: "https://alcove.ob-memory.uk")!
    /// 没写进来（自己拿源码打的包）就等于没有侧门：跟老路是同一个，敲门只会得到老路
    static let side = plist("AlcoveSideDoor") ?? home
    private static func plist(_ k: String) -> URL? {
        guard let s = Bundle.main.object(forInfoDictionaryKey: k) as? String, s.hasPrefix("https://") else { return nil }
        return URL(string: s)
    }
    /// 换了门（主线程发）
    static let switched = Notification.Name("alcoveHomeDoorSwitched")

    private static let key = "alcoveHomeDoorSide"
    private static let lock = NSLock()
    private static var sideNow = UserDefaults.standard.bool(forKey: key)
    static var isSide: Bool { lock.lock(); defer { lock.unlock() }; return sideNow }
    static var now: URL { isSide ? side : home }

    // MARK: 网址

    private static func same(_ u: URL, _ door: URL) -> Bool { u.host == door.host && u.port == door.port }

    private static func move(_ u: URL, to door: URL) -> URL {
        guard var c = URLComponents(url: u, resolvingAgainstBaseURL: true) else { return u }
        c.scheme = door.scheme; c.host = door.host; c.port = door.port
        return c.url ?? u
    }

    static func isOurs(_ u: URL) -> Bool { same(u, home) || same(u, side) }
    /// 不管这个网址是哪扇门时写下的，换成现在该走的那扇；别人家的网址原样
    static func route(_ u: URL) -> URL {
        let door = now
        return isOurs(u) && !same(u, door) ? move(u, to: door) : u
    }
    /// 存东西认的那个网址：一律老域名
    static func canon(_ u: URL) -> URL { same(u, side) ? move(u, to: home) : u }
    /// 换好门、带好钥匙的请求（网页、图片这些不走 AlcoveAPI.session 的用）
    static func request(_ u: URL) -> URLRequest {
        let to = route(u)
        var r = URLRequest(url: to)
        if isOurs(to), !AlcoveAPI.appKey.isEmpty { r.setValue(AlcoveAPI.appKey, forHTTPHeaderField: "X-Alcove-Key") }
        return r
    }

    /// 语音、音乐、共影用的播放器。侧门是个光地址，系统播放器不往光地址带 cookie（模拟器里试出来的，不带就是 401 放不出声），
    /// 得把钥匙写在请求头里交给它；老域名、别人家的地址照旧
    static func asset(_ u: URL) -> AVURLAsset {
        let to = route(u)
        guard same(to, side), !AlcoveAPI.appKey.isEmpty else { return AVURLAsset(url: to) }
        return AVURLAsset(url: to, options: ["AVURLAssetHTTPHeaderFieldsKey": ["X-Alcove-Key": AlcoveAPI.appKey]])
    }

    /// 这个头的意思是：重送一遍也不会变成两条（后台按 cid 认得出是同一句），换门时可以放心掐掉重来
    static let safeTwice = "X-Alcove-Again"

    /// 一次请求：三秒半还没回就去看看门；正赶上换门被掐掉的，从新门再送一遍（被掐的都是还没送出去的，或者重送不会重复的）
    static func again<T>(_ work: () async throws -> T) async throws -> T {
        let was = isSide
        let watch = Task {
            try await Task.sleep(nanoseconds: 3_500_000_000)
            HomeDoor.shared.check("等久了没回")
        }
        defer { watch.cancel() }
        do {
            return try await work()
        } catch {
            guard !Task.isCancelled, isSide != was, (error as? URLError)?.code == .cancelled else { throw error }
            return try await work()
        }
    }

    // MARK: 看网、敲门（下面这些只在 q 上碰）

    private let q = DispatchQueue(label: "alcove.homedoor")
    private let monitor = NWPathMonitor()
    private var started = false
    private var lastPath = ""
    private var online = false
    private var cellular = false
    private var network = 0            // 换一次网加一，敲门敲到一半换了网，那次结果作废
    private var knocking = false
    private var knockAgain = false
    private var lastKnock = Date.distantPast

    func start() {
        q.async { [self] in
            guard !started else { return }
            started = true
            monitor.pathUpdateHandler = { [weak self] p in self?.pathChanged(p) }
            monitor.start(queue: q)
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                               object: nil, queue: nil) { [weak self] _ in self?.check("回前台") }
    }

    private func pathChanged(_ p: NWPath) {
        let sig = "\(p.status)|\(p.availableInterfaces.map { "\($0.type)\($0.index)" })|\(p.gateways.map { "\($0)" })"
        guard sig != lastPath else { return }
        lastPath = sig
        network += 1
        online = p.status == .satisfied
        cellular = p.usesInterfaceType(.cellular) && !p.usesInterfaceType(.wifi) && !p.usesInterfaceType(.wiredEthernet)
        guard online else { return }
        if cellular { set(false, "流量") } else { knock(full: true, "连上新的网") }
    }

    func check(_ why: String) {
        q.async { [self] in
            guard online, !cellular, Date().timeIntervalSince(lastKnock) > 15 else { return }
            knock(full: !Self.isSide, why)
        }
    }

    /// full：老路侧门都敲，老路优先。不 full（已经在侧门）：侧门还应就待着，不应了再都敲一遍
    private func knock(full: Bool, _ why: String) {
        if knocking { knockAgain = true; return }
        knocking = true
        lastKnock = Date()
        let mine = network
        Task {
            var pick: Bool? = nil
            if !full, await Self.answers(Self.side) { pick = true } else { pick = await Self.choose() }
            q.async { [self] in
                knocking = false
                let redo = knockAgain
                knockAgain = false
                if mine == network {
                    if let pick { set(pick, why) }
                } else if redo, online, !cellular {
                    knock(full: true, why)
                }
            }
        }
    }

    private enum Heard { case home(Bool), side(Bool), time }

    /// true 走侧门，false 走老路，nil 两扇都没应（维持原样）
    private static func choose() async -> Bool? {
        await withTaskGroup(of: Heard.self) { g -> Bool? in
            g.addTask { .home(await answers(home)) }
            g.addTask {
                try? await Task.sleep(nanoseconds: 800_000_000)
                return .side(await answers(side))
            }
            g.addTask {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                return .time
            }
            var homeDead = false, timeUp = false
            var sideOK: Bool?
            for await h in g {
                switch h {
                case .home(true): g.cancelAll(); return false
                case .home(false): homeDead = true
                case .side(let ok): sideOK = ok
                case .time: timeUp = true
                }
                if sideOK == true, homeDead || timeUp { g.cancelAll(); return true }
                if homeDead, sideOK == false { g.cancelAll(); return nil }
            }
            return nil
        }
    }

    /// 真要到一句家里的回话才算应门（酒店登录页那种随便回个 200 的不算）
    private static func answers(_ door: URL) async -> Bool {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        cfg.timeoutIntervalForRequest = 7
        cfg.timeoutIntervalForResource = 7
        let s = URLSession(configuration: cfg)
        defer { s.invalidateAndCancel() }
        var r = URLRequest(url: door.appendingPathComponent("api/held"))
        r.cachePolicy = .reloadIgnoringLocalCacheData
        r.setValue(AlcoveAPI.appKey, forHTTPHeaderField: "X-Alcove-Key")
        guard let (data, resp) = try? await s.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return obj["held"] != nil
    }

    private func set(_ toSide: Bool, _ why: String) {
        Self.lock.lock()
        let changed = Self.sideNow != toSide
        Self.sideNow = toSide
        Self.lock.unlock()
        guard changed else { return }
        UserDefaults.standard.set(toSide, forKey: Self.key)
        AlcoveAPI.installKeyCookie()
        let old = toSide ? Self.home : Self.side
        for s in [AlcoveAPI.session, URLSession.shared] {
            s.getAllTasks { tasks in
                for t in tasks {
                    guard let u = t.originalRequest?.url, Self.same(u, old) else { continue }
                    let stream = u.path == "/stream/live" || u.path.hasSuffix("/events")   // 一直开着的那种，得到新门重开
                    let unsent = t.countOfBytesSent == 0 || t.originalRequest?.value(forHTTPHeaderField: Self.safeTwice) != nil
                    if stream || (unsent && t.countOfBytesReceived == 0) { t.cancel() }
                }
            }
        }
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.switched, object: nil) }
        AppDiag.event("door", ["side": toSide, "why": why])
    }
}
