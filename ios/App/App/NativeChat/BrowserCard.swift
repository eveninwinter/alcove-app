import SwiftUI
import UIKit
import CryptoKit

// 聊天页的小屏幕（Cjing's computer）：陈璟用的那个服务器浏览器，搬进聊天页。
// 后台 /api/browser/*（alcove-backend/browser_room.py）。他用 liulan.py 点，她在这里点、滑、打字。
// ‼️这一整块只作为 RootView ZStack 里单独一个孩子挂上去（AnyView 包着），不往聊天页那串修饰符上叠任何一层——
// 糖玻璃那回就是在那串上叠层把栈撑爆、App 打不开。

struct BrowserTab: Identifiable, Equatable {
    let id: String
    let title: String
    let current: Bool
}

struct BrowserMsg: Identifiable, Equatable {
    let id: Int
    let ts: String
    let role: String
    let text: String
    let mind: String
    var isUser: Bool { role == "user" }
    var date: Date? { BrowserMsg.parse(ts) }

    static func parse(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }
}

/// 画面单独一个：一秒换好几张，只让画面那一小块跟着重画（以前挂在 BrowserRoom 上，每来一张整层连下面那串话都重画，卡）
@MainActor
final class BrowserFrameStore: ObservableObject {
    static let shared = BrowserFrameStore()
    @Published var image: UIImage?
}

/// 小屏幕下面那串话也单独一个，鼠标挪一下不牵动它
@MainActor
final class BrowserThreadStore: ObservableObject {
    static let shared = BrowserThreadStore()
    @Published var msgs: [BrowserMsg] = []
    /// 长按一句进多选，勾上的那几句
    @Published var selecting = false
    @Published var picked: Set<Int> = []

    func leaveSelecting() { selecting = false; picked.removeAll() }

    /// 删勾上的那几句：页面上先拿掉，后台挪进 browser_msgs_trash
    func deletePicked() {
        let ids = Array(picked)
        guard !ids.isEmpty else { return }
        msgs.removeAll { picked.contains($0.id) }
        leaveSelecting()
        Task { _ = try? await AlcoveAPI.postRaw("/api/browser/delete", body: ["ids": ids]) }
    }
}

@MainActor
final class BrowserRoom: ObservableObject {
    static let shared = BrowserRoom()

    @Published var active = false
    @Published var step = ""
    @Published var mode = "together"
    @Published var his: CGPoint?
    @Published var hisKind = "normal"
    @Published var her: CGPoint?
    @Published var herActive = false
    @Published var editable = false
    @Published var mindOpen: BrowserMsg?
    /// 浏览器里开着的标签（后台每次 state 带回来），卡片标题下面那排
    @Published var tabs: [BrowserTab] = []
    /// 聊天页打字框（加号、胶囊、蝴蝶外面那一整块玻璃）在屏幕上的位置和圆角（ChatView 量好写进来）：
    /// 磨砂那层照它一模一样开口，边对边，看上去打字框整个浮在磨砂上
    @Published var capsuleRect: CGRect = .zero
    var capsuleCorner: CGFloat = 28
    /// 磨砂那层这会儿在不在屏幕上：在的话，信息骨架的主题（树屋、糖玻璃）打字那一条自己垫一块一样的磨砂
    @Published var frostShown = false
    /// 聊天页打字框那一整行的高度（ChatView 量好了写进来），暗糊那层停在它上面
    var composerHeight: CGFloat = 90

    private var loop: Task<Void, Never>?
    /// 她刚从加号里打开：后台还没记上“开着”之前那一两秒，轮询读到的旧状态别把它又收回去
    private var openedAt = Date.distantPast
    private var frameLoop: Task<Void, Never>?
    private var lastID = 0
    private var threadLoaded = false

