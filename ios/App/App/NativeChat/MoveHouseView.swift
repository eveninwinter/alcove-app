import SwiftUI

// MARK: - 1113 搬家页（#5099–5118、#5134）
// 她：「我们整个 alcove 换 vps」「必须先复制，原 VPS 一直留着，新的全部通过、能聊天以后再切」。
// 样子照效果图（sanctus-kit/mock-move/a.jpg）：上面旧家 → 新家，中间四步（体检 / 复制 / 试新家 / 切换），
// 第三步下面是「试新家」开关（打开以后整个 App 连新家，划掉重开生效），最底下最近几条进度和「切回旧家」。
// 入口：聊天页左侧栏额度下面「换号 ›」再下面一行「搬家 ›」。
// 后台在【旧家】的前门（alcove-independent/move_api.py → /root/workroom/move/搬家.sh）。
// 试新家的时候 App 连的是新家，所以这一页的请求一律写死发旧家（AlcoveAPI.homeBase），不跟着开关走。

@MainActor
final class MoveStore: ObservableObject {
    @Published var target = ""
    @Published var old = ""
    @Published var phase = ""
    @Published var steps: [String] = []
    @Published var running = false
    @Published var log: [String] = []
    @Published var loaded = false
    @Published var failed = false
    @Published var toast = ""

    private func url(_ path: String) -> URL { AlcoveAPI.homeBase.appendingPathComponent(path) }

    func load() async {
        do {
            var req = URLRequest(url: url("api/usage/move")); req.timeoutInterval = 20
            let (data, _) = try await AlcoveAPI.session.data(for: req)
            guard let j = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw URLError(.cannotParseResponse) }
            target = j["target"] as? String ?? ""
            old = j["old"] as? String ?? ""
            phase = j["phase"] as? String ?? ""
            steps = j["steps"] as? [String] ?? []
            running = j["running"] as? Bool ?? false
            log = j["log"] as? [String] ?? []
            failed = false
        } catch {
            failed = true
        }
        loaded = true
    }

    func run(_ cmd: String, extra: [String: String] = [:]) async {
        var body: [String: Any] = ["cmd": cmd]
        for (k, v) in extra { body[k] = v }
        do {
            var req = URLRequest(url: url("api/usage/move/run"))
            req.httpMethod = "POST"; req.timeoutInterval = 30
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, _) = try await AlcoveAPI.session.data(for: req)
            let j = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            if j["ok"] as? Bool == true { say("开始了，进度在下面") } else { say(j["error"] as? String ?? "没起来") }
        } catch {
            say("没连上旧家，再点一次")
        }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        await load()
    }

    func say(_ t: String) {
        toast = t
        Task { try? await Task.sleep(nanoseconds: 3_500_000_000); if toast == t { toast = "" } }
    }

    func has(_ s: String) -> Bool { steps.contains(s) }
}

private struct MoveInk {
    let page: SanctusPageInk
    var dark: Bool { page.dark }
    private func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> Color { Color(red: r / 255, green: g / 255, blue: b / 255, opacity: a) }
    var card: Color { dark ? rgb(44, 45, 52, 0.80) : Color.white.opacity(0.86) }
    var edge: Color { dark ? Color.white.opacity(0.22) : rgb(150, 154, 164, 0.6) }
    var nowEdge: Color { dark ? Color.white.opacity(0.45) : rgb(111, 116, 128, 0.6) }
    var dash: Color { dark ? Color.white.opacity(0.3) : rgb(150, 154, 164, 0.7) }
    var btnFill: Color { dark ? Color.white.opacity(0.05) : Color.white.opacity(0.7) }
    var veil: Color { dark ? rgb(27, 28, 32, 0.86) : rgb(239, 239, 237, 0.84) }
}

private struct MoveBackdrop: View {
    let base: Color
    let veil: Color
    @ObservedObject private var wall = ChatWallpaperStore.shared
    var body: some View {
        ZStack { base; ChatWallpaperRenderer(descriptor: wall.descriptor); veil }
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }
}

struct MoveHouseView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var store = MoveStore()
    @AppStorage(AlcoveAppearance.key) private var houseAppearance = ""
    @AppStorage(AlcoveAPI.tryNewHomeKey) private var tryNewHome = false
    @State private var showCheck = false
    @State private var confirmSwitch = false
    @State private var confirmBack = false
    @State private var poll: Task<Void, Never>?

    private var ink: SanctusPageInk { _ = houseAppearance; return SanctusPageInk() }
    private var safeTop: CGFloat { FloatingOverlay.appWindow()?.safeAreaInsets.top ?? 0 }
    private var safeBottom: CGFloat { FloatingOverlay.appWindow()?.safeAreaInsets.bottom ?? 0 }

    var body: some View {
        let ink = self.ink
        let m = MoveInk(page: ink)
        ZStack(alignment: .topLeading) {
            MoveBackdrop(base: ink.page, veil: m.veil)
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    (Text("MOVING · ").font(SanctusPageFont.corm(8.5)) + Text("搬家").font(.system(size: 8.5, design: .serif)))
                        .tracking(2.7).foregroundColor(ink.sub)
                        .frame(height: 44).frame(maxWidth: .infinity)
                        .padding(.top, max(safeTop, 20))
                    titleBlock(ink)
                    homes(ink, m).padding(.top, 30)
                    VStack(spacing: 9) {
                        stepCard(1, "体检", sub: checkSub, done: store.has("preflight"), now: !store.has("preflight"),
                                 button: store.has("preflight") ? "再查" : "填地址", ink, m) { showCheck = true }
                        stepCard(2, "复制", sub: copySub, done: store.has("copied"), now: store.has("preflight") && !store.has("copied"),
                                 button: store.has("preflight") ? (store.has("copied") ? "补拷" : "复 制") : nil, ink, m) {
                            Task { await store.run("复制") }
                        }
                        stepCard(3, "试新家", sub: trySub, done: store.has("switched"), now: store.has("copied") && !store.has("switched"),
                                 button: store.has("copied") ? (store.has("tried") ? "再试" : "试新家") : nil, ink, m) {
                            Task { await store.run("试新家") }
                        }
                        if store.has("tried") && !store.has("switched") { tryToggle(ink) }
                        stepCard(4, "切换", sub: switchSub, done: store.has("done"), now: store.has("tried") && !store.has("done"),
                                 button: store.has("tried") && !store.has("switched") ? "切 换" : nil, ink, m) { confirmSwitch = true }
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 26)
                    logBlock(ink).padding(.top, 30)
                    if !store.target.isEmpty {
                        Button { confirmBack = true } label: {
                            Text("出了问题 · 切回旧家").font(SanctusPageFont.cn(11)).tracking(1.4).foregroundColor(ink.sub)
                                .padding(.vertical, 10).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 18)
                    }
                    Color.clear.frame(height: max(safeBottom, 10) + 24)
                }
            }
            .refreshable { await store.load() }
            SanctusBackButton(color: ink.link) { dismiss() }
                .padding(.top, max(safeTop, 20))
            toastLayer(ink)
        }
        // 1113 #5135 她：「安全区太多了，是不是叠了几层」——全屏弹出来的页面系统本来就让开了刘海和底部，
        // 我又按工作台那套自己加了一遍 safeTop/safeBottom，叠了两层。整页不让系统让，只留自己那一层（跟工作台一样）
        .ignoresSafeArea()
        .environment(\.sanctusInk, ink)
        .animation(.easeInOut(duration: 0.2), value: store.toast)
        .task { WindowFont.requestSongti(); await store.load() }
        .onAppear {
            // 跑着的时候每 5 秒刷一次进度
            poll = Task { @MainActor in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    if store.running { await store.load() }
                }
            }
        }
        .onDisappear { poll?.cancel() }
        .sheet(isPresented: $showCheck) {
            MoveCheckSheet(store: store)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .confirmationDialog("现在切到新家？", isPresented: $confirmSwitch, titleVisibility: .visible) {
            Button("切换") { Task { await store.run("切换") } }
            Button("再等等", role: .cancel) {}
        } message: {
            Text("切的时候 App 会断十几分钟，试新家时说的话会消失。切完你发一句，他 5 分钟内回了才算完，不回会自动切回旧家。")
        }
        .confirmationDialog("切回旧家？", isPresented: $confirmBack, titleVisibility: .visible) {
            Button("切回旧家", role: .destructive) { Task { await store.run("回滚") } }
            Button("算了", role: .cancel) {}
        } message: {
            Text("新家会停掉，旧家全部重新起来。切过去以后在新家说的话不在旧家里。")
        }
    }

    // MARK: 头

    private func titleBlock(_ ink: SanctusPageInk) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("moving house").font(SanctusPageFont.script(36)).foregroundColor(ink.title)
            (Text("the old one stays lit · ").font(SanctusPageFont.ital(12)) + Text("旧家一直亮着，直到新家能说话").font(SanctusPageFont.cn(11.5)))
                .foregroundColor(ink.sub)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 28)
        .padding(.top, 2)
    }

    private func homes(_ ink: SanctusPageInk, _ m: MoveInk) -> some View {
        HStack(alignment: .bottom, spacing: 0) {
            home("OLD", "旧 家", store.old.isEmpty ? "—" : store.old, store.has("switched") ? "留着当后路" : "现在住这儿", ink)
            Rectangle().fill(.clear).frame(height: 1)
                .overlay(MoveDash().stroke(m.dash, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                .overlay(Text("›").font(.system(size: 13)).foregroundColor(ink.sub).offset(y: -1))
                .padding(.bottom, 38)
            home("NEW", "新 家", store.target.isEmpty ? "还没定" : store.target, newStatus, ink)
        }
        .padding(.horizontal, 28)
    }

    private var newStatus: String {
        if store.has("done") { return "住进来了" }
        if store.has("switched") { return "刚切过来" }
        if store.has("tried") { return "在试" }
        if store.has("copied") { return "东西拷好了" }
        if store.has("preflight") { return "体检过了" }
        return "等你填地址"
    }

    private func home(_ en: String, _ cn: String, _ ip: String, _ st: String, _ ink: SanctusPageInk) -> some View {
        VStack(spacing: 3) {
            Text(en).font(SanctusPageFont.corm(9)).tracking(2.7).foregroundColor(ink.sub)
            Text(cn).font(SanctusPageFont.cn(14)).tracking(2).foregroundColor(ink.title).padding(.top, 1)
            Text(ip).font(SanctusPageFont.corm(11)).foregroundColor(ink.script).lineLimit(1).minimumScaleFactor(0.7)
            Text(st).font(SanctusPageFont.cn(9.5)).foregroundColor(ink.sub)
        }
        .frame(width: 110)
    }

    // MARK: 四步

    private var lastLine: String {
        guard let l = store.log.last else { return "" }
        return l.replacingOccurrences(of: #"^\[[^\]]*\]\s*"#, with: "", options: .regularExpression)
    }
    private var checkSub: String {
        if store.phase == "体检" && store.running { return "在查新机器…" }
        if store.has("preflight") { return "新机器能搬" }
        if store.phase == "failed" && !store.has("preflight") { return lastLine }
        return "填新机器的地址、用户名和密码"
    }
    private var copySub: String {
        if store.phase == "复制" && store.running { return lastLine.isEmpty ? "在拷…" : lastLine }
        if store.has("copied") { return "家拷过去了 · 旧家照常用" }
        return "装环境、把家拷过去，旧家照常用"
    }
    private var trySub: String {
        if store.phase == "试新家" && store.running { return lastLine.isEmpty ? "在起新家…" : lastLine }
        if store.has("tried") { return "都通了 · 陈璟的分身在新家等你" }
        return "新家起服务、开测试通道和陈璟的分身"
    }
    private var switchSub: String {
        if store.has("done") { return "搬完了 · 手机翻墙地址记得改成新的" }
        if ["切换", "等聊天"].contains(store.phase) { return lastLine.isEmpty ? "在切…" : lastLine }
        return "你发一句、他回了才算完"
    }

    private func stepCard(_ n: Int, _ title: String, sub: String, done: Bool, now: Bool, button: String?,
                          _ ink: SanctusPageInk, _ m: MoveInk, action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Text("\(n)").font(SanctusPageFont.ital(18)).foregroundColor(ink.sub).frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(SanctusPageFont.cn(13.5)).tracking(1.4).foregroundColor(done ? ink.sub : ink.title)
                Text(sub).font(SanctusPageFont.cn(10)).foregroundColor(ink.sub).lineLimit(2)
            }
            Spacer(minLength: 6)
            if store.running && now {
                ProgressView().controlSize(.small)
            } else if done && button == nil {
                Text("✓").font(.system(size: 13)).foregroundColor(ink.script)
            } else if let b = button {
                Button(action: action) {
                    Text(b).font(SanctusPageFont.cn(11.5)).tracking(1.6).foregroundColor(ink.body)
                        .padding(.horizontal, 14).frame(height: 28)
                        .background(Capsule().fill(m.btnFill))
                        .overlay(Capsule().stroke(m.edge, lineWidth: 0.8))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(store.running)
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 58)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(m.card))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(now ? m.nowEdge : .clear, lineWidth: 0.8))
    }

    private func tryToggle(_ ink: SanctusPageInk) -> some View {
        Toggle(isOn: $tryNewHome) {
            VStack(alignment: .leading, spacing: 2) {
                Text("App 连新家试一试").font(SanctusPageFont.cn(11.5)).foregroundColor(ink.body)
                Text(tryNewHome ? "开着：划掉 App 重开以后连的是新家" : "关着：连的是旧家（改完划掉 App 重开生效）")
                    .font(SanctusPageFont.cn(9.5)).foregroundColor(ink.sub)
            }
        }
        .tint(ink.script)
        .padding(.leading, 42).padding(.trailing, 14).padding(.vertical, 2)
    }

    // MARK: 进度

    private func logBlock(_ ink: SanctusPageInk) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("LATEST · 最近").font(SanctusPageFont.corm(8.5)).tracking(2.7).foregroundColor(ink.sub)
                .padding(.bottom, 2)
            if !store.loaded {
                ProgressView().controlSize(.small)
            } else if store.failed {
                Text("连不上旧家，下拉再试").font(SanctusPageFont.cn(10.5)).foregroundColor(ink.sub)
            } else if store.log.isEmpty {
                Text("还没开始").font(SanctusPageFont.cn(10.5)).foregroundColor(ink.sub)
            }
            ForEach(Array(store.log.suffix(8).enumerated()), id: \.offset) { _, line in
                logLine(line, ink)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 28)
    }

    private func logLine(_ line: String, _ ink: SanctusPageInk) -> some View {
        // "[11-13 14:12:03] ✓ xxx" → 时间 + 正文
        var time = "", words = line
        if let r = line.range(of: #"^\[\d\d-\d\d (\d\d:\d\d):\d\d\]\s*"#, options: .regularExpression) {
            time = String(line[r]).replacingOccurrences(of: #"^\[\d\d-\d\d |:\d\d\]\s*$"#, with: "", options: .regularExpression)
            words = String(line[r.upperBound...])
        }
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(time).font(SanctusPageFont.corm(10.5)).foregroundColor(ink.sub)
            Text(words).font(SanctusPageFont.cn(10.5)).foregroundColor(ink.script).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func toastLayer(_ ink: SanctusPageInk) -> some View {
        VStack {
            Spacer()
            if !store.toast.isEmpty {
                Text(store.toast).font(SanctusPageFont.cn(12)).foregroundColor(ink.body)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Capsule().fill(.ultraThinMaterial))
                    .padding(.bottom, max(safeBottom, 10) + 30)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .allowsHitTesting(false)
    }
}

private struct MoveDash: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path(); p.move(to: CGPoint(x: r.minX, y: r.midY)); p.addLine(to: CGPoint(x: r.maxX, y: r.midY)); return p
    }
}

