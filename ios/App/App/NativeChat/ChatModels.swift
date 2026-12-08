import Foundation
import CoreGraphics

/// One renderer for ordinary chat text in every Alcove room. The stored text
/// stays untouched; only its presentation receives inline Markdown styling.
///
/// 0823 她报手机发烫：这里以前每次重绘都把整段原文重新解析一遍，一屏几十条
/// 消息滚起来就是几十次解析，信息主题底下那层实时模糊逼着列表不停重画，
/// 开销被整个放大。加一层缓存，同一段原文只解析一次。
private final class MarkdownBox {
    let value: AttributedString
    init(_ value: AttributedString) { self.value = value }
}

private let markdownCache: NSCache<NSString, MarkdownBox> = {
    let cache = NSCache<NSString, MarkdownBox>()
    cache.countLimit = 400          // 超了系统自己淘汰最旧的，不会无限长
    return cache
}()

func alcoveMarkdown(_ raw: String) -> AttributedString {
    let key = raw as NSString
    if let hit = markdownCache.object(forKey: key) { return hit.value }
    let parsed = (try? AttributedString(
        markdown: raw,
        options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    )) ?? AttributedString(raw)
    markdownCache.setObject(MarkdownBox(parsed), forKey: key)
    return parsed
}

// 后端 /api/history 与 /api/poll 返回的消息记录
struct ChatMessage: Identifiable, Equatable {
    let uid = UUID()
    var ts: String
    var role: String          // "user" | "assistant"
    var text: String
    var source: String?
    var turnID: String?
    var thinking: String?
    var nativeThinking: String?
    var thinkingDuration: Double?
    var heartRate: Int?
    /// 1114 #5306 她：撞了安全闸的那一轮，门卫在他第一个气泡上盖章（extra.safeguard_cut），左上角停一只蝴蝶
    var safeguardCut = false
    // 0926 API 房间：这一轮的用量（后端挂在他那轮最后一条上），显示在时间戳那行
    struct ApiUsage: Equatable {
        var input: Int?, cached: Int, output: Int?, secs: Double?, hit: Int?
    }
    var apiUsage: ApiUsage?
    // 0730：思绪标题（他自己写的一句话总结，替掉"思考了X秒"）
    var thinkTitle: String?
    // 0730：这一轮的过程记录（思绪/中间说的话/调过的工具），挂在时间戳旁边点开看
    var activity: [ActivityItem] = []
    // 0820 她要的：一轮里「想什么/干什么」的完整顺序。
    // 一段思绪一个折叠面板，跟命令行按发生顺序交替排 ——
    // 她原话「一轮里我想了三次，就出现三个思绪面板」。
    // thinking 那个字段装不下三段各自成面板，所以另开这一条。
    var segments: [ActivityItem] = []
    var inlineImages: [String] = []
    // 0819 活动脚印：我干活时掉下来的短语，挂在气泡外面排一行浅灰斜体
    var trace: [String] = []
    var attachmentUrl: String?
    var attachmentType: String?
    var attachmentFilename: String?
    var attachmentGroup: String?
    var asleepAtSend: Bool
    /// 1206 #7029：没网时写的、有网才补发的（她的），或者她没网那段时间他说的（后台 extra.offline）。气泡下面一行「离线ing」
    var offlineAtSend = false
    /// 1022 #4225：她点了「我睡着了」以后他发的（服务端触发器盖的章）。一轮挂一枚「你睡着时他发来的」胶囊
    var herAsleep: Bool = false
    var msgType: String?      // "sticker" / "call_summary" 等
    var stickerId: String?
    // 0831 任务#1195：通话摘要。打完电话聊天页只留这一条，
    // 落在**打电话那个人**那一侧（她反复强调的），点开展开这一通的逐句记录
    var callSummary: CallSummaryInfo?
    /// 1025 #4374 晴岛小手机：一次上岛的对话在聊天页只留这一张卡（服务端 msg_type=island_summary，extra.island）
    var islandSummary: IslandSummaryInfo?
    /// 1126 #6118 他在晴岛截的图（extra.island_shot）：横的 4:3，宽跟最长的气泡差不多；小票（extra.receipt）窄长一条
    var islandShot = false
    var receiptShot = false
    /// 0912：他发语音时自己写的中文翻译（voice_speak.py --zh → 后端 extra.audio_zh）。展开转文字后点「译」才显示
    var audioZh: String?
    var pending: Bool = false // 本地乐观渲染，服务器确认前为 true
    /// 1123 她：「第一次因为网络没发出去的 左边显示一个重来的按钮」——发失败就 true，小钟换成气泡左边的转圈箭头，点了重发
    var sendFailed = false
    /// 这条是「攒着不叫他」那种（sendHold / 一轮里前面几句），重发时照原样攒，不叫他
    var heldSend = false
    /// 1001 她要的贴表情：谁贴了什么（"user" 她 / "assistant" 他 → emoji），一人一条只一种
    var reactions: [String: String] = [:]
    // 0926 她要的「流式直接在原有气泡里」：他还在写的那几段先当成临时气泡塞进列表，
    // 用跟正式消息同一套画法（字体、气泡、主题都一样）；正式消息一到就收掉
    var isLive: Bool = false

    // 0922 任务#2572 她抓的「一键到底顿一下」：id 原来是 uid（每次从服务器拿一次就重新发一遍号），
    // 整表一换 300 条全是新面孔，SwiftUI 把气泡全拆了重画。改成时间戳+角色，拉几次都是同一个号
    //（库里 8 万条 ts+role 没有重复，appendNew 也一直拿它当同一条的判据）。uid 留给多选那套用。
    var id: String { ts + "|" + role }

    let date: Date

    // 0730：没调过工具的轮次没有过程可看。服务端 16:22 起已经拦了一道，
    // 但那之前落库的旧消息还带着空 activity，翻历史会冒出一个点开只有一行的空 chip。
    var hasActivity: Bool { activity.contains { $0.kind == "tool" } }

