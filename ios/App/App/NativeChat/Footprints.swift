import SwiftUI
import MapKit
import CoreLocation
import Network
import PhotosUI
import UIKit

// MARK: - 1206 #7016–7029 足迹 · 纸条 · 游记 · 离线补发
//
// 她上山巡查没网。她要的：
//  · 足迹：自己按开始、走完再按一下，形成路线轨迹图。没网也照样记（定位靠卫星，不靠网），全存手机里，有网自动传。
//  · 纸条：走到哪都能在当下这个点留一张，带经纬度、海拔、地名（地名要网，有网再补），能拍照/放图，能投到主聊天。
//  · 游记：左右翻的一叠卡。
//  · 主聊天离线补发（#7028–7029）：没网时发的话和投的卡先在聊天页按写下的时间显示，气泡下面挂「离线ing」，
//    有网了一批补发、只叫他回一次；她没网那段时间他说的话，收到时也挂「离线ing」（后端 /chat/offline-window 盖章）。
//    递给他的那份每句前面带「（她12:00没网的时候写的）」（后端 /chat/send 的 offline_items）。
// 效果图她点的是第一版：/root/workroom/trip-track-1206/mock.html（attachments/trip-track-mock-1206.jpg）。
// 后端：alcove-independent/trip_api.py（tracks 表、notes 补列、/api/trip/track·tracks·footnote·journals），
//       alcove-backend/server.py（/chat/send offline_items、/chat/offline-window、FOOTPRINT_CARD / FOOTNOTE_CARD 推送）。

// MARK: 颜色、字

enum FPInk {
    static let ink = Color(red: 0x2A/255, green: 0x2A/255, blue: 0x2E/255)
    static let txt = Color(red: 0x3E/255, green: 0x40/255, blue: 0x48/255)
    static let sub = Color(red: 0x9A/255, green: 0x9E/255, blue: 0xA8/255)
    static let hint = Color(red: 0x7D/255, green: 0x81/255, blue: 0x8C/255)
    static let red = Color(red: 0xA0/255, green: 0x14/255, blue: 0x1E/255)
    static let paper = Color(red: 0xF2/255, green: 0xF3/255, blue: 0xF2/255)
    static let line = Color(red: 150/255, green: 154/255, blue: 164/255).opacity(0.42)
    static let grid = Color(red: 150/255, green: 154/255, blue: 164/255).opacity(0.22)

    static func corm(_ s: CGFloat) -> Font { .custom("CormorantGaramond-Medium", size: s) }
    static func ital(_ s: CGFloat) -> Font { .custom("CormorantGaramondItalic-MediumItalic", size: s) }
    static func pin(_ s: CGFloat) -> Font { .custom("PinyonScript-Regular", size: s) }
    static func serif(_ s: CGFloat) -> Font { WindowFont.swiftUI(s) }
}

/// 浮在纸上的那种半透白：毛玻璃 + 白描边 + 很淡的影
private struct FPGlass: ViewModifier {
    var radius: CGFloat
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(.ultraThinMaterial))
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.white.opacity(0.55)))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Color.white.opacity(0.9), lineWidth: 1))
            .shadow(color: Color(red: 60/255, green: 64/255, blue: 74/255).opacity(0.10), radius: 9, y: 6)
    }
}

extension View {
    fileprivate func fpGlass(_ r: CGFloat) -> some View { modifier(FPGlass(radius: r)) }
    /// 足迹这几页只有浅色一套，不跟全屋黑夜走（毛玻璃、状态栏、弹出页都锁浅色）
    fileprivate func fpLight() -> some View { environment(\.colorScheme, .light).preferredColorScheme(.light) }
}

/// 两头淡出的发丝线
private struct FPHair: View {
    var body: some View {
        LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: FPInk.line, location: 0.18),
                               .init(color: FPInk.line, location: 0.82), .init(color: .clear, location: 1)],
                       startPoint: .leading, endPoint: .trailing).frame(height: 1)
    }
}

// MARK: - 时间（跟后台一样一律北京时间、带毫秒，聊天记录按字符串排序）

enum FPTime {
    static let bj = TimeZone(identifier: "Asia/Shanghai")!
    private static let isoF: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = bj
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX"; return f
    }()
    private static let hmF: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = bj; f.dateFormat = "HH:mm"; return f
    }()
    private static let mdF: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = bj; f.dateFormat = "MM·dd"; return f
    }()
    static func stamp(_ d: Date) -> String { isoF.string(from: d) }
    static func parse(_ s: String) -> Date? {
        ISO8601DateFormatter.alcoveFrac.date(from: s) ?? ISO8601DateFormatter.alcove.date(from: s)
    }
    static func hm(_ d: Date) -> String { hmF.string(from: d) }
    static func md(_ d: Date) -> String { mdF.string(from: d) }
    static func clock(_ secs: Double) -> String {
        let s = max(0, Int(secs)); return String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60)
    }
    static func span(_ secs: Double) -> String {
        let s = max(0, Int(secs)); return s >= 3600 ? String(format: "%d:%02d", s / 3600, s % 3600 / 60) : "\(s / 60)′"
    }
    static func km(_ m: Double) -> String { String(format: "%.2f", m / 1000) }
}

// MARK: - 存手机里

enum FPDisk {
    static let dir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let d = base.appendingPathComponent("footprints", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    static func load<T: Decodable>(_ name: String, _ t: T.Type) -> T? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(t, from: data)
    }
    static func save<T: Encodable>(_ v: T, _ name: String) {
        guard let data = try? JSONEncoder().encode(v) else { return }
        try? data.write(to: dir.appendingPathComponent(name), options: .atomic)
    }
    static func photoURL(_ file: String) -> URL { dir.appendingPathComponent(file) }
}

/// 1229 她：「我不希望没网的时候变成这样，家里所有东西我都点不了」——聊天页以前只等服务器，没网就一直转圈，
/// 顶栏、打字框、侧栏全挂在聊天列表上，一起出不来。这里给每间房在手机里留一份最近 300 条（服务器原样的记录），
/// 开门两秒还没拿到就先摆这份。拉整页时整份换，轮询来新的并进去，删 / 重来 / 编辑 / 终端回退跟着一起拿掉。
enum ChatShelf {
    private static let q = DispatchQueue(label: "alcove.chatshelf", qos: .userInitiated)
    private static let keep = 300
    private static let dir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var d = base.appendingPathComponent("chat-shelf", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? d.setResourceValues(v)
        return d
    }()

    private static func file(_ room: String) -> URL { dir.appendingPathComponent(room + ".json") }
    private static func key(_ r: [String: Any]) -> String {
        (r["role"] as? String ?? "") + "\u{1f}" + (r["ts"] as? String ?? "")
    }
    private static func read(_ room: String) -> [[String: Any]] {
        guard let data = try? Data(contentsOf: file(room)),
              let obj = try? JSONSerialization.jsonObject(with: data) else { return [] }
        return obj as? [[String: Any]] ?? []
    }
    private static func write(_ recs: [[String: Any]], _ room: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: Array(recs.suffix(keep))) else { return }
        try? data.write(to: file(room), options: .atomic)
    }

    static func replace(_ recs: [[String: Any]], room: String) {
        q.async { write(recs, room) }
    }

    /// 同时间 + 同角色就是同一条，换成新的；一条都没变就不写盘（刚放行的会被轮询重复送）
    static func merge(_ recs: [[String: Any]], room: String) {
        q.async {
            var all = read(room)
            guard !all.isEmpty else { return }   // 还没存过整页，别只存几条冒充整页
            var changed = false
            for r in recs {
                if let i = all.lastIndex(where: { key($0) == key(r) }) {
                    if !(all[i] as NSDictionary).isEqual(to: r) { all[i] = r; changed = true }
                } else {
                    let ts = r["ts"] as? String ?? ""
                    let at = all.lastIndex(where: { ($0["ts"] as? String ?? "") <= ts }).map { $0 + 1 } ?? 0
                    all.insert(r, at: at)
                    changed = true
                }
            }
            if changed { write(all, room) }
        }
    }

    /// textOnly：带图、带思绪的那种删只清正文，壳留着（跟聊天页一样）
    static func drop(_ gone: [(role: String, ts: String)], room: String, textOnly: Bool = false) {
        let keys = Set(gone.map { $0.role + "\u{1f}" + $0.ts })
        guard !keys.isEmpty else { return }
        q.async {
            var all = read(room)
            guard all.contains(where: { keys.contains(key($0)) }) else { return }
            if textOnly {
                for i in all.indices where keys.contains(key(all[i])) { all[i]["text"] = "" }
            } else {
                all.removeAll { keys.contains(key($0)) }
            }
            write(all, room)
        }
    }

    static func load(room: String) async -> [ChatMessage] {
        await withCheckedContinuation { c in
            q.async { c.resume(returning: read(room).compactMap { ChatMessage(json: $0) }) }
        }
    }
}

// MARK: - 有没有网

@MainActor
final class NetWatch: ObservableObject {
    static let shared = NetWatch()
    @Published private(set) var online = true
    private let monitor = NWPathMonitor()
    private var checking = false
    private let sinceKey = "alcove.offlineSince"

    /// 她断网的那一刻（存起来，App 被系统收掉再开也记得）。有网并且跟服务器对上了才清
    var offlineSince: Date? {
        get { let v = UserDefaults.standard.double(forKey: sinceKey); return v > 0 ? Date(timeIntervalSince1970: v) : nil }
        set { UserDefaults.standard.set(newValue?.timeIntervalSince1970 ?? 0, forKey: sinceKey) }
    }

    private init() {
        monitor.pathUpdateHandler = { path in
            let ok = path.status == .satisfied
            Task { @MainActor in
                if ok { await NetWatch.shared.confirmBack() } else { NetWatch.shared.markOffline() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "alcove.netwatch"))
        // 山上那种「显示有信号、其实连不上」：路子说通了也不算，跟服务器真对上才算回来。
        // 还欠着东西（断网段没报、补发没发完）就半分钟再敲一次门
        Task { @MainActor in
            while true {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                if NetWatch.shared.offlineSince != nil || !OfflineOutbox.shared.items.isEmpty || FootprintStore.shared.hasUnsynced {
                    await NetWatch.shared.confirmBack()
                }
            }
        }
    }

    func touch() {}

    func markOffline() {
        online = false
        if offlineSince == nil { offlineSince = Date() }
    }

    nonisolated static func isNetError(_ e: Error) -> Bool {
        guard let u = e as? URLError else { return false }
        let codes: [URLError.Code] = [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost,
                                      .cannotFindHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff,
                                      .secureConnectionFailed, .callIsActive]
        return codes.contains(u.code)
    }

    private var fails = 0
    /// 卡一下不算断网：系统说没网就当场算；别的（超时、连不上）连着两回才算
    func noteFailure(_ e: Error) {
        guard Self.isNetError(e) else { return }
        HomeDoor.shared.check("请求没通")   // 1230 说不定是这扇门不通，换另一扇试试
        if (e as? URLError)?.code == .notConnectedToInternet || (e as? URLError)?.code == .dataNotAllowed { markOffline(); return }
        fails += 1
        if fails >= 2 { markOffline() }
    }

    /// 跟服务器真对上了：报断网那一段（他那段话盖「离线ing」）→ 补发攒着的 → 传没传的路线和纸条
    func confirmBack() async {
        guard !checking else { return }
        checking = true; defer { checking = false }
        do { _ = try await AlcoveAPI.getRaw("/api/held") } catch { noteFailure(error); return }
        online = true
        fails = 0
        if let since = offlineSince {
            // 断了不到一分半的（电梯里、换基站）不算，他那几句不盖「离线ing」
            if Date().timeIntervalSince(since) < 90 {
                offlineSince = nil
            } else {
                let body: [String: Any] = ["from": FPTime.stamp(since), "to": FPTime.stamp(Date())]
                if (try? await AlcoveAPI.postRaw("/api/chat-offline-window", body: body)) != nil { offlineSince = nil }
            }
        }
        await FootprintStore.shared.syncAll()
        await OfflineOutbox.shared.flush()
    }
}

// MARK: - 攒着等有网补发的（她的话、纸条卡、路线卡）

struct OutboxItem: Codable, Identifiable, Equatable {
    var id: String
    var kind: String        // text / footnote / footprint
    var text: String        // text：原话；卡片：本地先画的那张（照片是手机里的文件）
    var ts: String          // 她写下的那一刻（北京时间），补发后就排在这个时间
    var ref: String         // 卡片：纸条 / 路线在手机里的编号
    var offline: Bool       // 写下时没网＝挂「离线ing」、递给他时带「没网的时候写的」
}

@MainActor
final class OfflineOutbox: ObservableObject {
    static let shared = OfflineOutbox()
    @Published private(set) var items: [OutboxItem] = []
    private var flushing = false
    /// 聊天页挂上来：排进来时在聊天页先画一条，补发成功拿服务器那条换掉本地那条
    var onQueued: ((OutboxItem) -> Void)?
    var onFlushed: (([[String: Any]], [OutboxItem]) -> Void)?

