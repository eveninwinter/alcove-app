import SwiftUI
import UIKit

// 聊天页的小屏幕（Cjing's computer）：陈璟用的那个服务器浏览器，搬进聊天页。
// 后台 /api/browser/*（alcove-backend/browser_room.py）。他用 liulan.py 点，她在这里点、滑、打字。
// ‼️这一整块只作为 RootView ZStack 里单独一个孩子挂上去（AnyView 包着），不往聊天页那串修饰符上叠任何一层——
// 糖玻璃那回就是在那串上叠层把栈撑爆、App 打不开。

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

@MainActor
final class BrowserRoom: ObservableObject {
    static let shared = BrowserRoom()

    @Published var active = false
    @Published var step = ""
    @Published var mode = "together"
    @Published var frame: UIImage?
    @Published var his: CGPoint?
    @Published var hisKind = "normal"
    @Published var her: CGPoint?
    @Published var herActive = false
    @Published var editable = false
    @Published var msgs: [BrowserMsg] = []
    @Published var mindOpen: BrowserMsg?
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
            while !Task.isCancelled {
                guard let self, self.active else { return }
                if let r = try? await AlcoveAPI.session.data(from: AlcoveAPI.fullURL("/api/browser/frame")),
                   (r.1 as? HTTPURLResponse)?.statusCode == 200, let img = UIImage(data: r.0) {
                    self.frame = img
                }
                try? await Task.sleep(nanoseconds: 320_000_000)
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
        let have = Set(msgs.map(\.id))
        let fresh = got.filter { !have.contains($0.id) }
        if !fresh.isEmpty { msgs.append(contentsOf: fresh) }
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

    /// 打字框里发出去的话：点中了网页的输入框就打进网页，不然进小屏幕下面那串
    func send(_ text: String) {
        if editable {
            editable = false
            Task { _ = await post("/api/browser/input", ["kind": "text", "text": text]) }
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
        openedAt = .distantPast
        withAnimation(.easeOut(duration: 0.25)) { active = false }
        stopFrames()
        Task { _ = await post("/api/browser/close", [:]) }
    }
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
    static let grab: CGFloat = 16
    static let stepTop: CGFloat = 63       // 顶栏那根上下文线下面
    static let heightKey = "browserCardViewHeight"
}

struct BrowserCardLayer: View {
    @ObservedObject private var room = BrowserRoom.shared
    @AppStorage(BrowserCardMetrics.heightKey) private var savedH = 0.0
    @State private var liveH: CGFloat?
    @State private var dragBase: CGFloat?
    @State private var lastScrollY: CGFloat = 0
    @State private var dragging = false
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
            let maxH = max(defaultH, fullH - dimBottom - cardTop - BrowserCardMetrics.header - BrowserCardMetrics.grab - 40)
            let viewH = min(max(liveH ?? (savedH > 0 ? CGFloat(savedH) : defaultH), defaultH * 0.75), maxH)
            let cardBottom = cardTop + BrowserCardMetrics.header + viewH + BrowserCardMetrics.grab

            ZStack(alignment: .topLeading) {
                // 整个聊天页压暗、糊一点；打字框那一整行不在这层里
                ZStack {
                    Rectangle().fill(.ultraThinMaterial)
                    Color.black.opacity(0.36)
                }
                .frame(width: g.size.width, height: max(0, fullH - dimBottom))
                .contentShape(Rectangle())
                .onTapGesture { }

                BrowserThreadView(top: cardBottom + 6, bottom: fullH - dimBottom)
                    .frame(width: g.size.width, height: fullH - dimBottom)

                stepRow
                    .offset(x: BrowserCardMetrics.side, y: safeTop + BrowserCardMetrics.stepTop)

                card(viewW: viewW, viewH: viewH, defaultH: defaultH, maxH: maxH)
                    .frame(width: cardW)
                    .offset(x: BrowserCardMetrics.side, y: cardTop)
            }
            .frame(width: g.size.width, height: fullH, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .onAppear {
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
            Text(room.editable ? "点下面打字框，打的字进网页"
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

    private func modeButton(_ title: String, _ m: String) -> some View {
        Button {
            room.setMode(m)
        } label: {
            if room.mode == m { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }

    private func screen(viewW: CGFloat, viewH: CGFloat) -> some View {
        let img = room.frame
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
            if let p = room.her {
                MelodyCursor()
                    .offset(x: p.x * viewW - 1.5, y: p.y * imgH - 1.5)
                    .allowsHitTesting(false)
            }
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
    @ObservedObject private var room = BrowserRoom.shared
    @AppStorage("chatFontSize") private var fontSize = 14
    @AppStorage(BubblePadV.key) private var bubblePadV = 0.0
    @AppStorage(BubbleTextWeight.key) private var bubbleTextWeight = "regular"
    @AppStorage("chatBubbleGap") private var bubbleGap = 6.0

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
                    ForEach(Array(room.msgs.enumerated()), id: \.element.id) { i, m in
                        row(m, first: i == 0 || room.msgs[i - 1].role != m.role)
                            .id(m.id)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 70)
                .padding(.bottom, 10)
            }
            .scrollIndicators(.hidden)
            .mask(
                LinearGradient(stops: [.init(color: .clear, location: 0),
                                       .init(color: .black, location: min(0.35, 70 / max(bottom - top, 1)))],
                               startPoint: .top, endPoint: .bottom)
            )
            .frame(height: max(0, bottom - top))
            .offset(y: top)
            .onAppear { if let last = room.msgs.last { proxy.scrollTo(last.id, anchor: .bottom) } }
            .onChange(of: room.msgs.count) { _ in
                if let last = room.msgs.last {
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
    }

    @ViewBuilder private func row(_ m: BrowserMsg, first: Bool) -> some View {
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
            .foregroundColor(TreehouseInk.ink.opacity(0.78))
            .shadow(color: TreehouseInk.fog.opacity(0.9), radius: 2)
            .shadow(color: TreehouseInk.fog.opacity(0.7), radius: 5)
            .fixedSize()
    }

    @ViewBuilder private func stamp(_ m: BrowserMsg, _ d: Date) -> some View {
        if m.isUser {
            HStack(alignment: .lastTextBaseline, spacing: 6) {
                stampWord(Self.stampFmt.string(from: d))
                TreehouseUserAvatar()
                    .alignmentGuide(.lastTextBaseline) { $0[.bottom] }
                    .offset(y: 3)
            }
        } else {
            HStack(spacing: 0) {
                stampWord(Self.stampFmt.string(from: d))
                if !m.mind.isEmpty {
                    Rectangle()
                        .fill(TreehouseInk.ink.opacity(0.4))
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