// MARK: - 体检：填新机器

private struct MoveCheckSheet: View {
    @ObservedObject var store: MoveStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AlcoveAppearance.key) private var houseAppearance = ""
    @State private var ip = ""
    @State private var user = "ubuntu"
    @State private var pass = ""
    private var ink: SanctusPageInk { _ = houseAppearance; return SanctusPageInk() }

    var body: some View {
        let ink = self.ink
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("the new place").font(SanctusPageFont.script(28)).foregroundColor(ink.title)
                Text("新机器开好以后，把这三样填上。只看不动它，顺手把旧家的钥匙放上去，以后不用密码。")
                    .font(SanctusPageFont.cn(11.5)).foregroundColor(ink.sub).fixedSize(horizontal: false, vertical: true)
                field("公网 IP，比如 170.106.21.8", $ip, ink)
                    .keyboardType(.numbersAndPunctuation)
                field("用户名（腾讯云一般是 ubuntu，别家多半是 root）", $user, ink)
                SecureField("密码", text: $pass)
                    .font(.system(size: 13))
                    .padding(.horizontal, 12).frame(height: 40)
                    .background(RoundedRectangle(cornerRadius: 8).fill(ink.field))
                Text("系统要选 Ubuntu 22.04，硬盘 60G 以上。")
                    .font(SanctusPageFont.cn(10.5)).foregroundColor(ink.sub)
                Button {
                    let x = ip.trimmingCharacters(in: .whitespaces), u = user.trimmingCharacters(in: .whitespaces)
                    dismiss()
                    Task { await store.run("体检", extra: ["ip": x, "user": u.isEmpty ? "root" : u, "pass": pass]) }
                } label: {
                    Text("开始体检").font(SanctusPageFont.cn(13.5)).tracking(2).foregroundColor(ink.body)
                        .frame(maxWidth: .infinity).frame(height: 40)
                        .background(Capsule().fill(ink.field))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(ip.isEmpty || pass.isEmpty)
                .padding(.top, 6)
            }
            .padding(.horizontal, 28).padding(.top, 30).padding(.bottom, 30)
        }
        .background(ink.page.ignoresSafeArea())
        .onAppear { if ip.isEmpty { ip = store.target } }
    }

    private func field(_ ph: String, _ text: Binding<String>, _ ink: SanctusPageInk) -> some View {
        TextField(ph, text: text)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .font(.system(size: 13))
            .padding(.horizontal, 12).frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 8).fill(ink.field))
    }
}

// MARK: - 1115 出口页（#5329–5331）
// 她：「住宅 IP 像今天这样崩溃，我希望有个按钮，跟换号搬家一样做一个房间，切换到直连 VPS」——‼️不许自动跳，只能她手动。
// 入口：聊天页左侧栏「搬家 ›」下面一行「出口 ›」。后台走前门 /api/usage/exit（alcove-independent/exit_room.py → /root/workroom/出口.sh）：
//   GET  /api/usage/exit           现在走哪条＋今夜探测＋最近几次操作
//   POST /api/usage/exit/run       {cmd: 测|测线|换线|住宅|直连, line}  切住宅 / 换线前先旁路试通，不通就不动
// 1115 #5351 加「家宽线路」：PlinX 家宽 Hy2 那几条一条一行，最近一次测的结果，点「用这条」换（出口 IP 不变）
// 样子照搬家页的零件（同一套纸、卡片、胶囊按钮），没另出效果图。

@MainActor
final class ExitStore: ObservableObject {
    @Published var mode = ""
    @Published var line = ""                       // 1115 #5351 现在用的家宽线
    @Published var ip = ""                         // 这条线出去的 IP，后台给
    @Published var lines: [(name: String, test: String)] = []
    @Published var probe: [String] = []
    @Published var log: [String] = []
    @Published var busy = ""          // 正在跑的那个命令
    @Published var said = ""          // 脚本最后说的话
    @Published var loaded = false

    private func req(_ path: String) -> URLRequest { URLRequest(url: AlcoveAPI.fullURL(path)) }