    private init() { items = FPDisk.load("outbox.json", [OutboxItem].self) ?? [] }
    private func save() { FPDisk.save(items, "outbox.json") }

    func add(_ it: OutboxItem) {
        items.append(it); save()
        onQueued?(it)
        Task { await NetWatch.shared.confirmBack() }
    }

    /// 按写下的顺序一批发出去：后台每句按原来的时间落库、只叫他回一次。
    /// 卡片要先把纸条 / 路线传上去拿到正式那张；传不上去就停在那一条，后面的等下次（顺序不乱）
    func flush() async {
        guard !flushing, !items.isEmpty else { return }
        flushing = true; defer { flushing = false }
        var batch: [[String: Any]] = []
        var sent: [OutboxItem] = []
        var marks: [(String, Int)] = []
        loop: for it in items.sorted(by: { $0.ts < $1.ts }) {
            switch it.kind {
            case "footnote":
                guard let r = await FootprintStore.shared.uploadNote(it.ref) else { break loop }
                batch.append(["text": r.0, "ts": it.ts, "offline": it.offline]); marks.append(("note", r.1))
            case "footprint":
                guard let r = await FootprintStore.shared.uploadTrack(it.ref) else { break loop }
                batch.append(["text": r.0, "ts": it.ts, "offline": it.offline]); marks.append(("track", r.1))
            default:
                batch.append(["text": it.text, "ts": it.ts, "offline": it.offline, "cid": it.id])   // 1228 #8335 同一句话同一个号
            }
            sent.append(it)
        }
        guard !batch.isEmpty else { return }
        do {
            let obj = try await AlcoveAPI.postRaw("/api/send", body: ["text": "", "offline_items": batch])
            guard (obj["ok"] as? Bool) == true else { return }
            let ids = Set(sent.map(\.id))
            items.removeAll { ids.contains($0.id) }
            save()
            for (k, id) in marks {
                if k == "note" { _ = try? await AlcoveAPI.postRaw("/api/trip/footnote/posted", body: ["id": id]) }
                else { _ = try? await AlcoveAPI.postRaw("/api/trip/track", body: ["op": "posted", "id": id]) }
            }
            onFlushed?(obj["records"] as? [[String: Any]] ?? [], sent)
        } catch {
            NetWatch.shared.noteFailure(error)
        }
    }

    /// 聊天页刷新整页时，还没发出去的这几条挂回去（不然一刷新就没了）
    func localMessages() -> [ChatMessage] {
        items.compactMap { (it: OutboxItem) -> ChatMessage? in
            guard var m = ChatMessage(json: ["ts": it.ts, "role": "user", "text": it.text, "source": "alcove", "offline": it.offline ? 1 : 0]) else { return nil }
            m.pending = true
            return m
        }
    }
}

// MARK: - 记录：点、一趟、纸条

struct FPPoint: Codable, Equatable {
    var lat: Double, lon: Double, alt: Double?, t: Double, acc: Double
    var coord: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
}

struct FPTrack: Codable, Identifiable, Equatable {
    var cid: String
    var started: Date
    var ended: Date?
    var points: [FPPoint] = []
    var serverID: Int?
    var place: String = ""
    var card: String?
    var id: String { cid }

    var secs: Double { (ended ?? Date()).timeIntervalSince(started) }
    var dist: Double {
        guard points.count > 1 else { return 0 }
        var d = 0.0
        for i in 1..<points.count {
            d += CLLocation(latitude: points[i - 1].lat, longitude: points[i - 1].lon)
                .distance(from: CLLocation(latitude: points[i].lat, longitude: points[i].lon))
        }
        return d
    }
    /// 海拔抖得厉害：攒够 3 米才算爬了一段（跟后台算法一样）
    var climb: Double {
        var c = 0.0; var last: Double?
        for a in points.compactMap(\.alt) {
            guard let l = last else { last = a; continue }
            if a - l >= 3 { c += a - l; last = a } else if l - a >= 3 { last = a }
        }
        return c
    }
}

struct FPNote: Codable, Identifiable, Equatable {
    var cid: String
    var trackCid: String
    var at: Date
    var lat: Double?
    var lon: Double?
    var alt: Double?
    var text: String
    var photoFile: String?
    var photoRel: String?
    var serverID: Int?
    var place: String = ""
    var card: String?
    var id: String { cid }
}

// MARK: - 后台给的（列表 / 详情 / 游记）

struct FPRemoteNote: Identifiable, Equatable {
    var id: Int; var text: String; var photo: String; var lat: Double?; var lon: Double?; var alt: Double?; var place: String; var created: String
    init(_ j: [String: Any]) {
        id = (j["id"] as? NSNumber)?.intValue ?? 0
        text = j["text"] as? String ?? ""; photo = j["photo"] as? String ?? ""
        lat = (j["lat"] as? NSNumber)?.doubleValue; lon = (j["lon"] as? NSNumber)?.doubleValue
        alt = (j["alt"] as? NSNumber)?.doubleValue
        place = j["place"] as? String ?? ""; created = j["created"] as? String ?? ""
    }
}

struct FPRemoteTrack: Identifiable, Equatable {
    var id: Int; var cid: String; var title: String; var place: String; var started: String; var ended: String
    var secs: Double; var dist: Double; var climb: Double; var line: [CLLocationCoordinate2D]
    var alts: [(Double, Double)] = []   // (时间, 海拔)
    var notes: [FPRemoteNote]
    init(_ j: [String: Any]) {
        id = (j["id"] as? NSNumber)?.intValue ?? 0
        cid = j["client_id"] as? String ?? ""; title = j["title"] as? String ?? ""; place = j["place"] as? String ?? ""
        started = j["started"] as? String ?? ""; ended = j["ended"] as? String ?? ""
        secs = (j["secs"] as? NSNumber)?.doubleValue ?? 0; dist = (j["dist"] as? NSNumber)?.doubleValue ?? 0
        climb = (j["climb"] as? NSNumber)?.doubleValue ?? 0
        line = (j["line"] as? [[Any]] ?? []).compactMap { (p: [Any]) -> CLLocationCoordinate2D? in
            guard p.count >= 2, let a = (p[0] as? NSNumber)?.doubleValue, let b = (p[1] as? NSNumber)?.doubleValue else { return nil }
            return CLLocationCoordinate2D(latitude: a, longitude: b)
        }
        alts = (j["alts"] as? [[Any]] ?? []).compactMap { (p: [Any]) -> (Double, Double)? in
            guard p.count >= 2, let a = (p[0] as? NSNumber)?.doubleValue, let b = (p[1] as? NSNumber)?.doubleValue else { return nil }
            return (a, b)
        }
        notes = (j["notes"] as? [[String: Any]] ?? []).map(FPRemoteNote.init)
    }
    static func == (a: FPRemoteTrack, b: FPRemoteTrack) -> Bool { a.id == b.id && a.line.count == b.line.count && a.notes == b.notes }
    var startDate: Date? { FPTime.parse(started) }
    var name: String { title.isEmpty ? (place.isEmpty ? "走了一趟" : place) : title }
}

struct FPJournal: Identifiable, Equatable {
    var id: Int; var title: String; var place: String; var body: String; var photos: [String]; var created: String
    var track: FPRemoteTrack?
    init(_ j: [String: Any]) {
        id = (j["id"] as? NSNumber)?.intValue ?? 0
        title = j["title"] as? String ?? ""; place = j["place"] as? String ?? ""; body = j["body"] as? String ?? ""
        photos = j["photos"] as? [String] ?? []; created = j["created"] as? String ?? ""
        track = (j["track"] as? [String: Any]).map(FPRemoteTrack.init)
    }
}

enum FPImage {
    /// 手机里的（file:// 或者 footprints 目录下的文件名）还是服务器上的（trip/up/…）
    static func url(_ raw: String) -> URL? {
        if raw.isEmpty { return nil }
        if raw.hasPrefix("file://") { return URL(string: raw) }
        return AlcoveAPI.fullURL(raw.hasPrefix("/") ? raw : "/" + raw)
    }
}

// MARK: - 记录器（跟 SensorReporter 分开：她按开始才开，按结束就停；最准、不节流、后台照记）

@MainActor
final class FootprintStore: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = FootprintStore()

    @Published private(set) var recording: FPTrack?
    @Published private(set) var finished: [FPTrack] = []     // 走完了、还没传上去的
    @Published private(set) var notes: [FPNote] = []         // 还没传上去的纸条
    @Published private(set) var here: CLLocation?
    @Published var remote: [FPRemoteTrack] = []
    @Published var journals: [FPJournal] = []

    private let lm = CLLocationManager()
    private var lastSave = Date.distantPast
    private var syncing = false

    var hasUnsynced: Bool { !finished.isEmpty || notes.contains { $0.serverID == nil } }

    private override init() {
        super.init()
        lm.delegate = self
        lm.desiredAccuracy = kCLLocationAccuracyBest
        lm.activityType = .fitness
        lm.distanceFilter = 4
        recording = FPDisk.load("recording.json", FPTrack.self)
        finished = FPDisk.load("finished.json", [FPTrack].self) ?? []
        notes = FPDisk.load("notes.json", [FPNote].self) ?? []
        if recording != nil { beginUpdates() }    // 录到一半 App 被系统收掉了，再开接着录
    }

    func touch() { if here == nil { lm.requestLocation() } }

    private func beginUpdates() {
        lm.allowsBackgroundLocationUpdates = true
        lm.pausesLocationUpdatesAutomatically = false
        lm.showsBackgroundLocationIndicator = true
        lm.startUpdatingLocation()
    }

    func start() {
        guard recording == nil else { return }
        let st = lm.authorizationStatus
        if st == .notDetermined { lm.requestAlwaysAuthorization() }
        recording = FPTrack(cid: "fp-" + UUID().uuidString.prefix(12).lowercased(), started: Date())
        if let h = here, Date().timeIntervalSince(h.timestamp) < 60 { append(h) }
        FPDisk.save(recording, "recording.json")
        beginUpdates()
    }

