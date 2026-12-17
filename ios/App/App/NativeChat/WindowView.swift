import SwiftUI
import UIKit
import CoreText

// 世界之窗（0923 工作室任务#2650~2663）
// 她看到别人做的「每天从开放图库抽漂亮照片和讲解」，说「开新页面呗」「全要吧先」，
// 又说「第一个字放大，后面正常，用衬线字做，页面要像一个图书馆的感觉，要有艺术美感」。
// 后端 window_api.py：每天北京 6 点后抓 9 张，中文讲解；/api/window/day、/card、/comment。
// 一张卡占一屏左右划；点开是一页「图录」：大图、NO.xx · 馆名、衬线标题、首字下沉的讲解、两个人的留言。

// MARK: - 模型

struct WindowComment: Identifiable, Equatable {
    let id: String
    let author: String
    let text: String
    let createdAt: String

    init?(json: [String: Any]) {
        guard let id = json["comment_id"] as? String else { return nil }
        self.id = id
        author = json["author"] as? String ?? ""
        text = json["text"] as? String ?? ""
        createdAt = json["created_at"] as? String ?? ""
    }

    var shortTime: String {
        // 2026-09-23T21:05:00+08:00 → 09·23 21:05
        guard createdAt.count >= 16 else { return createdAt }
        let s = Array(createdAt)
        return "\(String(s[5...6]))·\(String(s[8...9])) \(String(s[11...15]))"
    }
}

struct WindowCard: Identifiable, Equatable {
    let id: String
    let day: String
    let seq: Int
    let categoryZh: String
    let sourceName: String
    let title: String
    let titleZh: String
    let body: String
    let bodyZh: String
    let meta: String
    let metaZh: String
    let credit: String
    let link: String
    let imageUrl: String
    let thumbUrl: String
    let width: Int
    let height: Int
    var comments: [WindowComment]

    init?(json: [String: Any]) {
        guard let id = json["card_id"] as? String else { return nil }
        self.id = id
        day = json["day"] as? String ?? ""
        seq = json["seq"] as? Int ?? 0
        categoryZh = json["category_zh"] as? String ?? ""
        sourceName = json["source_name"] as? String ?? ""
        title = json["title"] as? String ?? ""
        titleZh = json["title_zh"] as? String ?? ""
        body = json["body"] as? String ?? ""
        bodyZh = json["body_zh"] as? String ?? ""
        meta = json["meta"] as? String ?? ""
        metaZh = json["meta_zh"] as? String ?? ""
        credit = json["credit"] as? String ?? ""
        link = json["link"] as? String ?? ""
        imageUrl = json["image_url"] as? String ?? ""
        thumbUrl = json["thumb_url"] as? String ?? ""
        width = json["width"] as? Int ?? 0
        height = json["height"] as? Int ?? 0
        comments = (json["comments"] as? [[String: Any]] ?? []).compactMap(WindowComment.init(json:))
    }

    var displayTitle: String { titleZh.isEmpty ? title : titleZh }
    var displayBody: String { bodyZh.isEmpty ? body : bodyZh }
    var displayMeta: String { metaZh.isEmpty ? meta : metaZh }
    var number: String { String(format: "NO.%02d", seq) }
    /// 后端给的是 /window/media/…，App 走 18003 的 /api 转发（转发层自己补 token）
    var imageURL: URL? { AlbumAPI.imageURL("/api" + imageUrl) }
    var thumbURL: URL? { AlbumAPI.imageURL("/api" + thumbUrl) }
}

struct WindowDay: Identifiable, Equatable {
    let day: String
    let count: Int
    var id: String { day }
}

@MainActor
final class WindowStore: ObservableObject {
    @Published var day = ""
    @Published var cards: [WindowCard] = []
    @Published var days: [WindowDay] = []
    @Published var loading = false
    @Published var failed = false

    func load(day: String? = nil) async {
        loading = true
        defer { loading = false }
        let q = (day ?? "").isEmpty ? "" : "?day=\(day!)"
        do {
            let d = try await NativeHouseAPI.object("/api/window/day\(q)")
            self.day = d["day"] as? String ?? ""
            cards = (d["cards"] as? [[String: Any]] ?? []).compactMap(WindowCard.init(json:))
            failed = false
        } catch {
            failed = cards.isEmpty
        }
    }

    func loadDays() async {
        guard let d = try? await NativeHouseAPI.object("/api/window/days") else { return }
        days = (d["days"] as? [[String: Any]] ?? []).compactMap {
            guard let day = $0["day"] as? String else { return nil }
            return WindowDay(day: day, count: $0["count"] as? Int ?? 0)
        }
    }

    func refreshCard(_ id: String) async {
        guard let d = try? await NativeHouseAPI.object("/api/window/card?id=\(id)"),
              let json = d["card"] as? [String: Any], let card = WindowCard(json: json),
              let idx = cards.firstIndex(where: { $0.id == id }) else { return }
        cards[idx] = card
    }

    func comment(_ id: String, text: String) async -> Bool {
        let body: [String: Any] = ["card_id": id, "author": "陈霁", "text": text]
        guard (try? await NativeHouseAPI.object("/api/window/comment", method: "POST", body: body)) != nil else { return false }
        await refreshCard(id)
        return true
    }
}

// MARK: - 纸张与字体

/// 图书馆的纸：日间是象牙色的书页、墨色字、牛血红的小字；夜里是深褐的阅览室、灯下的米色字。
struct WindowPaper {
    let paper: Color
    let paperDeep: Color
    let ink: Color
    let inkSoft: Color
    let rubric: Color        // 古书里用红墨写的小标题（rubric），首字和 NO.xx 用它
    let rule: Color

    static func of(_ dark: Bool) -> WindowPaper {
        dark
            // 1001 她挑的黑夜 B「炭灰」：中性灰，不要深黑别太沉、不带棕；小标题淡紫
            ? WindowPaper(paper: Color(red: 0x32/255, green: 0x32/255, blue: 0x38/255),
                          paperDeep: Color(red: 0x2A/255, green: 0x2A/255, blue: 0x30/255),
                          ink: Color(red: 0xEF/255, green: 0xEE/255, blue: 0xF2/255),
                          inkSoft: Color(red: 0xA9/255, green: 0xA8/255, blue: 0xB3/255),
                          rubric: Color(red: 0xC9/255, green: 0xB4/255, blue: 0xEC/255),
                          rule: Color(red: 0xEF/255, green: 0xEE/255, blue: 0xF2/255).opacity(0.18))
            // 1016 她：「颜色太黄了」——象牙纸 / 棕墨 / 牛血红换成墨色、灰粉；纸她嫌冷白「太白了」，
            // 选了跟聊天壁纸一样的中性灰（壁纸平均亮度 ≈ 228，不带蓝，预览 window-gray-1016）
            : WindowPaper(paper: Color(red: 0xE4/255, green: 0xE4/255, blue: 0xE5/255),
                          paperDeep: Color(red: 0xD9/255, green: 0xD9/255, blue: 0xDB/255),
                          ink: Color(red: 0x2A/255, green: 0x2A/255, blue: 0x2E/255),
                          inkSoft: Color(red: 0x84/255, green: 0x86/255, blue: 0x8C/255),
                          rubric: Color(red: 0x9C/255, green: 0x7E/255, blue: 0x87/255),
                          rule: Color(red: 0x2A/255, green: 0x2A/255, blue: 0x2E/255).opacity(0.16))
    }

    var uiInk: UIColor { UIColor(ink) }
    var uiRubric: UIColor { UIColor(rubric) }
}

enum WindowFont {
    /// 宋体（系统可下载字体）。没下好之前用系统衬线（New York），中文会退回苹方。
    static let songti = "STSongti-SC-Regular"
    static let songtiBold = "STSongti-SC-Bold"

    static func ui(_ size: CGFloat, bold: Bool = false) -> UIFont {
        if let f = UIFont(name: bold ? songtiBold : songti, size: size) { return f }
        let base = UIFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
        if let d = base.fontDescriptor.withDesign(.serif) { return UIFont(descriptor: d, size: size) }
        return base
    }

    static func swiftUI(_ size: CGFloat, bold: Bool = false) -> Font { Font(ui(size, bold: bold) as CTFont) }

    /// 西文小字（NO.xx · 馆名）：衬线小型大写 + 字距
    static func smallCaps(_ size: CGFloat) -> Font { .system(size: size, weight: .medium, design: .serif) }

    /// 宋体是 iOS 的按需下载字体：第一次进来后台请求一次，下好以后再开页面就是宋体
    static func requestSongti() {
        guard UIFont(name: songti, size: 12) == nil else { return }
        let descs = [songti, songtiBold].map {
            CTFontDescriptorCreateWithAttributes([kCTFontNameAttribute: $0] as CFDictionary)
        } as CFArray
        _ = CTFontDescriptorMatchFontDescriptorsWithProgressHandler(descs, nil) { _, _ in true }
    }
}

// MARK: - 首字下沉

/// SwiftUI 的 Text 绕不了排：首字画成一个大字贴在左上，正文用 exclusionPath 让出那一块。
struct DropCapText: UIViewRepresentable {
    let text: String
    let paper: WindowPaper
    var bodySize: CGFloat = 16.5
    var lines: Int = 3

    func makeUIView(context: Context) -> DropCapTextView {
        let v = DropCapTextView()
        v.isEditable = false
        v.isScrollEnabled = false
        v.isSelectable = true
        v.backgroundColor = .clear
        v.textContainerInset = .zero
        v.textContainer.lineFragmentPadding = 0
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return v
    }

    func updateUIView(_ v: DropCapTextView, context: Context) {
        v.configure(text: text, paper: paper, bodySize: bodySize, lines: lines)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: DropCapTextView, context: Context) -> CGSize? {
        let width = proposal.width ?? UIScreen.main.bounds.width - 48
        return CGSize(width: width, height: uiView.height(for: width))
    }
}

