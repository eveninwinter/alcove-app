import Foundation
import UIKit
import WebKit
import MetricKit   // 1130 #6488 AppDiag 用
import ImageIO

// Alcove 后端网络层。所有请求走 https://alcove.ob-memory.uk，
// 鉴权由服务端代理层注入，客户端无需登录态。
enum AlcoveAPI {
    /// 1230 #8411 家有两扇门（老域名 / 直接进服务器），现在走哪扇问 HomeDoor
    static var homeBase: URL { HomeDoor.now }
    /// 1113 #5118 搬家「试新家」：打开以后整个 App 连新机器的测试通道（划掉 App 重开生效，钥匙 cookie 跟着新地址装）
    static let newHomeBase = URL(string: "https://alcove-next.ob-memory.uk")!
    static let tryNewHomeKey = "alcoveTryNewHome"
    static var tryingNewHome: Bool { UserDefaults.standard.bool(forKey: tryNewHomeKey) }
    /// 1205 #6984 旧家（救生艇）是单独一页、单独一扇门；聊天页和整个 App 永远连新家，不跟着切
    static let oldHomeBase = URL(string: "https://alcove-old.ob-memory.uk")!
    static var base: URL { tryingNewHome ? newHomeBase : homeBase }

    /// 1112 #5044 锁门：外网进来的请求后台都要这把钥匙（CI 从 GitHub Secrets 注入 Info.plist 的 AlcoveLocToken，跟位置上报同一把）。
    /// 我们自己的请求带在头里；AsyncImage、播放器、网页这些不走我们 session 的，靠同名 cookie 带过去
    static let appKey: String = (Bundle.main.object(forInfoDictionaryKey: "AlcoveLocToken") as? String ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)

    /// 开 App 时调一次：系统 cookie 库和网页（WKWebView）的 cookie 库各放一份钥匙
    static func installKeyCookie() {
        guard !appKey.isEmpty, let host = base.host,
              let cookie = HTTPCookie(properties: [
                .domain: host, .path: "/", .name: "alcove_key", .value: appKey,
                .secure: "TRUE", .expires: Date(timeIntervalSinceNow: 10 * 365 * 86400),
              ]) else { return }
        HTTPCookieStorage.shared.cookieAcceptPolicy = .always
        HTTPCookieStorage.shared.setCookie(cookie)
        DispatchQueue.main.async {
            WKWebsiteDataStore.default().httpCookieStore.setCookie(cookie)
        }
    }

    static let session: URLSession = {
        installKeyCookie()
        let cfg = URLSessionConfiguration.default
        if !appKey.isEmpty { cfg.httpAdditionalHeaders = ["X-Alcove-Key": appKey] }
        cfg.timeoutIntervalForRequest = 35
        cfg.waitsForConnectivity = true
        return URLSession(configuration: cfg)
    }()

    /// ISO-8601 timestamps contain `+08:00`. `urlQueryAllowed` leaves `+`
    /// untouched, but form-style query decoders read it as a space. Exclude the
    /// query separators explicitly so exact history lookups survive the trip.
    private static func timestampQueryValue(_ value: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    struct PollResult {
        var records: [ChatMessage]
        var lastTs: String?
        var isTyping: Bool
        var currentTool: String?
        // 0829 原生来电：poll 捎带的通话状态（idle/ringing/accepted/declined）
        var callState: String = "idle"
        var callId: String = ""
        // 0926 API 房间流式：还没说完的半截（say / thinking / native_thinking）
        var apiPartial: [String: Any]? = nil
        // 1001 贴表情：上次轮询之后谁给哪条贴了什么（老消息上新贴的也在这）
        var reactionUpdates: [[String: Any]] = []
        // 1010 #3555：后台刚删掉的（重来 / 编辑 / 她在终端回退），每条 {ts, role}
        var removed: [[String: Any]] = []
        // 1022 #4225 她的「我睡着了」：服务端那边她一发消息就自动关，勾要跟着走
        var herAsleep: Bool = false
    }

    // 0730 实时预览：他一说完一段就先给她看，不等整轮工具跑完。
    // 数据来自服务器上 stream_watcher 盯 transcript，永不落库（手册K）。
    struct LiveState: Equatable {
        var active: Bool = false
        var turnID: String = ""
        var lastSeq: Int = -1
        var thinking: String = ""
        var nativeThinking: String = ""
        var say: String = ""
        // 最新正文先扣住：后续还有动作时才证明它不是最终答案。
        var pendingSay: String = ""
        var tool: String = ""
        var tools: [LiveTool] = []
        var timeline: [LiveProcessItem] = []
        var said: Int = 0
        var thinkingParagraphs: Int = 0
        var elapsed: Int = 0
        var error: String?
        var finishing: Bool = false
        var messageID: String?

        var isEmpty: Bool {
            say.isEmpty && thinking.isEmpty && nativeThinking.isEmpty && tools.isEmpty && error == nil
        }

        var shouldShowPreview: Bool {
            let hasTool = !tool.isEmpty || timeline.contains { $0.kind == "tool" }
            let hasProcess = hasTool || thinkingParagraphs > 1
            return hasProcess && (!thinking.isEmpty || !say.isEmpty || hasTool)
        }
    }

    struct LiveTool: Identifiable, Equatable {
        let id: String
        var name: String
        var done: Bool = false
        var ok: Bool?
    }

    struct LiveProcessItem: Identifiable, Equatable {
        let id: String
        var kind: String
        var text: String
        var done: Bool = false
        var ok: Bool?

        var icon: String {
            guard kind == "tool" else { return "quote.bubble" }
            // 实时预览那条带子跟落库的轨迹用同一套词（tool_names.py），图标也同一套
            let c = text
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
            return done ? (ok == false ? "xmark.circle" : "checkmark.circle") : "play.circle"
        }
    }

    struct LiveEvent: Decodable {
        let turnID: String
        let seq: Int
        let event: String
        let delta: String?
        let ts: String
        let toolCallID: String?
        let name: String?
        let ok: Bool?
        let messageID: String?
        let reason: String?

        enum CodingKeys: String, CodingKey {
            case turnID = "turn_id", seq, event, delta, ts
            case toolCallID = "tool_call_id", name, ok
            case messageID = "message_id", reason
        }
    }

    // 主聊天段落流。snapshot 与增量共用一条 SSE，所以字段刻意保持可选；
    // snapshot 没有 seq/event/ts，事件名取 SSE 的 event: 行。
    struct ParagraphLiveEvent: Decodable {
        struct Item: Decodable {
            let kind: String
            let content: String
            let ts: Double?
        }

        let seq: Int?
        let event: String?
        let turnID: String?
        let content: String?
        let active: Bool?
        let thinking: String?
        let say: String?
        let tool: String?
        let said: Int?
        let elapsed: Int?
        let done: Bool?
        let items: [Item]?

        enum CodingKeys: String, CodingKey {
            case seq, event, content, active, thinking, say, tool, said, elapsed, done, items
            case turnID = "turn_id"
        }
    }

    static func fullURL(_ path: String) -> URL {
        let u = URL(string: path, relativeTo: base)!.absoluteURL
        return tryingNewHome ? u : HomeDoor.route(u)   // 存下来的整条网址可能是另一扇门的
    }

    /// 1128 #6356 他 Read 过的服务器上的图（后台 /files/image 压成 JPEG 给）
    static func readImageURL(_ serverPath: String) -> URL {
        var c = URLComponents(url: fullURL("/api/files/image"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "path", value: serverPath)]
        return c.url!
    }

    // attachment_url "/attachments/x.jpg" -> https://.../api/attachments/x.jpg
    static func attachmentURL(_ raw: String) -> URL {
        let p = raw.hasPrefix("/attachments")
            ? "/api/attachments" + raw.dropFirst("/attachments".count)
            : raw
        return fullURL(String(p))
    }

    /// Small cached preview for chat timelines. Tapping still opens the
    /// original attachmentURL, so this only improves first paint and scrolling.
    static func attachmentThumbnailURL(_ raw: String) -> URL {
        guard raw.hasPrefix("/attachments/") else { return attachmentURL(raw) }
        let name = String(raw.dropFirst("/attachments/".count))
        return fullURL("/api/attachments/thumb/\(name)")
    }

    // sticker url "/stickers/x.jpg" 直接挂在域名根（18003 静态目录）
    static func stickerURL(_ raw: String) -> URL { fullURL(raw) }

    private static func getJSON(_ path: String) async throws -> [String: Any] {
        let (data, _) = try await HomeDoor.again { try await session.data(from: fullURL(path)) }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }
        return obj
    }

