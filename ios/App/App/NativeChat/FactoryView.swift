import SwiftUI
import UniformTypeIdentifiers

// 出厂设置（2026-08-19 她要的面板；12-20 重做）。
//
// 她原话：「我还想加一个我能直接改心跳prompt的面板，直接连接后端的改完自动重启。
// 这样不用老麻烦你了哦！」后来又补：「你的claude.md、output style、hook我是不是
// 也都能让你做个前端我自己改」「memory里我也能改吗」。
//
// 12-20 她要的：照她发的「提示词管理」「设定」那几张排（颜色还是我们的，卡片大圆角柔和不生硬，字用潮涌）。
// 一份点进去，上面一节一个标签，下面一张笔记本卡；一节只有一段就直接写在横线上，好几段就一段一个小框。
// 整份、每节、每段都能关；长按能挑给哪个房间、给哪个模型、说到哪些字才带，能上移下移删掉，能新增一段。
// 能搜这一份里的字；能翻以前每一版（开关跟着回去）；能整份导出 .md、拿 .md 换回来。
// 后端是 alcove-backend/factory.py：磁盘上那份就是主聊天这一窗看到的样子，关掉的段挪在一边存着。
//
// stop hook 不进来（她定的）——那是他说话的通道，剪错一刀就哑了。

// MARK: - 颜色和字

private struct FInk {
    let s = SanctusPageInk()
    var dark: Bool { s.dark }
    var page: Color { s.page }
    var card: Color { dark ? Color.white.opacity(0.07) : Color.white }
    var cardSoft: Color { dark ? Color.white.opacity(0.045) : Color(red: 0xF6 / 255, green: 0xF7 / 255, blue: 0xF9 / 255) }
    var chipSel: Color { dark ? Color.white.opacity(0.16) : Color(red: 0xDD / 255, green: 0xE0 / 255, blue: 0xE6 / 255) }
    var title: Color { s.title }
    var body: Color { s.body }
    var sub: Color { s.sub }
    var link: Color { s.link }
    var hair: Color { dark ? Color.white.opacity(0.10) : Color(red: 0xE3 / 255, green: 0xE5 / 255, blue: 0xE9 / 255) }
    var rule: Color { dark ? Color.white.opacity(0.08) : Color(red: 0xE4 / 255, green: 0xE6 / 255, blue: 0xEA / 255) }
    var on: Color { s.on }
    var red: Color { dark ? Color(red: 0.86, green: 0.47, blue: 0.50) : Color(red: 0x9E / 255, green: 0x3B / 255, blue: 0x44 / 255) }
    var shadow: Color { dark ? Color.black.opacity(0.25) : Color(red: 60 / 255, green: 64 / 255, blue: 80 / 255).opacity(0.07) }
}

/// 潮涌（App 自带，Info.plist 登记了 Fonts/chaoyong.ttf，PostScript 名就叫 -chaoyong）；没装上退回系统圆体
private enum FFont {
    static let ps = "-chaoyong"
    static var ok: Bool = UIFont(name: ps, size: 12) != nil
    static func f(_ s: CGFloat) -> Font { ok ? .custom(ps, size: s) : .system(size: s, design: .rounded) }
    static func lineHeight(_ s: CGFloat) -> CGFloat { (UIFont(name: ps, size: s) ?? .systemFont(ofSize: s)).lineHeight }
}

// MARK: - 数据

private struct FItem: Identifiable, Hashable {
    var id: String { key + "/" + name }
    let key: String
    let name: String
    let title: String
    let desc: String
    let chars: Int
    let at: String
    let fileOff: Bool
    let off: Int
    let limited: Int
    let keyword: Int

    init(_ raw: [String: Any]) {
        key = raw.string("key")
        name = raw.string("name")
        title = raw.string("title")
        desc = raw.string("desc")
        chars = raw.int("chars")
        at = raw.string("at")
        let f = raw.object("factory")
        fileOff = f.bool("file_off")
        off = f.int("off")
        limited = f.int("limited")
        keyword = f.int("keyword")
    }

    var status: String {
        if fileOff { return "整份关着" }
        if off > 0 { return "关着 \(off) 处" }
        if limited + keyword > 0 { return "挑过 \(limited + keyword) 处" }
        return "已启用"
    }
    /// 「12-20 08:26」→「12.20」
    var day: String { String(at.prefix(5)).replacingOccurrences(of: "-", with: ".") }
}

private struct FGroup: Identifiable, Hashable {
    var id: String { raw }
    let raw: String
    let items: [FItem]

    var title: String {
        switch raw {
        case "锚点": return "锚点"
        case "记忆（主聊天）": return "主聊天的记忆"
        case "房间门（他进门读的玩法）": return "房间门"
        case "技能（他能翻的本子）": return "技能"
        case "API 房间": return "API 房间"
        case "工作室": return "工作室"
        case "记忆（工作室）": return "工作室的记忆"
        default: return raw
        }
    }
    var desc: String {
        switch raw {
        case "锚点": return "陈璟开窗、每轮、醒来读的"
        case "记忆（主聊天）": return "他自己记的"
        case "房间门（他进门读的玩法）": return "他进门读的玩法"
        case "技能（他能翻的本子）": return "他能翻的本子"
        case "API 房间": return "工具说明"
        case "工作室": return "隅的手册"
        case "记忆（工作室）": return "隅自己记的"
        default: return ""
        }
    }
    var icon: String {
        switch raw {
        case "锚点": return "pin"
        case "记忆（主聊天）", "记忆（工作室）": return "bookmark"
        case "房间门（他进门读的玩法）": return "door.left.hand.closed"
        case "技能（他能翻的本子）": return "book.closed"
        case "API 房间": return "chevron.left.forwardslash.chevron.right"
        case "工作室": return "studentdesk"
        default: return "doc"
        }
    }
    var unit: String {
        switch raw {
        case "房间门（他进门读的玩法）": return "扇"
        case "技能（他能翻的本子）": return "本"
        default: return "份"
        }
    }
    var deletable: Bool { raw.hasPrefix("记忆") }
}

private struct FRule: Equatable {
    var off = false
    var rooms: [String]? = nil
    var models: [String]? = nil
    var keywords: [String] = []

    init() {}
    init(_ raw: [String: Any]) {
        off = raw.bool("off")
        rooms = raw["rooms"] as? [String]
        models = raw["models"] as? [String]
        keywords = raw["keywords"] as? [String] ?? []
    }
    var json: [String: Any] {
        var d: [String: Any] = [:]
        if off { d["off"] = true }
        if let rooms { d["rooms"] = rooms }
        if let models { d["models"] = models }
        if !keywords.isEmpty { d["keywords"] = keywords }
        return d
    }
    var isEmpty: Bool { !off && rooms == nil && models == nil && keywords.isEmpty }
}

private struct FPara: Identifiable, Equatable {
    let id: String
    let locked: Bool
    let text: String
    let chars: Int
    let rule: FRule
    let home: Bool

    init(_ raw: [String: Any], index: Int) {
        let pid = raw.string("id")
        locked = raw.bool("locked") || pid.isEmpty
        id = pid.isEmpty ? "lock-\(index)" : pid
        text = raw.string("text")
        chars = raw.int("chars")
        rule = FRule(raw.object("rule"))
        home = raw["home"] as? Bool ?? true
    }
}

private struct FSection: Identifiable, Equatable {
    var id: String { title.isEmpty ? "_top_" : title }
    let title: String
    let head: String
    let rule: FRule
    let paras: [FPara]
    let chars: Int

    init(_ raw: [String: Any]) {
        title = raw.string("title")
        head = raw.string("head")
        rule = FRule(raw.object("rule"))
        paras = raw.array("paras").enumerated().map { FPara($0.element, index: $0.offset) }
        chars = raw.int("chars")
    }
    var label: String { title.isEmpty ? "开头" : title }
    var editable: [FPara] { paras.filter { !$0.locked } }
}

private struct FHit: Identifiable {
    let s: FSection
    let p: FPara
    var id: String { p.id }
}

