import SwiftUI
import PhotosUI

// 1126 #6134 群聊：只有陈霁、陈璟、隅三个人，不用艾特，谁说的另外两个都看得见（后台 group_room.py，/api/group/*）。
// 1129 #6455 她：「把这套主题（糖玻璃）直接套用到群聊；你跟他的对话以后全部显示在群聊里；给你加设置气泡颜色和头像，群聊右上角加一个设置」——
// 整页照主聊天糖玻璃：外圈壁纸（糖玻璃那张）＋中间磨砂玻璃卡（FrostedWallLens）＋亮面糖果按钮＋代码画的果冻气泡（SugarBubble）。
// 隅和陈璟用 yu.py 私下说的话也记进 group.db（只记不叫），她在这里看得见。
// 头像、气泡颜色三个人各管各的（GroupLook，存在本机），右上角齿轮进设置。

/// 1229 #8357 她：「就正常聊天页面啊」——育儿室不另做样子，跟群聊共用这一页：home 是陈霁、陈璟、隅，xixi 是陈霁、陈璟、晞晞
enum GroupRoom {
    case home, xixi
    var people: [String] { self == .xixi ? ["ji", "jing", "xi"] : GroupLook.people }
}

struct GroupRecord: Identifiable, Equatable {
    let id: Int
    let ts: String
    let who: String       // ji / jing / yu
    let name: String
    let text: String
    let attachmentURL: String?
    var kind = ""         // 只有晞晞那页用：letter 是她寄来的信

    var isMine: Bool { who == "ji" }
    var date: Date? { GroupRecord.parse(ts) }

    private static let isoMs: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()
    static func parse(_ s: String) -> Date? { isoMs.date(from: s) ?? iso.date(from: s) }
}

@MainActor
final class GroupChatStore: ObservableObject {
    @Published var records: [GroupRecord] = []
    @Published var name = "三心一意"
    @Published var sending = false
    /// 晞晞那页：她回一句要等几秒，先把陈霁这句和一个「…」摆上去，回话到了再换成后台那份
    @Published private var pending: [GroupRecord] = []
    private var timer: Task<Void, Never>?
    let room: GroupRoom

    init(room: GroupRoom = .home) {
        self.room = room
        if room == .xixi { name = "晞晞" }
    }

    var shown: [GroupRecord] { records + pending }

    func start() {
        timer?.cancel()
        timer = Task { [weak self] in
            while !Task.isCancelled {
                await self?.poll()
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    func stop() { timer?.cancel(); timer = nil }

    func poll() async {
        let since = records.last?.id ?? 0
        if room == .xixi { await pollXixi(since: since); return }
        guard let obj = try? await AlcoveAPI.getRaw("/api/group/poll?since=\(since)") else { return }
        if let n = obj["name"] as? String, !n.isEmpty, n != name { name = n }
        let rows = (obj["records"] as? [[String: Any]] ?? []).compactMap { r -> GroupRecord? in
            guard let id = r["id"] as? Int else { return nil }
            return GroupRecord(id: id, ts: r["ts"] as? String ?? "", who: r["who"] as? String ?? "",
                               name: r["name"] as? String ?? "", text: r["text"] as? String ?? "",
                               attachmentURL: r["attachment_url"] as? String)
        }
        let known = Set(records.map(\.id))
        let fresh = rows.filter { !known.contains($0.id) }
        if !fresh.isEmpty { records.append(contentsOf: fresh) }
    }

    func send(_ text: String) async -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        if room == .xixi { return await xixi("/api/nursery/say", ["text": t], showing: t) }
        sending = true
        defer { sending = false }
        guard let obj = try? await AlcoveAPI.postRaw("/api/group/send", body: ["who": "ji", "text": t]),
              obj["ok"] as? Bool == true else { return false }
        await poll()
        return true
    }

    // MARK: 晞晞那页（/api/nursery/*）

    private func pollXixi(since: Int) async {
        guard let obj = try? await AlcoveAPI.getRaw("/api/nursery/feed?since=\(since)") else { return }
        let rows = (obj["items"] as? [[String: Any]] ?? []).compactMap { r -> GroupRecord? in
            guard let id = r["id"] as? Int else { return nil }
            let kind = r["kind"] as? String ?? ""
            if kind == "birth" || kind.hasPrefix("cli:") { return nil }
            var who = ["mama": "ji", "papa": "jing", "child": "xi"][r["who"] as? String ?? ""] ?? "note"
            let isLetter = kind == "event:nursery.letter"
            // 回家、搬走这些旁白，抱抱摸摸这些动作，都是中间一行小字
            if kind.hasPrefix("act:") || (kind.hasPrefix("event:") && !isLetter) { who = "note" }
            return GroupRecord(id: id, ts: (r["ts"] as? String ?? "") + "+08:00", who: who, name: "",
                               text: r["text"] as? String ?? "", attachmentURL: nil, kind: isLetter ? "letter" : "")
        }
        let known = Set(records.map(\.id))
        let fresh = rows.filter { !known.contains($0.id) }
        if !fresh.isEmpty { records.append(contentsOf: fresh) }
    }

    /// 说话、抱抱、写信都走这里
    func xixi(_ path: String, _ body: [String: Any], showing: String? = nil) async -> Bool {
        guard !sending else { return false }
        sending = true
        let now = ISO8601DateFormatter().string(from: Date())
        var wait: [GroupRecord] = []
        if let showing { wait.append(GroupRecord(id: Int.max - 1, ts: now, who: "ji", name: "", text: showing, attachmentURL: nil)) }
        if path != "/api/nursery/write" { wait.append(GroupRecord(id: Int.max, ts: now, who: "xi", name: "", text: "…", attachmentURL: nil)) }
        pending = wait
        let obj = try? await AlcoveAPI.postRaw(path, body: body)
        await poll()
        pending = []
        sending = false
        return obj?["ok"] as? Bool == true
    }

    func rename(_ newName: String) async {
        let n = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        if let obj = try? await AlcoveAPI.postRaw("/api/group/name", body: ["name": n]),
           let saved = obj["name"] as? String {
            name = saved
        }
    }
}

/// 群聊里三个人的头像、气泡颜色（本机存）。头像没单独换过：她用自己的头像、陈璟用聊天页他的头像；隅默认一个写着「隅」的小圆
enum GroupLook {
    static let people = ["ji", "jing", "yu"]
    static let names = ["ji": "陈霁", "jing": "陈璟", "yu": "隅", "xi": "晞晞"]
    static let stampKey = "groupLookStamp"
    static func avatarKey(_ who: String) -> String { "groupAvatar." + who }
    /// 1129 #6483 白天黑夜各一套
    static func bubbleKey(_ who: String) -> String { "groupBubble." + (AlcoveAppearance.isDark ? "night." : "") + who }

    /// 隅没调过也给一点淡蓝，跟陈璟的灰分开
    static let yuDefault = Color(red: 0xB7/255, green: 0xCF/255, blue: 0xEA/255)

    /// 晞晞没调过是淡紫，跟陈霁的粉、陈璟的灰都分得开
    static let xiDefault = Color(red: 0xD6/255, green: 0xCB/255, blue: 0xF0/255)

    static func tint(_ who: String) -> Color? {
        if let hex = UserDefaults.standard.string(forKey: bubbleKey(who)), let c = Color(hexString: hex) { return c }
        if who == "xi" { return xiDefault }
        return who == "yu" ? yuDefault : nil
    }
    /// 设置页色盘上显示的颜色（没调过时给个看着像原样的）
    static func pickerColor(_ who: String) -> Color {
        if let c = tint(who) { return c }
        return who == "ji" ? Color(red: 0xF4/255, green: 0xC6/255, blue: 0xDE/255) : Color(red: 0xE6/255, green: 0xE6/255, blue: 0xE6/255)
    }
    static func setTint(_ c: Color?, for who: String) {
        if let c, let hex = c.hexString { UserDefaults.standard.set(hex, forKey: bubbleKey(who)) }
        else { UserDefaults.standard.removeObject(forKey: bubbleKey(who)) }
        bump()
    }

    static func avatar(_ who: String) -> UIImage? {
        let d = UserDefaults.standard
        var s = d.string(forKey: avatarKey(who)) ?? ""
        if s.isEmpty { s = d.string(forKey: who == "ji" ? "userAvatarDataURL" : (who == "jing" ? "assistantAvatarDataURL" : "")) ?? "" }
        return decode(s)
    }
    static func setAvatar(_ img: UIImage?, for who: String) {
        if let img, let url = dataURL(img) { UserDefaults.standard.set(url, forKey: avatarKey(who)) }
        else { UserDefaults.standard.removeObject(forKey: avatarKey(who)) }
        bump()
    }
    static func bump() { UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: stampKey) }

    private static var cache: [Int: UIImage] = [:]
    private static func decode(_ value: String) -> UIImage? {
        guard !value.isEmpty else { return nil }
        let key = value.hashValue
        if let hit = cache[key] { return hit }
        let payload = value.split(separator: ",", maxSplits: 1).last.map(String.init) ?? value
        guard let img = Data(base64Encoded: payload).flatMap(UIImage.init(data:)) else { return nil }
        cache[key] = img
        return img
    }
    private static func dataURL(_ img: UIImage) -> String? {
        let side: CGFloat = 240
        let scale = side / max(1, min(img.size.width, img.size.height))
        let size = CGSize(width: img.size.width * scale, height: img.size.height * scale)
        let out = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            img.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        }
        guard let data = out.jpegData(compressionQuality: 0.85) else { return nil }
        return "data:image/jpeg;base64," + data.base64EncodedString()
    }
}