    private static func postJSON(_ path: String, body: [String: Any]) async throws -> [String: Any] {
        let bytes = try JSONSerialization.data(withJSONObject: body)
        let (data, _) = try await HomeDoor.again {
            var req = URLRequest(url: fullURL(path))
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = bytes
            if body["cid"] != nil { req.setValue("1", forHTTPHeaderField: HomeDoor.safeTwice) }
            return try await session.data(for: req)
        }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }
        return obj
    }

    // 圆桌用的两个通用口子（0731）。上面那两个是 private，别的文件够不着。
    static func getRaw(_ path: String) async throws -> [String: Any] {
        try await getJSON(path)
    }

    static func postRaw(_ path: String, body: [String: Any]) async throws -> [String: Any] {
        try await postJSON(path, body: body)
    }

    // 0919 她要的三个房间：聊天页现在只拉当前房间（cli / sdk / api）的记录。
    // 存 UserDefaults，冷启动接着上次的房间；后端接口不带 room 就是全部，老路不受影响。
    static var chatRoom: String {
        get { UserDefaults.standard.string(forKey: "alcove.chatRoom") ?? "cli" }
        set { UserDefaults.standard.set(newValue, forKey: "alcove.chatRoom") }
    }
    private static var roomQuery: String { "&room=\(chatRoom)" }
    /// 只有 api 是「旁边的屋子」——不跟开关走、不碰 tmux，发的东西要带上房间名。
    /// 1125 #6040 pi 改成跟 tmux / SDK 一样的通道（拨到 pi 就住在 main 里），按主屋那条路发
    static var isSideRoom: Bool { chatRoom == "api" }

    static func history(limit: Int = 300) async throws -> [ChatMessage] {
        let room = chatRoom   // 等回来的工夫她可能切了房间，存的时候认发问那一刻的
        let obj = try await getJSON("/api/history?limit=\(limit)" + roomQuery)
        // 1229 回来的是报错（后台正重启）就当没拿到，别拿空的把屏上和手机里存的盖掉
        guard let raw = obj["records"] as? [[String: Any]] else { throw URLError(.badServerResponse) }
        if limit >= 300 { ChatShelf.replace(raw, room: room) }
        return raw.compactMap(ChatMessage.init(json:))
    }

    static func history(before: String, limit: Int = 300) async throws -> [ChatMessage] {
        let encoded = timestampQueryValue(before)
        let obj = try await getJSON("/api/history?limit=\(limit)&before=\(encoded)" + roomQuery)
        return (obj["records"] as? [[String: Any]] ?? []).compactMap(ChatMessage.init(json:))
    }

    static func history(around ts: String) async throws -> [ChatMessage] {
        let encoded = timestampQueryValue(ts)
        let obj = try await getJSON("/api/chat-around?ts=\(encoded)" + roomQuery)
        return (obj["records"] as? [[String: Any]] ?? []).compactMap(ChatMessage.init(json:))
    }

    static func searchHistory(query: String = "", day: String = "", type: String = "",
                              limit: Int = 500) async throws -> [ChatMessage] {
        let q = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        let d = day.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? day
        let t = type == "all" ? "" : type
        let obj = try await getJSON("/api/chat-search?q=\(q)&day=\(d)&type=\(t)&limit=\(limit)" + roomQuery)
        return (obj["records"] as? [[String: Any]] ?? []).compactMap(ChatMessage.init(json:))
    }

    static func calendarCounts(month: String) async throws -> [String: Int] {
        let obj = try await getJSON("/api/chat-calendar?month=\(month)")
        var out: [String: Int] = [:]
        for row in obj["days"] as? [[String: Any]] ?? [] {
            if let day = row["day"] as? String { out[day] = (row["count"] as? NSNumber)?.intValue ?? 0 }
        }
        return out
    }

    static func poll(since: String?, limit: Int = 100) async throws -> PollResult {
        var path = "/api/poll?limit=\(limit)" + roomQuery
        if let s = since, !s.isEmpty {
            let enc = timestampQueryValue(s)
            path += "&since=\(enc)"
        }
        let room = chatRoom
        let obj = try await getJSON(path)
        let chat = obj["chat"] as? [String: Any] ?? [:]
        let raw = chat["new_records"] as? [[String: Any]] ?? []
        if !raw.isEmpty { ChatShelf.merge(raw, room: room) }   // 1229 手机里那份跟着添新的
        let status = obj["status"] as? [String: Any] ?? [:]
        let call = status["call"] as? [String: Any] ?? [:]
        return PollResult(
            records: raw.compactMap(ChatMessage.init(json:)),
            lastTs: chat["last_ts"] as? String,
            isTyping: status["is_typing"] as? Bool ?? false,
            currentTool: status["current_tool"] as? String,
            // 回包里没写通话状态（前门报错、后台正重启）就留空，不当成挂断；CallManager 只认明写的 "idle"
            callState: call["state"] as? String ?? "",
            callId: call["call_id"] as? String ?? "",
            apiPartial: status["api_partial"] as? [String: Any],
            reactionUpdates: chat["reaction_updates"] as? [[String: Any]] ?? [],
            removed: chat["removed"] as? [[String: Any]] ?? [],
            herAsleep: status["her_asleep"] as? Bool ?? false)
    }

    /// 1023 #4232：开 App / 打开开关那一下先问服务端（以前只靠主聊天轮询，没轮询过就一直显示关）
    static func herSleep() async throws -> Bool {
        let obj = try await getJSON("/api/status/sleep")
        return obj["asleep"] as? Bool ?? false
    }

    /// 1022 #4225 加号菜单「我睡着了」：开 / 关
    static func setHerSleep(_ asleep: Bool) async throws {
        _ = try await postJSON("/api/status/sleep", body: ["asleep": asleep])
    }

    /// 1001 她给一条消息贴 emoji（再贴就换掉她上次贴的）
    static func react(ts: String, role: String, emoji: String) async throws {
        _ = try await postJSON("/api/chat/react", body: ["ts": ts, "role": role, "who": "user", "emoji": emoji])
    }

    /// 来电回执：answer / decline / end
    static func callAction(_ action: String) async throws {
        _ = try await postJSON("/api/call/\(action)", body: [:])
    }

    /// 她拨出：asleep=true 是睡眠闸门没放行（没接通）。
    /// 0831 任务#1195：顺带把 call_id 带回来——通话页靠它去取这一通的记录
    /// 1202 #6721：video=true 是她点的「视频通话」，服务端给他的拨号场记换成视频那份
    static func callDial(video: Bool = false) async throws -> (ok: Bool, asleep: Bool, callID: String) {
        let obj = try await postJSON("/api/call/dial", body: video ? ["video": true] : [:])
        let call = obj["call"] as? [String: Any] ?? [:]
        return (obj["ok"] as? Bool ?? false,
                obj["asleep"] as? Bool ?? false,
                call["call_id"] as? String ?? "")
    }

    /// 现在这通电话是哪一通（接起来电时用：铃是服务器推的，call_id 得回头问）
    static func callCurrentID() async throws -> String {
        try await callCurrent().id
    }

    /// 1202 #6726 接起来电时连带问一句：他打的是不是视频（call(视频)）
    static func callCurrent() async throws -> (id: String, video: Bool) {
        let obj = try await getJSON("/api/call/status")
        let call = obj["call"] as? [String: Any] ?? [:]
        return (call["call_id"] as? String ?? "", call["video"] as? Bool ?? false)
    }

    /// 把 /attachments/xxx.mp3 取回来（通话页提前下他那句的配音用）
    static func attachmentData(_ raw: String) async throws -> Data {
        guard let url = URL(string: "/api" + raw, relativeTo: base) else {
            throw URLError(.badURL)
        }
        let (data, _) = try await session.data(from: url)
        return data
    }

    /// 一通电话的逐句记录。通话中反复取（只取新的），事后展开也取它
    static func callHistory(callID: String) async throws -> [CallTurn] {
        guard !callID.isEmpty else { return [] }
        let obj = try await getJSON("/api/call/history?call_id=" + callID)
        let raw = obj["turns"] as? [[String: Any]] ?? []
        return raw.compactMap(CallTurn.init(json:))
    }

    /// 通话里她说的一段：录音 → 听写并注入主聊天，返回转写文本
    /// 1202 #6721 视频通话：video＝这一轮的镜头状态和画面（callVideoBody 拼的），纯语音通话传 nil
    static func callSay(audio: Data, video: [String: Any]? = nil) async throws -> String {
        var body: [String: Any] = ["audio_b64": audio.base64EncodedString()]
        if let video { body["video"] = video }
        let obj = try await postJSON("/api/call/say", body: body)
        guard let text = obj["text"] as? String, !text.isEmpty else {
            throw URLError(.badServerResponse)
        }
        return text
    }

    /// 0927 她要的：通话里打字说。后端不听写，直接当她这句注入、落通话记录
    static func callSayText(_ text: String, video: [String: Any]? = nil) async throws {
        var body: [String: Any] = ["text": text]
        if let video { body["video"] = video }
        let obj = try await postJSON("/api/call/say", body: body)
        guard obj["ok"] as? Bool == true else { throw URLError(.badServerResponse) }
    }

    /// 1202 #6721 他写了 ⟪看一眼⟫：念完拍一下送回去。她没说话，不进通话记录
    static func callPeek(video: [String: Any]) async throws {
        let obj = try await postJSON("/api/call/say", body: ["peek": true, "video": video])
        guard obj["ok"] as? Bool == true else { throw URLError(.badServerResponse) }
    }

    /// 拼 /call/say 的 video 字段：{"camera": unchosen|off|front|back, "frames": [base64…], "pinned": 钉住张数}
    static func callVideoBody(camera: String, shot: CallShot?) -> [String: Any] {
        ["camera": camera,
         "frames": (shot?.jpegs ?? []).map { $0.base64EncodedString() },
         "pinned": shot?.pinned ?? 0]
    }

    /// ‼️0831 任务#1195 起没人调这个了，留着只为手工排查用。
    /// 通话里他那句的配音由**服务端在落库那一刻就做好**，通话页直接取现成的 mp3。
    /// 别把它接回播放链路——"要放的时候才现合成"就是"读完一段停很久"的病根。
    static func callTTSAudio(text: String) async throws -> Data {
        let obj = try await postJSON("/api/call/tts", body: ["text": text])
        guard let path = obj["url"] as? String,
              let url = URL(string: "/api" + path, relativeTo: base) else {
            throw URLError(.badServerResponse)
        }
        let (data, _) = try await session.data(from: url)
        return data
    }

    // 返回服务器确认的记录；睡眠闸门拦下时 asleep=true
    /// cid：这句话的号。重发带同一个号，后台认得出是同一句，不落第二条（1228 #8335）
    static func send(text: String, cid: String? = nil) async throws -> (record: ChatMessage?, asleep: Bool) {
        var body: [String: Any] = ["text": text]
        if let cid { body["cid"] = cid }
        if isSideRoom { body["room"] = chatRoom }   // 0926 API 房间：后端直接交给中转站，不碰 tmux；1125 pi 房间落 pi.db
        let obj = try await postJSON("/api/send", body: body)
        // 1209 #7196 前门回 502 时也带一段 JSON（{"error":…}），以前当成发出去了、那句一直挂着；没写 ok 就算没发出去
        guard obj["ok"] as? Bool == true else { throw URLError(.badServerResponse) }
        let rec = (obj["record"] as? [String: Any]).flatMap(ChatMessage.init(json:))
        return (rec, obj["asleep"] as? Bool ?? false)
    }

    static func sendSticker(_ stk: Sticker, text: String?) async throws {
        var body: [String: Any] = ["role": "user", "sticker_id": stk.id,
                                   "sticker_desc": stk.descForAI]
        if let t = text, !t.isEmpty { body["text"] = t }
        if isSideRoom { body["room"] = chatRoom }   // 0926 落进 API 房间，后端直接叫 API 的他回（pi 同理）
        _ = try await postJSON("/api/chat-append", body: body)
    }

    static func stickers() async throws -> [Sticker] {
        let obj = try await getJSON("/api/stickers")
        let raw = obj["stickers"] as? [[String: Any]] ?? []
        return raw.compactMap(Sticker.init(json:))
    }

    /// 1010 #3557：每张表情近 60 天发过几次（她的我的都算），后端按最后一次用的时间倒序给。
    /// 走 /api/work/ 只是因为前门放行这个前缀，跟工作室无关
    static func stickerUsage() async throws -> [(id: String, count: Int)] {
        let obj = try await getJSON("/api/work/sticker-usage")
        let raw = obj["usage"] as? [[String: Any]] ?? []
        return raw.compactMap { row in
            guard let id = row["id"] as? String else { return nil }
            return (id: id, count: (row["count"] as? NSNumber)?.intValue ?? 0)
        }
    }

    static func recalls(limit: Int = 200) async throws -> [RecallItem] {
        let obj = try await getJSON("/api/recall/list?limit=\(limit)")
        let raw = obj["items"] as? [[String: Any]] ?? []
        return raw.compactMap(RecallItem.init(json:))
    }

    static func modelLabel() async throws -> String {
        let obj = try await getJSON("/api/cc/model")
        return obj["label"] as? String ?? ""
    }

    struct ScreenShareStatus {
        let id: String
        let status: String
        let requester: String
        let expiresIn: Int
    }

    static func screenShareStatus() async throws -> ScreenShareStatus {
        let obj = try await getJSON("/api/screen-share/status")
        return ScreenShareStatus(
            id: obj["id"] as? String ?? "",
            status: obj["status"] as? String ?? "idle",
            requester: obj["requester"] as? String ?? "陈璟",
            expiresIn: obj["expires_in"] as? Int ?? 0
        )
    }

    static func armScreenShare(requester: String = "陈璟") async throws {
        let obj = try await postJSON("/api/screen-share/arm", body: [
            "chat": "main", "requester": requester
        ])
        guard obj["ok"] as? Bool == true else { throw URLError(.cannotWriteToFile) }
    }

    static func declineScreenShare() async throws {
        let obj = try await postJSON("/api/screen-share/decline", body: [:])
        guard obj["ok"] as? Bool == true else { throw URLError(.cannotWriteToFile) }
    }

    static func terminalCapture(session: String = "main", lines: Int = 30) async throws -> String {
        let obj = try await getJSON("/api/terminal/capture?session=\(session)&lines=\(lines)")
        guard obj["ok"] as? Bool == true else { throw URLError(.cannotConnectToHost) }
        return obj["content"] as? String ?? ""
    }

    // 0822 SDK 终端页：后端把 SDK session 记录翻成 CLI 终端那个样子（❯ ∴ ● ⏺ ⎿）
    static func sdkTerminal(lines: Int = 120) async throws -> (content: String, busy: Bool) {
        let obj = try await getJSON("/api/sdk-shadow/terminal?lines=\(lines)")
        guard obj["ok"] as? Bool == true else { throw URLError(.cannotConnectToHost) }
        return (obj["content"] as? String ?? "", obj["busy"] as? Bool ?? false)
    }

    // 当前主聊天走的是 cli 还是 sdk（终端页默认跟着它开，但能手动切着看）
    static func sdkChannel() async throws -> String {
        let obj = try await getJSON("/api/sdk-shadow/status")
        return obj["channel"] as? String ?? "cli"
    }

    static func terminalSend(_ text: String, session: String = "main") async throws {
        let obj = try await postJSON("/api/terminal/send", body: [
            "session": session, "keys": text, "enter": true
        ])
        guard obj["ok"] as? Bool == true else { throw URLError(.cannotWriteToFile) }
    }

    static func terminalSendKey(_ key: String, session: String = "main") async throws {
        let obj = try await postJSON("/api/terminal/send", body: [
            "session": session, "key": key
        ])
        guard obj["ok"] as? Bool == true else { throw URLError(.cannotWriteToFile) }
    }

    // 0730 实时预览：他这一秒在想什么/说了什么/在跑什么工具
    static func liveStream() async throws -> LiveState {
        let obj = try await getJSON("/api/stream/current")
        var s = LiveState()
        s.active = obj["active"] as? Bool ?? false
        s.thinking = obj["thinking"] as? String ?? ""
        s.say = obj["say"] as? String ?? ""
        s.tool = obj["tool"] as? String ?? ""
        s.said = obj["said"] as? Int ?? 0
        s.elapsed = obj["elapsed"] as? Int ?? 0
        return s
    }

    // 攒气泡：气泡上屏入库但不触发回复，返回已攒条数
    static func sendHold(text: String, cid: String? = nil) async throws -> (held: Int, record: ChatMessage?) {
        var body: [String: Any] = ["text": text, "hold": true]
        if let cid { body["cid"] = cid }
        // 0927 任务#2998：API 房间攒的原来没带 room，掉进 tmux 的攒气泡队列，API 的他只看到最后一句
        if isSideRoom { body["room"] = chatRoom }
        let obj = try await postJSON("/api/send", body: body)
        guard obj["ok"] as? Bool == true else { throw URLError(.badServerResponse) }
        let rec = (obj["record"] as? [String: Any]).flatMap(ChatMessage.init(json:))
        return (obj["held"] as? Int ?? 0, rec)
    }

    static func heldCount() async throws -> Int {
        let obj = try await getJSON("/api/held")
        return obj["held"] as? Int ?? 0
    }

    static func answerChoice(cardID: String, answer: String) async throws {
        let obj = try await postJSON("/api/choice/respond", body: [
            "card_id": cardID, "answer": answer
        ])
        guard obj["ok"] as? Bool == true else { throw URLError(.cannotWriteToFile) }
    }

    static func uploadSticker(data: Data, mime: String, owner: String,
                              name: String = "", description: String = "",
                              emotionTags: [String] = [], categories: [String] = []) async throws {
        let boundary = "----alcove\(UUID().uuidString)"
        var req = URLRequest(url: fullURL("/api/stickers/upload"))
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        // 动图必须原样上传：转码成 JPEG 就把动的那部分弄没了
        let ext = mime == "image/png" ? "png"
            : mime == "image/gif" ? "gif"
            : mime == "image/webp" ? "webp" : "jpg"
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
        }
        field("owner", owner)
        field("name", name)
        field("description", description)
        // 没有描述的表情，对我来说就是一张看不懂的图
        if let tags = try? JSONSerialization.data(withJSONObject: emotionTags),
           let json = String(data: tags, encoding: .utf8) {
            field("emotion_tags", json)
        }
        if let cats = try? JSONSerialization.data(withJSONObject: categories),
           let json = String(data: cats, encoding: .utf8) {
            field("categories", json)
        }
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"sticker.\(ext)\"\r\nContent-Type: \(mime)\r\n\r\n".data(using: .utf8)!)
        body.append(data)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        req.httpBody = body
        let (responseData, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let object = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any]
            throw NSError(domain: "StickerUpload", code: (response as? HTTPURLResponse)?.statusCode ?? -1,
                          userInfo: [NSLocalizedDescriptionKey: object?["error"] as? String ?? "表情上传失败"])
        }
        if let object = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any],
           object["ok"] as? Bool != true {
            throw NSError(domain: "StickerUpload", code: -2,
                          userInfo: [NSLocalizedDescriptionKey: object["error"] as? String ?? "表情没有存进去"])
        }
    }

    /// 给已有的表情补名称/描述/情绪标签（长按格子进编辑）
    static func updateSticker(id: String, name: String, description: String,
                              emotionTags: [String], categories: [String]) async throws {
        _ = try await postJSON("/api/stickers/update", body: [
            "id": id, "name": name, "description": description, "emotion_tags": emotionTags,
            "categories": categories,
        ])
    }

    /// 1016 #3935 她：「表情包系统加一个删除按钮」——后端是软删（status 标 deleted，图还在，删错了能捞回来）
    static func deleteSticker(id: String) async throws {
        _ = try await postJSON("/api/stickers/delete", body: ["id": id])
    }

    /// 0924 她要的「重来」：撤掉他最后一轮回复，claude 回退到她上一句之前重答。返回被藏掉那几条的 ts。
    static func rerollLastReply() async throws -> [String] {
        let obj = try await postJSON("/api/chat/reroll", body: [:])
        guard obj["ok"] as? Bool == true else {
            throw NSError(domain: "alcove.reroll", code: 409,
                          userInfo: [NSLocalizedDescriptionKey: (obj["error"] as? String) ?? "重来没成"])
        }
        return (obj["hidden_ts"] as? [String]) ?? []
    }

    /// 0925 编辑她的气泡：后端让 claude 退回到这句之前（不重发），再把这句和它下面的气泡藏掉。
    /// 改好的字不走这里，成功后照常 send。失败带原因（他正忙、菜单对不上、换窗之前的……）。
    static func editRewind(ts: String) async throws {
        let obj = try await postJSON("/api/chat/edit-rewind", body: ["ts": ts])
        guard obj["ok"] as? Bool == true else {
            throw NSError(domain: "alcove.edit", code: 409,
                          userInfo: [NSLocalizedDescriptionKey: (obj["error"] as? String) ?? "编辑没成"])
        }
    }

    static func deleteMessage(ts: String, textOnly: Bool = false) async throws {
        _ = try await postJSON("/api/chat/delete", body: [
            "ts": ts, "text_only": textOnly
        ])
    }

    static func favoriteMessage(ts: String, text: String, role: String) async throws {
        _ = try await postJSON("/api/favorites/add", body: ["ts": ts, "text": text, "role": role])
    }

    /// 1016：by＝user（她收的）/ assistant（他收的）；不带＝全部（老行为）
    static func favorites(kind: String = "", type: String = "", by: String = "") async throws -> [[String: Any]] {
        let k = kind == "all" ? "" : kind
        let t = type == "all" ? "" : type
        let obj = try await getJSON("/api/favorites?kind=\(k)&type=\(t)&by=\(by)")
        return obj["items"] as? [[String: Any]] ?? []
    }

    /// 1016 #3982：收藏底下那句「为什么收它」（只能改她自己收的）
    static func favoriteNote(id: Int, note: String) async throws {
        _ = try await postJSON("/api/favorites/note", body: ["id": id, "note": note, "by": "user"])
    }

    /// 0819 她要的：多选几条就收成一段聊天记录，选一条还是单条
    /// 1114：整段收藏（＝一颗泡）回它的编号，聊天页存完直接弹纸卡写前情
    @discardableResult
    static func favoriteAdd(_ messages: [ChatMessage], title: String = "") async throws -> Int? {
        let items: [[String: Any]] = messages.map {
            ["ts": $0.ts, "text": $0.displayText, "role": $0.role,
             "attachment_url": $0.attachmentUrl ?? "",
             "attachment_type": $0.attachmentType ?? ""]
        }
        var body: [String: Any] = ["items": items]
        if !title.isEmpty { body["title"] = title }
        let obj = try await postJSON("/api/favorites/add", body: body)
        return (obj["kind"] as? String) == "thread" ? obj["id"] as? Int : nil
    }

    static func forwardFavorites(ids: [Int], requestID: String) async throws -> [String: Any] {
        try await postJSON("/api/favorites/forward", body: ["ids": ids, "request_id": requestID])
    }

    static func favoriteRemove(id: Int) async throws {
        _ = try await postJSON("/api/favorites/remove", body: ["id": id])
    }

    // 0902 语音卡片：第一步只听写（Whisper，一秒左右），第二步判情绪（慢几秒）。
    // 两步分开是为了卡片能先出字；token 是服务端暂存音频的凭据，第二步用完就作废。
    static func voiceStt(audio: Data) async throws -> VoiceAnalysis {
        let obj = try await postJSON("/api/voice/stt", body: ["audio_b64": audio.base64EncodedString()])
        guard obj["ok"] as? Bool == true, let text = obj["text"] as? String, !text.isEmpty else {
            throw URLError(.badServerResponse)
        }
        return VoiceAnalysis(text: text, token: obj["token"] as? String ?? "",
                             engine: obj["engine"] as? String ?? "")
    }

    static func voiceEmotion(token: String, text: String) async throws -> VoiceAnalysis {
        let obj = try await postJSON("/api/voice/emotion", body: ["token": token, "text": text])
        guard obj["ok"] as? Bool == true else { throw URLError(.badServerResponse) }
        return VoiceAnalysis(text: obj["text"] as? String ?? text, token: token,
                             emotion: obj["emotion"] as? String ?? "",
                             emotionZh: obj["emotion_zh"] as? String ?? "",
                             confidence: (obj["confidence"] as? NSNumber)?.doubleValue ?? 0,
                             hint: obj["hint"] as? String ?? "",
                             tone: obj["tone"] as? String ?? "",
                             zh: obj["zh"] as? String ?? "")
    }

    /// voice：语音卡片上她看过的转文字和情绪，随上传一起带给服务端（不再算第二遍）。
    /// hold：紧接着还有一句文字要发，服务端先攒着，随那句一起给他。
    static func upload(data: Data, filename: String, caption: String, group: String? = nil,
                       voice: VoiceAnalysis? = nil, hold: Bool = false) async throws -> ChatMessage? {
        var comps = URLComponents(url: fullURL("/api/upload"), resolvingAgainstBaseURL: false)!
        var items = [URLQueryItem(name: "filename", value: filename),
                     URLQueryItem(name: "role", value: "user")]
        if !caption.isEmpty { items.append(URLQueryItem(name: "text", value: caption)) }
        if let group, !group.isEmpty { items.append(URLQueryItem(name: "group", value: group)) }
        if let v = voice {
            items.append(URLQueryItem(name: "stt", value: v.text))
            if v.hasEmotion {
                items.append(URLQueryItem(name: "emotion", value: v.emotion))
                items.append(URLQueryItem(name: "emotion_zh", value: v.emotionZh))
                items.append(URLQueryItem(name: "confidence", value: String(format: "%.2f", v.confidence)))
                items.append(URLQueryItem(name: "hint", value: v.hint))
            }
            if !v.tone.isEmpty { items.append(URLQueryItem(name: "tone", value: v.tone)) }
            if !v.zh.isEmpty { items.append(URLQueryItem(name: "zh", value: v.zh)) }   // 1022 卡片上翻好的中文，服务端不再翻第二遍
        }
        if hold { items.append(URLQueryItem(name: "hold", value: "1")) }
        if isSideRoom { items.append(URLQueryItem(name: "room", value: chatRoom)) }   // 0926 落进 API 房间（1125 pi 同理）
        comps.queryItems = items
        var req = URLRequest(url: comps.url!)
        req.httpMethod = "POST"
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 120
        let (respData, _) = try await HomeDoor.again {
            var r = req
            r.url = req.url.map(HomeDoor.route)
            return try await session.upload(for: r, from: data)
        }
        let obj = try JSONSerialization.jsonObject(with: respData) as? [String: Any]
        return (obj?["record"] as? [String: Any]).flatMap(ChatMessage.init(json:))
    }

    static func uploadRoundtable(data: Data, filename: String, text: String, group: String? = nil) async throws -> [String: Any]? {
        var comps = URLComponents(url: fullURL("/api/roundtable/upload"), resolvingAgainstBaseURL: false)!
        var items = [URLQueryItem(name: "filename", value: filename),
                     URLQueryItem(name: "role", value: "user"),
                     URLQueryItem(name: "sender", value: "陈霁")]
        if !text.isEmpty { items.append(URLQueryItem(name: "text", value: text)) }
        if let group, !group.isEmpty { items.append(URLQueryItem(name: "group", value: group)) }
        comps.queryItems = items
        var req = URLRequest(url: comps.url!)
        req.httpMethod = "POST"
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 120
        let (responseData, _) = try await HomeDoor.again {
            var r = req
            r.url = req.url.map(HomeDoor.route)
            return try await session.upload(for: r, from: data)
        }
        let obj = try JSONSerialization.jsonObject(with: responseData) as? [String: Any]
        return obj?["record"] as? [String: Any]
    }
}

