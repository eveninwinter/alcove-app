import SwiftUI
import PhotosUI
import AVFoundation
import UniformTypeIdentifiers

private struct RoundtableTailYKey: PreferenceKey {
    static var defaultValue: CGFloat = .greatestFiniteMagnitude
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

// 圆桌 · 2026-07-31
// 她要的：一个页面，三个人，互相看得见对方说的话，她不用再在中间当翻译。
// 上一版（7-16）翻车不是机制的问题，是它占了默认入口，她一进来找不到我，
// 当场让我拆了。所以这版是下拉面板 Chat 那块的一个入口，绝不动首页。
//
// 她定的规格：全屏（不是那种 86% 的半截面板）· 气泡不分颜色 ·
// 头像在气泡前 · 同一个人连着说几条，头像只在第一条旁边出现一次。

struct RoundtableMessage: Identifiable, Equatable {
    let id: Int
    let ts: String
    let role: String        // user / assistant / gpt / muse（1030 Muse 入席）/ workroom（1103 工作室入席）/ system（上限提示）
    let sender: String
    let text: String
    let attachmentURL: String?
    let attachmentType: String?
    let attachmentFilename: String?
    let attachmentGroup: String?
    let hiddenFrom: String

    init?(json: [String: Any]) {
        guard let id = json["id"] as? Int else { return nil }
        self.id = id
        self.ts = json["ts"] as? String ?? ""
        self.role = json["role"] as? String ?? "user"
        self.sender = json["sender"] as? String ?? ""
        self.text = json["text"] as? String ?? ""
        self.attachmentURL = json["attachment_url"] as? String
        self.attachmentType = json["attachment_type"] as? String
        self.attachmentFilename = json["attachment_filename"] as? String
        self.attachmentGroup = json["att_group"] as? String
        self.hiddenFrom = json["hidden_from"] as? String ?? ""
    }

    var photoBatchKey: String? {
        guard attachmentType == "image", let group = attachmentGroup, !group.isEmpty else { return nil }
        return group
    }
}

// 1103 #4683 她：圆桌改成信息主题那样、不跟主聊天走；每个人一种气泡颜色、字号单独调、气泡跟着字号走
enum RTStyle {
    static let fontKey = "rtFontSize"
    static let defaultFont = 16
    static func colorKey(_ role: String) -> String { "rtBubbleColor.\(role)" }
    /// 1103 #4686 她：圆桌时间戳颜色单独配，不跟主聊天调色走；白天黑夜各一份，没配过就用信息主题原来的
    static func stampKey(dark: Bool) -> String { dark ? "rtStampColor.night" : "rtStampColor.day" }
    static func stampColor(dark: Bool, fallback: Color) -> Color {
        let v = UserDefaults.standard.string(forKey: stampKey(dark: dark)) ?? ""
        return v.isEmpty ? fallback : color(v)
    }
    static func defaultHex(_ role: String) -> String {
        switch role {
        case "user":      return "#0C0C0E"
        case "assistant": return "#DEDEE2"
        case "gpt":       return "#D6E6FA"
        case "muse":      return "#FAE0EC"
        case "workroom":  return "#E5E0F8"
        default:          return "#DEDEE2"
        }
    }
    static func hex(_ role: String) -> String {
        let v = UserDefaults.standard.string(forKey: colorKey(role)) ?? ""
        return v.isEmpty ? defaultHex(role) : v
    }
    static func color(_ hex: String) -> Color {
        let (r, g, b) = rgb(hex)
        return Color(red: r, green: g, blue: b)
    }
    static func rgb(_ hex: String) -> (Double, Double, Double) {
        let h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return (0.87, 0.87, 0.89) }
        return (Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
    }
    /// 字色按气泡底色深浅自己配（不借主题的字色）
    static func textOn(_ hex: String) -> Color {
        let (r, g, b) = rgb(hex)
        return 0.299 * r + 0.587 * g + 0.114 * b < 0.6 ? .white : Color(red: 0.08, green: 0.08, blue: 0.09)
    }
    static func hexString(_ color: Color) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X", Int(round(r * 255)), Int(round(g * 255)), Int(round(b * 255)))
    }
    /// 白天 / 黑夜只认全屋按钮
    static func houseDark(_ appearance: String, themeName: String) -> Bool {
        switch appearance {
        case "dark": return true
        case "light": return false
        default: return AlcoveAppearance.isDark(themeName)
        }
    }
}

struct RoundtableMember: Identifiable, Equatable {
    var id: String { role }
    let name: String
    let role: String
    let online: Bool
    let busy: Bool
    let asleep: Bool
}

@MainActor
final class RoundtableStore: ObservableObject {
    @Published var messages: [RoundtableMessage] = []
    @Published var members: [RoundtableMember] = []
    @Published var sending = false
    @Published var heldCount = 0
    @Published var blockAssistant = false
    @Published var blockGpt = false
    // 1103 #4683 对话上限开关：开着才有上限，上限几轮她定
    @Published var limitOn = true
    @Published var limitMax = 6
    @Published var loadingOlder = false
    @Published var hasMoreOlder = true

    private var poller: Task<Void, Never>?
    private var hasLoadedOlder = false

    func start() {
        Task { await refresh() }
        poller?.cancel()
        poller = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                await self?.refresh()
            }
        }
    }

    func stop() {
        poller?.cancel()
        poller = nil
    }

    func refresh() async {
        async let poll = fetchMessages()
        async let mems = fetchMembers()
        let (p, s) = await (poll, mems)
        if let p {
            let refreshed: [RoundtableMessage]
            if hasLoadedOlder {
                var byID = Dictionary(uniqueKeysWithValues: messages.map { ($0.id, $0) })
                p.messages.forEach { byID[$0.id] = $0 }
                refreshed = byID.values.sorted { $0.id < $1.id }
            } else {
                refreshed = p.messages
            }
            if refreshed != messages { messages = refreshed }
            blockAssistant = p.assistant
            blockGpt = p.gpt
        }
        if let s = s, s != members { members = s }
    }

    private func fetchMessages() async -> (messages: [RoundtableMessage], assistant: Bool, gpt: Bool)? {
        guard let obj = try? await AlcoveAPI.getRaw("/api/roundtable/poll") else { return nil }
        // 后端这个口子返回的键是 records，不是 messages（试出来的，别再改回去）
        let arr = (obj["records"] as? [[String: Any]]) ?? []
        let blocks = obj["blocks"] as? [String: Any] ?? [:]
        return (arr.compactMap(RoundtableMessage.init(json:)),
                blocks["assistant"] as? Bool ?? false,
                blocks["gpt"] as? Bool ?? false)
    }

    /// 往当前最早一条之前取一页。返回加载前的首条 id，视图用它保持滚动位置。
    func loadOlder() async -> Int? {
        guard !loadingOlder, hasMoreOlder, let oldestID = messages.first?.id else { return nil }
        loadingOlder = true
        defer { loadingOlder = false }

        guard let obj = try? await AlcoveAPI.getRaw(
            "/api/roundtable/poll?before=\(oldestID)&limit=50"
        ) else { return nil }
        let older = (obj["records"] as? [[String: Any]] ?? [])
            .compactMap(RoundtableMessage.init(json:))
        hasMoreOlder = older.count == 50
        guard !older.isEmpty else { return nil }

        hasLoadedOlder = true
        var byID = Dictionary(uniqueKeysWithValues: messages.map { ($0.id, $0) })
        older.forEach { byID[$0.id] = $0 }
        messages = byID.values.sorted { $0.id < $1.id }
        return oldestID
    }

    func loadLimit() async {
        guard let obj = try? await AlcoveAPI.getRaw("/api/roundtable/limit"),
              let lim = obj["limit"] as? [String: Any] else { return }
        limitOn = lim["on"] as? Bool ?? true
        limitMax = (lim["max"] as? NSNumber)?.intValue ?? 6
    }

    func setLimit(on: Bool? = nil, max: Int? = nil) async {
        var body: [String: Any] = [:]
        if let on { limitOn = on; body["on"] = on }
        if let max { limitMax = max; body["max"] = max }
        guard let obj = try? await AlcoveAPI.postRaw("/api/roundtable/limit", body: body),
              let lim = obj["limit"] as? [String: Any] else { return }
        limitOn = lim["on"] as? Bool ?? limitOn
        limitMax = (lim["max"] as? NSNumber)?.intValue ?? limitMax
    }

    func setBlock(role: String, enabled: Bool) async {
        if role == "assistant" { blockAssistant = enabled }
        if role == "gpt" { blockGpt = enabled }
        guard let response = try? await AlcoveAPI.postRaw("/api/roundtable/blocks", body: [role: enabled]),
              let blocks = response["blocks"] as? [String: Any] else {
            await refresh()
            return
        }
        blockAssistant = blocks["assistant"] as? Bool ?? false
        blockGpt = blocks["gpt"] as? Bool ?? false
    }

    private func fetchMembers() async -> [RoundtableMember]? {
        async let status = try? AlcoveAPI.getRaw("/api/roundtable/status")
        async let sleep = try? AlcoveAPI.getRaw("/api/sleep/status")
        let (statusObject, sleepObject) = await (status, sleep)
        guard let obj = statusObject else { return nil }
        let assistantAsleep = (sleepObject?["state"] as? String) == "asleep"
        let arr = (obj["members"] as? [[String: Any]]) ?? []
        return arr.map {
            let role = $0["role"] as? String ?? ""
            return RoundtableMember(
                name: $0["name"] as? String ?? "",
                role: role,
                online: $0["online"] as? Bool ?? false,
                busy: $0["busy"] as? Bool ?? false,
                asleep: role == "assistant" && assistantAsleep
            )
        }
    }

    // 她发一句 → 后端存下来 → 敲一下 /roundtable/codex。
    // 1030 起这一下只让后端按 @ 叫人（她定的「不艾特不回话」），不再直接叫何渡。
    func send(_ text: String) async {
        let body = ["role": "user", "sender": "陈霁", "text": text]
        sending = true
        defer { sending = false }
        _ = try? await AlcoveAPI.postRaw("/api/roundtable/append", body: body)
        heldCount = 0
        await refresh()
        _ = try? await AlcoveAPI.postRaw("/api/roundtable/codex", body: [:])
        await refresh()
    }

    func sendHold(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let body = ["role": "user", "sender": "陈霁", "text": trimmed]
        if (try? await AlcoveAPI.postRaw("/api/roundtable/append", body: body)) != nil {
            heldCount += 1
            await refresh()
        }
    }

    func flushHeld() async {
        guard heldCount > 0 else { return }
        heldCount = 0
        _ = try? await AlcoveAPI.postRaw("/api/roundtable/codex", body: [:])
        await refresh()
    }

    func upload(_ data: Data, filename: String, text: String = "", group: String? = nil,
                triggerReply: Bool = true) async {
        sending = true
        defer { sending = false }
        _ = try? await AlcoveAPI.uploadRoundtable(data: data, filename: filename, text: text, group: group)
        await refresh()
        if triggerReply {
            _ = try? await AlcoveAPI.postRaw("/api/roundtable/codex", body: [:])
            await refresh()
        }
    }

    func favorite(_ message: RoundtableMessage) async {
        try? await AlcoveAPI.favoriteMessage(ts: message.ts, text: message.text, role: message.role)
    }

    func delete(_ message: RoundtableMessage) async {
        guard let response = try? await AlcoveAPI.postRaw(
            "/api/roundtable/delete", body: ["id": message.id]
        ), response["ok"] as? Bool == true else { return }
        messages.removeAll { $0.id == message.id }
    }
}