    func stop() -> FPTrack? {
        guard var t = recording else { return nil }
        lm.stopUpdatingLocation()
        t.ended = Date()
        recording = nil
        try? FileManager.default.removeItem(at: FPDisk.dir.appendingPathComponent("recording.json"))
        guard t.points.count >= 2 else { return nil }      // 原地没动，不留
        finished.append(t)
        FPDisk.save(finished, "finished.json")
        Task { await NetWatch.shared.confirmBack() }
        return t
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            for loc in locations { self.take(loc) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}

    private func take(_ loc: CLLocation) {
        guard loc.horizontalAccuracy >= 0 else { return }
        if here == nil || loc.horizontalAccuracy <= 65 || Date().timeIntervalSince(here!.timestamp) > 60 { here = loc }
        guard recording != nil, loc.horizontalAccuracy <= 50, Date().timeIntervalSince(loc.timestamp) < 30 else { return }
        append(loc)
    }

    private func append(_ loc: CLLocation) {
        guard var t = recording else { return }
        if let last = t.points.last,
           CLLocation(latitude: last.lat, longitude: last.lon).distance(from: loc) < max(3, loc.horizontalAccuracy * 0.4) { return }
        t.points.append(FPPoint(lat: loc.coordinate.latitude, lon: loc.coordinate.longitude,
                                alt: Barometer.shared.heightAt(loc),
                                t: loc.timestamp.timeIntervalSince1970, acc: loc.horizontalAccuracy))
        recording = t
        if Date().timeIntervalSince(lastSave) > 15 { lastSave = Date(); FPDisk.save(t, "recording.json") }
    }

    // ── 纸条：当下这个点，没网也能留
    func addNote(text: String, image: UIImage?, toChat: Bool) {
        let at = Date()
        let loc = here
        var n = FPNote(cid: "fn-" + UUID().uuidString.prefix(12).lowercased(), trackCid: recording?.cid ?? "", at: at,
                       lat: loc?.coordinate.latitude, lon: loc?.coordinate.longitude,
                       alt: Barometer.shared.heightAt(loc),
                       text: text.trimmingCharacters(in: .whitespacesAndNewlines))
        if let img = image, let data = Self.shrink(img) {
            let file = n.cid + ".jpg"
            try? data.write(to: FPDisk.photoURL(file), options: .atomic)
            n.photoFile = file
        }
        notes.append(n)
        FPDisk.save(notes, "notes.json")
        if toChat {
            OfflineOutbox.shared.add(OutboxItem(id: UUID().uuidString, kind: "footnote", text: Self.localNoteCard(n),
                                                ts: FPTime.stamp(at), ref: n.cid, offline: !NetWatch.shared.online))
        } else {
            Task { await NetWatch.shared.confirmBack() }
        }
    }

    /// 走完以后点「投到主聊天」
    func postTrack(cid: String, card: String) {
        OfflineOutbox.shared.add(OutboxItem(id: UUID().uuidString, kind: "footprint", text: card,
                                            ts: FPTime.stamp(Date()), ref: cid, offline: !NetWatch.shared.online))
    }

    static func shrink(_ img: UIImage) -> Data? {
        let k = min(1, 1600 / max(img.size.width, img.size.height))
        let size = CGSize(width: img.size.width * k, height: img.size.height * k)
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        return UIGraphicsImageRenderer(size: size, format: fmt).image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
            .jpegData(compressionQuality: 0.82)
    }

    /// 没网时聊天页先画的那张（照片用手机里的文件）；有网补发后换成后台拼的正式那张
    static func localNoteCard(_ n: FPNote) -> String {
        var card: [String: Any] = ["id": 0, "note": n.text, "place": n.place, "ts": FPTime.stamp(n.at), "track_cid": n.trackCid, "text": ""]
        if let la = n.lat, let lo = n.lon { card["lat"] = la; card["lon"] = lo }
        if let a = n.alt { card["alt"] = a }
        card["photo"] = n.photoFile.map { FPDisk.photoURL($0).absoluteString } ?? ""
        let data = (try? JSONSerialization.data(withJSONObject: card, options: [.withoutEscapingSlashes])) ?? Data()
        return "[FOOTNOTE_CARD]" + (String(data: data, encoding: .utf8) ?? "{}") + "[/FOOTNOTE_CARD]"
    }

    static func localTrackCard(_ t: FPTrack) -> String {
        let step = max(1, t.points.count / 60)
        let line = stride(from: 0, to: t.points.count, by: step).map { [t.points[$0].lat, t.points[$0].lon] }
        let card: [String: Any] = ["id": t.serverID ?? 0, "title": "", "place": t.place, "started": FPTime.stamp(t.started),
                                   "ended": FPTime.stamp(t.ended ?? Date()), "secs": t.secs, "dist": t.dist, "climb": t.climb,
                                   "line": line, "notes": 0, "text": ""]
        let data = (try? JSONSerialization.data(withJSONObject: card, options: [.withoutEscapingSlashes])) ?? Data()
        return "[FOOTPRINT_CARD]" + (String(data: data, encoding: .utf8) ?? "{}") + "[/FOOTPRINT_CARD]"
    }

    // ── 传
    func syncAll() async {
        guard !syncing else { return }
        syncing = true; defer { syncing = false }
        for t in finished where t.serverID == nil { _ = await uploadTrack(t.cid) }
        for n in notes where n.serverID == nil { _ = await uploadNote(n.cid) }
        // 传上去的路线留一天当缓存（详情页没网也能看），旧的清掉
        let cut = Date().addingTimeInterval(-86400)
        finished.removeAll { $0.serverID != nil && ($0.ended ?? $0.started) < cut }
        FPDisk.save(finished, "finished.json")
        notes.removeAll { $0.serverID != nil && $0.at < cut }
        FPDisk.save(notes, "notes.json")
        await loadRemote()
    }

    /// 传一趟路线；已经传过就直接给那张卡
    func uploadTrack(_ cid: String) async -> (String, Int)? {
        guard let i = finished.firstIndex(where: { $0.cid == cid }) else { return nil }
        let t = finished[i]
        if let id = t.serverID, let card = t.card { return (card, id) }
        let pts: [[Any]] = t.points.map { (p: FPPoint) -> [Any] in
            let alt: Any = p.alt.map { $0 as Any } ?? NSNull()
            return [p.lat, p.lon, alt, p.t]
        }
        let body: [String: Any] = ["op": "save", "client_id": t.cid, "started": FPTime.stamp(t.started),
                                   "ended": FPTime.stamp(t.ended ?? Date()), "points": pts]
        do {
            let j = try await AlcoveAPI.postRaw("/api/trip/track", body: body)
            guard let id = (j["id"] as? NSNumber)?.intValue, let card = j["card"] as? String,
                  let k = finished.firstIndex(where: { $0.cid == cid }) else { return nil }
            finished[k].serverID = id; finished[k].card = card; finished[k].place = j["place"] as? String ?? ""
            FPDisk.save(finished, "finished.json")
            return (card, id)
        } catch { NetWatch.shared.noteFailure(error); return nil }
    }

    /// 传一张纸条（先传照片）；已经传过就直接给那张卡
    func uploadNote(_ cid: String) async -> (String, Int)? {
        guard let i = notes.firstIndex(where: { $0.cid == cid }) else { return nil }
        var n = notes[i]
        if let id = n.serverID, let card = n.card { return (card, id) }
        do {
            if let file = n.photoFile, n.photoRel == nil, let data = try? Data(contentsOf: FPDisk.photoURL(file)) {
                var req = URLRequest(url: AlcoveAPI.fullURL("/api/trip/upload?id=0&kind=note&ext=jpg"))
                req.httpMethod = "POST"
                req.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
                req.httpBody = data
                let (res, _) = try await AlcoveAPI.session.data(for: req)
                guard let j = try JSONSerialization.jsonObject(with: res) as? [String: Any], let rel = j["path"] as? String else { return nil }
                n.photoRel = rel
                if let k = notes.firstIndex(where: { $0.cid == cid }) { notes[k].photoRel = rel; FPDisk.save(notes, "notes.json") }
            }
            var body: [String: Any] = ["client_id": n.cid, "track_cid": n.trackCid, "text": n.text, "photo": n.photoRel ?? "",
                                       "at": FPTime.stamp(n.at)]
            if let la = n.lat, let lo = n.lon { body["lat"] = la; body["lon"] = lo }
            if let a = n.alt { body["alt"] = a }
            let j = try await AlcoveAPI.postRaw("/api/trip/footnote", body: body)
            guard let id = (j["id"] as? NSNumber)?.intValue, let card = j["card"] as? String,
                  let k = notes.firstIndex(where: { $0.cid == cid }) else { return nil }
            notes[k].serverID = id; notes[k].card = card; notes[k].place = j["place"] as? String ?? ""
            FPDisk.save(notes, "notes.json")
            return (card, id)
        } catch { NetWatch.shared.noteFailure(error); return nil }
    }

    func loadRemote() async {
        if let j = try? await AlcoveAPI.getRaw("/api/trip/tracks") {
            remote = (j["tracks"] as? [[String: Any]] ?? []).map(FPRemoteTrack.init)
        }
        if let j = try? await AlcoveAPI.getRaw("/api/trip/journals") {
            journals = (j["journals"] as? [[String: Any]] ?? []).map(FPJournal.init)
        }
    }

    func fullTrack(id: Int) async -> FPRemoteTrack? {
        guard let j = try? await AlcoveAPI.getRaw("/api/trip/track?id=\(id)"), let t = j["track"] as? [String: Any] else { return nil }
        return FPRemoteTrack(t)
    }
}

// MARK: - 把经纬度摆进一块矩形（纸面那张不用地图，没网也画得出来）

struct FPProjector {
    let minLat: Double, maxLat: Double, minLon: Double, maxLon: Double
    let rect: CGRect
    init(_ coords: [CLLocationCoordinate2D], in rect: CGRect, minSpan: Double = 0.003) {
        var la = coords.map(\.latitude), lo = coords.map(\.longitude)
        if la.isEmpty { la = [0]; lo = [0] }
        var a = la.min()!, b = la.max()!, c = lo.min()!, d = lo.max()!
        let cosLat = cos(((a + b) / 2) * .pi / 180)
        // 纬度一度和经度一度在地上不一样长：按地上的米数等比放进框里
        var spanY = max(b - a, minSpan), spanX = max((d - c) * cosLat, minSpan)
        let k = min(rect.width / spanX, rect.height / spanY)
        spanY = rect.height / k; spanX = rect.width / k
        let midLat = (a + b) / 2, midLon = (c + d) / 2
        a = midLat - spanY / 2; b = midLat + spanY / 2
        c = midLon - spanX / cosLat / 2; d = midLon + spanX / cosLat / 2
        minLat = a; maxLat = b; minLon = c; maxLon = d; self.rect = rect
    }
    func point(_ c: CLLocationCoordinate2D) -> CGPoint {
        CGPoint(x: rect.minX + (c.longitude - minLon) / (maxLon - minLon) * rect.width,
                y: rect.minY + (maxLat - c.latitude) / (maxLat - minLat) * rect.height)
    }
}

/// 灰地图截图：苹果地图拍一张、褪成冷灰，线和纸条自己画在上面（拖海拔时红点也在上面走）
@MainActor
final class FPSnapshot {
    static let shared = FPSnapshot()
    private var cache: [String: (UIImage, MKMapSnapshotter.Snapshot)] = [:]

    func make(_ coords: [CLLocationCoordinate2D], size: CGSize, pad: Double = 1.35) async -> (UIImage, MKMapSnapshotter.Snapshot)? {
        let coords = coords.map(FPChina.onMap)
        guard let f = coords.first, size.width > 10, size.height > 10 else { return nil }
        let key = String(format: "%.5f,%.5f,%ld,%.0f,%.0f", f.latitude, f.longitude, coords.count, Double(size.width), Double(size.height))
        if let hit = cache[key] { return hit }
        var r = MKMapRect.null
        for c in coords { let p = MKMapPoint(c); r = r.union(MKMapRect(x: p.x, y: p.y, width: 1, height: 1)) }
        let minW = 900.0 * MKMapPointsPerMeterAtLatitude(f.latitude)
        let w = max(r.width, minW) * pad, h = max(r.height, minW) * pad
        // 框的长宽比跟截图一样，不然苹果会自己放大一圈
        let aspect = size.width / size.height
        let fw = max(w, h * aspect), fh = max(h, w / aspect)
        let rect = MKMapRect(x: r.midX - fw / 2, y: r.midY - fh / 2, width: fw, height: fh)
        let opts = MKMapSnapshotter.Options()
        opts.mapRect = rect
        opts.size = size
        opts.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        opts.traitCollection = UITraitCollection(userInterfaceStyle: .light)
        guard let snap = try? await MKMapSnapshotter(options: opts).start() else { return nil }
        let grey = Self.cool(snap.image) ?? snap.image
        cache[key] = (grey, snap)
        return (grey, snap)
    }

    /// 褪色、提亮、偏一点冷，跟纸面一个调子
    static func cool(_ img: UIImage) -> UIImage? {
        guard let ci = CIImage(image: img) else { return nil }
        let mono = ci.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.0, kCIInputContrastKey: 0.72, kCIInputBrightnessKey: 0.10])
            .applyingFilter("CIColorMatrix", parameters: ["inputBVector": CIVector(x: 0, y: 0, z: 1.02, w: 0)])
        let ctx = CIContext()
        guard let cg = ctx.createCGImage(mono, from: ci.extent) else { return nil }
        return UIImage(cgImage: cg, scale: img.scale, orientation: .up)
    }
}

// MARK: - 真地图

/// 苹果地图在国内底图用的是偏过的坐标（GCJ-02），手机定位给的是没偏的（WGS-84）。直接把轨迹画上去会整条歪出去几百米，
/// 所以往地图上放的点都先过 onMap。到底偏不偏不靠猜：地图上系统自己那个“我在这”的点跟手机报的原始位置一比就知道，比出来记住。
enum FPChina {
    private static let key = "fpMapGCJ"
    static var shift: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    static func onMap(_ c: CLLocationCoordinate2D) -> CLLocationCoordinate2D { shift ? gcj(c) : c }

    /// 地图上的“我”和手机原始定位离得近，说明地图不偏；跟偏过的离得近，说明地图偏。看不准就不改，改了返回 true
    @discardableResult
    static func learn(map u: CLLocationCoordinate2D, raw: CLLocation?) -> Bool {
        guard let r = raw, r.horizontalAccuracy >= 0, r.horizontalAccuracy < 40,
              abs(r.timestamp.timeIntervalSinceNow) < 15 else { return false }
        let g = gcj(r.coordinate)
        let here = CLLocation(latitude: u.latitude, longitude: u.longitude)
        let off = CLLocation(latitude: g.latitude, longitude: g.longitude).distance(from: r)
        guard off > 150 else { return false }       // 国外或者偏得太少，比不出来
        let toG = here.distance(from: CLLocation(latitude: g.latitude, longitude: g.longitude))
        let toR = here.distance(from: r)
        let v: Bool
        if toG < off / 3 { v = true } else if toR < off / 3 { v = false } else { return false }
        if UserDefaults.standard.object(forKey: key) as? Bool == v { return false }
        UserDefaults.standard.set(v, forKey: key)
        return true
    }