private struct FRoom: Identifiable, Equatable { let id: String; let name: String; let reads: Bool }
private struct FModel: Identifiable, Equatable { let id: String; let name: String }

private struct FStructure {
    var rule = FRule()
    var sections: [FSection] = []
    var rooms: [FRoom] = []
    var models: [FModel] = []
    var homeModel = ""
    var chars = 0

    init() {}
    init(_ raw: [String: Any]) {
        rule = FRule(raw.object("rule"))
        sections = raw.array("sections").map { FSection($0) }
        rooms = raw.array("rooms").map { FRoom(id: $0.string("key"), name: $0.string("name"), reads: $0.bool("reads")) }
        models = raw.array("models").map { FModel(id: $0.string("key"), name: $0.string("name")) }
        homeModel = raw.string("home_model")
        chars = raw.int("chars")
    }
    func roomName(_ k: String) -> String { rooms.first { $0.id == k }?.name ?? k }
    func modelName(_ k: String) -> String { models.first { $0.id == k }?.name ?? k }

    /// 小框上那几个灰标签：关着 / 只给哪几个房间 / 只给哪几个模型 / 说到什么才带
    func tags(_ r: FRule) -> [String] {
        var out: [String] = []
        if r.off { out.append("关着") }
        if let rs = r.rooms {
            out.append(rs.isEmpty ? "哪个房间都不给" : "只给" + rs.map { roomName($0) }.joined(separator: "、"))
        }
        if let ms = r.models {
            out.append(ms.isEmpty ? "哪个模型都不给" : "只给" + ms.map { modelName($0) }.joined(separator: "、"))
        }
        if !r.keywords.isEmpty { out.append("说到「" + r.keywords.joined(separator: "」「") + "」才带") }
        return out
    }
}

private enum FAPI {
    static func q(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? s }
    static func fileQuery(_ key: String, _ name: String) -> String {
        "key=\(q(key))" + (name.isEmpty ? "" : "&name=\(q(name))")
    }
    static func post(_ path: String, _ body: [String: Any]) async -> [String: Any] {
        (try? await NativeHouseAPI.objectIncludingHTTPError("/api/files/" + path, method: "POST", body: body)) ?? ["ok": false, "error": "没连上后台"]
    }
    static func get(_ path: String) async -> [String: Any] {
        (try? await NativeHouseAPI.objectIncludingHTTPError("/api/files/" + path)) ?? ["ok": false, "error": "没连上后台"]
    }
}

// MARK: - 页面路由（自己管一叠，不套 NavigationStack，顶栏跟旅行首页对齐）

private enum FRoute: Hashable {
    case group(FGroup)
    case file(FItem)
    case history(FItem)
    case backup
    case heartbeat
}

struct NativeFactoryView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var stack: [FRoute] = []
    @State private var groups: [FGroup] = []
    @State private var loading = true
    @State private var note = ""

    var body: some View {
        let ink = FInk()
        ZStack {
            ink.page.ignoresSafeArea()
            FHome(groups: groups, loading: loading, note: note,
                  back: { dismiss() }, push: push)
                .zIndex(0)
            ForEach(Array(stack.enumerated()), id: \.offset) { i, r in
                page(r)
                    .background(ink.page.ignoresSafeArea())
                    .transition(.move(edge: .trailing))
                    .zIndex(Double(i + 1))
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .task { await load() }
    }

    private func push(_ r: FRoute) {
        withAnimation(.easeInOut(duration: 0.22)) { stack.append(r) }
    }
    private func pop() {
        withAnimation(.easeInOut(duration: 0.22)) { _ = stack.popLast() }
        Task { await load() }
    }

    @ViewBuilder private func page(_ r: FRoute) -> some View {
        switch r {
        case .group(let g):
            FGroupPage(group: groups.first(where: { $0.raw == g.raw }) ?? g, back: pop, push: push,
                       reload: { await load() })
        case .file(let it):
            FFilePage(item: it, back: pop, push: push)
        case .history(let it):
            FHistoryPage(item: it, back: pop)
        case .backup:
            FBackupPage(groups: groups, back: pop)
        case .heartbeat:
            FHeartbeatPage(back: pop, push: push)
        }
    }

    private func load() async {
        let raw = (try? await NativeHouseAPI.object("/api/files/list")) ?? [:]
        let gs = raw.array("groups").map { g in
            FGroup(raw: g.string("group"), items: g.array("items").map { FItem($0) })
        }
        await MainActor.run {
            if !gs.isEmpty { groups = gs }
            loading = false
        }
    }
}

// MARK: - 零件

/// 顶栏：左边一颗白色圆钮返回，标题居中。行中心在 TripSafe.top + 22（跟旅行首页那一行对齐）
private struct FTopBar<Trailing: View>: View {
    let title: String
    let back: () -> Void
    @ViewBuilder var trailing: () -> Trailing
    var body: some View {
        let ink = FInk()
        ZStack {
            Text(title).font(FFont.f(17)).tracking(0.5).foregroundColor(ink.title).lineLimit(1)
                .padding(.horizontal, 70)
            HStack(spacing: 0) {
                Button(action: back) {
                    Image(systemName: "chevron.left").font(.system(size: 16, weight: .medium))
                        .foregroundColor(ink.title)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(ink.card))
                        .shadow(color: ink.shadow.opacity(1.4), radius: 7, y: 3)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.leading, 14)
                Spacer(minLength: 0)
                trailing().padding(.trailing, 14)
            }
        }
        .frame(height: 44)
        .padding(.top, TripSafe.top)
        .padding(.bottom, 6)
    }
}

extension FTopBar where Trailing == EmptyView {
    init(title: String, back: @escaping () -> Void) {
        self.init(title: title, back: back) { EmptyView() }
    }
}

private struct FCard<Content: View>: View {
    var radius: CGFloat = 26
    @ViewBuilder var content: () -> Content
    var body: some View {
        let ink = FInk()
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(ink.card))
            .shadow(color: ink.shadow, radius: 11, y: 6)
    }
}