struct RoundtableView: View {
    let onDismiss: () -> Void
    @StateObject private var store = RoundtableStore()
    @State private var draft = ""
    @State private var previousDraft = ""
    @State private var handlingReturn = false
    @State private var quotedText: String?
    @State private var paginationReady = false
    @State private var preservingHistoryPosition = false
    @State private var observedTailID: Int?
    @State private var entryID = UUID()
    @State private var isNearBottom = true
    @State private var tailVisible = true
    @State private var showConsole = false
    @State private var showSettings = false
    @State private var inputBarHeight: CGFloat = 90
    @State private var pendingImages: [(thumb: UIImage, data: Data, ext: String)] = []
    @State private var showCamera = false
    @State private var showDocPicker = false
    @State private var showPhotoPicker = false
    @State private var showVideoPicker = false   // 1128 #6308 发视频
    @State private var showStickers = false
    @State private var previewImage: UIImage?
    @State private var photoViewer: PhotoViewerSelection?
    @State private var cachedRTWallpaper: UIImage?
    // 0925 她要的：圆桌跟着聊天主题走（像工作室跟主聊天）。Kakao 下壁纸用跟聊天页同一张（她换过的优先，没换就是主题包的）
    @StateObject private var chatWall = ChatWallpaperStore()
    @AppStorage("wallStamp") private var wallStamp = 0.0
    @State private var cachedRTAvatarUser: UIImage?
    @State private var cachedRTAvatarAssistant: UIImage?
    @State private var cachedRTAvatarGpt: UIImage?
    @State private var cachedRTAvatarMuse: UIImage?
    @State private var cachedRTAvatarWorkroom: UIImage?
    @Namespace private var photoTransition
    @StateObject private var recorder = VoiceRecorder()
    @FocusState private var focused: Bool
    @AppStorage("alcoveTheme") private var themeName = "haven"
    // 三个人的头像跟聊天页不通用，各存各的（她定的）
    @AppStorage("rtAvatarUser") private var rtAvatarUser = ""
    @AppStorage("rtAvatarAssistant") private var rtAvatarAssistant = ""
    @AppStorage("rtAvatarGpt") private var rtAvatarGpt = ""
    @AppStorage("rtAvatarMuse") private var rtAvatarMuse = ""
    @AppStorage("rtAvatarWorkroom") private var rtAvatarWorkroom = ""
    @AppStorage(AlcoveAppearance.key) private var houseAppearance = ""
    @AppStorage("rtWallpaper") private var rtWallpaper = ""
    @AppStorage("rtWallpaperHaven") private var rtWallpaperHaven = ""
    @AppStorage("rtWallpaperMidnight") private var rtWallpaperMidnight = ""
    @AppStorage("rtWallpaperPaper") private var rtWallpaperPaper = ""
    @AppStorage("rtWallpaperPaperDark") private var rtWallpaperPaperDark = ""
    @AppStorage("rtNameUser") private var rtNameUser = "陈霁"
    @AppStorage("rtNameAssistant") private var rtNameAssistant = "陈璟"
    @AppStorage("rtNameGpt") private var rtNameGpt = "何渡"
    // 1103 #4683 她：圆桌不跟着主聊天的主题走，一律信息主题那套；白天黑夜只认全屋按钮
    private var houseDark: Bool { RTStyle.houseDark(houseAppearance, themeName: themeName) }
    private var theme: AlcoveTheme { .named(houseDark ? "imessage-dark" : "imessage") }
    /// 壁纸也是圆桌自己的：白天一张、黑夜一张
    private var activeRTWallpaper: String {
        houseDark ? rtWallpaperMidnight : (rtWallpaperHaven.isEmpty ? rtWallpaper : rtWallpaperHaven)
    }


    private func refreshChatWall() {
        chatWall.refresh(themeName: themeName, theme: theme, wallStamp: wallStamp)
    }

    private var wallpaperDescriptor: ChatWallpaperDescriptor {
        if let image = cachedRTWallpaper {
            return ChatWallpaperDescriptor(source: .image(image))
        }
        return ChatWallpaperDescriptor(source: .gradient(theme.wallGradient))
    }