/// 首字（大字）自己画：量字形墨迹摆位置，不靠字号猜。
/// 0925 她抓的「第一个大字位置不对、偏下」：原来是 UILabel 按字号摆，宋体字身上方留白大，
/// 字形被往下推了一截，顶比第一行矮、底压到第四行。
final class DropCapGlyphView: UIView {
    var line: CTLine?
    var baseline: CGFloat = 0   // 基线离本 view 顶边多远
    var inkLeft: CGFloat = 0    // 画的时候往左挪多少，让墨迹左边落在 pad 处

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        guard let line, let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: -inkLeft, y: bounds.height - baseline)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}

final class DropCapTextView: UITextView {
    private let cap = DropCapGlyphView()
    private var capSize: CGSize = .zero
    private var key = ""
    private var bodyAscender: CGFloat = 0
    private var bodyInkTop: CGFloat = 0     // 正文一个汉字的墨迹顶离基线多高
    private let capPad: CGFloat = 4

    /// 一串字的墨迹框（基线坐标，y 朝上）
    private static func ink(_ line: CTLine) -> CGRect {
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        return CTLineGetImageBounds(line, ctx)
    }

    private static func ink(of text: String, font: UIFont) -> CGRect {
        ink(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]) as CFAttributedString))
    }

    func configure(text: String, paper: WindowPaper, bodySize: CGFloat, lines: Int) {
        let newKey = "\(text.hashValue)|\(bodySize)|\(lines)|\(paper.uiInk.hash)"
        guard newKey != key else { return }
        key = newKey
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // 开头是引号/括号的，连同后面那个字一起当首字，不然首字是个孤零零的「“」
        var capCount = 1
        if let f = trimmed.first, "“\"‘'「『（(《".contains(f), trimmed.count > 1 { capCount = 2 }
        let first = String(trimmed.prefix(capCount))
        let rest = String(trimmed.dropFirst(capCount))

        let body = WindowFont.ui(bodySize)
        let para = NSMutableParagraphStyle()
        para.lineSpacing = bodySize * 0.62
        para.paragraphSpacing = bodySize * 0.9
        para.alignment = .justified
        let lineHeight = body.lineHeight + para.lineSpacing
        attributedText = NSAttributedString(string: rest, attributes: [
            .font: body, .foregroundColor: paper.uiInk, .paragraphStyle: para, .kern: 0.4,
        ])
        bodyAscender = body.ascender

        // 首字的大小：墨迹从第一行汉字的顶，一直到第 lines 行汉字的底（拿「国」量正文汉字的墨迹）
        let probe = Self.ink(of: "国", font: body)
        bodyInkTop = probe.maxY
        let target = lineHeight * CGFloat(lines - 1) + probe.maxY - probe.minY
        let ref = Self.ink(of: first, font: WindowFont.ui(100))
        let capPt = ref.height > 0 ? 100 * target / ref.height : lineHeight * CGFloat(lines) * 0.92
        let capLine = CTLineCreateWithAttributedString(NSAttributedString(string: first, attributes: [
            .font: WindowFont.ui(capPt),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): paper.uiRubric.cgColor,
        ]) as CFAttributedString)
        let capInk = Self.ink(capLine)
        cap.line = capLine
        cap.inkLeft = capInk.minX - capPad
        cap.baseline = capPad + capInk.maxY
        cap.frame.size = CGSize(width: ceil(capInk.width) + capPad * 2, height: ceil(capInk.height) + capPad * 2)
        cap.setNeedsDisplay()
        if cap.superview == nil { addSubview(cap) }
        capSize = CGSize(width: ceil(capInk.width) + bodySize * 0.7,
                         height: lineHeight * CGFloat(lines) - para.lineSpacing * 0.5)
        textContainer.exclusionPaths = [UIBezierPath(rect: CGRect(origin: .zero, size: capSize))]
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 第一行的基线问排版器要（宋体上沿留白大，自己按字号算会偏）；没正文就按字体上沿兜底
        var baseline1 = bodyAscender
        if layoutManager.numberOfGlyphs > 0 {
            let frag = layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
            baseline1 = frag.minY + layoutManager.location(forGlyphAt: 0).y
        }
        // 大字墨迹顶对齐第一行汉字墨迹顶，左边贴正文左边
        cap.frame.origin = CGPoint(x: -capPad, y: baseline1 - bodyInkTop - capPad)
    }

    func height(for width: CGFloat) -> CGFloat {
        if bounds.width != width { frame.size.width = width }
        textContainer.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer).height
        return ceil(max(used, capSize.height)) + 2
    }
}

// MARK: - 主页面