    var isSticker: Bool { msgType == "sticker" && stickerId != nil }
    var embroideryCard: EmbroideryCard? {
        guard let raw = Self.taggedBody(text, tag: "EMBROIDERY_CARD"), let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(EmbroideryCard.self, from: data)
    }
    var musicCard: MusicSong? { MusicSong.card(from: text) }
    var isImage: Bool {
        if embroideryCard != nil { return false }
        guard let t = attachmentType, let u = attachmentUrl, !u.isEmpty else { return false }
        return t == "image"
    }
    var isAudio: Bool {
        guard let u = attachmentUrl, !u.isEmpty else { return false }
        if let t = attachmentType, t.contains("audio") { return true }
        return ["m4a", "mp3", "wav", "ogg", "webm", "aac"]
            .contains((u as NSString).pathExtension.lowercased())
    }
    /// 1128 #6308 她发的视频（后台 attachment_type=video）
    var isVideo: Bool {
        guard let t = attachmentType, let u = attachmentUrl, !u.isEmpty else { return false }
        return t == "video"
    }
    var isDocument: Bool {
        if embroideryCard != nil { return false }
        guard let u = attachmentUrl, !u.isEmpty else { return false }
        return !isImage && !isAudio && !isVideo
    }

    var insideText: String? {
        Self.taggedBody(text, tag: "INSIDE")
    }

    var ghostCard: GhostActivityCard? {
        guard let raw = Self.taggedBody(text, tag: "GHOST_CARD"),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(GhostActivityCard.self, from: data)
    }

    var favoriteForward: FavoriteForwardPayload? {
        guard let raw = Self.taggedBody(text, tag: "FAVORITE_FORWARD"),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(FavoriteForwardPayload.self, from: data)
    }