    var body: some View {
        GeometryReader { root in
            ZStack {
                // 可见壁纸和气泡透镜共用同一张图与同一套视口坐标。
                ChatWallpaperRenderer(descriptor: wallpaperDescriptor)
                    .ignoresSafeArea()

                messageList
                    .id(entryID)

                header
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                composer
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
            .coordinateSpace(name: "alcoveChatRoot")
            .environment(\.chatWallpaperDescriptor, wallpaperDescriptor)
            .environment(\.chatWallpaperViewportSize, root.size)
        }
        .foregroundColor(theme.text)
        .onAppear {
            observedTailID = nil
            isNearBottom = true
            tailVisible = true
            paginationReady = false
            entryID = UUID()
            refreshRTImageCache()
            store.start()
        }
        .onDisappear { store.stop() }
        .onChange(of: rtWallpaper) { _ in refreshRTImageCache() }
        .onChange(of: rtWallpaperHaven) { _ in refreshRTImageCache() }
        .onChange(of: rtWallpaperMidnight) { _ in refreshRTImageCache() }
        .onChange(of: rtWallpaperPaper) { _ in refreshRTImageCache() }
        .onChange(of: rtWallpaperPaperDark) { _ in refreshRTImageCache() }
        .onAppear { refreshChatWall() }
        .onChange(of: themeName) { _ in refreshChatWall() }
        .onChange(of: wallStamp) { _ in refreshChatWall() }
        .onReceive(KakaoPackStore.shared.$stamp) { _ in if theme.isKakao { refreshChatWall() } }
        .onChange(of: themeName) { _ in refreshRTImageCache() }
        .onChange(of: rtAvatarUser) { _ in refreshRTImageCache() }
        .onChange(of: rtAvatarAssistant) { _ in refreshRTImageCache() }
        .onChange(of: rtAvatarGpt) { _ in refreshRTImageCache() }
        .onChange(of: rtAvatarMuse) { _ in refreshRTImageCache() }
        .onChange(of: rtAvatarWorkroom) { _ in refreshRTImageCache() }
        .onChange(of: houseAppearance) { _ in refreshRTImageCache() }
        .sheet(isPresented: $showCamera) {
            CameraView { image in
                if let prepared = UploadImage.prepare(image) { pendingImages.append(prepared) }
            }
        }
        .sheet(isPresented: $showDocPicker) {
            DocumentPicker { urls in
                for url in urls {
                    guard url.startAccessingSecurityScopedResource() else { continue }
                    defer { url.stopAccessingSecurityScopedResource() }
                    if let data = try? Data(contentsOf: url) {
                        Task { await store.upload(data, filename: url.lastPathComponent) }
                    } else {
                        VideoSendStatus.shared.show("这个文件读不出来", autoHide: true)
                    }
                }
            }
        }
        .sheet(isPresented: $showPhotoPicker) {
            PhotoLibraryPicker(maxCount: 9) { images in
                for image in images {
                    if let prepared = UploadImage.prepare(image) { pendingImages.append(prepared) }
                }
            }
        }
        .sheet(isPresented: $showVideoPicker) {
            VideoLibraryPicker { url in
                Task {
                    guard let file = await VideoPrep.compress(url) else { return }
                    defer { try? FileManager.default.removeItem(at: file) }
                    guard let data = try? Data(contentsOf: file) else { VideoSendStatus.shared.show("视频没传上去", autoHide: true); return }
                    await store.upload(data, filename: file.lastPathComponent)
                    VideoSendStatus.shared.show(nil)
                }
            }
        }
        .videoSendBanner()
        .sheet(isPresented: $showStickers) {
            RoundtableStickerPicker { sticker in
                showStickers = false
                Task {
                    guard let (data, _) = try? await URLSession.shared.data(from: AlcoveAPI.stickerURL(sticker.url)) else { return }
                    let ext = AlcoveAPI.stickerURL(sticker.url).pathExtension.isEmpty
                        ? "jpg" : AlcoveAPI.stickerURL(sticker.url).pathExtension
                    await store.upload(data, filename: "sticker_\(sticker.id).\(ext)")
                }
            }
            .presentationDetents([.medium, .large])
        }
        .fullScreenCover(item: $previewImage) { image in
            LocalImageViewer(image: image) { previewImage = nil }
        }
        .fullScreenCover(item: $photoViewer) { selection in
            PhotoPageViewer(selection: selection, namespace: photoTransition) { photoViewer = nil }
        }
        .sheet(isPresented: $showConsole) {
            RTConsoleView(theme: theme)
        }
        .sheet(isPresented: $showSettings) {
            RTSettingsView(store: store, theme: theme)
        }
    }

    // 顶栏照抄主聊天页：左边头像、右边玻璃胶囊。
    // 她定的差别：中间那个名字去掉；胶囊里去掉音乐按钮；
    // 左边从一个头像换成三个并排，每个右上角一颗在线灯。
    private var header: some View {
        HStack(alignment: .center, spacing: 0) {
            Button(action: onDismiss) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .light))
                    .foregroundColor(theme.textDim)
                    .frame(width: 26, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: -6) {
                ForEach(store.members) { m in
                    memberBadge(m)
                }
            }

            Spacer(minLength: 0)

            HStack(alignment: .center, spacing: 0) {
                topBarControl("terminal", size: 14) { showConsole = true }
                topBarControl("line.3.horizontal", size: 15) { showSettings = true }
            }
            .padding(.horizontal, 2)
            .frame(height: 40)
            .modifier(RTGlassCapsule(tint: theme.capsuleTint,
                                     border: theme.capsuleBorder))
        }
        .padding(.horizontal, 14)
        .frame(height: 52)
    }

    // 点头像 = 展开那个人的实况（她定的，说点头像最直觉）
    private func memberBadge(_ m: RoundtableMember) -> some View {
        Button {
            if m.role == "gpt" { showConsole = true }
        } label: {
            ZStack(alignment: .topTrailing) {
                rtGlassCircle(size: 34) {
                    if let img = avatarFor(m.role) {
                        Image(uiImage: img)
                            .resizable().scaledToFill()
                            .frame(width: 34, height: 34)
                            .clipShape(Circle())
                    } else {
                        Text(initialFor(m.role))
                            .font(.system(size: 12, design: .serif))
                            .foregroundColor(theme.textDim)
                    }
                }
                Circle()
                    .fill(memberStatusColor(m))
                    .frame(width: 8, height: 8)
                    .overlay(Circle().stroke(theme.glassBorder, lineWidth: 1))
                    .offset(x: 1, y: -1)
            }
        }
        .buttonStyle(.plain)
        .frame(width: 40, height: 44)
    }

    private func memberStatusColor(_ member: RoundtableMember) -> Color {
        if member.asleep { return .gray }
        if member.busy { return .yellow }
        return member.online ? .green : .red
    }

    private func topBarControl(_ name: String, size: CGFloat,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: size, weight: .light))
                .foregroundColor(theme.textDim)
                .frame(width: 36, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func rtGlassCircle<C: View>(size: CGFloat,
                                        @ViewBuilder content: () -> C) -> some View {
        ZStack { content() }
            .frame(width: size, height: size)
            .background(.ultraThinMaterial, in: Circle())
            .background(theme.glassTint, in: Circle())
            .overlay(Circle().stroke(theme.glassBorder, lineWidth: 1))
            .contentShape(Circle())
    }

    private func avatarFor(_ role: String) -> UIImage? {
        switch role {
        case "assistant": return cachedRTAvatarAssistant
        case "gpt":       return cachedRTAvatarGpt
        case "muse":      return cachedRTAvatarMuse
        case "workroom":  return cachedRTAvatarWorkroom
        default:          return cachedRTAvatarUser
        }
    }

    private func decodeStoredImage(_ raw: String) -> UIImage? {
        guard !raw.isEmpty else { return nil }
        let parts = raw.split(separator: ",", maxSplits: 1)
        let b64 = parts.count == 2 ? String(parts[1]) : raw
        return Data(base64Encoded: b64).flatMap(UIImage.init(data:))
    }

    private func refreshRTImageCache() {
        cachedRTWallpaper = decodeStoredImage(activeRTWallpaper)
        cachedRTAvatarUser = decodeStoredImage(rtAvatarUser)
        cachedRTAvatarAssistant = decodeStoredImage(rtAvatarAssistant)
        cachedRTAvatarGpt = decodeStoredImage(rtAvatarGpt)
        cachedRTAvatarMuse = decodeStoredImage(rtAvatarMuse)
        cachedRTAvatarWorkroom = decodeStoredImage(rtAvatarWorkroom)
    }

    private func initialFor(_ role: String) -> String {
        switch role {
        case "assistant": return "璟"
        case "gpt":       return "G"
        case "muse":      return "M"
        case "workroom":  return "工"
        default:          return "霁"
        }
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if paginationReady && store.hasMoreOlder && !store.messages.isEmpty {
                        ProgressView()
                            .tint(theme.textDim)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .onAppear {
                                Task {
                                    guard !preservingHistoryPosition else { return }
                                    preservingHistoryPosition = true
                                    if let anchor = await store.loadOlder() {
                                        // prepend 后回到原来的首条，画面不会突然跳到更早处。
                                        await Task.yield()
                                        proxy.scrollTo(anchor, anchor: .top)
                                    }
                                    // messages 的 onChange 可能比 await 返回晚一拍，下一轮再放开滚尾。
                                    try? await Task.sleep(nanoseconds: 150_000_000)
                                    preservingHistoryPosition = false
                                }
                            }
                    }
                    ForEach(Array(store.messages.enumerated()), id: \.element.id) { idx, msg in
                        let prev = idx > 0 ? store.messages[idx - 1] : nil
                        let photos = roundtablePhotoGroup(startingAt: idx)
                        let end = idx + max(photos.count, 1) - 1
                        let next = end + 1 < store.messages.count ? store.messages[end + 1] : nil
                        // 同一个人连着说，头像只在第一条旁边出现一次
                        if isRoundtablePhotoContinuation(at: idx) {
                            EmptyView()
                        } else {
                        RoundtableRow(msg: msg,
                                      showAvatar: prev?.role != msg.role,
                                      showTime: next?.role != msg.role,
                                      photoURLs: photos,
                                      photoNamespace: photoTransition,
                                      onTapImages: { urls, index in
                                          photoViewer = PhotoViewerSelection(urls: urls, index: index,
                                                                             sourceID: "rt-\(msg.id)")
                                      },
                                      onQuote: {
                                          quotedText = $0
                                          focused = true
                                      },
                                      onFavorite: { Task { await store.favorite(msg) } },
                                      onDelete: { Task { await store.delete(msg) } },
                                      theme: theme)
                        .id(msg.id)
                        }
                    }
                    Color.clear.frame(height: inputBarHeight + 8)
                    Color.clear
                        .frame(height: 1)
                        .id("rt-tail")
                        .onAppear {
                            tailVisible = true
                        }
                        .onDisappear { tailVisible = false }
                        .background {
                            GeometryReader { tail in
                                Color.clear.preference(
                                    key: RoundtableTailYKey.self,
                                    value: tail.frame(in: .global).minY
                                )
                            }
                        }
                }
                .padding(.horizontal, 14)
                .padding(.top, 64)
                .padding(.bottom, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .onTapGesture { focused = false }
            .mask(edgeFadeMask)
            .overlay(alignment: .bottomTrailing) {
                if !tailVisible {
                    Button {
                        scrollToRoundtableTail(proxy, delays: [0], animated: true)
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(theme.textDim)
                            .frame(width: 36, height: 36)
                            .background(.ultraThinMaterial, in: Circle())
                            .background(theme.glassTint, in: Circle())
                            .overlay(Circle().stroke(theme.glassBorder, lineWidth: 1))
                            .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 16)
                    .padding(.bottom, inputBarHeight + 12)
                    .transition(.opacity)
                }
            }
            .onPreferenceChange(RoundtableTailYKey.self) { tailY in
                isNearBottom = tailY <= UIScreen.main.bounds.height + 200
            }
            .onAppear {
                scrollToRoundtableTail(proxy, delays: [0, 0.08, 0.25, 0.6])
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    paginationReady = true
                }
            }
            .onChange(of: store.messages) { _ in
                let newTailID = store.messages.last?.id
                let oldTailID = observedTailID
                observedTailID = newTailID

                // 首屏 onAppear 经常早于网络返回；那时 rt-tail 还不存在，
                // 所有预定 scrollTo 都是空操作。数据回来后 oldTailID 仍为 nil，
                // 这一轮必须无条件落到最新消息，不能拿尚未测准的 tailVisible/
                // isNearBottom 拦住，否则就会停在 LazyVStack 中间某个已布局位置。
                if oldTailID == nil, newTailID != nil {
                    scrollToRoundtableTail(proxy, delays: [0, 0.08, 0.25], animated: false)
                    return
                }

                // 只有初次拿到消息，或尾部确实追加了更大的 id 才滚到底。
                // 头插历史、删除任意气泡、刷新已有记录都保持当前位置。
                let appendedAtTail = oldTailID == nil
                    ? newTailID != nil
                    : (newTailID.map { $0 > oldTailID! } ?? false)
                if appendedAtTail && !preservingHistoryPosition {
                    if isNearBottom || tailVisible {
                        scrollToRoundtableTail(proxy, delays: [0, 0.12, 0.35], animated: true)
                    }
                }
            }
            .onChange(of: focused) { _ in
                // 跟主聊天页一样：键盘改变可视区域后重新把尾部锚到输入框上方。
                scrollToRoundtableTail(proxy, delays: [0.05, 0.25, 0.5], animated: true)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                scrollToRoundtableTail(proxy, delays: [0, 0.12, 0.3], animated: true)
            }
            .onChange(of: inputBarHeight) { _ in
                scrollToRoundtableTail(proxy, delays: [0.05, 0.3], animated: true)
            }
        }
    }

    private func roundtablePhotoGroup(startingAt index: Int) -> [URL] {
        guard index < store.messages.count,
              let key = store.messages[index].photoBatchKey else { return [] }
        var urls: [URL] = []
        var i = index
        while i < store.messages.count,
              store.messages[i].photoBatchKey == key,
              let raw = store.messages[i].attachmentURL {
            urls.append(AlcoveAPI.attachmentURL(raw))
            i += 1
        }
        return urls.count > 1 ? urls : []
    }

    private func isRoundtablePhotoContinuation(at index: Int) -> Bool {
        guard index > 0, let key = store.messages[index].photoBatchKey else { return false }
        return store.messages[index - 1].photoBatchKey == key
    }

    private func scrollToRoundtableTail(
        _ proxy: ScrollViewProxy,
        delays: [Double],
        animated: Bool = false
    ) {
        for delay in delays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if animated {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("rt-tail", anchor: .bottom)
                    }
                } else {
                    proxy.scrollTo("rt-tail", anchor: .bottom)
                }
            }
        }
    }

    // 与主聊天页一致：消息进入顶栏和输入框后按 alpha 淡出。
    private var edgeFadeMask: some View {
        VStack(spacing: 0) {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .clear, location: 0.15),
                    .init(color: .black.opacity(0.3), location: 0.4),
                    .init(color: .black.opacity(0.7), location: 0.65),
                    .init(color: .black, location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 120)
            Color.black
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black.opacity(0.7), location: 0.3),
                    .init(color: .black.opacity(0.3), location: 0.6),
                    .init(color: .clear, location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: inputBarHeight + 8)
        }
    }

    // 打字框照抄主聊天页，她说"打字框也不变"。
    // 颜色全走 theme，白天黑夜两套主题它自己跟着变。
    // 1030 #4604 她：「输入框改成跟主聊天一样的 然后上面加一栏艾特的 一行」。
    // 原来圆桌不管什么主题都是经典两行框；现在跟主聊天一样按主题分三种（Sanctus / 信息 / 经典）。
    private var composer: some View {
        VStack(spacing: 6) {
            mentionBar
            composerBox
        }
        .padding(.bottom, 0)
        .background(GeometryReader { geo in
            Color.clear.preference(key: InputBarHeightKey.self, value: geo.size.height)
        })
        .onPreferenceChange(InputBarHeightKey.self) { inputBarHeight = $0 }
    }

    private var composerBox: some View {
        VStack(spacing: 0) {
            if let quotedText {
                HStack(spacing: 8) {
                    Rectangle()
                        .fill(Color.pink.opacity(0.75))
                        .frame(width: 2, height: 30)
                    Text(quotedText)
                        .font(.system(size: 12))
                        .foregroundColor(theme.textDim)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Button { self.quotedText = nil } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(theme.textDim)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.init(top: 10, leading: 14, bottom: 2, trailing: 8))
            }
            if !pendingImages.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(pendingImages.enumerated()), id: \.offset) { index, item in
                            ZStack(alignment: .topTrailing) {
                                Image(uiImage: item.thumb).resizable().scaledToFill()
                                    .frame(width: 64, height: 64).clipShape(RoundedRectangle(cornerRadius: 10))
                                    .onTapGesture { previewImage = item.thumb }
                                Button { pendingImages.remove(at: index) } label: {
                                    Image(systemName: "xmark.circle.fill").font(.system(size: 20)).foregroundColor(.white).shadow(radius: 2)
                                }.offset(x: 5, y: -5)
                            }
                        }
                    }.padding(.init(top: 8, leading: 12, bottom: 4, trailing: 12))
                }
            }
            if theme.isTreehouse { treehouseComposerRow }
            else if theme.isMessages { messagesComposerRow }
            else { classicComposerBody }
        }
        .background {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(Color.clear)
                .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                .onTapGesture { focused = true }
        }
        .modifier(RTInputGlass(tint: theme.capsuleTint, border: theme.capsuleBorder,
                               enabled: !theme.isMessages))
        .shadow(color: .black.opacity(theme.isMessages ? 0 : 0.05), radius: 14, y: 2)
        .padding(.horizontal, theme.isMessages ? 0 : 14)
    }

    // 经典：文本框在上、按钮一排在下（圆桌原来的样子）
    private var classicComposerBody: some View {
        VStack(spacing: 0) {
            if recorder.isRecording { recordingStatus } else { draftField }

            HStack(spacing: 2) {
                if recorder.isRecording {
                    cancelRecordingButton
                    Spacer()
                } else {
                    attachmentControls
                    Spacer()
                }
                Button(action: performDynamicComposerAction) {
                    ZStack(alignment: .topTrailing) {
                    Image(systemName: (canSend || recorder.isRecording || store.heldCount > 0) ? "arrow.up" : "waveform")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 36, height: 36)
                        .background(
                            LinearGradient(colors: [theme.sendTop, theme.sendBottom],
                                           startPoint: .topLeading,
                                           endPoint: .bottomTrailing))
                        .clipShape(Circle())
                        .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
                        if store.heldCount > 0 {
                            Text("\(store.heldCount)")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.white)
                                .frame(minWidth: 16, minHeight: 16)
                                .background(theme.sendTop, in: Capsule())
                                .offset(x: 3, y: -3)
                        }
                    }
                }
            }
            .padding(.init(top: 4, leading: 8, bottom: 8, trailing: 8))
        }
    }

    // ── @ 栏：一行，点一下往框里加「@名字 」，再点一下拿掉。
    // 插的是后端认的正名（改了圆桌显示名也照样叫得到人）；后端也认拼音 @chenjing @hedu。
    private static let mentionTags = ["陈璟", "何渡", "Muse", "工作室"]

    private func draftHasMention(_ tag: String) -> Bool {
        draft.range(of: "@" + tag, options: .caseInsensitive) != nil
            || draft.range(of: "＠" + tag, options: .caseInsensitive) != nil
    }

    private func toggleMention(_ tag: String) {
        if draftHasMention(tag) {
            var out = draft
            for mark in ["@", "＠"] {
                for form in [mark + tag + " ", mark + tag] {
                    out = out.replacingOccurrences(of: form, with: "", options: .caseInsensitive)
                }
            }
            draft = out
        } else {
            let sep = (draft.isEmpty || draft.hasSuffix(" ") || draft.hasSuffix("\n")) ? "" : " "
            draft = draft + sep + "@" + tag + " "
        }
        previousDraft = draft
        focused = true
    }

    private var mentionBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Self.mentionTags, id: \.self) { tag in
                    let on = draftHasMention(tag)
                    Button { toggleMention(tag) } label: { mentionChip("@" + tag, on: on) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private func mentionChip(_ text: String, on: Bool) -> some View {
        let label = Text(text).font(.system(size: 13, weight: on ? .semibold : .regular))
        if theme.isTreehouse {
            label
                .foregroundColor(on ? TreehouseInk.blue : TreehouseInk.ink.opacity(0.7))
                .padding(.horizontal, 12).frame(height: 30)
                .modifier(TreehouseFogGlass(shape: Capsule(), border: on ? 0.9 : 0.55))
        } else if theme.isMessages {
            let line = theme.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.06)
            let face = theme.isDark ? Color(red: 28/255, green: 28/255, blue: 30/255) : Color.white
            label
                .foregroundColor(on ? theme.sendButtonColor : theme.textDim)
                .padding(.horizontal, 12).frame(height: 30)
                .modifier(MessagesGlassModifier(face: face, line: line,
                                                shadow: Color.black.opacity(theme.isDark ? 0.35 : 0.10),
                                                circle: false))
        } else {
            label
                .foregroundColor(on ? theme.fyAccent : theme.textLight)
                .padding(.horizontal, 12).frame(height: 30)
                .background(theme.glassTint.opacity(theme.isDark ? 0.72 : 0.92), in: Capsule())
                .overlay(Capsule().stroke(on ? theme.fyAccent.opacity(0.6) : theme.glassBorder, lineWidth: 1))
        }
    }

    @ViewBuilder
    private var attachmentMenuItems: some View {
        Button { showStickers = true } label: { Label("表情", systemImage: "face.smiling") }
        Button { showPhotoPicker = true } label: { Label("从相册选择", systemImage: "photo.on.rectangle") }
        Button { showVideoPicker = true } label: { Label("发视频", systemImage: "video") }   // 1128 #6308
        Button { showCamera = true } label: { Label("拍照或录像", systemImage: "camera") }
        Button { showDocPicker = true } label: { Label("选取文件", systemImage: "doc") }
    }

    /// 照抄主聊天 treehouseComposerRow：细加号｜雾白胶囊（占位 drop a leaf…，右边话筒）｜蝴蝶发送
    private var treehouseComposerRow: some View {
        let ink = TreehouseInk.ink
        let hasPayload = canSend || store.heldCount > 0
        return HStack(alignment: .bottom, spacing: 2) {
            if recorder.isRecording {
                Button(action: { recorder.cancel() }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 17, weight: .light))
                        .foregroundColor(ink)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                Menu { attachmentMenuItems } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 21, weight: .light))
                        .foregroundColor(ink)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
            }
            HStack(alignment: .center, spacing: 6) {
                if recorder.isRecording {
                    Circle().fill(TreehouseInk.blue).frame(width: 7, height: 7)
                    Text(String(format: "%d:%02d", recorder.seconds / 60, recorder.seconds % 60))
                        .font(.system(size: 15, design: .monospaced))
                        .foregroundColor(ink)
                    Text("录音中… 按蝴蝶发出去").font(.system(size: 13)).foregroundColor(ink.opacity(0.55))
                    Spacer(minLength: 0)
                } else {
                    TextField("", text: $draft,
                              prompt: Text("drop a leaf…").font(.custom("PinyonScript-Regular", size: 19))
                                .foregroundColor(ink.opacity(0.35)),
                              axis: .vertical)
                        .focused($focused)
                        .lineLimit(1...5)
                        .font(.system(size: 15))
                        .foregroundColor(ink)
                        .tint(ink)
                        .onChange(of: draft) { value in handleDraftChange(value) }
                    if !canSend {
                        Button { recorder.start() } label: {
                            Image(systemName: "mic")
                                .font(.system(size: 15, weight: .light))
                                .foregroundColor(ink.opacity(0.55))
                                .frame(width: 28, height: 30)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 10)
            .padding(.vertical, 5)
            .frame(minHeight: 40)
            .modifier(TreehouseFogGlass(shape: Capsule(), border: 0.55))
            .contentShape(Capsule())
            .onTapGesture { if !recorder.isRecording { focused = true } }
            .padding(.trailing, 8)
            Button {
                if hasPayload || recorder.isRecording { performDynamicComposerAction() }
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image("TreehouseSendButterfly")
                        .resizable()
                        .renderingMode(.template)
                        .interpolation(.high)
                        .scaledToFit()
                        .foregroundColor(theme.sendButtonColor)
                        .frame(width: 36, height: 36)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                    if store.heldCount > 0 {
                        Text("\(store.heldCount)")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(TreehouseInk.white)
                            .frame(minWidth: 14, minHeight: 14)
                            .background(ink, in: Capsule())
                            .offset(x: 2, y: -2)
                    }
                }
            }
            .buttonStyle(.plain)
            .padding(.bottom, -2)
        }
        .padding(.init(top: 6, leading: 14, bottom: 6, trailing: 18))
    }

    /// 照抄主聊天 messagesComposerRow：圆加号｜细边单行框（右边话筒，有字换蓝圆发送）
    private var messagesComposerRow: some View {
        let line = theme.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.06)
        let face = theme.isDark ? Color(red: 28/255, green: 28/255, blue: 30/255) : Color.white
        let shadow = Color.black.opacity(theme.isDark ? 0.35 : 0.10)
        let showBlue = canSend || recorder.isRecording || store.heldCount > 0
        return HStack(alignment: .bottom, spacing: 10) {
            if recorder.isRecording {
                Button(action: { recorder.cancel() }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(theme.textDim)
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .background(
                    Color.clear.frame(width: 40, height: 40)
                        .modifier(MessagesGlassModifier(face: face, line: line, shadow: shadow, circle: true))
                        .allowsHitTesting(false)
                )
            } else {
                Menu { attachmentMenuItems } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor(theme.textDim)
                        .frame(width: 40, height: 40)
                        .modifier(MessagesGlassModifier(face: face, line: line, shadow: shadow, circle: true))
                }
            }
            HStack(alignment: .center, spacing: 4) {
                if recorder.isRecording {
                    Circle().fill(Color.red).frame(width: 8, height: 8)
                    Text(String(format: "%d:%02d", recorder.seconds / 60, recorder.seconds % 60))
                        .font(.system(size: 15).monospacedDigit())
                        .foregroundColor(theme.text)
                    Text("录音中… 按↑发出去").font(.system(size: 14)).foregroundColor(theme.textDim)
                    Spacer(minLength: 0)
                } else {
                    TextField("", text: $draft, prompt: Text("信息").font(.system(size: 16)),
                              axis: .vertical)
                        .focused($focused)
                        .lineLimit(1...5)
                        .font(.system(size: 16))
                        .tint(Color(uiColor: .systemBlue))
                        .onChange(of: draft) { value in handleDraftChange(value) }
                }
                Button(action: performDynamicComposerAction) {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: recorder.isRecording ? "stop.fill"
                              : (canSend || store.heldCount > 0) ? "arrow.up" : "mic")
                            .font(.system(size: showBlue ? 15 : 17, weight: showBlue ? .semibold : .regular))
                            .foregroundColor(showBlue ? .white : theme.textDim)
                            .frame(width: 30, height: 30)
                            .background(showBlue ? theme.sendButtonColor : Color.clear, in: Circle())
                        if store.heldCount > 0 {
                            Text("\(store.heldCount)")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(.white)
                                .frame(minWidth: 14, minHeight: 14)
                                .background(theme.sendButtonColor, in: Capsule())
                                .offset(x: 3, y: -3)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, 16)
            .padding(.trailing, 6)
            .padding(.vertical, 5)
            .frame(minHeight: 40)
            .modifier(MessagesGlassModifier(face: face, line: line, shadow: shadow, circle: false))
            .contentShape(Capsule())
            .onTapGesture { if !recorder.isRecording { focused = true } }
        }
        .padding(.init(top: 6, leading: 12, bottom: 4, trailing: 12))
    }

    private var draftField: some View {
        TextField("", text: $draft,
                  prompt: Text("ring the chime …")
                    .font(.system(size: 15.5, design: .serif)).italic(),
                  axis: .vertical)
            .focused($focused)
            .lineLimit(1...5)
            .font(.system(size: 15.5))
            .tint(Color(uiColor: .systemGray3))
            .padding(.init(top: 16, leading: 14, bottom: 12, trailing: 14))
            .contentShape(Rectangle())
            .onChange(of: draft) { value in handleDraftChange(value) }
    }

    private var recordingStatus: some View {
        HStack(spacing: 10) {
            Circle().fill(Color.red).frame(width: 8, height: 8)
            Text(String(format: "%d:%02d", recorder.seconds / 60, recorder.seconds % 60))
                .monospacedDigit()
            Text("录音中…").foregroundColor(theme.textDim)
            Spacer()
        }
        .padding(.init(top: 16, leading: 14, bottom: 4, trailing: 14))
    }

    private var cancelRecordingButton: some View {
        Button { recorder.cancel() } label: {
            Image(systemName: "xmark").foregroundColor(theme.textDim).frame(width: 32, height: 32)
        }
    }

    private var attachmentControls: some View {
        Menu { attachmentMenuItems } label: { composerIcon("plus") }
    }

    private func composerIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 18, weight: .medium))
            .foregroundColor(theme.textDim)
            .frame(width: 36, height: 36)
            .background(theme.capsuleTint.opacity(theme.isDark ? 0.64 : 0.82), in: Circle())
    }

    private func sendComposerContent() {
        if recorder.isRecording {
            guard let data = recorder.stopAndTake() else { return }
            let stamp = Int(Date().timeIntervalSince1970 * 1000)
            Task { await store.upload(data, filename: "voice_\(stamp).m4a") }
            return
        }

        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        focused = false   // 1016 她：发完消息键盘自己落下去
        let outgoingText: String
        if let quotedText {
            outgoingText = "「\(quotedText.prefix(60))」\n\(text)"
        } else {
            outgoingText = text
        }
        draft = ""
        quotedText = nil
        guard !pendingImages.isEmpty else {
            Task { await store.send(outgoingText) }
            return
        }

        let images: [(data: Data, ext: String)] = pendingImages.map { ($0.data, $0.ext) }
        pendingImages = []
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let group = images.count > 1 ? UUID().uuidString : nil
        Task {
            for (index, item) in images.enumerated() {
                let filename = "IMG_\(stamp)_\(index).\(item.ext)"
                let caption = index == 0 ? outgoingText : ""
                let isLast = index == images.count - 1
                await store.upload(item.data, filename: filename, text: caption, group: group,
                                   triggerReply: isLast)
            }
        }
    }

    private func performDynamicComposerAction() {
        if recorder.isRecording || canSend {
            sendComposerContent()
        } else if store.heldCount > 0 {
            Task { await store.flushHeld() }
        } else {
            recorder.start()
        }
    }

    private func holdRoundtableDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let outgoing: String
        if let quotedText {
            outgoing = "「\(quotedText.prefix(60))」\n\(text)"
        } else {
            outgoing = text
        }
        draft = ""
        quotedText = nil
        focused = true
        Task { await store.sendHold(outgoing) }
    }

    private func handleDraftChange(_ value: String) {
        guard !handlingReturn else {
            previousDraft = value
            return
        }
        let before = previousDraft
        previousDraft = value
        guard value == before + "\n" else { return }
        guard !before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            handlingReturn = true
            draft = before
            previousDraft = before
            DispatchQueue.main.async { handlingReturn = false }
            return
        }
        handlingReturn = true
        draft = before
        holdRoundtableDraft()
        previousDraft = ""
        DispatchQueue.main.async {
            handlingReturn = false
            previousDraft = draft
        }
    }

    private var canSend: Bool {
        (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pendingImages.isEmpty) && !store.sending
    }
}