/// 群聊自己的壁纸（只在群聊里用，不碰主聊天）：存在手机文稿里，白天黑夜各一张
enum GroupWall {
    static func url(night: Bool) -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(night ? "group_wall_night.jpg" : "group_wall_day.jpg")
    }
    static func has(night: Bool) -> Bool { FileManager.default.fileExists(atPath: url(night: night).path) }

    /// 群聊里现在真挂着的是哪张群聊壁纸：黑夜没换过借白天那张；两张都没换过是 nil（挂的是糖玻璃那张）
    static func shown(night: Bool) -> Bool? {
        if night && has(night: true) { return true }
        return has(night: false) ? false : nil
    }

    /// 群聊里现在挂着的那张原图（糊之前）：群聊自己换过的优先，黑夜没有借白天，再没有就是糖玻璃那张，最后粉波点
    static func shownImage(night: Bool) -> UIImage? {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let sugarNight = docs.appendingPathComponent(ChatWallpaperStore.fileName(for: "sugar-dark")).path
        let sugarDay = docs.appendingPathComponent(ChatWallpaperStore.fileName(for: "sugar")).path
        return (night ? UIImage(contentsOfFile: url(night: true).path) : nil)
            ?? UIImage(contentsOfFile: url(night: false).path)
            ?? (night ? UIImage(contentsOfFile: sugarNight) : nil)
            ?? UIImage(contentsOfFile: sugarDay) ?? UIImage(named: "SugarWallDots")
    }
    private static func toneKey(night: Bool) -> String { night ? "groupWallTone.night" : "groupWallTone.day" }

    private static func pickKey(night: Bool) -> String { night ? "groupWallPick.night" : "groupWallPick.day" }

    /// 她在壁纸上亲手取的颜色（RGB 原样存，按钮身子就是这个颜色）
    static func picked(night: Bool) -> Color? {
        guard let v = UserDefaults.standard.array(forKey: pickKey(night: night)) as? [Double], v.count == 3 else { return nil }
        return Color(red: v[0], green: v[1], blue: v[2])
    }
    static func setPick(_ c: UIColor?, night: Bool) {
        guard let c else { UserDefaults.standard.removeObject(forKey: pickKey(night: night)); return }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        UserDefaults.standard.set([Double(r), Double(g), Double(b)], forKey: pickKey(night: night))
    }

    /// 取色做成的亮面按钮：身子（g2）就是取的那个颜色一点不改；顶上亮光、下沿、边线照原来粉按钮各段比身子亮多少暗多少来配，
    /// 颜色浅的时候字换深色，不然白字看不见
    static func gloss(for p: Color) -> SugarPalette.Gloss {
        let pk = SugarPalette.pink, base = max(0.01, SugarHue.lum(pk.g2)), l = SugarHue.lum(p)
        func t(_ c: Color) -> Color { SugarHue.setLum(p, min(1, l * SugarHue.lum(c) / base)) }
        let light = l > 0.72
        return SugarPalette.Gloss(g1: t(pk.g1), g2: p, g3: t(pk.g3), g4: t(pk.g4), border: t(pk.border),
                                  fg: light ? SugarPalette.ink : .white,
                                  fgShadow: light ? Color.white.opacity(0.6) : SugarHue.setLum(p, l * 0.6).opacity(0.35),
                                  stripeA: t(pk.stripeA), stripeB: t(pk.stripeB))
    }

    /// 群聊按钮：她取过色就用取的；没取过跟着这张壁纸的大体色调（只拿色相，亮面样子不动），壁纸几乎没颜色就走灰那套
    static func gloss(night: Bool) -> SugarPalette.Gloss? {
        if let p = picked(night: night) { return gloss(for: p) }
        guard let w = shown(night: night), let v = UserDefaults.standard.array(forKey: toneKey(night: w)) as? [Double], v.count == 3 else { return nil }
        if v[1] < 0 {   // 灰：v[2] 是亮度
            return SugarHue.grayGloss(Color(white: min(0.92, max(0.35, v[2]))))
        }
        let p = Color(hue: v[0], saturation: v[1], brightness: 0.85)
        if night {
            let b = SugarPalette.black
            func t(_ c: Color, _ sat: Double) -> Color { SugarHue.tint(c, like: p, saturation: sat) }
            return SugarPalette.Gloss(g1: t(b.g1, 0.10), g2: t(b.g2, 0.14), g3: t(b.g3, 0.18), g4: t(b.g4, 0.14),
                                      border: t(b.border, 0.25), fg: b.fg, fgShadow: b.fgShadow,
                                      stripeA: t(b.stripeA, 0.25), stripeB: t(b.stripeB, 0.2))
        }
        let pk = SugarPalette.pink
        func t(_ c: Color) -> Color { SugarHue.setLum(p, SugarHue.lum(c)) }
        return SugarPalette.Gloss(g1: t(pk.g1), g2: t(pk.g2), g3: t(pk.g3), g4: t(pk.g4), border: t(pk.border), fg: pk.fg,
                                  fgShadow: t(pk.fgShadow), stripeA: t(pk.stripeA), stripeB: t(pk.stripeB))
    }

    /// 打字框粉边、光标、占位字、内阴影这些粉色点缀：群聊换过壁纸就跟群聊按钮同一个色调（只看群聊自己的，不碰全局按钮色）；
    /// 没换过就用原来那个（fallback，跟着外观里的按钮色）
    static func follow(_ base: Color, fallback: Color) -> Color {
        let night = AlcoveAppearance.isDark
        if let p = picked(night: night) { return SugarHue.setLum(p, SugarHue.lum(base)).opacity(SugarHue.rgba(base).a) }
        guard let w = shown(night: night), let v = UserDefaults.standard.array(forKey: toneKey(night: w)) as? [Double], v.count == 3 else { return fallback }
        let a = SugarHue.rgba(base).a
        if v[1] < 0 { return Color(white: SugarHue.lum(base), opacity: a) }
        return SugarHue.setLum(Color(hue: v[0], saturation: v[1], brightness: 0.85), SugarHue.lum(base)).opacity(a)
    }
    static func rgb(_ v: UInt32) -> Color {
        Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }

    /// 缩成 32×32 量色调：太白、太黑、太灰的点不算，越鲜艳的点算得越重，色相按圆周平均
    private static func tone(of image: UIImage) -> [Double] {
        let n = 32
        // 自己开一块固定 RGBA 排布的画布再画进去，不靠系统图片的字节顺序（有的是 BGRA）
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let src = image.cgImage else { return [0, -1, 0.75] }
        let drew: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(src, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        guard drew else { return [0, -1, 0.75] }
        // 色环分 24 格，每个有颜色的点往自己那格投票（越鲜艳越亮票越重）；挑票最多的那一片（那格连同左右两格），
        // 只在这一片里平均——不把蓝和黄这种不相干的颜色平均成一个图里没有的绿
        let bins = 24
        var bx = [Double](repeating: 0, count: bins), by = bx, bw = bx, bs = bx
        var lsum = 0.0, cnt = 0.0, wall = 0.0
        for j in 0..<n {
            for i in 0..<n {
                let o = (j * n + i) * 4
                let r = Double(px[o]) / 255, g = Double(px[o + 1]) / 255, b = Double(px[o + 2]) / 255
                lsum += 0.3 * r + 0.59 * g + 0.11 * b; cnt += 1
                var h: CGFloat = 0, sa: CGFloat = 0, br: CGFloat = 0, a: CGFloat = 0
                UIColor(red: r, green: g, blue: b, alpha: 1).getHue(&h, saturation: &sa, brightness: &br, alpha: &a)
                guard sa > 0.12, br > 0.18 else { continue }
                let w = Double(sa) * Double(br)
                let k = min(bins - 1, Int(Double(h) * Double(bins)))
                bx[k] += cos(Double(h) * 2 * .pi) * w; by[k] += sin(Double(h) * 2 * .pi) * w
                bw[k] += w; bs[k] += Double(sa) * w; wall += w
            }
        }
        guard wall > Double(n * n) * 0.02 else { return [0, -1, cnt > 0 ? lsum / cnt : 0.75] }
        func near(_ k: Int) -> [Int] { [(k + bins - 1) % bins, k, (k + 1) % bins] }
        let best = (0..<bins).max { a, b in near(a).reduce(0.0) { $0 + bw[$1] } < near(b).reduce(0.0) { $0 + bw[$1] } } ?? 0
        let x = near(best).reduce(0.0) { $0 + bx[$1] }, y = near(best).reduce(0.0) { $0 + by[$1] }
        let w = near(best).reduce(0.0) { $0 + bw[$1] }, sw = near(best).reduce(0.0) { $0 + bs[$1] }
        var hue = atan2(y, x) / (2 * .pi); if hue < 0 { hue += 1 }
        return [hue, min(0.85, max(0.3, sw / max(w, 1e-6))), 0]
    }

    static func set(_ image: UIImage?, night: Bool) {
        let u = url(night: night)
        UserDefaults.standard.removeObject(forKey: pickKey(night: night))   // 换了壁纸，上一张取的色作废
        if !night && !has(night: true) { UserDefaults.standard.removeObject(forKey: pickKey(night: true)) }   // 黑夜借的是白天这张
        guard let image else {
            try? FileManager.default.removeItem(at: u)
            UserDefaults.standard.removeObject(forKey: toneKey(night: night))
            return
        }
        UserDefaults.standard.set(tone(of: image), forKey: toneKey(night: night))
        let side = max(image.size.width, image.size.height)
        let scale = side > 2400 ? 2400 / side : 1
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let out = UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        try? out.jpegData(compressionQuality: 0.9)?.write(to: u, options: .atomic)
    }
}