private struct FLabel: View {
    let text: String
    var body: some View {
        Text(text).font(FFont.f(13)).tracking(1).foregroundColor(FInk().sub)
            .padding(.leading, 20).padding(.top, 20).padding(.bottom, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct FHair: View {
    var lead: CGFloat = 0
    var body: some View { Rectangle().fill(FInk().hair).frame(height: 0.5).padding(.leading, lead) }
}

/// 一行：左图标、标题＋小字、右边状态＋箭头
private struct FRow: View {
    var icon: String? = nil
    let title: String
    var sub: String = ""
    var right: String = ""
    var rightStrong = false
    var body: some View {
        let ink = FInk()
        HStack(spacing: 12) {
            if let icon {
                Image(systemName: icon).font(.system(size: 17, weight: .light)).foregroundColor(ink.link)
                    .frame(width: 28)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(FFont.f(15)).foregroundColor(ink.title).lineLimit(1)
                if !sub.isEmpty {
                    Text(sub).font(FFont.f(11)).foregroundColor(ink.sub).lineLimit(2)
                }
            }
            Spacer(minLength: 6)
            if !right.isEmpty {
                Text(right).font(FFont.f(12)).foregroundColor(rightStrong ? ink.red : ink.body)
            }
            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundColor(ink.sub.opacity(0.7))
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 62)
        .contentShape(Rectangle())
    }
}

private struct FToggle: View {
    @Binding var isOn: Bool
    var small = false
    var body: some View {
        Toggle("", isOn: $isOn).labelsHidden().tint(FInk().on).scaleEffect(small ? 0.7 : 0.86)
            .frame(width: small ? 38 : 46, height: small ? 24 : 30)
    }
}

/// 横线纸上的字：每行一根线，线距 32
private struct FLined: View {
    let text: String
    var dim = false
    var size: CGFloat = 14
    var body: some View {
        let ink = FInk()
        let lh = FFont.lineHeight(size)
        let slot: CGFloat = max(30, lh + 12)
        let gap = slot - lh
        Text(text)
            .font(FFont.f(size)).tracking(0.4)
            .foregroundColor(dim ? ink.sub.opacity(0.7) : ink.title)
            .lineSpacing(gap)
            .padding(.vertical, gap / 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .background(
                GeometryReader { g in
                    Path { p in
                        var y = slot
                        while y <= g.size.height + 0.5 {
                            p.move(to: CGPoint(x: 0, y: y - 0.5))
                            p.addLine(to: CGPoint(x: g.size.width, y: y - 0.5))
                            y += slot
                        }
                    }
                    .stroke(ink.rule, lineWidth: 0.8)
                }
            )
    }
}

/// 笔记本左边那一列小孔
private struct FHoles: View {
    var body: some View {
        let ink = FInk()
        GeometryReader { g in
            let n = max(1, Int((g.size.height - 20) / 35))
            VStack(spacing: 27) {
                ForEach(0..<n, id: \.self) { _ in
                    Circle().fill(ink.dark ? Color.white.opacity(0.10) : Color(red: 0xE2 / 255, green: 0xE4 / 255, blue: 0xE8 / 255))
                        .frame(width: 8, height: 8)
                }
            }
            .padding(.top, 22)
        }
        .frame(width: 8)
        .allowsHitTesting(false)
    }
}

private struct FTag: View {
    let text: String
    var body: some View {
        let ink = FInk()
        Text(text).font(FFont.f(10)).foregroundColor(ink.link)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .overlay(Capsule().stroke(ink.sub.opacity(0.45), lineWidth: 0.6))
    }
}

private struct FChip: View {
    let text: String
    var on: Bool
    var dim = false
    var body: some View {
        let ink = FInk()
        Text(text).font(FFont.f(13))
            .foregroundColor(on ? (ink.dark ? Color.black : Color.white) : (dim ? ink.sub.opacity(0.6) : ink.body))
            .padding(.horizontal, 13).frame(height: 32)
            .background(Capsule().fill(on ? ink.on : ink.page))
    }
}

// MARK: - 首页

private struct FHome: View {
    let groups: [FGroup]
    let loading: Bool
    let note: String
    let back: () -> Void
    let push: (FRoute) -> Void

    var body: some View {
        let ink = FInk()
        let total = groups.reduce(0) { $0 + $1.items.count }
        let latest = groups.flatMap { $0.items }.map { $0.at }.max() ?? ""
        VStack(spacing: 0) {
            FTopBar(title: "出厂设置", back: back)
            if loading {
                Spacer(); ProgressView().tint(ink.sub); Spacer()
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                        FCard {
                            VStack(alignment: .leading, spacing: 0) {
                                HStack {
                                    Text("一共 \(total) 份").font(FFont.f(15)).foregroundColor(ink.title)
                                    Spacer()
                                    if !latest.isEmpty {
                                        Text(String(latest.prefix(5)).replacingOccurrences(of: "-", with: ".") + " 改过")
                                            .font(FFont.f(13)).foregroundColor(ink.sub)
                                    }
                                }
                                FHair().padding(.vertical, 12)
                                Text("五个房间在读这些，主聊天、API 房间、pi、Duet、工作室。人格和开窗六句换窗生效，黄牌和技能下一轮就用，每份都能翻回以前那一版。")
                                    .font(FFont.f(12)).foregroundColor(ink.sub).lineSpacing(5)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.horizontal, 20).padding(.vertical, 16)
                        }
                        .padding(.horizontal, 16).padding(.top, 8)

                        FLabel(text: "分组")
                        FCard {
                            VStack(spacing: 0) {
                                ForEach(Array(groups.enumerated()), id: \.element.id) { i, g in
                                    if i > 0 { FHair(lead: 56) }
                                    Button { push(.group(g)) } label: {
                                        FRow(icon: g.icon, title: g.title, sub: g.desc, right: "\(g.items.count) \(g.unit)")
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(.horizontal, 16)

                        FLabel(text: "备份")
                        FCard {
                            Button { push(.backup) } label: {
                                FRow(icon: "shippingbox", title: "备份与导入", sub: "全部导出成 .md，或者拿 .md 换回来")
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 40)
                    }
                }
            }
        }
    }
}

// MARK: - 一组

private struct FGroupPage: View {
    let group: FGroup
    let back: () -> Void
    let push: (FRoute) -> Void
    let reload: () async -> Void
    @State private var pendingDelete: FItem?
    @State private var note = ""

    var body: some View {
        let ink = FInk()
        VStack(spacing: 0) {
            FTopBar(title: group.title, back: back)
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    if !note.isEmpty {
                        Text(note).font(FFont.f(12)).foregroundColor(ink.body)
                            .padding(.horizontal, 22).padding(.bottom, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if group.deletable {
                        Text("长按一条能删，删掉的备份留着能捞回来")
                            .font(FFont.f(11)).foregroundColor(ink.sub)
                            .padding(.horizontal, 22).padding(.bottom, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    FCard {
                        VStack(spacing: 0) {
                            ForEach(Array(group.items.enumerated()), id: \.element.id) { i, it in
                                if i > 0 { FHair(lead: 18) }
                                Button {
                                    push(it.key == "heartbeat" ? .heartbeat : .file(it))
                                } label: {
                                    FRow(title: it.title,
                                         sub: "\(it.chars.formatted()) 字节 · \(it.day) 改过",
                                         right: it.status, rightStrong: it.fileOff)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    if group.deletable && it.name.uppercased() != "MEMORY.MD" {
                                        Button(role: .destructive) { pendingDelete = it } label: {
                                            Label("删掉这条", systemImage: "trash")
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 40)
                }
            }
        }
        .confirmationDialog(pendingDelete.map { "删掉「\($0.title)」？" } ?? "",
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible) {
            Button("删掉", role: .destructive) {
                if let it = pendingDelete { Task { await remove(it) } }
            }
            Button("算了", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("备份留着能捞回来，索引里那行指针也会一起清掉。MEMORY 那份是索引，不给删。")
        }
    }

    private func remove(_ it: FItem) async {
        let raw = await FAPI.post("delete", ["key": it.key, "name": it.name])
        await MainActor.run {
            note = raw.bool("ok") ? "「\(it.title)」\(raw.string("note"))" : raw.string("error")
            pendingDelete = nil
        }
        await reload()
    }
}

// MARK: - 一份：标签 + 笔记本卡

/// 长按弹出来的那张：管的是整份、一节还是一段
private enum FTarget: Equatable {
    case file
    case section(String)
    case para(FPara, String)     // 段，和它在哪一节
}

private struct FFilePage: View {
    let item: FItem
    let back: () -> Void
    let push: (FRoute) -> Void

    @State private var st = FStructure()
    @State private var loading = true
    @State private var sel = ""
    @State private var query = ""
    @State private var note = ""
    @State private var editing: String? = nil      // 在改的段 id；"_new_" 是新增那段
    @State private var draft = ""
    @State private var menu: FTarget? = nil
    @State private var busy = false

    var body: some View {
        let ink = FInk()
        ZStack {
            VStack(spacing: 0) {
                FTopBar(title: item.title, back: back)
                if loading {
                    Spacer(); ProgressView().tint(ink.sub); Spacer()
                } else {
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 0) {
                            searchField
                            if !note.isEmpty {
                                Text(note).font(FFont.f(12)).foregroundColor(ink.body)
                                    .padding(.horizontal, 22).padding(.top, 8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            if query.isEmpty {
                                fileSwitch
                                chips
                                if let s = st.sections.first(where: { $0.id == sel }) ?? st.sections.first {
                                    sectionCard(s)
                                }
                            } else {
                                searchResults
                            }
                        }
                        .padding(.bottom, 60)
                    }
                    .scrollDismissesKeyboard(.interactively)
                }
            }
            if let m = menu {
                FRuleMenu(target: m, st: st, fileKey: item.key,
                          close: { withAnimation(.easeOut(duration: 0.15)) { menu = nil } },
                          apply: { level, target, rule in Task { await setRule(level, target, rule) } },
                          op: { op, pid in Task { await paraOp(op, pid) } })
                    .transition(.opacity)
                    .zIndex(5)
            }
        }
        .task { await load() }
    }

    // 搜索
    private var searchField: some View {
        let ink = FInk()
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 14)).foregroundColor(ink.sub)
            TextField("", text: $query, prompt: Text("搜这一份里的字").font(FFont.f(13)).foregroundColor(ink.sub))
                .font(FFont.f(13)).foregroundColor(ink.title)
                .submitLabel(.search)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 14)).foregroundColor(ink.sub.opacity(0.7))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16).frame(height: 40)
        .background(Capsule().fill(ink.card))
        .shadow(color: ink.shadow.opacity(0.7), radius: 6, y: 2)
        .padding(.horizontal, 16).padding(.top, 6)
    }

    // 整份开关，长按挑房间和模型
    private var fileSwitch: some View {
        let ink = FInk()
        var shown = st.rule
        shown.off = false
        let tags = st.tags(shown)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("整份给他读").font(FFont.f(13)).foregroundColor(ink.body)
                Text(tags.isEmpty ? "长按挑给哪个房间、哪个模型" : tags.joined(separator: " · "))
                    .font(FFont.f(10.5)).foregroundColor(ink.sub).lineLimit(2)
            }
            Spacer()
            FToggle(isOn: Binding(get: { !st.rule.off }, set: { v in
                var r = st.rule; r.off = !v
                Task { await setRule("file", "", r) }
            }))
        }
        .padding(.leading, 22).padding(.trailing, 18).padding(.top, 10)
        .contentShape(Rectangle())
        .onLongPressGesture { withAnimation(.easeOut(duration: 0.15)) { menu = .file } }
    }

    // 一节一个标签，三个一排
    private var chips: some View {
        let ink = FInk()
        let cols = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)
        return LazyVGrid(columns: cols, spacing: 8) {
            ForEach(st.sections) { s in
                let on = s.id == (sel.isEmpty ? st.sections.first?.id ?? "" : sel)
                let dim = s.rule.off || st.rule.off
                Button {
                    editing = nil
                    withAnimation(.easeInOut(duration: 0.15)) { sel = s.id }
                } label: {
                    HStack(spacing: 5) {
                        if on { Image(systemName: "sparkle").font(.system(size: 10)) }
                        Text(s.label).lineLimit(2).multilineTextAlignment(.center)
                    }
                    .font(FFont.f(13)).tracking(1)
                    .foregroundColor(dim ? ink.sub.opacity(0.65) : ink.body)
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, minHeight: 42)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(on ? ink.chipSel : ink.card))
                    .shadow(color: ink.shadow.opacity(on ? 0 : 0.6), radius: 4, y: 2)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16).padding(.top, 12)
    }

    // 笔记本卡
    private func sectionCard(_ s: FSection) -> some View {
        let ink = FInk()
        let paras = s.editable
        let locks = s.paras.filter { $0.locked }
        let tags = st.tags(s.rule)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(s.label).font(FFont.f(18)).tracking(1.5).foregroundColor(ink.title).lineLimit(2)
                Spacer(minLength: 6)
                Button { push(.history(item)) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "clock.arrow.circlepath").font(.system(size: 14, weight: .light))
                        Text("历史").font(FFont.f(13))
                    }
                    .foregroundColor(ink.link)
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(s.chars) 字 · \(paras.count) 段").font(FFont.f(11.5)).foregroundColor(ink.sub)
                    if !tags.isEmpty {
                        Text(tags.joined(separator: " · ")).font(FFont.f(10.5)).foregroundColor(ink.link).lineLimit(2)
                    }
                }
                Spacer()
                FToggle(isOn: Binding(get: { !s.rule.off }, set: { v in
                    var r = s.rule; r.off = !v
                    Task { await setRule("section", s.title, r) }
                }))
            }
            .padding(.top, 8)
            .contentShape(Rectangle())
            .onLongPressGesture { withAnimation(.easeOut(duration: 0.15)) { menu = .section(s.title) } }

            if paras.count == 1, let p = paras.first, locks.isEmpty {
                // 一节只有一段：不套小框，字直接写在横线上；这段的开关就是上面那个整节开关
                single(p, section: s)
            } else {
                // 锁着的记号行跟段落按原文顺序排，旁白区两行中间夹着的就是旁白那几段
                ForEach(s.paras) { p in
                    if p.locked {
                        lockRow(p)
                    } else {
                        box(p, index: paras.firstIndex(of: p) ?? 0, section: s)
                    }
                }
            }
            addButton(s)
        }
        .padding(.leading, 34).padding(.trailing, 18).padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(ink.card))
        .overlay(alignment: .topLeading) { FHoles().padding(.leading, 13).padding(.bottom, 16) }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .shadow(color: ink.shadow, radius: 11, y: 6)
        .padding(.horizontal, 16).padding(.top, 12)
    }

    private func lockRow(_ l: FPara) -> some View {
        let ink = FInk()
        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: "lock").font(.system(size: 10, weight: .light)).padding(.top, 3)
            Text(l.text).font(FFont.f(11.5)).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundColor(ink.sub)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(ink.cardSoft))
        .padding(.top, 10)
    }