    static func gcj(_ c: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        let lat = c.latitude, lon = c.longitude
        if lon < 72.004 || lon > 137.8347 || lat < 0.8293 || lat > 55.8271 { return c }
        let a = 6378245.0, ee = 0.00669342162296594323
        let x = lon - 105, y = lat - 35
        let wave = (20 * sin(6 * x * .pi) + 20 * sin(2 * x * .pi)) * 2 / 3
        var dLat = -100 + 2 * x + 3 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * sqrt(abs(x)) + wave
        dLat += (20 * sin(y * .pi) + 40 * sin(y / 3 * .pi)) * 2 / 3
        dLat += (160 * sin(y / 12 * .pi) + 320 * sin(y * .pi / 30)) * 2 / 3
        var dLon = 300 + x + 2 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * sqrt(abs(x)) + wave
        dLon += (20 * sin(x * .pi) + 40 * sin(x / 3 * .pi)) * 2 / 3
        dLon += (150 * sin(x / 12 * .pi) + 300 * sin(x / 30 * .pi)) * 2 / 3
        let rad = lat / 180 * .pi
        var magic = sin(rad); magic = 1 - ee * magic * magic
        let sq = sqrt(magic)
        dLat = dLat * 180 / ((a * (1 - ee)) / (magic * sq) * .pi)
        dLon = dLon * 180 / (a / sq * cos(rad) * .pi)
        return CLLocationCoordinate2D(latitude: lat + dLat, longitude: lon + dLon)
    }
}

/// 足迹首页的地图：苹果地图，能拖能捏，调淡、去掉店名。她自己是红点带水波，这一趟走过的画成墨线，起点一个圈，纸条贴在原地。
/// 一打开先落到她身上；拖走了点「回到我」回来（recenter 加一）。insets 是上面标题、下面抽屉挡住的那截，回到我、指南针、比例尺都让开它。
private struct FPLiveMap: UIViewRepresentable {
    var track: [CLLocationCoordinate2D]
    var notes: [FPNote]
    var recenter: Int
    var insets: UIEdgeInsets

    func makeCoordinator() -> Coord { Coord() }

    func makeUIView(context: Context) -> MKMapView {
        let m = MKMapView()
        m.delegate = context.coordinator
        m.overrideUserInterfaceStyle = .light
        let cfg = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        cfg.pointOfInterestFilter = .excludingAll
        m.preferredConfiguration = cfg
        m.isPitchEnabled = false
        m.showsCompass = true
        m.showsScale = true
        m.layoutMargins = insets
        m.showsUserLocation = true
        context.coordinator.map = m
        context.coordinator.recenter = recenter
        return m
    }

    func updateUIView(_ m: MKMapView, context: Context) {
        if m.layoutMargins != insets { m.layoutMargins = insets }
        let c = context.coordinator
        c.sync(track: track, notes: notes)
        if recenter != c.recenter { c.recenter = recenter; c.goHome(animated: true) }
    }

    @MainActor
    final class Coord: NSObject, MKMapViewDelegate {
        weak var map: MKMapView?
        var recenter = 0
        private var landed = false
        private var track: [CLLocationCoordinate2D] = []
        private var notes: [FPNote] = []
        private var drawnKey = ""

        func sync(track: [CLLocationCoordinate2D], notes: [FPNote]) {
            self.track = track
            self.notes = notes
            redraw()
        }

        private func redraw(force: Bool = false) {
            guard let m = map else { return }
            let last = track.last.map { String(format: "%.6f,%.6f", $0.latitude, $0.longitude) } ?? ""
            let key = "\(FPChina.shift)|\(track.count)|\(last)|" + notes.map(\.cid).joined(separator: ",")
            guard force || key != drawnKey else { return }
            drawnKey = key
            m.removeOverlays(m.overlays)
            m.removeAnnotations(m.annotations.filter { $0 is FPMapPin })
            let pts = track.map(FPChina.onMap)
            if pts.count > 1 {
                let halo = MKPolyline(coordinates: pts, count: pts.count); halo.title = "halo"
                m.addOverlay(halo)
                m.addOverlay(MKPolyline(coordinates: pts, count: pts.count))
            }
            if let f = pts.first { m.addAnnotation(FPMapPin(coordinate: f, kind: .start)) }
            for (i, n) in notes.enumerated() {
                guard let la = n.lat, let lo = n.lon else { continue }
                m.addAnnotation(FPMapPin(coordinate: FPChina.onMap(.init(latitude: la, longitude: lo)), kind: .note(i % 2 == 0 ? -9 : 7)))
            }
        }

        /// 回到她身上，看得清附近几条街那么大
        func goHome(animated: Bool) {
            guard let m = map else { return }
            guard let c = m.userLocation.location?.coordinate ?? FootprintStore.shared.here.map({ FPChina.onMap($0.coordinate) }) else { return }
            m.setRegion(MKCoordinateRegion(center: c, latitudinalMeters: 700, longitudinalMeters: 700), animated: animated)
        }

        func mapView(_ m: MKMapView, didUpdate userLocation: MKUserLocation) {
            let raw = [FootprintStore.shared.here, SensorReporter.shared.lastLocation].compactMap { $0 }.max { $0.timestamp < $1.timestamp }
            if FPChina.learn(map: userLocation.coordinate, raw: raw) { redraw(force: true) }
            guard !landed, userLocation.location != nil else { return }
            landed = true
            let pts = track.map(FPChina.onMap)
            if pts.count > 1 {
                // 录到一半回来：整趟加上她现在在的地方一起框进来
                var r = MKMapRect.null
                for p in pts + [userLocation.coordinate] { let q = MKMapPoint(p); r = r.union(MKMapRect(x: q.x, y: q.y, width: 1, height: 1)) }
                let pad = max(r.width, r.height) * 0.15 + 400 * MKMapPointsPerMeterAtLatitude(userLocation.coordinate.latitude)
                m.setVisibleMapRect(r.insetBy(dx: -pad, dy: -pad), animated: false)
            } else {
                goHome(animated: false)
            }
        }

        func mapView(_ m: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let line = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let r = MKPolylineRenderer(polyline: line)
            r.lineCap = .round
            r.lineJoin = .round
            if line.title == "halo" {
                r.strokeColor = UIColor.white.withAlphaComponent(0.85)
                r.lineWidth = 7
            } else {
                r.strokeColor = UIColor(FPInk.ink)
                r.lineWidth = 2.6
            }
            return r
        }

        func mapView(_ m: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if annotation is MKUserLocation {
                let v = m.dequeueReusableAnnotationView(withIdentifier: "me") ?? MKAnnotationView(annotation: annotation, reuseIdentifier: "me")
                v.annotation = annotation
                if v.subviews.isEmpty {
                    let host = UIHostingController(rootView: FPRipple())
                    host.view.backgroundColor = .clear
                    host.view.isUserInteractionEnabled = false
                    host.view.frame = CGRect(x: 0, y: 0, width: 64, height: 64)
                    v.frame = host.view.frame
                    v.addSubview(host.view)
                }
                v.canShowCallout = false
                return v
            }
            guard let pin = annotation as? FPMapPin else { return nil }
            let v = MKAnnotationView(annotation: pin, reuseIdentifier: nil)
            let r: ImageRenderer<AnyView>
            switch pin.kind {
            case .start: r = ImageRenderer(content: AnyView(FPStartMark().padding(2)))
            case .note(let tilt): r = ImageRenderer(content: AnyView(FPNoteMark(tilt: tilt).padding(6)))
            }
            r.scale = UIScreen.main.scale
            v.image = r.uiImage
            if case .note = pin.kind { v.centerOffset = CGPoint(x: 12, y: -10) }
            v.canShowCallout = false
            return v
        }
    }
}

private final class FPMapPin: NSObject, MKAnnotation {
    enum Kind { case start, note(Double) }
    let coordinate: CLLocationCoordinate2D
    let kind: Kind
    init(coordinate: CLLocationCoordinate2D, kind: Kind) { self.coordinate = coordinate; self.kind = kind }
}

// MARK: - 线

private struct FPPath: Shape {
    var pts: [CGPoint]
    func path(in rect: CGRect) -> Path {
        var p = Path()
        guard let f = pts.first else { return p }
        p.move(to: f)
        for q in pts.dropFirst() { p.addLine(to: q) }
        return p
    }
}

/// 她现在在的地方：红点，外面一圈圈水波往外荡
private struct FPRipple: View {
    @State private var go = false
    var body: some View {
        ZStack {
            ForEach(0..<3) { i in
                Circle().stroke(FPInk.red.opacity(0.35), lineWidth: 1)
                    .frame(width: 12, height: 12)
                    .scaleEffect(go ? 4.6 : 1)
                    .opacity(go ? 0 : 0.9)
                    .animation(.easeOut(duration: 2.4).repeatForever(autoreverses: false).delay(Double(i) * 0.8), value: go)
            }
            Circle().fill(FPInk.red).frame(width: 11, height: 11).overlay(Circle().stroke(.white, lineWidth: 2))
        }
        .onAppear { go = true }
    }
}

private struct FPStartMark: View {
    var body: some View {
        Circle().fill(Color(red: 0.957, green: 0.957, blue: 0.949)).frame(width: 12, height: 12)
            .overlay(Circle().stroke(FPInk.ink, lineWidth: 1.6))
            .overlay(Circle().fill(FPInk.ink).frame(width: 4, height: 4))
    }
}

private struct FPNoteMark: View {
    var tilt: Double = -8
    var body: some View {
        RoundedRectangle(cornerRadius: 1.5).fill(.white).frame(width: 16, height: 18)
            .overlay(RoundedRectangle(cornerRadius: 1.5).stroke(FPInk.hint.opacity(0.6), lineWidth: 0.8))
            .overlay(VStack(alignment: .leading, spacing: 3) {
                Rectangle().fill(FPInk.hint.opacity(0.6)).frame(width: 8, height: 0.9)
                Rectangle().fill(FPInk.hint.opacity(0.6)).frame(width: 6, height: 0.9)
            })
            .rotationEffect(.degrees(tilt))
            .shadow(color: .black.opacity(0.2), radius: 2, y: 2)
    }
}

/// 纸面：经纬格、指北、比例尺。没网的时候它就是地图
private struct FPPaper: View {
    let proj: FPProjector?
    var body: some View {
        Canvas { ctx, size in
            let step: CGFloat = 78
            var x: CGFloat = -10
            while x < size.width { ctx.stroke(Path { $0.move(to: .init(x: x, y: 0)); $0.addLine(to: .init(x: x, y: size.height)) }, with: .color(FPInk.grid), lineWidth: 1); x += step }
            var y: CGFloat = 40
            while y < size.height { ctx.stroke(Path { $0.move(to: .init(x: 0, y: y)); $0.addLine(to: .init(x: size.width, y: y)) }, with: .color(FPInk.grid), lineWidth: 1); y += step }
            guard let p = proj else { return }
            // 纬度标在左边，经度标在下面
            var yy: CGFloat = 40 + step * 2
            while yy < size.height - 300 {
                let lat = p.maxLat - Double((yy - p.rect.minY) / p.rect.height) * (p.maxLat - p.minLat)
                ctx.draw(Text(Self.dms(lat, "N")).font(FPInk.corm(10)).foregroundColor(Color(red: 0.64, green: 0.65, blue: 0.69)), at: .init(x: 8, y: yy - 6), anchor: .leading)
                yy += step
            }
            // 比例尺：200 米多长
            let mPerPt = (p.maxLon - p.minLon) * 111_320 * cos((p.minLat + p.maxLat) / 2 * .pi / 180) / Double(p.rect.width)
            let len = CGFloat(200 / max(mPerPt, 0.01))
            if len > 20 && len < size.width * 0.6 {
                let y0 = size.height - 316, x1 = size.width - 30
                ctx.stroke(Path { $0.move(to: .init(x: x1 - len, y: y0 - 5)); $0.addLine(to: .init(x: x1 - len, y: y0)); $0.addLine(to: .init(x: x1, y: y0)); $0.addLine(to: .init(x: x1, y: y0 - 5)) }, with: .color(Color(red: 0.44, green: 0.45, blue: 0.5)), lineWidth: 1)
                ctx.draw(Text("200 m").font(FPInk.ital(11)).foregroundColor(Color(red: 0.44, green: 0.45, blue: 0.5)), at: .init(x: x1 - len / 2, y: y0 - 12))
                let nx = x1 - len - 30
                ctx.fill(Path { $0.move(to: .init(x: nx, y: y0 - 16)); $0.addLine(to: .init(x: nx + 5, y: y0 - 2)); $0.addLine(to: .init(x: nx, y: y0 - 6)); $0.addLine(to: .init(x: nx - 5, y: y0 - 2)); $0.closeSubpath() }, with: .color(FPInk.ink))
                ctx.draw(Text("N").font(FPInk.corm(12)).foregroundColor(FPInk.ink), at: .init(x: nx, y: y0 - 26))
            }
        }
        .background(FPInk.paper)
    }
    static func dms(_ v: Double, _ hemi: String) -> String {
        let a = abs(v); let d = Int(a); let mf = (a - Double(d)) * 60; let m = Int(mf); let s = Int((mf - Double(m)) * 60)
        return "\(d)°\(String(format: "%02d", m))′\(String(format: "%02d", s))″" + hemi
    }
}