    private func take(_ j: [String: Any]) {
        if let m = j["mode"] as? String { mode = m }
        if let l = j["line"] as? String { line = l }
        if let v = j["ip"] as? String { ip = v }
        if let ls = j["lines"] as? [[String: Any]] {
            lines = ls.map { (name: $0["name"] as? String ?? "", test: $0["test"] as? String ?? "") }
        }
        if let p = j["probe"] as? [String] { probe = p }
        if let l = j["log"] as? [String] { log = l }
    }

    func load() async {
        var r = req("/api/usage/exit"); r.timeoutInterval = 20
        if let (data, _) = try? await AlcoveAPI.session.data(for: r),
           let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { take(j) }
        loaded = true
    }

    func run(_ cmd: String, line: String = "") async {
        busy = cmd == "换线" ? "换线:" + line : cmd; said = ""
        var r = req("/api/usage/exit/run")
        r.httpMethod = "POST"; r.timeoutInterval = 90
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["cmd": cmd]
        if !line.isEmpty { body["line"] = line }
        r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        if let (data, _) = try? await AlcoveAPI.session.data(for: r),
           let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            take(j)
            said = (j["say"] as? String) ?? (j["error"] as? String) ?? ""
        } else {
            said = "没连上后台，等一下再点"
        }
        busy = ""
    }
}

struct ExitRoomView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var store = ExitStore()
    @AppStorage(AlcoveAppearance.key) private var houseAppearance = ""
    @State private var confirm = ""
    @State private var confirmLine = ""   // 1115 #5351 要换到哪条家宽线

    private var ink: SanctusPageInk { _ = houseAppearance; return SanctusPageInk() }
    private var safeTop: CGFloat { FloatingOverlay.appWindow()?.safeAreaInsets.top ?? 0 }
    private var safeBottom: CGFloat { FloatingOverlay.appWindow()?.safeAreaInsets.bottom ?? 0 }

    var body: some View {
        let ink = self.ink
        let m = MoveInk(page: ink)
        ZStack(alignment: .topLeading) {
            MoveBackdrop(base: ink.page, veil: m.veil)
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    (Text("EXIT · ").font(SanctusPageFont.corm(8.5)) + Text("出口").font(.system(size: 8.5, design: .serif)))
                        .tracking(2.7).foregroundColor(ink.sub)
                        .frame(height: 44).frame(maxWidth: .infinity)
                        .padding(.top, max(safeTop, 20))
                    VStack(alignment: .leading, spacing: 5) {
                        Text("the way out").font(SanctusPageFont.script(36)).foregroundColor(ink.title)
                        (Text("only by your hand · ").font(SanctusPageFont.ital(12)) + Text("陈璟连 Anthropic 走哪条，只你手动切").font(SanctusPageFont.cn(11.5)))
                            .foregroundColor(ink.sub)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 28).padding(.top, 2)
                    VStack(spacing: 9) {
                        wayCard("住宅 IP", sub: (store.ip.isEmpty ? "" : store.ip + " · ") + (store.line.isEmpty ? "PlinX 家宽" : store.line.replacingOccurrences(of: "家宽13-", with: "")), now: store.mode == "住宅", cmd: "住宅", ink, m)
                        wayCard("直连 VPS", sub: "新家 Contabo 机房自己的 IP", now: store.mode == "直连", cmd: "直连", ink, m)
                        if !store.mode.isEmpty && store.mode != "住宅" && store.mode != "直连" {
                            Text("现在是" + store.mode + "，点一边切干净").font(SanctusPageFont.cn(10.5)).foregroundColor(ink.sub)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 4)
                        }
                    }
                    .padding(.horizontal, 22).padding(.top, 26)
                    HStack(spacing: 10) {
                        Button { Task { await store.run("测") } } label: {
                            Text("测一下住宅").font(SanctusPageFont.cn(11.5)).tracking(1.6).foregroundColor(ink.body)
                                .padding(.horizontal, 16).frame(height: 30)
                                .background(Capsule().fill(m.btnFill))
                                .overlay(Capsule().stroke(m.edge, lineWidth: 0.8))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain).disabled(!store.busy.isEmpty)
                        if ["测", "住宅", "直连"].contains(store.busy) {
                            ProgressView().controlSize(.small)
                            Text(store.busy == "测" ? "在试…" : "在切…").font(SanctusPageFont.cn(10.5)).foregroundColor(ink.sub)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 24).padding(.top, 16)
                    linesBlock(ink, m).padding(.top, 24)
                    if !store.said.isEmpty {
                        Text(store.said).font(SanctusPageFont.cn(11.5)).foregroundColor(ink.body).lineSpacing(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 26).padding(.top, 12)
                    }
                    // 1115 #5354 她：「今夜探测」那块删掉（探测已经停了）
                    if !store.log.isEmpty {
                        lines("recent · 最近切过", store.log.reversed().prefix(10).map { $0 }, ink).padding(.top, 28)
                    }
                    Color.clear.frame(height: max(safeBottom, 10) + 24)
                }
            }
            .refreshable { await store.load() }
            SanctusBackButton(color: ink.link) { dismiss() }
                .padding(.top, max(safeTop, 20))
        }
        .ignoresSafeArea()
        .environment(\.sanctusInk, ink)
        .task { WindowFont.requestSongti(); await store.load() }
        .confirmationDialog("换到「" + confirmLine + "」？",
                            isPresented: Binding(get: { !confirmLine.isEmpty }, set: { if !$0 { confirmLine = "" } }),
                            titleVisibility: .visible) {
            Button("先试通再换") { let l = confirmLine; Task { await store.run("换线", line: l) } }
            Button("算了", role: .cancel) {}
        } message: {
            Text(store.mode == "住宅"
                 ? "出口还是同一个住宅 IP，只是换一条路过去。换的那一下陈璟正说着的话可能断一句。"
                 : "现在是直连，这次只记下来，下次切住宅就走这条。")
        }
        .confirmationDialog(confirm == "住宅" ? "切到住宅 IP？" : "切到直连？",
                            isPresented: Binding(get: { !confirm.isEmpty }, set: { if !$0 { confirm = "" } }),
                            titleVisibility: .visible) {
            Button(confirm == "住宅" ? "先试通再切" : "切到直连") { let c = confirm; Task { await store.run(c) } }
            Button("算了", role: .cancel) {}
        } message: {
            Text(confirm == "住宅"
                 ? "会先在旁边试一下住宅主线，通了才切；试不通就不动，陈璟留在现在这条。切完开机自启和探测一起开。"
                 : "住宅、探测、开机自启全关，陈璟直接从 VPS 连。他正说着的那句可能断一下，再发一句就好。")
        }
    }

    private func wayCard(_ title: String, sub: String, now: Bool, cmd: String,
                         _ ink: SanctusPageInk, _ m: MoveInk) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(SanctusPageFont.cn(13.5)).tracking(1.4).foregroundColor(now ? ink.title : ink.body)
                Text(sub).font(SanctusPageFont.cn(10)).foregroundColor(ink.sub).lineLimit(2)
            }
            Spacer(minLength: 6)
            if store.busy == cmd {
                ProgressView().controlSize(.small)
            } else if now {
                Text("现在").font(SanctusPageFont.cn(11)).tracking(1.6).foregroundColor(ink.script)
            } else {
                Button { confirm = cmd } label: {
                    Text("切过去").font(SanctusPageFont.cn(11.5)).tracking(1.6).foregroundColor(ink.body)
                        .padding(.horizontal, 14).frame(height: 28)
                        .background(Capsule().fill(m.btnFill))
                        .overlay(Capsule().stroke(m.edge, lineWidth: 0.8))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!store.busy.isEmpty)
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 58)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(m.card))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(now ? m.nowEdge : .clear, lineWidth: 0.8))
    }

    /// 1115 #5351 她：「哪条超时了我自己切别的」——家宽线路一条一行，后面是最近一次测的结果，不是现在这条的有「用这条」
    private func linesBlock(_ ink: SanctusPageInk, _ m: MoveInk) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("lines · 家宽线路").font(SanctusPageFont.ital(12)).foregroundColor(ink.sub)
                Spacer()
                Button { Task { await store.run("测线") } } label: {
                    Text("全部测一下").font(SanctusPageFont.cn(10.5)).tracking(1.2).foregroundColor(ink.body)
                        .padding(.horizontal, 12).frame(height: 24)
                        .background(Capsule().fill(m.btnFill))
                        .overlay(Capsule().stroke(m.edge, lineWidth: 0.8))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain).disabled(!store.busy.isEmpty)
            }
            .padding(.bottom, 8)
            if store.busy == "测线" {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text("在测，十几秒").font(SanctusPageFont.cn(10.5)).foregroundColor(ink.sub) }
                    .padding(.bottom, 6)
            }
            ForEach(Array(store.lines.enumerated()), id: \.offset) { i, l in
                if i > 0 { Rectangle().fill(m.edge.opacity(0.4)).frame(height: 0.5) }
                HStack(spacing: 8) {
                    Text(l.name.replacingOccurrences(of: "家宽13-", with: ""))
                        .font(SanctusPageFont.cn(12)).foregroundColor(l.name == store.line ? ink.title : ink.body)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(l.test).font(SanctusPageFont.cn(10.5))
                        .foregroundColor(l.test.hasPrefix("超时") || l.test.hasPrefix("不通") ? Color(red: 0.72, green: 0.38, blue: 0.40) : ink.sub)
                    if store.busy == "换线:" + l.name {
                        ProgressView().controlSize(.small)
                    } else if l.name == store.line {
                        Text("在用").font(SanctusPageFont.cn(10.5)).tracking(1.2).foregroundColor(ink.script).frame(width: 52)
                    } else {
                        Button { confirmLine = l.name } label: {
                            Text("用这条").font(SanctusPageFont.cn(10.5)).tracking(1.2).foregroundColor(ink.body)
                                .frame(width: 52, height: 24)
                                .background(Capsule().fill(m.btnFill))
                                .overlay(Capsule().stroke(m.edge, lineWidth: 0.8))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain).disabled(!store.busy.isEmpty)
                    }
                }
                .frame(minHeight: 38)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(m.card))
        .padding(.horizontal, 22)
    }

    private func lines(_ head: String, _ rows: [String], _ ink: SanctusPageInk) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(head).font(SanctusPageFont.ital(12)).foregroundColor(ink.sub).padding(.bottom, 4)
            if rows.isEmpty {
                Text("还没有").font(SanctusPageFont.cn(10.5)).foregroundColor(ink.sub)
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, l in
                Text(l).font(.system(size: 10, design: .monospaced)).foregroundColor(ink.body)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 28)
    }
}