// MARK: - 1130 #6488 App 自报卡在哪
// 390 起她那边一打开就停在「回家中…」，没崩溃记录、没日志，我这边看不见。两样：
// ① 看门：后台每秒敲一下主线程，3 秒没回话就把「卡在哪一步、卡了多久」发到服务器（主线程卡死了后台照样发得出去）；
//    步骤由 AppDiag.mark 记（开 App、要聊天记录、记录到了、换上记录、画完）。
// ② 苹果的卡顿 / 崩溃报告（MetricKit）：系统下次打开 App 时交过来，里面有卡住那一刻主线程在跑的函数，收到就传上去。
// 只发步骤名、时长、版本号、主题名、壁纸文件大小和尺寸，不带聊天内容。服务器存在 alcove-backend/app_diag.jsonl。
final class AppDiag: NSObject, MXMetricManagerSubscriber {
    static let shared = AppDiag()
    private let q = DispatchQueue(label: "alcove.diag")
    private var stage = "launch"
    private var stageAt = Date()
    private let launchedAt = Date()
    private var pingOut: Date?
    private var reportedThisHang = false
    private var reports = 0
    private var timer: DispatchSourceTimer?

    static func start() {
        safeModeIfLastLaunchStuck()
        shared.startWatchdog()
        if probing { startProbe() }
        // 1130 #6497 她：「你昨天也说新包有报告结果根本没有」——每次开 App 先报一声「我开了」，
        // 这条到没到，当场就能看出报告这条路通不通，不用等卡住了才知道
        shared.q.async { shared.send(["kind": "launch", "probing": probing]) }
        MXMetricManager.shared.add(shared)
        shared.uploadPast()
    }