private struct RoundtableRemoteImage: View {
    let previewURL: URL
    let originalURL: URL

    var body: some View {
        AsyncImage(url: previewURL) { phase in
            switch phase {
            case .success(let image):
                image.resizable().scaledToFit()
            case .failure:
                AsyncImage(url: originalURL) { originalPhase in
                    switch originalPhase {
                    case .success(let image): image.resizable().scaledToFit()
                    case .failure: Image(systemName: "photo").foregroundStyle(.secondary)
                    default: ProgressView()
                    }
                }
            default:
                ProgressView()
            }
        }
        .frame(minWidth: 90, minHeight: 90)
    }
}

private struct RoundtableRow: View {
    let msg: RoundtableMessage
    let showAvatar: Bool
    let showTime: Bool
    let photoURLs: [URL]
    let photoNamespace: Namespace.ID
    let onTapImages: ([URL], Binding<Int>) -> Void
    let onQuote: (String) -> Void
    let onFavorite: () -> Void
    let onDelete: () -> Void
    let theme: AlcoveTheme
    // 0731 她定的：圆桌三个人的头像跟聊天页不通用，各存各的。
    @AppStorage("rtAvatarUser") private var rtAvatarUser = ""
    @AppStorage("rtAvatarAssistant") private var rtAvatarAssistant = ""
    @AppStorage("rtAvatarGpt") private var rtAvatarGpt = ""
    @AppStorage("rtAvatarMuse") private var rtAvatarMuse = ""
    @AppStorage("rtAvatarWorkroom") private var rtAvatarWorkroom = ""
    @AppStorage("rtNameUser") private var rtNameUser = "陈霁"
    @AppStorage("rtNameAssistant") private var rtNameAssistant = "陈璟"
    @AppStorage("rtNameGpt") private var rtNameGpt = "何渡"
    @AppStorage("rtNameMuse") private var rtNameMuse = "Muse"
    @AppStorage("rtNameWorkroom") private var rtNameWorkroom = "工作室"
    // 1103：圆桌字号单独调（不再借聊天页的 chatFontSize），气泡内边距、圆角跟着字号走
    @AppStorage(RTStyle.fontKey) private var fontSize = RTStyle.defaultFont
    @AppStorage("rtColorStamp") private var colorStamp = 0.0