    private func dimmed(_ p: FPara, _ s: FSection) -> Bool { st.rule.off || s.rule.off || p.rule.off }

    @ViewBuilder private func single(_ p: FPara, section s: FSection) -> some View {
        if editing == p.id {
            editor(p.id, section: s)
                .padding(.top, 12)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                let tags = st.tags(p.rule)
                if !tags.isEmpty {
                    HStack(spacing: 4) { ForEach(tags, id: \.self) { FTag(text: $0) } }
                }
                FLined(text: p.text, dim: dimmed(p, s))
            }
            .padding(.top, 12)
            .contentShape(Rectangle())
            .onTapGesture { startEdit(p) }
            .onLongPressGesture { withAnimation(.easeOut(duration: 0.15)) { menu = .para(p, s.title) } }
        }
    }

    @ViewBuilder private func box(_ p: FPara, index i: Int, section s: FSection) -> some View {
        let ink = FInk()
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text("第 \(i + 1) 段 · \(p.chars) 字").font(FFont.f(11)).foregroundColor(ink.sub)
                ForEach(st.tags(p.rule), id: \.self) { FTag(text: $0) }
                Spacer(minLength: 4)
                FToggle(isOn: Binding(get: { !p.rule.off }, set: { v in
                    var r = p.rule; r.off = !v
                    Task { await setRule("para", p.id, r) }
                }), small: true)
            }
            if editing == p.id {
                editor(p.id, section: s)
            } else {
                FLined(text: p.text, dim: dimmed(p, s))
                    .contentShape(Rectangle())
                    .onTapGesture { startEdit(p) }
            }
        }
        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 6)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(editing == p.id ? ink.card : ink.cardSoft))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .stroke(editing == p.id ? ink.sub.opacity(0.45) : Color.clear, lineWidth: 0.8))
        .padding(.top, 12)
        .onLongPressGesture { withAnimation(.easeOut(duration: 0.15)) { menu = .para(p, s.title) } }
    }

    private func editor(_ pid: String, section s: FSection) -> some View {
        let ink = FInk()
        return VStack(alignment: .leading, spacing: 8) {
            TextField("", text: $draft, axis: .vertical)
                .font(FFont.f(14)).foregroundColor(ink.title).lineSpacing(10)
                .padding(.vertical, 6)
            HStack(spacing: 8) {
                Text("\(draft.count) 字").font(FFont.f(11)).foregroundColor(ink.sub)
                Spacer()
                Button("收起") { editing = nil }
                    .font(FFont.f(13)).foregroundColor(ink.link).buttonStyle(.plain)
                    .padding(.horizontal, 8)
                Button {
                    Task { await saveEdit(pid, section: s) }
                } label: {
                    Text(busy ? "存着…" : "存这段").font(FFont.f(13)).foregroundColor(ink.title)
                        .padding(.horizontal, 16).frame(height: 32)
                        .background(Capsule().fill(ink.card))
                        .overlay(Capsule().stroke(ink.sub.opacity(0.5), lineWidth: 0.8))
                }
                .buttonStyle(.plain)
                .disabled(busy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.top, 6)
            .overlay(alignment: .top) { FHair() }
        }
    }

    @ViewBuilder private func addButton(_ s: FSection) -> some View {
        let ink = FInk()
        if editing == "_new_" + s.id {
            VStack(alignment: .leading, spacing: 4) {
                Text("新的一段").font(FFont.f(11)).foregroundColor(ink.sub)
                editor("_new_" + s.id, section: s)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(ink.card))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(ink.sub.opacity(0.45), lineWidth: 0.8))
            .padding(.top, 12)
        } else {
            Button {
                draft = ""
                editing = "_new_" + s.id
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus").font(.system(size: 13))
                    Text("新增一段").font(FFont.f(13))
                }
                .foregroundColor(ink.link)
                .frame(maxWidth: .infinity, minHeight: 40)
                .overlay(Capsule().stroke(ink.sub.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            }
            .buttonStyle(.plain)
            .padding(.top, 14)
        }
    }

    private var searchResults: some View {
        let ink = FInk()
        let hits: [FHit] = st.sections.flatMap { s in s.editable.filter { $0.text.contains(query) }.map { FHit(s: s, p: $0) } }
        return VStack(alignment: .leading, spacing: 0) {
            Text(hits.isEmpty ? "这一份里没有「\(query)」" : "搜到 \(hits.count) 段").font(FFont.f(12)).foregroundColor(ink.sub)
                .padding(.horizontal, 22).padding(.top, 12)
            ForEach(hits) { h in
                let s = h.s
                let p = h.p
                Button {
                    query = ""
                    sel = s.id
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            Text(s.label).font(FFont.f(11)).foregroundColor(ink.link)
                            ForEach(st.tags(p.rule), id: \.self) { FTag(text: $0) }
                        }
                        Text(p.text).font(FFont.f(13.5)).foregroundColor(ink.title).lineSpacing(6)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(ink.card))
                    .shadow(color: ink.shadow, radius: 8, y: 4)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16).padding(.top, 10)
            }
        }
    }

    // MARK: 动作

    private func startEdit(_ p: FPara) {
        draft = p.text
        editing = p.id
    }

    private func load() async {
        let raw = await FAPI.get("structure?" + FAPI.fileQuery(item.key, item.name))
        await MainActor.run {
            if raw.bool("ok") {
                st = FStructure(raw)
                if sel.isEmpty || !st.sections.contains(where: { $0.id == sel }) {
                    sel = st.sections.first?.id ?? ""
                }
            } else {
                note = raw.string("error")
            }
            loading = false
        }
    }

    private func setRule(_ level: String, _ target: String, _ rule: FRule) async {
        let raw = await FAPI.post("rule", ["key": item.key, "name": item.name, "level": level,
                                           "target": target, "rule": rule.json])
        await MainActor.run { note = raw.bool("ok") ? raw.string("note") : raw.string("error") }
        await load()
    }

    private func saveEdit(_ pid: String, section s: FSection) async {
        await MainActor.run { busy = true }
        var body: [String: Any] = ["key": item.key, "name": item.name, "text": draft]
        if pid.hasPrefix("_new_") {
            body["op"] = "insert"
            if let last = s.editable.last { body["target"] = last.id } else { body["section"] = s.title }
        } else {
            body["op"] = "edit"
            body["target"] = pid
        }
        let raw = await FAPI.post("para", body)
        await MainActor.run {
            busy = false
            if raw.bool("ok") { editing = nil }
            note = raw.bool("ok") ? raw.string("note") : raw.string("error")
        }
        await load()
    }

    private func paraOp(_ op: String, _ pid: String) async {
        let raw = await FAPI.post("para", ["key": item.key, "name": item.name, "op": op, "target": pid])
        await MainActor.run {
            note = raw.bool("ok") ? raw.string("note") : raw.string("error")
            if op == "delete" { menu = nil }
        }
        await load()
        await MainActor.run {
            // 菜单开着的话，换成刷新后的那段（id 不变）
            if case .para(let p, let sec)? = menu,
               let np = st.sections.first(where: { $0.title == sec })?.paras.first(where: { $0.id == p.id }) {
                menu = .para(np, sec)
            }
        }
    }
}