    var readingCard: ReadingShareCard? {
        guard let raw = Self.taggedBody(text, tag: "READING_CARD"),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ReadingShareCard.self, from: data)
    }

    // 0819 她要的：我做个网页给她玩，聊天页直接长出一张卡，点开就在 app 里开，
    // 不跳浏览器（今天那个 http 链接整行被吞的坑也一起绕过去了）。
    var playCard: PlayPageCard? {
        guard let raw = Self.taggedBody(text, tag: "PLAY_CARD"),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(PlayPageCard.self, from: data)
    }

    var workCard: WorkDeliveryCard? {
        guard let raw = Self.taggedBody(text, tag: "WORK_CARD"),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(WorkDeliveryCard.self, from: data)
    }

    /// 0902 深夜她要的：占星室「让陈璟解牌」那条在聊天页长成一张牌卡
    var tarotCard: TarotAskCard? {
        guard let raw = Self.taggedBody(text, tag: "TAROT_CARD"),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(TarotAskCard.self, from: data)
    }

    /// 陈璟出题让她抽的那张（他发的，assistant 侧）
    var tarotOffer: TarotOfferCard? {
        guard let raw = Self.taggedBody(text, tag: "TAROT_OFFER"),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(TarotOfferCard.self, from: data)
    }

    // Only an explicit committed save event can render a saved-photo card.
    var albumSavedCard: AlbumSavedBatch? {
        guard role == "assistant", !pending,
              let raw = Self.taggedBody(text, tag: "ALBUM_SAVED"),
              let data = raw.data(using: .utf8) else { return nil }
        return AlbumSavedBatch.decode(data)
    }

    /// 0929：他在檐下放了一条 → 聊天页小卡（后端 pond.add 投的，只认他放的）
    var pondCard: PondChatCard? {
        guard role == "assistant", !pending,
              let raw = Self.taggedBody(text, tag: "POND_CARD"),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(PondChatCard.self, from: data)
    }

    /// 1117 #5591：他用 sex_room.py 收好一场 → 聊天页小卡（花边相纸＋行李牌），点了进「那几场」
    var sceneCard: SceneChatCard? {
        guard role == "assistant", !pending,
              let raw = Self.taggedBody(text, tag: "SCENE_CARD"),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(SceneChatCard.self, from: data)
    }

    /// 1127 #6239 晴岛调酒屋上班：他开店（shift.py 直接落库）→ 聊天页上班小卡，点了进上下分屏
    var shiftCard: ShiftChatCard? {
        guard role == "assistant", !pending,
              let raw = Self.taggedBody(text, tag: "SHIFT_CARD"),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ShiftChatCard.self, from: data)
    }

    /// 1118 #5675 晴岛调酒屋：他开调（bar.py 直接落库）→ 聊天页调酒小卡，点了进上下分屏
    var barCard: BarChatCard? {
        guard role == "assistant", !pending,
              let raw = Self.taggedBody(text, tag: "BAR_CARD"),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(BarChatCard.self, from: data)
    }

    /// 1118 #5667 晴岛厨房：他开锅（kitchen.py 直接落库）→ 聊天页做饭小卡，点了进上下分屏
    var kitchenCard: KitchenChatCard? {
        guard role == "assistant", !pending,
              let raw = Self.taggedBody(text, tag: "KITCHEN_CARD"),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(KitchenChatCard.self, from: data)
    }

    /// 1014：他录好一期「只给你听」（alcove-backend/ears.py 投的）→ 聊天页小卡，点了直接进这一期
    var earsCard: EarsChatCard? {
        guard role == "assistant", !pending,
              let raw = Self.taggedBody(text, tag: "EARS_CARD"),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(EarsChatCard.self, from: data)
    }

    /// 1015：他在远游寄了一张明信片（/root/rhysel/peregrinatio.py 投的）→ 聊天页小卡，点邮票跟邮册里一样抽出来
    var postcardCard: PostcardChatCard? {
        guard role == "assistant", !pending,
              let raw = Self.taggedBody(text, tag: "POSTCARD_CARD"),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(PostcardChatCard.self, from: data)
    }

    /// 1002：日程提醒到点（alcove-backend/reminders.py 投的）→ 聊天页像素小卡，整行居中
    var reminderCard: ReminderChatCard? {
        guard let raw = Self.taggedBody(text, tag: "REMINDER_CARD"),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ReminderChatCard.self, from: data)
    }

    /// 0929：他亲笔记下一条记忆（lmc5/mine.py 投的）→ 聊天页「不忘」小卡
    var memoryCard: MemoryChatCard? {
        guard role == "assistant", !pending,
              let raw = Self.taggedBody(text, tag: "MEMORY_CARD"),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(MemoryChatCard.self, from: data)
    }

    /// 0907 二期：审批卡（他提议买东西）
    var buyCard: BuyApprovalCard? {
        guard let raw = Self.taggedBody(text, tag: "BUY_CARD"),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(BuyApprovalCard.self, from: data)
    }

    /// 0909 二期：付款单（他付完了，留一张单子给她）
    var paidCard: PaidReceiptCard? {
        guard let raw = Self.taggedBody(text, tag: "PAID_CARD"),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(PaidReceiptCard.self, from: data)
    }

    /// 0909 三期：他想用一张券，等她点确认才核销
    var ticketCard: TicketUseCard? {
        guard let raw = Self.taggedBody(text, tag: "TICKET_CARD"),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(TicketUseCard.self, from: data)
    }

    var choiceCard: ChoiceQuestionCard? {
        guard let raw = Self.taggedBody(text, tag: "CHOICE_CARD"),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ChoiceQuestionCard.self, from: data)
    }

    // 信件卡片：锁到期那天信自己走到聊天页来，正文里只有一张信封的元信息。
    // 后端 letters.py 的 _push_chat_card 投递，格式 [LETTER_CARD]{…}[/LETTER_CARD]。
    var letterCard: LetterEnvelopeCard? {
        guard let raw = Self.taggedBody(text, tag: "LETTER_CARD"),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(LetterEnvelopeCard.self, from: data)
    }

    // 旅行卡片：正文里只有一个 id，整趟数据走 /api/journeys/<id> 现取。
    var journeyCard: JourneyCardRef? {
        guard let raw = Self.taggedBody(text, tag: "JOURNEY_CARD"),
              let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = obj["id"] as? String, !id.isEmpty else { return nil }
        return JourneyCardRef(id: id)
    }

    // 陈璟每天只需投递这一枚日期标记；正文由归档接口按日期读取。
    var morningPaperDate: String? {
        Self.taggedBody(text, tag: "MORNING_PAPER")
    }

    // 选字询问：原文跟着消息送给陈璟，App 只把协议壳藏起来。
    var quotedSelection: String? {
        guard text.hasPrefix("[QUOTE]"),
              let end = text.range(of: "[/QUOTE]") else { return nil }
        return String(text[text.index(text.startIndex, offsetBy: 7)..<end.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var displayText: String {
        guard text.hasPrefix("[QUOTE]"),
              let end = text.range(of: "[/QUOTE]") else { return text }
        return String(text[end.upperBound...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 0912：语音转文字剥掉他写给 ElevenLabs 的语气标签 [softly] [laughs softly]……
    /// 跟 voice_speak.py 的 strip_tags 同一套规矩（至少一个小写字母才算，[QUOTE] 这种全大写的不碰）。
    /// 新语音后端发出来之前就剥了，这里兜住之前已经发出来的那几条。
    var audioTranscript: String { Self.stripVoiceTags(displayText) }

    /// 0912 收藏页的语音卡片也要用，抽成静态的
    static func stripVoiceTags(_ raw: String) -> String {
        var t = raw.replacingOccurrences(
            of: #"\[(?=[^\]\n]*[a-z])[A-Za-z][A-Za-z ,'\-]{0,40}\]"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[ \t]+([,.!?;:，。！？；：])"#, with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
        t = t.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
        t = t.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 1008 放开成 internal：位置卡（LocationCards.swift）也要用
    static func taggedBody(_ text: String, tag: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let open = "[\(tag)]", close = "[/\(tag)]"
        guard trimmed.hasPrefix(open), trimmed.hasSuffix(close) else { return nil }
        return String(trimmed.dropFirst(open.count).dropLast(close.count))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var photoBatchKey: String? {
        guard isImage, let group = attachmentGroup, !group.isEmpty else { return nil }
        return group
    }

    static func == (lhs: ChatMessage, rhs: ChatMessage) -> Bool { lhs.uid == rhs.uid }

    // 服务端字段名不固定走 Codable，手动从 JSON 字典解析更宽松
    private static func parseDate(_ ts: String) -> Date {
        ISO8601DateFormatter.alcove.date(from: ts)
            ?? ISO8601DateFormatter.alcoveFrac.date(from: ts)
            ?? Date()
    }

    init?(json: [String: Any]) {
        guard let ts = json["ts"] as? String,
              let role = json["role"] as? String else { return nil }
        self.ts = ts
        self.date = Self.parseDate(ts)
        self.role = role
        self.text = json["text"] as? String ?? ""
        self.source = json["source"] as? String
        self.turnID = json["turn_id"] as? String
        self.thinking = json["thinking"] as? String
        self.nativeThinking = json["native_thinking"] as? String
        if let d = json["thinking_duration"] as? Double { self.thinkingDuration = d }
        else if let i = json["thinking_duration"] as? Int { self.thinkingDuration = Double(i) }
        if let cut = json["safeguard_cut"] as? Bool { self.safeguardCut = cut }
        else if let cut = json["safeguard_cut"] as? Int { self.safeguardCut = cut != 0 }
        if let bpm = json["heart_rate"] as? Int { self.heartRate = bpm }
        else if let bpm = json["heart_rate"] as? Double { self.heartRate = Int(bpm) }
        if let u = json["api_usage"] as? [String: Any] {
            self.apiUsage = ApiUsage(input: (u["input"] as? NSNumber)?.intValue,
                                     cached: (u["cache_read"] as? NSNumber)?.intValue ?? 0,
                                     output: (u["output"] as? NSNumber)?.intValue,
                                     secs: (u["secs"] as? NSNumber)?.doubleValue,
                                     hit: (u["hit"] as? NSNumber)?.intValue)
        }
        self.attachmentUrl = json["attachment_url"] as? String
        self.attachmentType = json["attachment_type"] as? String
        self.attachmentFilename = json["attachment_filename"] as? String
        self.attachmentGroup = json["att_group"] as? String
        if let a = json["asleep_at_send"] as? Int { self.asleepAtSend = a != 0 }
        else if let a = json["asleep_at_send"] as? Bool { self.asleepAtSend = a }
        else { self.asleepAtSend = false }
        if let o = json["offline"] as? Int { self.offlineAtSend = o != 0 }
        else if let o = json["offline"] as? Bool { self.offlineAtSend = o }
        if let a = json["her_asleep"] as? Int { self.herAsleep = a != 0 }
        else if let a = json["her_asleep"] as? Bool { self.herAsleep = a }
        self.msgType = json["msg_type"] as? String
        self.stickerId = json["sticker_id"] as? String
        if let r = json["reactions"] as? [String: String] { self.reactions = r }
        // 服务端把 extra 摊平进记录，他写的中文翻译在 audio_zh
        if let zh = (json["audio_zh"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !zh.isEmpty {
            self.audioZh = zh
        }
        self.thinkTitle = (json["think_title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let arr = json["segments"] as? [[String: Any]] {
            self.segments = arr.compactMap(ActivityItem.init(json:))
        }
        if let arr = json["activity"] as? [[String: Any]] {
            self.activity = arr.compactMap(ActivityItem.init(json:))
        }
        if let arr = json["inline_images"] as? [[String: Any]] {
            self.inlineImages = arr.compactMap { $0["url"] as? String }.filter { !$0.isEmpty }
        }
        if let steps = json["trace"] as? [String] {
            self.trace = steps.filter { !$0.isEmpty }
        }
        if json["island_shot"] is [String: Any] { self.islandShot = true }
        if json["receipt"] is [String: Any] { self.receiptShot = true }
        if let i = json["island"] as? [String: Any] {
            self.islandSummary = IslandSummaryInfo(
                session: i["session"] as? String ?? "",
                count: i["count"] as? Int ?? 0,
                last: i["last"] as? String ?? "")
        }
        // 服务端把 extra 摊平进记录，通话摘要在 "call" 这一块
        if let c = json["call"] as? [String: Any] {
            self.callSummary = CallSummaryInfo(
                callID: c["call_id"] as? String ?? "",
                kind: c["kind"] as? String ?? "out",
                outcome: c["outcome"] as? String ?? "ended",
                seconds: c["seconds"] as? Int ?? 0,
                video: c["video"] as? Bool ?? false)
        }
    }

    // 本地乐观消息
    init(liveText: String, at date: Date, thinking: String?) {
        self.ts = ISO8601DateFormatter.alcoveFrac.string(from: date)
        self.date = date
        self.role = "assistant"
        self.text = liveText
        self.turnID = "live"
        self.thinking = thinking
        self.asleepAtSend = false
        self.isLive = true
    }

    init(localText: String, role: String = "user") {
        let now = Date()
        self.ts = ISO8601DateFormatter.alcoveFrac.string(from: now)
        self.date = now
        self.role = role
        self.text = localText
        self.asleepAtSend = false
        self.pending = true
    }
}

// MARK: - 通话（0831 任务#1195）

/// 通话里的一句话。通话页画气泡用它，聊天页那条摘要点开展开也用它。
/// 服务端在他这句落库的**那一刻**就把配音做好了，audioURL 直接能放——
/// 不用再"播完一段才去合成下一段"（那是"读完停很久"的病根）。
struct CallTurn: Identifiable, Equatable {
    let id: Int
    let ts: String
    let role: String          // user=她 / assistant=陈璟
    let text: String
    let tone: String          // "[语气] 声音很轻、语速快(4.2字/秒)"，只有她那边有
    let audioURL: String?
    /// 0912：他在电话里用 <译>…</译> 写的中文，后端存在 call_turns.extra 的 zh 里；通话页大字底下的小字
    var zh: String = ""
    /// 1202 #6721 视频通话：他这句末尾写了 ⟪看一眼⟫，app 念完这句再拍一下送回去
    var peek: Bool = false
    /// 1208 他这段配音每 hop 秒一格的音高（赫兹，没出声记 0）和响度（dBFS），后台合成完配音才补上
    var f0: [Int] = []
    var lv: [Double] = []
    var hop: Double = 0.05

    var isMine: Bool { role == "user" }

    /// 去掉「[语气]」前缀，剩下的直接当小标签画
    var toneLabel: String? {
        let t = tone.replacingOccurrences(of: "[语气]", with: "")
            .trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : t
    }

    init?(json: [String: Any]) {
        guard let id = json["id"] as? Int,
              let role = json["role"] as? String else { return nil }
        self.id = id
        self.ts = json["ts"] as? String ?? ""
        self.role = role
        self.text = json["text"] as? String ?? ""
        self.tone = json["tone"] as? String ?? ""
        let u = json["audio_url"] as? String
        self.audioURL = (u?.isEmpty ?? true) ? nil : u
        // extra 是一段 JSON 字符串；他写了中文翻译就在 zh 里
        if let raw = json["extra"] as? String, let data = raw.data(using: .utf8),
           let ex = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let z = ex["zh"] as? String {
                self.zh = z.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            self.peek = ex["peek"] as? Bool ?? false
            if let a = ex["f0"] as? [NSNumber] { self.f0 = a.map(\.intValue) }
            if let a = ex["lv"] as? [NSNumber] { self.lv = a.map(\.doubleValue) }
            if let h = (ex["hop"] as? NSNumber)?.doubleValue, h > 0 { self.hop = h }
        }
    }
}

/// 聊天页那条通话摘要气泡。kind 决定它落在哪一侧：
/// out=她打的→她那侧（右），in=他打来的→他那侧（左）。拒绝也照这条走，没有例外。
/// 1025 #4374 晴岛小手机卡：session＝那一次上岛，点开按它取这段对话
/// 1126 #6220 聊天页晴岛连着的几张（截图 / 小票），两张一行
struct IslandRunItem: Equatable {
    let url: URL
    let shot: Bool
    let msg: ChatMessage   // 每张图自己那条：长按、多选、删都认它
}

struct IslandSummaryInfo: Equatable {
    let session: String
    let count: Int
    let last: String
}

struct CallSummaryInfo: Equatable {
    let callID: String
    let kind: String          // in / out
    let outcome: String       // ended / declined / missed / asleep / cancelled
    let seconds: Int
    /// 1204 她：视频通话的摘要用摄像头图标（微信那种），后台 extra.call.video 给
    var video: Bool = false

    var connected: Bool { outcome == "ended" }
    var duration: String { String(format: "%d:%02d", seconds / 60, seconds % 60) }
}

/// 0907 二期审批卡：他想买东西时投一张进聊天流。
/// 正文里只有 id 和一句摘要——她拍板之后那张卡自己会变样，
/// 因为展开的数据是现取 /api/wallet/approval?id= 的，不用去改已发出的消息。
struct BuyApprovalCard: Codable, Equatable {
    let id: Int
    let n: Int?
    let total: Double?
    let title: String?
    let cover: String?
    let extra: Int?

    var count: Int { n ?? 1 }
    var amount: Double { total ?? 0 }
    var headline: String { (title ?? "").isEmpty ? "想买点东西" : (title ?? "") }
    var coverURL: String { cover ?? "" }
    var restInCart: Int { extra ?? 0 }
}

/// 0909 她照参考图定的付款单：顶栏 + 已支付 / 商品 / 应付 / 送到默认地址 / 他留的话。
/// 收货地址她说写死四个字，所以这里没有地址字段。
struct PaidReceiptCard: Codable, Equatable {
    let id: Int
    let title: String?
    let cover: String?
    let amount: Double?
    let words: String?

    var headline: String { (title ?? "").isEmpty ? "一件东西" : (title ?? "") }
    var coverURL: String { cover ?? "" }
    var paid: Double { amount ?? 0 }
    var message: String { (words ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// 0909 三期：券卡。正文里只有编号和名字，状态现去 /api/shop/ticket 取
struct TicketUseCard: Codable, Equatable {
    let id: Int
    let title: String?
    let cover: String?

    var name: String { (title ?? "").isEmpty ? "一张券" : (title ?? "") }
    var coverURL: String { cover ?? "" }
}

struct ChoiceQuestionCard: Codable, Equatable {
    let id: String
    let question: String
    let options: [String]
    let placeholder: String?
    var answered: Bool?
    var answer: String?
    var answeredAt: String?

    enum CodingKeys: String, CodingKey {
        case id, question, options, placeholder, answered, answer
        case answeredAt = "answered_at"
    }
}

/// 陈璟现做的一页，她点一下在 app 里全屏打开。
/// page 是 alcove.ob-memory.uk 下的文件名（qixi.html 这种），不写全 URL。
struct PlayPageCard: Decodable, Equatable {
    let title: String
    let subtitle: String
    let page: String
    let emoji: String?

    var url: URL? {
        if page.hasPrefix("http") { return URL(string: page) }
        return URL(string: "https://alcove.ob-memory.uk/" + page)
    }
}

struct ReadingShareCard: Decodable, Equatable {
    struct Quote: Decodable, Equatable, Identifiable {
        let chapter: Int
        let text: String
        let note: String
        let time: String
        var id: String { "\(chapter)|\(time)|\(text)" }
    }
    let book: String
    let author: String
    let quotes: [Quote]
}

/// 占星室发进聊天的那次占卜（服务端 tarot.ask_card）。text 字段是给陈璟读的人话，app 不显示
struct TarotAskCard: Decodable, Equatable {
    struct Card: Decodable, Equatable, Identifiable {
        let id: String
        let name: String
        let reversed: Bool
        let position: String
        let positionName: String
        let keywords: [String]
        enum CodingKeys: String, CodingKey {
            case id, name, reversed, position, keywords
            case positionName = "position_name"
        }
    }
    let id: String
    let ts: String
    let spread: String
    let spreadName: String
    let question: String
    let cards: [Card]
    /// 谁抽的：her / him（0903 凌晨陈璟也能自己抽了）
    let by: String?
    /// 客观解读（服务端查表拼的，0903）
    let interp: TarotInterpCard?
    enum CodingKeys: String, CodingKey {
        case id, ts, spread, question, cards, by, interp
        case spreadName = "spread_name"
    }
    var byHim: Bool { by == "him" }
}

/// 聊天卡里那段客观解读（tarot_reading.build 的输出，只取要画的字段）
struct TarotInterpCard: Decodable, Equatable {
    struct Card: Decodable, Equatable, Identifiable {
        let id: String
        let name: String
        let reversed: Bool
        let positionName: String
        let text: String
        let advice: String
        enum CodingKeys: String, CodingKey {
            case id, name, reversed, text, advice
            case positionName = "position_name"
        }
    }
    let categoryName: String
    let overall: String
    let cards: [Card]
    let relations: [String]
    let advice: [String]
    let oneline: String
    enum CodingKeys: String, CodingKey {
        case overall, cards, relations, advice, oneline
        case categoryName = "category_name"
    }
}

/// 0903 凌晨她要的：陈璟出题、她在聊天页自己抽（tarot.offer_card）。cards 抽满就 done
struct TarotOfferCard: Decodable, Equatable {
    struct Position: Decodable, Equatable, Identifiable {
        let key: String
        let name: String
        var id: String { key }
    }
    let id: String
    let ts: String
    let spread: String
    let spreadName: String
    let question: String
    let positions: [Position]
    let cards: [TarotAskCard.Card]
    let done: Bool
    let interp: TarotInterpCard?
    enum CodingKeys: String, CodingKey {
        case id, ts, spread, question, positions, cards, done, interp
        case spreadName = "spread_name"
    }
}

struct WorkDeliveryCard: Codable, Equatable {
    let taskId: Int
    let title: String
    let status: String
    let result: String
    let artifacts: [String]
    let finishedAt: String

    enum CodingKeys: String, CodingKey {
        case title, status, result, artifacts
        case taskId = "task_id"
        case finishedAt = "finished_at"
    }
}

struct GhostActivityCard: Decodable, Equatable {
    struct Item: Decodable, Equatable, Identifiable {
        let time: String
        let desc: String
        var id: String { time + "|" + desc }
    }
    let wake: String
    let duration: Int
    let items: [Item]
    let insideSummary: String?

    enum CodingKeys: String, CodingKey {
        case wake, duration, items
        case insideSummary = "inside_summary"
    }
}

// 0730 过程记录的一条。kind: thinking | text | tool
/// 1117 她：trace 里「Ran / Used」「mcp__browser__browser_screenshot」看不懂 → 工具名翻成她看得懂的中文
extension ActivityItem {
    var zhName: String {
        let n = toolName
        if n.hasPrefix("mcp__") {
            let last = n.components(separatedBy: "__").last ?? n
            let key = last.hasPrefix("browser_") ? String(last.dropFirst(8)) : last
            let browser: [String: String] = [
                "navigate": "打开网页", "screenshot": "截屏", "eval": "读网页", "get_text": "读网页上的字",
                "get_dom": "读网页结构", "click": "点了一下", "click_xy": "点了一下", "type": "打字",
                "press_key": "按了个键", "scroll": "翻页", "wait": "等一下", "tab_new": "开新标签页",
                "tab_switch": "换标签页", "tab_list": "看开着的标签页"]
            if n.contains("browser"), let z = browser[key] { return z }
            return "用了 " + last
        }
        let map: [String: String] = [
            "Bash": "跑命令", "Read": "看文件", "Write": "写文件", "Edit": "改文件", "MultiEdit": "改文件",
            "Glob": "找文件", "Grep": "在文件里找字", "WebSearch": "上网搜", "WebFetch": "读网页",
            "TodoWrite": "记待办", "Task": "派帮手", "Agent": "派帮手", "Skill": "翻手册", "NotebookEdit": "改笔记本"]
        return map[n] ?? (n.isEmpty ? "用了工具" : n)
    }
}

struct ActivityItem: Identifiable, Equatable {
    let id = UUID()
    let kind: String
    let content: String
    let t: Double
    /// 0820 她要的：原始工具名（同类合并计数用）+ 我敲命令时手写的那句人话说明。
    /// 以前只送一句揉好的「跑了条命令」过来，说明在路上被扔了，
    /// 她那边只看得见一个总数，看不见我到底干了啥。
    let toolName: String
    let desc: String
    let command: String
    let output: String
    let isError: Bool
    /// 1129 #6360 截屏、看图那一步后台存下来的图（/attachments/tool-xxx.jpg），没有就是空
    let image: String

    init?(json: [String: Any]) {
        guard let k = json["kind"] as? String,
              let c = json["content"] as? String, !c.isEmpty else { return nil }
        self.kind = k
        self.toolName = (json["name"] as? String) ?? ""
        self.desc = ((json["desc"] as? String) ?? "")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        self.command = (json["command"] as? String) ?? ""
        self.output = (json["output"] as? String) ?? ""
        self.isError = (json["is_error"] as? Bool) ?? false
        self.image = (json["image"] as? String) ?? ""
        // 思绪保留原有段落；只有工具等摘要需要压成单行。
        let cleaned = c
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
        if k == "think" || k == "thinking" {
            self.content = cleaned.trimmingCharacters(in: .whitespaces)
        } else {
            self.content = cleaned
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespaces)
        }
        if let d = json["t"] as? Double { self.t = d }
        else if let i = json["t"] as? Int { self.t = Double(i) }
        else { self.t = 0 }
    }

    var icon: String {
        switch kind {
        case "thinking", "think": return "circle.dotted"
        case "tool":
            // 0818 名字改成人话之后（tool_names.py），图标按新词认
            let c = content
            if c.contains("记忆") || c.contains("OB") || c.contains("记了一笔") || c.contains("备忘") { return "brain.head.profile" }
            if c.contains("日记") || c.contains("信") || c.contains("情书") { return "book.closed" }
            if c.contains("图") || c.contains("截") || c.contains("相册") || c.contains("表情") || c.contains("照片") { return "photo" }
            if c.contains("语音") { return "waveform" }
            if c.contains("网页") || c.contains("搜") || c.contains("浏览器") || c.contains("小红书") || c.contains("标签") { return "globe" }
            if c.contains("花园") || c.contains("论坛") || c.contains("社区") || c.contains("帖") || c.contains("漂流瓶") { return "leaf" }
            if c.contains("丧尸") || c.contains("桌游") || c.contains("大富翁") || c.contains("牌") || c.contains("骰") || c.contains("beside you") { return "gamecontroller" }
            if c.contains("小镇") || c.contains("乌有乡") || c.contains("明信片") || c.contains("走") || c.contains("门") || c.contains("小院") { return "map" }
            if c.contains("提交") || c.contains("代码") { return "chevron.left.forwardslash.chevron.right" }
            if c.contains("服务") || c.contains("机器") || c.contains("容器") { return "gearshape" }
            if c.contains("接口") || c.contains("消息") || c.contains("聊天") || c.contains("工作室") { return "antenna.radiowaves.left.and.right" }
            if c.contains("文件") || c.contains("文档") || c.contains("PDF") { return "doc.text" }
            if c.contains("脚本") || c.contains("命令") || c.contains("终端") || c.contains("测试") { return "terminal" }
            if c.contains("旅行") { return "airplane" }
            if c.contains("数据库") { return "cylinder" }
            return "play.fill"
        default: return "quote.closing"
        }
    }
    var stamp: String {
        t >= 60 ? String(format: "%.0fm%02.0fs", (t / 60).rounded(.down), t.truncatingRemainder(dividingBy: 60))
                : String(format: "%.1fs", t)
    }
}

struct Sticker: Identifiable, Equatable {
    let id: String
    let owner: String
    let name: String
    let description: String
    let emotionTags: [String]
    let url: String
    /// 1103 她要的分类（可多选）；后端 stickers.categories
    let categories: [String]
    /// 原图宽高（后端量的）；0 ＝不知道，聊天里就退回老的方格
    let width: Int
    let height: Int

    /// 1103 #4680 她定的七类，面板上按这个顺序排；后端要是出现别的类名，接在后面
    static let categoryOrder = ["撒娇亲亲", "开心得意", "生气嫌弃", "委屈难过", "色色", "日常回应", "梗库"]

    init?(json: [String: Any]) {
        guard let id = json["id"] as? String,
              let url = json["url"] as? String else { return nil }
        self.id = id
        self.owner = json["owner"] as? String ?? "user"
        self.name = json["name"] as? String ?? ""
        self.description = json["description"] as? String ?? ""
        self.emotionTags = json["emotion_tags"] as? [String] ?? []
        self.url = url
        self.categories = json["categories"] as? [String] ?? []
        self.width = (json["width"] as? NSNumber)?.intValue ?? 0
        self.height = (json["height"] as? NSNumber)?.intValue ?? 0
    }

    var jsonObject: [String: Any] {
        ["id": id, "owner": owner, "name": name, "description": description,
         "emotion_tags": emotionTags, "url": url, "categories": categories,
         "width": width, "height": height]
    }

    /// 宽 / 高；不知道就当方的
    var aspect: CGFloat {
        width > 0 && height > 0 ? CGFloat(width) / CGFloat(height) : 1
    }

    /// 按原比例塞进 side×side 的框里：长边顶满，短边跟着比例走
    func fitSize(_ side: CGFloat) -> CGSize {
        aspect >= 1 ? CGSize(width: side, height: side / aspect) : CGSize(width: side * aspect, height: side)
    }

    /// 搜索：名字、说明、标签、分类里有这几个字就算
    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return true }
        let hay = ([name, description] + emotionTags + categories).joined(separator: " ").lowercased()
        return q.split(separator: " ").allSatisfy { hay.contains($0) }
    }

    // 与 PWA stickerDescForAI 保持一致的注入文本
    var descForAI: String {
        var s = "[表情: \(name.isEmpty ? "未命名" : name)] \(description)"
        if !emotionTags.isEmpty { s += " (\(emotionTags.joined(separator: ", ")))" }
        return s
    }
}

// OB 记忆召回记录：prompt 匹配她的消息，content 是召回的记忆原文
struct RecallItem {
    let prompt: String
    let content: String
    let ts: String
    /// 1001 打字卡：聊天页每按一键都会把可见的轮重算一遍、每轮翻全部召回，
    /// 日期和压空白后的 prompt 原来每次现算，改成收到时算一次存着
    let date: Date?
    let normPrompt: String

    init?(json: [String: Any]) {
        guard let prompt = json["prompt"] as? String,
              let content = json["content"] as? String else { return nil }
        self.prompt = prompt
        self.content = content
        let stamp = json["ts"] as? String ?? ""
        self.ts = stamp
        self.date = Self.isoFrac.date(from: stamp) ?? Self.iso.date(from: stamp)
        self.normPrompt = Self.norm(prompt)
    }

    private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private static let iso = ISO8601DateFormatter()

    // 与 PWA formatRecallCards 同款切卡：按 [bucket_id: 分段
    var cards: [(date: String, body: String)] {
        let parts = content.components(separatedBy: "[bucket_id:")
            .enumerated()
            .compactMap { i, p -> String? in
                let s = (i == 0 ? p : "[bucket_id:" + p)
                    .replacingOccurrences(of: #"^===[^\n]*\n?"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return s.isEmpty ? nil : s
            }
        var out: [(String, String)] = []
        for p in parts {
            var date = ""
            if let r = p.range(of: #"\[(?:created|date):([0-9.\-]+)\]"#, options: .regularExpression) {
                date = String(p[r]).replacingOccurrences(of: #"[\[\]]|created:|date:"#, with: "", options: .regularExpression)
            }
            let lines = p.components(separatedBy: "\n")
            let body = (lines.first?.hasPrefix("[bucket_id:") == true
                        ? lines.dropFirst().joined(separator: "\n") : p)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty { out.append((date, body)) }
        }
        return out.isEmpty ? [("", content)] : out
    }

    static func norm(_ s: String) -> String {
        s.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// 0928 新召回（LMC）的格式：「## 段」底下一行「- 」开头一样东西，接着几行正文。
    /// 老的按 [bucket_id: 切，新格式整段糊成一张卡、## 和开头那句说明都露在外面（她 0928 截的图）。
    /// 切成：哪一段（她在说的 / 一整卷 / 想起来的 / 原话片段 / 图）、标题、日期这类小字、正文。
    var lmcCards: [RecallCard] {
        guard content.contains("## ") else { return [] }
        var out: [RecallCard] = []
        var section = ""
        var head: String?
        var lines: [String] = []

        func sectionName(_ raw: String) -> String {
            if raw.contains("专名") { return "她在说的" }
            if raw.contains("事件卷") { return "一整卷" }
            if raw.contains("图片") { return "图" }
            if raw.contains("原话") { return "原话片段" }
            return "想起来的"
        }
        func flush() {
            guard let h = head else { return }
            var body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            body = body.replacingOccurrences(of: "我当时说：", with: "他当时说：")
                .replacingOccurrences(of: "我记的：", with: "他记的：")
                .replacingOccurrences(of: #"，想看全文：python3 [^）]*"#, with: "", options: .regularExpression)
            var title = h
            var meta = ""
            var thumb = ""
            if h.hasPrefix("《"), let end = h.range(of: "》") {
                title = String(h[h.index(after: h.startIndex)..<end.lowerBound])
                meta = String(h[end.upperBound...])
                    .replacingOccurrences(of: "（", with: " ").replacingOccurrences(of: "）", with: " ")
                    .trimmingCharacters(in: .whitespaces)
            } else if h.hasPrefix("["), let end = h.range(of: "]") {
                let label = String(h[h.index(after: h.startIndex)..<end.lowerBound])
                let rest = String(h[end.upperBound...]).trimmingCharacters(in: .whitespaces)
                let day = rest.range(of: #"\d{4}-\d{2}-\d{2}"#, options: .regularExpression).map { String(rest[$0]) } ?? ""
                if section == "图" {
                    // 0928 她要的：图那段卡片右边带小图；1103 她改：照片被想起一定要带字，他当时说/他记的也显示，空的那行（多半是「她当时：」）不出
                    title = label
                    meta = day
                    if let p = rest.split(separator: " ").first(where: { $0.hasPrefix("/") }) {
                        thumb = RecallCard.thumbPath(String(p))
                    }
                    body = body.components(separatedBy: "\n")
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { line in
                            guard let colon = line.firstIndex(of: "：") else { return !line.isEmpty }
                            return !line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces).isEmpty
                        }
                        .joined(separator: "\n")
                } else {
                    title = label.hasPrefix("原话") ? "原话" : label
                    meta = day
                    var said = rest
                    if !day.isEmpty { said = said.replacingOccurrences(of: day, with: "") }
                    body = (said.trimmingCharacters(in: .whitespaces) + (body.isEmpty ? "" : "\n" + body))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
            } else if section == "她在说的", let colon = h.range(of: "：") {
                title = String(h[..<colon.lowerBound])
                body = String(h[colon.upperBound...]) + (body.isEmpty ? "" : "\n" + body)
            }
            out.append(RecallCard(id: out.count, section: section, title: title, meta: meta, body: body, thumb: thumb))
            head = nil
            lines = []
        }

        // 0928：钩子只在给前端的存档末尾捎一行 [panel-thumbs]{标题: 小图地址}（照片生成的那条记忆），他那边收不到
        var panelThumbs: [String: String] = [:]
        for raw in content.components(separatedBy: "\n") {
            if raw.hasPrefix("[新脑子") { continue }
            if raw.hasPrefix("[panel-thumbs]") {
                flush()
                if let data = String(raw.dropFirst("[panel-thumbs]".count)).data(using: .utf8),
                   let m = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
                    panelThumbs = m
                }
                continue
            }
            if raw.hasPrefix("## ") {
                flush()
                section = sectionName(raw)
                continue
            }
            if raw.hasPrefix("- ") {
                flush()
                head = String(raw.dropFirst(2))
                continue
            }
            if head != nil {
                lines.append(raw.hasPrefix("  ") ? String(raw.dropFirst(2)) : raw)
            }
        }
        flush()
        if !panelThumbs.isEmpty {
            for i in out.indices where out[i].thumb.isEmpty {
                if let t = panelThumbs[out[i].title] { out[i].thumb = t }
            }
        }
        return out
    }
}

struct RecallCard: Identifiable {
    let id: Int          // 第几张（切法固定，重画时编号不变，展开状态才记得住）
    let section: String
    let title: String
    let meta: String
    let body: String
    var thumb: String = ""   // 图那段的小图地址（/api/...），拼 AlcoveAPI.base 用

    /// 服务器上图的路径 → 小图地址。规矩照后端 lmc5_api._image_thumb（相册 / 世界之窗 / 聊天附件三种）
    static func thumbPath(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent
        guard !name.isEmpty else { return "" }
        if path.contains("/album_media/"),
           name.range(of: #"^ph_[0-9a-f]{20}\.(jpg|png|webp|gif)$"#, options: .regularExpression) != nil {
            return "/api/album/media/" + (name as NSString).deletingPathExtension + "_thumb.jpg"
        }
        if path.contains("/window_media/"), name.range(of: #"^[0-9a-f]{32}\.jpg$"#, options: .regularExpression) != nil {
            return "/api/window/media/" + name + ".thumb.jpg"
        }
        return "/api/attachments/thumb/" + name
    }
}

extension ISO8601DateFormatter {
    static let alcove: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    static let alcoveFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}

/// 0820：sheet(item:) 要 Identifiable，给「点开的那一段思绪 / 那一组命令」各包一层
struct OneThought: Identifiable {
    let text: String
    var id: String { text }
}

struct OneTrail: Identifiable {
    let items: [ActivityItem]
    var id: String { items.map(\.id.uuidString).joined() }
}

// MARK: - 0902 语音卡片：录完先听写 + 判情绪，她看过再发

/// 服务端 /voice/stt + /voice/emotion 的结果。text 是转文字；emotion 那几样只在卡片上给她看，
/// 发出去之后她的气泡只带 text，情绪随注入只给陈璟。
struct VoiceAnalysis: Equatable {
    var text: String
    var token: String = ""
    var engine: String = ""
    var emotion: String = ""
    var emotionZh: String = ""
    var confidence: Double = 0
    var hint: String = ""
    var tone: String = ""
    /// 1022：她说外语时机器翻的中文（服务端 /voice/emotion 带回来）；中文的语音是空的
    var zh: String = ""

    var hasEmotion: Bool { !hint.isEmpty || !emotionZh.isEmpty }
}

/// 打字框上方那张还没发出去的语音
struct PendingVoice: Equatable {
    let data: Data
    let seconds: Int
    var analysis: VoiceAnalysis? = nil
    var emotionPending = false
    var error: String? = nil
}


struct FavoriteForwardPayload: Decodable {
    let forward_id: String
    let items: [Item]
    struct Item: Decodable {
        let favorite_id: Int
        let kind: String
        let title: String
        let atype: String
        let members: [Member]
    }
    struct Member: Decodable {
        let ts: String
        let text: String
        let role: String
        let attachment_url: String?
        let attachment_type: String?
        let audio_zh: String?
    }
    var label: String {
        if items.count > 1 { return "多条收藏" }
        if items.first?.kind == "thread" { return "聊天记录" }
        if items.first?.atype == "audio" { return "语音" }
        if items.first?.atype == "image" { return "图片" }
        return "单条消息"
    }
    var preview: String {
        items.flatMap { $0.members }.prefix(3).map {
            ($0.role == "user" ? "陈霁：" : "陈璟：") + ($0.text.isEmpty ? "[附件]" : $0.text)
        }.joined(separator: "\n")
    }
}


struct SceneChatCard: Decodable {
    let no: Int
    let title: String
    let day: String?
    let note: String?
    let count: Int?
}

struct PondChatCard: Decodable {
    let id: String
    let kind: String?
    let text: String
}

struct EarsChatCard: Decodable {
    let id: Int
    let no: Int
    let title: String
    let title_zh: String?
    let duration: Double?
}

struct MemoryChatCard: Decodable {
    let id: Int
    let title: String
    let thread: String?
    let day: String?
}