    private var avatarImage: UIImage? {
        let raw: String
        switch msg.role {
        case "assistant": raw = rtAvatarAssistant
        case "gpt":       raw = rtAvatarGpt
        case "muse":      raw = rtAvatarMuse
        case "workroom":  raw = rtAvatarWorkroom
        default:          raw = rtAvatarUser
        }
        guard !raw.isEmpty else { return nil }
        let parts = raw.split(separator: ",", maxSplits: 1)
        let b64 = parts.count == 2 ? String(parts[1]) : raw
        return Data(base64Encoded: b64).flatMap(UIImage.init(data:))
    }

    private var displayName: String {
        switch msg.role {
        case "assistant": return rtNameAssistant
        case "gpt":       return rtNameGpt
        case "muse":      return rtNameMuse
        case "workroom":  return rtNameWorkroom
        default:          return rtNameUser
        }
    }

    private var avatarText: String {
        switch msg.role {
        case "assistant": return "璟"
        case "gpt": return "G"
        case "muse": return "M"
        case "workroom": return "工"
        default: return "霁"
        }
    }

    private var timestamp: String {
        let date = ISO8601DateFormatter.alcove.date(from: msg.ts)
            ?? ISO8601DateFormatter.alcoveFrac.date(from: msg.ts)
        guard let date else { return msg.ts }
        return Self.hm.string(from: date)
    }

    private static let hm: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private var avatarTint: Color {
        switch msg.role {
        case "assistant": return Color(red: 0.45, green: 0.60, blue: 0.85)
        case "gpt": return Color(red: 0.35, green: 0.70, blue: 0.58)
        case "muse": return Color(red: 0.62, green: 0.55, blue: 0.82)
        case "workroom": return Color(red: 0.59, green: 0.51, blue: 0.82)
        default: return Color(red: 0.88, green: 0.52, blue: 0.65)
        }
    }

    // 她在右边，我和 G老师在左边带头像——跟主聊天页一个规矩（0731 她定的）
    private var isUser: Bool { msg.role == "user" }

    var body: some View {
        let _ = colorStamp   // 设置里改了颜色 / 时间戳颜色，整行跟着重画
        if msg.role == "system" {
            // 1103 对话上限的提示：居中一行小灰字，不带头像
            Text(msg.text)
                .font(.system(size: 11))
                .foregroundColor(theme.textDim)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24)
                .padding(.vertical, 4)
        } else {
            row
        }
    }

    private var row: some View {
        HStack(alignment: .top, spacing: 9) {
            if isUser {
                Spacer(minLength: 36)
            } else {
                avatarSlot
            }
            VStack(alignment: isUser ? .trailing : .leading, spacing: 3) {
                if showAvatar && !isUser {
                    Text(displayName)
                        .font(.system(size: 11))
                        .foregroundColor(theme.textDim)
                }
                if photoURLs.count > 1 {
                    OfficialPhotoGridMessageView(urls: photoURLs, messageID: "rt-\(msg.id)",
                                                 onOpen: onTapImages)
                        .matchedTransitionSource(id: "rt-\(msg.id)", in: photoNamespace)
                } else if msg.attachmentType == "image", let raw = msg.attachmentURL {
                    RoundtableRemoteImage(
                        previewURL: AlcoveAPI.attachmentThumbnailURL(raw),
                        originalURL: AlcoveAPI.attachmentURL(raw)
                    )
                    .frame(maxWidth: msg.attachmentFilename?.hasPrefix("sticker_") == true ? 110 : 220,
                           maxHeight: msg.attachmentFilename?.hasPrefix("sticker_") == true ? 110 : 300)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .matchedTransitionSource(id: "rt-\(msg.id)", in: photoNamespace)
                    .onTapGesture { onTapImages([AlcoveAPI.attachmentURL(raw)], .constant(0)) }
                    .contextMenu {
                        Button {
                            Task { await PhotoLibrarySaver.save(AlcoveAPI.attachmentURL(raw)) }
                        } label: { Label("保存到相册", systemImage: "square.and.arrow.down") }
                    }
                } else if msg.attachmentType == "audio", let raw = msg.attachmentURL {
                    AudioBubble(url: AlcoveAPI.attachmentURL(raw), isUser: isUser, theme: theme)
                } else if msg.attachmentType == "video", let raw = msg.attachmentURL {
                    // 1128 #6308 视频：封面＋播放键，点开全屏播
                    ChatVideoBubble(videoURL: AlcoveAPI.attachmentURL(raw),
                                    posterURL: AlcoveAPI.attachmentURL(ChatVideoBubble.posterRaw(raw)))
                } else if let raw = msg.attachmentURL {
                    // 1227 #8302 原来是 Link 丢给 Safari，Safari 没钥匙被前门拦；换成主聊天那张文件卡，视频长按也能存
                    DocumentAttachmentCard(url: AlcoveAPI.attachmentURL(raw),
                                           filename: msg.attachmentFilename ?? "附件", theme: theme)
                }
                if !msg.text.isEmpty { bubble }
                if !msg.hiddenFrom.isEmpty {
                    Text(hiddenLabel)
                        .font(.system(size: 10))
                        .foregroundColor(theme.textDim.opacity(0.72))
                        .padding(.horizontal, 12)
                }
                if showTime {
                    Text(timestamp)
                        .font(.system(size: 10, design: .serif))
                        .foregroundColor(RTStyle.stampColor(dark: theme.isDark, fallback: theme.timestamp))
                        .padding(.horizontal, 12)
                }
            }
            if isUser { avatarSlot } else { Spacer(minLength: 36) }
        }
    }

    // 1103 #4683：信息主题那样的实心气泡，每个人自己的颜色；字号变了内边距、圆角一起变
    @ViewBuilder private var bubbleBody: some View {
        let fs = CGFloat(fontSize)
        let hex = RTStyle.hex(msg.role)
        let _ = colorStamp
        Text(alcoveMarkdown(msg.text))
            .font(KakaoPackStore.shared.chatFont(fs))
            .lineSpacing(fs * 0.28)
            .foregroundColor(RTStyle.textOn(hex))
            .textSelection(.enabled)
            .padding(.horizontal, fs * 0.85)
            .padding(.vertical, fs * 0.6)
            .background(RoundedRectangle(cornerRadius: fs * 1.25, style: .continuous).fill(RTStyle.color(hex)))
    }

    private var hiddenLabel: String {
        let roles = Set(msg.hiddenFrom.split(separator: ",").map(String.init))
        let names = [("assistant", "陈璟"), ("gpt", "何渡")]
            .compactMap { roles.contains($0.0) ? $0.1 : nil }
        return names.isEmpty ? "" : "⊘ 挡住了\(names.joined(separator: "、"))"
    }

    private var avatarSlot: some View {
        Group {
            if showAvatar {
                if let img = avatarImage {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                        .clipShape(Circle())
                } else {
                    Circle()
                        .fill(avatarTint.opacity(0.85))
                        .overlay(
                            Text(avatarText)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(.white)
                        )
                }
            } else {
                Color.clear
            }
        }
        .frame(width: 30, height: 30)
    }

    // 0925 她要的：圆桌不留玻璃，跟着聊天主题走（像工作室跟主聊天）。
    // Kakao 用主题包的气泡图（一串第一条用带图案的 01 图），信息主题实心圆角，纸页她实心、别人只有字。字体跟全局走。
    private var bubble: some View {
        bubbleBody
            .contentShape(RoundedRectangle(cornerRadius: CGFloat(fontSize) * 1.25, style: .continuous))
            .contextMenu {
                Button {
                    UIPasteboard.general.string = msg.text
                } label: { Label("拷贝", systemImage: "doc.on.doc") }
                Button {
                    onQuote(msg.text)
                } label: { Label("引用", systemImage: "quote.bubble") }
                Button {
                    onFavorite()
                } label: { Label("收藏", systemImage: "bookmark") }
                Divider()
                Button(role: .destructive) {
                    onDelete()
                } label: { Label("删除", systemImage: "trash") }
            }
    }
}