struct NativeWindowView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AlcoveAppearance.key) private var houseAppearance = ""   // 1001：黑白跟全屋那一个开关走
    @StateObject private var store = WindowStore()
    @State private var page = 0
    @State private var opened: WindowCard?
    @State private var showDays = false
    // 0927 她挑的效果图：一幅一屏 / 目录 两种看法；目录里分 今天 / 往期 / 我们留过言的
    @State private var gridMode = false
    // 1012 第二期第四栏「待读」：文字的东西＋他自己留的搜索词（后端 reading.py）
    @State private var readingMode = false
    @StateObject private var reading = ReadingStore()
    @State private var tab = 0
    @State private var commented: [WindowCard] = []
    /// 读过的记在手机本地就够了（不上后端），留最近 400 张
    @AppStorage("windowReadIDs") private var readRaw = ""
    @Namespace private var zoomNS
    private var paper: WindowPaper { _ = houseAppearance; return .of(AlcoveAppearance.isDark) }
    private var readIDs: Set<String> { Set(readRaw.split(separator: ",").map(String.init)) }

    /// 0925 她抓的「世界之窗又没做安全区」：这间屋是 ownsFullScreen，外面那层把安全区全吃了，
    /// 头顶到灵动岛、页码贴着 Home 横条。全屏房间第一件事：安全区问 app 主窗（跟占星室、育儿室一样）。
    private var safeTop: CGFloat {
        FloatingOverlay.appWindow()?.safeAreaInsets.top ?? 0
    }
    private var safeBottom: CGFloat {
        FloatingOverlay.appWindow()?.safeAreaInsets.bottom ?? 0
    }

    var body: some View {
        ZStack(alignment: .top) {
            paper.paper.ignoresSafeArea()
            VStack(spacing: 0) {
                header
                if store.cards.isEmpty && !gridMode && !readingMode {
                    emptyState
                } else {
                    dateline
                    if readingMode {
                        ReadingBoard(store: reading, paper: paper, bottomPad: max(safeBottom, 10) + 20)
                    } else if gridMode {
                        catalog
                    } else {
                        TabView(selection: $page) {
                            ForEach(Array(store.cards.enumerated()), id: \.element.id) { i, card in
                                WindowPlate(card: card, paper: paper)
                                    .contentShape(Rectangle())
                                    .matchedTransitionSource(id: card.id, in: zoomNS)
                                    .onTapGesture { open(card) }
                                    .padding(.horizontal, 18)
                                    .padding(.bottom, 8)
                                    .tag(i)
                            }
                        }
                        .tabViewStyle(.page(indexDisplayMode: .never))
                        thumbStrip
                        folio
                    }
                }
            }
        }
        .task {
            WindowFont.requestSongti()
            await store.load()
        }
        .fullScreenCover(item: $opened) { card in
            WindowCardPage(store: store, cardId: card.id, paper: paper)
                .navigationTransition(.zoom(sourceID: card.id, in: zoomNS))
        }
        .sheet(isPresented: $showDays) { daysSheet }
    }

    private var header: some View {
        HStack(alignment: .center) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left").font(.system(size: 17, weight: .medium))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("返回")
            Spacer()
            VStack(spacing: 3) {
                Text("世界之窗").font(WindowFont.swiftUI(21, bold: true)).tracking(4)
                Text("A WINDOW ON THE WORLD").font(WindowFont.smallCaps(8.5)).tracking(2.6).foregroundColor(paper.inkSoft)
            }
            Spacer()
            Button { showDays = true; Task { await store.loadDays() } } label: {
                Image(systemName: "books.vertical").font(.system(size: 16, weight: .regular))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("往期")
        }
        .foregroundColor(paper.ink)
        .padding(.horizontal, 8)
        .padding(.top, max(safeTop, 20))
        .padding(.bottom, 6)
    }

    // MARK: 0927 丰富版：日期行＋看法切换、缩略图条、目录

    private func markRead(_ id: String) {
        var ids = readRaw.split(separator: ",").map(String.init).filter { $0 != id }
        ids.append(id)
        readRaw = ids.suffix(400).joined(separator: ",")
    }

    /// 点开一张：今天这批里有就直接开；「留过言的」可能是往期的，先把那天翻出来再开
    private func open(_ card: WindowCard) {
        markRead(card.id)
        if store.cards.contains(where: { $0.id == card.id }) {
            opened = card
            return
        }
        Task {
            await store.load(day: card.day)
            if let i = store.cards.firstIndex(where: { $0.id == card.id }) {
                page = i
                opened = store.cards[i]
            }
        }
    }

    private static func cn(_ n: Int) -> String {
        let d = ["零", "一", "二", "三", "四", "五", "六", "七", "八", "九"]
        if n < 10 { return d[max(0, n)] }
        if n < 20 { return "十" + (n % 10 == 0 ? "" : d[n % 10]) }
        if n < 100 { return d[n / 10] + "十" + (n % 10 == 0 ? "" : d[n % 10]) }
        return "\(n)"
    }

    /// 九月廿七
    private func cnDay(_ day: String) -> String {
        let p = day.split(separator: "-")
        guard p.count == 3, let m = Int(p[1]), let d = Int(p[2]) else { return day }
        let month = Self.cn(m) + "月"
        let date: String
        switch d {
        case 20: date = "二十"
        case 21...29: date = "廿" + Self.cn(d - 20)
        case 30: date = "三十"
        case 31: date = "卅一"
        default: date = Self.cn(d)
        }
        return month + date
    }

    private var dateline: some View {
        HStack {
            Text(readingMode ? "\(Self.cn(reading.items.count))条待读"
                 : (store.day.isEmpty ? "" : "\(cnDay(store.day)) · 今天\(Self.cn(store.cards.count))幅"))
                .font(WindowFont.swiftUI(12)).tracking(1.5).foregroundColor(paper.inkSoft)
                .lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 8)
            HStack(spacing: 0) {
                modeButton("一幅一屏", on: !gridMode && !readingMode) { gridMode = false; readingMode = false }
                modeButton("目录", on: gridMode && !readingMode) { gridMode = true; readingMode = false }
                modeButton("待读", on: readingMode) { readingMode = true }
            }
            .overlay(Capsule().stroke(paper.rule, lineWidth: 1))
            .clipShape(Capsule())
        }
        .padding(.horizontal, 22)
        .padding(.top, 4)
        .padding(.bottom, 10)
    }

    private func modeButton(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.3)) { action() }
        } label: {
            // 1016：原来「一幅一屏」「审美积累」挤成两行字，改成一行
            Text(title).font(WindowFont.swiftUI(10.5))
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 8).padding(.vertical, 5)
                .foregroundColor(on ? paper.paper : paper.inkSoft)
                .background(on ? paper.ink : Color.clear)
        }
        .buttonStyle(.plain)
    }

    /// 大图下面一排小图：现在这张红框圈着，点哪张跳哪张
    private var thumbStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(store.cards.enumerated()), id: \.element.id) { i, c in
                        CachedPhaseImage(url: c.thumbURL) { phase in
                            switch phase {
                            case .success(let image): image.resizable().aspectRatio(contentMode: .fill)
                            default: paper.paperDeep
                            }
                        }
                        .frame(width: 30, height: 30)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .opacity(i == page ? 1 : 0.55)
                        .padding(3)
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .stroke(paper.rubric, lineWidth: i == page ? 1.5 : 0))
                        .id(i)
                        .onTapGesture { withAnimation(.easeInOut(duration: 0.35)) { page = i } }
                    }
                }
                .padding(.horizontal, 20)
                .frame(minWidth: UIScreen.main.bounds.width)
            }
            .onChange(of: page) { _, p in
                withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(p, anchor: .center) }
            }
        }
        .padding(.top, 2)
        .padding(.bottom, 6)
    }

    // ── 目录 ──
    private var catalog: some View {
        VStack(spacing: 0) {
            HStack(spacing: 22) {
                tabButton("今天", 0)
                tabButton("往期", 1)
                tabButton("我们留过言的", 2)
                Spacer()
            }
            .padding(.horizontal, 22)
            .overlay(alignment: .bottom) { Rectangle().fill(paper.rule).frame(height: 0.6) }
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    switch tab {
                    case 1: pastDays
                    case 2:
                        if commented.isEmpty {
                            Text("还没有留过言的画").font(WindowFont.swiftUI(14)).foregroundColor(paper.inkSoft)
                                .frame(maxWidth: .infinity).padding(.top, 60)
                        } else {
                            masonry(commented).padding(.top, 16)
                        }
                    default:
                        todayLead
                        masonry(store.cards)
                    }
                }
                .padding(.bottom, max(safeBottom, 10) + 20)
            }
        }
        .task(id: tab) {
            if tab == 1 { await store.loadDays() }
            if tab == 2 { await loadCommented() }
        }
    }

    private func tabButton(_ title: String, _ i: Int) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.25)) { tab = i }
        } label: {
            Text(title).font(WindowFont.swiftUI(14))
                .foregroundColor(tab == i ? paper.ink : paper.inkSoft)
                .padding(.vertical, 9)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(paper.rubric).frame(height: 2).opacity(tab == i ? 1 : 0)
                }
        }
        .buttonStyle(.plain)
    }

    private var todayLead: some View {
        let isLatest = store.days.first.map { $0.day == store.day } ?? true
        var kinds: [(String, Int)] = []
        for c in store.cards {
            if let i = kinds.firstIndex(where: { $0.0 == c.categoryZh }) { kinds[i].1 += 1 } else { kinds.append((c.categoryZh, 1)) }
        }
        let summary = kinds.map { "\($0.0)\(Self.cn($0.1))幅" }.joined(separator: " · ")
        let read = store.cards.filter { readIDs.contains($0.id) }.count
        let his = store.cards.reduce(0) { $0 + $1.comments.filter { $0.author == "陈璟" }.count }
        var note = "你读过\(Self.cn(read))幅"
        if his > 0 { note += "，他留了\(Self.cn(his))句话" }
        return VStack(alignment: .leading, spacing: 8) {
            Text("\(isLatest ? "今天" : cnDay(store.day))，世界送来\(Self.cn(store.cards.count))幅。")
                .font(WindowFont.swiftUI(26, bold: true)).tracking(1)
            Text(summary).font(WindowFont.swiftUI(12)).foregroundColor(paper.inkSoft).lineSpacing(5)
            Text(note + "。").font(WindowFont.swiftUI(12)).foregroundColor(paper.inkSoft)
        }
        .padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 16)
    }

    /// 两列错落：高矮按图本身的比例来（拿不到就按位置错开）
    private func masonry(_ cards: [WindowCard]) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 12) {
                ForEach(Array(cards.enumerated()).filter { $0.offset % 2 == 0 }, id: \.element.id) { i, c in tile(c, i) }
            }
            VStack(spacing: 12) {
                ForEach(Array(cards.enumerated()).filter { $0.offset % 2 == 1 }, id: \.element.id) { i, c in tile(c, i) }
            }
        }
        .padding(.horizontal, 16)
    }

    private func tile(_ c: WindowCard, _ i: Int) -> some View {
        let fallback: [CGFloat] = [1.2, 0.9, 1.05, 1.3, 0.95, 1.15, 1.0, 0.85, 1.25]
        let ratio: CGFloat = (c.width > 0 && c.height > 0)
            ? min(1.45, max(0.75, CGFloat(c.height) / CGFloat(c.width)))
            : fallback[i % fallback.count]
        return Color.clear
            .aspectRatio(1 / ratio, contentMode: .fit)
            .overlay {
                CachedPhaseImage(url: c.thumbURL ?? c.imageURL) { phase in
                    switch phase {
                    case .success(let image): image.resizable().aspectRatio(contentMode: .fill)
                    default: paper.paperDeep
                    }
                }
            }
            .overlay {
                LinearGradient(stops: [.init(color: .clear, location: 0.4), .init(color: .black.opacity(0.62), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(c.number) · \(c.categoryZh)")
                        .font(WindowFont.smallCaps(9)).tracking(2).opacity(0.85)
                    Text(c.displayTitle).font(WindowFont.swiftUI(15, bold: true)).lineLimit(2)
                }
                .foregroundColor(.white)
                .padding(.horizontal, 12).padding(.bottom, 11)
            }
            .overlay(alignment: .topLeading) {
                if readIDs.contains(c.id) {
                    Text("读过").font(.system(size: 9)).foregroundColor(.white)
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .overlay(Capsule().stroke(.white.opacity(0.7), lineWidth: 1))
                        .padding(10)
                }
            }
            .overlay(alignment: .topTrailing) {
                if !c.comments.isEmpty {
                    HStack(spacing: 3) {
                        Image(systemName: "text.bubble").font(.system(size: 9))
                        Text("\(c.comments.count)").font(.system(size: 10))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(.black.opacity(0.35)))
                    .padding(10)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .matchedTransitionSource(id: c.id, in: zoomNS)
            .onTapGesture { open(c) }
    }

    private var pastDays: some View {
        VStack(spacing: 0) {
            ForEach(store.days) { d in
                Button {
                    page = 0
                    Task {
                        await store.load(day: d.day)
                        withAnimation(.easeInOut(duration: 0.25)) { tab = 0 }
                    }
                } label: {
                    HStack {
                        Text(cnDay(d.day)).font(WindowFont.swiftUI(16)).foregroundColor(paper.ink)
                        Text(dayText(d.day)).font(WindowFont.smallCaps(10)).tracking(1.5).foregroundColor(paper.inkSoft)
                        Spacer()
                        Text("\(d.count) 幅").font(WindowFont.swiftUI(13)).foregroundColor(paper.inkSoft)
                        if d.day == store.day { Image(systemName: "bookmark.fill").foregroundColor(paper.rubric) }
                    }
                    .padding(.horizontal, 22).padding(.vertical, 14)
                    .overlay(alignment: .bottom) { Rectangle().fill(paper.rule).frame(height: 0.6).padding(.horizontal, 22) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func loadCommented() async {
        guard let d = try? await NativeHouseAPI.object("/api/window/commented") else { return }
        commented = (d["cards"] as? [[String: Any]] ?? []).compactMap(WindowCard.init(json:))
    }

    /// 页脚：像书的页码
    private var folio: some View {
        HStack(spacing: 10) {
            Rectangle().fill(paper.rule).frame(height: 0.6)
            Text("\(dayText(store.day))  ·  \(page + 1) / \(store.cards.count)")
                .font(WindowFont.smallCaps(10)).tracking(1.8).foregroundColor(paper.inkSoft).fixedSize()
            Rectangle().fill(paper.rule).frame(height: 0.6)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, max(safeBottom, 10))
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Spacer()
            if store.loading {
                ProgressView().tint(paper.inkSoft)
            } else {
                Text("❦").font(.system(size: 28, design: .serif)).foregroundColor(paper.rubric)
                Text(store.failed ? "书架暂时打不开" : "今天的画册还没到").font(WindowFont.swiftUI(17)).foregroundColor(paper.ink)
                Text(store.failed ? "下拉再试一次" : "每天早上六点以后送来").font(WindowFont.swiftUI(13)).foregroundColor(paper.inkSoft)
            }
            Spacer()
        }.frame(maxWidth: .infinity)
    }

    private var daysSheet: some View {
        NavigationStack {
            List(store.days) { d in
                Button {
                    showDays = false
                    page = 0
                    Task { await store.load(day: d.day) }
                } label: {
                    HStack {
                        Text(dayText(d.day)).font(WindowFont.swiftUI(16)).foregroundColor(paper.ink)
                        Spacer()
                        Text("\(d.count) 幅").font(WindowFont.swiftUI(13)).foregroundColor(paper.inkSoft)
                        if d.day == store.day { Image(systemName: "bookmark.fill").foregroundColor(paper.rubric) }
                    }
                }
                .listRowBackground(paper.paper)
            }
            .scrollContentBackground(.hidden)
            .background(paper.paper)
            .navigationTitle("往期")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }

    private func dayText(_ day: String) -> String {
        let p = day.split(separator: "-")
        guard p.count == 3 else { return day }
        return "\(p[0]) · \(p[1]) · \(p[2])"
    }
}

/// 一屏一幅：上面是图，往下化进纸里；底下是馆名小字和标题。
private struct WindowPlate: View {
    let card: WindowCard
    let paper: WindowPaper

    /// 讲解的头一两句（到第二个句号为止，最多 90 字）
    static func lead(_ body: String) -> String {
        let flat = body.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !flat.isEmpty else { return "" }
        var out = "", stops = 0
        for ch in flat {
            out.append(ch)
            if "。！？.!?".contains(ch) { stops += 1; if stops == 2 { break } }
            if out.count >= 90 { out += "…"; break }
        }
        return out
    }

    var body: some View {
        GeometryReader { geo in
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .bottom) {
                    CachedPhaseImage(url: card.imageURL) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().aspectRatio(contentMode: .fill)
                        case .empty:
                            paper.paperDeep.overlay(ProgressView().tint(paper.inkSoft))
                        case .failure:
                            paper.paperDeep.overlay(Image(systemName: "photo").foregroundColor(paper.inkSoft))
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height * 0.72)
                    .clipped()
                    LinearGradient(colors: [paper.paper.opacity(0), paper.paper.opacity(0.85), paper.paper],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: geo.size.height * 0.2)
                }
                .frame(height: geo.size.height * 0.72)

                VStack(alignment: .leading, spacing: 10) {
                    Capsule().fill(paper.rule).frame(width: 30, height: 2.5)
                        .frame(maxWidth: .infinity)
                    Text("\(card.number) · \(card.sourceName)")
                        .font(ReadingMono.font(10)).tracking(0.6).foregroundColor(paper.inkSoft)
                        .lineLimit(1).minimumScaleFactor(0.7)
                    Text(card.displayTitle)
                        .font(WindowFont.swiftUI(23)).foregroundColor(paper.ink)
                        .lineLimit(2).minimumScaleFactor(0.75).lineSpacing(3)
                    // 1016：标题下面原来空一大块，放讲解的头一两句，点进去看全文
                    if !Self.lead(card.displayBody).isEmpty {
                        Text(Self.lead(card.displayBody))
                            .font(WindowFont.swiftUI(13)).foregroundColor(paper.inkSoft)
                            .lineSpacing(5).lineLimit(3)
                    }
                    HStack(spacing: 6) {
                        Text(card.categoryZh).font(WindowFont.swiftUI(12)).foregroundColor(paper.inkSoft)
                        if !card.comments.isEmpty {
                            Text("·").foregroundColor(paper.inkSoft)
                            Image(systemName: "text.bubble").font(.system(size: 10)).foregroundColor(paper.inkSoft)
                            Text("\(card.comments.count)").font(WindowFont.swiftUI(12)).foregroundColor(paper.inkSoft)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 2)
                Spacer(minLength: 0)
            }
            .background(paper.paper)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(paper.rule, lineWidth: 0.6))
            .shadow(color: .black.opacity(0.08), radius: 14, y: 6)
        }
    }
}

// MARK: - 一页图录

private struct WindowCardPage: View {
    @ObservedObject var store: WindowStore
    let cardId: String
    let paper: WindowPaper
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var sending = false
    @State private var zoom = false
    @State private var showOriginal = false
    @FocusState private var focused: Bool

    private var card: WindowCard? { store.cards.first { $0.id == cardId } }

    var body: some View {
        ZStack(alignment: .topLeading) {
            paper.paper.ignoresSafeArea()
            if let card {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        CachedPhaseImage(url: card.imageURL) { phase in
                            switch phase {
                            case .success(let image): image.resizable().aspectRatio(contentMode: .fit)
                            default: paper.paperDeep.frame(height: 280).overlay(ProgressView().tint(paper.inkSoft))
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture { zoom = true }

                        VStack(alignment: .leading, spacing: 14) {
                            Text("\(card.number) · \(card.sourceName)")
                                .font(ReadingMono.font(10)).tracking(0.6).foregroundColor(paper.inkSoft)
                            Text(card.displayTitle)
                                .font(WindowFont.swiftUI(25)).foregroundColor(paper.ink).lineSpacing(5)
                                .fixedSize(horizontal: false, vertical: true)
                            if !card.titleZh.isEmpty && card.titleZh != card.title {
                                Text(card.title).font(.system(size: 14, design: .serif).italic()).foregroundColor(paper.inkSoft)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if !card.displayMeta.isEmpty {
                                Text(card.displayMeta).font(WindowFont.swiftUI(13)).foregroundColor(paper.inkSoft).lineSpacing(4)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            ornament
                            DropCapText(text: showOriginal ? card.body : card.displayBody, paper: paper)
                            if !card.bodyZh.isEmpty {
                                Button { showOriginal.toggle() } label: {
                                    Text(showOriginal ? "看译文" : "看原文")
                                        .font(WindowFont.swiftUI(12)).foregroundColor(paper.rubric)
                                        .underline(true, color: paper.rubric.opacity(0.4))
                                }.buttonStyle(.plain)
                            }
                            colophon(card)
                            ornament
                            marginalia(card)
                        }
                        .padding(.horizontal, 24)
                        .padding(.top, 22)
                        .padding(.bottom, 40)
                    }
                }
                .scrollDismissesKeyboard(.interactively)
                // 1016 她：「上面不留空 图片直接下来 那个 x 的位置别动」——列表顶到状态栏底下，✕ 还按安全区摆
                .ignoresSafeArea(edges: .top)
                .safeAreaInset(edge: .bottom, spacing: 0) { commentBar(card) }
            }
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 14, weight: .semibold))
                    .foregroundColor(paper.ink)
                    .frame(width: 36, height: 36)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .buttonStyle(.plain)
            .padding(.leading, 16).padding(.top, 8)
            .accessibilityLabel("合上")
        }
        .fullScreenCover(isPresented: $zoom) {
            WindowZoomView(url: card?.imageURL)
        }
    }

    private var ornament: some View {
        HStack(spacing: 12) {
            Rectangle().fill(paper.rule).frame(height: 0.6)
            Text("❦").font(.system(size: 15, design: .serif)).foregroundColor(paper.rubric.opacity(0.8))
            Rectangle().fill(paper.rule).frame(height: 0.6)
        }
        .padding(.vertical, 6)
    }

    /// 书末版权页那种小字：出处、授权、原页面
    private func colophon(_ card: WindowCard) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if !card.credit.isEmpty {
                Text(card.credit).font(.system(size: 11, design: .serif)).foregroundColor(paper.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let url = URL(string: card.link), !card.link.isEmpty {
                Link(destination: url) {
                    Text("查看原页面 ↗").font(WindowFont.swiftUI(12)).foregroundColor(paper.rubric)
                }
            }
        }
        .padding(.top, 4)
    }

    /// 页边批注：两个人的留言
    private func marginalia(_ card: WindowCard) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("批 注").font(WindowFont.swiftUI(15, bold: true)).tracking(6).foregroundColor(paper.ink)
            if card.comments.isEmpty {
                Text("还没有人在这一页留字。").font(WindowFont.swiftUI(13)).foregroundColor(paper.inkSoft)
            }
            ForEach(card.comments) { c in
                HStack(alignment: .top, spacing: 12) {
                    Rectangle().fill(c.author == "陈璟" ? paper.rubric : paper.inkSoft.opacity(0.6)).frame(width: 1.5)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 8) {
                            Text(c.author).font(WindowFont.swiftUI(13, bold: true)).foregroundColor(paper.ink)
                            Text(c.shortTime).font(.system(size: 10.5, design: .serif)).foregroundColor(paper.inkSoft)
                        }
                        Text(c.text).font(WindowFont.swiftUI(15)).foregroundColor(paper.ink).lineSpacing(6)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func commentBar(_ card: WindowCard) -> some View {
        HStack(spacing: 10) {
            TextField("在这一页留字……", text: $draft, axis: .vertical)
                .lineLimit(1...4)
                .font(WindowFont.swiftUI(15))
                .foregroundColor(paper.ink)
                .focused($focused)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(paper.paperDeep, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            Button {
                let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, !sending else { return }
                sending = true
                Task {
                    if await store.comment(card.id, text: text) { draft = ""; focused = false }
                    sending = false
                }
            } label: {
                Group {
                    if sending { ProgressView().tint(paper.paper) }
                    else { Image(systemName: "arrow.up").font(.system(size: 15, weight: .bold)) }
                }
                .foregroundColor(paper.paper)
                .frame(width: 38, height: 38)
                .background(paper.rubric.opacity(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.35 : 1), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("留字")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(paper.paper.opacity(0.96))
        .overlay(alignment: .top) { Rectangle().fill(paper.rule).frame(height: 0.6) }
    }
}

/// 点图全屏：黑底、双指放大、双击复原
private struct WindowZoomView: View {
    let url: URL?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            // 1022 #4176：换成 ZoomContainer（双指跟手放大、不弹回，双击放大/复原）
            ZoomContainer(maxScale: 6) {
                CachedPhaseImage(url: url) { phase in
                    switch phase {
                    case .success(let image): image.resizable().aspectRatio(contentMode: .fit)
                    default: ProgressView().tint(.white)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 15, weight: .semibold)).foregroundColor(.white)
                    .frame(width: 40, height: 40).background(.white.opacity(0.14), in: Circle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, 18).padding(.top, 10)
        }
    }
}

// MARK: - 待读（后端 reading.py）：照 Mutual 资讯排——推荐 / 探索 / 他夹的，右上阅读记录、随笔、阅读兴趣

struct ReadingNote: Identifiable, Equatable {
    let id: String
    let author: String
    let text: String
    let createdAt: String
}

struct ReadingItem: Identifiable, Equatable {
    let id: String
    let source: String
    let sourceName: String
    let title: String
    let summary: String
    let url: String
    let readState: String
    let trackQuery: String
    /// 陈霁 / 陈璟：这个词是谁留的
    let trackOwner: String
    let fetchedAt: String
    let notes: [ReadingNote]
    /// 1017 #4007：后端抓的正文——ok 有整篇中文 / long 太长没翻 / none 没抓到 / 空＝还在排队
    let bodyState: String
    let bodyChars: Int
    /// 1019 #4083 她：文章自己的发布日期（后端统一成北京时间 YYYY-MM-DD，认不出来是空）
    let publishedDay: String
    /// 原文页的封面图（后端存进 window_media；论文和抓不到的没有）
    let imageUrl: String
    let thumbUrl: String

    init?(json: [String: Any]) {
        guard let id = json["item_id"] as? String else { return nil }
        self.id = id
        source = json["source"] as? String ?? ""
        sourceName = json["source_name"] as? String ?? ""
        let zh = json["title_zh"] as? String ?? ""
        title = zh.isEmpty ? (json["title"] as? String ?? "") : zh
        let sz = json["summary_zh"] as? String ?? ""
        summary = sz.isEmpty ? (json["summary"] as? String ?? "") : sz
        url = json["url"] as? String ?? ""
        readState = json["read_state"] as? String ?? "unread"
        trackQuery = json["track_query"] as? String ?? ""
        trackOwner = json["track_owner"] as? String ?? ""
        fetchedAt = json["fetched_at"] as? String ?? ""
        bodyState = json["body_state"] as? String ?? ""
        bodyChars = json["body_chars"] as? Int ?? 0
        publishedDay = json["published_day"] as? String ?? ""
        imageUrl = json["image_url"] as? String ?? ""
        thumbUrl = json["thumb_url"] as? String ?? ""
        notes = (json["notes"] as? [[String: Any]] ?? []).compactMap {
            guard let nid = $0["note_id"] as? String else { return nil }
            return ReadingNote(id: nid, author: $0["author"] as? String ?? "", text: $0["text"] as? String ?? "",
                               createdAt: $0["created_at"] as? String ?? "")
        }
    }
}

extension ReadingItem {
    /// 「10 月 16 日发布」；不是今年的带上年份
    var publishedLabel: String {
        let p = publishedDay.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return "" }
        let thisYear = Calendar.current.component(.year, from: Date())
        return (p[0] == thisYear ? "" : "\(p[0]) 年 ") + "\(p[1]) 月 \(p[2]) 日发布"
    }
    /// 1017 她：「一眼看过去我不知道看什么」——英文来源名后面跟一个中文门类
    var topic: String {
        if !trackQuery.isEmpty { return trackOwner == "陈霁" ? "你在追" : "他在追" }
        switch source {
        case "anthropic", "openai": return "AI 公司"
        case "arxiv": return "论文"
        case "pdr": return "老书老画"
        case "mongabay": return "环境新闻"
        case "gnews": return "新闻"
        case "wiki": return "维基"
        default: return ""
        }
    }
    /// 等宽小字那行的来源名：大写全称换成平常写法，搜来的网址去掉 https://
    var sourceLabel: String {
        switch source {
        case "anthropic": return "Anthropic"
        case "openai": return "OpenAI"
        case "arxiv": return "arXiv"
        case "pdr": return "Public Domain Review"
        case "mongabay": return "Mongabay"
        default:
            var s = sourceName
            for p in ["HTTPS://", "HTTP://", "https://", "http://", "WWW.", "www."] where s.hasPrefix(p) {
                s = String(s.dropFirst(p.count))
            }
            return s.hasSuffix("/") ? String(s.dropLast()).lowercased() : (s.contains(".") ? s.lowercased() : s)
        }
    }
    /// 「3 小时前」「8 天前」「12.09」：今天发的按进来的时间算，以前的按发布日期算
    var agoLabel: String {
        let cst = TimeZone(identifier: "Asia/Shanghai") ?? .current
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = cst
        let f = DateFormatter()
        f.calendar = cal
        f.timeZone = cst
        f.dateFormat = "yyyy-MM-dd"
        let today = f.string(from: Date())
        if publishedDay.isEmpty || publishedDay == today {
            let iso = ISO8601DateFormatter()
            guard let t = iso.date(from: fetchedAt) else { return "" }
            let h = Int(Date().timeIntervalSince(t) / 3600)
            return h < 1 ? "刚刚" : h < 24 ? "\(h) 小时前" : "\(h / 24) 天前"
        }
        guard let d = f.date(from: publishedDay), let t = f.date(from: today) else { return "" }
        let days = cal.dateComponents([.day], from: d, to: t).day ?? 0
        if days < 30 { return "\(max(days, 1)) 天前" }
        let p = publishedDay.split(separator: "-")
        return p.count == 3 ? "\(Int(p[1]) ?? 0).\(Int(p[2]) ?? 0)" : ""
    }
    var imageURL: URL? { imageUrl.isEmpty ? nil : AlbumAPI.imageURL("/api" + imageUrl) }
    var thumbURL: URL? { thumbUrl.isEmpty ? nil : AlbumAPI.imageURL("/api" + thumbUrl) }
    var hasBody: Bool { bodyState == "ok" }
    /// 正文按百位取整「约 1,900 字」；摘要是准数
    var badgeCount: String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        if hasBody {
            let n = max(100, Int((Double(bodyChars) / 100).rounded()) * 100)
            return "约 \(f.string(from: NSNumber(value: n)) ?? "\(n)") 字"
        }
        return "\(summary.count) 字"
    }
}

/// 文章页标题下面的小胶囊：实线「正文 约 X 字」、虚线「只有摘要 X 字」
private struct ReadingBadge: View {
    let full: Bool
    var count: String? = nil
    let paper: WindowPaper
    var body: some View {
        (Text(full ? "正文" : "只有摘要") + Text(count.map { " " + $0 } ?? ""))
            .font(WindowFont.swiftUI(10))
            .foregroundColor(full ? paper.ink : paper.inkSoft)
            .lineLimit(1)
            .padding(.horizontal, 7).padding(.vertical, 1.5)
            .overlay(Capsule().stroke(full ? paper.ink.opacity(0.55) : paper.inkSoft.opacity(0.6),
                                      style: StrokeStyle(lineWidth: 0.8, dash: full ? [] : [2, 2])))
    }
}

/// 等宽小字（来源 · 时间）
private enum ReadingMono {
    static func font(_ size: CGFloat = 9.5) -> Font { .system(size: size, weight: .regular, design: .monospaced) }
}

struct ReadingTrack: Identifiable, Equatable {
    let id: String
    let query: String
    let everyHours: Int
    let active: Bool
    let owner: String
}

/// 他夹给她的一篇
struct ReadingGift: Identifiable, Equatable {
    let id: String
    let note: String
    let createdAt: String
    let openedAt: String
    let item: ReadingItem

    init?(json: [String: Any]) {
        guard let id = json["gift_id"] as? String,
              let it = (json["item"] as? [String: Any]).flatMap(ReadingItem.init(json:)) else { return nil }
        self.id = id
        note = json["note"] as? String ?? ""
        createdAt = json["created_at"] as? String ?? ""
        openedAt = json["opened_at"] as? String ?? ""
        item = it
    }
    var opened: Bool { !openedAt.isEmpty }
    /// 「12.17 07:40」
    var whenLabel: String {
        let s = String(createdAt.dropFirst(5).prefix(11)).replacingOccurrences(of: "T", with: " ")
        return s.replacingOccurrences(of: "-", with: ".")
    }
}

final class ReadingStore: ObservableObject {
    @Published var items: [ReadingItem] = []
    @Published var tracks: [ReadingTrack] = []
    @Published var gifts: [ReadingGift] = []
    @Published var loaded = false

    var unopenedGifts: Int { gifts.filter { !$0.opened }.count }
    var hisTracks: [ReadingTrack] { tracks.filter { $0.owner != "陈霁" } }
    var herTracks: [ReadingTrack] { tracks.filter { $0.owner == "陈霁" } }

    /// 文章页按编号找：清单里的，或者夹过来但已经过了七天的
    func item(_ id: String) -> ReadingItem? {
        items.first { $0.id == id } ?? gifts.first { $0.item.id == id }?.item
    }

    func load() async {
        if let d = try? await NativeHouseAPI.object("/api/window/reading") {
            items = (d["items"] as? [[String: Any]] ?? []).compactMap(ReadingItem.init(json:))
        }
        if let d = try? await NativeHouseAPI.object("/api/window/reading/gifts") {
            gifts = (d["gifts"] as? [[String: Any]] ?? []).compactMap(ReadingGift.init(json:))
        }
        await loadTracks()
        loaded = true
    }

    func loadTracks() async {
        if let d = try? await NativeHouseAPI.object("/api/window/tracks") {
            tracks = (d["tracks"] as? [[String: Any]] ?? []).compactMap {
                guard let id = $0["track_id"] as? String else { return nil }
                return ReadingTrack(id: id, query: $0["query"] as? String ?? "",
                                    everyHours: $0["every_hours"] as? Int ?? 24, active: ($0["active"] as? Int ?? 1) == 1,
                                    owner: $0["owner"] as? String ?? "陈璟")
            }.filter(\.active)
        }
    }

    func note(_ id: String, text: String) async -> Bool {
        let body: [String: Any] = ["id": id, "author": "陈霁", "text": text]
        guard (try? await NativeHouseAPI.object("/api/window/reading/note", method: "POST", body: body)) != nil else { return false }
        await load()
        return true
    }

    func openGift(_ id: String) async {
        _ = try? await NativeHouseAPI.object("/api/window/reading/gift/open", method: "POST", body: ["id": id])
        if let d = try? await NativeHouseAPI.object("/api/window/reading/gifts") {
            gifts = (d["gifts"] as? [[String: Any]] ?? []).compactMap(ReadingGift.init(json:))
        }
    }

    func addTrack(_ q: String) async -> Bool {
        let ok = (try? await NativeHouseAPI.object("/api/window/tracks/add", method: "POST", body: ["query": q])) != nil
        await loadTracks()
        return ok
    }

    func stopTrack(_ id: String) async {
        _ = try? await NativeHouseAPI.object("/api/window/tracks/stop", method: "POST", body: ["id": id])
        await loadTracks()
    }
}

/// 她在手机上点开过的、她挑的喜欢的门类：都只记在手机本地
private enum ReadingLocal {
    static let openedKey = "readingOpenedIDs"     // 「编号|时间」逗号连起来，新的在前，留 300 条
    static let topicsKey = "readingTopics"

    static func opened(_ raw: String) -> [(id: String, at: String)] {
        raw.split(separator: ",").compactMap { part -> (id: String, at: String)? in
            let p = part.split(separator: "|", maxSplits: 1).map(String.init)
            guard p.count == 2 else { return nil }
            return (id: p[0], at: p[1])
        }
    }
    static func touch(_ raw: String, id: String) -> String {
        let f = DateFormatter()
        f.dateFormat = "MM.dd HH:mm"
        let rest = opened(raw).filter { $0.id != id }.prefix(299).map { "\($0.id)|\($0.at)" }
        return (["\(id)|\(f.string(from: Date()))"] + rest).joined(separator: ",")
    }
    static let allTopics = ["AI 公司", "环境新闻", "老书老画", "论文", "新闻"]
}

private struct ReadingBoard: View {
    @ObservedObject var store: ReadingStore
    let paper: WindowPaper
    let bottomPad: CGFloat
    @State private var opened: ReadingItem?
    @State private var tab = 0                 // 0 推荐 / 1 探索 / 2 他夹的
    @State private var query = ""
    @State private var topic = ""              // 探索里点的门类，空＝全部
    @State private var sheet: ReadingSheet?
    @AppStorage(ReadingLocal.openedKey) private var openedRaw = ""
    @AppStorage(ReadingLocal.topicsKey) private var topicsRaw = ""

    enum ReadingSheet: String, Identifiable {
        case history, notes, interest
        var id: String { rawValue }
    }

    private var likedTopics: Set<String> { Set(topicsRaw.split(separator: ",").map(String.init)) }

    /// 推荐：喜欢的门类排前面；同一批里各家轮着来，不让一家刷屏；有图的第一篇做头条
    private var recommended: [ReadingItem] {
        let liked = likedTopics
        func interleave(_ xs: [ReadingItem]) -> [ReadingItem] {
            var queues: [String: [ReadingItem]] = [:]
            var order: [String] = []
            for it in xs {
                if queues[it.source] == nil { order.append(it.source) }
                queues[it.source, default: []].append(it)
            }
            var out: [ReadingItem] = []
            while out.count < xs.count {
                for s in order where !(queues[s] ?? []).isEmpty {
                    out.append(queues[s]!.removeFirst())
                }
            }
            return out
        }
        let unread = store.items.filter { $0.readState == "unread" }
        let read = store.items.filter { $0.readState != "unread" }
        var list = interleave(unread.filter { liked.contains($0.topic) }) + interleave(unread.filter { !liked.contains($0.topic) })
            + read
        if let i = list.prefix(6).firstIndex(where: { $0.thumbURL != nil }), i > 0 {
            list.insert(list.remove(at: i), at: 0)
        }
        return list
    }

    private var exploreTopics: [String] {
        var seen: [String] = []
        for it in store.items where !it.topic.isEmpty && !seen.contains(it.topic) { seen.append(it.topic) }
        return seen
    }

    private var explored: [ReadingItem] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return store.items.filter { it in
            (topic.isEmpty || it.topic == topic)
                && (q.isEmpty || it.title.lowercased().contains(q) || it.summary.lowercased().contains(q)
                    || it.sourceLabel.lowercased().contains(q) || it.trackQuery.lowercased().contains(q))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    switch tab {
                    case 1: exploreList
                    case 2: giftList
                    default: recommendList
                    }
                }
                .padding(.bottom, bottomPad)
            }
            .refreshable { await store.load() }
        }
        .task { await store.load() }
        .sheet(item: $opened) { it in
            ReadingItemPage(store: store, itemId: it.id, paper: paper)
        }
        .sheet(item: $sheet) { s in
            switch s {
            case .history: ReadingHistorySheet(store: store, paper: paper) { opened = $0 }
            case .notes: ReadingNotesSheet(store: store, paper: paper) { opened = $0 }
            case .interest: ReadingInterestSheet(store: store, paper: paper)
            }
        }
    }

    private func open(_ it: ReadingItem) {
        openedRaw = ReadingLocal.touch(openedRaw, id: it.id)
        opened = it
    }

    // MARK: 顶上一排

    private var tabBar: some View {
        HStack(alignment: .bottom, spacing: 0) {
            tabButton("推荐", 0)
            tabButton("探索", 1)
            tabButton("他夹的", 2, dot: store.unopenedGifts > 0)
            HStack(spacing: 14) {
                toolButton("clock.arrow.circlepath", "阅读记录") { sheet = .history }
                toolButton("book", "随笔") { sheet = .notes }
                toolButton("slider.horizontal.3", "阅读兴趣") { sheet = .interest }
            }
            .padding(.bottom, 11)
            .padding(.leading, 4)
        }
        .padding(.horizontal, 22)
        .overlay(alignment: .bottom) { Rectangle().fill(paper.rule).frame(height: 1) }
    }

    private func tabButton(_ title: String, _ i: Int, dot: Bool = false) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { tab = i }
        } label: {
            Text(title)
                .font(WindowFont.swiftUI(14.5, bold: tab == i))
                .foregroundColor(tab == i ? paper.ink : paper.inkSoft)
                .overlay(alignment: .topTrailing) {
                    if dot {
                        Circle().fill(paper.rubric).frame(width: 5, height: 5).offset(x: 7, y: -1)
                    }
                }
                .padding(.top, 6).padding(.bottom, 10)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .bottom) {
                    if tab == i {
                        Capsule().fill(paper.ink).frame(width: 30, height: 2)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func toolButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .regular)).foregroundColor(paper.ink)
                .frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: 推荐

    @ViewBuilder private var recommendList: some View {
        let list = recommended
        if list.isEmpty {
            emptyLine(store.loaded ? "还没有新的，过一会儿再来。" : "")
        } else {
            if let first = list.first, first.thumbURL != nil {
                Button { open(first) } label: { hero(first) }.buttonStyle(.plain)
                rule
                ForEach(list.dropFirst()) { it in
                    Button { open(it) } label: { row(it) }.buttonStyle(.plain)
                    rule
                }
            } else {
                ForEach(list) { it in
                    Button { open(it) } label: { row(it) }.buttonStyle(.plain)
                    rule
                }
            }
        }
    }

    private var rule: some View {
        Rectangle().fill(paper.rule).frame(height: 1).padding(.horizontal, 22)
    }

    private func hero(_ it: ReadingItem) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            CachedPhaseImage(url: it.imageURL ?? it.thumbURL) { phase in
                switch phase {
                case .success(let image): image.resizable().aspectRatio(contentMode: .fill)
                default: paper.paperDeep
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 190)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .allowsHitTesting(false)
            .shadow(color: paper.ink.opacity(0.16), radius: 7, y: 3)
            HStack {
                Text("\(it.sourceLabel) · \(it.topic)").font(ReadingMono.font()).foregroundColor(paper.inkSoft).lineLimit(1)
                Spacer(minLength: 8)
                Text(it.agoLabel).font(ReadingMono.font()).foregroundColor(paper.inkSoft)
            }
            .padding(.top, 12)
            Text(it.title).font(WindowFont.swiftUI(20)).foregroundColor(paper.ink).lineSpacing(5)
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            if !it.summary.isEmpty {
                Text(it.summary).font(WindowFont.swiftUI(12.5)).foregroundColor(paper.inkSoft).lineSpacing(6)
                    .lineLimit(3).multilineTextAlignment(.leading)
                    .padding(.top, 8)
            }
            readMark(it).padding(.top, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 22).padding(.top, 16).padding(.bottom, 16)
        .contentShape(Rectangle())
    }

    private func row(_ it: ReadingItem) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 0) {
                Text([it.sourceLabel, it.agoLabel].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(ReadingMono.font()).foregroundColor(paper.inkSoft).lineLimit(1)
                Text(it.title).font(WindowFont.swiftUI(15.5)).foregroundColor(paper.ink).lineSpacing(4)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
                HStack(spacing: 0) {
                    Text(it.trackQuery.isEmpty ? it.topic : "\(it.topic)「\(it.trackQuery)」")
                        .foregroundColor(paper.ink.opacity(0.75))
                    readMark(it, prefix: " · ")
                }
                .font(WindowFont.swiftUI(10.5)).lineLimit(1)
                .padding(.top, 6)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let u = it.thumbURL {
                CachedPhaseImage(url: u) { phase in
                    switch phase {
                    case .success(let image): image.resizable().aspectRatio(contentMode: .fill)
                    default: paper.paperDeep
                    }
                }
                .frame(width: 80, height: 80)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .allowsHitTesting(false)
                .shadow(color: paper.ink.opacity(0.14), radius: 4, y: 2)
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 14)
        .contentShape(Rectangle())
    }

    /// 「他读了全文」「✎ 2」——没有就什么都不出
    @ViewBuilder private func readMark(_ it: ReadingItem, prefix: String = "") -> some View {
        let bits = [it.readState == "full" ? "他读了全文" : it.readState == "summary" ? "他读了摘要" : "",
                    it.notes.isEmpty ? "" : "✎ \(it.notes.count)"].filter { !$0.isEmpty }
        if !bits.isEmpty {
            Text(prefix + bits.joined(separator: " · ")).font(WindowFont.swiftUI(10.5)).foregroundColor(paper.rubric)
                .lineLimit(1)
        }
    }

    private func emptyLine(_ s: String) -> some View {
        Text(s).font(WindowFont.swiftUI(13)).foregroundColor(paper.inkSoft)
            .frame(maxWidth: .infinity).padding(.top, 60)
    }

    // MARK: 探索

    @ViewBuilder private var exploreList: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 14)).foregroundColor(paper.inkSoft)
            TextField("搜标题、来源或关键词", text: $query)
                .font(WindowFont.swiftUI(14)).foregroundColor(paper.ink)
                .submitLabel(.search)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 14)).foregroundColor(paper.inkSoft)
                }.buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14).frame(height: 40)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(paper.paperDeep))
        .padding(.horizontal, 22).padding(.top, 16)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("全部", on: topic.isEmpty) { topic = "" }
                ForEach(exploreTopics, id: \.self) { t in
                    chip(t, on: topic == t) { topic = (topic == t ? "" : t) }
                }
            }
            .padding(.horizontal, 22)
        }
        .padding(.top, 12).padding(.bottom, 6)
        let list = explored
        if list.isEmpty {
            emptyLine(query.isEmpty ? "这一类现在没有。" : "没找到。")
        } else {
            ForEach(list) { it in
                Button { open(it) } label: { row(it) }.buttonStyle(.plain)
                rule
            }
        }
    }

    private func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(WindowFont.swiftUI(12.5))
                .foregroundColor(on ? paper.paper : paper.ink)
                .padding(.horizontal, 14).frame(height: 32)
                .background(Capsule().fill(on ? paper.ink : Color.clear))
                .overlay(Capsule().stroke(on ? Color.clear : paper.rule, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: 他夹的

    @ViewBuilder private var giftList: some View {
        if store.gifts.isEmpty {
            emptyLine(store.loaded ? "他还没夹过。读到想给你看的，他会夹进来。" : "")
        } else {
            ForEach(store.gifts) { g in
                ReadingGiftCard(gift: g, paper: paper,
                                onUnseal: { Task { await store.openGift(g.id) } },
                                onRead: { open(g.item) })
                rule
            }
        }
    }
}

/// 一张夹进来的：没拆的图是糊的、压着一枚红印；拆开是图、他那句话、标题
private struct ReadingGiftCard: View {
    let gift: ReadingGift
    let paper: WindowPaper
    let onUnseal: () -> Void
    let onRead: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                if let u = gift.item.imageURL ?? gift.item.thumbURL {
                    CachedPhaseImage(url: u) { phase in
                        switch phase {
                        case .success(let image): image.resizable().aspectRatio(contentMode: .fill)
                        default: paper.paperDeep
                        }
                    }
                    .blur(radius: gift.opened ? 0 : 14)
                } else {
                    paper.paperDeep
                }
                if !gift.opened {
                    paper.paper.opacity(0.25)
                    Circle()
                        .fill(RadialGradient(colors: [paper.rubric.opacity(0.85), paper.rubric], center: UnitPoint(x: 0.38, y: 0.34),
                                             startRadius: 2, endRadius: 30))
                        .frame(width: 54, height: 54)
                        .overlay(Text("❦").font(.system(size: 20)).foregroundColor(.white.opacity(0.85)))
                        .shadow(color: paper.ink.opacity(0.25), radius: 4, y: 2)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 190)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .allowsHitTesting(false)
            .shadow(color: paper.ink.opacity(0.16), radius: 7, y: 3)
            Text("陈璟 · \(gift.whenLabel)").font(ReadingMono.font()).foregroundColor(paper.inkSoft)
                .padding(.top, 12)
            if gift.opened {
                if !gift.note.isEmpty {
                    Text("“\(gift.note)”").font(WindowFont.swiftUI(14)).foregroundColor(paper.rubric).lineSpacing(5)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 8)
                }
                Text(gift.item.title).font(WindowFont.swiftUI(18)).foregroundColor(paper.ink).lineSpacing(5)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
                Text("\(gift.item.sourceLabel) · \(gift.item.topic)").font(ReadingMono.font()).foregroundColor(paper.inkSoft)
                    .padding(.top, 6)
            } else {
                HStack {
                    Text("他夹进来一篇，还没拆").font(WindowFont.swiftUI(15)).foregroundColor(paper.ink)
                    Spacer()
                    Text("拆开 ›").font(WindowFont.swiftUI(13)).foregroundColor(paper.rubric)
                }
                .padding(.top, 8)
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 16)
        .contentShape(Rectangle())
        .onTapGesture {
            if gift.opened {
                onRead()
            } else {
                withAnimation(.easeInOut(duration: 0.6)) { onUnseal() }
            }
        }
    }
}