/// 群聊的壁纸：群聊自己换过的优先，没换过是糖玻璃那张（她在外观里给糖玻璃换过的优先，没换就是粉波点），模糊程度跟糖玻璃那根滑杆
@MainActor
final class GroupWallStore: ObservableObject {
    @Published private(set) var descriptor = ChatWallpaperDescriptor(source: .asset("SugarWallDots"))
    @Published private(set) var raw: ChatWallpaperDescriptor?   // 糊之前的原图，玻璃卡自己糊（跟主聊天一样）
    private var loadedKey = ""

    func refresh(stamp: Double) {
        let blur = TreehouseWallBlur.value(for: AlcoveAppearance.isDark ? "sugar-dark" : "sugar")
        let key = "\(stamp)|\(blur)|\(AlcoveAppearance.isDark)"
        guard key != loadedKey else { return }
        loadedKey = key
        // 群聊自己换过的优先（只管群聊，白天黑夜各一张）；没换过就用糖玻璃那张，黑夜没有借白天，再没有就粉波点
        guard let image = GroupWall.shownImage(night: AlcoveAppearance.isDark) else { return }
        if blur <= 0 {
            raw = nil
            descriptor = ChatWallpaperDescriptor(source: .image(image))
            return
        }
        raw = ChatWallpaperDescriptor(source: .image(image))
        Task.detached(priority: .userInitiated) { [weak self] in
            let out = TreehouseWallBlur.blurred(image, points: blur)
            await MainActor.run {
                guard let self, self.loadedKey == key else { return }
                self.descriptor = ChatWallpaperDescriptor(source: .image(out))
            }
        }
    }
}

