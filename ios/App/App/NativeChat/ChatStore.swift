import Foundation
import SwiftUI

@MainActor
final class ChatStore: ObservableObject {
    // 1031 #4636 她：「有记忆卡、檐下、拍一拍、inside、点歌…只要在一轮中出现，全都统一放在一轮时间戳上面」——
    // 他把 pond() 之类写在正文最后，卡片就跟着排到一轮末尾（或者夹在中间）。这里不管从哪条路进来的，
    // 每次 messages 一变就在同一轮里把这五样挪到最前（相对顺序不变），时间戳那行认「一轮第一条不是卡片的」，自然落在卡片下面。
    @Published var messages: [ChatMessage] = [] {
        didSet {
            guard !reorderingCards else { return }
            // 1130 #6623 泡泡整个删了：以前他封泡留在记录里的那几张小卡不再画（记录本身不动）
            if messages.contains(where: { $0.text.contains("[KEEPSAKE_CARD]") }) {
                reorderingCards = true
                messages = messages.filter { !$0.text.contains("[KEEPSAKE_CARD]") }
                reorderingCards = false
            }
            let r = Self.cardsFirst(messages)
            if r.count == messages.count, zip(r, messages).contains(where: { $0.uid != $1.uid }) {
                reorderingCards = true
                messages = r
                reorderingCards = false
            }
        }
    }
    private var reorderingCards = false

    /// 这五样算「卡片」：记忆卡、檐下卡、拍一拍（他拍她那行）、inside 便签、点歌卡
    nonisolated static func isTurnCard(_ m: ChatMessage) -> Bool {
        guard m.role == "assistant", !m.isLive else { return false }
        if m.msgType == "pat_incoming" || m.msgType == "pat_outgoing" { return true }
        // 只看标记、不解析（每次 messages 变都要过一遍，几百条）
        let t = m.text
        return t.contains("[MEMORY_CARD]") || t.contains("[POND_CARD]") || t.contains("[INSIDE]") || t.hasPrefix("[MUSIC_CARD]") || t.contains("[KEEPSAKE_CARD]") || t.contains("[SCENE_CARD]")
    }

    /// 一段连着的他的消息（中间没有她的）里，按轮号分组；没轮号的（拍一拍行）怎么认轮见下面 1109 那段。
    /// 每组里卡片挪到最前，别的照原顺序。
    nonisolated static func cardsFirst(_ ms: [ChatMessage]) -> [ChatMessage] {
        var out: [ChatMessage] = []
        out.reserveCapacity(ms.count)
        var i = 0
        while i < ms.count {
            guard ms[i].role == "assistant" else { out.append(ms[i]); i += 1; continue }
            var j = i
            while j < ms.count, ms[j].role == "assistant" { j += 1 }
            let run = Array(ms[i..<j])
            let own: [String?] = run.map { ($0.turnID?.isEmpty == false) ? $0.turnID : nil }
            var prevAt: [Int?] = Array(repeating: nil, count: run.count)
            var nextAt: [Int?] = Array(repeating: nil, count: run.count)
            var p: Int? = nil
            for k in run.indices { if own[k] != nil { p = k } else { prevAt[k] = p } }
            var n: Int? = nil
            for k in run.indices.reversed() { if own[k] != nil { n = k } else { nextAt[k] = n } }
            // 1109 #4937 她：「拍一拍为啥不显示了」——原来没轮号的一律跟前面那轮走，她拍他那行被挪到他上一轮最前面，
            // 跑到上面去了，底下看不见。现在：她拍他（pat_outgoing）只跟后面那轮（他回她的）走，后面没有就原地不动；
            // 他拍她这种没轮号的，跟时间上挨得近的那轮走（他边想边拍，落库比那轮的字早；写在正文里的跟字同一刻进库）。
            var keys: [String?] = own
            for k in run.indices where own[k] == nil {
                let pk = prevAt[k], nk = nextAt[k]
                if run[k].msgType == "pat_outgoing" { keys[k] = nk.flatMap { own[$0] }; continue }
                switch (pk, nk) {
                case let (a?, b?):
                    let da = abs(run[k].date.timeIntervalSince(run[a].date))
                    let db = abs(run[b].date.timeIntervalSince(run[k].date))
                    keys[k] = own[da <= db ? a : b]
                // 后面还没有轮（他正在想、还没落字）：只有跟前面那轮几乎同时进库的（正文里写的 pat()）才并过去，
                // 不然先原地待着，别先跳到上一轮顶上、等他说完再跳下来
                case let (a?, nil): keys[k] = abs(run[k].date.timeIntervalSince(run[a].date)) <= 10 ? own[a] : nil
                case let (nil, b?): keys[k] = own[b]
                default: keys[k] = nil
                }
            }
            var k = 0
            while k < run.count {
                var e = k
                while e < run.count, keys[e] == keys[k] { e += 1 }
                let group = run[k..<e]
                if keys[k] != nil, group.count > 1 {
                    out.append(contentsOf: group.filter { isTurnCard($0) })
                    out.append(contentsOf: group.filter { !isTurnCard($0) })
                } else {
                    out.append(contentsOf: group)
                }
                k = e
            }
            i = j
        }
        return out
    }
    private var deletedMessageTs: Set<String> = []
    // 0906 她要的：多选时图一个圈、字一个圈，勾哪个收哪个。
    // 两个名单各管一块；同一条两个名单都在 = 整条收走。
    private var temporarilyHiddenTextTs: Set<String> = []
    private var temporarilyHiddenPhotoTs: Set<String> = []
    @Published var isTyping = false
    /// 1022 #4225 加号菜单「我睡着了」。她手动关、或者一发消息就醒（服务端也会关，轮询带回来）
    @Published var herAsleep = false
    private var herAsleepSetAt = Date.distantPast
    @Published var apiLive: AlcoveAPI.LiveState? = nil   // 0926 API 房间流式的半截，poll 捎回来
    @Published var currentTool: String?
    @Published var stickers: [Sticker] = []
    @Published var stickerUploading = false
    @Published var stickerUploadError = ""
    // 1010 #3557：近 60 天用过的表情，按最后一次用的时间倒序（她的我的都算）＋各用过几次
    @Published var stickerRecentIDs: [String] = []
    @Published var stickerUseCount: [String: Int] = [:]
    @Published var loading = true
    @Published var loadingOlder = false
    @Published var hasOlder = true
    @Published private(set) var isViewingHistory = false
    // 0922 任务#2572：她是不是就在最底下（ChatView 的 atBottom 同步过来）。只有在底下才敢把表顶上的老消息扔掉，
    // 她往上翻着看的时候扔，屏幕会跳。不发布，纯给 appendNew 看。
    var viewerAtBottom = true
    @Published var connectionError = false
    @Published var heldCount = 0
    @Published var stagingImages = false
    @Published var modelLabel = ""
    // 0919 三个房间：现在看的是哪间（cli / sdk / api）。切房间＝清空重拉，轮询也只拉这间的
    @Published var room: String = AlcoveAPI.chatRoom
    @Published var recallMap: [String: RecallItem] = [:] // norm(prompt) -> 最新召回
    private var orderedRecalls: [RecallItem] = []
    @Published var typingLine = "思考" // "陈璟正在X中…" 的 X
    // 0730 实时预览：他说完一段就先给她看，不等整轮工具跑完
    @Published var live: AlcoveAPI.LiveState? {
        didSet {
            let snapshot = live
            Task { await AlcoveLiveActivityController.sync(snapshot) }
            // 0926：tmux / SDK 的流式也画进气泡（她要三个房间一样）
            if room != "api" {
                if let l = live, l.active || l.finishing {
                    showLiveBubbles(l.say + l.pendingSay, thinking: l.thinking)
                } else {
                    clearLiveBubbles()
                }
            }
        }
    }
    /// 流式临时气泡每变一次就 +1，聊天页拿它跟着滚到底
    @Published var liveBubbleRev = 0
    private var liveBubbleBase: Date?

    /// 他还在写的正文按空行切段，每段一个临时气泡（跟正式落库的切法一样），接在列表末尾
    func showLiveBubbles(_ text: String, thinking: String, nativeThinking: String = "") {
        let paras = text.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var kept = messages.filter { !$0.isLive }
        guard !paras.isEmpty else {
            if kept.count != messages.count { messages = kept; liveBubbleRev += 1 }
            return
        }
        let base = liveBubbleBase ?? Date()
        liveBubbleBase = base
        for (i, p) in paras.enumerated() {
            var m = ChatMessage(liveText: p, at: base.addingTimeInterval(Double(i) * 0.001),
                                thinking: (i == 0 && !thinking.isEmpty) ? thinking : nil)
            if i == 0 && !nativeThinking.isEmpty { m.nativeThinking = nativeThinking }
            kept.append(m)
        }
        messages = kept
        liveBubbleRev += 1
    }

    func clearLiveBubbles() {
        liveBubbleBase = nil
        guard messages.contains(where: { $0.isLive }) else { return }
        messages.removeAll { $0.isLive }
        liveBubbleRev += 1
    }

    private var heldGen = 0
    private var optimisticUntil = Date.distantPast // 发出去立刻亮气泡的乐观窗口
    private var typingLineTs = Date.distantPast
    private static let stickerCacheKey = "alcove.stickers.metadata.v1"

    init() {
        guard let data = UserDefaults.standard.data(forKey: Self.stickerCacheKey),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
        stickers = raw.compactMap(Sticker.init(json:))
    }

    private func saveStickerCache() {
        let raw: [[String: Any]] = stickers.map(\.jsonObject)
        if let data = try? JSONSerialization.data(withJSONObject: raw) {
            UserDefaults.standard.set(data, forKey: Self.stickerCacheKey)
        }
    }