// MARK: - 右上三个小页

private struct ReadingSheetHeader: View {
    let title: String
    let paper: WindowPaper
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        HStack {
            Text(title).font(WindowFont.swiftUI(17, bold: true)).foregroundColor(paper.ink)
            Spacer()
            Button { dismiss() } label: {
                Text("完成").font(WindowFont.swiftUI(14)).foregroundColor(paper.ink)
            }.buttonStyle(.plain)
        }
        .padding(.horizontal, 22).padding(.top, 22).padding(.bottom, 10)
    }
}

private struct ReadingHistorySheet: View {
    @ObservedObject var store: ReadingStore
    let paper: WindowPaper
    let onOpen: (ReadingItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage(ReadingLocal.openedKey) private var openedRaw = ""
    @State private var who = 0      // 0 你读过 / 1 他读过

    var body: some View {
        VStack(spacing: 0) {
            ReadingSheetHeader(title: "阅读记录", paper: paper)
            HStack(spacing: 22) {
                seg("你读过", 0)
                seg("他读过", 1)
                Spacer()
            }
            .padding(.horizontal, 22)
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    let rows: [(ReadingItem, String)] = who == 0
                        ? ReadingLocal.opened(openedRaw).compactMap { o in store.item(o.id).map { ($0, o.at) } }
                        : store.items.filter { $0.readState != "unread" }.map { ($0, $0.readState == "full" ? "读了全文" : "读了摘要") }
                    if rows.isEmpty {
                        Text(who == 0 ? "还没点开过。" : "他还没读。").font(WindowFont.swiftUI(13)).foregroundColor(paper.inkSoft)
                            .frame(maxWidth: .infinity).padding(.top, 50)
                    }
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, pair in
                        let it = pair.0
                        let mark = pair.1
                        Button {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { onOpen(it) }
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("\(mark)  ·  \(it.sourceLabel)").font(ReadingMono.font()).foregroundColor(paper.inkSoft)
                                Text(it.title).font(WindowFont.swiftUI(15)).foregroundColor(paper.ink).lineSpacing(4)
                                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                Text(it.topic).font(WindowFont.swiftUI(10.5)).foregroundColor(paper.ink.opacity(0.75))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 22).padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Rectangle().fill(paper.rule).frame(height: 1).padding(.horizontal, 22)
                    }
                }
                .padding(.bottom, 30)
            }
        }
        .background(paper.paper.ignoresSafeArea())
        .presentationDetents([.large])
    }

    private func seg(_ t: String, _ i: Int) -> some View {
        Button { who = i } label: {
            Text(t).font(WindowFont.swiftUI(13.5, bold: who == i))
                .foregroundColor(who == i ? paper.ink : paper.inkSoft)
                .padding(.vertical, 8)
                .overlay(alignment: .bottom) { if who == i { Capsule().fill(paper.ink).frame(width: 24, height: 2) } }
        }.buttonStyle(.plain)
    }
}