// MARK: - 按住才算（开始 / 结束），一圈红线绕满

private struct FPHoldButton: View {
    let label: String
    let symbolStop: Bool
    var action: () -> Void
    @State private var progress: CGFloat = 0
    @State private var holding = false
    @State private var fired = false      // 按满了、手还没抬：这一按不再重新算（不然按住结束后接着按就又开始了）
    @State private var timer: Timer?

    var body: some View {
        ZStack {
            Capsule().fill(Color(red: 0.98, green: 0.98, blue: 0.976).opacity(0.96))
                .overlay(Capsule().stroke(Color(red: 90/255, green: 94/255, blue: 104/255).opacity(0.32), lineWidth: 1))
            Text(label).font(FPInk.serif(14)).tracking(5).foregroundStyle(FPInk.ink)
            HStack {
                ZStack {
                    Circle().stroke(FPInk.ink.opacity(0.14), lineWidth: 2).frame(width: 54, height: 54)
                    Circle().trim(from: 0, to: progress).stroke(FPInk.red, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90)).frame(width: 54, height: 54)
                    Circle().fill(FPInk.ink).frame(width: 46, height: 46)
                    if symbolStop {
                        RoundedRectangle(cornerRadius: 2).fill(Color(red: 0.957, green: 0.957, blue: 0.949)).frame(width: 12, height: 12)
                    } else {
                        Image(systemName: "shoeprints.fill").font(.system(size: 16)).foregroundStyle(Color(red: 0.957, green: 0.957, blue: 0.949))
                    }
                }
                .scaleEffect(holding ? 1.06 : 1)
                .padding(.leading, 6)
                Spacer()
            }
        }
        .frame(height: 62)
        .contentShape(Capsule())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in if !holding && !fired { begin() } }
            .onEnded { _ in end(); fired = false })
        .animation(.easeOut(duration: 0.15), value: holding)
    }

    private func begin() {
        holding = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        timer?.invalidate()
        let t0 = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { _ in
            Task { @MainActor in
                guard holding else { return }
                progress = min(1, CGFloat(Date().timeIntervalSince(t0) / 1.2))
                if progress >= 1 {
                    timer?.invalidate(); timer = nil
                    holding = false
                    fired = true
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    action()
                    withAnimation(.easeOut(duration: 0.3)) { progress = 0 }
                }
            }
        }
    }

    private func end() {
        holding = false
        timer?.invalidate(); timer = nil
        withAnimation(.easeOut(duration: 0.25)) { progress = 0 }
    }
}

// MARK: - 足迹这间屋子

struct FootprintsRoom: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = FootprintStore.shared
    @ObservedObject private var net = NetWatch.shared
    @State private var tick = Date()
    @State private var noteOpen = false
    @State private var journalOpen = false
    @State private var detail: FPDetailTarget?
    @State private var listOpen = false
    @State private var recenter = 0
    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        GeometryReader { _ in
            let rec = store.recording
            ZStack(alignment: .topLeading) {
                FPLiveMap(track: (rec?.points ?? []).map(\.coord),
                          notes: rec == nil ? [] : store.notes.filter { $0.trackCid == rec?.cid && $0.lat != nil && $0.lon != nil },
                          recenter: recenter,
                          insets: UIEdgeInsets(top: TripSafe.top + 56, left: 12, bottom: 290 + TripSafe.bottom, right: 12))
                    .ignoresSafeArea()
                // 几个弹出各挂在不同的东西上，不挤在同一个 view 上（1103 #4722 两个弹出挂一起只有一个生效）
                topBar
                    .fullScreenCover(isPresented: $journalOpen) { FPJournalBook().fpLight() }
                sideButtons.frame(maxWidth: .infinity, alignment: .trailing).padding(.top, TripSafe.top + 58).padding(.trailing, 16)
                    .sheet(isPresented: $noteOpen) {
                        FPNoteSheet().fpLight().presentationDetents([.large]).presentationBackground(Color(red: 0.965, green: 0.965, blue: 0.96))
                    }
                VStack { Spacer(); drawer(rec) }.ignoresSafeArea(edges: .bottom)
                    .fullScreenCover(item: $detail) { d in FPTrackDetail(target: d).fpLight() }
                Color.clear.frame(width: 1, height: 1)
                    .sheet(isPresented: $listOpen) {
                        FPTrackList(open: { d in listOpen = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { detail = d } })
                            .fpLight()
                            .presentationDetents([.medium, .large]).presentationBackground(Color(red: 0.965, green: 0.965, blue: 0.96))
                    }
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .background(FPInk.paper.ignoresSafeArea())
        .fpLight()
        .onReceive(clock) { tick = $0 }
        .onAppear { NetWatch.shared.touch(); store.touch(); Barometer.shared.start(); Task { await NetWatch.shared.confirmBack(); await store.loadRemote() } }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left").font(.system(size: 15, weight: .regular)).foregroundStyle(FPInk.ink)
                    .frame(width: 36, height: 36)
            }.buttonStyle(.plain)
            if let r = store.recording {
                Circle().fill(FPInk.red).frame(width: 9, height: 9).overlay(Circle().stroke(FPInk.red.opacity(0.14), lineWidth: 4))
                Text("记录中").font(FPInk.serif(13)).tracking(2.6).foregroundStyle(FPInk.txt)
                Text(FPTime.clock(tick.timeIntervalSince(r.started))).font(FPInk.corm(24)).monospacedDigit().foregroundStyle(FPInk.ink)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    Text("footprints").font(FPInk.pin(24)).foregroundStyle(Color(red: 0.33, green: 0.35, blue: 0.39))
                    Text("足 迹").font(FPInk.serif(10)).tracking(4).foregroundStyle(FPInk.sub)
                }
            }
        }
        .padding(.leading, 6).padding(.trailing, 18).frame(height: 52)
        .fpGlass(26)
        .padding(.leading, 16).padding(.top, TripSafe.top - 4)
    }

    private var sideButtons: some View {
        VStack(alignment: .trailing, spacing: 12) {
            sideButton("纸条", "doc.text") { noteOpen = true }
            sideButton("游记", "book.closed") { journalOpen = true }
            sideButton("以前", "point.topleft.down.to.point.bottomright.curvepath") { listOpen = true }
            sideButton("回到我", "location") { recenter += 1 }
        }
    }

    private func sideButton(_ label: String, _ icon: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            HStack(spacing: 10) {
                Text(label).font(FPInk.serif(11)).tracking(2.2).foregroundStyle(FPInk.hint)
                Image(systemName: icon).font(.system(size: 17, weight: .light)).foregroundStyle(FPInk.ink)
                    .frame(width: 48, height: 48).fpGlass(24)
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func drawer(_ rec: FPTrack?) -> some View {
        VStack(spacing: 0) {
            Capsule().fill(Color(red: 120/255, green: 124/255, blue: 134/255).opacity(0.35)).frame(width: 38, height: 4).padding(.top, 12).padding(.bottom, 14)
            HStack(alignment: .top, spacing: 0) {
                stat(rec.map { FPTime.km($0.dist) } ?? "0.00", "km", "走了")
                vsep
                FPAltStat(here: store.here)
                vsep
                stat(rec.map { "\(Int($0.climb.rounded()))" } ?? "0", "m", "爬升")
            }
            FPHair().padding(.top, 16).padding(.bottom, 12)
            HStack {
                Text(store.here.map { FPPaper.dms($0.coordinate.latitude, "N") + " · " + FPPaper.dms($0.coordinate.longitude, "E") } ?? "还没拿到位置")
                    .font(FPInk.corm(13.5)).foregroundStyle(FPInk.txt)
                Spacer()
                Text(net.online ? (store.hasUnsynced ? "有网 · 正在传" : "有网") : "没网 · 存在手机里")
                    .font(FPInk.serif(11)).foregroundStyle(FPInk.hint)
                    .padding(.horizontal, 12).frame(height: 24)
                    .background(Capsule().fill(Color.white.opacity(0.5)))
                    .overlay(Capsule().stroke(FPInk.line, lineWidth: 1))
            }
            Group {
                if rec != nil {
                    FPHoldButton(label: "按住 结束", symbolStop: true) {
                        if let t = store.stop() { detail = .local(t.cid) }
                    }
                } else {
                    FPHoldButton(label: "按住 开始", symbolStop: false) { store.start() }
                }
            }
            .padding(.top, 18)
        }
        .padding(.horizontal, 22)
        .padding(.bottom, TripSafe.bottom + 14)
        .background(UnevenRoundedRectangle(topLeadingRadius: 30, topTrailingRadius: 30).fill(Color(red: 0.98, green: 0.98, blue: 0.976).opacity(0.94)))
        .background(UnevenRoundedRectangle(topLeadingRadius: 30, topTrailingRadius: 30).fill(.ultraThinMaterial))
        .overlay(UnevenRoundedRectangle(topLeadingRadius: 30, topTrailingRadius: 30).stroke(Color.white.opacity(0.9), lineWidth: 1))
        .shadow(color: .black.opacity(0.08), radius: 14, y: -4)
    }

    private var vsep: some View {
        LinearGradient(colors: [.clear, FPInk.line, .clear], startPoint: .top, endPoint: .bottom).frame(width: 1, height: 52)
    }

    private func stat(_ v: String, _ unit: String, _ k: String) -> some View {
        VStack(spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(v).font(FPInk.corm(34)).foregroundStyle(FPInk.ink)
                Text(unit).font(FPInk.ital(14)).foregroundStyle(FPInk.hint)
            }
            Text(k).font(FPInk.serif(11)).tracking(3.3).foregroundStyle(FPInk.sub)
        }
        .frame(maxWidth: .infinity)
    }
}

/// 抽屉中间那格。平时是海拔（有气压计用气压计的，没有用卫星的）。
/// 点一下变成测高：从点下去那一刻算起高了还是低了多少，准到十几厘米，上一层楼看得出来；再点一下回到海拔。
private struct FPAltStat: View {
    var here: CLLocation?
    @ObservedObject private var baro = Barometer.shared
    @State private var zero: Double?