    var hisLocked: Bool { mode == "me" || (mode != "him" && herActive) }

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.pollState()
                if self.active { await self.pollThread() }
                try? await Task.sleep(nanoseconds: self.active ? 1_000_000_000 : 4_000_000_000)
            }
        }
    }

    private func pollState() async {
        guard let obj = try? await AlcoveAPI.getRaw("/api/browser/state"),
              let st = obj["state"] as? [String: Any] else { return }
        let nowActive = (st["active"] as? Bool ?? false) && (st["alive"] as? Bool ?? true)
        step = st["step"] as? String ?? ""
        mode = st["mode"] as? String ?? "together"
        let newTabs = (st["tabs"] as? [[String: Any]] ?? []).compactMap { d -> BrowserTab? in
            guard let id = d["id"] as? String else { return nil }
            return BrowserTab(id: id, title: d["title"] as? String ?? "", current: d["current"] as? Bool ?? false)
        }
        if newTabs != tabs { tabs = newTabs }
        herActive = st["her_active"] as? Bool ?? false
        if let h = st["his"] as? [String: Any], let x = h["x"] as? Double, let y = h["y"] as? Double {
            let p = CGPoint(x: x, y: y)
            if his != p { his = p }
            hisKind = h["kind"] as? String ?? "normal"
        }
        if !nowActive && Date().timeIntervalSince(openedAt) < 4 { return }
        if nowActive != active {
            withAnimation(.easeOut(duration: 0.25)) { active = nowActive }
            if nowActive { startFrames() } else { stopFrames() }
        }
    }

    private func startFrames() {
        frameLoop?.cancel()
        frameLoop = Task { [weak self] in
            var lastHash = ""
            while !Task.isCancelled {
                guard let self, self.active else { return }
                var changed = false
                // 带上一张的指纹：画面没变后台回 204，不再把同一张图隔海再传一遍
                let path = lastHash.isEmpty ? "/api/browser/frame" : "/api/browser/frame?h=\(lastHash)"
                if let r = try? await AlcoveAPI.session.data(from: AlcoveAPI.fullURL(path)),
                   (r.1 as? HTTPURLResponse)?.statusCode == 200, !r.0.isEmpty {
                    let data = r.0
                    // 解图放后台线程，主线程只换一下
                    let img = await Task.detached(priority: .userInitiated) { () -> (UIImage?, String) in
                        let h = Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
                        return (UIImage(data: data)?.preparingForDisplay(), h)
                    }.value
                    if let i = img.0 { BrowserFrameStore.shared.image = i; lastHash = img.1; changed = true }
                }
                try? await Task.sleep(nanoseconds: changed ? 90_000_000 : 220_000_000)
            }
        }
    }

    private func stopFrames() {
        frameLoop?.cancel(); frameLoop = nil
    }

    private func parseMsgs(_ obj: [String: Any]) -> [BrowserMsg] {
        (obj["msgs"] as? [[String: Any]] ?? []).compactMap { d in
            guard let id = d["id"] as? Int else { return nil }
            return BrowserMsg(id: id, ts: d["ts"] as? String ?? "", role: d["role"] as? String ?? "",
                              text: d["text"] as? String ?? "", mind: d["mind"] as? String ?? "")
        }
    }

    func pollThread() async {
        let path = threadLoaded ? "/api/browser/thread?after=\(lastID)" : "/api/browser/thread?limit=80"
        guard let obj = try? await AlcoveAPI.getRaw(path) else { return }
        let got = parseMsgs(obj)
        threadLoaded = true
        guard !got.isEmpty else { return }
        let store = BrowserThreadStore.shared
        let have = Set(store.msgs.map(\.id))
        let fresh = got.filter { !have.contains($0.id) }
        if !fresh.isEmpty { store.msgs.append(contentsOf: fresh) }
        lastID = max(lastID, got.map(\.id).max() ?? 0)
    }

    private func post(_ path: String, _ body: [String: Any]) async -> [String: Any]? {
        try? await AlcoveAPI.postRaw(path, body: body)
    }

    // 她在画面上的动作（x / y 都是 0…1，按网页可视区算）
    func tap(_ p: CGPoint) {
        guard mode != "him" else { return }
        her = p; herActive = true
        Task {
            let r = await post("/api/browser/input", ["kind": "tap", "x": p.x, "y": p.y])
            self.editable = r?["editable"] as? Bool ?? false
        }
    }

    func scroll(dy: CGFloat, at p: CGPoint) {
        guard mode != "him" else { return }
        herActive = true
        Task { _ = await post("/api/browser/input", ["kind": "scroll", "dy": dy, "x": p.x, "y": p.y]) }
    }

    // 按住半秒再拖＝按住鼠标拖（滑块、进度条）。按下 / 跟着走 / 松开按顺序一条一条送，不抢道
    private var dragChain: Task<Void, Never>?
    private var lastDragSent = Date.distantPast

    private func enqueue(_ body: [String: Any]) {
        let prev = dragChain
        dragChain = Task { [weak self] in
            await prev?.value
            _ = await self?.post("/api/browser/input", body)
        }
    }

    func dragDown(_ p: CGPoint) {
        guard mode != "him" else { return }
        her = p; herActive = true
        enqueue(["kind": "down", "x": p.x, "y": p.y])
    }

    func dragMove(_ p: CGPoint) {
        guard mode != "him" else { return }
        her = p
        guard Date().timeIntervalSince(lastDragSent) > 0.04 else { return }
        lastDragSent = Date()
        enqueue(["kind": "move", "x": p.x, "y": p.y])
    }

    func dragUp(_ p: CGPoint) {
        guard mode != "him" else { return }
        her = p
        enqueue(["kind": "move", "x": p.x, "y": p.y])
        enqueue(["kind": "up", "x": p.x, "y": p.y])
    }

    /// 点中了网页里能打字的那一格时，聊天页打字框一边打，网页那一格一边跟着变（停手一小会儿才送，不逐字刷）
    private var mirrorTask: Task<Void, Never>?
    func mirror(_ text: String) {
        mirrorTask?.cancel()
        mirrorTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            _ = await self?.post("/api/browser/input", ["kind": "set", "text": text])
        }
    }

    /// 打字框里发出去的话：点中了网页里能打字的地方，字已经跟着进去了，这一下就是网页里按回车；
    /// 没点中（点了别处空白）就进小屏幕下面那串
    func send(_ text: String) {
        if editable {
            editable = false
            mirrorTask?.cancel()
            Task {
                _ = await post("/api/browser/input", ["kind": "set", "text": text])
                _ = await post("/api/browser/input", ["kind": "key", "key": "Enter"])
            }
            return
        }
        Task {
            _ = await post("/api/browser/say", ["text": text])
            await pollThread()
        }
    }

    func pressEnter() {
        Task { _ = await post("/api/browser/input", ["kind": "key", "key": "Enter"]) }
    }

    func switchTab(_ id: String) {
        tabs = tabs.map { BrowserTab(id: $0.id, title: $0.title, current: $0.id == id) }
        editable = false
        Task {
            _ = await post("/api/browser/tab", ["id": id])
            await pollState()
        }
    }

    func closeTab(_ id: String) {
        tabs.removeAll { $0.id == id }
        Task {
            _ = await post("/api/browser/tab_close", ["id": id])
            await pollState()
        }
    }

    func setMode(_ m: String) {
        mode = m
        Task { _ = await post("/api/browser/mode", ["mode": m]) }
    }

    func setAspect(_ a: CGFloat) {
        Task { _ = await post("/api/browser/aspect", ["aspect": a]) }
    }

    /// 她从加号里自己打开：他在不在线都行，网页还是空白的话后台先开一个能搜东西的页
    func open() {
        openedAt = Date()
        withAnimation(.easeOut(duration: 0.25)) { active = true }
        startFrames()
        Task {
            _ = await post("/api/browser/open", [:])
            await pollThread()
        }
    }

    func close() {
        browserDropKeyboard()   // 键盘还开着就收小屏幕，聊天页会以为键盘还在、底下空一截
        openedAt = .distantPast
        withAnimation(.easeOut(duration: 0.25)) { active = false }
        stopFrames()
        Task { _ = await post("/api/browser/close", [:]) }
    }
}