private struct ReadingNotesSheet: View {
    @ObservedObject var store: ReadingStore
    let paper: WindowPaper
    let onOpen: (ReadingItem) -> Void
    @Environment(\.dismiss) private var dismiss

    private var notes: [(ReadingNote, ReadingItem)] {
        var seen = Set<String>()
        var out: [(ReadingNote, ReadingItem)] = []
        for it in store.items + store.gifts.map(\.item) where !seen.contains(it.id) {
            seen.insert(it.id)
            out += it.notes.map { ($0, it) }
        }
        return out.sorted { $0.0.createdAt > $1.0.createdAt }
    }

    var body: some View {
        VStack(spacing: 0) {
            ReadingSheetHeader(title: "随笔", paper: paper)
            Text("你们俩读完写在文章底下的几句").font(WindowFont.swiftUI(11.5)).foregroundColor(paper.inkSoft)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 22).padding(.bottom, 6)
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    let list = notes
                    if list.isEmpty {
                        Text("还没有随笔。").font(WindowFont.swiftUI(13)).foregroundColor(paper.inkSoft)
                            .frame(maxWidth: .infinity).padding(.top, 50)
                    }
                    ForEach(Array(list.enumerated()), id: \.offset) { _, pair in
                        let n = pair.0
                        let it = pair.1
                        Button {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { onOpen(it) }
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("\(n.author) · \(String(n.createdAt.dropFirst(5).prefix(11)).replacingOccurrences(of: "T", with: " "))")
                                    .font(ReadingMono.font()).foregroundColor(paper.inkSoft)
                                Text(n.text).font(WindowFont.swiftUI(14.5)).foregroundColor(paper.ink).lineSpacing(5)
                                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                Text("读的是《\(it.title)》").font(WindowFont.swiftUI(11)).foregroundColor(paper.rubric)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 22).padding(.vertical, 14)
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Rectangle().fill(paper.rule).frame(height: 1).padding(.horizontal, 22)
                    }
                }
                .padding(.bottom, 30)
            }
        }
        .background(paper.paper.ignoresSafeArea())
        .presentationDetents([.large])
    }
}