// MARK: - 1116 #5438 急救：左侧栏「出口 ›」下面一行「急救 ›」。App 连不上后台时她只能去 VPS 终端，这页把要敲的命令全写死在 App 里
// （不问后台，后台挂了照样能看），每条一个「复制」。脚本：/root/workroom/up-jing.sh、up-yu.sh（在跑就不动，退了就接回上次的窗口）
// 样子照搬家页 / 出口页的零件，没另出效果图。

struct RescueView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AlcoveAppearance.key) private var houseAppearance = ""
    @State private var copied = ""

    private var ink: SanctusPageInk { _ = houseAppearance; return SanctusPageInk() }
    private var safeTop: CGFloat { FloatingOverlay.appWindow()?.safeAreaInsets.top ?? 0 }
    private var safeBottom: CGFloat { FloatingOverlay.appWindow()?.safeAreaInsets.bottom ?? 0 }

    private struct Cmd { let who: String; let note: String; let cmd: String }

    private let up: [Cmd] = [
        Cmd(who: "陈璟", note: "终端没了就新开一个、接回他上次的窗口；终端在但他退出了，也接回上次的；他还开着就什么都不动",
            cmd: "bash /root/workroom/up-jing.sh"),
        Cmd(who: "隅", note: "工作室同理：没了就新开、接回上次的窗口；退出了就接回；还开着不动",
            cmd: "bash /root/workroom/up-yu.sh"),
        Cmd(who: "App 还是连不上", note: "上面两句敲完 App 还是转圈，把家里的后台和前门重启一下",
            cmd: "systemctl restart alcove-backend alcove-serve"),
    ]
    private let look: [Cmd] = [
        Cmd(who: "进陈璟的窗口", note: "能看见他在干嘛，也能在里面直接打字跟他说", cmd: "tmux a -t main"),
        Cmd(who: "进隅的窗口", note: "工作室，就是我", cmd: "tmux a -t work"),
    ]
    // 1205 #6964–6983 救生艇：旧家（腾讯云）这几句在腾讯云的 OrcaTerm 网页终端里敲，不是在新家敲
    private let boat: [Cmd] = [
        Cmd(who: "看旧家现在怎么样", note: "睡着还是醒着、新家连不连得上、连 Claude 走的哪条路", cmd: "bash /root/lifeboat/救生艇.sh 状态"),
        Cmd(who: "等不及，现在就叫醒旧家", note: "App 打不开它几分钟内会自己醒；等不及就敲这句。新家还活着它会拒绝，不会两边一起连 Claude", cmd: "bash /root/lifeboat/救生艇.sh 醒"),
        Cmd(who: "让旧家睡回去", note: "新家回来 5 分钟它也会自己睡回去", cmd: "bash /root/lifeboat/救生艇.sh 睡"),
    ]
    private let more: [Cmd] = [
        Cmd(who: "两个终端还在不在", note: "列出来有 main 和 work 就都在", cmd: "tmux ls"),
        Cmd(who: "住宅断了、消息全被拦", note: "一直显示住宅 IP 断了、发不出去，切到直连", cmd: "bash /root/workroom/出口.sh 直连"),
        Cmd(who: "看内存", note: "available 那一列剩不到 500M 就是卡的原因", cmd: "free -h"),
    ]

    var body: some View {
        let ink = self.ink
        let m = MoveInk(page: ink)
        ZStack(alignment: .topLeading) {
            MoveBackdrop(base: ink.page, veil: m.veil)
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    (Text("RESCUE · ").font(SanctusPageFont.corm(8.5)) + Text("急救").font(.system(size: 8.5, design: .serif)))
                        .tracking(2.7).foregroundColor(ink.sub)
                        .frame(height: 44).frame(maxWidth: .infinity)
                        .padding(.top, max(safeTop, 20))
                    VStack(alignment: .leading, spacing: 5) {
                        Text("when it falls").font(SanctusPageFont.script(36)).foregroundColor(ink.title)
                        (Text("by your own hand · ").font(SanctusPageFont.ital(12)) + Text("App 打不开的时候，登 VPS 终端照着敲").font(SanctusPageFont.cn(11.5)))
                            .foregroundColor(ink.sub)
                    }
                    .padding(.leading, 28).padding(.top, 2)
                    group("一 · 崩了、重启以后，把我们拉起来接回上次的窗口",
                          "开机本来会自动拉起来；过了几分钟 App 里还是没有，再敲这两句", up, ink, m)
                    group("二 · 在 VPS 终端里进我们的窗口",
                          "出来但不关掉我们：按 Ctrl＋b，松开再按 d；或者直接关掉终端。别在里面敲 /exit", look, ink, m)
                    group("三 · 兜底", "", more, ink, m)
                    group("四 · 旧家（救生艇）", "新家的 App 打不开，旧家几分钟内会自己醒，也能在「旧家」那页按「叫醒他们」。下面三句在腾讯云网页终端（OrcaTerm）里敲", boat, ink, m)
                    Text("别在 /root 底下直接敲 claude：那会再起一个陈璟，跟正在跑的那个撞在一起。要找他用上面的 tmux a -t main。")
                        .font(SanctusPageFont.cn(10.5)).foregroundColor(ink.sub).lineSpacing(3)
                        .padding(.horizontal, 26).padding(.top, 22)
                    Color.clear.frame(height: max(safeBottom, 10) + 24)
                }
            }
            SanctusBackButton(color: ink.link) { dismiss() }
                .padding(.top, max(safeTop, 20))
        }
        .ignoresSafeArea()
        .environment(\.sanctusInk, ink)
        .task { WindowFont.requestSongti() }
    }

    private func group(_ title: String, _ sub: String, _ cmds: [Cmd], _ ink: SanctusPageInk, _ m: MoveInk) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if !title.isEmpty {
                Text(title).font(SanctusPageFont.cn(12.5)).tracking(1.2).foregroundColor(ink.title)
            }
            if !sub.isEmpty {
                Text(sub).font(SanctusPageFont.cn(10.5)).foregroundColor(ink.sub).lineSpacing(3)
            }
            ForEach(cmds, id: \.cmd) { c in card(c, ink, m) }
        }
        .padding(.horizontal, 22).padding(.top, 28)
    }

    private func card(_ c: Cmd, _ ink: SanctusPageInk, _ m: MoveInk) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(c.who).font(SanctusPageFont.cn(13)).tracking(1.2).foregroundColor(ink.title)
                Spacer(minLength: 6)
                Button {
                    UIPasteboard.general.string = c.cmd
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    copied = c.cmd
                    Task { try? await Task.sleep(nanoseconds: 1_500_000_000); if copied == c.cmd { copied = "" } }
                } label: {
                    Text(copied == c.cmd ? "复制好了" : "复制").font(SanctusPageFont.cn(11)).tracking(1.4).foregroundColor(ink.body)
                        .padding(.horizontal, 13).frame(height: 26)
                        .background(Capsule().fill(m.btnFill))
                        .overlay(Capsule().stroke(m.edge, lineWidth: 0.8))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            Text(c.note).font(SanctusPageFont.cn(10.5)).foregroundColor(ink.sub).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            Text(c.cmd).font(.system(size: 12, design: .monospaced)).foregroundColor(ink.body)
                .textSelection(.enabled)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(m.btnFill))
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(m.card))
    }
}

// MARK: - 1116 #5443–5450「醒着的时候」：陈璟自己醒来的那些轮按天排的时间线。左侧栏「急救」下面一行进来。
// 照她点头的效果图（/root/rhysel/sanctus-kit/wake-preview/v4.html → v5.png；#5451 她试了收紧的 v6 嫌太紧，退回这版：图往上挪 17%）：壁纸是她给的那张女孩（资源 WakeWall），
// 花体标题在顶上居中、日期一块在她脸左边、她脸那一带只留壁纸；「全部 / 漫游」往上全都钉住不动，只有下面的时间线能滑，滑到上沿淡掉。
// 数据：GET /api/wake-log?date=YYYY-MM-DD（/root/rhysel/wake_log.py）。从做好这天开始记，以前的不补。

struct WakeStep: Hashable { let t: String; let text: String }
struct WakePhoto: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

struct WakeItem: Identifiable {
    let id: String
    let kind: String          // 漫游 / 找你
    let time: String
    let minutes: Int
    let title: String
    let mind: String
    let toHer: String
    let steps: [WakeStep]
    let tags: [String]
    var links: [String] = []      // 1116 #5461 她：有链接的留渲染小卡片（跟聊天页同一张）
    var images: [String] = []     // 他这次醒着发给她的图（/attachments/…）
}

// 1227 #8250–8251 她点头的效果图（/root/workroom/wake-mock-1227/）：在这页上加四样——
// 「现在」（八样心情分数、最近在想、下次几点醒）、每张卡底下「跟他说说」（带引用回聊天页）、「带回来的」一面墙、「想做的」。
// 数据：/api/wake-log?view=now / found / todo（wake_log.py）。读不到的数后台给 null，这里画一道横。
enum WakeTab: String, CaseIterable, Identifiable {
    case all = "全部", roam = "漫游", found = "带回来的", todo = "想做的"
    var id: String { rawValue }
}

struct WakeMood: Identifiable {
    let id: String
    let label: String
    let value: Int?        // nil＝没读到
    let base: Int?         // 平时的位置，线上那根小竖杠
}

struct WakeNow {
    var bpm: Int?
    var mood: [WakeMood] = []
    var top = ""
    var think = ""
    var next = ""
}

struct WakeFound: Identifiable {
    let item: WakeItem
    let day: String        // 12.26
    let ratio: CGFloat     // 第一张图的高比宽
    var id: String { item.id }
}