struct GroupChatView: View {
    let room: GroupRoom
    let onDismiss: () -> Void
    @StateObject private var store: GroupChatStore
    @StateObject private var wall = GroupWallStore()
    @AppStorage(AlcoveAppearance.themeKey) private var themeName = "haven"
    @AppStorage("chatFontSize") private var chatFontSize = 14
    @AppStorage(BubblePadV.key) private var bubblePadV = 0.0
    @AppStorage(GroupLook.stampKey) private var lookStamp = 0.0
    @AppStorage(TreehouseWallBlur.stampKey) private var wallBlurStamp = 0.0
    @AppStorage("wallStamp") private var wallStamp = 0.0
    @AppStorage(BubbleTextWeight.key) private var textWeight = "regular"
    @State private var draft = ""
    @State private var renaming = false
    @State private var nameDraft = ""
    @State private var showSettings = false
    @State private var frostedWall: CGRect?
    @State private var dockHeight: CGFloat = 70
    @State private var writingLetter = false
    @FocusState private var focused: Bool

    init(room: GroupRoom = .home, onDismiss: @escaping () -> Void) {
        self.room = room
        self.onDismiss = onDismiss
        _store = StateObject(wrappedValue: GroupChatStore(room: room))
    }

    /// 按钮白天粉、黑夜换黑亮面（跟主聊天糖玻璃一样，只认全屋那个按钮）
    @AppStorage(SugarHue.buttonKey) private var buttonHue = ""   // 1130 #6606 按钮换色（#6612 起存颜色）
    @AppStorage(SugarHue.buttonDepthKey) private var buttonDepth = 0.0
    private var gloss: SugarPalette.Gloss {
        _ = themeName; _ = buttonHue; _ = buttonDepth; _ = wallBlurStamp
        // 群聊换过自己的壁纸：按钮跟那张壁纸的色调；没换过照旧跟糖玻璃按钮
        return GroupWall.gloss(night: AlcoveAppearance.isDark) ?? (AlcoveAppearance.isDark ? SugarPalette.night : SugarPalette.day)
    }
    private static let cardTop: CGFloat = 44