// MARK: - 长按那张：关掉 / 给哪个房间 / 给哪个模型 / 什么时候带 / 上移下移删掉

private struct FRuleMenu: View {
    let target: FTarget
    let st: FStructure
    let fileKey: String
    let close: () -> Void
    let apply: (String, String, FRule) -> Void
    let op: (String, String) -> Void

    @State private var rule = FRule()
    @State private var askKeyword = false
    @State private var newKeyword = ""
    @State private var askDelete = false

    private var level: String {
        switch target { case .file: return "file"; case .section: return "section"; case .para: return "para" }
    }
    private var targetID: String {
        switch target { case .file: return ""; case .section(let t): return t; case .para(let p, _): return p.id }
    }
    private var initial: FRule {
        switch target {
        case .file: return st.rule
        case .section(let t): return st.sections.first { $0.title == t }?.rule ?? FRule()
        case .para(let p, _): return p.rule
        }
    }
    private var what: String {
        switch target { case .file: return "这份"; case .section: return "这一节"; case .para: return "这段" }
    }

    var body: some View {
        let ink = FInk()
        ZStack {
            Color.black.opacity(ink.dark ? 0.45 : 0.18).ignoresSafeArea()
                .background(.ultraThinMaterial.opacity(0.6))
                .onTapGesture { close() }
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        rule.off.toggle()
                        apply(level, targetID, rule)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: rule.off ? "eye" : "eye.slash").font(.system(size: 18, weight: .light))
                            Text(rule.off ? "开回来（\(what)关着）" : "关掉\(what)（谁都不带）").font(FFont.f(16))
                            Spacer()
                        }
                        .foregroundColor(ink.red)
                        .padding(.horizontal, 22).padding(.vertical, 14)
                    }
                    .buttonStyle(.plain)
                    FHair().padding(.horizontal, 20)

                    caption("\(what)给哪个房间")
                    FFlow(spacing: 8) {
                        ForEach(st.rooms) { r in
                            let on = rule.rooms?.contains(r.id) ?? true
                            Button {
                                guard r.reads else { return }
                                rule.rooms = toggled(rule.rooms, r.id, all: st.rooms.map { $0.id })
                                apply(level, targetID, rule)
                            } label: {
                                FChip(text: r.reads ? r.name : r.name + "（不读这份）", on: on && r.reads, dim: !r.reads)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 22)

                    caption("给哪个模型")
                    FFlow(spacing: 8) {
                        ForEach(st.models) { m in
                            let on = rule.models?.contains(m.id) ?? true
                            Button {
                                rule.models = toggled(rule.models, m.id, all: st.models.map { $0.id })
                                apply(level, targetID, rule)
                            } label: { FChip(text: m.name, on: on) }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 22)

                    caption("什么时候带")
                    HStack(spacing: 8) {
                        Button {
                            rule.keywords = []
                            apply(level, targetID, rule)
                        } label: { FChip(text: "一直带", on: rule.keywords.isEmpty) }
                        .buttonStyle(.plain)
                        Button { askKeyword = true } label: { FChip(text: "说到这些字才带", on: !rule.keywords.isEmpty) }
                            .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 22)
                    if !rule.keywords.isEmpty {
                        FFlow(spacing: 6) {
                            ForEach(rule.keywords, id: \.self) { k in
                                Button {
                                    rule.keywords.removeAll { $0 == k }
                                    apply(level, targetID, rule)
                                } label: {
                                    HStack(spacing: 3) {
                                        Text(k).font(FFont.f(12))
                                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                                    }
                                    .foregroundColor(ink.body)
                                    .padding(.horizontal, 10).frame(height: 26)
                                    .background(Capsule().fill(ink.chipSel))
                                }
                                .buttonStyle(.plain)
                            }
                            Button { askKeyword = true } label: {
                                Text("＋ 加一个").font(FFont.f(12)).foregroundColor(ink.link)
                                    .padding(.horizontal, 10).frame(height: 26)
                                    .overlay(Capsule().stroke(ink.sub.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 22).padding(.top, 10)
                        Text("她那句话里说到其中一个，这一轮才塞给他；平时谁都看不到。")
                            .font(FFont.f(10.5)).foregroundColor(ink.sub)
                            .padding(.horizontal, 22).padding(.top, 6)
                    }

                    if case .para(let p, _) = target {
                        FHair().padding(.horizontal, 20).padding(.top, 16)
                        HStack {
                            Spacer()
                            actionButton("arrow.up", "上移") { op("up", p.id) }
                            Spacer()
                            actionButton("arrow.down", "下移") { op("down", p.id) }
                            Spacer()
                            actionButton("trash", "删掉这段", red: true) { askDelete = true }
                            Spacer()
                        }
                        .padding(.vertical, 12)
                    }
                    Text(footer).font(FFont.f(10.5)).foregroundColor(ink.sub).lineSpacing(3)
                        .padding(.horizontal, 22).padding(.top, 6).padding(.bottom, 14)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(action: close) {
                        Text("好了").font(FFont.f(15)).foregroundColor(ink.title)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Capsule().fill(ink.page))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 20).padding(.bottom, 16)
                }
                .padding(.top, 6)
                .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(ink.card))
                .shadow(color: Color.black.opacity(0.18), radius: 25, y: 12)
                .padding(.horizontal, 22)
                .padding(.vertical, 90)
            }
        }
        .onAppear { rule = initial }
        .onChange(of: target) { _, _ in rule = initial }
        .alert("说到哪个字才带", isPresented: $askKeyword) {
            TextField("比如：雪山", text: $newKeyword)
            Button("加上") {
                let k = newKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
                newKeyword = ""
                guard !k.isEmpty, !rule.keywords.contains(k) else { return }
                rule.keywords.append(k)
                apply(level, targetID, rule)
            }
            Button("算了", role: .cancel) { newKeyword = "" }
        }
        .confirmationDialog("删掉这段？", isPresented: $askDelete, titleVisibility: .visible) {
            Button("删掉", role: .destructive) {
                if case .para(let p, _) = target { op("delete", p.id) }
            }
            Button("算了", role: .cancel) {}
        } message: {
            Text("删之前整份存一版旧的，历史里能翻回来。")
        }
    }

    private var footer: String {
        let reads = st.rooms.filter { $0.reads }.map { $0.name }
        let model = st.homeModel.isEmpty ? "" : "，主聊天这一窗是 \(st.modelName(st.homeModel))"
        return "这份现在是" + (reads.isEmpty ? "没有房间在读" : reads.joined(separator: "、") + "在读") + model
            + "。点亮的就给，点灭哪个就不给哪个；全亮就是都给。主聊天按模型挑的，下次开窗才换。"
    }

    private func caption(_ t: String) -> some View {
        Text(t).font(FFont.f(12)).foregroundColor(FInk().sub)
            .padding(.horizontal, 22).padding(.top, 16).padding(.bottom, 8)
    }

    private func actionButton(_ icon: String, _ t: String, red: Bool = false, _ act: @escaping () -> Void) -> some View {
        let ink = FInk()
        return Button(action: act) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 14))
                Text(t).font(FFont.f(14))
            }
            .foregroundColor(red ? ink.red : ink.body)
        }
        .buttonStyle(.plain)
    }

    /// nil＝全给。点一下：从全给里拿掉这一个，或者加回来；加满了回到 nil
    private func toggled(_ cur: [String]?, _ id: String, all: [String]) -> [String]? {
        var set = cur ?? all
        if set.contains(id) { set.removeAll { $0 == id } } else { set.append(id) }
        let ordered = all.filter { set.contains($0) }
        return ordered.count == all.count ? nil : ordered
    }
}