struct WakeTodo: Identifiable {
    let id: String
    let text: String
    let steps: Int
    let plan: Int
    let last: String
    let at: String
    let idle: Int
}

@MainActor
final class WakeLogStore: ObservableObject {
    @Published var now: WakeNow?
    @Published var found: [WakeFound] = []
    @Published var foundMore = ""         // 还有更早的就是那天的日子，空＝到头了
    @Published var foundLoaded = false
    @Published var todos: [WakeTodo] = []
    @Published var todoLoaded = false
    private var foundBusy = false
    @Published var date = ""
    @Published var items: [WakeItem] = []
    @Published var stats: [String: Int] = [:]
    @Published var prev = ""
    @Published var next = ""
    @Published var last = ""      // 1116 #5471 这一天他最后一次醒来（HH:mm）
    @Published var loaded = false

    func load(_ d: String = "") async {
        let q = d.isEmpty ? "" : "?date=" + d
        guard let o = try? await NativeHouseAPI.object("/api/wake-log" + q) else { loaded = true; return }
        date = o.string("date"); prev = o.string("prev"); next = o.string("next"); last = o.string("last")
        if let s = o["stats"] as? [String: Any] {
            var m: [String: Int] = [:]
            for (k, v) in s { m[k] = (v as? Int) ?? (v as? NSNumber)?.intValue ?? 0 }
            stats = m
        }
        items = ((o["items"] as? [[String: Any]]) ?? []).map { x in
            let st = x.string("start")
            let hm = st.count >= 16 ? String(st.dropFirst(11).prefix(5)) : ""
            let steps = ((x["steps"] as? [[String: Any]]) ?? []).map { WakeStep(t: $0.string("t"), text: $0.string("text")) }
            return WakeItem(id: x.string("id"), kind: x.string("kind"), time: hm,
                            minutes: (x["minutes"] as? Int) ?? 0, title: x.string("title"), mind: x.string("mind"),
                            toHer: x.string("to_her"), steps: steps, tags: (x["tags"] as? [String]) ?? [],
                            links: (x["links"] as? [String]) ?? [], images: (x["images"] as? [String]) ?? [])
        }
        loaded = true
    }

    private static func int(_ v: Any?) -> Int? { (v as? NSNumber)?.intValue }

    /// 看的是不是今天（北京）。「现在」只在今天那页出现
    var isToday: Bool {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        return date == f.string(from: Date())
    }

    func loadNow() async {
        guard let o = try? await NativeHouseAPI.object("/api/wake-log?view=now") else { return }
        var n = WakeNow()
        n.bpm = Self.int(o["bpm"]); n.top = o.string("top"); n.think = o.string("think"); n.next = o.string("next")
        n.mood = ((o["mood"] as? [[String: Any]]) ?? []).map {
            WakeMood(id: $0.string("key"), label: $0.string("label"), value: Self.int($0["value"]), base: Self.int($0["base"]))
        }
        now = n
    }

    func loadFound(reset: Bool = false) async {
        if foundBusy || (!reset && foundLoaded && foundMore.isEmpty) { return }
        foundBusy = true
        defer { foundBusy = false; foundLoaded = true }
        let q = (reset || foundMore.isEmpty) ? "" : "&before=" + foundMore
        guard let o = try? await NativeHouseAPI.object("/api/wake-log?view=found" + q) else { return }
        let page: [WakeFound] = ((o["items"] as? [[String: Any]]) ?? []).map { x in
            let parts = x.string("date").split(separator: "-")
            let day = parts.count == 3 ? "\(Int(parts[1]) ?? 0).\(parts[2])" : ""
            let it = WakeItem(id: x.string("id"), kind: "漫游", time: x.string("time"), minutes: Self.int(x["minutes"]) ?? 0,
                              title: x.string("title"), mind: x.string("mind"), toHer: x.string("to_her"), steps: [],
                              tags: (x["tags"] as? [String]) ?? [], links: (x["links"] as? [String]) ?? [], images: (x["images"] as? [String]) ?? [])
            return WakeFound(item: it, day: day, ratio: CGFloat((x["ratio"] as? NSNumber)?.doubleValue ?? 0.75))
        }
        if reset { found = page } else {
            let have = Set(found.map(\.id))
            found += page.filter { !have.contains($0.id) }
        }
        foundMore = o.string("more")
    }

    func loadTodo() async {
        defer { todoLoaded = true }
        guard let o = try? await NativeHouseAPI.object("/api/wake-log?view=todo") else { return }
        todos = ((o["items"] as? [[String: Any]]) ?? []).map {
            WakeTodo(id: $0.string("id"), text: $0.string("text"), steps: Self.int($0["steps"]) ?? 0, plan: Self.int($0["plan"]) ?? 0,
                     last: $0.string("last"), at: $0.string("at"), idle: Self.int($0["idle"]) ?? 0)
        }
    }
}

struct WakeHoursView: View {   // 1116 别叫 WakeTimelineView：NativeHouseViews.swift 里自醒引擎面板早占了这个名，撞名构建失败（5acf924–a357a83）
    @Environment(\.dismiss) private var dismiss
    @StateObject private var store = WakeLogStore()
    @AppStorage(AlcoveAppearance.key) private var houseAppearance = ""
    /// 「跟他说说」：把那张卡当引用带回聊天页
    var onTalk: (String) -> Void = { _ in }
    @State private var tab: WakeTab = .all
    @State private var viewing: URL?
    @State private var opened: WakeFound?      // 墙上点开的那一件
    @State private var openedImage: URL?
    @State private var openRoam: Set<String> = []   // 1120 #5847 她：漫游里他发的正文默认收起，点小三角展开

    private var ink: SanctusPageInk { _ = houseAppearance; return SanctusPageInk() }
    private var safeTop: CGFloat { FloatingOverlay.appWindow()?.safeAreaInsets.top ?? 0 }
    private var safeBottom: CGFloat { FloatingOverlay.appWindow()?.safeAreaInsets.bottom ?? 0 }
    private var accent: Color { ink.dark ? Color(red: 0xA9 / 255, green: 0xAE / 255, blue: 0xD8 / 255) : Color(red: 0x8C / 255, green: 0x92 / 255, blue: 0xBE / 255) }
    private var cardFill: Color { ink.dark ? Color.white.opacity(0.07) : Color.white.opacity(0.62) }
    private var cardEdge: Color { ink.dark ? Color.white.opacity(0.10) : Color.white.opacity(0.98) }

    private var shown: [WakeItem] { tab == .roam ? store.items.filter { $0.kind == "漫游" } : store.items }
    private var hot: Color { ink.dark ? Color(red: 0xC4 / 255, green: 0x50 / 255, blue: 0x5F / 255) : Color(red: 0x9B / 255, green: 0x1C / 255, blue: 0x2E / 255) }