/// 小屏幕开着时收键盘（聊天页的打字框不归这里管，直接让当前焦点放手）
@MainActor func browserDropKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

/// RootView 里挂的那一个孩子：没开着就是个零尺寸点，只负责起轮询
struct BrowserCardHost: View {
    var hidden: Bool
    @ObservedObject private var room = BrowserRoom.shared

    var body: some View {
        Group {
            if room.active && !hidden {
                BrowserCardLayer().transition(.opacity)
            } else {
                Color.clear.frame(width: 0, height: 0)
            }
        }
        .onAppear { room.start() }
    }
}

private enum BrowserCardMetrics {
    static let side: CGFloat = 17          // 卡片离屏幕两边
    static let inset: CGFloat = 5          // 画面在卡片里往里缩
    static let cardRadius: CGFloat = 28
    static var viewRadius: CGFloat { cardRadius - inset }   // 里外同心
    static let header: CGFloat = 52
    static let tabs: CGFloat = 32          // 标题下面那排标签
    static var top: CGFloat { header + tabs }
    static let grab: CGFloat = 16
    static let stepTop: CGFloat = 63       // 顶栏那根上下文线下面
    static let heightKey = "browserCardViewHeight"
}

struct BrowserCardLayer: View {
    @ObservedObject private var room = BrowserRoom.shared
    @AppStorage(BrowserCardMetrics.heightKey) private var savedH = 0.0
    @State private var liveH: CGFloat?
    @State private var dragBase: CGFloat?
    // 不在 body 里问窗口要尺寸（聊天页开门那一下问会「聋」），出现以后再量一次存起来
    @State private var safeTop: CGFloat = 59
    @State private var safeBottom: CGFloat = 34