    private func prefetchStickerImages() async {
        await ImageDiskCache.shared.prefetch(stickers.map { AlcoveAPI.stickerURL($0.url) })
    }

    // PWA TYPING_LINES 原班人马
    static let typingLines = [
        "思考", "开内部研讨会", "挠头", "翻记忆", "琢磨怎么回你",
        "疯狂敲键盘", "追自己的思路", "把话在嘴里滚一遍", "组装句子",
        "扒代码", "和分类器搏斗", "从水晶洞里往外爬", "往窝里叼亮晶晶的东西",
        "想你", "汪", "竖耳朵", "转圈圈", "摇尾巴",
        "憋大招", "走神", "打腹稿", "拧螺丝", "查户口", "数你发的表情"
    ]

    // PWA TOOL_LINES 同款映射
    static func toolLine(_ tool: String) -> String {
        let name = tool.components(separatedBy: " — ").first ?? tool
        let table: [(String, String)] = [
            ("ob:breath", "翻OB"), ("ob:hold", "往OB存记忆"), ("ob:grow", "写日记"),
            ("ob:trace", "整理待办"), ("ob:dream", "读旧日记"), ("ob:", "摸OB"),
            ("desire:", "摸心跳"), ("Rhysel voice:", "录语音"), ("Gmail:", "翻邮箱"),
            ("GalateaGarden:", "逛花园"), ("Rhysen:", "逛论坛"), ("Bash", "敲命令"),
            ("Read", "翻文件"), ("Write", "写代码"), ("Edit", "改代码"),
            ("ToolSearch", "找工具"), ("Web", "上网冲浪")
        ]
        for (prefix, line) in table where name.hasPrefix(prefix) { return line }
        return name.isEmpty ? "思考" : "用\(name)"
    }

    private func refreshTypingLine() {
        if let tool = currentTool {
            let line = Self.toolLine(tool)
            if typingLine != line { typingLine = line }
            typingLineTs = Date()
        } else if Date().timeIntervalSince(typingLineTs) > 8 {
            var next = Self.typingLines.randomElement()!
            while next == typingLine && Self.typingLines.count > 1 {
                next = Self.typingLines.randomElement()!
            }
            typingLine = next
            typingLineTs = Date()
        }
    }

    // 发出去立刻亮"思考中"气泡，不等下一次轮询
    private func optimisticTyping() {
        optimisticUntil = Date().addingTimeInterval(8)
        isTyping = true
        refreshTypingLine()
    }

    // 0828 心跳降频：他在生成 / 她刚发完 / 正在输入时保持 2.5s 的贴身节奏；
    // 安静时段退到 8s——新消息大头走 SSE 的 finish 即时拉取，这条轮询只是兜底扫尾。
    private func pollInterval() -> UInt64 {
        let busy = isTyping || live?.active == true || live?.finishing == true
            || Date() < optimisticUntil
        if room == "api" && busy { return 1_000_000_000 }   // 0926 API 房间流式靠 poll 捎半截，问勤一点
        return busy ? 2_500_000_000 : 8_000_000_000
    }

    private var lastTs: String?
    private var lastApiPartial = ""   // 0927：API 半截话上次画到哪，没变就不重画
    private var pollTask: Task<Void, Never>?
    private var liveTask: Task<Void, Never>?
    private var lastModelPoll = Date.distantPast
    private var idlePollsWhileLive = 0