/// 一排排自动折行的小胶囊
private struct FFlow: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 300
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > w, x > 0 { x = 0; y += rowH + spacing; rowH = 0 }
            x += s.width + spacing
            rowH = max(rowH, s.height)
        }
        return CGSize(width: w, height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            rowH = max(rowH, s.height)
        }
    }
}

// MARK: - 历史

private struct FHistoryPage: View {
    let item: FItem
    let back: () -> Void
    @State private var versions: [String] = []
    @State private var saved: [String: String] = [:]
    @State private var loading = true
    @State private var preview: (String, String)? = nil
    @State private var note = ""

    var body: some View {
        let ink = FInk()
        VStack(spacing: 0) {
            FTopBar(title: "历史", back: back)
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    FCard {
                        VStack(alignment: .leading, spacing: 0) {
                            HStack {
                                Text(item.title).font(FFont.f(15)).foregroundColor(ink.title)
                                Spacer()
                                Text("\(versions.count) 版").font(FFont.f(13)).foregroundColor(ink.sub)
                            }
                            FHair().padding(.vertical, 12)
                            Text(note.isEmpty ? "每次存之前都留一份旧的，那时候的开关也一起留着。翻回去也会先把现在这版存一份，翻错了还能再翻回来。" : note)
                                .font(FFont.f(12)).foregroundColor(note.isEmpty ? ink.sub : ink.body).lineSpacing(5)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 20).padding(.vertical, 16)
                    }
                    .padding(.horizontal, 16).padding(.top, 8)
                    if loading {
                        ProgressView().tint(ink.sub).padding(.top, 40)
                    } else if versions.isEmpty {
                        Text("还没有存过旧版").font(FFont.f(13)).foregroundColor(ink.sub).padding(.top, 40)
                    } else {
                        FCard {
                            VStack(spacing: 0) {
                                ForEach(Array(versions.enumerated()), id: \.element) { i, v in
                                    if i > 0 { FHair(lead: 18) }
                                    Button { Task { await open(v) } } label: {
                                        FRow(title: pretty(saved[v] ?? v) + " 存的那版", sub: "点开先看全文，再决定换不换")
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 40)
                    }
                }
            }
        }
        .sheet(isPresented: Binding(get: { preview != nil }, set: { if !$0 { preview = nil } })) {
            if let pv = preview {
                FVersionSheet(title: pretty(saved[pv.0] ?? pv.0) + " 存的那版", text: pv.1,
                              restore: { Task { await restore(pv.0) } })
            }
        }
        .task { await load() }
    }

    private func pretty(_ v: String) -> String {
        let s = Array(v)
        guard s.count >= 13, s[8] == "-" else { return v }
        let y = Int(String(s[0..<4])) ?? 0, mo = Int(String(s[4..<6])) ?? 0, d = Int(String(s[6..<8])) ?? 0
        let hm = String(s[9..<11]) + ":" + String(s[11..<13])
        var day = "\(mo)月\(d)日"
        var c = DateComponents(); c.year = y; c.month = mo; c.day = d
        if let date = Calendar.current.date(from: c) {
            if Calendar.current.isDateInToday(date) { day = "今天" } else if Calendar.current.isDateInYesterday(date) { day = "昨天" }
        }
        return "\(day) \(hm)"
    }

    private func load() async {
        let raw = await FAPI.get("read?" + FAPI.fileQuery(item.key, item.name))
        await MainActor.run {
            versions = raw["versions"] as? [String] ?? []
            saved = raw["saved"] as? [String: String] ?? [:]
            loading = false
        }
    }

    private func open(_ v: String) async {
        let raw = await FAPI.get("version?" + FAPI.fileQuery(item.key, item.name) + "&version=\(v)")
        await MainActor.run {
            if raw.bool("ok") { preview = (v, raw.string("text")) } else { note = raw.string("error") }
        }
    }

    private func restore(_ v: String) async {
        let raw = await FAPI.post("restore", ["key": item.key, "name": item.name, "version": v])
        await MainActor.run {
            preview = nil
            note = raw.bool("ok") ? raw.string("note") : raw.string("error")
        }
        await load()
    }
}

private struct FVersionSheet: View {
    let title: String
    let text: String
    let restore: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var ask = false
    var body: some View {
        let ink = FInk()
        VStack(spacing: 0) {
            HStack {
                Button("关上") { dismiss() }.font(FFont.f(14)).foregroundColor(ink.link).buttonStyle(.plain)
                Spacer()
                Text(title).font(FFont.f(15)).foregroundColor(ink.title)
                Spacer()
                Button("翻回这版") { ask = true }.font(FFont.f(14)).foregroundColor(ink.red).buttonStyle(.plain)
            }
            .padding(.horizontal, 20).padding(.vertical, 16)
            ScrollView {
                Text(text).font(FFont.f(13.5)).foregroundColor(ink.title).lineSpacing(8)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
        }
        .background(ink.page.ignoresSafeArea())
        .confirmationDialog("换成这一版？", isPresented: $ask, titleVisibility: .visible) {
            Button("换", role: .destructive) { restore() }
            Button("算了", role: .cancel) {}
        } message: {
            Text("现在这版会先存一份，换错了还能翻回来。")
        }
    }
}

// MARK: - 备份与导入

private struct FBackupPage: View {
    let groups: [FGroup]
    let back: () -> Void
    @State private var shareURL: URL? = nil
    @State private var busy = false
    @State private var note = ""
    @State private var importing = false
    @State private var importOnly: [[String]]? = nil   // nil＝文件里有哪份换哪份
    @State private var pendingImport: (String, String)? = nil  // (md, 说明)