    var body: some View {
        Button {
            if zero == nil { if let r = baro.relative { zero = r } } else { zero = nil }
        } label: {
            VStack(spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(value).font(FPInk.corm(34)).foregroundStyle(FPInk.ink).monospacedDigit()
                    Text("m").font(FPInk.ital(14)).foregroundStyle(FPInk.hint)
                }
                HStack(spacing: 4) {
                    Text(label).font(FPInk.serif(11)).tracking(3.3).foregroundStyle(FPInk.sub)
                    if baro.relative != nil {
                        Image(systemName: zero == nil ? "arrow.up.and.down" : "xmark")
                            .font(.system(size: 7.5, weight: .medium)).foregroundStyle(FPInk.hint)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var diff: Double? {
        guard let z = zero, let r = baro.relative else { return nil }
        return r - z
    }
    private var value: String {
        if let d = diff { return String(format: "%.1f", abs(d)) }
        return baro.heightAt(here).map { "\(Int($0.rounded()))" } ?? "—"
    }
    private var label: String {
        guard let d = diff else { return "海拔" }
        return d < 0 ? "比刚才低" : "比刚才高"
    }
}

enum FPDetailTarget: Identifiable, Equatable {
    case local(String)      // 刚走完、手机里那一趟（还可能没传上去）
    case remote(Int)        // 后台的
    var id: String { switch self { case .local(let c): return "l" + c; case .remote(let i): return "r\(i)" } }
}

// MARK: - 以前走过的

private struct FPTrackList: View {
    var open: (FPDetailTarget) -> Void
    @ObservedObject private var store = FootprintStore.shared
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("footprints").font(FPInk.pin(30)).foregroundStyle(Color(red: 0.31, green: 0.33, blue: 0.36)).padding(.top, 22)
                ForEach(store.finished.filter { $0.serverID == nil }) { t in
                    row(title: "还没传上去的一趟", sub: "\(FPTime.md(t.started)) \(FPTime.hm(t.started)) · \(FPTime.km(t.dist)) km", line: t.points.map(\.coord)) { open(.local(t.cid)) }
                }
                ForEach(store.remote) { t in
                    row(title: t.name, sub: "\(t.startDate.map { FPTime.md($0) + " " + FPTime.hm($0) } ?? "") · \(FPTime.km(t.dist)) km · \(t.notes.count) 张纸条", line: t.line) { open(.remote(t.id)) }
                }
                if store.remote.isEmpty && store.finished.isEmpty {
                    Text("还没走过").font(FPInk.serif(13)).foregroundStyle(FPInk.sub).padding(.top, 30)
                }
            }
            .padding(.horizontal, 22).padding(.bottom, 30)
        }
        .task { await store.loadRemote() }
    }
    private func row(title: String, sub: String, line: [CLLocationCoordinate2D], tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            HStack(spacing: 14) {
                FPMiniLine(coords: line).frame(width: 46, height: 46)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(FPInk.serif(15)).tracking(1.5).foregroundStyle(FPInk.ink)
                    Text(sub).font(FPInk.corm(13)).foregroundStyle(FPInk.hint)
                }
                Spacer()
            }
            .padding(.vertical, 12)
            .overlay(alignment: .bottom) { FPHair() }
        }
        .buttonStyle(.plain)
    }
}

/// 一趟路缩成一根小线（列表、卡片角上）
struct FPMiniLine: View {
    let coords: [CLLocationCoordinate2D]
    var width: CGFloat = 1.5
    var marks = false
    var body: some View {
        GeometryReader { g in
            let p = FPProjector(coords, in: CGRect(origin: .zero, size: g.size).insetBy(dx: 6, dy: 6), minSpan: 0.0005)
            let pts = coords.map { p.point($0) }
            ZStack {
                FPPath(pts: pts).stroke(FPInk.ink, style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
                if marks, let a = pts.first, let b = pts.last {
                    Circle().fill(.white).frame(width: 7, height: 7).overlay(Circle().stroke(FPInk.ink, lineWidth: 1.3)).position(a)
                    Circle().fill(FPInk.ink).frame(width: 7, height: 7).position(b)
                }
            }
        }
    }
}

// MARK: - 走完以后：一条路线图

private struct FPTrackDetail: View {
    let target: FPDetailTarget
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = FootprintStore.shared
    @State private var remote: FPRemoteTrack?
    @State private var snap: (UIImage, MKMapSnapshotter.Snapshot)?
    @State private var drawn: CGFloat = 0
    @State private var scrub: Double = 0.45
    @State private var scrubbing = false
    @State private var posted = false
    @State private var writing = false

    private var local: FPTrack? {
        if case .local(let cid) = target { return store.finished.first { $0.cid == cid } }
        return nil
    }
    private var coords: [CLLocationCoordinate2D] { local?.points.map(\.coord) ?? remote?.line ?? [] }
    /// (时间, 海拔)
    private var alts: [(Double, Double)] {
        if let l = local { return l.points.compactMap { p in p.alt.map { (p.t, $0) } } }
        return remote?.alts ?? []
    }
    private var noteCoords: [CLLocationCoordinate2D] {
        if let l = local {
            return store.notes.filter { $0.trackCid == l.cid && $0.lat != nil && $0.lon != nil }
                .map { CLLocationCoordinate2D(latitude: $0.lat!, longitude: $0.lon!) }
        }
        var out: [CLLocationCoordinate2D] = []
        for n in remote?.notes ?? [] {
            if let la = n.lat, let lo = n.lon { out.append(CLLocationCoordinate2D(latitude: la, longitude: lo)) }
        }
        return out
    }

    var body: some View {
        GeometryReader { geo in
            let mapSize = CGSize(width: geo.size.width, height: geo.size.height - 250)
            ZStack(alignment: .topLeading) {
                Group {
                    if let s = snap {
                        Image(uiImage: s.0).resizable().frame(width: mapSize.width, height: mapSize.height)
                    } else {
                        FPPaper(proj: nil).frame(width: mapSize.width, height: mapSize.height)
                    }
                }
                .ignoresSafeArea()
                lineLayer(mapSize)
                header
                VStack { Spacer(); drawer }.ignoresSafeArea(edges: .bottom)
            }
            .task(id: coords.count) {
                if snap == nil, coords.count > 1 { snap = await FPSnapshot.shared.make(coords, size: mapSize) }
                withAnimation(.easeInOut(duration: 1.6)) { drawn = 1 }
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .background(FPInk.paper.ignoresSafeArea())
        .task {
            if case .remote(let id) = target { remote = await store.fullTrack(id: id) }
            else if let l = local, let id = l.serverID { remote = await store.fullTrack(id: id) }
        }
        .fullScreenCover(isPresented: $writing) {
            FPJournalEditor(trackID: remote?.id ?? local?.serverID, place: remote?.place ?? local?.place ?? "").fpLight()
        }
    }

    private func project(_ size: CGSize) -> (CLLocationCoordinate2D) -> CGPoint {
        if let s = snap { return { s.1.point(for: FPChina.onMap($0)) } }
        let p = FPProjector(coords, in: CGRect(x: 40, y: TripSafe.top + 90, width: size.width - 80, height: size.height - TripSafe.top - 140))
        return { p.point($0) }
    }

    @ViewBuilder private func lineLayer(_ size: CGSize) -> some View {
        let f = project(size)
        let pts = coords.map(f)
        ZStack {
            FPPath(pts: pts).trim(from: 0, to: drawn).stroke(.white.opacity(0.9), style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
            FPPath(pts: pts).trim(from: 0, to: drawn).stroke(FPInk.ink, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            if let a = pts.first { FPStartMark().position(a) }
            if let b = pts.last, drawn >= 1 { Circle().fill(FPInk.ink).frame(width: 12, height: 12).overlay(Circle().stroke(.white, lineWidth: 2)).position(b) }
            ForEach(Array(noteCoords.enumerated()), id: \.offset) { i, c in
                FPNoteMark(tilt: i % 2 == 0 ? -10 : 7).position(f(c)).offset(x: 12, y: -10)
            }
            if pts.count > 1 {
                let i = min(pts.count - 1, max(0, Int(Double(pts.count - 1) * scrub)))
                ZStack {
                    Circle().fill(FPInk.red.opacity(0.14)).frame(width: 24, height: 24)
                    Circle().fill(FPInk.red).frame(width: 10, height: 10).overlay(Circle().stroke(.white, lineWidth: 2))
                }
                .position(pts[i])
                .opacity(drawn >= 1 ? 1 : 0)
            }
        }
        .frame(width: size.width, height: size.height)
        .ignoresSafeArea()
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left").font(.system(size: 15)).foregroundStyle(FPInk.ink).frame(width: 36, height: 36)
            }.buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 1) {
                Text(remote?.name ?? (local?.place.isEmpty == false ? local!.place : "这一趟")).font(FPInk.serif(14)).tracking(1.6).foregroundStyle(FPInk.ink)
                Text(timeLine).font(FPInk.corm(12.5)).foregroundStyle(FPInk.hint)
            }
        }
        .padding(.leading, 6).padding(.trailing, 18).frame(height: 52)
        .fpGlass(26)
        .padding(.leading, 16).padding(.top, TripSafe.top - 4)
    }

    private var timeLine: String {
        if let l = local { return "\(FPTime.md(l.started))  \(FPTime.hm(l.started)) — \(FPTime.hm(l.ended ?? Date()))" }
        guard let r = remote, let a = FPTime.parse(r.started) else { return "" }
        let b = FPTime.parse(r.ended) ?? a
        return "\(FPTime.md(a))  \(FPTime.hm(a)) — \(FPTime.hm(b))"
    }

    private var uploaded: Bool { remote != nil || local?.serverID != nil }

    private var drawer: some View {
        let dist = local?.dist ?? remote?.dist ?? 0
        let secs = local?.secs ?? remote?.secs ?? 0
        let climb = local?.climb ?? remote?.climb ?? 0
        return VStack(spacing: 0) {
            Capsule().fill(Color(red: 120/255, green: 124/255, blue: 134/255).opacity(0.35)).frame(width: 38, height: 4).padding(.top, 12).padding(.bottom, 10)
            HStack(alignment: .lastTextBaseline) {
                Text("footprints").font(FPInk.pin(32)).foregroundStyle(Color(red: 0.33, green: 0.35, blue: 0.39))
                Spacer()
                HStack(spacing: 5) {
                    if uploaded { Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)) }
                    Text(uploaded ? "已传上去" : "等有网自动传")
                }
                .font(FPInk.serif(11.5)).foregroundStyle(FPInk.hint)
                .padding(.horizontal, 12).frame(height: 26)
                .background(Capsule().fill(Color.white.opacity(0.5))).overlay(Capsule().stroke(FPInk.line, lineWidth: 1))
            }
            HStack(alignment: .top, spacing: 0) {
                bigStat(FPTime.km(dist), "km", "距离")
                LinearGradient(colors: [.clear, FPInk.line, .clear], startPoint: .top, endPoint: .bottom).frame(width: 1, height: 48)
                bigStat(FPTime.span(secs), "", "用时")
                LinearGradient(colors: [.clear, FPInk.line, .clear], startPoint: .top, endPoint: .bottom).frame(width: 1, height: 48)
                bigStat("\(Int(climb.rounded()))", "m", "爬升")
            }
            .padding(.top, 12)
            elevation.padding(.top, 14)
            HStack(spacing: 12) {
                Button {
                    guard !posted else { return }
                    posted = true
                    if let l = local {
                        store.postTrack(cid: l.cid, card: l.card ?? FootprintStore.localTrackCard(l))
                    } else if let r = remote {
                        Task { _ = try? await AlcoveAPI.postRaw("/api/trip/track", body: ["op": "post", "id": r.id]) }
                    }
                } label: {
                    Text(posted ? "投过了" : "投到主聊天").font(FPInk.serif(15)).tracking(4.5)
                        .foregroundStyle(Color(red: 0.957, green: 0.957, blue: 0.949))
                        .frame(maxWidth: .infinity).frame(height: 50)
                        .background(Capsule().fill(FPInk.ink.opacity(posted ? 0.5 : 1)))
                }
                .buttonStyle(.plain)
                Button { writing = true } label: {
                    Text("写进游记").font(FPInk.serif(15)).tracking(4.5).foregroundStyle(FPInk.ink)
                        .frame(maxWidth: .infinity).frame(height: 50)
                        .background(Capsule().fill(Color.white.opacity(0.55)))
                        .overlay(Capsule().stroke(Color(red: 90/255, green: 94/255, blue: 104/255).opacity(0.45), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 14)
        }
        .padding(.horizontal, 22)
        .padding(.bottom, TripSafe.bottom + 12)
        .background(UnevenRoundedRectangle(topLeadingRadius: 30, topTrailingRadius: 30).fill(Color(red: 0.98, green: 0.98, blue: 0.976).opacity(0.95)))
        .background(UnevenRoundedRectangle(topLeadingRadius: 30, topTrailingRadius: 30).fill(.ultraThinMaterial))
        .overlay(UnevenRoundedRectangle(topLeadingRadius: 30, topTrailingRadius: 30).stroke(Color.white.opacity(0.9), lineWidth: 1))
        .shadow(color: .black.opacity(0.08), radius: 14, y: -4)
    }

    private func bigStat(_ v: String, _ unit: String, _ k: String) -> some View {
        VStack(spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(v).font(FPInk.corm(30)).foregroundStyle(FPInk.ink)
                if !unit.isEmpty { Text(unit).font(FPInk.ital(14)).foregroundStyle(FPInk.hint) }
            }
            Text(k).font(FPInk.serif(11)).tracking(3.3).foregroundStyle(FPInk.sub)
        }
        .frame(maxWidth: .infinity)
    }

    /// 海拔小山线：手指左右拖，地图上的红点跟着在路上走
    private var elevation: some View {
        let a = alts
        return VStack(alignment: .leading, spacing: 4) {
            Text("ELEVATION · 海拔").font(FPInk.corm(9.5)).tracking(2.8).foregroundStyle(FPInk.sub)
            GeometryReader { g in
                let w = g.size.width, h = g.size.height
                let vs = a.map(\.1)
                let lo = vs.min() ?? 0, hi = max((vs.max() ?? 1), lo + 1)
                let pts: [CGPoint] = a.enumerated().map { i, v in
                    CGPoint(x: a.count > 1 ? CGFloat(i) / CGFloat(a.count - 1) * w : 0,
                            y: h - 6 - CGFloat((v.1 - lo) / (hi - lo)) * (h - 18))
                }
                ZStack(alignment: .topLeading) {
                    if pts.count > 1 {
                        Path { p in p.move(to: .init(x: 0, y: h)); for q in pts { p.addLine(to: q) }; p.addLine(to: .init(x: w, y: h)); p.closeSubpath() }
                            .fill(FPInk.ink.opacity(0.07))
                        FPPath(pts: pts).stroke(FPInk.ink, lineWidth: 1.3)
                        let i = min(pts.count - 1, max(0, Int(Double(pts.count - 1) * scrub)))
                        Path { p in p.move(to: .init(x: pts[i].x, y: 0)); p.addLine(to: .init(x: pts[i].x, y: h)) }
                            .stroke(FPInk.red.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                        Circle().fill(FPInk.red).frame(width: 9, height: 9).overlay(Circle().stroke(.white, lineWidth: 1.6)).position(pts[i])
                        Text("\(Int(a[i].1.rounded())) m · \(FPTime.hm(Date(timeIntervalSince1970: a[i].0)))")
                            .font(FPInk.corm(12)).foregroundStyle(Color(red: 0.35, green: 0.37, blue: 0.41))
                            .fixedSize()
                            .position(x: min(max(pts[i].x + 46, 40), w - 40), y: 6)
                    } else {
                        Text("这一趟没记到海拔").font(FPInk.serif(11)).foregroundStyle(FPInk.sub).padding(.top, 20)
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    scrub = min(1, max(0, Double(v.location.x / max(w, 1))))
                    if !scrubbing { scrubbing = true; UISelectionFeedbackGenerator().selectionChanged() }
                }.onEnded { _ in scrubbing = false })
            }
            .frame(height: 70)
        }
    }
}

// MARK: - 留张纸条

private struct FPNoteSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = FootprintStore.shared
    @ObservedObject private var net = NetWatch.shared
    @State private var text = ""
    @State private var image: UIImage?
    @State private var pick: PhotosPickerItem?
    @State private var camera = false
    @State private var toChat = true
    @State private var folding = false
    @FocusState private var typing: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("留张纸条").font(FPInk.serif(19)).tracking(3.8).foregroundStyle(FPInk.ink)
                    Text("right here").font(FPInk.pin(24)).foregroundStyle(Color(red: 0.48, green: 0.5, blue: 0.54))
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color(red: 0.35, green: 0.37, blue: 0.41))
                            .frame(width: 34, height: 34).background(Circle().fill(FPInk.sub.opacity(0.16)))
                    }.buttonStyle(.plain)
                }
                .padding(.top, 24)
                HStack(spacing: 14) {
                    FPCompass().frame(width: 54, height: 54)
                    VStack(alignment: .leading, spacing: 5) {
                        if let h = store.here {
                            Text(FPPaper.dms(h.coordinate.latitude, "N") + "\n" + FPPaper.dms(h.coordinate.longitude, "E"))
                                .font(FPInk.corm(21)).foregroundStyle(FPInk.ink).lineSpacing(-2)
                            Text("海拔 \(Barometer.shared.heightAt(h).map { "\(Int($0.rounded()))" } ?? "—") m · \(net.online ? "地名一会儿就补上" : "地名等有网再补上")")
                                .font(FPInk.serif(11.5)).foregroundStyle(FPInk.hint)
                        } else {
                            Text("正在找你在哪…").font(FPInk.serif(15)).foregroundStyle(FPInk.hint)
                        }
                    }
                }
                .padding(.top, 16)
                FPHair().padding(.vertical, 14)
                TextField("写一句话", text: $text, axis: .vertical)
                    .font(FPInk.serif(15)).lineSpacing(9).foregroundStyle(FPInk.txt)
                    .lineLimit(3...8).focused($typing)
                HStack(alignment: .bottom, spacing: 12) {
                    if let img = image {
                        Image(uiImage: img).resizable().scaledToFill().frame(width: 96, height: 96)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .shadow(color: .black.opacity(0.2), radius: 10, y: 8)
                            .rotationEffect(.degrees(-2))
                            .overlay(alignment: .topTrailing) {
                                Button { image = nil } label: {
                                    Image(systemName: "xmark.circle.fill").font(.system(size: 18)).foregroundStyle(.white, FPInk.ink.opacity(0.7))
                                }.offset(x: 6, y: -6)
                            }
                    }
                    Button { camera = true } label: { addTile("camera", "拍照") }.buttonStyle(.plain)
                    PhotosPicker(selection: $pick, matching: .images) { addTile("photo", "相册") }
                }
                .padding(.top, 14)
                HStack {
                    Text("同时投到主聊天").font(FPInk.serif(13.5)).tracking(1.6).foregroundStyle(FPInk.txt)
                    Spacer()
                    Toggle("", isOn: $toChat).labelsHidden().tint(FPInk.ink)
                }
                .padding(.top, 22)
                Text(net.online ? "按写下的这一刻投过去" : "没网先存着，有网了自动投过去")
                    .font(FPInk.serif(11)).foregroundStyle(FPInk.sub).padding(.top, 4)
                Button {
                    let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && image == nil
                    guard !empty else { return }
                    typing = false
                    store.addNote(text: text, image: image, toChat: toChat)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.7)) { folding = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { dismiss() }
                } label: {
                    Text("留 下").font(FPInk.serif(15)).tracking(6).foregroundStyle(Color(red: 0.957, green: 0.957, blue: 0.949))
                        .frame(maxWidth: .infinity).frame(height: 50).background(Capsule().fill(FPInk.ink))
                }
                .buttonStyle(.plain)
                .padding(.top, 16)
            }
            .padding(.horizontal, 22).padding(.bottom, 30)
            // 点「留下」：整张纸对折一下，缩成一个点钉到地图上
            .rotation3DEffect(.degrees(folding ? 70 : 0), axis: (x: 1, y: 0, z: 0), anchor: .top)
            .scaleEffect(folding ? 0.2 : 1, anchor: .top)
            .opacity(folding ? 0 : 1)
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear { store.touch() }
        .onChange(of: pick) { _, item in
            guard let item else { return }
            Task { if let d = try? await item.loadTransferable(type: Data.self), let ui = UIImage(data: d) { image = ui }; pick = nil }
        }
        .fullScreenCover(isPresented: $camera) { FPCamera(image: $image).ignoresSafeArea() }
    }
}