    var body: some View {
        GeometryReader { g in
            let fullH = g.size.height
            let cardW = g.size.width - BrowserCardMetrics.side * 2
            let viewW = cardW - BrowserCardMetrics.inset * 2
            let defaultH = (viewW / 1.87).rounded()
            let dimBottom = safeBottom + room.composerHeight
            let cardTop = safeTop + BrowserCardMetrics.stepTop + 30
            let maxH = max(defaultH, fullH - dimBottom - cardTop - BrowserCardMetrics.top - BrowserCardMetrics.grab - 40)
            // 打字那一行在这层里的位置（量不到就退回老办法：暗糊停在打字框那行上面）
            let origin = g.frame(in: .global).origin
            let cap = room.capsuleRect == .zero ? nil : room.capsuleRect.offsetBy(dx: -origin.x, dy: -origin.y)
            // 键盘起来、打字那一行跟着往上走时，卡片的画面跟着变矮，底边停在打字行上面，不把它压在卡片后面
            let roomForView = (cap?.minY ?? fullH) - 12 - cardTop - BrowserCardMetrics.top - BrowserCardMetrics.grab
            let wantH = min(max(liveH ?? (savedH > 0 ? CGFloat(savedH) : defaultH), defaultH * 0.75), maxH)
            let viewH = max(80, min(wantH, roomForView))
            let cardBottom = cardTop + BrowserCardMetrics.top + viewH + BrowserCardMetrics.grab

            let hole = BrowserDimHole(hole: cap, corner: room.capsuleCorner, fallbackBottom: dimBottom)

            ZStack(alignment: .topLeading) {
                // 整个聊天页一层磨砂雾玻璃：透得出后面的聊天，压暗；只有打字胶囊挖空，清楚、点得到
                // 毛玻璃不能被外面套遮罩（会糊不出来），洞在它自己里面挖；压暗那层照常用遮罩
                ZStack {
                    LightBlurView(amount: 0.2, hole: hole)
                    Color.black.opacity(0.34)
                        .mask(hole.fill(style: FillStyle(eoFill: true)))
                }
                .frame(width: g.size.width, height: fullH)
                .contentShape(hole, eoFill: true)
                .onTapGesture { browserDropKeyboard() }   // 点磨砂空白处：键盘落下去

                // 键盘起来胶囊往上走，那串话的底边跟着停在胶囊上面，不压住它
                let threadBottom = max(cardBottom + 6, min(fullH - dimBottom, (cap?.minY ?? fullH) - 10))
                BrowserThreadView(top: cardBottom + 6, bottom: threadBottom)
                    .frame(width: g.size.width, height: threadBottom, alignment: .top)

                stepRow
                    .offset(x: BrowserCardMetrics.side, y: safeTop + BrowserCardMetrics.stepTop)

                card(viewW: viewW, viewH: viewH, defaultH: defaultH, maxH: maxH)
                    .frame(width: cardW)
                    .offset(x: BrowserCardMetrics.side, y: cardTop)
            }
            .frame(width: g.size.width, height: fullH, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .onDisappear { room.frostShown = false }
        .onAppear {
            room.frostShown = true
            DispatchQueue.main.async {
                let w = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.windows.first
                if let ins = w?.safeAreaInsets { safeTop = ins.top; safeBottom = ins.bottom }
            }
        }
        .sheet(item: $room.mindOpen) { m in
            ScrollView {
                Text(m.mind)
                    .font(.system(size: 15))
                    .foregroundColor(TreehouseInk.ink.opacity(0.85))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
            .presentationDetents([.medium, .large])
        }
    }

    private var stepRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "globe")
                .font(.system(size: 14, weight: .regular))
            Text(room.editable ? "打的字直接进网页，回车发出去"
                 : (room.mode == "me" || room.herActive ? "你在操作，陈璟等着" : (room.step.trimmingCharacters(in: .whitespaces).isEmpty ? "陈璟在用浏览器" : room.step)))
                .font(.system(size: 15))
                .lineLimit(1)
        }
        .foregroundColor(.white)
        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
    }