    var body: some View {
        let ink = FInk()
        let total = groups.reduce(0) { $0 + $1.items.count }
        VStack(spacing: 0) {
            FTopBar(title: "备份与导入", back: back)
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    FCard {
                        VStack(alignment: .leading, spacing: 0) {
                            HStack {
                                Text("全部 \(total) 份").font(FFont.f(15)).foregroundColor(ink.title)
                                Spacer()
                                Text(".md").font(FFont.f(13)).foregroundColor(ink.sub)
                            }
                            Button { Task { await export(nil, "全部") } } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "square.and.arrow.up").font(.system(size: 15))
                                    Text(busy ? "正在拼…" : "一键导出全部").font(FFont.f(15)).tracking(1)
                                }
                                .foregroundColor(ink.dark ? .black : .white)
                                .frame(maxWidth: .infinity, minHeight: 46)
                                .background(Capsule().fill(ink.on))
                                .shadow(color: ink.on.opacity(0.25), radius: 8, y: 4)
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 14)
                            Button {
                                importOnly = nil
                                importing = true
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "square.and.arrow.down").font(.system(size: 15))
                                    Text("从 .md 换回来").font(FFont.f(14))
                                }
                                .foregroundColor(ink.body)
                                .frame(maxWidth: .infinity, minHeight: 42)
                                .background(Capsule().fill(ink.page))
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 10)
                            Text(note.isEmpty ? "导出的是一个 .md，按分组排，每份前面写着它是哪份，关着的段和开关也在里面。换回来的时候认这个标题，换之前每份先存一版旧的。" : note)
                                .font(FFont.f(12)).foregroundColor(note.isEmpty ? ink.sub : ink.body).lineSpacing(5)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 12)
                        }
                        .padding(.horizontal, 20).padding(.vertical, 16)
                    }
                    .padding(.horizontal, 16).padding(.top, 8)

                    FLabel(text: "一组一组")
                    ForEach(groups) { g in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(g.title).font(FFont.f(14.5)).foregroundColor(ink.title)
                                Text("\(g.items.count) \(g.unit)").font(FFont.f(11)).foregroundColor(ink.sub)
                            }
                            Spacer()
                            smallButton("square.and.arrow.up", "导出") { Task { await export(g, g.title) } }
                            smallButton("square.and.arrow.down", "上传 .md") {
                                importOnly = g.items.map { [$0.key, $0.name] }
                                importing = true
                            }
                        }
                        .padding(.leading, 20).padding(.trailing, 14).padding(.vertical, 14)
                        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(ink.card))
                        .shadow(color: ink.shadow.opacity(0.8), radius: 9, y: 5)
                        .padding(.horizontal, 16).padding(.bottom, 10)
                    }
                    Color.clear.frame(height: 30)
                }
            }
        }
        .sheet(isPresented: Binding(get: { shareURL != nil }, set: { if !$0 { shareURL = nil } })) {
            if let u = shareURL { FShareSheet(items: [u]) }
        }
        .fileImporter(isPresented: $importing,
                      allowedContentTypes: [UTType(filenameExtension: "md") ?? .plainText, .plainText, .text],
                      allowsMultipleSelection: false) { result in
            guard case .success(let urls) = result, let u = urls.first else { return }
            let ok = u.startAccessingSecurityScopedResource()
            defer { if ok { u.stopAccessingSecurityScopedResource() } }
            guard let md = try? String(contentsOf: u, encoding: .utf8) else {
                note = "这个文件读不出来"
                return
            }
            let n = md.components(separatedBy: "<!-- alcove:file ").count - 1
            pendingImport = (md, n > 0 ? "文件里有 \(n) 份" + (importOnly == nil ? "，会一份份换掉" : "，只换这一组里的") : "")
        }
        .confirmationDialog("拿这个文件换回来？",
                            isPresented: Binding(get: { pendingImport != nil }, set: { if !$0 { pendingImport = nil } }),
                            titleVisibility: .visible) {
            Button("换", role: .destructive) {
                if let pi = pendingImport { Task { await doImport(pi.0) } }
            }
            Button("算了", role: .cancel) { pendingImport = nil }
        } message: {
            Text((pendingImport?.1 ?? "") + "。换之前每份先存一版旧的，历史里能翻回来。")
        }
    }

    private func smallButton(_ icon: String, _ t: String, _ act: @escaping () -> Void) -> some View {
        let ink = FInk()
        return Button(action: act) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 12))
                Text(t).font(FFont.f(12))
            }
            .foregroundColor(ink.body)
            .padding(.horizontal, 11).frame(height: 32)
            .background(Capsule().fill(ink.page))
        }
        .buttonStyle(.plain)
    }

    private func export(_ g: FGroup?, _ label: String) async {
        await MainActor.run { busy = true }
        var path = "export"
        if let g {
            let files = g.items.map { $0.key + ":" + $0.name }.joined(separator: ",")
            path += "?files=" + FAPI.q(files)
        }
        let raw = await FAPI.get(path)
        await MainActor.run {
            busy = false
            guard raw.bool("ok") else { note = raw.string("error"); return }
            let name = raw.string("filename").isEmpty ? "alcove-出厂设置.md" : raw.string("filename")
            let fn = g == nil ? name : name.replacingOccurrences(of: ".md", with: "-\(label).md")
            let u = FileManager.default.temporaryDirectory.appendingPathComponent(fn)
            do {
                try raw.string("md").write(to: u, atomically: true, encoding: .utf8)
                note = "拼好了 \(raw.int("count")) 份，存到哪里你挑"
                shareURL = u
            } catch {
                note = "存临时文件没成：\(error.localizedDescription)"
            }
        }
    }

    private func doImport(_ md: String) async {
        var body: [String: Any] = ["md": md]
        if let only = importOnly { body["only"] = only }
        let raw = await FAPI.post("import", body)
        await MainActor.run {
            pendingImport = nil
            note = raw.bool("ok") ? raw.string("note") : raw.string("error")
        }
    }
}

private struct FShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// MARK: - 心跳：一轮一个标签，灰的是代码现算的，白的是她写的

private struct PromptBlock: Identifiable {
    let id = UUID()
    let kind: String        // locked / edit / gap
    let key: String
    let label: String
    let note: String
    let text: String
    let empty: Bool

    init(_ raw: [String: Any]) {
        kind = raw.string("kind")
        key = raw.string("key")
        label = raw.string("label")
        note = raw.string("note")
        text = raw.string("text")
        empty = raw.bool("empty")
    }
}