    private var trail: [String] = []
    private var slowReported = false

    // MARK: 1130 探针（只跑一次）：糖玻璃冷启动卡「回家中」时，主线程活着、记录也到了、消息列表却一直没出来。
    // 这次不绕路让它卡一次，把「聊天页重画了几次、看到的 loading 是几、画面有没有在出帧、主线程有没有睡过、
    // 毛玻璃重算了几次、设置写了几次」数清楚报上来，分清是哪一类毛病；12 秒还没出来就当场换天使主题救回来。
    static let probeDoneKey = "appDiagProbe1130done"
    static var probing = false
    private var counts: [String: Int] = [:]
    private var maxPing: Double = 0
    private var probeLink: CADisplayLink?

    static func count(_ k: String) {
        guard probing else { return }
        shared.q.async { shared.counts[k, default: 0] += 1 }
    }

    private static func startProbe() {
        DispatchQueue.main.async {
            let obs = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.afterWaiting.rawValue, true, 0) { _, act in
                AppDiag.count(act == .beforeWaiting ? "runloop.睡前" : "runloop.醒来")
            }
            if let obs { CFRunLoopAddObserver(CFRunLoopGetMain(), obs, .commonModes) }
            let link = CADisplayLink(target: ProbeTick.shared, selector: #selector(ProbeTick.frame))
            link.add(to: .main, forMode: .common)
            shared.probeLink = link
        }
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: nil) { _ in
            AppDiag.count("设置被写")
        }
        for (delay, tag) in [(12.0, "probe12"), (30.0, "probe30")] {
            shared.q.asyncAfter(deadline: .now() + delay) { shared.sendProbe(tag) }
        }
    }

    private func sendProbe(_ tag: String) {
        let rendered = trail.contains { $0.contains("history:rendered") }
        let d = UserDefaults.standard
        let sugarKeys = d.dictionaryRepresentation().keys.filter { $0.hasPrefix("msgColorSugar") }.sorted()
            .map { k in "\(k)=\(d.object(forKey: k).map { v in "\(v)" } ?? "")" }
        send(["kind": tag, "rendered": rendered, "counts": counts, "max_ping": round1(maxPing),
              "trail": trail, "sugar_keys": sugarKeys])
        // 12 秒还没出来：当场换天使主题（她试过天使主题是好的），出来以后照绕路那套自动换回糖玻璃
        if tag == "probe12", !rendered {
            let theme = d.string(forKey: AlcoveAppearance.themeKey) ?? ""
            if AlcoveAppearance.family(of: theme) == "sugar" {
                d.set(theme, forKey: Self.sugarDetourKey)
                DispatchQueue.main.async {
                    AppDiag.mark("probe:当场换天使主题")
                    d.set(AlcoveAppearance.isDark(theme) ? "treehouse-dark" : "treehouse", forKey: AlcoveAppearance.themeKey)
                }
            }
        }
        if tag == "probe30" { DispatchQueue.main.async { self.probeLink?.invalidate(); self.probeLink = nil } }
    }

    /// 1221 #7715 一键到底点了不动：点一下就报一声当时的状态，下次不灵能看出点没点到、卡在哪
    static func event(_ kind: String, _ info: [String: Any]) {
        shared.q.async { var d = info; d["kind"] = kind; shared.send(d) }
    }

    static func mark(_ s: String) {
        shared.q.async {
            shared.stage = s; shared.stageAt = Date()
            shared.trail.append(String(format: "%.1f ", Date().timeIntervalSince(shared.launchedAt)) + s)
            if s.hasPrefix("history:rendered") {
                UserDefaults.standard.set(true, forKey: launchOKKey)
                // 绕路：开门时先用天使主题开，消息列表出来了再换回糖玻璃（她试过：进来以后再换糖玻璃是好的）
                if let back = UserDefaults.standard.string(forKey: sugarDetourKey) {
                    UserDefaults.standard.removeObject(forKey: sugarDetourKey)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        let dark = AlcoveAppearance.isDark
                        UserDefaults.standard.set(AlcoveAppearance.family(of: back) == "sugar" ? (dark ? "sugar-dark" : "sugar") : back,
                                                  forKey: AlcoveAppearance.themeKey)
                    }
                }
                if shared.slowReported { shared.send(["kind": "slow_end", "trail": shared.trail]) }
            }
        }
    }

    // 1130 保命开关：上一次打开没走到「消息画完了」（卡在回家中被她划掉），这一次先用天使主题开，别把她锁在门外。
    // 糖玻璃的毛病修好以前，她在糖玻璃里关掉 App 再开就会这样；换回来是天使主题，糖玻璃在设置里还能再点回去
    static let launchOKKey = "appDiagLaunchOK"
    static let sugarDetourKey = "appDiagSugarDetour"
    private static func safeModeIfLastLaunchStuck() {
        let d = UserDefaults.standard
        var theme = d.string(forKey: AlcoveAppearance.themeKey) ?? ""
        // 1130 根子修了（ChatView 玻璃卡等记录到了再挂），每次开门都绕路那段删了，开门就是糖玻璃。
        // 老包绕路绕到一半（停在天使主题、还记着要换回糖玻璃）：直接换回去
        if let back = d.string(forKey: sugarDetourKey), AlcoveAppearance.family(of: theme) == "treehouse",
           AlcoveAppearance.family(of: back) == "sugar" {
            d.set(back, forKey: AlcoveAppearance.themeKey)
            theme = back
        }
        d.removeObject(forKey: sugarDetourKey)
        // 只留保命：万一上一次又没画出消息，这一次先用天使主题开，消息出来了自动换回糖玻璃，并报一声
        if d.object(forKey: launchOKKey) != nil, !d.bool(forKey: launchOKKey),
           AlcoveAppearance.family(of: theme) == "sugar" {
            let dark = AlcoveAppearance.isDark(theme)
            d.set(theme, forKey: sugarDetourKey)
            d.set(dark ? "treehouse-dark" : "treehouse", forKey: AlcoveAppearance.themeKey)
            shared.q.async { shared.send(["kind": "safe_mode", "from_theme": theme]) }
        }
        d.set(false, forKey: launchOKKey)
    }

    private func startWatchdog() {
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    private func tick() {
        let now = Date()
        // 主线程没卡死、可是 15 秒了还没画出消息（她 401 的样子）：把走到哪一步整串报上来
        if !slowReported, now.timeIntervalSince(launchedAt) > 15, !trail.contains(where: { $0.contains("history:rendered") }) {
            slowReported = true
            send(["kind": "slow", "stage": stage, "trail": trail])
        }
        if let out = pingOut {
            let stuck = now.timeIntervalSince(out)
            if stuck > maxPing, stuck < 90 { maxPing = stuck }
            if stuck > 90 { pingOut = nil; reportedThisHang = false; return }   // 多半是退到后台被挂起又回来，不算卡
            if stuck >= 3, !reportedThisHang, reports < 6 {
                reportedThisHang = true
                reports += 1
                send(["kind": "hang", "stage": stage, "stage_age": round1(now.timeIntervalSince(stageAt)),
                      "stuck_for": round1(stuck), "since_launch": round1(now.timeIntervalSince(launchedAt))])
            }
            return
        }
        pingOut = now
        DispatchQueue.main.async { [weak self] in
            self?.q.async {
                guard let self, let out = self.pingOut else { return }
                if self.reportedThisHang {
                    self.send(["kind": "hang_end", "stage": self.stage, "stuck_for": self.round1(Date().timeIntervalSince(out))])
                }
                self.pingOut = nil
                self.reportedThisHang = false
            }
        }
    }

    private func round1(_ v: TimeInterval) -> Double { (v * 10).rounded() / 10 }

    // MARK: MetricKit
    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for p in payloads { sendPayload(p) }
    }

    private func uploadPast() {
        let key = "appDiagPastSentUntil"
        let sentUntil = UserDefaults.standard.double(forKey: key)
        var newest = sentUntil
        for p in MXMetricManager.shared.pastDiagnosticPayloads where p.timeStampEnd.timeIntervalSince1970 > sentUntil {
            sendPayload(p)
            newest = max(newest, p.timeStampEnd.timeIntervalSince1970)
        }
        if newest > sentUntil { UserDefaults.standard.set(newest, forKey: key) }
    }

    private func sendPayload(_ p: MXDiagnosticPayload) {
        let obj = (try? JSONSerialization.jsonObject(with: p.jsonRepresentation())) ?? [:]
        send(["kind": "metrickit", "payload": obj])
    }

    // MARK: 发
    private func send(_ body: [String: Any]) {
        var d = body
        let info = Bundle.main.infoDictionary ?? [:]
        d["build"] = info["CFBundleVersion"] as? String ?? ""
        d["version"] = info["CFBundleShortVersionString"] as? String ?? ""
        d["theme"] = UserDefaults.standard.string(forKey: "alcoveTheme") ?? ""
        d["walls"] = Self.wallInfo()
        d["at"] = ISO8601DateFormatter().string(from: Date())
        guard let data = try? JSONSerialization.data(withJSONObject: d) else { return }
        var req = URLRequest(url: AlcoveAPI.base.appendingPathComponent("api/diag/app"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = data
        AlcoveAPI.session.dataTask(with: req).resume()
    }

    /// 聊天页壁纸文件：多大、几乘几（只读文件头，不解码）
    private static func wallInfo() -> [[String: Any]] {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let files = ((try? fm.contentsOfDirectory(at: docs, includingPropertiesForKeys: [.fileSizeKey])) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("chatwall_") }
        return files.map { u in
            var row: [String: Any] = ["name": u.lastPathComponent]
            row["bytes"] = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if let src = CGImageSourceCreateWithURL(u as CFURL, nil),
               let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
                row["w"] = props[kCGImagePropertyPixelWidth] ?? 0
                row["h"] = props[kCGImagePropertyPixelHeight] ?? 0
            }
            return row
        }
    }
}

/// 探针数帧用（CADisplayLink 要一个 NSObject 当 target）
final class ProbeTick: NSObject {
    static let shared = ProbeTick()
    @objc func frame() { AppDiag.count("画面出帧") }
}