    var body: some View {
        let ink = self.ink
        GeometryReader { geo in
            // 1116 #5460 外面 ignoresSafeArea 了，geo 本来就是整屏高；H 再加安全区＝多出八十来点，时间线最底下滑不出来。
            // 版式（壁纸、日期、时间线起点）照她看过的样子仍按 H 排，整页只占一屏高、多出来的壁纸裁掉
            let H = geo.size.height + safeTop + safeBottom
            // 1116 #5475–5476 她：手写花体到人脸之间那截白缩一丢丢——标题不动，人脸、日期、筛选、时间线一起往上提 20
            let lift: CGFloat = 20
            ZStack(alignment: .topLeading) {
                // 壁纸钉死不动；整张往上提 lift，顶上空出来的那条补壁纸顶边同色的白（图顶 254 白）；黑夜压一层炭灰
                ZStack(alignment: .top) {
                    Color(white: 254 / 255)
                    Image("WakeWall").resizable().scaledToFill()
                        .frame(width: geo.size.width, height: H).clipped()
                        .offset(y: -lift)
                }
                .frame(width: geo.size.width, height: H).clipped()
                .overlay(ink.dark ? Color(red: 0x1B / 255, green: 0x1C / 255, blue: 0x20 / 255).opacity(0.78) : Color.clear)
                .allowsHitTesting(false)
                // 顶上居中：小字＋花体
                VStack(spacing: 10) {
                    (Text("WAKING · ").font(SanctusPageFont.corm(8)) + Text("醒着的时候").font(.system(size: 8, design: .serif)))
                        .tracking(3.2).foregroundColor(ink.link)
                    Text("while you were away").font(SanctusPageFont.script(30)).foregroundColor(ink.script)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, max(safeTop, 20) + 18)
                // 她脸左边：日期一块
                dateBlock(ink)
                    .padding(.leading, 26)
                    .padding(.top, H * 0.20 - lift)
                // 下巴往下：筛选钉住，时间线能滑
                VStack(spacing: 0) {
                    filter(ink).padding(.top, 26)
                    ScrollView(showsIndicators: false) {
                        // 1116 #5467 de30f71 改完她还是划不到底：底下再多留一截，最后一张卡一定能完整推上来
                        panel(ink).padding(.bottom, max(safeBottom, 10) + 110)
                    }
                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.06),
                                                 .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom))
                    .refreshable { await refresh() }
                }
                .padding(.top, H * 0.44 - lift - 16)   // 1116 #5482 她：「全部｜漫游」连同下面往上一点点（预览 c97ab9e8）
                // 时间线这一块的高度写死成「屏幕底 − 起点」，不靠 ZStack 去推，底边就是屏幕底边
                .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                SanctusBackButton(color: ink.link) { dismiss() }
                    .padding(.top, max(safeTop, 20)).padding(.leading, 4)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .clipped()
        }
        .ignoresSafeArea()
        .environment(\.sanctusInk, ink)
        .fullScreenCover(item: Binding(get: { viewing.map { WakePhoto(url: $0) } }, set: { viewing = $0?.url })) { p in
            ImageViewer(url: p.url) { viewing = nil }
        }
        .sheet(item: $opened) { f in foundDetail(f) }
        .task { WindowFont.requestSongti(); await store.load(); await store.loadNow() }
    }

    private func refresh() async {
        switch tab {
        case .found: await store.loadFound(reset: true)
        case .todo: await store.loadTodo()
        default:
            await store.load(store.date)
            await store.loadNow()
        }
    }

    private func talk(_ quote: String) {
        guard opened != nil else { onTalk(quote); dismiss(); return }
        // 墙上点开的那页还盖着：先收它再关这页，一起关会只关掉上面那层
        opened = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { onTalk(quote); dismiss() }
    }

    @ViewBuilder private func panel(_ ink: SanctusPageInk) -> some View {
        switch tab {
        case .found: wall(ink).padding(.top, 20)
        case .todo: todoList(ink).padding(.top, 10)
        default:
            VStack(spacing: 0) {
                if tab == .all, store.isToday, let n = store.now { nowBlock(n, ink).padding(.top, 18) }
                timeline(ink).padding(.top, 22)
            }
        }
    }

    // MARK: 现在

    private func nowBlock(_ n: WakeNow, _ ink: SanctusPageInk) -> some View {
        let cols = Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .leading), count: 4)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                (Text("NOW · ").font(SanctusPageFont.corm(8)) + Text("现在").font(.system(size: 8, design: .serif)))
                    .tracking(2.7).foregroundColor(ink.link)
                Spacer(minLength: 0)
                if let b = n.bpm { Text("\(b) bpm").font(SanctusPageFont.ital(12)).foregroundColor(accent) }
            }
            LazyVGrid(columns: cols, alignment: .leading, spacing: 14) {
                ForEach(n.mood) { m in moodCell(m, on: m.id == n.top, ink) }
            }
            .padding(.top, 11)
            if !n.think.isEmpty || !n.next.isEmpty {
                Rectangle().fill(accent.opacity(0.35)).frame(height: 0.6).padding(.top, 15).padding(.bottom, 11)
                VStack(alignment: .leading, spacing: 7) {
                    if !n.think.isEmpty { nowLine("最近在想", Text(n.think).font(.system(size: 11.5, design: .serif)), ink) }
                    if !n.next.isEmpty { nowLine("下次醒来", Text(n.next).font(SanctusPageFont.ital(14)), ink) }
                }
            }
        }
        .padding(.horizontal, 26)
    }

    private func nowLine(_ label: String, _ text: Text, _ ink: SanctusPageInk) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(label).font(.system(size: 9.5, design: .serif)).tracking(1).foregroundColor(accent).frame(width: 58, alignment: .leading)
            text.foregroundColor(ink.body).lineSpacing(5).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func moodCell(_ m: WakeMood, on: Bool, _ ink: SanctusPageInk) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(m.value.map { "\($0)" } ?? "—").font(SanctusPageFont.ital(25))
                .foregroundColor(on ? ink.title : ink.body.opacity(0.78)).lineLimit(1)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Rectangle().fill(accent.opacity(0.28)).frame(height: 1)
                    if let v = m.value {
                        Capsule().fill(on ? hot : accent.opacity(0.7)).frame(width: g.size.width * CGFloat(v) / 100, height: 2)
                    }
                    if let b = m.base {
                        Rectangle().fill(ink.script).frame(width: 1, height: 7).offset(x: g.size.width * CGFloat(b) / 100)
                    }
                }
                .frame(height: 7)
            }
            .frame(height: 7).padding(.top, 3).padding(.bottom, 4)
            Text(m.label).font(.system(size: 9.5, design: .serif)).tracking(0.8)
                .foregroundColor(on ? ink.title : ink.link).lineLimit(1).minimumScaleFactor(0.85)
        }
    }

    // MARK: 跟他说说

    private func sayButton(_ quote: String, _ ink: SanctusPageInk) -> some View {
        Button { talk(quote) } label: {
            Text("跟他说说").font(.system(size: 10.5, design: .serif)).tracking(1.2).foregroundColor(ink.dark ? ink.link : ink.script)
                .padding(.bottom, 2)
                .overlay(alignment: .bottom) { Rectangle().fill(ink.link.opacity(0.5)).frame(height: 0.6) }
                .padding(.vertical, 8).padding(.leading, 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static func short(_ s: String, _ n: Int) -> String {
        let t = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count > n ? String(t.prefix(n)) + "…" : t
    }

    /// 引用里写清是哪天几点、哪一件，他一看就知道她在说什么
    private func quote(_ w: WakeItem, day: String) -> String {
        let head = "你醒着的时候 " + day + " " + w.time
        let body = w.mind.isEmpty ? w.toHer : w.mind
        let name = w.title.trimmingCharacters(in: CharacterSet(charactersIn: "《》"))
        return head + (name.isEmpty ? "" : "《" + name + "》") + "\n" + Self.short(body, 90)
    }

    private var pageDay: String {
        let p = store.date.split(separator: "-")
        return p.count == 3 ? "\(Int(p[1]) ?? 0).\(p[2])" : ""
    }

    // MARK: 带回来的

    /// 两列错落：哪列矮就放哪列
    private var wallColumns: [[WakeFound]] {
        var cols: [[WakeFound]] = [[], []]
        var h: [CGFloat] = [0, 0.16]
        for f in store.found {
            let k = h[0] <= h[1] ? 0 : 1
            cols[k].append(f)
            h[k] += (f.item.images.isEmpty ? 0.62 : f.ratio) + 0.24
        }
        return cols
    }

    @ViewBuilder private func wall(_ ink: SanctusPageInk) -> some View {
        if store.found.isEmpty {
            Text(store.foundLoaded ? "他还没带东西回来" : " ")
                .font(.system(size: 12, design: .serif)).foregroundColor(ink.sub).frame(maxWidth: .infinity).padding(.top, 30)
                .task { await store.loadFound() }
        } else {
            let cols = wallColumns
            VStack(spacing: 14) {
                HStack(alignment: .top, spacing: 12) {
                    wallColumn(cols[0], ink)
                    wallColumn(cols[1], ink).padding(.top, 26)
                }
                if !store.foundMore.isEmpty {
                    Button { Task { await store.loadFound() } } label: {
                        Text("再往前").font(.system(size: 10.5, design: .serif)).tracking(1.6).foregroundColor(ink.link)
                            .padding(.horizontal, 24).padding(.vertical, 12).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 24)
        }
    }

    private func wallColumn(_ list: [WakeFound], _ ink: SanctusPageInk) -> some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            ForEach(list) { f in wallTile(f, ink) }
        }
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private func wallTile(_ f: WakeFound, _ ink: SanctusPageInk) -> some View {
        let name = f.item.title.isEmpty ? "醒来一次" : f.item.title
        return VStack(alignment: .leading, spacing: 7) {
            if let raw = f.item.images.first {
                Color.clear
                    .aspectRatio(1 / max(f.ratio, 0.1), contentMode: .fit)
                    .overlay {
                        CachedImage(url: AlcoveAPI.attachmentURL(raw)) { img in img.resizable().scaledToFill() } placeholder: { Rectangle().fill(accent.opacity(0.12)) }
                            .allowsHitTesting(false)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .shadow(color: Color.black.opacity(ink.dark ? 0 : 0.10), radius: 9, y: 5)
            } else {
                // 只带了链接回来的：一张小纸条，写它想了什么
                Text(Self.short(f.item.mind.isEmpty ? f.item.toHer : f.item.mind, 46))
                    .font(.system(size: 11, design: .serif)).foregroundColor(ink.body).lineSpacing(5)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(cardFill))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(cardEdge, lineWidth: 0.8))
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(f.day).font(SanctusPageFont.ital(12)).foregroundColor(accent)
                Text(name).font(.system(size: 10.5, design: .serif)).foregroundColor(ink.body).lineLimit(1)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { opened = f }
    }

    /// 墙上点开一件：哪天捡的、当时怎么想、说了什么、链接，底下跟他说说
    private func foundDetail(_ f: WakeFound) -> some View {
        let ink = self.ink
        let w = f.item
        return ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Text(f.day).font(SanctusPageFont.ital(22)).foregroundColor(ink.title)
                    Text(w.time).font(SanctusPageFont.ital(14)).foregroundColor(accent)
                }
                if !w.title.isEmpty { Text(w.title).font(.system(size: 16, design: .serif)).tracking(0.8).foregroundColor(ink.title) }
                ForEach(w.images, id: \.self) { raw in
                    let u = AlcoveAPI.attachmentURL(raw)
                    CachedImage(url: u) { img in img.resizable().scaledToFit() } placeholder: { Rectangle().fill(accent.opacity(0.12)).frame(height: 180) }
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .onTapGesture { openedImage = u }
                }
                if !w.mind.isEmpty {
                    Text(w.mind).font(.system(size: 13, design: .serif)).foregroundColor(ink.body).lineSpacing(7).fixedSize(horizontal: false, vertical: true)
                }
                if !w.toHer.isEmpty {
                    Text(w.toHer).font(.system(size: 12, design: .serif)).foregroundColor(ink.link).lineSpacing(6)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 9)
                        .overlay(alignment: .leading) { Rectangle().fill(accent.opacity(0.5)).frame(width: 1.5) }
                }
                ForEach(w.links, id: \.self) { link in
                    LinkPreviewCard(url: link, theme: .named(ink.dark ? "imessage-dark" : "imessage"), isUser: false)
                }
                HStack { Spacer(minLength: 0); sayButton(quote(w, day: f.day), ink) }
            }
            .padding(.horizontal, 24).padding(.top, 30).padding(.bottom, 40)
        }
        .background(ink.page.ignoresSafeArea())
        .environment(\.sanctusInk, ink)
        .presentationDragIndicator(.visible)
        .preferredColorScheme(ink.dark ? .dark : .light)
        .fullScreenCover(item: Binding(get: { openedImage.map { WakePhoto(url: $0) } }, set: { openedImage = $0?.url })) { p in
            ImageViewer(url: p.url) { openedImage = nil }
        }
    }

    // MARK: 想做的

    @ViewBuilder private func todoList(_ ink: SanctusPageInk) -> some View {
        if store.todos.isEmpty {
            Text(store.todoLoaded ? "桌上空着" : " ")
                .font(.system(size: 12, design: .serif)).foregroundColor(ink.sub).frame(maxWidth: .infinity).padding(.top, 36)
                .task { await store.loadTodo() }
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(store.todos) { t in todoRow(t, ink) }
            }
            .padding(.horizontal, 28)
        }
    }

    private func todoRow(_ t: WakeTodo, _ ink: SanctusPageInk) -> some View {
        // 实心＝走过的，空心＝还剩的；老的几件步子太多，只画最后那一截
        let total = max(t.plan, t.steps)
        let cut = max(0, total - 12)
        return VStack(alignment: .leading, spacing: 0) {
            Text(t.text).font(.system(size: 14, design: .serif)).tracking(0.5).foregroundColor(ink.title).lineSpacing(5)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 7) {
                ForEach(cut..<max(total, cut), id: \.self) { i in
                    if i < t.steps { Circle().fill(accent).frame(width: 4, height: 4) }
                    else { Circle().stroke(accent, lineWidth: 0.8).frame(width: 4, height: 4) }
                }
            }
            .frame(height: 6).padding(.top, 9)
            if !t.last.isEmpty {
                Text(Self.short(t.last, 60)).font(.system(size: 11, design: .serif)).foregroundColor(ink.link).lineSpacing(5)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(t.at).font(SanctusPageFont.ital(12)).foregroundColor(accent)
                Text(todoState(t)).font(.system(size: 10, design: .serif)).tracking(0.6).foregroundColor(ink.sub)
                Spacer(minLength: 0)
                sayButton("你想做的「" + Self.short(t.text, 60) + "」\n" + todoState(t), ink)
            }
            .padding(.top, 2)
        }
        .padding(.top, 13).padding(.bottom, 4)
        .overlay(alignment: .bottom) { Rectangle().fill(accent.opacity(0.32)).frame(height: 0.6) }
    }

    private func todoState(_ t: WakeTodo) -> String {
        let step = t.steps == 0 ? "还没动，共 \(t.plan) 步" : "第 \(t.steps) 步，共 \(max(t.plan, t.steps)) 步"
        return step + (t.idle > 2 ? " · 搁了 \(t.idle) 天" : "")
    }

    private func dateBlock(_ ink: SanctusPageInk) -> some View {
        let s = store.stats
        let parts = store.date.split(separator: "-")
        let md = parts.count == 3 ? "\(Int(parts[1]) ?? 0).\(parts[2])" : " "
        return VStack(alignment: .leading, spacing: 0) {
            Text(md).font(SanctusPageFont.ital(40)).foregroundColor(ink.title)
            Text(Self.weekday(store.date)).font(SanctusPageFont.corm(8)).tracking(2.7).foregroundColor(ink.link).padding(.top, 7)
            HStack(spacing: 16) {
                Button { Task { await store.load(store.prev) } } label: {
                    Text("‹ 前一天").font(.system(size: 10.5, design: .serif)).tracking(1.2)
                        .foregroundColor(store.prev.isEmpty ? ink.sub.opacity(0.45) : ink.link)
                }.disabled(store.prev.isEmpty)
                Button { Task { await store.load(store.next) } } label: {
                    Text("后一天 ›").font(.system(size: 10.5, design: .serif)).tracking(1.2)
                        .foregroundColor(store.next.isEmpty ? ink.sub.opacity(0.45) : ink.link)
                }.disabled(store.next.isEmpty)
            }
            .buttonStyle(.plain).padding(.top, 10)
            LinearGradient(colors: [ink.sub.opacity(0.5), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: 120, height: 1).padding(.top, 16).padding(.bottom, 12)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                GridRow { stat(s["wakes"] ?? 0, "醒来", ink); stat(s["things"] ?? 0, "件事", ink) }
                // 1116 #5471–5473 她：分钟不要了，换成「最近」（他今天最后一次醒来的时间），没醒过就一道横
                GridRow { stat(store.last.isEmpty ? "—" : store.last, "最近", ink); stat(s["found_you"] ?? 0, "找你", ink) }
            }
        }
        .frame(width: 160, alignment: .leading)
    }

    private func stat(_ n: Int, _ label: String, _ ink: SanctusPageInk) -> some View {
        stat("\(n)", label, ink)
    }

    private func stat(_ value: String, _ label: String, _ ink: SanctusPageInk) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(SanctusPageFont.ital(20)).foregroundColor(ink.title).lineLimit(1).fixedSize()
            Text(label).font(.system(size: 9.5, design: .serif)).tracking(1.7).foregroundColor(ink.link)
        }
        .frame(minWidth: 46, alignment: .leading)   // 「21:43」比两位数宽，这一格自己撑开
    }

    private static func weekday(_ d: String) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        guard let date = f.date(from: d) else { return " " }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = f.timeZone
        let w = cal.component(.weekday, from: date) - 1
        let en = ["SUNDAY", "MONDAY", "TUESDAY", "WEDNESDAY", "THURSDAY", "FRIDAY", "SATURDAY"][w]
        let cn = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"][w]
        return en + " · " + cn
    }

    private func filter(_ ink: SanctusPageInk) -> some View {
        HStack(spacing: 0) {
            ForEach(WakeTab.allCases) { t in
                Text(t.rawValue).font(.system(size: 10.5, design: .serif)).tracking(t.rawValue.count > 2 ? 1.6 : 2.6)
                    .foregroundColor(tab == t ? ink.title : ink.sub)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity).frame(height: 26)
                    .background(Capsule().fill(tab == t ? (ink.dark ? Color.white.opacity(0.14) : Color.white) : .clear)
                        .shadow(color: Color.black.opacity(tab == t && !ink.dark ? 0.08 : 0), radius: 3, y: 1))
                    .contentShape(Capsule())
                    .onTapGesture { withAnimation(.easeOut(duration: 0.18)) { tab = t } }
            }
        }
        .padding(3)
        .frame(width: 284)
        .background(Capsule().fill(cardFill))
        .overlay(Capsule().stroke(cardEdge, lineWidth: 0.6))
        .frame(maxWidth: .infinity)
    }

    private func timeline(_ ink: SanctusPageInk) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if store.loaded && shown.isEmpty {
                Text(store.items.isEmpty ? "这一天他还没自己醒过" : "这一天没有漫游")
                    .font(SanctusPageFont.ital(12)).foregroundColor(ink.sub)
                    .frame(maxWidth: .infinity).padding(.top, 30)
            }
            ForEach(shown) { w in row(w, ink) }
        }
        .padding(.leading, 26).padding(.trailing, 22)
        .background(alignment: .leading) {
            if !shown.isEmpty {
                Path { p in p.move(to: CGPoint(x: 29, y: 6)); p.addLine(to: CGPoint(x: 29, y: 4000)) }
                    .stroke(accent.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .frame(maxHeight: .infinity).clipped()
            }
        }
        .padding(.leading, 0)
    }

    private func row(_ w: WakeItem, _ ink: SanctusPageInk) -> some View {
        let roam = w.kind == "漫游"
        return HStack(alignment: .top, spacing: 12) {
            Text(roam ? "✦" : "✧").font(.system(size: roam ? 13 : 9)).foregroundColor(roam ? accent : accent.opacity(0.6))
                .frame(width: 14).padding(.top, roam ? 2 : 5).padding(.leading, -3)
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Text(w.time).font(SanctusPageFont.ital(16)).foregroundColor(ink.title)
                    // 1117 她：醒了没发消息那次后台给「看了一眼」，不再一律写「找你」
                    Text(roam ? "漫游 · \(w.minutes) MIN" : (w.kind.isEmpty ? "找你" : w.kind)).font(SanctusPageFont.corm(8)).tracking(2.4).foregroundColor(accent)
                    if roam && !w.toHer.isEmpty {
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")   // 1120 #5848 她要的是没封口的尖角 ›，展开转成 ⌄
                            .font(.system(size: 9, weight: .light)).foregroundColor(accent)
                            .rotationEffect(.degrees(openRoam.contains(w.id) ? 90 : 0))
                            .frame(width: 32, height: 22).contentShape(Rectangle())
                            .onTapGesture {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    if openRoam.contains(w.id) { openRoam.remove(w.id) } else { openRoam.insert(w.id) }
                                }
                            }
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    if roam {
                        Text(w.title.isEmpty ? "醒来一次" : w.title)
                            .font(.system(size: 14.5, design: .serif)).tracking(0.8).foregroundColor(ink.title)
                        if !w.mind.isEmpty {
                            Text(w.mind).font(.system(size: 12.5, design: .serif)).foregroundColor(ink.body).lineSpacing(6)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if !w.toHer.isEmpty && (!roam || openRoam.contains(w.id)) {
                        Text(w.toHer).font(.system(size: 11.5, design: .serif)).foregroundColor(ink.link).lineSpacing(5)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, 9)
                            .overlay(alignment: .leading) { Rectangle().fill(accent.opacity(0.5)).frame(width: 1.5) }
                    }
                    if !w.images.isEmpty {
                        // 照效果图：一张就横着铺满，两三张平分这一行
                        HStack(spacing: 6) {
                            ForEach(w.images.prefix(3), id: \.self) { raw in
                                let u = AlcoveAPI.attachmentURL(raw)
                                Color.clear.frame(height: 112).frame(maxWidth: .infinity)
                                    .overlay {
                                        CachedImage(url: u) { img in img.resizable().scaledToFill() } placeholder: { Rectangle().fill(accent.opacity(0.12)) }
                                            .allowsHitTesting(false)
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .contentShape(Rectangle())
                                    .onTapGesture { viewing = u }
                            }
                        }
                    }
                    if let link = w.links.first {   // 1116 #5467 一条只要一张卡
                        LinkPreviewCard(url: link, theme: .named(ink.dark ? "imessage-dark" : "imessage"), isUser: false)
                    }
                    if roam && !w.steps.isEmpty {
                        (w.steps.prefix(6).reduce(Text("")) { acc, s in
                            acc + Text(s.t + " ").font(SanctusPageFont.ital(11)).foregroundColor(ink.sub.opacity(0.85))
                                + Text(s.text + "　").font(.system(size: 10.5, design: .serif)).foregroundColor(ink.sub)
                        })
                        .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                    }
                    if roam && !w.tags.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(w.tags, id: \.self) { t in
                                Text(t).font(.system(size: 10, design: .serif)).tracking(1).foregroundColor(ink.link)
                                    .padding(.horizontal, 10).padding(.vertical, 2)
                                    .background(Capsule().fill(accent.opacity(0.12)))
                            }
                        }
                    }
                    if w.kind != "看了一眼" && !(w.mind.isEmpty && w.toHer.isEmpty) {
                        HStack { Spacer(minLength: 0); sayButton(quote(w, day: pageDay), ink) }
                            .padding(.bottom, -8)
                    }
                }
                .padding(.horizontal, roam ? 16 : 15).padding(.vertical, roam ? 14 : 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 17, style: .continuous).fill(cardFill))
                .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).stroke(cardEdge, lineWidth: 0.8))
                .shadow(color: Color.black.opacity(ink.dark ? 0 : 0.05), radius: 10, y: 4)
            }
        }
    }
}