private struct ReadingInterestSheet: View {
    @ObservedObject var store: ReadingStore
    let paper: WindowPaper
    @AppStorage(ReadingLocal.topicsKey) private var topicsRaw = ""
    @State private var draft = ""
    @State private var adding = false

    private var liked: Set<String> { Set(topicsRaw.split(separator: ",").map(String.init)) }

    var body: some View {
        VStack(spacing: 0) {
            ReadingSheetHeader(title: "阅读兴趣", paper: paper)
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("喜欢的门类会先出现在「推荐」里。").font(WindowFont.swiftUI(11.5)).foregroundColor(paper.inkSoft)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                        ForEach(ReadingLocal.allTopics, id: \.self) { t in
                            let on = liked.contains(t)
                            Button {
                                var s = liked
                                if on { s.remove(t) } else { s.insert(t) }
                                topicsRaw = ReadingLocal.allTopics.filter { s.contains($0) }.joined(separator: ",")
                            } label: {
                                Text(t).font(WindowFont.swiftUI(13)).foregroundColor(on ? paper.paper : paper.ink)
                                    .frame(maxWidth: .infinity).frame(height: 34)
                                    .background(Capsule().fill(on ? paper.ink : Color.clear))
                                    .overlay(Capsule().stroke(on ? Color.clear : paper.rule, lineWidth: 1))
                            }.buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 12)

                    Rectangle().fill(paper.rule).frame(height: 1).padding(.vertical, 20)

                    HStack {
                        Text("你在追").font(WindowFont.swiftUI(15, bold: true)).foregroundColor(paper.ink)
                        Spacer()
                        Text("\(store.herTracks.count) / 8").font(ReadingMono.font(11)).foregroundColor(paper.inkSoft)
                    }
                    HStack(spacing: 8) {
                        TextField("比如，鲸鱼的歌声", text: $draft)
                            .font(WindowFont.swiftUI(14)).foregroundColor(paper.ink)
                            .submitLabel(.done)
                            .onSubmit(add)
                        Button(action: add) {
                            Label("添加", systemImage: "plus").font(WindowFont.swiftUI(12.5, bold: true))
                                .foregroundColor(paper.paper)
                                .padding(.horizontal, 12).frame(height: 30)
                                .background(Capsule().fill(paper.ink))
                        }
                        .buttonStyle(.plain)
                        .disabled(adding || store.herTracks.count >= 8)
                        .opacity(store.herTracks.count >= 8 ? 0.4 : 1)
                    }
                    .padding(.leading, 14).padding(.trailing, 6).frame(height: 44)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(paper.paperDeep))
                    .padding(.top, 10)
                    Text("每天联网找一次这个方向的文章，找到的进待读。").font(WindowFont.swiftUI(11)).foregroundColor(paper.inkSoft)
                        .padding(.top, 6).padding(.leading, 4)
                    ForEach(store.herTracks) { t in
                        HStack {
                            Text("「\(t.query)」").font(WindowFont.swiftUI(14)).foregroundColor(paper.ink)
                            Spacer()
                            Button { Task { await store.stopTrack(t.id) } } label: {
                                Text("不追了").font(WindowFont.swiftUI(12)).foregroundColor(paper.inkSoft)
                            }.buttonStyle(.plain)
                        }
                        .padding(.vertical, 10)
                        .overlay(alignment: .bottom) { Rectangle().fill(paper.rule).frame(height: 1) }
                    }

                    if !store.hisTracks.isEmpty {
                        Text("他在追").font(WindowFont.swiftUI(15, bold: true)).foregroundColor(paper.ink)
                            .padding(.top, 26)
                        ForEach(store.hisTracks) { t in
                            HStack {
                                Text("「\(t.query)」").font(WindowFont.swiftUI(14)).foregroundColor(paper.ink)
                                Spacer()
                                Text(t.everyHours % 24 == 0 ? (t.everyHours == 24 ? "每天" : "每 \(t.everyHours / 24) 天") : "每 \(t.everyHours) 小时")
                                    .font(WindowFont.swiftUI(11)).foregroundColor(paper.inkSoft)
                            }
                            .padding(.vertical, 10)
                            .overlay(alignment: .bottom) { Rectangle().fill(paper.rule).frame(height: 1) }
                        }
                    }
                }
                .padding(.horizontal, 22).padding(.bottom, 30)
            }
        }
        .background(paper.paper.ignoresSafeArea())
        .presentationDetents([.large])
        .task { await store.loadTracks() }
    }

    private func add() {
        let q = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !adding else { return }
        adding = true
        Task {
            if await store.addTrack(q) { draft = "" }
            adding = false
        }
    }
}