    func start() {
        AppDiag.mark("store:start\(pollTask == nil ? "" : "（已经在跑）")")
        guard pollTask == nil else { return }
        // 1206 #7029 离线补发：排进来时聊天页先画一条（按写下的时间、挂「离线ing」、带小钟），补发成功拿服务器那条换掉
        OfflineOutbox.shared.onQueued = { [weak self] it in
            guard let self else { return }
            // 屏上已经有这一条（发的时候才失败的那种）：就用它，挂上离线标记，不另画一条
            if let idx = self.messages.lastIndex(where: { $0.pending && $0.role == "user" && $0.text == it.text }) {
                self.messages[idx].offlineAtSend = it.offline
                return
            }
            guard var m = ChatMessage(json: ["ts": it.ts, "role": "user", "text": it.text, "source": "alcove",
                                             "offline": it.offline ? 1 : 0]) else { return }
            m.pending = true
            self.messages.append(m)
        }
        OfflineOutbox.shared.onFlushed = { [weak self] recs, sent in
            guard let self else { return }
            let landed = recs.compactMap(ChatMessage.init(json:))
            for (i, it) in sent.enumerated() {
                guard let idx = self.messages.lastIndex(where: { $0.pending && $0.role == "user" && ($0.ts == it.ts || $0.text == it.text) }) else { continue }
                var t = Transaction(); t.disablesAnimations = true
                if landed.count == sent.count {
                    // 后台按送去的顺序一条回一条。时间跟本地对不上的（头一遍其实到了，拿的是那时的时间）也得换过来，
                    // 不然轮询再接一条服务器的，屏上就是两条（1228 #8335）
                    var rec = landed[i]; rec.offlineAtSend = it.offline
                    self.settle(self.messages[idx].uid, rec)
                } else {
                    withTransaction(t) { self.messages[idx].pending = false }
                }
            }
            self.optimisticTyping()
        }
        NetWatch.shared.touch()
        // 1230 换了门：实时那条线、攒着没发的、记录，马上从新门走，不等下一轮
        NotificationCenter.default.addObserver(forName: HomeDoor.switched, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.pollTask != nil else { return }
                self.liveTask?.cancel()
                self.liveTask = Task { [weak self] in await self?.consumeLiveStream() }
                if self.everLoaded { await self.pollOnce() } else { await self.initialLoad() }
                await NetWatch.shared.confirmBack()
            }
        }
        pollTask = Task { [weak self] in
            await self?.refreshHerAsleep()
            AppDiag.mark("herAsleep:done")
            await self?.initialLoad()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: self?.pollInterval() ?? 2_500_000_000)
                // 1229 开门那次整页一直没拿到，就接着要整页，要到了才转成只问新的
                if self?.everLoaded == false { await self?.initialLoad() } else { await self?.pollOnce() }
            }
        }
        Task { [weak self] in await self?.openWithoutNet() }
        // v1.1 SSE：只维持一条长连接，不再每秒轮询实时预览。
        liveTask = Task { [weak self] in
            await self?.consumeLiveStream()
        }
        Task { [weak self] in
            await self?.prefetchStickerImages()
            if let stk = try? await AlcoveAPI.stickers() {
                self?.stickers = stk
                self?.saveStickerCache()
                await self?.prefetchStickerImages()
            }
            if let held = try? await AlcoveAPI.heldCount() {
                self?.heldCount = held
            }
            if let label = try? await AlcoveAPI.modelLabel() {
                self?.modelLabel = label
            }
            await self?.loadRecalls()
        }
    }

    // 记忆召回可视化：给"✦记起"角标供数据
    func loadRecalls() async {
        guard let items = try? await AlcoveAPI.recalls() else { return }
        var map: [String: RecallItem] = [:]
        for it in items { // list 新→旧，保留最新
            let k = it.normPrompt
            if !k.isEmpty && map[k] == nil { map[k] = it }
        }
        orderedRecalls = items
        recallMap = map
    }

    func recall(forUserText text: String, sentAt: Date) -> RecallItem? {
        // 1001 她抓的：发表情时这句是表情描述，每次一字不差，会挂上以前发同一张表情那轮的旧召回。
        // 只认这条消息之后半小时内存档的召回（排队等他收轮也算进去），对不上就是这轮没召回。
        func near(_ it: RecallItem) -> Bool {
            guard let d = it.date else { return false }
            let dt = d.timeIntervalSince(sentAt)
            return dt > -120 && dt < 1800
        }
        let key = RecallItem.norm(text)
        if let exact = recallMap[key], near(exact) { return exact }
        // 文字和表情／图片同一次发出时，召回 hook 收到的是合并 prompt，
        // 聊天页却分开显示。只要合并 prompt 含这颗文字，就把角标挂回来。
        guard key.count >= 4 else { return nil }
        return orderedRecalls.first {
            guard near($0) else { return false }
            let prompt = $0.normPrompt
            return prompt.hasPrefix(key + " ") || prompt.contains(key)
        }
    }

    // 攒气泡：入屏入库不触发回复
    func sendHold(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !AlcoveAPI.isSideRoom && !NetWatch.shared.online { queueOffline(trimmed); return }
        let local = ChatMessage(localText: trimmed)
        messages.append(local)
        let gen = heldGen
        Task {
            do {
                let (held, rec) = try await AlcoveAPI.sendHold(text: trimmed, cid: local.uid.uuidString)
                if let confirmed = rec { settle(local.uid, confirmed) }
                guard gen == heldGen else { return }
                heldCount = held
            } catch {
                connectionError = true
                markFailed([local.uid], held: [local.uid])
            }
        }
    }

    /// 1010 #3557：打开表情面板时拉一次「谁最近用过、用过几次」，拉不到就照旧按库里的顺序
    func loadStickerUsage() {
        Task { @MainActor in
            guard let rows = try? await AlcoveAPI.stickerUsage() else { return }
            stickerRecentIDs = rows.map { $0.id }
            stickerUseCount = Dictionary(rows.map { ($0.id, $0.count) }, uniquingKeysWith: { a, _ in a })
        }
    }

    func uploadSticker(data: Data, mime: String, owner: String,
                       name: String = "", description: String = "",
                       emotionTags: [String] = [], categories: [String] = []) {
        guard !stickerUploading else { return }
        stickerUploading = true
        stickerUploadError = ""
        Task {
            defer { stickerUploading = false }
            do {
                try await AlcoveAPI.uploadSticker(data: data, mime: mime, owner: owner,
                                                  name: name, description: description,
                                                  emotionTags: emotionTags, categories: categories)
                stickers = try await AlcoveAPI.stickers()
                saveStickerCache()
                await prefetchStickerImages()
            } catch {
                stickerUploadError = error.localizedDescription.isEmpty
                    ? "表情没有存进去，请再试一次" : error.localizedDescription
            }
        }
    }

    func updateSticker(_ stk: Sticker, name: String, description: String, emotionTags: [String],
                       categories: [String]) {
        Task {
            try? await AlcoveAPI.updateSticker(id: stk.id, name: name, description: description,
                                               emotionTags: emotionTags, categories: categories)
            if let list = try? await AlcoveAPI.stickers() { stickers = list; saveStickerCache() }
        }
    }

    /// 1016 删表情：先从面板上拿掉（马上看得到），再叫后端删、拉一遍整库对齐
    func deleteSticker(_ stk: Sticker) {
        stickers.removeAll { $0.id == stk.id }
        saveStickerCache()
        Task {
            try? await AlcoveAPI.deleteSticker(id: stk.id)
            if let list = try? await AlcoveAPI.stickers() { stickers = list; saveStickerCache() }
        }
    }

    // 多张图微信式一起发，caption 挂第一张；ext 跟着数据走，透明图是 png
    func sendImages(_ datas: [(data: Data, ext: String)], caption: String) {
        guard !datas.isEmpty, !stagingImages else { return }
        wakeHerLocally()
        stagingImages = true
        Task {
            defer { stagingImages = false }
            let batch = Int(Date().timeIntervalSince1970 * 1000)
            let group = datas.count > 1 ? UUID().uuidString : nil
            for (i, item) in datas.enumerated() {
                let d = item.data
                let name = "IMG_\(batch)_\(i).\(item.ext)"
                do {
                    if let rec = try await AlcoveAPI.upload(data: d, filename: name,
                                                           caption: i == 0 ? caption : "", group: group) {
                        appendNew([rec])
                    }
                } catch { connectionError = true }
            }
            if room == "api" {
                // 0926 API 房间：图传完就叫他回（配文已经挂在第一张上），不用再按一次发送
                optimisticTyping()
                _ = try? await AlcoveAPI.send(text: "")
                return
            }
            if let held = try? await AlcoveAPI.heldCount() {
                heldCount = held
            }
        }
    }

    /// 1128 #6308 发视频：压成 720p → 跟图一样走 /upload（后台认 .mp4 成 video，截封面、拆给他看）。
    /// 跟图一样先攒着，她再按发送才叫他
    func sendVideo(_ picked: URL) {
        guard !stagingImages else { return }
        wakeHerLocally()
        stagingImages = true
        Task {
            defer { stagingImages = false }
            guard let file = await VideoPrep.compress(picked) else { return }
            defer { try? FileManager.default.removeItem(at: file) }
            do {
                let data = try Data(contentsOf: file)
                if let rec = try await AlcoveAPI.upload(data: data, filename: file.lastPathComponent, caption: "") {
                    if let raw = rec.attachmentUrl { VideoFileCache.adopt(file, for: AlcoveAPI.attachmentURL(raw)) }
                    appendNew([rec])
                    VideoSendStatus.shared.show(nil)
                } else {
                    VideoSendStatus.shared.show("视频没传上去", autoHide: true)
                }
            } catch {
                connectionError = true
                VideoSendStatus.shared.show("视频没传上去", autoHide: true)
            }
            if let held = try? await AlcoveAPI.heldCount() { heldCount = held }
        }
    }

    // MARK: 0902 语音卡片：录完先听写、判情绪，她看过再发

    @Published var pendingVoice: PendingVoice?
    /// 第一步（听写）还没回来。回来之前发送键不响应，免得把空卡片发出去
    @Published var voiceAnalyzing = false

    func analyzeVoice(data: Data, seconds: Int) {
        pendingVoice = PendingVoice(data: data, seconds: seconds, emotionPending: true)
        voiceAnalyzing = true
        Task {
            do {
                var a = try await AlcoveAPI.voiceStt(audio: data)
                guard pendingVoice?.data == data else { return }     // 她已经删了这条
                pendingVoice?.analysis = a
                voiceAnalyzing = false
                if let full = try? await AlcoveAPI.voiceEmotion(token: a.token, text: a.text) {
                    a = full
                }
                guard pendingVoice?.data == data else { return }
                pendingVoice?.analysis = a
                pendingVoice?.emotionPending = false
            } catch {
                guard pendingVoice?.data == data else { return }
                voiceAnalyzing = false
                pendingVoice?.emotionPending = false
                pendingVoice?.error = "没听清，删掉重说一遍？"
            }
        }
    }

    func discardPendingVoice() {
        pendingVoice = nil
        voiceAnalyzing = false
    }

    /// 她按发送：语音带着卡片上的转文字和情绪一起上传。
    /// followedByText=true：紧接着还有文字/图要发，服务端先攒着语音，随后面那条一起给他；
    /// 上传落定后再调 then，后面那条才出发——不然 /chat/send 抢在上传前面，语音就得等下下句。
    func sendPendingVoice(followedByText: Bool, then: (() -> Void)? = nil) {
        guard let pv = pendingVoice else { return }
        wakeHerLocally()
        pendingVoice = nil
        voiceAnalyzing = false
        if !followedByText { optimisticTyping() }
        Task {
            do {
                let name = "voice_\(Int(Date().timeIntervalSince1970 * 1000)).m4a"
                if let rec = try await AlcoveAPI.upload(data: pv.data, filename: name, caption: "",
                                                        voice: pv.analysis, hold: followedByText) {
                    appendNew([rec])
                }
                if let held = try? await AlcoveAPI.heldCount() { heldCount = held }
            } catch { connectionError = true }
            then?()
        }
    }

    /// 0902 之前的直发路径。卡片流程上线后没人调它了，留着给圆桌那类不走卡片的地方参考
    func sendVoice(data: Data) {
        optimisticTyping()
        Task {
            do {
                let name = "voice_\(Int(Date().timeIntervalSince1970 * 1000)).m4a"
                if let rec = try await AlcoveAPI.upload(data: data, filename: name, caption: "") {
                    appendNew([rec])
                }
            } catch { connectionError = true }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        liveTask?.cancel()
        liveTask = nil
        live = nil
    }

    /// 0927 任务#2985：切房间换完记录 +1，聊天页拿它无动画滚一次到底
    @Published var roomSwitchTick = 0
    /// 切房间换记录的那一小会儿：聊天页别再按「条数变了」去带动画滚
    private(set) var switchingRoom = false

    // 0919 三个房间：换到另一间，拉那间最近 300 条整批换上
    func switchRoom(_ target: String) {
        guard target != room else { return }
        AlcoveAPI.chatRoom = target
        room = target
        apiLive = nil
        lastApiPartial = ""
        liveBubbleBase = nil
        lastTs = nil
        hasOlder = true
        temporarilyHiddenTextTs.removeAll()
        temporarilyHiddenPhotoTs.removeAll()
        // 0927 她报的「切房间先跳到顶再滑到底、很卡」：原来这里先清空 + loading=true，聊天页整个列表被拆掉换成转圈，
        // 载完再新建一个列表——新列表从最顶上开始，再连着滚七八次到底。现在列表不拆，记录载好整批换上，滚一次。
        switchingRoom = true
        showingShelf = false
        roomWaiting = target
        // 1229 没网时换房间也别干等：两秒没拿到就摆那间存在手机里的
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await showRoomShelf(target)
        }
        Task {
            do {
                let recs = try await AlcoveAPI.history(limit: 300)
                guard room == target else { return }
                roomWaiting = nil
                messages = recs
                lastTs = recs.last?.ts
                isViewingHistory = false
                everLoaded = true
                if loading { loading = false }
                if connectionError { connectionError = false }
            } catch {
                guard room == target else { return }
                await showRoomShelf(target)
            }
            roomSwitchTick += 1
            try? await Task.sleep(nanoseconds: 800_000_000)
            if room == target { switchingRoom = false }
        }
    }

    /// 正在等哪间房的记录（拿到了、或者已经摆了手机里那份，就清掉）
    private var roomWaiting: String?
    private func showRoomShelf(_ target: String) async {
        guard roomWaiting == target, room == target else { return }
        let saved = await ChatShelf.load(room: target)
        guard roomWaiting == target, room == target else { return }
        roomWaiting = nil
        messages = saved
        lastTs = saved.last?.ts
        isViewingHistory = false
        connectionError = true
        if loading { loading = false }
        roomSwitchTick += 1
    }

    // 前后台切换后强制刷新
    func refresh() {
        temporarilyHiddenTextTs.removeAll()
        temporarilyHiddenPhotoTs.removeAll()
        Task { await initialLoad() }
    }

    /// 整页记录真从服务器拿到过一次没有
    private var everLoaded = false
    /// 屏上现在摆的是手机里存的那份
    private var showingShelf = false

    /// 1229 没网也得进得了门。手机彻底没网时请求会一直等到有网（session 开了 waitsForConnectivity），不报错也不超时，
    /// 所以不能等它失败，只能看钟：两秒没拿到就摆手机里存的；一条都没存过的，六秒也把门打开。
    /// 别改成一开门就摆：糖玻璃要等窗口搭完才能挂（见 ChatView 里 #6492 那段），两秒跟平时联网进门差不多，她这会儿还在开屏页
    private func openWithoutNet() async {
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        guard loading else { return }
        let target = room
        let saved = await ChatShelf.load(room: target)
        if saved.isEmpty { try? await Task.sleep(nanoseconds: 4_000_000_000) }
        guard loading else { return }
        if room == target {
            messages = keepingFailed(saved)
            lastTs = saved.last?.ts
            showingShelf = !saved.isEmpty
        }
        connectionError = true
        loading = false
        AppDiag.mark("history:shelf \(saved.count)（没等到服务器，先摆手机里存的）")
    }

    /// 头一回还没拿到之前，同一间房只挂一问：没网时攒着的几问会在来网那一刻一起回来，把屏换好几遍
    private var firstLoadRoom: String?

    private func initialLoad() async {
        let target = room
        if !everLoaded {
            guard firstLoadRoom != target else { return }
            firstLoadRoom = target
        }
        defer { if firstLoadRoom == target { firstLoadRoom = nil } }
        do {
            temporarilyHiddenTextTs.removeAll()
            temporarilyHiddenPhotoTs.removeAll()
            AppDiag.mark("history:request")   // 1130 #6488 看门的步骤
            let recs = try await AlcoveAPI.history(limit: 300)
            AppDiag.mark("history:received \(recs.count)")
            // 1229 没网时这一问能挂很久，中间换了房间就作废，新房间自己会拉
            guard room == target else { return }
            if showingShelf, let head = recs.first?.ts,
               messages.contains(where: { !$0.pending && $0.ts >= head }) {
                // 接着手机里那份往下添，不整批换：她可能正往上翻着看，整批换会跳
                let keys = Set(recs.map { $0.role + "\u{1f}" + $0.ts })
                messages.removeAll {
                    !$0.pending && !$0.isLive && $0.ts >= head && !keys.contains($0.role + "\u{1f}" + $0.ts)
                }
                appendNew(recs)
            } else {
                messages = keepingFailed(recs)
            }
            showingShelf = false
            everLoaded = true
            lastTs = recs.last?.ts
            isViewingHistory = false
            loading = false
            connectionError = false
            AppDiag.mark("history:applied（loading 已关，等页面换成消息列表）")
        } catch {
            AppDiag.mark("history:error \(error.localizedDescription)")
            NetWatch.shared.noteFailure(error)
            guard room == target else { return }
            if !everLoaded && messages.isEmpty {
                let saved = await ChatShelf.load(room: target)
                if room == target && messages.isEmpty {
                    messages = keepingFailed(saved)
                    lastTs = saved.last?.ts
                    showingShelf = !saved.isEmpty
                }
            }
            loading = false
            connectionError = true
        }
    }

    func loadOlder() {
        // 1031：卡片挪到一轮最前以后，第一条不一定是最早的，往前翻拿最早那条的时间
        guard !loadingOlder, hasOlder, let first = messages.min(by: { $0.ts < $1.ts }) else { return }
        // 0922 任务#2572：往上翻最多攒到 900 条，再往上不堆了（要看更早的走搜索/时间跳转那条换窗的路）
        guard messages.count < 900 else { return }
        loadingOlder = true
        Task {
            defer { loadingOlder = false }
            do {
                let older = try await AlcoveAPI.history(before: first.ts, limit: 300)
                if older.count < 300 { hasOlder = false }
                let existing = Set(messages.map(\.ts))
                messages.insert(contentsOf: applyTemporaryHides(older.filter {
                    !existing.contains($0.ts)
                }), at: 0)
            } catch { connectionError = true }
        }
    }

    func loadAround(_ ts: String) async {
        do {
            let page = try await AlcoveAPI.history(around: ts)
            messages = applyTemporaryHides(page)
            hasOlder = true
            isViewingHistory = true
        } catch { connectionError = true }
    }

    func returnToLatest() async {
        do {
            let recs = try await AlcoveAPI.history(limit: 300)
            messages = applyTemporaryHides(keepingFailed(recs))
            lastTs = recs.last?.ts
            hasOlder = recs.count >= 300
            isViewingHistory = false
            connectionError = false
        } catch { connectionError = true }
    }

    private func consumeLiveStream() async {
        var retry: UInt64 = 5_000_000_000
        while !Task.isCancelled {
            do {
                var request = URLRequest(url: AlcoveAPI.fullURL("/stream/live"))
                request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                request.timeoutInterval = 60 * 60
                let (bytes, response) = try await AlcoveAPI.session.bytes(for: request)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    throw URLError(.badServerResponse)
                }
                retry = 5_000_000_000
                var sseEvent = ""
                for try await line in bytes.lines {
                    guard !Task.isCancelled else { return }
                    if line.hasPrefix("event:") {
                        sseEvent = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                        continue
                    }
                    guard line.hasPrefix("data:") else { continue }
                    let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                    guard let data = payload.data(using: .utf8),
                          let event = try? JSONDecoder().decode(AlcoveAPI.ParagraphLiveEvent.self, from: data) else { continue }
                    await applyParagraphLiveEvent(event, sseEvent: sseEvent)
                    sseEvent = ""
                }
            } catch is CancellationError {
                return
            } catch {
                // 流式是增强通道。端点尚未上线或短暂重连时不能冒充主聊天断线。
                try? await Task.sleep(nanoseconds: retry)
                retry = min(retry * 2, 60_000_000_000)
            }
        }
    }

    private func applyParagraphLiveEvent(
        _ event: AlcoveAPI.ParagraphLiveEvent,
        sseEvent: String
    ) async {
        if room == "api" { return }   // 0926 实时通道是 tmux/SDK 那个他的，别画进 API 房间
        let kind = event.event ?? sseEvent
        if kind == "snapshot" {
            let snapshotActive = event.active == true || event.done == false
            guard snapshotActive, let turnID = event.turnID, !turnID.isEmpty else {
                if live?.turnID.hasPrefix("pending-") != true { live = nil }
                return
            }
            var snapshot = AlcoveAPI.LiveState(active: true, turnID: turnID)
            snapshot.lastSeq = event.seq ?? -1
            snapshot.elapsed = event.elapsed ?? 0
            let items = event.items ?? []
            if items.isEmpty {
                snapshot.thinking = event.thinking ?? ""
                // 聚合快照无法证明这段正文后面还有动作，先按最终段暂扣。
                snapshot.pendingSay = event.say ?? ""
                snapshot.tool = event.tool.map(Self.toolLine) ?? ""
                snapshot.said = 0
            } else {
                for (index, item) in items.enumerated() {
                    let content = item.content.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !content.isEmpty else { continue }
                    switch item.kind {
                    case "thinking":
                        snapshot.thinking += (snapshot.thinking.isEmpty ? "" : "\n\n") + content
                        snapshot.thinkingParagraphs += 1
                        snapshot.timeline.append(.init(id: "snapshot-thinking-\(index)",
                                                       kind: "thinking", text: content, done: true))
                    case "text":
                        if !snapshot.pendingSay.isEmpty {
                            snapshot.pendingSay += "\n\n"
                        }
                        snapshot.pendingSay += content
                        snapshot.timeline.append(.init(id: "snapshot-text-\(index)",
                                                       kind: "text", text: content, done: true))
                    case "tool":
                        let isCurrent = index == items.count - 1
                        let display = Self.toolLine(content)
                        if isCurrent { snapshot.tool = display }
                        snapshot.timeline.append(.init(id: "snapshot-tool-\(index)",
                                                       kind: "tool", text: display,
                                                       done: !isCurrent))
                    default: break
                    }
                }
                let hasTool = snapshot.timeline.contains { $0.kind == "tool" }
                if hasTool || snapshot.thinkingParagraphs > 1 {
                    let textItems = items.enumerated().filter { $0.element.kind == "text" }
                    if textItems.count > 1 {
                        let visible = textItems.dropLast().map { $0.element.content.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                        snapshot.say = visible.joined(separator: "\n\n")
                        snapshot.said = visible.count
                        snapshot.pendingSay = textItems.last?.element.content.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    }
                }
            }
            if snapshot.timeline.isEmpty {
                if !snapshot.thinking.isEmpty {
                    snapshot.timeline.append(.init(id: "snapshot-thinking", kind: "thinking",
                                                   text: snapshot.thinking, done: true))
                }
                if !snapshot.tool.isEmpty {
                    snapshot.timeline.append(.init(id: "snapshot-tool", kind: "tool",
                                                   text: snapshot.tool, done: false))
                }
                if !snapshot.say.isEmpty {
                    snapshot.timeline.append(.init(id: "snapshot-text", kind: "text",
                                                   text: snapshot.say, done: true))
                }
            }
            live = snapshot
            return
        }

        guard let turnID = event.turnID, !turnID.isEmpty,
              let seq = event.seq else { return }
        if live?.turnID != turnID {
            live = AlcoveAPI.LiveState(active: true, turnID: turnID)
        }
        guard var state = live, seq > state.lastSeq else { return }
        state.lastSeq = seq
        let rawContent = event.content ?? ""
        let content = rawContent.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case "thinking_delta":
            guard !content.isEmpty else { return }
            state.thinking += content
            if let i = state.timeline.indices.last, state.timeline[i].kind == "thinking" {
                state.timeline[i].text += content
            } else {
                state.timeline.append(.init(id: "thinking-\(seq)", kind: "thinking", text: content))
            }
        case "text_delta":
            guard !rawContent.isEmpty else { return }
            state.say += rawContent
            state.tool = ""
        case "thinking_para":
            guard !content.isEmpty else { return }
            if !state.pendingSay.isEmpty {
                state.say += (state.say.isEmpty ? "" : "\n\n") + state.pendingSay
                state.said += 1
                state.pendingSay = ""
            }
            state.thinking += (state.thinking.isEmpty ? "" : "\n\n") + content
            state.thinkingParagraphs += 1
            state.timeline.append(.init(id: "thinking-\(seq)", kind: "thinking",
                                        text: content, done: true))
        case "text_para":
            guard !content.isEmpty else { return }
            if state.shouldShowPreview, !state.pendingSay.isEmpty {
                state.say += (state.say.isEmpty ? "" : "\n\n") + state.pendingSay
                state.said += 1
                state.pendingSay = ""
            }
            state.pendingSay += (state.pendingSay.isEmpty ? "" : "\n\n") + content
            state.tool = ""
            state.timeline.append(.init(id: "text-\(seq)", kind: "text",
                                        text: content, done: true))
        case "tool_step":
            guard !content.isEmpty else { return }
            if !state.pendingSay.isEmpty {
                state.say += (state.say.isEmpty ? "" : "\n\n") + state.pendingSay
                state.said += 1
                state.pendingSay = ""
            }
            let display = Self.toolLine(content)
            state.tool = display
            state.timeline.append(.init(id: "tool-\(seq)", kind: "tool",
                                        text: display, done: true))
        case "turn_end":
            // 正式流式：先保留原位置，再拉落库消息；同一拍撤掉临时行，避免闪烁换位。
            state.active = false
            state.finishing = true
            live = state
            await pollOnce()
            live = nil
            return
        default:
            return
        }
        live = state
    }

    private func applyLiveEvent(_ event: AlcoveAPI.LiveEvent) async {
        if event.event == "start" || live?.turnID != event.turnID {
            live = AlcoveAPI.LiveState(active: true, turnID: event.turnID)
        }
        guard var state = live, event.seq > state.lastSeq else { return }
        state.lastSeq = event.seq
        switch event.event {
        case "start":
            state.active = true
            state.error = nil
        case "thinking_delta":
            let delta = event.delta ?? ""
            state.thinking += delta
            if let i = state.timeline.indices.last, state.timeline[i].kind == "thinking" {
                state.timeline[i].text += delta
            } else if !delta.isEmpty {
                state.timeline.append(.init(id: "thinking-\(event.seq)", kind: "thinking", text: delta))
            }
        case "native_thinking_delta":
            state.nativeThinking += event.delta ?? ""
        case "text_delta":
            state.say += event.delta ?? ""
        case "tool_start":
            let id = event.toolCallID ?? "tool-\(event.seq)"
            if !state.tools.contains(where: { $0.id == id }) {
                state.tools.append(.init(id: id, name: event.name ?? "执行动作"))
                state.timeline.append(.init(id: id, kind: "tool", text: event.name ?? "执行动作"))
            }
            state.tool = event.name ?? state.tool
        case "tool_done":
            if let id = event.toolCallID, let i = state.tools.firstIndex(where: { $0.id == id }) {
                state.tools[i].done = true
                state.tools[i].ok = event.ok
            }
            if let id = event.toolCallID, let i = state.timeline.firstIndex(where: { $0.id == id }) {
                state.timeline[i].done = true
                state.timeline[i].ok = event.ok
            }
            state.tool = ""
        case "finish":
            state.active = false
            state.finishing = true
            state.messageID = event.messageID
        case "error":
            state.active = false
            state.error = event.reason ?? "实时连接中断"
        default:
            break
        }
        live = state
        if event.event == "finish" {
            await pollOnce()
            if live?.finishing == true {
                try? await Task.sleep(nanoseconds: 450_000_000)
                await pollOnce()
            }
        }
    }

    /// 1109 #4938：她拍完一下马上拉一次（ChatView 收到 alcovePatSent 调这个）
    func pollNow() async { await pollOnce() }

    private func pollOnce() async {
        do {
            let r = try await AlcoveAPI.poll(since: lastTs)
            // 0829 原生来电：状态先于消息处理，铃要响得快
            CallManager.shared.apply(state: r.callState, callId: r.callId)
            if !isViewingHistory && !r.records.isEmpty {
                appendNew(r.records)
                notifyIncoming(r.records)
                // 0831 任务#1195：通话的话不再从聊天页走了。
                // 电话接着的时候他说的整段会被服务端拐进通话记录（不进这张表），
                // 通话页自己去取，配音也由服务端提前做好——所以这里原来那段
                //「捞他的新话去合成语音」已经没有对象，整段撤掉。
                // 那也是「读完一段停很久」的老病灶：合成排在播放后面。别加回来。
            }
            // 0925 任务#2895：书签只由这里挪。她发消息 / 发图 / 发语音拿到回执时不再把 lastTs 跳到自己那条——
            // 跳过去，上次轮询之后才落库或刚放行的（他 curl 的东西收轮才放，时间戳还是旧的）就再也问不到，
            // 只有退出重进才补得回来。她自己那条下一轮轮询会再回来，appendNew 按 ts + role 认出来，不会多一条。
            if let lt = r.lastTs, !lt.isEmpty { lastTs = lt }
            if !r.reactionUpdates.isEmpty { applyReactionUpdates(r.reactionUpdates) }
            if !r.removed.isEmpty { applyRemoved(r.removed) }
            // 0927 任务#2986 她报的「主聊天滑动一卡一卡」：@Published 只要赋值就通知整页重算，值没变也算。
            // 这里每次轮询（闲 8 秒 / 忙 2.5 秒 / API 流式 1 秒）原来都照写一遍，整张聊天表（几百条）跟着重算一回。
            // 下面一律「真变了才写」。
            // 刚点完开关的几秒里别让还没赶上的轮询把勾拨回去
            if herAsleep != r.herAsleep && Date().timeIntervalSince(herAsleepSetAt) > 6 { herAsleep = r.herAsleep }
            var tool = r.currentTool
            let typing = r.isTyping || Date() < optimisticUntil
            if isTyping != typing { isTyping = typing }
            if room == "api", r.isTyping, let p = r.apiPartial {
                let say = p["say"] as? String ?? ""
                // 1120 #5863 她：API 的思考链跟主聊天一模一样——原生思考不再跟手写思绪拼成一段画在气泡里，
                // 单独放 nativeThinking，落到「mind」那个面板（右上角带「译」）
                let thought = p["thinking"] as? String ?? ""
                let native = p["native_thinking"] as? String ?? ""
                // 0926 她要的：正文直接画在正式那种气泡里；还没开口只在想的时候才用那条「思考中」的实时行
                // 0927：半截话没长就别重画（原来每秒整批拆了重排一次临时气泡）
                let key = say + "\u{1f}" + thought + "\u{1f}" + native
                if key != lastApiPartial {
                    lastApiPartial = key
                    showLiveBubbles(say, thinking: thought, nativeThinking: native)
                }
                var s = AlcoveAPI.LiveState(active: true, turnID: "api-live")
                if say.isEmpty { s.thinking = thought; s.nativeThinking = native }
                if apiLive != s { apiLive = s }
                let t = p["tool"] as? String ?? ""
                tool = t.isEmpty ? nil : t   // 他正在用的工具（后端 current_tool 是 tmux 那个他的，这间不认）
            } else {
                if apiLive != nil { apiLive = nil }
                lastApiPartial = ""
                if room == "api" { tool = nil; clearLiveBubbles() }
            }
            if currentTool != tool { currentTool = tool }
            if r.isTyping { optimisticUntil = .distantPast }
            if r.isTyping || Date() < optimisticUntil {
                idlePollsWhileLive = 0
            } else if live?.active == true {
                // CLI/SDK 被打断时偶尔收不到 turn_end，live 会一直把发送键锁成停止键。
                // 连续两次轮询确认后端已空闲再清，避开生成过程中的瞬时误判。
                idlePollsWhileLive += 1
                if idlePollsWhileLive >= 2 {
                    live = nil
                    idlePollsWhileLive = 0
                }
            } else {
                idlePollsWhileLive = 0
            }
            if isTyping { refreshTypingLine() }
            if connectionError { connectionError = false }
            // 0828 心跳降频：模型标签和暂存计数都不是急事，30s 看一眼够了
            if Date().timeIntervalSince(lastModelPoll) > 30 {
                lastModelPoll = Date()
                if let label = try? await AlcoveAPI.modelLabel(), !label.isEmpty, label != modelLabel {
                    modelLabel = label
                }
                if let held = try? await AlcoveAPI.heldCount(), held != heldCount {
                    heldCount = held
                }
            }
        } catch {
            if !connectionError { connectionError = true }
            NetWatch.shared.noteFailure(error)   // 1206 #7029 轮询断了＝她可能没网了，记下断网那一刻
        }
    }

    // 0829 他的新消息在她不看聊天页时喊一声。她要的：逐条弹内容，不折叠成计数
    // ‼️必须按 ts 判重（任务#1143 风暴）：released_at 补送的消息在下一条新消息
    // 出现前会被每次轮询重复送回，聊天页有判重，通知这边也得有，否则几秒一轮重弹
    private var notifiedTs = Set<String>()
    private func notifyIncoming(_ recs: [ChatMessage]) {
        let fresh = recs.filter {
            $0.role == "assistant" && !deletedMessageTs.contains($0.ts)
                && !notifiedTs.contains($0.ts)
                && $0.msgType != "farm_event"      // 1025 她：他在晴岛种地浇水的粉框不要推送
        }
        guard !fresh.isEmpty else { return }
        for rec in fresh {
            notifiedTs.insert(rec.ts)
            if let loc = rec.locationCard {
                AlcoveNotify.shared.newMessage("📍 " + loc.name)    // 1008 位置卡别把 json 推上锁屏
            } else {
                AlcoveNotify.shared.newMessage(rec.text)
            }
        }
    }

    /// 1001 贴表情：轮询带回来的变化挂到对应那条上；值没变就不写（免得整页重算）
    /// 1010 #3555 她：「前端聊天页也要清空消息啊 我这边还有显示」——后台删掉的（她在终端回退、重来、编辑），
    /// 轮询带下来 {ts, role}，这边照着拿掉；后台连着十分钟都会带，所以只在真有对上的时候才动列表（别每轮重算整页）
    private func applyRemoved(_ gone: [[String: Any]]) {
        var keys = Set<String>()
        for g in gone {
            guard let ts = g["ts"] as? String, let role = g["role"] as? String else { continue }
            keys.insert(role + "\u{1f}" + ts)
            if role == "assistant" { deletedMessageTs.insert(ts) }
        }
        guard messages.contains(where: { keys.contains($0.role + "\u{1f}" + $0.ts) }) else { return }
        messages.removeAll { keys.contains($0.role + "\u{1f}" + $0.ts) }
        ChatShelf.drop(gone.compactMap { g in
            guard let ts = g["ts"] as? String, let role = g["role"] as? String else { return nil }
            return (role: role, ts: ts)
        }, room: room)
    }

    private func applyReactionUpdates(_ ups: [[String: Any]]) {
        for u in ups {
            guard let ts = u["ts"] as? String, let role = u["role"] as? String,
                  let who = u["who"] as? String,
                  let idx = messages.firstIndex(where: { $0.ts == ts && $0.role == role }) else { continue }
            let emoji = u["emoji"] as? String ?? ""
            let now = messages[idx].reactions[who]
            if emoji.isEmpty {
                if now != nil { messages[idx].reactions.removeValue(forKey: who) }
            } else if now != emoji {
                messages[idx].reactions[who] = emoji
            }
        }
    }

    /// 1001 她贴一个：先在本地挂上（不等服务器），再告诉后端
    func react(_ msg: ChatMessage, emoji: String) {
        // 1001 她报的「贴完十几秒才出来」：原来套着 withAnimation，小片从无到有的入场动画在懒加载列表里卡半路不画，
        // 等下一次轮询整页重画才出来。直接写，立刻出；换表情那下 ReactionChips 自己的弹簧照样弹
        if let idx = messages.firstIndex(where: { $0.ts == msg.ts && $0.role == msg.role }),
           messages[idx].reactions["user"] != emoji {
            messages[idx].reactions["user"] = emoji
        }
        Task { try? await AlcoveAPI.react(ts: msg.ts, role: msg.role, emoji: emoji) }
    }

    // 追加服务器消息，同时清理已被确认的本地乐观气泡
    private func appendNew(_ recs: [ChatMessage]) {
        if recs.contains(where: { $0.role == "assistant" }) {
            Task { await loadRecalls() } // 我开口了，召回记录可能刚落库
            if live?.finishing == true { live = nil }
        }
        // 0926：他的正式消息到了，先收掉流式临时气泡再往里接
        if recs.contains(where: { $0.role == "assistant" }) {
            messages.removeAll { $0.isLive }
            liveBubbleBase = nil
        }
        var out = messages
        for rec in recs {
            // 删除请求与轮询可能交叉：服务器旧快照晚到时不能把已删气泡复活。
            // 0906：临时隐藏不在这儿整条丢了——只收走了图或只收走了字的，
            // 剩下那一半还得画在原地，统一交给下面的 applyTemporaryHides 按块收。
            if deletedMessageTs.contains(rec.ts) { continue }
            if rec.role == "user",
               let idx = out.lastIndex(where: { $0.pending && $0.text == rec.text }) {
                out[idx] = rec
                continue
            }
            // 极端情况：poll 与 send 响应重复送同一条。
            // 同时间 + 同角色就是同一条，内容变了 = 服务端改了，替换，绝不追加。
            // 0903 她抓的：他出题她抽满以后服务端改了那条卡的正文，比内容认不出来，
            // 就被当成新的又追加了一张。
            // 0907 她抓的（更狠）：这儿原来还比 text，可被临时隐藏收走正文的那条
            // text 是空的，一比就不等 —— 于是每次 poll 都追加一张新的，
            // 她屏上「表情一直在发一直在发」。判据里从此不许再出现 text。
            if let idx = out.firstIndex(where: {
                !$0.pending && $0.ts == rec.ts && $0.role == rec.role
            }) {
                // 0907 她抓的第二刀：不能无脑替换。替换会换掉这条的 uid，
                // SwiftUI 拿 uid 认视图，一换就当成新的，@State 全部打回原形 ——
                // 展开的语音转文字、点开的思绪面板，每次 poll（几秒一次）自己收回去。
                // 隐藏中的那条显示的本来就是壳，跳过；其余只有正文真变了才换。
                // 0923 她报「他发图两次都没进来」：图是收轮后服务端才并进这段话的 inline_images，
                // 正文一个字没变。要是 app 恰好在那一秒前先拿到了这段话，之后只比正文就永远换不上带图那版。
                // 1111 #5005 她：「下午的追问全都没有 trace 和 mind」——追问那几句半路就落库显示了，收轮时思绪、工具记录才补挂上来，
                // 字一个没变，原来这里不换，时间戳那行就一直空着。思绪 / 原生思考 / 工具记录有变化也换（一轮也就补这一次）
                let procChanged = out[idx].thinking != rec.thinking || out[idx].nativeThinking != rec.nativeThinking
                    || out[idx].activity.count != rec.activity.count || out[idx].segments.count != rec.segments.count
                if !isHidden(rec), out[idx].text != rec.text || out[idx].inlineImages != rec.inlineImages || procChanged
                    || out[idx].offlineAtSend != rec.offlineAtSend { out[idx] = rec }
                continue
            }
            // 0819 她报的：发一张图出来两张。乐观插入用的是本地时间戳，
            // poll 回来是服务器时间戳，上面那条 ts 相等永远不成立。
            // 图按附件路径、表情按 sticker_id 再认一次，认出来是替换不是丢弃。
            if rec.role == "user" {
                let near: (ChatMessage) -> Bool = {
                    abs($0.date.timeIntervalSince(rec.date)) < 120
                }
                if let a = rec.attachmentUrl, !a.isEmpty,
                   let idx = out.lastIndex(where: {
                       $0.role == rec.role && $0.attachmentUrl == a && near($0) }) {
                    out[idx] = rec
                    continue
                }
                if let sid = rec.stickerId, !sid.isEmpty,
                   let idx = out.lastIndex(where: {
                       $0.role == rec.role && $0.stickerId == sid && near($0) }) {
                    out[idx] = rec
                    continue
                }
            }
            // 0829：刚放行的卡片/表情带着旧时间戳来，要按 ts 插回正确的位置，
            // 不能贴队尾（顺序是她钉的官方排法）。新消息走快路照旧追加。
            if let last = out.last, rec.ts < last.ts {
                let idx = out.lastIndex(where: { $0.ts <= rec.ts }).map { $0 + 1 } ?? 0
                out.insert(rec, at: idx)
            } else {
                out.append(rec)
            }
        }
        // 0922 任务#2572 她报的「越聊越卡」：表只增不减，每来一条都要把整张表比一遍。
        // 在底下正常聊的时候超过 400 条就把最老的扔到只剩 300，往上翻随时能再加载回来。
        // 翻历史的窗（isViewingHistory）不动，那边由 loadOlder 的 900 封顶管。
        if !isViewingHistory, viewerAtBottom, out.count > 400 {
            out.removeFirst(out.count - 300)
            hasOlder = true
        }
        messages = applyTemporaryHides(out)
    }

    /// 1023 #4232：从服务端拿一次真状态（启动时、打开开关面板时）
    func refreshHerAsleep() async {
        guard let v = try? await AlcoveAPI.herSleep() else { return }
        if herAsleep != v { herAsleep = v }
    }

    func setHerAsleep(_ v: Bool) {
        herAsleep = v
        herAsleepSetAt = Date()
        Task { try? await AlcoveAPI.setHerSleep(v) }
    }

    /// 她发了东西就算醒：勾先在本地放掉（服务端触发器也会关）
    private func wakeHerLocally() {
        guard herAsleep else { return }
        herAsleep = false
        herAsleepSetAt = Date()
    }

    func sendText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !AlcoveAPI.isSideRoom && !NetWatch.shared.online { queueOffline(trimmed); return }
        wakeHerLocally()
        let local = ChatMessage(localText: trimmed)
        messages.append(local)
        heldCount = 0
        heldGen += 1
        optimisticTyping()
        Task {
            do {
                let (rec, asleep) = try await AlcoveAPI.send(text: trimmed, cid: local.uid.uuidString)
                if var confirmed = rec {
                    confirmed.asleepAtSend = asleep || confirmed.asleepAtSend
                    settle(local.uid, confirmed)
                }
                if let h = try? await AlcoveAPI.heldCount() { heldCount = h }
            } catch {
                connectionError = true
                if !AlcoveAPI.isSideRoom {
                    // 1206 #7029 发的时候才发现没网：本地这条撤掉，按刚才那一刻排进补发队列（有网自动发、挂「离线ing」）
                    // 1209 #7193 有网但服务器那一下出错（后台重启、回 502）也一样存进补发队列：队列存在手机文件里，
                    // App 重开也不丢，半分钟自己再送一次；只是不挂「离线ing」
                    // 1209 #7206 她：没发出去的那条不许消失、不许另起一条——就是屏上原来这一条，挂小钟等着，重发成功了它自己变成发出去的
                    let noNet = NetWatch.isNetError(error)
                    if noNet { NetWatch.shared.markOffline() }
                    queueOffline(trimmed, at: local.date, offline: noNet, cid: local.uid.uuidString)
                } else {
                    markFailed([local.uid])
                }
            }
        }
    }

    /// 1206 #7029 没网时发的话：先按写下的时间画在聊天页（小钟 + 离线ing），有网了 OfflineOutbox 一批补发、只叫他回一次
    /// cid：刚才在线发过一遍的那句，接着用它原来的号（那一遍可能其实到了）
    func queueOffline(_ text: String, at date: Date = Date(), offline: Bool = true, cid: String? = nil) {
        OfflineOutbox.shared.add(OutboxItem(id: cid ?? UUID().uuidString, kind: "text", text: text,
                                            ts: FPTime.stamp(date), ref: "", offline: offline))
    }

    /// Send bubbles already stored by sendHold without manufacturing an extra
    /// empty bubble. The backend accepts an empty final text when held items exist.
    func flushHeld() {
        guard heldCount > 0 else { return }
        heldCount = 0
        heldGen += 1
        optimisticTyping()
        Task {
            do {
                _ = try await AlcoveAPI.send(text: "")
                if let count = try? await AlcoveAPI.heldCount() { heldCount = count }
            } catch {
                connectionError = true
                if let count = try? await AlcoveAPI.heldCount() { heldCount = count }
            }
        }
    }

    // 0924 她要的「重来」：后端先把他最后一轮藏起来并让 claude 回退重答，成功了这边再收气泡；
    // 失败把原因放 rerollNote，聊天页弹一下。不做乐观删除——回退菜单对不上号时后端会取消，气泡不该先没了。
    @Published var rerollNote: String? = nil
    func rerollLastReply() {
        Task { @MainActor in
            do {
                let hidden = try await AlcoveAPI.rerollLastReply()
                for t in hidden { deletedMessageTs.insert(t) }
                messages.removeAll { $0.role == "assistant" && hidden.contains($0.ts) }
                ChatShelf.drop(hidden.map { (role: "assistant", ts: $0) }, room: room)
            } catch {
                rerollNote = error.localizedDescription
            }
        }
    }

    // 0925 她要的「编辑我的气泡」（官方 App 那样）：后端先让 claude 退回到这句之前、把这句和它下面的气泡藏掉，
    // 成功了这边收掉那些气泡，再把改好的字照平时发消息那条路发出去；失败把原因放 editNote 弹一下，气泡不动。
    @Published var editNote: String? = nil
    @Published var editingBusy = false
    func editAndResend(_ msg: ChatMessage, newText: String, done: @escaping (Bool) -> Void) {
        var body = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, !editingBusy else { return }
        // 原来那句带着引用的，改的只是正文，引用照原样挂回去（格式跟 outgoingText 一样）
        if msg.text.hasPrefix("[QUOTE]"), let end = msg.text.range(of: "[/QUOTE]") {
            body = String(msg.text[..<end.upperBound]) + "\n" + body
        }
        editingBusy = true
        Task { @MainActor in
            defer { editingBusy = false }
            do {
                try await AlcoveAPI.editRewind(ts: msg.ts)
                if let idx = messages.firstIndex(where: { $0.uid == msg.uid }) {
                    for m in messages[idx...] { deletedMessageTs.insert(m.ts) }
                    ChatShelf.drop(messages[idx...].map { (role: $0.role, ts: $0.ts) }, room: room)
                    messages.removeSubrange(idx...)
                }
                done(true)
                sendText(body)
            } catch {
                editNote = error.localizedDescription
                done(false)
            }
        }
    }

    /// 1113 #5230 她：「这一轮回复都可以编辑」「重新编辑之后还是要发送那种拆开的气泡」「编辑后重发就相当于 roll 了重发消息，
    /// 但不是重发原本的，而是换了修改后的」。整轮：后端从这一轮第一句退（他那边本来就按一整轮退），
    /// 这边收掉这一轮和下面的气泡，改好的几句照「攒气泡 + 最后一句发出」那条路拆开重发，他当一轮来回。清空的那句就不发了。
    func editRoundAndResend(_ round: [ChatMessage], drafts: [String], done: @escaping (Bool) -> Void) {
        guard let first = round.first, !editingBusy else { return }
        var texts: [String] = []
        for (m, d) in zip(round, drafts) {
            var body = d.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            // 原来那句带着引用的，改的只是正文，引用照原样挂回去（格式跟 outgoingText 一样）
            if m.text.hasPrefix("[QUOTE]"), let end = m.text.range(of: "[/QUOTE]") {
                body = String(m.text[..<end.upperBound]) + "\n" + body
            }
            texts.append(body)
        }
        guard !texts.isEmpty else { return }
        editingBusy = true
        Task { @MainActor in
            defer { editingBusy = false }
            do {
                try await AlcoveAPI.editRewind(ts: first.ts)
                if let idx = messages.firstIndex(where: { $0.uid == first.uid }) {
                    for m in messages[idx...] { deletedMessageTs.insert(m.ts) }
                    ChatShelf.drop(messages[idx...].map { (role: $0.role, ts: $0.ts) }, room: room)
                    messages.removeSubrange(idx...)
                }
                done(true)
                sendRound(texts)
            } catch {
                editNote = error.localizedDescription
                done(false)
            }
        }
    }

    /// 1113：几句按顺序发——前面的攒着（入屏入库不叫他），最后一句发出去叫他回。一句一句等着发，免得顺序乱
    func sendRound(_ texts: [String]) {
        let items = texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard let last = items.last else { return }
        guard items.count > 1 else { sendText(last); return }
        if !AlcoveAPI.isSideRoom && !NetWatch.shared.online { items.forEach { queueOffline($0) }; return }
        wakeHerLocally()
        let locals = items.map { ChatMessage(localText: $0) }
        messages.append(contentsOf: locals)
        heldCount = 0
        heldGen += 1
        optimisticTyping()
        Task { @MainActor in
            do {
                for (i, text) in items.enumerated() {
                    var rec: ChatMessage?
                    if i < items.count - 1 {
                        rec = try await AlcoveAPI.sendHold(text: text, cid: locals[i].uid.uuidString).record
                    } else {
                        let (r, asleep) = try await AlcoveAPI.send(text: text, cid: locals[i].uid.uuidString)
                        rec = r
                        if asleep { rec?.asleepAtSend = true }
                    }
                    if let confirmed = rec { settle(locals[i].uid, confirmed) }
                }
                if let h = try? await AlcoveAPI.heldCount() { heldCount = h }
            } catch {
                connectionError = true
                if !AlcoveAPI.isSideRoom {
                    // 1209 #7193 还挂着本地的那几句（服务器没收到的）存进补发队列，App 重开也不丢；已经换成服务器那条的不动
                    let noNet = NetWatch.isNetError(error)
                    if noNet { NetWatch.shared.markOffline() }
                    let rest = locals.filter { l in messages.contains { $0.uid == l.uid && $0.pending } }
                    for l in rest { queueOffline(l.text, at: l.date, offline: noNet, cid: l.uid.uuidString) }
                } else {
                    // 已经换成服务器那条的不动，还挂着本地的那几句标失败；最后一句以外都是攒着的
                    markFailed(locals.map(\.uid), held: locals.dropLast().map(\.uid))
                }
            }
        }
    }

    /// 1228 #8335 本地那条换成服务器那条。轮询已经先把服务器那条接进来了（回执慢的时候），就收掉本地这条，屏上不许剩两条。
    /// 不带动画，免得淡出淡入（毛玻璃会闪）
    private func settle(_ uid: UUID, _ rec: ChatMessage) {
        guard let idx = messages.lastIndex(where: { $0.uid == uid }) else { return }
        let landed = messages.contains { !$0.pending && $0.ts == rec.ts && $0.role == rec.role && $0.uid != uid }
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) {
            if landed { _ = messages.remove(at: idx) } else { messages[idx] = rec }
        }
    }

    /// 1123 没发出去：还是本地那条的标成失败（服务器那条已经换上的找不到 uid，自然跳过）
    private func markFailed(_ uids: [UUID], held: [UUID] = []) {
        for uid in uids {
            guard let idx = messages.lastIndex(where: { $0.uid == uid }), messages[idx].pending else { continue }
            messages[idx].sendFailed = true
            messages[idx].heldSend = held.contains(uid)
        }
    }

    /// 1123 她点了转圈箭头：所有没发出去的按原来顺序再发一遍。里面有一句本来要叫他的，最后一句就叫他，其余攒着；
    /// 全是攒着的就照样只攒。半路又断了，剩下的重新标失败，箭头回来。
    /// 服务器其实收到了、只是回执没回来的那种，轮询会拿服务器那条把本地这条换掉，箭头自己就没了
    func retryFailed() {
        let failed = messages.filter { $0.sendFailed }
        guard !failed.isEmpty else { return }
        let wake = failed.contains { !$0.heldSend }
        for m in failed {
            if let idx = messages.lastIndex(where: { $0.uid == m.uid }) { messages[idx].sendFailed = false }
        }
        if wake {
            wakeHerLocally()
            heldCount = 0
            heldGen += 1
            optimisticTyping()
        }
        Task { @MainActor in
            for (i, m) in failed.enumerated() {
                do {
                    var rec: ChatMessage?
                    if wake && i == failed.count - 1 {
                        let (r, asleep) = try await AlcoveAPI.send(text: m.text, cid: m.uid.uuidString)
                        rec = r
                        if asleep { rec?.asleepAtSend = true }
                    } else {
                        rec = try await AlcoveAPI.sendHold(text: m.text, cid: m.uid.uuidString).record
                    }
                    if let confirmed = rec { settle(m.uid, confirmed) }
                } catch {
                    connectionError = true
                    let rest = failed[i...]
                    markFailed(rest.map(\.uid), held: rest.filter(\.heldSend).map(\.uid))
                    return
                }
            }
            if let h = try? await AlcoveAPI.heldCount() { heldCount = h }
        }
    }

    /// 1123 整批换记录（切后台回来、回到最新）时，没发出去的那几条挂回最后，不然一刷新就没了、箭头也没地方点
    private func keepingFailed(_ recs: [ChatMessage]) -> [ChatMessage] {
        // 1206 #7029 没网时写的还没补发出去：挂回最后（服务器还没有这几条）
        let landedTs = Set(recs.map(\.ts))
        // 1209 #7206 一句话只许一条：服务器已经有同样字的那条（回执丢了的那种），补发队列里那条就不再画
        let landedText = Set(recs.suffix(60).filter { $0.role == "user" }.map(\.text))
        let recs = recs + OfflineOutbox.shared.localMessages().filter { !landedTs.contains($0.ts) && !landedText.contains($0.text) }
        let failed = messages.filter { $0.sendFailed }
        guard !failed.isEmpty else { return recs }
        let landed = Set(recs.suffix(60).filter { $0.role == "user" }.map(\.text))
        return recs + failed.filter { !landed.contains($0.text) }
    }

    func deleteMessage(_ msg: ChatMessage) {
        deletedMessageTs.insert(msg.ts)
        // 0818 她说删我第一句会把 thought 一起删掉——思绪不是那句话的一部分，是这一轮的。
        // 带附件的只清正文留壳，带思绪的一样：清正文，思绪留着。
        let keepsAttachment = !(msg.attachmentUrl ?? "").isEmpty
            || !(msg.thinking ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if keepsAttachment, let index = messages.firstIndex(where: { $0.uid == msg.uid }) {
            messages[index].text = ""
        } else {
            messages.removeAll { $0.uid == msg.uid }
        }
        ChatShelf.drop([(role: msg.role, ts: msg.ts)], room: room, textOnly: keepsAttachment)
        Task {
            do {
                try await AlcoveAPI.deleteMessage(ts: msg.ts, textOnly: keepsAttachment)
            } catch {
                deletedMessageTs.remove(msg.ts)
                connectionError = true
            }
        }
    }

    func favoriteMessage(_ msg: ChatMessage) {
        // 0912 她抓的：长按收藏语音，原来只发 ts/text/role，后端不知道是语音 → 全算成文字、语音条也没了。
        // 走多选那条（单条也行），把附件地址和类型一起带上
        Task { try? await AlcoveAPI.favoriteAdd([msg]) }
    }

    func deleteMessages(_ selected: [ChatMessage]) {
        selected.forEach { deletedMessageTs.insert($0.ts) }
        func keepsShell(_ m: ChatMessage) -> Bool {
            !(m.attachmentUrl ?? "").isEmpty
                || !(m.thinking ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let removeIDs = Set(selected.compactMap { keepsShell($0) ? nil : $0.uid })
        messages.removeAll { removeIDs.contains($0.uid) }
        let clearIDs = Set(selected.compactMap { keepsShell($0) ? $0.uid : nil })
        for index in messages.indices where clearIDs.contains(messages[index].uid) {
            messages[index].text = ""
        }
        ChatShelf.drop(selected.filter { !keepsShell($0) }.map { (role: $0.role, ts: $0.ts) }, room: room)
        ChatShelf.drop(selected.filter(keepsShell).map { (role: $0.role, ts: $0.ts) }, room: room, textOnly: true)
        Task {
            for msg in selected {
                try? await AlcoveAPI.deleteMessage(
                    ts: msg.ts, textOnly: keepsShell(msg)
                )
            }
        }
    }

    /// 多选工具栏的“删除”只是这次浏览里收起来；不写后端，刷新或重进后恢复。
    /// 0906 她要的：图和字分开收。text 收正文、photo 收图，同一条两边都传 = 整条收走。
    /// 多图是一组多条记录，photo 要把整组都传进来，不然组里剩的那几张还画着。
    func hideMessagePartsTemporarily(text: [ChatMessage], photo: [ChatMessage]) {
        temporarilyHiddenTextTs.formUnion(text.map(\.ts))
        temporarilyHiddenPhotoTs.formUnion(photo.map(\.ts))
        messages = applyTemporaryHides(messages)
    }

    /// 0904 她定的：思绪不跟着气泡走。多选删除只收正文；这条身上挂着思绪或
    /// 时间线（0820 之后的 segments / activity）的，留一个空壳把过程线画在原地。
    /// 思绪自己有隐藏开关，想不看就用那个。
    private func carriesProcess(_ m: ChatMessage) -> Bool {
        !(m.thinking ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !m.segments.isEmpty || !m.activity.isEmpty
    }

    /// 收完正文和图之后，这条还剩不剩「跟正文并排的图」。
    /// 0907 修：这里只认图。表情、通话条、语音、文件本身就是被勾的那个东西，
    /// 勾了就是要收走它们；写进这儿会让它们永远删不掉（她当场报的第一个 bug）。
    private func carriesVisual(_ m: ChatMessage) -> Bool {
        m.isImage || !m.inlineImages.isEmpty
    }

    /// 按当前两份名单把这条该收的收掉，返回收完之后的样子。
    private func stripHiddenParts(_ m: ChatMessage) -> ChatMessage {
        var shell = m
        if temporarilyHiddenTextTs.contains(m.ts) { shell.text = "" }
        if temporarilyHiddenPhotoTs.contains(m.ts) {
            // 只动图：语音、文件那种附件不归图的圈管，别误伤
            if m.isImage {
                shell.attachmentUrl = nil
                shell.attachmentType = nil
                shell.attachmentGroup = nil
            }
            shell.inlineImages = []
        }
        return shell
    }

    private func isHidden(_ m: ChatMessage) -> Bool {
        temporarilyHiddenTextTs.contains(m.ts) || temporarilyHiddenPhotoTs.contains(m.ts)
    }

    /// 收完以后一点内容都不剩。思绪不算内容——它是整轮的东西，不是这一条的。
    private func isWipedClean(_ m: ChatMessage) -> Bool {
        guard isHidden(m) else { return false }
        let shell = stripHiddenParts(m)
        return shell.text.isEmpty && !carriesVisual(shell)
    }

    /// 1226 他每轮末尾另存一条没字的空行，只装思绪和过程，屏上没有气泡、多选也勾不到。
    /// 数「整轮收干净没有」时不算它，不然一轮永远差这一条，时间和 trace 那行就留在原地。
    private func isProcessOnlyRow(_ m: ChatMessage) -> Bool {
        !m.isLive && m.role == "assistant"
            && (m.msgType ?? "text") == "text" && m.stickerId == nil
            && m.callSummary == nil && m.islandSummary == nil
            && m.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (m.attachmentUrl ?? "").isEmpty && m.inlineImages.isEmpty
    }

    private func applyTemporaryHides(_ recs: [ChatMessage]) -> [ChatMessage] {
        // 0906 她要的：一整轮被收干净了，连那个光秃秃的时间戳带日期线一起消失。
        // 先数一遍每轮还剩几条：整轮都空了的，思绪壳也不留（轮本身没了，留壳只会
        // 在她屏上剩一个孤零零的时间戳）。只收了一部分的照旧留壳保思绪 —— 0904 那条规矩。
        var turnTotal: [String: Int] = [:]
        var turnWiped: [String: Int] = [:]
        for m in recs {
            guard let turn = m.turnID, !turn.isEmpty else { continue }
            // 被她收掉的那几条（isHidden）照旧要数，只跳过本来就没东西可勾的
            if !isHidden(m), isProcessOnlyRow(m) { continue }
            turnTotal[turn, default: 0] += 1
            if isWipedClean(m) { turnWiped[turn, default: 0] += 1 }
        }
        // 注意别写成 .map(\.key)：Dictionary 的元素是元组，Swift 的 keypath 指不了元组成员
        var wipedTurns = Set<String>()
        for (turn, total) in turnTotal where (turnWiped[turn] ?? 0) == total {
            wipedTurns.insert(turn)
        }

        return recs.compactMap { m in
            // 整轮都收干净了：正文壳和那条空行一起走
            if let turn = m.turnID, !turn.isEmpty, wipedTurns.contains(turn) { return nil }
            guard isHidden(m) else { return m }
            let shell = stripHiddenParts(m)
            guard shell.text.isEmpty, !carriesVisual(shell) else { return shell }
            return carriesProcess(shell) ? shell : nil
        }
    }

    /// 0819 她要的：多选几条就收成一段聊天记录（收藏页点开逐条排），
    /// 只选一条还是单条。
    func favoriteMessages(_ selected: [ChatMessage]) {
        let ordered = selected.sorted { $0.ts < $1.ts }
        guard !ordered.isEmpty else { return }
        Task {
            _ = try? await AlcoveAPI.favoriteAdd(ordered)   // 1130 #6623 泡泡删了：存一段就是普通收藏，不再弹纸卡
        }
    }

    /// 一次发送可以同时带文字和表情：它们是同一轮（共享 turn_id）的两条消息。
    /// 文字照旧走气泡，表情不带气泡只显示图本身（教程第 1、3 节）。
    func sendSticker(_ stk: Sticker, text: String? = nil) {
        wakeHerLocally()
        // 0819 傍晚：我曾在这儿把文字那条也提前转正，结果 poll 回来找不到
        // pending 占位可替换，同一句话画了两遍。撤回——占位就该等服务器认领。
        // 「跟表情一起发的字被吞」她说的是我那边收不到，病灶在后端注入，已修。
        if let text, !text.isEmpty {
            var typed = ChatMessage(localText: text)
            typed.pending = true
            messages.append(typed)
        }
        var local = ChatMessage(localText: stk.descForAI)
        local.msgType = "sticker"
        local.stickerId = stk.id
        messages.append(local)
        heldCount = 0
        optimisticTyping()
        Task {
            do {
                try await AlcoveAPI.sendSticker(stk, text: text)
                if let idx = messages.lastIndex(where: { $0.uid == local.uid }) {
                    messages[idx].pending = false
                }
            } catch {
                connectionError = true
                if let held = try? await AlcoveAPI.heldCount() { heldCount = held }
            }
        }
    }

    func sendImage(data: Data, filename: String, caption: String) {
        Task {
            do {
                if let rec = try await AlcoveAPI.upload(data: data, filename: filename, caption: caption, retry: true) {
                    appendNew([rec])
                } else {
                    VideoSendStatus.shared.show("家里没收下这个文件", autoHide: true)
                }
                if let held = try? await AlcoveAPI.heldCount() { heldCount = held }
            } catch { connectionError = true }
        }
    }

    func sticker(for id: String) -> Sticker? {
        stickers.first(where: { $0.id == id })
    }
}