    var body: some View {
        GeometryReader { root in
            ZStack {
                ChatWallpaperRenderer(descriptor: wall.descriptor)
                    .measuresFrostedWall($frostedWall)
                    .ignoresSafeArea()
                SugarGlassCard()
                    .padding(.top, Self.topSafeInset + Self.cardTop)
                    .padding(.bottom, Self.bottomSafeInset + dockHeight - 2)
                    .padding(.horizontal, 14)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                messageList
            }
            .environment(\.chatWallpaperDescriptor, wall.descriptor)
            .environment(\.chatWallpaperRaw, wall.raw)
            .environment(\.chatWallpaperViewportSize, root.size)
            .environment(\.frostedWallFrame, frostedWall)
        }
        .environment(\.colorScheme, AlcoveAppearance.isDark ? .dark : .light)   // 黑夜跟全屋按钮走
        .onAppear {
            wall.refresh(stamp: wallStamp + wallBlurStamp)
            store.start()
        }
        .onChange(of: wallBlurStamp) { _, _ in wall.refresh(stamp: wallStamp + wallBlurStamp) }
        .onChange(of: wallStamp) { _, _ in wall.refresh(stamp: wallStamp + wallBlurStamp) }
        .onChange(of: themeName) { _, _ in wall.refresh(stamp: wallStamp + wallBlurStamp) }   // 按月亮换白天 / 黑夜那张
        .onDisappear { store.stop() }
        .alert("改群名", isPresented: $renaming) {
            TextField("群名", text: $nameDraft)
            Button("取消", role: .cancel) {}
            Button("好") { Task { await store.rename(nameDraft) } }
        }
        .sheet(isPresented: $showSettings) {
            GroupSettingsSheet(room: room, name: store.name, onRename: { n in Task { await store.rename(n) } })
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $writingLetter) {
            XixiLetterSheet { text in await store.xixi("/api/nursery/write", ["text": text]) }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(store.shown.enumerated()), id: \.element.id) { i, r in
                        row(r, prev: i > 0 ? store.shown[i - 1] : nil, next: i + 1 < store.shown.count ? store.shown[i + 1] : nil)
                            .id(r.id)
                    }
                }
                .padding(.horizontal, 26)
                .padding(.top, 10)
                .padding(.bottom, 12)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: store.shown.last?.id) { _, id in
                guard let id else { return }
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .bottom) }
            }
            // 跟主聊天糖玻璃一样：消息只在玻璃卡那块圆角矩形里看得见，顶上渐隐
            .mask(listMask)
            .safeAreaBar(edge: .top, spacing: 0) {
                header.frame(height: 56, alignment: .top)
            }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                dock.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { dockHeight = $0 + 12 }
            }
            // 1129 她截图：群里整片字和气泡都糊了——重写时漏了这两行（原来的群聊和主聊天都有）：
            // 列表罩着遮罩时系统那层滚动边缘模糊会糊到整个列表，顶上关掉、底下用 soft，跟主聊天糖玻璃一模一样
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .scrollEdgeEffectHidden(true, for: .top)
            .scrollDismissesKeyboard(.interactively)
            .onTapGesture { focused = false }
        }
    }

    private var listMask: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: Self.topSafeInset + Self.cardTop + 4)
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 30)
            Color.black
        }
        .mask(RoundedRectangle(cornerRadius: 30, style: .continuous)
            .padding(.top, Self.topSafeInset + Self.cardTop)
            .padding(.bottom, Self.bottomSafeInset + dockHeight - 2)
            .padding(.horizontal, 14))
        .ignoresSafeArea()
    }

    // 顶栏：返回｜群名（点一下改）｜设置齿轮（1204「3 人」拿掉了）。跟主聊天糖玻璃顶栏一样高、一样往上提 14
    private var header: some View {
        HStack(spacing: 10) {
            SugarRoundButton(systemName: "chevron.left", gloss: gloss, action: onDismiss)
                .accessibilityLabel("返回")
            Spacer(minLength: 4)
            Button {
                guard room == .home else { return }
                nameDraft = store.name
                renaming = true
            } label: {
                // 1204 #6859 她：「3人那个也去掉」——顶栏只剩群名
                Text(store.name)
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundColor(SugarPalette.name)
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Spacer(minLength: 4)
            SugarRoundButton(systemName: "gearshape", gloss: gloss) { showSettings = true }
                .accessibilityLabel("群聊设置")
        }
        .padding(.horizontal, 14)
        .frame(height: 56)
        .offset(y: -14)
    }

    @ViewBuilder
    private func row(_ r: GroupRecord, prev: GroupRecord?, next: GroupRecord?) -> some View {
        let gap = prev.flatMap { p in r.date.flatMap { d in p.date.map { d.timeIntervalSince($0) } } } ?? .infinity
        let newRound = prev == nil || prev?.who != r.who || gap > 300
        // 1204 她：「把头像换成跟我主聊天一样的头像在气泡上方并且要带时间戳」——原来居中那行时间和气泡旁边的头像都撤了，
        // 每轮第一条上面一行：她自己是「时间 头像」靠右，陈璟和隅是「头像 时间」靠左；名字不写（主聊天也不写），认头像
        VStack(spacing: 0) {
            if r.who == "note" {
                note(r)
            } else if r.isMine {
                mine(r, head: newRound)
            } else {
                theirs(r, head: newRound)
            }
        }
        .padding(.top, newRound ? (prev == nil ? 4 : 12) : 0)
        .padding(.bottom, 6)
    }

    /// 中间一行小字：她回家了、你抱了抱她
    private func note(_ r: GroupRecord) -> some View {
        Text(r.text)
            .font(.system(size: 11.5))
            .foregroundColor(TreehouseInk.ink.opacity(0.62))
            .shadow(color: TreehouseInk.fog.opacity(0.9), radius: 2)
            .multilineTextAlignment(.center)
            .lineSpacing(3)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 2)
    }

    private func theirs(_ r: GroupRecord, head: Bool) -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                if head { headLine(r, mine: false) }
                bubble(r, user: false)
            }
            Spacer(minLength: 48)
        }
    }

    private func mine(_ r: GroupRecord, head: Bool) -> some View {
        HStack(spacing: 0) {
            Spacer(minLength: 48)
            VStack(alignment: .trailing, spacing: 0) {
                if head { headLine(r, mine: true) }
                bubble(r, user: true)
            }
        }
    }

    /// 照主聊天糖玻璃她那一行（ChatView 1128 #6296–6355、1203）：头像 36、贴着气泡外边；头像底边对时间那行字的基线，
    /// 画的位置往下 3（排版不动）；时间离气泡 4＋3
    private func headLine(_ r: GroupRecord, mine: Bool) -> some View {
        HStack(alignment: .lastTextBaseline, spacing: 6) {
            if !mine { headAvatar(r.who) }
            if let d = r.date {
                Text(Self.stampFmt.string(from: d))
                    .font(SugarStampFont.font)
                    .tracking(0.2)
                    .foregroundColor(TreehouseInk.ink.opacity(0.72))
                    .shadow(color: TreehouseInk.fog.opacity(0.9), radius: 2)
                    .shadow(color: TreehouseInk.fog.opacity(0.7), radius: 5)
                    .fixedSize()
                    .padding(.bottom, 4)
            }
            if mine { headAvatar(r.who) }
        }
        .padding(.bottom, 3)
    }

    private func headAvatar(_ who: String) -> some View {
        avatar(who)
            .alignmentGuide(.lastTextBaseline) { $0[.bottom] }
            .offset(y: 3)
    }

    private func bubble(_ r: GroupRecord, user: Bool) -> some View {
        _ = lookStamp
        let shown = r.text.isEmpty ? (r.attachmentURL == nil ? "" : "[图片]") : r.text
        return SugarBubble(isUser: user, tint: GroupLook.tint(r.who), padV: BubblePadV.apply(7, bubblePadV),
                           fontSize: CGFloat(chatFontSize)) {
            if r.kind == "letter" {
                XixiLetter(id: r.id, text: r.text, fontSize: CGFloat(chatFontSize))
            } else {
            Text(shown)
                .font(KakaoPackStore.shared.fontName.map { Font.custom($0, fixedSize: CGFloat(chatFontSize)) }
                      ?? .system(size: CGFloat(chatFontSize), weight: BubbleTextWeight.fontWeight(textWeight)))
                .lineSpacing(5)
                .foregroundColor(SugarPalette.ink)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            }
        }
    }

    private func avatar(_ who: String) -> some View {
        _ = lookStamp
        return GroupAvatar(who: who, size: 36)   // 1204 跟主聊天她那颗一样大
    }

    // 底栏：跟主聊天糖玻璃同一块玻璃（左右对齐玻璃卡、往下提到 -10），里面白胶囊打字框＋亮面「发送」
    private var dock: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if room == .xixi {
                Menu {
                    Button("抱抱") { Task { _ = await store.xixi("/api/nursery/act", ["action": "hug"]) } }
                    Button("哄哄") { Task { _ = await store.xixi("/api/nursery/act", ["action": "soothe"]) } }
                    Button("摸摸") { Task { _ = await store.xixi("/api/nursery/act", ["action": "touch"]) } }
                    Button("写信") { writingLetter = true }
                } label: {
                    SugarRoundLabel(systemName: "plus", gloss: gloss)
                }
                .accessibilityLabel("抱抱、写信")
            }
            TextField("", text: $draft,
                      prompt: Text(room == .xixi ? "說給晞晞聽" : "想說什麼，都說給我聽嘛～").font(.system(size: 14))
                        .foregroundColor(GroupWall.follow(SugarPalette.placeholder, fallback: SugarPalette.placeholder)),
                      axis: .vertical)
                .lineLimit(1...5)
                .focused($focused)
                .font(.system(size: 15))
                .foregroundColor(SugarPalette.ink)
                .tint(GroupWall.follow(GroupWall.rgb(0xF0659E), fallback: SugarPalette.heart))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .frame(minHeight: 38)
                .background(Capsule().fill(Color.white))
                .overlay(Capsule().strokeBorder(AlcoveAppearance.isDark ? Color.black
                                                : GroupWall.follow(GroupWall.rgb(0xE9A3C2), fallback: SugarPalette.fieldBorder), lineWidth: 1))
                .overlay(Capsule().stroke(GroupWall.follow(GroupWall.rgb(0xBE648C), fallback: GroupWall.rgb(0xBE648C)).opacity(0.25), lineWidth: 3)
                    .blur(radius: 1.5).offset(y: 1.5).mask(Capsule()))
                .contentShape(Capsule())
                .onTapGesture { focused = true }
            Button {
                let text = draft
                draft = ""
                Task { if !(await store.send(text)) { draft = text } }
            } label: {
                SugarPillLabel(text: "发送", gloss: gloss, height: 38, fontSize: 14)
            }
            .buttonStyle(.plain)
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.sending)
        }
        .padding(10)
        .background(SugarGlassCard(radius: 26))
        .padding(.horizontal, 14)
        .padding(.bottom, -10)
    }

    private static let stampFmt: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai"); f.dateFormat = "MM.dd · HH:mm"; return f
    }()

    private static var topSafeInset: CGFloat {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }?.safeAreaInsets.top ?? 59
    }

    private static var bottomSafeInset: CGFloat {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }?.safeAreaInsets.bottom ?? 34
    }
}