/// 0819 她拆表之后：找你那轮和去玩那轮读到的 prompt 已经不一样了，所以一轮一张表，各是各的真身。
private struct PromptTable: Identifiable {
    let id = UUID()
    let kind: String
    let title: String
    let note: String
    let blocks: [PromptBlock]

    init(_ raw: [String: Any]) {
        kind = raw.string("kind")
        title = raw.string("title")
        note = raw.string("note")
        blocks = raw.array("blocks").map { PromptBlock($0) }
    }

    init(kind: String, title: String, note: String, blocks: [PromptBlock]) {
        self.kind = kind; self.title = title; self.note = note; self.blocks = blocks
    }
}

private struct FHeartbeatPage: View {
    let back: () -> Void
    let push: (FRoute) -> Void

    @State private var tables: [PromptTable] = []
    @State private var sel = 0
    @State private var edits: [String: String] = [:]
    @State private var original: [String: String] = [:]
    @State private var loading = true
    @State private var saving = false
    @State private var note = ""

    private var dirty: Bool { edits != original }

    /// 每块白框是哪份文件里的（按段开关在那份里管）
    private static func fileOf(_ key: String) -> (String, String)? {
        switch key {
        case "followup": return ("followup", "心跳 · 追问")
        case "backstop": return ("backstop", "心跳 · 兜底")
        case "followup_alarm": return ("followup_alarm", "心跳 · 订闹钟那段")
        case "wake": return ("wake", "心跳 · 自醒纸条")
        case "libido": return ("libido", "晨勃文案")
        case "morning", "dream", "startle", "dream_startle", "rain_startle": return ("night", "夜里的话")
        default: return ("heartbeat", "心跳文案")
        }
    }

    var body: some View {
        let ink = FInk()
        VStack(spacing: 0) {
            FTopBar(title: "心跳文案", back: back)
            if loading {
                Spacer(); ProgressView().tint(ink.sub); Spacer()
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                        let cols = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)
                        LazyVGrid(columns: cols, spacing: 8) {
                            ForEach(Array(tables.enumerated()), id: \.element.id) { i, t in
                                Button { withAnimation(.easeInOut(duration: 0.15)) { sel = i } } label: {
                                    HStack(spacing: 5) {
                                        if i == sel { Image(systemName: "sparkle").font(.system(size: 10)) }
                                        Text(t.title).lineLimit(2).multilineTextAlignment(.center)
                                    }
                                    .font(FFont.f(13)).tracking(1).foregroundColor(ink.body)
                                    .padding(.horizontal, 6)
                                    .frame(maxWidth: .infinity, minHeight: 42)
                                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(i == sel ? ink.chipSel : ink.card))
                                    .shadow(color: ink.shadow.opacity(i == sel ? 0 : 0.6), radius: 4, y: 2)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16).padding(.top, 8)
                        if tables.indices.contains(sel) { card(tables[sel]) }
                    }
                    .padding(.bottom, 30)
                }
                .scrollDismissesKeyboard(.interactively)
                bottomBar
            }
        }
        .task { await load() }
    }

    private func card(_ t: PromptTable) -> some View {
        let ink = FInk()
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(t.title).font(FFont.f(18)).tracking(1.5).foregroundColor(ink.title)
                Spacer()
                Button {
                    let it = FItem(["key": "heartbeat", "title": "心跳文案"])
                    push(.history(it))
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "clock.arrow.circlepath").font(.system(size: 14, weight: .light))
                        Text("历史").font(FFont.f(13))
                    }
                    .foregroundColor(ink.link)
                }
                .buttonStyle(.plain)
            }
            Text(t.note.isEmpty ? "灰的是代码现算的，看得见改不了 · 白的是你写的" : t.note)
                .font(FFont.f(11.5)).foregroundColor(ink.sub).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            ForEach(t.blocks) { b in block(b) }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(ink.card))
        .shadow(color: ink.shadow, radius: 11, y: 6)
        .padding(.horizontal, 16).padding(.top, 12)
    }

    @ViewBuilder private func block(_ b: PromptBlock) -> some View {
        let ink = FInk()
        if b.kind == "gap" {
            Color.clear.frame(height: 2)
        } else if b.kind == "locked" {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "lock").font(.system(size: 10, weight: .light))
                    Text(b.label).font(FFont.f(10.5)).tracking(0.5)
                }
                Text(b.empty ? "（现在是空的，有未读的时候这块才出现）" : b.text)
                    .font(FFont.f(12.5)).lineSpacing(5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                if !b.note.isEmpty { Text(b.note).font(FFont.f(10)) }
            }
            .foregroundColor(ink.sub)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(ink.cardSoft))
            .padding(.top, 10)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(b.label).font(FFont.f(10.5)).tracking(0.5).foregroundColor(ink.link)
                    Text("\(edits[b.key]?.count ?? 0) 字").font(FFont.f(10.5)).foregroundColor(ink.sub)
                    Spacer()
                    if let fo = Self.fileOf(b.key) {
                        Button {
                            push(.file(FItem(["key": fo.0, "title": fo.1])))
                        } label: {
                            HStack(spacing: 2) {
                                Text("按段开关").font(FFont.f(11))
                                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                            }
                            .foregroundColor(ink.link)
                        }
                        .buttonStyle(.plain)
                    }
                }
                TextField("", text: Binding(get: { edits[b.key] ?? "" }, set: { edits[b.key] = $0 }), axis: .vertical)
                    .font(FFont.f(13.5)).foregroundColor(ink.title).lineSpacing(7)
                if !b.note.isEmpty { Text(b.note).font(FFont.f(10.5)).foregroundColor(ink.sub) }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(ink.card))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(ink.hair, lineWidth: 1))
            .padding(.top, 10)
        }
    }

    private var bottomBar: some View {
        let ink = FInk()
        return HStack(spacing: 10) {
            Text(note.isEmpty ? (dirty ? "改了还没存" : "没改动") : note)
                .font(FFont.f(11)).foregroundColor(note.isEmpty ? ink.sub : ink.body).lineLimit(2)
            Spacer(minLength: 0)
            Button { Task { await save() } } label: {
                Text(saving ? "存着…" : "存下来")
                    .font(FFont.f(13)).tracking(2)
                    .foregroundColor(dirty ? (ink.dark ? .black : .white) : ink.sub)
                    .padding(.horizontal, 24).frame(height: 38)
                    .background(Capsule().fill(dirty ? ink.on : Color.clear))
                    .overlay(Capsule().stroke(dirty ? Color.clear : ink.sub.opacity(0.6), lineWidth: 0.7))
            }
            .buttonStyle(.plain)
            .disabled(!dirty || saving)
        }
        .padding(.horizontal, 18)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .background(ink.page)
    }

    private func load() async {
        let raw = (try? await NativeHouseAPI.object("/api/files/prompt")) ?? [:]
        var ts = raw.array("tables").map { PromptTable($0) }
        if ts.isEmpty {   // 老后端只给一条合并版
            ts = [PromptTable(kind: "all", title: "整条 prompt", note: "",
                              blocks: raw.array("blocks").map { PromptBlock($0) })]
        }
        var e: [String: String] = [:]
        for t in ts {
            for b in t.blocks where b.kind == "edit" { e[b.key] = b.text }
        }
        await MainActor.run {
            tables = ts
            edits = e
            original = e
            if sel >= ts.count { sel = 0 }
            loading = false
        }
    }

    private func save() async {
        await MainActor.run { saving = true }
        // {hdr} 是拼的时候换成 token 的，存回去要写回占位符
        var payload: [String: String] = [:]
        for (k, v) in edits where v != original[k] {
            payload[k] = v.replacingOccurrences(
                of: "-H \"Content-Type: application/json\" -H \"X-Auth-Token: $(cat /root/.ots/secret)\"",
                with: "{hdr}")
        }
        let raw = (try? await NativeHouseAPI.object(
            "/api/files/prompt", method: "POST", body: ["sections": payload])) ?? [:]
        await MainActor.run {
            saving = false
            note = raw.string("note")
            if raw.bool("ok") { original = edits }
        }
        await load()
    }
}