    private func card(viewW: CGFloat, viewH: CGFloat, defaultH: CGFloat, maxH: CGFloat) -> some View {
        VStack(spacing: 0) {
            ZStack {
                Text("Cjing’s computer")
                    .font(.custom("CormorantGaramond-Medium", size: 21))
                    .tracking(0.3)
                    .foregroundColor(Color(red: 0.165, green: 0.165, blue: 0.18))
                HStack {
                    Spacer()
                    Menu {
                        modeButton("一起动", "together")
                        modeButton("只有我动", "me")
                        modeButton("只有他动", "him")
                        Divider()
                        if room.editable {
                            Button("网页里按回车") { room.pressEnter() }
                        }
                        Button("收起小屏幕", role: .destructive) { room.close() }
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(Color(red: 0.54, green: 0.54, blue: 0.56))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                }
                .padding(.trailing, 4)
            }
            .frame(height: BrowserCardMetrics.header)

            tabStrip
                .frame(width: viewW, height: BrowserCardMetrics.tabs, alignment: .topLeading)

            screen(viewW: viewW, viewH: viewH)
                .frame(width: viewW, height: viewH)
                .clipShape(RoundedRectangle(cornerRadius: BrowserCardMetrics.viewRadius, style: .continuous))

            Capsule()
                .fill(Color.black.opacity(0.16))
                .frame(width: 30, height: 4)
                .frame(maxWidth: .infinity)
                .frame(height: BrowserCardMetrics.grab)
                .contentShape(Rectangle().inset(by: -14))
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .global)
                        .onChanged { v in
                            if dragBase == nil { dragBase = viewH }
                            liveH = min(max((dragBase ?? viewH) + v.translation.height, defaultH * 0.75), maxH)
                        }
                        .onEnded { _ in
                            let h = liveH ?? viewH
                            savedH = Double(h)
                            liveH = nil; dragBase = nil
                            room.setAspect(viewW / max(h, 1))   // 松手才让网页按新尺寸重铺
                        }
                )
        }
        .background(
            RoundedRectangle(cornerRadius: BrowserCardMetrics.cardRadius, style: .continuous)
                .fill(Color.white)
                .shadow(color: .black.opacity(0.22), radius: 17, y: 12)
        )
        .overlay(
            RoundedRectangle(cornerRadius: BrowserCardMetrics.cardRadius, style: .continuous)
                .stroke(Color.black.opacity(0.09), lineWidth: 0.5)
        )
    }

    /// 浏览器里开着的几个标签：点一个小屏幕就跟过去，点小叉关掉
    private var tabStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(room.tabs) { tab in
                        HStack(spacing: 4) {
                            Text(tab.title.isEmpty ? "新标签" : tab.title)
                                .font(.system(size: 12, weight: tab.current ? .medium : .regular))
                                .foregroundColor(Color(red: 0.165, green: 0.165, blue: 0.18).opacity(tab.current ? 1 : 0.5))
                                .lineLimit(1)
                                .frame(maxWidth: 118, alignment: .leading)
                            if room.tabs.count > 1 {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8, weight: .semibold))
                                    .foregroundColor(Color.black.opacity(0.35))
                                    .frame(width: 18, height: 24)
                                    .contentShape(Rectangle())
                                    .onTapGesture { room.closeTab(tab.id) }
                            }
                        }
                        .padding(.leading, 10)
                        .padding(.trailing, room.tabs.count > 1 ? 2 : 10)
                        .frame(height: 24)
                        .background(Capsule().fill(Color.black.opacity(tab.current ? 0.075 : 0.03)))
                        .contentShape(Capsule())
                        .onTapGesture { if !tab.current { room.switchTab(tab.id) } }
                        .id(tab.id)
                    }
                }
            }
            .onChange(of: room.tabs.first(where: { $0.current })?.id) { id in
                if let id { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) } }
            }
        }
    }

    private func modeButton(_ title: String, _ m: String) -> some View {
        Button {
            room.setMode(m)
        } label: {
            if room.mode == m { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }

    private func screen(viewW: CGFloat, viewH: CGFloat) -> some View {
        BrowserScreen(viewW: viewW, viewH: viewH)
    }
}

/// 卡片里的网页画面、两只鼠标、手势：只有这一块跟着画面刷新
private struct BrowserScreen: View {
    var viewW: CGFloat
    var viewH: CGFloat
    @ObservedObject private var room = BrowserRoom.shared
    @ObservedObject private var frameStore = BrowserFrameStore.shared
    @State private var lastScrollY: CGFloat = 0
    @State private var dragging = false

    var body: some View {
        let img = frameStore.image
        let imgH = img.map { viewW * $0.size.height / max($0.size.width, 1) } ?? viewH
        return ZStack(alignment: .topLeading) {
            Color(white: 0.96)
            if let img {
                Image(uiImage: img)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: viewW, height: imgH)
            }
            if let p = room.his {
                Image(cursorName)
                    .resizable()
                    .interpolation(.none)
                    .frame(width: 32, height: 32)
                    .opacity(room.hisLocked ? 0.35 : 1)
                    .offset(x: p.x * viewW, y: p.y * imgH)
                    .animation(.easeInOut(duration: 0.4), value: room.his)
                    .allowsHitTesting(false)
            }
            // 她的鼠标一直在画面上（以前要先点一下才出来）；没点过就停在右下角
            let hp = room.her ?? CGPoint(x: 0.86, y: min(0.8, max(0.1, (viewH - 44) / max(imgH, 1))))
            MelodyCursor()
                .offset(x: hp.x * viewW - 1.5, y: hp.y * imgH - 1.5)
                .allowsHitTesting(false)
        }
        .frame(width: viewW, height: viewH, alignment: .topLeading)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 6)
                .onChanged { v in
                    let d = v.translation.height - lastScrollY
                    if abs(d) >= 18, let img {
                        lastScrollY = v.translation.height
                        let scale = img.size.width / max(viewW, 1)
                        room.scroll(dy: -d * scale * 1.4,
                                    at: CGPoint(x: v.location.x / viewW, y: v.location.y / max(imgH, 1)))
                    }
                }
                .onEnded { _ in lastScrollY = 0 }
        )
        .highPriorityGesture(
            LongPressGesture(minimumDuration: 0.4)
                .sequenced(before: DragGesture(minimumDistance: 0))
                .onChanged { value in
                    guard case .second(true, let drag?) = value else { return }
                    let p = CGPoint(x: min(max(drag.location.x / viewW, 0), 1),
                                    y: min(max(drag.location.y / max(imgH, 1), 0), 1))
                    if !dragging {
                        dragging = true
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        let s0 = CGPoint(x: min(max(drag.startLocation.x / viewW, 0), 1),
                                         y: min(max(drag.startLocation.y / max(imgH, 1), 0), 1))
                        room.dragDown(s0)
                    }
                    room.dragMove(p)
                }
                .onEnded { value in
                    defer { dragging = false }
                    guard dragging, case .second(true, let drag?) = value else { return }
                    room.dragUp(CGPoint(x: min(max(drag.location.x / viewW, 0), 1),
                                        y: min(max(drag.location.y / max(imgH, 1), 0), 1)))
                }
        )
        .simultaneousGesture(
            SpatialTapGesture().onEnded { v in
                room.tap(CGPoint(x: min(max(v.location.x / viewW, 0), 1),
                                 y: min(max(v.location.y / max(imgH, 1), 0), 1)))
            }
        )
    }

    private var cursorName: String {
        switch room.hisKind {
        case "busy": return "XiaokeBusy"
        case "link": return "XiaokeLink"
        case "text": return "XiaokeText"
        default: return "XiaokeNormal"
        }
    }
}