/// 群里的圆头像：白边 2＋淡粉圈＋粉影（跟主聊天糖玻璃顶栏那颗一样）；隅没头像时是一个写着「隅」的小圆
struct GroupAvatar: View {
    let who: String
    var size: CGFloat = 34
    @AppStorage(SugarHue.frameKey) private var frameHue = ""   // 1130 #6606 头像框换色时重画
    @AppStorage(SugarHue.frameDepthKey) private var frameDepth = 0.0

    var body: some View {
        let _ = (frameHue, frameDepth)
        Group {
            if let img = GroupLook.avatar(who) {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                Circle().fill(Color.white)
                    .overlay(Text(String((GroupLook.names[who] ?? "?").suffix(1)))
                        .font(.system(size: size * 0.4, weight: .semibold, design: .rounded))
                        .foregroundColor(GroupWall.follow(GroupWall.rgb(0xF0659E), fallback: SugarPalette.heart)))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(SugarPalette.avatarRing.ring, lineWidth: 2))
        .overlay(Circle().stroke(SugarPalette.avatarRing.line, lineWidth: 1).padding(-0.5))
        .shadow(color: SugarPalette.avatarRing.shadow, radius: 2, x: 0, y: 2)
    }
}

/// 群聊设置（右上角齿轮）：群名｜三个人的头像｜三个人的气泡颜色｜外面壁纸模糊、里面玻璃磨砂（分开调）
struct GroupSettingsSheet: View {
    var room: GroupRoom = .home
    let name: String
    let onRename: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage(GroupLook.stampKey) private var lookStamp = 0.0
    @AppStorage(TreehouseWallBlur.stampKey) private var wallBlurStamp = 0.0
    @AppStorage(SugarCardFog.dayKey) private var cardFogDay = SugarCardFog.standard
    @AppStorage(SugarCardFog.nightKey) private var cardFogNight = SugarCardFog.standard
    @AppStorage(AlcoveAppearance.themeKey) private var themeName = "haven"
    @AppStorage("chatFontSize") private var chatFontSize = 14
    @AppStorage(BubblePadV.key) private var bubblePadV = 0.0
    @State private var nameDraft = ""
    @State private var picking: String?
    /// 1204 她：「你的头像我换不上去」——选完图系统先关相册（picking 被清成 nil）再交图，onChange 里 picking 已经空了，
    /// 图就没地方放。换给谁另记在这，交完图才清
    @State private var pickFor: String?
    @State private var photo: PhotosPickerItem?
    @State private var showPicker = false