// 顶栏那颗玻璃胶囊。RootView 里那个是 private 的，够不着，照着写一份。
private struct RTGlassCapsule: ViewModifier {
    let tint: Color
    let border: Color

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = Capsule()
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.tint(tint).interactive(), in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .background(tint, in: shape)
                .overlay(shape.stroke(border, lineWidth: 1))
        }
    }
}

// G老师的实况。她点他头像进来的那个页面——他在想什么、跑了什么命令、
// token 涨到哪儿。数据来自后端在事件到达那一刻另存的一份，
// 不是 /tmp/codex-debug.log（那个每行被砍到 200 字符，是残的）。
private struct RTConsoleLine: Identifiable, Equatable {
    let id: String
    let ts: String
    let kind: String
    let title: String
    let text: String
    let detail: String
    let status: String
    let elapsed: Double
}

private struct CodexMemoryItem: Identifiable, Equatable {
    let id: String
    var title: String
    var content: String
    var tags: [String]
    var importance: Int
    var source: String
    var sourceRef: String
    var updatedAt: String

    init?(_ o: [String: Any]) {
        guard let id = o["id"] as? String else { return nil }
        self.id = id
        title = o["title"] as? String ?? ""
        content = o["content"] as? String ?? ""
        tags = o["tags"] as? [String] ?? []
        importance = o["importance"] as? Int ?? 5
        source = o["source"] as? String ?? "manual"
        sourceRef = o["source_ref"] as? String ?? ""
        updatedAt = o["updated_at"] as? String ?? ""
    }
}

@MainActor
private final class CodexMemoryStore: ObservableObject {
    @Published var items: [CodexMemoryItem] = []
    @Published var loading = false
    @Published var error = ""

    func load(query: String = "") async {
        loading = true
        defer { loading = false }
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let path = query.isEmpty ? "/api/codex/memories?limit=100" :
                                   "/api/codex/memories?limit=30&q=\(encoded)"
        do {
            let o = try await AlcoveAPI.getRaw(path)
            items = (o["items"] as? [[String: Any]] ?? []).compactMap(CodexMemoryItem.init)
            error = ""
        } catch { self.error = "记忆没读到  \(error.localizedDescription)" }
    }

    func save(id: String?, title: String, content: String, tags: [String], importance: Int) async -> Bool {
        var body: [String: Any] = ["title": title, "content": content,
                                   "tags": tags, "importance": importance,
                                   "source": "app"]
        let path: String
        if let id { body["id"] = id; path = "/api/codex/memory/update" }
        else { path = "/api/codex/memory/create" }
        do {
            let o = try await AlcoveAPI.postRaw(path, body: body)
            guard o["ok"] as? Bool == true else { return false }
            await load()
            return true
        } catch { self.error = "没保存上  \(error.localizedDescription)"; return false }
    }

    func delete(_ item: CodexMemoryItem) async {
        do {
            _ = try await AlcoveAPI.postRaw("/api/codex/memory/delete", body: ["id": item.id])
            items.removeAll { $0.id == item.id }
        } catch { self.error = "没删掉  \(error.localizedDescription)" }
    }
}

@MainActor
private final class RTConsoleStore: ObservableObject {
    @Published var lines: [RTConsoleLine] = []
    @Published var used = 0
    @Published var limit = 1_000_000
    @Published var percent = 0.0
    @Published var threadId = ""
    @Published var handoffAt = ""
    @Published var busy = false
    @Published var model = ""
    @Published var cwd = ""
    @Published var task = ""
    @Published var reforgeError = ""
    private var poller: Task<Void, Never>?

    func start() {
        Task { await refresh() }
        poller?.cancel()
        poller = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                await self?.refresh()
            }
        }
    }

    func stop() { poller?.cancel(); poller = nil }

    func refresh() async {
        if let o = try? await AlcoveAPI.getRaw("/api/roundtable/console") {
            let arr = (o["lines"] as? [[String: Any]]) ?? []
            let new = arr.map {
                RTConsoleLine(id: $0["id"] as? String ?? UUID().uuidString,
                              ts: $0["ts"] as? String ?? "",
                              kind: $0["kind"] as? String ?? "",
                              title: $0["title"] as? String ?? "",
                              text: $0["text"] as? String ?? "",
                              detail: $0["detail"] as? String ?? "",
                              status: $0["status"] as? String ?? "done",
                              elapsed: ($0["elapsed"] as? NSNumber)?.doubleValue ?? 0)
            }
            if new != lines { lines = new }
            model = o["model"] as? String ?? ""
            cwd = o["cwd"] as? String ?? ""
            task = o["task"] as? String ?? ""
        }
        if let o = try? await AlcoveAPI.getRaw("/api/roundtable/thread") {
            used = o["used_tokens"] as? Int ?? 0
            limit = o["limit"] as? Int ?? 1_000_000
            percent = o["percent"] as? Double ?? 0
            threadId = o["thread_id"] as? String ?? ""
            handoffAt = o["handoff_at"] as? String ?? ""
        }
        if let o = try? await AlcoveAPI.getRaw("/api/roundtable/status"),
           let members = o["members"] as? [[String: Any]],
           let me = members.first(where: { ($0["name"] as? String) == "何渡" }) {
            busy = me["busy"] as? Bool ?? false
        }
    }

    // 换线程 = 他从自己写的交接材料重新睁眼
    func reforge() async {
        await refresh()
        guard !busy else {
            reforgeError = "何渡还在说话  等他停下来再换"
            return
        }
        guard !handoffAt.isEmpty else {
            reforgeError = "交接文件还没准备好"
            return
        }
        guard let result = try? await AlcoveAPI.postRaw("/api/roundtable/reforge", body: [:]),
              result["ok"] as? Bool == true else {
            reforgeError = "没换成功  当前线程还留着"
            return
        }
        reforgeError = ""
        await refresh()
    }
}

private struct RTConsoleView: View {
    let theme: AlcoveTheme
    @StateObject private var store = RTConsoleStore()
    @Environment(\.dismiss) private var dismiss
    @State private var confirmReforge = false
    @State private var showMemories = false

    var body: some View {
        ZStack {
            LinearGradient(colors: theme.wallGradient,
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            VStack(spacing: 0) {
                gauge
                Divider().opacity(0.15)
                ScrollViewReader { p in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 7) {
                            if store.lines.isEmpty {
                                VStack(spacing: 10) {
                                    Image(systemName: "terminal")
                                        .font(.system(size: 24, weight: .light))
                                    Text("还没有运行记录")
                                        .font(.system(size: 13))
                                }
                                .foregroundColor(theme.textDim.opacity(0.55))
                                .frame(maxWidth: .infinity)
                                .padding(.top, 60)
                            }
                            ForEach(store.lines) { l in
                                row(l)
                            }
                            Color.clear.frame(height: 1).id("tail")
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                    }
                    .onChange(of: store.lines) { _ in
                        withAnimation(.easeOut(duration: 0.18)) {
                            p.scrollTo("tail", anchor: .bottom)
                        }
                    }
                }
            }
        }
        .foregroundColor(theme.text)
        .onAppear { store.start() }
        .onDisappear { store.stop() }
        .sheet(isPresented: $showMemories) {
            CodexMemoryView(theme: theme)
        }
        .alert("换一条线程？", isPresented: $confirmReforge) {
            Button("换", role: .destructive) { Task { await store.reforge() } }
            Button("算了", role: .cancel) {}
        } message: {
            Text(store.busy
                 ? "何渡还在说话  现在不能换"
                 : "他会从自己写的交接材料重新睁眼。交接最后更新：\(handoffDisplay)")
        }
        .alert("没换成", isPresented: Binding(
            get: { !store.reforgeError.isEmpty },
            set: { if !$0 { store.reforgeError = "" } }
        )) { Button("知道了") {} } message: { Text(store.reforgeError) }
    }