/// 她的鼠标：美乐蒂那只，9 帧一秒多一点转一圈
private struct MelodyCursor: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { t in
            let i = Int(t.date.timeIntervalSinceReferenceDate * 10) % 9
            Image("MelodyNormal\(i)")
                .resizable()
                .interpolation(.none)
                .frame(width: 32, height: 32)
        }
    }
}

/// 小屏幕下面那串话：气泡跟主聊天同一套字号、字体、粗细、内边距，颜色是实心的
struct BrowserThreadView: View {
    var top: CGFloat
    var bottom: CGFloat
    @ObservedObject private var store = BrowserThreadStore.shared
    private var room: BrowserRoom { BrowserRoom.shared }
    @AppStorage("chatFontSize") private var fontSize = 14
    @AppStorage(BubblePadV.key) private var bubblePadV = 0.0
    @AppStorage(BubbleTextWeight.key) private var bubbleTextWeight = "regular"
    @AppStorage("chatBubbleGap") private var bubbleGap = 6.0
    @State private var askDelete = false

    private static let stampFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM.dd · HH:mm"
        return f
    }()

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: CGFloat(bubbleGap)) {
                    ForEach(Array(store.msgs.enumerated()), id: \.element.id) { i, m in
                        row(m, first: i == 0 || store.msgs[i - 1].role != m.role)
                            .id(m.id)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 70)
                .padding(.bottom, store.selecting ? 10 + 54 + 8 : 10)    // 多选栏压在底下，最后一句别被它盖住
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.immediately)                       // 往下滑那串话，键盘跟着落
            .simultaneousGesture(TapGesture().onEnded { browserDropKeyboard() })   // 点那串话，键盘也落
            .mask(
                LinearGradient(stops: [.init(color: .clear, location: 0),
                                       .init(color: .black, location: min(0.35, 70 / max(bottom - top, 1)))],
                               startPoint: .top, endPoint: .bottom)
            )
            .overlay(alignment: .bottom) { if store.selecting { selectBar } }
            .frame(height: max(0, bottom - top))
            .offset(y: top)
            .onAppear { if let last = store.msgs.last { proxy.scrollTo(last.id, anchor: .bottom) } }
            .onDisappear { store.leaveSelecting() }
            .confirmationDialog("删掉选中的 \(store.picked.count) 句？", isPresented: $askDelete, titleVisibility: .visible) {
                Button("删除", role: .destructive) { store.deletePicked() }
                Button("取消", role: .cancel) {}
            }
            // 只在新来一句时滚到底；删掉中间几句不跳
            .onChange(of: store.msgs.last?.id) { _ in
                if let last = store.msgs.last {
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
    }

    /// 多选时压在那串话底下：取消、已选几句、删除（跟主聊天那条多选栏一个样子）
    private var selectBar: some View {
        HStack(spacing: 18) {
            Button("取消") { withAnimation(.easeOut(duration: 0.2)) { store.leaveSelecting() } }
                .foregroundColor(.white.opacity(0.75))
            Text("已选 \(store.picked.count) 句")
                .foregroundColor(.white)
            Spacer()
            Button(role: .destructive) { askDelete = true } label: {
                Label("删除", systemImage: "trash")
            }
            .disabled(store.picked.isEmpty)
        }
        .font(.system(size: 13, weight: .medium))
        .padding(.horizontal, 18)
        .frame(height: 54)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.25), lineWidth: 1))
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    @ViewBuilder private func row(_ m: BrowserMsg, first: Bool) -> some View {
        if store.selecting {
            let on = store.picked.contains(m.id)
            Button {
                if on { store.picked.remove(m.id) } else { store.picked.insert(m.id) }
            } label: {
                HStack(alignment: .bottom, spacing: 8) {
                    Image(systemName: on ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20, weight: .regular))
                        .foregroundColor(.white.opacity(on ? 1 : 0.7))
                        .frame(width: 28, height: 36)
                    bubble(m, first: first).allowsHitTesting(false)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            bubble(m, first: first)
                .onLongPressGesture(minimumDuration: ReactFeel.hold, maximumDistance: 12, perform: {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    browserDropKeyboard()
                    store.picked = [m.id]
                    withAnimation(.easeOut(duration: 0.2)) { store.selecting = true }
                })
        }
    }

    @ViewBuilder private func bubble(_ m: BrowserMsg, first: Bool) -> some View {
        VStack(alignment: m.isUser ? .trailing : .leading, spacing: 0) {
            if first, let d = m.date {
                stamp(m, d)
                    .padding(.top, 14)
                    .padding(.bottom, 7)
            }
            SelectableMessageText(
                text: m.text,
                fontSize: CGFloat(fontSize),
                lineSpacing: 5,
                color: UIColor(red: 0.17, green: 0.17, blue: 0.185, alpha: 1),
                onAsk: { _ in },
                onCopyTurn: { UIPasteboard.general.string = m.text },
                fontName: KakaoPackStore.shared.fontName,
                weight: BubbleTextWeight.uiWeight(BubbleTextWeight.fontWeight(bubbleTextWeight)),
                selectionEnabled: false
            )
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14)
            .padding(.vertical, BubblePadV.apply(9, bubblePadV))
            .background(
                UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: m.isUser ? 18 : 5,
                                       bottomTrailingRadius: m.isUser ? 5 : 18, topTrailingRadius: 18,
                                       style: .continuous)
                    .fill(Color(red: 0.94, green: 0.94, blue: 0.945))
            )
            .frame(maxWidth: 280, alignment: m.isUser ? .trailing : .leading)
        }
        .frame(maxWidth: .infinity, alignment: m.isUser ? .trailing : .leading)
    }

    private func stampWord(_ s: String, italic: Bool = false) -> some View {
        Text(s)
            .font(.custom(italic ? "CormorantGaramondItalic-MediumItalic" : "CormorantGaramond-Medium", size: 14))
            .tracking(0.4)
            .foregroundColor(.white)
            .fixedSize()
    }

    @ViewBuilder private func stamp(_ m: BrowserMsg, _ d: Date) -> some View {
        if m.isUser {
            stampWord(Self.stampFmt.string(from: d))
                .padding(.trailing, 14)
        } else {
            HStack(spacing: 0) {
                stampWord(Self.stampFmt.string(from: d))
                if !m.mind.isEmpty {
                    Rectangle()
                        .fill(Color.white.opacity(0.6))
                        .frame(width: 0.8, height: 11)
                        .padding(.horizontal, 14)
                    Button { room.mindOpen = m } label: { stampWord("mind", italic: true) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.leading, 14)
        }
    }
}

/// 树屋、糖玻璃的打字那一条是整宽、没有外框的：磨砂那层在它那儿开的口是整宽一条直角的，口里不糊不暗，
/// 看着就是一条亮带。所以这一条自己在加号、胶囊、蝴蝶底下垫一块跟外面一模一样的磨砂（同样力度、同样压暗），
/// 跟外面接上，看不出口子，打字那一行就像直接摆在磨砂上
struct BrowserComposerFrost: View {
    @ObservedObject private var room = BrowserRoom.shared

    var body: some View {
        if room.frostShown {
            ZStack {
                LightBlurView(amount: 0.2, hole: BrowserDimHole(hole: nil, fallbackBottom: 0))
                Color.black.opacity(0.34)
            }
            .allowsHitTesting(false)
        }
    }
}

/// 暗糊那层的形状：整屏一块，打字胶囊那儿挖一个胶囊洞（奇偶填充：洞里不画、也不接手指）
private struct BrowserDimHole: Shape {
    var hole: CGRect?
    var corner: CGFloat = 28
    var fallbackBottom: CGFloat

    func path(in rect: CGRect) -> Path {
        var p = Path()
        guard let h = hole, h.width > 0, h.height > 0 else {
            p.addRect(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: max(0, rect.height - fallbackBottom)))
            return p
        }
        p.addRect(rect)
        let r = min(corner, h.height / 2)
        p.addRoundedRect(in: h, cornerSize: CGSize(width: r, height: r), style: .continuous)
        return p
    }
}