extension FPNoteSheet {
    fileprivate func addTile(_ icon: String, _ label: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 17, weight: .light)).foregroundStyle(FPInk.hint)
            Text(label).font(FPInk.serif(12)).tracking(2.4).foregroundStyle(FPInk.sub)
        }
        .frame(width: 80, height: 96)
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(style: StrokeStyle(lineWidth: 1, dash: [4, 3])).foregroundStyle(FPInk.hint.opacity(0.6)))
    }
}

private struct FPCompass: View {
    var body: some View {
        Canvas { ctx, size in
            let c = CGPoint(x: size.width / 2, y: size.height / 2), r = min(size.width, size.height) / 2 - 2
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(Color(red: 90/255, green: 94/255, blue: 104/255).opacity(0.35)), lineWidth: 1)
            for a in stride(from: 0.0, to: 360.0, by: 30.0) {
                let rad = a * .pi / 180, r1 = a.truncatingRemainder(dividingBy: 90) == 0 ? r - 7 : r - 4
                ctx.stroke(Path { $0.move(to: .init(x: c.x + sin(rad) * r1, y: c.y - cos(rad) * r1)); $0.addLine(to: .init(x: c.x + sin(rad) * (r - 1), y: c.y - cos(rad) * (r - 1))) },
                           with: .color(Color(red: 90/255, green: 94/255, blue: 104/255).opacity(0.5)), lineWidth: 1)
            }
            ctx.fill(Path { $0.move(to: .init(x: c.x, y: c.y - r + 9)); $0.addLine(to: .init(x: c.x + 4, y: c.y)); $0.addLine(to: .init(x: c.x, y: c.y - 3)); $0.addLine(to: .init(x: c.x - 4, y: c.y)); $0.closeSubpath() }, with: .color(FPInk.red))
            ctx.fill(Path { $0.move(to: .init(x: c.x, y: c.y + r - 9)); $0.addLine(to: .init(x: c.x + 4, y: c.y)); $0.addLine(to: .init(x: c.x, y: c.y + 3)); $0.addLine(to: .init(x: c.x - 4, y: c.y)); $0.closeSubpath() }, with: .color(FPInk.hint.opacity(0.6)))
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - 2, y: c.y - 2, width: 4, height: 4)), with: .color(.white))
        }
    }
}

/// 系统相机拍一张（没网也能拍）
private struct FPCamera: UIViewControllerRepresentable {
    @Binding var image: UIImage?
    @Environment(\.dismiss) private var dismiss
    func makeCoordinator() -> Coord { Coord(self) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let p = UIImagePickerController()
        p.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        p.delegate = context.coordinator
        return p
    }
    func updateUIViewController(_ vc: UIImagePickerController, context: Context) {}
    final class Coord: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: FPCamera
        init(_ p: FPCamera) { parent = p }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            parent.image = info[.originalImage] as? UIImage
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

// MARK: - 游记：左右翻

private struct FPJournalBook: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = FootprintStore.shared
    @State private var writing = false
    @State private var page: Int? = 0

    var body: some View {
        ZStack(alignment: .top) {
            Color(red: 0.933, green: 0.937, blue: 0.933).ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left").font(.system(size: 15)).foregroundStyle(FPInk.ink).frame(width: 40, height: 40).fpGlass(20)
                    }.buttonStyle(.plain)
                    Spacer()
                    Button { writing = true } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "pencil").font(.system(size: 13))
                            Text("写一篇").font(FPInk.serif(13)).tracking(3)
                        }
                        .foregroundStyle(FPInk.ink).padding(.horizontal, 16).frame(height: 40).fpGlass(20)
                    }.buttonStyle(.plain)
                }
                .padding(.horizontal, 20).padding(.top, TripSafe.top + 2)
                Text("journal").font(FPInk.pin(44)).foregroundStyle(Color(red: 0.31, green: 0.33, blue: 0.36)).padding(.top, 2)
                Text("游 记").font(FPInk.serif(12)).tracking(7).foregroundStyle(FPInk.sub)
                if store.journals.isEmpty {
                    Spacer()
                    Text("还没写过。走完一趟点「写进游记」，或者右上角写一篇").font(FPInk.serif(13)).foregroundStyle(FPInk.sub)
                        .multilineTextAlignment(.center).padding(.horizontal, 40)
                    Spacer()
                } else {
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 14) {
                            ForEach(Array(store.journals.enumerated()), id: \.element.id) { i, j in
                                FPJournalCard(j: j)
                                    .containerRelativeFrame(.horizontal, count: 10, span: 8, spacing: 14)
                                    // 翻过去的卡侧着转开、缩一点
                                    .scrollTransition(.interactive, axis: .horizontal) { v, phase in
                                        v.rotation3DEffect(.degrees(phase.value * -26), axis: (x: 0, y: 1, z: 0))
                                            .scaleEffect(1 - abs(phase.value) * 0.1)
                                            .opacity(1 - abs(phase.value) * 0.25)
                                    }
                                    .id(i)
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.viewAligned)
                    .scrollPosition(id: $page)
                    .contentMargins(.horizontal, 39, for: .scrollContent)
                    .scrollIndicators(.hidden)
                    .padding(.top, 26)
                    Text("\((page ?? 0) + 1) / \(store.journals.count)").font(FPInk.corm(15)).tracking(3).foregroundStyle(FPInk.hint).padding(.vertical, 18)
                }
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .task { await store.loadRemote() }
        .fullScreenCover(isPresented: $writing, onDismiss: { Task { await store.loadRemote() } }) {
            FPJournalEditor(trackID: nil, place: "").fpLight()
        }
    }
}