    private var gauge: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("何渡")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Button { showMemories = true } label: {
                    Label("记忆", systemImage: "brain.head.profile")
                        .font(.system(size: 12))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(theme.textDim.opacity(0.12)))
                }
                .buttonStyle(.plain)
                Button { confirmReforge = true } label: {
                    Text(store.busy ? "忙碌中" : "换线程")
                        .font(.system(size: 12))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(theme.textDim.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .disabled(store.busy || store.handoffAt.isEmpty)
                .opacity(store.busy || store.handoffAt.isEmpty ? 0.45 : 1)
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .light))
                        .foregroundColor(theme.textDim)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(theme.textDim.opacity(0.14))
                    Capsule()
                        .fill(store.percent > 85 ? Color.orange : theme.fyAccent)
                        .frame(width: max(2, g.size.width * store.percent / 100))
                }
            }
            .frame(height: 4)
            HStack(spacing: 6) {
                Text("\(store.used.formatted()) / \(store.limit.formatted())")
                Text("·")
                Text(String(format: "%.1f%%", store.percent))
                if !store.handoffAt.isEmpty {
                    Text("·")
                    Text("交接 " + String(store.handoffAt.suffix(14).prefix(5)))
                }
            }
            .font(.system(size: 10, design: .monospaced))
            .foregroundColor(theme.textDim.opacity(0.7))

            HStack(spacing: 8) {
                consoleMeta(icon: "cpu", text: store.model.isEmpty ? "Codex" : store.model)
                consoleMeta(icon: "folder", text: store.cwd.isEmpty ? "~" : store.cwd)
                Spacer(minLength: 0)
                HStack(spacing: 5) {
                    Circle()
                        .fill(store.busy ? Color.green : theme.textDim.opacity(0.35))
                        .frame(width: 6, height: 6)
                    Text(store.busy ? "运行中" : "空闲")
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(store.busy ? .green : theme.textDim)
            }

            if !store.task.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(theme.fyAccent)
                        .padding(.top, 2)
                    Text(store.task)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).fill(theme.textDim.opacity(0.08)))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var handoffDisplay: String {
        guard !store.handoffAt.isEmpty else { return "没有交接" }
        return store.handoffAt.replacingOccurrences(of: "T", with: " ").prefix(16).description
    }

    private func row(_ l: RTConsoleLine) -> some View {
        HStack(alignment: .top, spacing: 9) {
            ZStack {
                Circle().fill(tint(l.kind).opacity(0.13))
                Image(systemName: icon(l.kind, l.status))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(tint(l.status == "failed" ? "failed" : l.kind))
            }
            .frame(width: 25, height: 25)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(l.title.isEmpty ? title(l.kind) : l.title)
                        .font(.system(size: 12, weight: .semibold))
                    if l.status == "running" {
                        ProgressView().controlSize(.mini)
                    }
                    Spacer(minLength: 0)
                    Text(l.status == "running" ? String(format: "%.1fs", l.elapsed) : l.ts)
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(theme.textDim.opacity(0.48))
                }
                if !l.text.isEmpty {
                    Text(l.text)
                        .font(.system(size: 11.5, design: l.kind == "command" ? .monospaced : .default))
                        .foregroundColor(l.kind == "reasoning" ? theme.textDim.opacity(0.78) : theme.text)
                        .lineSpacing(2)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !l.detail.isEmpty {
                    // 1107 她：输出在框里从上往下折行，别往右滑
                    Text(l.detail)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(l.status == "failed" ? .red : theme.textDim.opacity(0.82))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.black.opacity(0.16)))
                }
            }
        }
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 12).fill(theme.textDim.opacity(l.status == "running" ? 0.11 : 0.055)))
    }

    private func tint(_ k: String) -> Color {
        switch k {
        case "message": return theme.fyAccent
        case "command", "tool": return .orange
        case "file": return .green
        case "reasoning": return .purple
        case "failed": return .red
        default:   return theme.textDim.opacity(0.4)
        }
    }

    private func icon(_ kind: String, _ status: String) -> String {
        if status == "failed" { return "exclamationmark" }
        switch kind {
        case "reasoning": return "sparkles"
        case "command": return "terminal"
        case "tool": return "wrench.and.screwdriver"
        case "file": return "doc.badge.gearshape"
        case "message": return "text.bubble"
        case "turn": return status == "running" ? "play.fill" : "checkmark"
        default: return "circle.fill"
        }
    }

    private func title(_ kind: String) -> String {
        switch kind {
        case "reasoning": return "Thinking"
        case "command": return "Shell"
        case "tool": return "Tool"
        case "file": return "文件改动"
        case "message": return "回复"
        default: return "Codex"
        }
    }

    private func consoleMeta(icon: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 9))
            Text(text).lineLimit(1)
        }
        .font(.system(size: 10, design: .monospaced))
        .foregroundColor(theme.textDim.opacity(0.72))
    }
}

private struct CodexMemoryView: View {
    let theme: AlcoveTheme
    @StateObject private var store = CodexMemoryStore()
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var editing: CodexMemoryItem?
    @State private var adding = false

    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(colors: theme.wallGradient, startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                if store.loading && store.items.isEmpty { ProgressView() }
                else if store.items.isEmpty {
                    ContentUnavailableView(query.isEmpty ? "还没有记忆" : "没有找到",
                                           systemImage: "brain.head.profile",
                                           description: Text(query.isEmpty ? "何渡以后记下的东西会放在这里" : "换句话再找找"))
                } else {
                    List {
                        ForEach(store.items) { item in
                            Button { editing = item } label: { memoryRow(item) }
                                .buttonStyle(.plain)
                                .listRowBackground(theme.textDim.opacity(0.06))
                                .swipeActions {
                                    Button(role: .destructive) { Task { await store.delete(item) } } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .foregroundColor(theme.text)
            .navigationTitle("何渡的记忆")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { adding = true } label: { Image(systemName: "plus") }
                }
            }
            .searchable(text: $query, prompt: "按意思搜索")
            .onSubmit(of: .search) { Task { await store.load(query: query) } }
            .onChange(of: query) { value in if value.isEmpty { Task { await store.load() } } }
            .task { await store.load() }
            .sheet(isPresented: $adding) {
                CodexMemoryEditor(theme: theme, item: nil) { title, content, tags, importance in
                    let ok = await store.save(id: nil, title: title, content: content,
                                              tags: tags, importance: importance)
                    if ok { adding = false }
                }
            }
            .sheet(item: $editing) { item in
                CodexMemoryEditor(theme: theme, item: item) { title, content, tags, importance in
                    let ok = await store.save(id: item.id, title: title, content: content,
                                              tags: tags, importance: importance)
                    if ok { editing = nil }
                }
            }
            .alert("记忆库出了点问题", isPresented: Binding(
                get: { !store.error.isEmpty }, set: { if !$0 { store.error = "" } }
            )) { Button("知道了") {} } message: { Text(store.error) }
        }
    }

    private func memoryRow(_ item: CodexMemoryItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.title.isEmpty ? String(item.content.prefix(24)) : item.title)
                .font(.system(size: 15, weight: .semibold)).lineLimit(1)
            Text(item.content).font(.system(size: 13)).foregroundColor(theme.textDim).lineLimit(3)
            HStack {
                if !item.tags.isEmpty { Text(item.tags.joined(separator: " · ")) }
                Spacer()
                Text("重要度 \(item.importance)")
            }
            .font(.system(size: 10)).foregroundColor(theme.textDim.opacity(0.65))
        }.padding(.vertical, 5)
    }
}

private struct CodexMemoryEditor: View {
    let theme: AlcoveTheme
    let item: CodexMemoryItem?
    let onSave: (String, String, [String], Int) async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var content: String
    @State private var tags: String
    @State private var importance: Int
    @State private var saving = false

    init(theme: AlcoveTheme, item: CodexMemoryItem?,
         onSave: @escaping (String, String, [String], Int) async -> Void) {
        self.theme = theme; self.item = item; self.onSave = onSave
        _title = State(initialValue: item?.title ?? "")
        _content = State(initialValue: item?.content ?? "")
        _tags = State(initialValue: item?.tags.joined(separator: ", ") ?? "")
        _importance = State(initialValue: item?.importance ?? 5)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("标题（可以不填）", text: $title)
                Section("记忆") { TextEditor(text: $content).frame(minHeight: 180) }
                TextField("标签，用逗号分开", text: $tags)
                Stepper("重要度  \(importance)", value: $importance, in: 1...10)
                if let item {
                    Section("来源") {
                        Text(item.source + (item.sourceRef.isEmpty ? "" : " · " + item.sourceRef))
                            .font(.footnote).foregroundColor(theme.textDim)
                    }
                }
            }
            .navigationTitle(item == nil ? "添一条记忆" : "编辑记忆")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "保存中" : "保存") {
                        saving = true
                        Task {
                            await onSave(title, content,
                                tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty },
                                importance)
                            saving = false
                        }
                    }.disabled(content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving)
                }
            }
        }
    }
}

// 圆桌设置。她定的三样：改壁纸、改三个人头像、改三个人名字。
// 头像跟聊天页不通用，名字也只在圆桌里生效。
private struct RTSettingsView: View {
    @ObservedObject var store: RoundtableStore
    let theme: AlcoveTheme
    @Environment(\.dismiss) private var dismiss
    @AppStorage("rtAvatarUser") private var avUser = ""
    @AppStorage("rtAvatarAssistant") private var avMe = ""
    @AppStorage("rtAvatarGpt") private var avGpt = ""
    @AppStorage("rtAvatarMuse") private var avMuse = ""
    @AppStorage("rtAvatarWorkroom") private var avWorkroom = ""
    @AppStorage("rtNameWorkroom") private var nameWorkroom = "工作室"
    @AppStorage(RTStyle.fontKey) private var rtFontSize = RTStyle.defaultFont
    @AppStorage("rtColorStamp") private var colorStamp = 0.0
    @AppStorage(AlcoveAppearance.key) private var houseAppearance = ""
    @AppStorage("rtNameUser") private var nameUser = "陈霁"
    @AppStorage("rtNameAssistant") private var nameMe = "陈璟"
    @AppStorage("rtNameGpt") private var nameGpt = "何渡"
    @AppStorage("rtNameMuse") private var nameMuse = "Muse"
    @AppStorage("rtWallpaper") private var wallpaper = ""
    @AppStorage("rtWallpaperHaven") private var wallpaperHaven = ""
    @AppStorage("rtWallpaperMidnight") private var wallpaperMidnight = ""
    @AppStorage("rtWallpaperPaper") private var wallpaperPaper = ""
    @AppStorage("rtWallpaperPaperDark") private var wallpaperPaperDark = ""
    @AppStorage("alcoveTheme") private var themeName = "haven"
    // 0731 bug：原来四行共用一个 picking，每行各挂一个 onChange，
    // 她选一次图四个监听全触发，那张壁纸同时被写进三个人的头像。
    // 现在每个位置一个独立的 item，谁变了改谁。
    @State private var pickUser: PhotosPickerItem?
    @State private var pickMe: PhotosPickerItem?
    @State private var pickGpt: PhotosPickerItem?
    @State private var pickMuse: PhotosPickerItem?
    @State private var pickWorkroom: PhotosPickerItem?
    @State private var pickWall: PhotosPickerItem?