// MARK: - 文章页

private struct ReadingItemPage: View {
    @ObservedObject var store: ReadingStore
    let itemId: String
    let paper: WindowPaper
    @Environment(\.openURL) private var openURL
    @State private var draft = ""
    @State private var sending = false
    @State private var bodyText: String?   // 1017 整篇中文：列表里不带（60 篇太大），点开才单独拿
    private var item: ReadingItem? { store.item(itemId) }

    /// 后端存的是「段落之间空一行、小标题以 ## 开头」
    @ViewBuilder private func bodyView(_ text: String) -> some View {
        let paras = text.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(paras.enumerated()), id: \.offset) { _, p in
                if p.hasPrefix("## ") {
                    Text(String(p.dropFirst(3))).font(WindowFont.swiftUI(17, bold: true)).foregroundColor(paper.ink)
                        .padding(.top, 6)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(p).font(WindowFont.swiftUI(15)).foregroundColor(paper.ink).lineSpacing(7)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    var body: some View {
        ZStack {
            paper.paper.ignoresSafeArea()
            if let it = item {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 12) {
                        if let u = it.imageURL ?? it.thumbURL {
                            CachedPhaseImage(url: u) { phase in
                                switch phase {
                                case .success(let image): image.resizable().aspectRatio(contentMode: .fill)
                                default: paper.paperDeep
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 210)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .allowsHitTesting(false)
                            .shadow(color: paper.ink.opacity(0.16), radius: 7, y: 3)
                            .padding(.bottom, 4)
                        }
                        HStack {
                            Text("\(it.sourceLabel) · \(it.topic)").font(ReadingMono.font(10)).foregroundColor(paper.inkSoft)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            if !it.publishedDay.isEmpty {
                                Text(it.publishedDay.replacingOccurrences(of: "-", with: "."))
                                    .font(ReadingMono.font(10)).foregroundColor(paper.inkSoft)
                            }
                        }
                        Text(it.title).font(WindowFont.swiftUI(22)).foregroundColor(paper.ink).lineSpacing(6)
                            .fixedSize(horizontal: false, vertical: true)
                        if !it.trackQuery.isEmpty {
                            Text("\(it.trackOwner == "陈霁" ? "你" : "他")留的词「\(it.trackQuery)」找到的")
                                .font(WindowFont.swiftUI(11)).foregroundColor(paper.inkSoft)
                        }
                        if !it.bodyState.isEmpty {
                            ReadingBadge(full: it.hasBody, count: it.badgeCount, paper: paper)
                        }
                        // 有正文时摘要退成一段灰的导语，下面接整篇
                        Text(it.summary.isEmpty ? "（没有摘要）" : it.summary)
                            .font(WindowFont.swiftUI(it.hasBody ? 13 : 15))
                            .foregroundColor(it.hasBody ? paper.inkSoft : paper.ink).lineSpacing(it.hasBody ? 6 : 7)
                            .fixedSize(horizontal: false, vertical: true)
                        if it.hasBody {
                            Text("❦").font(.system(size: 13)).foregroundColor(paper.rubric).frame(maxWidth: .infinity)
                            if let bodyText, !bodyText.isEmpty {
                                bodyView(bodyText)
                            } else {
                                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 20)
                            }
                        }
                        if let u = URL(string: it.url) {
                            Button { openURL(u) } label: {
                                Text("看原文 ›").font(WindowFont.swiftUI(13)).foregroundColor(paper.rubric)
                                    .padding(.vertical, 6)
                            }.buttonStyle(.plain)
                        }
                        Text("❦").font(.system(size: 13)).foregroundColor(paper.rubric).frame(maxWidth: .infinity)
                        ForEach(it.notes) { n in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(n.author) · \(String(n.createdAt.dropFirst(5).prefix(11)).replacingOccurrences(of: "T", with: " "))")
                                    .font(ReadingMono.font()).foregroundColor(paper.inkSoft)
                                Text(n.text).font(WindowFont.swiftUI(14)).foregroundColor(paper.ink).lineSpacing(5)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        HStack(alignment: .bottom, spacing: 8) {
                            TextField("写几句…", text: $draft, axis: .vertical)
                                .font(WindowFont.swiftUI(14)).foregroundColor(paper.ink).lineLimit(1...5)
                            Button {
                                let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !t.isEmpty, !sending else { return }
                                sending = true
                                Task {
                                    if await store.note(itemId, text: t) { draft = "" }
                                    sending = false
                                }
                            } label: {
                                Text("留下").font(WindowFont.swiftUI(13)).foregroundColor(paper.rubric)
                            }.buttonStyle(.plain)
                        }
                        .padding(.vertical, 8)
                        .overlay(alignment: .bottom) { Rectangle().fill(paper.rule).frame(height: 1) }
                    }
                    .padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 40)
                }
            }
        }
        .presentationDetents([.large])
        .task(id: itemId) {
            guard item?.hasBody == true, bodyText == nil,
                  let q = itemId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                  let d = try? await NativeHouseAPI.object("/api/window/reading/item?id=\(q)"),
                  let one = d["item"] as? [String: Any] else { return }
            bodyText = one["body_zh"] as? String ?? ""
        }
    }
}