    private var sugarName: String { _ = themeName; return AlcoveAppearance.isDark ? "sugar-dark" : "sugar" }

    var body: some View {
        NavigationStack {
            Form {
                if room == .home {
                    Section("群名") {
                        HStack {
                            TextField("群名", text: $nameDraft)
                            Button("保存") { onRename(nameDraft) }
                                .disabled(nameDraft.trimmingCharacters(in: .whitespaces).isEmpty || nameDraft == name)
                        }
                    }
                }
                Section {
                    ForEach(room.people, id: \.self) { who in
                        HStack(spacing: 12) {
                            GroupAvatar(who: who, size: 40).id("\(who)\(lookStamp)")
                            Text(GroupLook.names[who] ?? who)
                            Spacer()
                            Button("换一张") { pickFor = who; picking = who }
                                .buttonStyle(.borderless)
                            if UserDefaults.standard.string(forKey: GroupLook.avatarKey(who)) != nil {
                                Button("恢复") { GroupLook.setAvatar(nil, for: who) }
                                    .buttonStyle(.borderless)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                } header: { Text("头像") } footer: {
                    Text("只换群里的。没换过的话，你用自己的头像，陈璟用聊天页他的头像。")
                }
                Section {
                    ForEach(room.people, id: \.self) { who in
                        HStack(spacing: 12) {
                            SugarBubble(isUser: who == "ji", tint: GroupLook.tint(who), padV: BubblePadV.apply(7, bubblePadV),
                                        fontSize: CGFloat(chatFontSize)) {
                                Text(GroupLook.names[who] ?? who).font(.system(size: CGFloat(chatFontSize)))
                                    .foregroundColor(SugarPalette.ink)
                            }
                            .id("\(who)b\(lookStamp)")
                            Spacer()
                            ColorPicker("", selection: Binding(get: { _ = lookStamp; return GroupLook.pickerColor(who) },
                                                               set: { GroupLook.setTint($0, for: who) }),
                                        supportsOpacity: false)
                                .labelsHidden()
                            if UserDefaults.standard.string(forKey: GroupLook.bubbleKey(who)) != nil {
                                Button("恢复") { GroupLook.setTint(nil, for: who) }
                                    .buttonStyle(.borderless)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: { Text(AlcoveAppearance.isDark ? "气泡颜色 · 黑夜" : "气泡颜色 · 白天") } footer: {
                    Text("只换颜色，气泡的亮面和边不变。白天黑夜各一套。")
                }
                Section {
                    HStack(spacing: 12) {
                        Text("壁纸")
                        Spacer()
                        Button("换一张") { pickFor = "wall"; picking = "wall" }
                            .buttonStyle(.borderless)
                        if GroupWall.has(night: AlcoveAppearance.isDark) {
                            Button("恢复") {
                                GroupWall.set(nil, night: AlcoveAppearance.isDark)
                                wallBlurStamp = Date().timeIntervalSince1970
                            }
                            .buttonStyle(.borderless)
                            .foregroundColor(.secondary)
                        }
                    }
                    .id("wall\(wallBlurStamp)")
                    HStack(spacing: 12) {
                        Text("按钮颜色")
                        Spacer()
                        SugarPillLabel(text: "发送", gloss: GroupWall.gloss(night: AlcoveAppearance.isDark) ?? (AlcoveAppearance.isDark ? SugarPalette.night : SugarPalette.day),
                                       height: 30, fontSize: 13)
                        Button("从壁纸取色") { showPicker = true }
                            .buttonStyle(.borderless)
                        if GroupWall.picked(night: AlcoveAppearance.isDark) != nil {
                            Button("自动") {
                                GroupWall.setPick(nil, night: AlcoveAppearance.isDark)
                                wallBlurStamp = Date().timeIntervalSince1970
                            }
                            .buttonStyle(.borderless)
                            .foregroundColor(.secondary)
                        }
                    }
                    .id("pick\(wallBlurStamp)")
                    HStack(spacing: 9) {
                        Text("壁纸模糊")
                        Slider(value: Binding(get: { _ = wallBlurStamp; return TreehouseWallBlur.value(for: sugarName) },
                                              set: { TreehouseWallBlur.set($0, for: sugarName); WallSchemes.syncActiveBlur(sugarName); wallBlurStamp = Date().timeIntervalSince1970 }),
                               in: 0...12, step: 1)
                    }
                    HStack(spacing: 9) {
                        Text("玻璃磨砂")
                        Slider(value: AlcoveAppearance.isDark ? $cardFogNight : $cardFogDay, in: 0...1)
                    }
                } header: { Text(AlcoveAppearance.isDark ? "背景 · 黑夜" : "背景 · 白天") } footer: {
                    Text("这里换的壁纸只在群聊里用，白天黑夜各一张，不动主聊天；群聊的按钮、打字框的边和光标跟着这张壁纸的大体颜色走，没换过就用糖玻璃那张、按钮照旧。「从壁纸取色」随时能点，在群聊现在挂着的那张上按住拖，按钮就是取的那个颜色，白天黑夜各取各的。模糊和玻璃跟主聊天糖玻璃是同一套。")
                }
            }
            .navigationTitle(room == .xixi ? "晞晞" : "群聊设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("好") { dismiss() } } }
            .scrollContentBackground(.hidden)
            .background(Color(red: 0xFF/255, green: 0xF5/255, blue: 0xF9/255))
        }
        .onAppear { nameDraft = name }
        .fullScreenCover(isPresented: $showPicker) {
            if let img = GroupWall.shownImage(night: AlcoveAppearance.isDark) {
                GroupColorPicker(image: img) { c in
                    if let c {
                        GroupWall.setPick(c, night: AlcoveAppearance.isDark)
                        wallBlurStamp = Date().timeIntervalSince1970
                    }
                    showPicker = false
                }
            }
        }
        .photosPicker(isPresented: Binding(get: { picking != nil }, set: { if !$0 { picking = nil } }),
                      selection: $photo, matching: .images)
        .onChange(of: photo) { _, item in
            guard let item, let who = pickFor ?? picking else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data) {
                    if who == "wall" {
                        GroupWall.set(img, night: AlcoveAppearance.isDark)
                        wallBlurStamp = Date().timeIntervalSince1970   // 群聊那边按这个重读壁纸
                    } else {
                        GroupLook.setAvatar(img, for: who)
                    }
                }
                photo = nil
                picking = nil
                pickFor = nil
            }
        }
    }
}


/// 在群聊壁纸上取色：手指按住拖，上面圆片显示指着的那一点的颜色；松手后底下出一个用这个颜色做的「发送」按钮，
/// 那就是群聊按钮会变成的样子（按钮身子就是这个颜色）
struct GroupColorPicker: View {
    let image: UIImage
    let onDone: (UIColor?) -> Void
    @State private var point: CGPoint?
    @State private var color: UIColor?

    var body: some View {
        GeometryReader { g in
            let fit = Self.fitRect(image.size, in: g.size)
            ZStack(alignment: .topLeading) {
                Color.black
                Image(uiImage: image)
                    .resizable()
                    .frame(width: fit.width, height: fit.height)
                    .offset(x: fit.minX, y: fit.minY)
                if let p = point, let c = color {
                    Circle()
                        .stroke(Color.white, lineWidth: 1.5)
                        .shadow(color: .black.opacity(0.5), radius: 1)
                        .frame(width: 16, height: 16)
                        .position(p)
                    Circle()
                        .fill(Color(c))
                        .frame(width: 72, height: 72)
                        .overlay(Circle().stroke(Color.white, lineWidth: 3))
                        .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
                        .position(x: p.x, y: max(50, p.y - 80))
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        let p = CGPoint(x: min(max(v.location.x, fit.minX), fit.maxX - 0.5),
                                        y: min(max(v.location.y, fit.minY), fit.maxY - 0.5))
                        point = p
                        color = Self.sample(image, at: CGPoint(x: (p.x - fit.minX) / fit.width, y: (p.y - fit.minY) / fit.height))
                    }
            )
            .overlay(alignment: .bottom) {
                HStack(spacing: 14) {
                    Button("取消") { onDone(nil) }
                        .foregroundColor(.white)
                    Spacer()
                    if let c = color {
                        SugarPillLabel(text: "发送", gloss: GroupWall.gloss(for: Color(c)), height: 38, fontSize: 14)
                        Button("用这个") { onDone(c) }
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white)
                    } else {
                        Text("手指按在壁纸上拖，挑一个颜色")
                            .font(.system(size: 14))
                            .foregroundColor(.white.opacity(0.85))
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
                .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .background(Color.black.ignoresSafeArea())
    }

    static func fitRect(_ img: CGSize, in box: CGSize) -> CGRect {
        guard img.width > 0, img.height > 0 else { return CGRect(origin: .zero, size: box) }
        let s = min(box.width / img.width, box.height / img.height)
        let w = img.width * s, h = img.height * s
        return CGRect(x: (box.width - w) / 2, y: (box.height - h) / 2, width: w, height: h)
    }

    /// 取那一个点的颜色（x、y 是 0…1）。按图本身的像素算，跟屏幕上看见的是同一个点
    static func sample(_ image: UIImage, at p: CGPoint) -> UIColor? {
        guard let cg = image.cgImage else { return nil }
        let W = CGFloat(cg.width), H = CGFloat(cg.height)
        let px = min(max(0, (p.x * W).rounded(.down)), W - 1), py = min(max(0, (p.y * H).rounded(.down)), H - 1)
        var out = [UInt8](repeating: 0, count: 4)
        let ok: Bool = out.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: -px, y: -(H - 1 - py), width: W, height: H))
            return true
        }
        guard ok else { return nil }
        return UIColor(red: CGFloat(out[0]) / 255, green: CGFloat(out[1]) / 255, blue: CGFloat(out[2]) / 255, alpha: 1)
    }
}

// MARK: - 晞晞的信

/// 她寄来的信，装在她的气泡里：没拆只看得见「一封信」，点一下拆开；拆过的记在手机上
private struct XixiLetter: View {
    let text: String
    let fontSize: CGFloat
    @AppStorage private var opened: Bool

    init(id: Int, text: String, fontSize: CGFloat) {
        self.text = text
        self.fontSize = fontSize
        _opened = AppStorage(wrappedValue: false, "nursery.letter.opened.\(id)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: opened ? "envelope.open" : "envelope")
                Text("一封信")
            }
            .font(.system(size: fontSize, weight: .medium))
            if opened {
                Text(text.replacingOccurrences(of: "有你们的信。", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines))
                    .font(.system(size: fontSize))
                    .lineSpacing(5)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundColor(SugarPalette.ink)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.easeInOut(duration: 0.25)) { opened.toggle() } }
    }
}

/// 写信给晞晞：她过几天在来信里回
private struct XixiLetterSheet: View {
    let send: (String) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var busy = false
    @State private var failed = false

    var body: some View {
        NavigationStack {
            TextEditor(text: $text)
                .font(.system(size: 16))
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 16)
                .navigationTitle("写给晞晞")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("寄出") {
                            busy = true
                            Task {
                                let ok = await send(text.trimmingCharacters(in: .whitespacesAndNewlines))
                                busy = false
                                if ok { dismiss() } else { failed = true }
                            }
                        }
                        .disabled(busy || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .alert("没寄出去，字还在，等下再试", isPresented: $failed) { Button("好", role: .cancel) {} }
        }
    }
}