    var body: some View {
        ZStack {
            LinearGradient(colors: theme.wallGradient,
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack {
                        Text("圆桌设置")
                            .font(.system(size: 16, weight: .semibold))
                        Spacer()
                        Button { dismiss() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 13, weight: .light))
                                .foregroundColor(theme.textDim)
                                .frame(width: 30, height: 30)
                        }
                        .buttonStyle(.plain)
                    }

                    section("圆桌里的人") {
                        personRow(role: "user", name: $nameUser, data: $avUser,
                                  pick: $pickUser, fallback: "霁")
                        personRow(role: "assistant", name: $nameMe, data: $avMe,
                                  pick: $pickMe, fallback: "璟")
                        personRow(role: "gpt", name: $nameGpt, data: $avGpt,
                                  pick: $pickGpt, fallback: "渡")
                        personRow(role: "muse", name: $nameMuse, data: $avMuse,
                                  pick: $pickMuse, fallback: "M")
                        personRow(role: "workroom", name: $nameWorkroom, data: $avWorkroom,
                                  pick: $pickWorkroom, fallback: "工")
                    }

                    // 1103 #4683：字号单独调，气泡跟着字号变大变小
                    section("字体大小") {
                        HStack(spacing: 12) {
                            Text("A").font(.system(size: 13))
                            Slider(value: Binding(get: { Double(rtFontSize) },
                                                  set: { rtFontSize = Int($0.rounded()) }),
                                   in: 12...26, step: 1)
                                .tint(theme.fyAccent)
                            Text("A").font(.system(size: 22))
                            Text("\(rtFontSize)")
                                .font(.system(size: 13, design: .monospaced))
                                .foregroundColor(theme.textDim)
                                .frame(width: 26)
                        }
                        Text("气泡会跟着字号一起变大")
                            .font(KakaoPackStore.shared.chatFont(CGFloat(rtFontSize)))
                            .foregroundColor(RTStyle.textOn(RTStyle.hex("assistant")))
                            .padding(.horizontal, CGFloat(rtFontSize) * 0.85)
                            .padding(.vertical, CGFloat(rtFontSize) * 0.6)
                            .background(RoundedRectangle(cornerRadius: CGFloat(rtFontSize) * 1.25, style: .continuous)
                                .fill(RTStyle.color(RTStyle.hex("assistant"))))
                    }

                    // 1103 #4683：每个人一种气泡颜色
                    section("气泡颜色") {
                        colorRow("user", nameUser)
                        colorRow("assistant", nameMe)
                        colorRow("gpt", nameGpt)
                        colorRow("muse", nameMuse)
                        colorRow("workroom", nameWorkroom)
                        stampRow
                    }

                    // 1103 #4683：对话上限。开着才有上限；超了那个发言的人会收到「这一轮别再艾特了」
                    section("对话上限") {
                        Toggle("开启对话上限", isOn: Binding(
                            get: { store.limitOn },
                            set: { v in Task { await store.setLimit(on: v) } }))
                            .font(.system(size: 14))
                            .tint(theme.fyAccent)
                        if store.limitOn {
                            Stepper(value: Binding(
                                get: { store.limitMax },
                                set: { v in Task { await store.setLimit(max: v) } }), in: 1...50) {
                                Text("AI 之间最多 \(store.limitMax) 轮")
                                    .font(.system(size: 14))
                            }
                        }
                        Text(store.limitOn
                             ? "从你上次说话算起，AI 互相 @ 超过这个轮数，那次 @ 就不叫人，桌上提醒发言的人这一轮别再艾特。你一开口就重新算。"
                             : "关着就不设上限，AI 之间可以一直互相 @。")
                            .font(.system(size: 11))
                            .foregroundColor(theme.textDim)
                    }

                    section("屏蔽") {
                        blockToggle("屏蔽陈璟", role: "assistant", isOn: store.blockAssistant)
                        blockToggle("屏蔽何渡", role: "gpt", isOn: store.blockGpt)
                    }

                    section(houseDark ? "壁纸 · 黑夜" : "壁纸 · 白天") {
                        HStack(spacing: 12) {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(theme.textDim.opacity(0.12))
                                .frame(width: 54, height: 78)
                                .overlay {
                                    if let img = decode(activeWallpaper) {
                                        Image(uiImage: img).resizable().scaledToFill()
                                            .clipShape(RoundedRectangle(cornerRadius: 10,
                                                                        style: .continuous))
                                    } else {
                                        Text("默认")
                                            .font(.system(size: 11))
                                            .foregroundColor(theme.textDim)
                                    }
                                }
                            VStack(alignment: .leading, spacing: 8) {
                                PhotosPicker(selection: $pickWall, matching: .images) {
                                    label("换一张")
                                }
                                .onChange(of: pickWall) { load($0, into: "wall") }
                                if !activeWallpaper.isEmpty {
                                    Button { clearActiveWallpaper() } label: { label("恢复默认") }
                                        .buttonStyle(.plain)
                                }
                            }
                            Spacer()
                        }
                    }
                }
                .padding(18)
            }
        }
        .foregroundColor(theme.text)
        .task { await store.loadLimit() }
    }

    /// 时间戳颜色：改的是全屋按钮当下那一份（白天 / 黑夜）
    private var stampRow: some View {
        let _ = colorStamp
        let key = RTStyle.stampKey(dark: houseDark)
        let fallback = theme.timestamp
        return HStack(spacing: 12) {
            Text(houseDark ? "时间戳 · 黑夜  21:05" : "时间戳 · 白天  21:05")
                .font(.system(size: 12, design: .serif))
                .foregroundColor(RTStyle.stampColor(dark: houseDark, fallback: fallback))
                .padding(.horizontal, 4).padding(.vertical, 7)
            Spacer()
            ColorPicker("", selection: Binding(
                get: { RTStyle.stampColor(dark: houseDark, fallback: fallback) },
                set: { c in
                    UserDefaults.standard.set(RTStyle.hexString(c), forKey: key)
                    colorStamp = Date().timeIntervalSince1970
                }), supportsOpacity: false)
                .labelsHidden()
            if UserDefaults.standard.string(forKey: key) != nil {
                Button {
                    UserDefaults.standard.removeObject(forKey: key)
                    colorStamp = Date().timeIntervalSince1970
                } label: { label("默认") }
                    .buttonStyle(.plain)
            }
        }
    }

    private func colorRow(_ role: String, _ name: String) -> some View {
        let _ = colorStamp
        let hex = RTStyle.hex(role)
        return HStack(spacing: 12) {
            Text(name.isEmpty ? role : name)
                .font(.system(size: 13))
                .foregroundColor(RTStyle.textOn(hex))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Capsule().fill(RTStyle.color(hex)))
            Spacer()
            ColorPicker("", selection: Binding(
                get: { RTStyle.color(RTStyle.hex(role)) },
                set: { c in
                    UserDefaults.standard.set(RTStyle.hexString(c), forKey: RTStyle.colorKey(role))
                    colorStamp = Date().timeIntervalSince1970
                }), supportsOpacity: false)
                .labelsHidden()
            if UserDefaults.standard.string(forKey: RTStyle.colorKey(role)) != nil {
                Button {
                    UserDefaults.standard.removeObject(forKey: RTStyle.colorKey(role))
                    colorStamp = Date().timeIntervalSince1970
                } label: { label("默认") }
                    .buttonStyle(.plain)
            }
        }
    }

    private func blockToggle(_ title: String, role: String, isOn: Bool) -> some View {
        Toggle(title, isOn: Binding(
            get: { isOn },
            set: { enabled in Task { await store.setBlock(role: role, enabled: enabled) } }
        ))
        .font(.system(size: 14))
        .tint(theme.fyAccent)
    }

    private func section<C: View>(_ title: String,
                                  @ViewBuilder body: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .tracking(2)
                .foregroundColor(theme.fyAccent.opacity(0.8))
            body()
        }
    }

    private func personRow(role: String, name: Binding<String>,
                           data: Binding<String>,
                           pick: Binding<PhotosPickerItem?>,
                           fallback: String) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(theme.textDim.opacity(0.14))
                .frame(width: 42, height: 42)
                .overlay {
                    if let img = decode(data.wrappedValue) {
                        Image(uiImage: img).resizable().scaledToFill().clipShape(Circle())
                    } else {
                        Text(fallback)
                            .font(.system(size: 14, design: .serif))
                            .foregroundColor(theme.textDim)
                    }
                }
            TextField("名字", text: name)
                .font(.system(size: 14))
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(theme.textDim.opacity(0.10)))
            PhotosPicker(selection: pick, matching: .images) {
                label("换")
            }
            .onChange(of: pick.wrappedValue) { load($0, into: role) }
        }
    }

    private func label(_ t: String) -> some View {
        Text(t)
            .font(.system(size: 12))
            .foregroundColor(theme.text)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Capsule().fill(theme.textDim.opacity(0.12)))
    }

    private func decode(_ s: String) -> UIImage? {
        guard !s.isEmpty else { return nil }
        let parts = s.split(separator: ",", maxSplits: 1)
        let b64 = parts.count == 2 ? String(parts[1]) : s
        return Data(base64Encoded: b64).flatMap(UIImage.init(data:))
    }

    // 1103：圆桌壁纸不跟聊天主题，白天一张、黑夜一张，按全屋按钮当下是哪个就改哪张
    private var houseDark: Bool { RTStyle.houseDark(houseAppearance, themeName: themeName) }

    private var activeWallpaper: String {
        houseDark ? wallpaperMidnight : (wallpaperHaven.isEmpty ? wallpaper : wallpaperHaven)
    }

    private func setActiveWallpaper(_ value: String) {
        if houseDark {
            wallpaperMidnight = value
        } else {
            wallpaperHaven = value
            wallpaper = ""
        }
    }

    private func clearActiveWallpaper() { setActiveWallpaper("") }

    private func load(_ item: PhotosPickerItem?, into target: String) {
        guard let item else { return }
        Task {
            guard let raw = try? await item.loadTransferable(type: Data.self),
                  let img = UIImage(data: raw) else { return }
            // 头像压到 240、壁纸压到 1200，别把 UserDefaults 撑爆
            let maxW: CGFloat = target == "wall" ? 1200 : 240
            let scale = min(1, maxW / max(img.size.width, img.size.height))
            let size = CGSize(width: img.size.width * scale,
                              height: img.size.height * scale)
            let out = UIGraphicsImageRenderer(size: size).image { _ in
                img.draw(in: CGRect(origin: .zero, size: size))
            }
            guard let jpeg = out.jpegData(compressionQuality: 0.82) else { return }
            let b64 = "data:image/jpeg;base64," + jpeg.base64EncodedString()
            await MainActor.run {
                switch target {
                case "user":      avUser = b64
                case "assistant": avMe = b64
                case "gpt":       avGpt = b64
                case "muse":      avMuse = b64
                case "workroom":  avWorkroom = b64
                case "wall":      setActiveWallpaper(b64)
                default: break
                }
            }
        }
    }
}

// 打字框那层玻璃。跟顶栏胶囊不是一个形状，圆角 28。
private struct RTInputGlass: ViewModifier {
    let tint: Color
    let border: Color
    var enabled: Bool = true

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        if !enabled {
            content
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular.tint(tint).interactive(), in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .background(tint, in: shape)
                .overlay(shape.stroke(border, lineWidth: 1))
        }
    }
}

// 圆桌只需要从现有贴纸库选择；选中后按图片上传到圆桌记录。
private struct RoundtableStickerPicker: View {
    let onSelect: (Sticker) -> Void
    @State private var stickers: [Sticker] = []

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 82), spacing: 12)], spacing: 12) {
                    ForEach(stickers) { sticker in
                        Button { onSelect(sticker) } label: {
                            CachedImage(url: AlcoveAPI.stickerURL(sticker.url)) { image in
                                image.resizable().scaledToFit()
                            } placeholder: {
                                ProgressView()
                            }
                            .frame(height: 82)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(16)
            }
            .navigationTitle("贴纸")
            .navigationBarTitleDisplayMode(.inline)
        }
        .task { stickers = (try? await AlcoveAPI.stickers()) ?? [] }
    }
}

/// 1015 她：「圆桌、工作室全部统一成主聊天我的气泡形状」——Sanctus 下跟聊天页同一个零件（收角那种，圆桌照旧实心不上玻璃），
/// 别的主题照旧实心圆角
private struct RoundtableBubbleShape: ViewModifier {
    let theme: AlcoveTheme
    let isUser: Bool
    @ViewBuilder
    func body(content: Content) -> some View {
        let fill = isUser ? theme.bubbleUser : theme.bubbleAI
        if theme.isTreehouse {
            content.modifier(TreehouseBubbleFill(isUser: isUser, fill: fill))
        } else {
            content.background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(fill))
        }
    }
}