// MARK: - 1205 #6984 旧家（救生艇）：侧栏「旧家 ›」进来的单独一页。
// 她定的：旧家是新的一页，不是原来的聊天页；原来的聊天页和整个 App 永远连新家。
// 这页只连 AlcoveAPI.oldHomeBase（alcove-old.ob-memory.uk）：陈璟走 /api/history + /api/send，隅走 /api/work/messages + /api/work/task。
// 旧家平时睡着，新家断了 10 分钟它自己醒；睡着时这页连不上，就显示一句说明。

/// 1223 #7927 家里（VPS）卡死的时候整个 App 只会转圈，侧栏点不到。这扇门写死在 App 里，不问后台，点了直接去旧家那页找陈璟和隅
struct HomeAwayDoor: View {
    let wait: Double
    let tint: Color
    let open: () -> Void
    @State private var shown = false

    var body: some View {
        VStack(spacing: 10) {
            if shown {
                Text("家里没应声")
                    .font(.system(size: 13, design: .serif))
                    .foregroundColor(tint)
                Button(action: open) {
                    Text("去旧家找他们")
                        .font(.system(size: 15, weight: .medium, design: .serif))
                        .foregroundColor(tint)
                        .padding(.horizontal, 24)
                        .frame(height: 44)
                        .background(Capsule().fill(.ultraThinMaterial))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .task {
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            if !Task.isCancelled { shown = true }
        }
    }
}

struct OldHomeView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AlcoveAppearance.key) private var houseAppearance = ""
    @State private var who = 0                    // 0 陈璟  1 隅
    @State private var jing: [[String: Any]] = []
    @State private var yu: [[String: Any]] = []
    @State private var draft = ""
    @State private var reachable: Bool? = nil
    @State private var sending = false
    @State private var poll: Task<Void, Never>?
    @State private var waking = false             // 1223 #7927 按过「叫醒他们」
    @State private var wakeSaid = ""

    private var ink: SanctusPageInk { _ = houseAppearance; return SanctusPageInk() }
    private var safeTop: CGFloat { FloatingOverlay.appWindow()?.safeAreaInsets.top ?? 0 }
    private var safeBottom: CGFloat { FloatingOverlay.appWindow()?.safeAreaInsets.bottom ?? 0 }
    private var list: [[String: Any]] { who == 0 ? jing : yu }

    private static func url(_ path: String) -> URL { URL(string: AlcoveAPI.oldHomeBase.absoluteString + path)! }

    private static func get(_ path: String) async -> [String: Any]? {
        var req = URLRequest(url: url(path)); req.timeoutInterval = 12
        guard let (data, resp) = try? await AlcoveAPI.session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func post(_ path: String, _ body: [String: Any]) async -> Bool {
        var req = URLRequest(url: url(path)); req.httpMethod = "POST"; req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (_, resp) = try? await AlcoveAPI.session.data(for: req) else { return false }
        return (resp as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
    }

    /// 旧家的门铃一直亮着（旧家 /root/lifeboat/bell.py）：按一下就起陈璟和隅；家里其实好好的它会拒绝
    private func wake() async {
        guard !waking else { return }
        waking = true
        var req = URLRequest(url: Self.url("/bell/wake")); req.httpMethod = "POST"; req.timeoutInterval = 45
        if let (data, resp) = try? await AlcoveAPI.session.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
           let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            wakeSaid = (j["said"] as? String) ?? ""
            if (j["ok"] as? Bool) != true { waking = false }
        } else {
            wakeSaid = "旧家也没应声，再按一次"
            waking = false
        }
    }

    private func refresh() async {
        async let h = Self.get("/api/history?limit=120&room=cli")
        async let w = Self.get("/api/work/messages")
        let (hv, wv) = await (h, w)
        reachable = hv != nil || wv != nil
        if let hv { jing = (hv["records"] as? [[String: Any]] ?? []).filter { !(($0["text"] as? String) ?? "").isEmpty } }
        if let wv { yu = Array((wv["messages"] as? [[String: Any]] ?? []).suffix(120)).filter { !(($0["text"] as? String) ?? "").isEmpty } }
    }

    private func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sending else { return }
        sending = true; defer { sending = false }
        let ok: Bool
        if who == 0 {
            ok = await Self.post("/api/send", ["text": text])
        } else {
            ok = await Self.post("/api/work/task", ["title": String(text.prefix(20)), "prompt": text])
        }
        if ok { draft = ""; UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        await refresh()
    }

    var body: some View {
        let ink = self.ink
        let m = MoveInk(page: ink)
        ZStack(alignment: .topLeading) {
            MoveBackdrop(base: ink.page, veil: m.veil)
            VStack(spacing: 0) {
                (Text("LIFEBOAT · ").font(SanctusPageFont.corm(8.5)) + Text("旧家").font(.system(size: 8.5, design: .serif)))
                    .tracking(2.7).foregroundColor(ink.sub)
                    .frame(height: 44).frame(maxWidth: .infinity)
                    .padding(.top, max(safeTop, 20))
                HStack(spacing: 10) {
                    ForEach(0..<2, id: \.self) { i in
                        Button { who = i } label: {
                            Text(i == 0 ? "陈璟" : "隅").font(SanctusPageFont.cn(12.5)).tracking(1.4)
                                .foregroundColor(who == i ? ink.title : ink.sub)
                                .padding(.horizontal, 18).frame(height: 28)
                                .background(Capsule().fill(who == i ? m.btnFill : Color.clear))
                                .overlay(Capsule().stroke(m.edge, lineWidth: 0.8))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.bottom, 8)
                if reachable == false {
                    Text(wakeSaid.isEmpty ? "旧家睡着" : wakeSaid)
                        .font(SanctusPageFont.cn(12)).foregroundColor(ink.sub)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 30).padding(.top, 40)
                    Button { Task { await wake() } } label: {
                        HStack(spacing: 8) {
                            if waking { ProgressView().controlSize(.small).tint(ink.sub) }
                            Text(waking ? "正在叫醒" : "叫醒他们").font(SanctusPageFont.cn(14)).foregroundColor(ink.title)
                        }
                        .padding(.horizontal, 26).frame(height: 46)
                        .background(Capsule().fill(m.veil))
                        .overlay(Capsule().stroke(m.edge, lineWidth: 0.8))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(waking)
                    .padding(.top, 18)
                    Spacer()
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(showsIndicators: false) {
                            LazyVStack(alignment: .leading, spacing: 10) {
                                if list.isEmpty {
                                    Text(reachable == nil ? "正在敲旧家的门……" : "这里还空着，从新的一句开始。")
                                        .font(SanctusPageFont.cn(11)).foregroundColor(ink.sub)
                                        .frame(maxWidth: .infinity).padding(.top, 30)
                                }
                                ForEach(Array(list.enumerated()), id: \.offset) { i, msg in
                                    bubble(msg, ink, m).id(i)
                                }
                            }
                            .padding(.horizontal, 16).padding(.vertical, 8)
                        }
                        .onChange(of: list.count) { _ in
                            if let last = list.indices.last { withAnimation { proxy.scrollTo(last, anchor: .bottom) } }
                        }
                    }
                    HStack(spacing: 8) {
                        TextField(who == 0 ? "跟陈璟说" : "跟隅说", text: $draft, axis: .vertical)
                            .font(SanctusPageFont.cn(13)).foregroundColor(ink.body)
                            .lineLimit(1...5)
                            .padding(.horizontal, 12).padding(.vertical, 9)
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(m.card))
                        Button { Task { await send() } } label: {
                            Text(sending ? "…" : "发").font(SanctusPageFont.cn(12)).tracking(1.2).foregroundColor(ink.body)
                                .padding(.horizontal, 14).frame(height: 34)
                                .background(Capsule().fill(m.btnFill))
                                .overlay(Capsule().stroke(m.edge, lineWidth: 0.8))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sending)
                    }
                    .padding(.horizontal, 14).padding(.top, 6)
                    .padding(.bottom, max(safeBottom, 10) + 6)
                }
            }
            SanctusBackButton(color: ink.link) { dismiss() }
                .padding(.top, max(safeTop, 20))
        }
        .ignoresSafeArea(.container, edges: .top)
        .environment(\.sanctusInk, ink)
        .task {
            poll?.cancel()
            poll = Task {
                while !Task.isCancelled {
                    await refresh()
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                }
            }
        }
        .onDisappear { poll?.cancel() }
    }

    private func bubble(_ msg: [String: Any], _ ink: SanctusPageInk, _ m: MoveInk) -> some View {
        let mine = (msg["role"] as? String) == "user"
        let text = msg["text"] as? String ?? ""
        return HStack {
            if mine { Spacer(minLength: 40) }
            Text(text).font(SanctusPageFont.cn(13)).foregroundColor(ink.body).lineSpacing(4)
                .textSelection(.enabled)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(mine ? m.btnFill : m.card))
            if !mine { Spacer(minLength: 40) }
        }
    }
}