private struct FPJournalCard: View {
    let j: FPJournal
    private var thumbs: [String] {
        let fromNotes: [String] = (j.track?.notes ?? []).map { $0.photo }.filter { !$0.isEmpty }
        let more: [String] = Array(j.photos.dropFirst())
        return Array((fromNotes + more).prefix(4))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottomTrailing) {
                if let p = j.photos.first, let u = FPImage.url(p) {
                    CachedImage(url: u) { $0.resizable().scaledToFill() } placeholder: { Color(red: 0.9, green: 0.905, blue: 0.91) }
                        .frame(height: 210).frame(maxWidth: .infinity).clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .shadow(color: .black.opacity(0.18), radius: 12, y: 8)
                } else if let t = j.track {
                    FPPaper(proj: nil).overlay(FPMiniLine(coords: t.line, width: 2, marks: true).padding(30))
                        .frame(height: 210).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                if let t = j.track, !j.photos.isEmpty {
                    FPMiniLine(coords: t.line, width: 1.4).padding(12).frame(width: 66, height: 66)
                        .background(Circle().fill(.white.opacity(0.95)).shadow(color: .black.opacity(0.18), radius: 6, y: 3))
                        .offset(x: -6, y: 26)
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Text(j.title).font(FPInk.serif(16)).tracking(2.8).foregroundStyle(FPInk.ink).lineLimit(1)
                Spacer()
                Text(FPTime.parse(j.created).map { FPTime.md($0) } ?? "").font(FPInk.corm(13)).foregroundStyle(FPInk.hint)
            }
            .padding(.top, 20)
            ScrollView {
                Text(j.body).font(FPInk.serif(13.5)).lineSpacing(10).foregroundStyle(FPInk.txt).frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
            .padding(.top, 10)
            if !thumbs.isEmpty {
                HStack(spacing: 8) {
                    Text("notes").font(FPInk.ital(12)).foregroundStyle(FPInk.hint)
                    ForEach(Array(thumbs.enumerated()), id: \.offset) { i, p in
                        if let u = FPImage.url(p) {
                            CachedImage(url: u) { $0.resizable().scaledToFill() } placeholder: { Color.white }
                                .frame(width: 40, height: 40).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .shadow(color: .black.opacity(0.16), radius: 4, y: 3).rotationEffect(.degrees(i % 2 == 0 ? -3 : 2))
                        }
                    }
                }
                .padding(.top, 12)
            }
            FPHair().padding(.top, 12).padding(.bottom, 10)
            HStack {
                Text([j.place, j.track.map { FPTime.km($0.dist) + " km" } ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                Spacer()
                if let t = j.track { Text("纸条 \(t.notes.count)") }
            }
            .font(FPInk.serif(11)).tracking(0.8).foregroundStyle(FPInk.sub)
        }
        .padding(14)
        .frame(height: 470)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.white.opacity(0.93)))
        .shadow(color: Color(red: 40/255, green: 44/255, blue: 54/255).opacity(0.16), radius: 20, y: 18)
    }
}

/// 写一篇：标题、正文、几张照片；从路线详情进来的自动挂上那一趟
private struct FPJournalEditor: View {
    let trackID: Int?
    let place: String
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var body_ = ""
    @State private var picks: [PhotosPickerItem] = []
    @State private var images: [UIImage] = []
    @State private var saving = false
    @State private var note = ""

    var body: some View {
        ZStack(alignment: .top) {
            Color(red: 0.965, green: 0.965, blue: 0.96).ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Button("取消") { dismiss() }.font(FPInk.serif(14)).foregroundStyle(FPInk.hint)
                        Spacer()
                        Button(saving ? "存着…" : "存下") { Task { await save() } }
                            .font(FPInk.serif(14)).foregroundStyle(FPInk.ink).disabled(saving)
                    }
                    .padding(.top, TripSafe.top + 12)
                    Text("journal").font(FPInk.pin(34)).foregroundStyle(Color(red: 0.31, green: 0.33, blue: 0.36)).padding(.top, 14)
                    TextField("起个名字", text: $title).font(FPInk.serif(18)).tracking(2).padding(.top, 14)
                    FPHair().padding(.vertical, 12)
                    TextField("今天走到哪、看见什么…", text: $body_, axis: .vertical).font(FPInk.serif(15)).lineSpacing(10).lineLimit(8...40)
                    ScrollView(.horizontal) {
                        HStack(spacing: 10) {
                            ForEach(Array(images.enumerated()), id: \.offset) { _, img in
                                Image(uiImage: img).resizable().scaledToFill().frame(width: 84, height: 84)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)).shadow(color: .black.opacity(0.16), radius: 6, y: 4)
                            }
                            PhotosPicker(selection: $picks, maxSelectionCount: 9, matching: .images) {
                                VStack(spacing: 4) { Text("+").font(FPInk.corm(22)); Text("照片").font(FPInk.serif(11)) }
                                    .foregroundStyle(FPInk.hint).frame(width: 84, height: 84)
                                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(style: StrokeStyle(lineWidth: 1, dash: [4, 3])).foregroundStyle(FPInk.hint.opacity(0.6)))
                            }
                        }
                        .padding(.vertical, 8)
                    }
                    .padding(.top, 18)
                    if !note.isEmpty { Text(note).font(FPInk.serif(12)).foregroundStyle(FPInk.red).padding(.top, 10) }
                }
                .padding(.horizontal, 22).padding(.bottom, 40)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .onChange(of: picks) { _, items in
            Task {
                var out: [UIImage] = []
                for it in items { if let d = try? await it.loadTransferable(type: Data.self), let u = UIImage(data: d) { out.append(u) } }
                images = out
            }
        }
    }

    private func save() async {
        let b = body_.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !b.isEmpty else { note = "写几句再存"; return }
        saving = true; defer { saving = false }
        var rels: [String] = []
        for img in images {
            guard let data = FootprintStore.shrink(img) else { continue }
            var req = URLRequest(url: AlcoveAPI.fullURL("/api/trip/upload?id=0&kind=journal&ext=jpg"))
            req.httpMethod = "POST"; req.setValue("image/jpeg", forHTTPHeaderField: "Content-Type"); req.httpBody = data
            guard let resp = try? await AlcoveAPI.session.data(for: req),
                  let j = try? JSONSerialization.jsonObject(with: resp.0) as? [String: Any], let rel = j["path"] as? String else {
                note = "照片没传上去，可能没网。有网了再存"; return
            }
            rels.append(rel)
        }
        var body: [String: Any] = ["op": "add", "title": title, "body": b, "place": place, "photos": rels]
        if let t = trackID { body["track_id"] = t }
        guard let j = try? await AlcoveAPI.postRaw("/api/trip/journal", body: body), (j["ok"] as? Bool) == true else {
            note = "没存上，可能没网。有网了再存"; return
        }
        await FootprintStore.shared.loadRemote()
        dismiss()
    }
}

// MARK: - 主聊天里的两张卡

struct FootnoteChatCard: Codable, Equatable {
    var id: Int?
    var note: String?
    var photo: String?
    var lat: Double?
    var lon: Double?
    var alt: Double?
    var place: String?
    var ts: String?
    var text: String?
}

struct FootprintChatCard: Codable, Equatable {
    var id: Int?
    var title: String?
    var place: String?
    var started: String?
    var ended: String?
    var secs: Double?
    var dist: Double?
    var climb: Double?
    var line: [[Double]]?
    var notes: Int?
    var text: String?
    var coords: [CLLocationCoordinate2D] { (line ?? []).compactMap { $0.count >= 2 ? .init(latitude: $0[0], longitude: $0[1]) : nil } }
    static func == (a: FootprintChatCard, b: FootprintChatCard) -> Bool { a.id == b.id && a.started == b.started && a.line == b.line }
}

extension ChatMessage {
    var footnoteCard: FootnoteChatCard? {
        guard let raw = Self.taggedBody(text, tag: "FOOTNOTE_CARD"), let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(FootnoteChatCard.self, from: data)
    }
    var footprintCard: FootprintChatCard? {
        guard let raw = Self.taggedBody(text, tag: "FOOTPRINT_CARD"), let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(FootprintChatCard.self, from: data)
    }
}

struct FootnoteMessageCard: View {
    let card: FootnoteChatCard
    let isUser: Bool
    @State private var snap: UIImage?
    @State private var showTrack: FPDetailTarget?
    private let w: CGFloat = 276

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                if let s = snap { Image(uiImage: s).resizable().scaledToFill() } else { FPPaper(proj: nil) }
                if card.lat != nil {
                    ZStack {
                        Circle().fill(FPInk.red.opacity(0.12)).frame(width: 28, height: 28)
                        Image(systemName: "mappin").font(.system(size: 20, weight: .semibold)).foregroundStyle(FPInk.red).offset(y: -12)
                    }
                }
            }
            .frame(width: w - 24, height: 140).clipped()
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            HStack(alignment: .top, spacing: 10) {
                if let p = card.photo, let u = FPImage.url(p) {
                    Group {
                        if u.isFileURL, let img = UIImage(contentsOfFile: u.path) {
                            Image(uiImage: img).resizable().scaledToFill()
                        } else {
                            CachedImage(url: u) { $0.resizable().scaledToFill() } placeholder: { Color(red: 0.9, green: 0.905, blue: 0.91) }
                        }
                    }
                    .frame(width: 74, height: 74).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(color: .black.opacity(0.18), radius: 6, y: 4)
                }
                Text(card.note ?? "").font(FPInk.serif(13.5)).lineSpacing(7).foregroundStyle(FPInk.txt)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.top, 12)
            FPHair().padding(.top, 12).padding(.bottom, 9)
            HStack(spacing: 5) {
                Image(systemName: "mappin.circle.fill").font(.system(size: 11)).foregroundStyle(FPInk.red)
                Text((card.place ?? "").isEmpty ? "地名等有网再补" : card.place!).font(FPInk.serif(11)).foregroundStyle(FPInk.hint).lineLimit(1)
                Spacer()
                if let la = card.lat, let lo = card.lon {
                    Text(String(format: "%.4fN %.4fE", la, lo)).font(FPInk.corm(12)).foregroundStyle(FPInk.hint)
                }
            }
        }
        .padding(12)
        .frame(width: w)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.white.opacity(0.9)))
        .shadow(color: Color(red: 40/255, green: 44/255, blue: 54/255).opacity(0.13), radius: 15, y: 12)
        .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
        .task(id: card.lat ?? 0) {
            guard let la = card.lat, let lo = card.lon else { return }
            snap = await FPSnapshot.shared.make([.init(latitude: la, longitude: lo)], size: CGSize(width: w - 24, height: 140), pad: 0.5)?.0
        }
    }
}

struct FootprintMessageCard: View {
    let card: FootprintChatCard
    let isUser: Bool
    @State private var open: FPDetailTarget?
    var body: some View {
        Button { if let id = card.id, id > 0 { open = .remote(id) } } label: {
            HStack(spacing: 14) {
                FPMiniLine(coords: card.coords, width: 1.8, marks: true).frame(width: 80, height: 96)
                VStack(alignment: .leading, spacing: 0) {
                    Text([card.title, card.place].compactMap { $0 }.first { !$0.isEmpty } ?? "走了一趟")
                        .font(FPInk.serif(14.5)).tracking(2).foregroundStyle(FPInk.ink).lineLimit(1)
                    Text(times).font(FPInk.corm(12)).foregroundStyle(FPInk.hint).padding(.top, 3)
                    FPHair().padding(.vertical, 8)
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        HStack(alignment: .firstTextBaseline, spacing: 2) { Text(FPTime.km(card.dist ?? 0)).font(FPInk.corm(22)); Text("km").font(FPInk.ital(11)).foregroundStyle(FPInk.hint) }
                        HStack(alignment: .firstTextBaseline, spacing: 2) { Text("\(Int(card.climb ?? 0))").font(FPInk.corm(22)); Text("m↑").font(FPInk.ital(11)).foregroundStyle(FPInk.hint) }
                    }
                    .foregroundStyle(FPInk.ink)
                    if let n = card.notes, n > 0 {
                        Text("纸条 \(n) 张 · 点开看路线").font(FPInk.serif(11)).foregroundStyle(FPInk.sub).padding(.top, 4)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            .frame(width: 276)
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.white.opacity(0.9)))
            .shadow(color: Color(red: 40/255, green: 44/255, blue: 54/255).opacity(0.13), radius: 15, y: 12)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
        .fullScreenCover(item: $open) { d in FPTrackDetail(target: d).fpLight() }
    }
    private var times: String {
        guard let a = card.started.flatMap(FPTime.parse) else { return "" }
        let b = card.ended.flatMap(FPTime.parse) ?? a
        return "\(FPTime.md(a))  \(FPTime.hm(a)) — \(FPTime.hm(b))"
    }
}