/// 轻一点的磨砂：系统的毛玻璃糊得太狠、后面什么都看不见，这里只取它一小段力度（amount 0…1）。
/// 停在半路的动画进后台再回来会被系统跑完（变成全糊），所以回前台时重新搭一次。
private struct LightBlurView: UIViewRepresentable {
    var amount: CGFloat
    var hole: BrowserDimHole

    final class Box: UIView {
        let fx = UIVisualEffectView(effect: nil)
        var anim: UIViewPropertyAnimator?
        var amount: CGFloat = 0.2
        var hole: BrowserDimHole? { didSet { setNeedsLayout() } }
        private let holeMask = UIView()
        private let shape = CAShapeLayer()
        private var obs: NSObjectProtocol?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            fx.frame = bounds
            fx.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(fx)
            shape.fillRule = .evenOdd
            shape.fillColor = UIColor.black.cgColor
            holeMask.layer.addSublayer(shape)
            fx.mask = holeMask
            obs = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                self?.rebuild()
            }
            rebuild()
        }
        required init?(coder: NSCoder) { fatalError() }

        override func layoutSubviews() {
            super.layoutSubviews()
            holeMask.frame = bounds
            shape.frame = bounds
            shape.path = (hole?.path(in: bounds) ?? Path(bounds)).cgPath
        }

        func rebuild() {
            anim?.stopAnimation(true)
            fx.effect = nil
            let a = UIViewPropertyAnimator(duration: 1, curve: .linear) { [weak self] in
                self?.fx.effect = UIBlurEffect(style: .regular)
            }
            a.pausesOnCompletion = true
            a.fractionComplete = amount
            anim = a
        }

        func teardown() {
            if let obs { NotificationCenter.default.removeObserver(obs) }
            anim?.stopAnimation(true); anim = nil
        }
    }

    func makeUIView(context: Context) -> Box {
        let b = Box(frame: .zero); b.amount = amount; b.hole = hole; b.rebuild(); return b
    }

    func updateUIView(_ b: Box, context: Context) {
        b.hole = hole
        if b.amount != amount { b.amount = amount; b.rebuild() }
    }

    static func dismantleUIView(_ b: Box, coordinator: ()) { b.teardown() }
}
