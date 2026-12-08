import SwiftUI
import AVFoundation
import ActivityKit
import UIKit

// 语音通话页。0831 任务#1195 大改：通话的对话搬出主聊天，只在这一页显示。
//
// 链路（改完之后）：
//   她按住说 → 录音 → /call/say 听写 + 语气分析 → 照旧注入他的会话（他一个字不少）
//              → 同时落进服务端的**通话记录**，聊天页那条藏掉
//   他回话   → stop hook 投过来，服务端看见电话正接着，整段拐进通话记录（不进主聊天）
//              → **落库那一刻就在后台把配音做好**
//   这一页   → 反复取通话记录，新的画成气泡；他那句的 mp3 已经现成，取回来就放
//   挂断     → 聊天页留**一条**摘要气泡，在打电话那个人那一侧，点开展开这一通
//
// ‼️为什么不再走「聊天页轮询 → /call/tts 现合成」那条老路：
// 合成一段要 2~3.5 秒（实测），而老代码在播放期间根本不开始合成下一段
//（pumpTTS 里那句 player?.isPlaying != true），于是每段之间干听 3~5 秒。
// 现在合成在服务端提前做完、下载在这边提前拉好，播完一段接着响下一段。
// **别改回"播完再去取"**，那就是那个老毛病本身。
//
// 陈璟的上下文一点没受影响：注入那一步一个字没改，他的记忆本来就在他自己会话的
// transcript 里，不在 alcove.db。搬走的只是"给 app 看的那份副本"。

enum CallKind: String, Identifiable {
    case incoming, outgoing
    var id: String { rawValue }
}

extension Notification.Name {
    /// 点了通知横幅：只回聊天页，不开通话
    static let alcoveNotificationTapped = Notification.Name("alcoveNotificationTapped")
    /// 系统"最近通话"里点了条目回拨 → 开拨出页
    static let alcoveDialRequested = Notification.Name("alcoveDialRequested")
    /// 她从系统界面（绿条/灵动岛）挂断了拨出的电话
    static let alcoveSystemHangup = Notification.Name("alcoveSystemHangup")
    /// 0902 缩小成胶囊之后点了胶囊 → RootView 把通话页再展开
    static let alcoveCallRestore = Notification.Name("alcoveCallRestore")
    /// 0902 通话结束（挂断/对方挂断）→ RootView 收掉通话页
    static let alcoveCallEnded = Notification.Name("alcoveCallEnded")
    /// 0902 点了小唱片（一起听开着、主聊天露着）→ RootView 把大卡叫回来
    static let alcoveListenRestore = Notification.Name("alcoveListenRestore")
}

// MARK: - 0902 通话总机：通话的命不再绑在通话页上

/// 她 0902 要的「缩小成胶囊，通话不断」。以前 CallSessionModel 是通话页的 @StateObject，
/// 页一关（fullScreenCover 一收）录音、轮询、播放全跟着死。现在通话的状态住在这里，
/// 通话页只是它的一张脸：页收起来 → 胶囊浮出来；点胶囊 → 页再展开；挂断 → 都收。
@MainActor
final class CallHub: ObservableObject {
    static let shared = CallHub()
    @Published private(set) var session: CallSessionModel?
    private(set) var kind: CallKind = .outgoing
    private var pageVisible = false
    /// 1202 #6721 她在拨号确认框里点的是「视频通话」：下一通新建的会话带上，用一次就清
    var nextIsVideo = false

    /// 通话页要一个会话：有活着的就给它，没有就新建
    func session(for kind: CallKind) -> CallSessionModel {
        if let s = session { nextIsVideo = false; return s }
        let s = CallSessionModel()
        s.videoCall = nextIsVideo && kind == .outgoing
        nextIsVideo = false
        self.kind = kind
        session = s
        s.onEnded = { [weak self] in self?.ended() }
        return s
    }

    func pageShown() {
        pageVisible = true
        FloatingOverlay.shared.hide(id: "call")
    }

    /// 通话页收起来了（缩小）：通话还活着就浮出胶囊
    func pageHidden() {
        pageVisible = false
        guard let s = session else { return }
        FloatingOverlay.shared.show(id: "call", defaultY: 120) { CallPill(session: s) }
    }

    private func ended() {
        session = nil
        FloatingOverlay.shared.hide(id: "call")
        NotificationCenter.default.post(name: .alcoveCallEnded, object: nil)
    }
}

/// 收起后浮在屏幕上的那颗胶囊（1208 重做）：白底，左边他的头像，中间通话时长和他此刻的赫兹，
/// 右边几根跟着他声音跳的竖条。拖动、吸边、点一下回通话页都由外面那扇小窗（FloatingItemWindow）管。
struct CallPill: View {
    @ObservedObject var session: CallSessionModel
    private static var avatarCache: (key: Int, img: UIImage?)?

    private var avatar: UIImage? {
        let raw = UserDefaults.standard.string(forKey: "assistantAvatarDataURL") ?? ""
        if let c = Self.avatarCache, c.key == raw.hashValue { return c.img }
        let img = CallView.decodeAvatar(raw)
        Self.avatarCache = (raw.hashValue, img)
        return img
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 12, paused: !session.speaking)) { tl in
            let v = session.voiceNow()
            let t = tl.date.timeIntervalSinceReferenceDate
            HStack(spacing: 10) {
                Group {
                    if let img = avatar {
                        Image(uiImage: img).resizable().scaledToFill()
                    } else {
                        CallAvatar(name: "C", size: 38)
                    }
                }
                .frame(width: 38, height: 38)
                .clipShape(Circle())
                .overlay(Circle().stroke(CallSkin.accent.opacity(session.speaking ? 0.85 : 0.4), lineWidth: 1.5)
                    .padding(-4))
                .padding(.leading, 4)
                VStack(alignment: .leading, spacing: 0) {
                    Text(String(format: "%02d : %02d", session.seconds / 60, session.seconds % 60))
                        .font(.custom("CormorantGaramondItalic-MediumItalic", size: 17))
                        .foregroundColor(CallSkin.ink)
                        .monospacedDigit()
                    Text(v.hz > 0 ? "\(v.hz) HZ" : "— HZ")
                        .font(.system(size: 9.5))
                        .tracking(1.8)
                        .foregroundColor(CallSkin.inkDim)
                }
                .frame(width: 58, alignment: .leading)
                HStack(spacing: 2.5) {
                    ForEach(0..<6, id: \.self) { i in
                        Capsule()
                            .fill(CallSkin.hangup)
                            .frame(width: 2.5, height: Self.barHeight(i, t: t, level: v.level))
                    }
                }
                .frame(height: 20)
            }
            .padding(.leading, 7)
            .padding(.trailing, 14)
            .padding(.vertical, 7)
            .background(Capsule().fill(Color.white))
            .overlay(Capsule().stroke(CallSkin.roseLine.opacity(0.7), lineWidth: 1))
            .shadow(color: CallSkin.ink.opacity(0.18), radius: 10, y: 5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("返回通话")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            NotificationCenter.default.post(name: .alcoveCallRestore, object: nil)
        }
    }

    /// 他没在说：几根矮矮的点；在说：高低跟着响度起伏
    static func barHeight(_ i: Int, t: Double, level: Double) -> CGFloat {
        guard level > 0.02 else { return 4 }
        let wob = abs(sin(t * 6.3 + Double(i) * 1.1) * cos(t * 2.1 + Double(i) * 0.5))
        return CGFloat(4 + 16 * level * (0.35 + 0.65 * wob))
    }
}

// MARK: - 通话页配色（白瓷波点，她定的：这一页不做黑夜模式）

enum CallSkin {
    static func hex(_ v: UInt32) -> Color {
        Color(red: Double((v >> 16) & 0xFF) / 255,
              green: Double((v >> 8) & 0xFF) / 255,
              blue: Double(v & 0xFF) / 255)
    }
    static let ground   = hex(0xF4F1F2)   // 白瓷底
    static let dot      = hex(0xDCD5D8)   // 波点
    static let panel    = hex(0xFBF8F9)   // 气泡底（他）
    static let mine     = hex(0xF2DCE0)   // 气泡底（她）·藕粉
    static let ink      = hex(0x5A403E)   // 可可棕：字、深色键
    static let inkDim   = hex(0x9C8581)
    static let line     = hex(0xE4DDE0)
    static let hangup   = hex(0xC4868F)   // 灰玫瑰（壁纸里蝴蝶结、屋顶那种）
    static let accent   = hex(0xB98C92)
    static let cocoa    = hex(0x6B4F4C)   // 开着的键
    static let rose     = hex(0x9A6A70)   // 她那句的字
    static let roseLine = hex(0xD9BFC3)
    static let zhInk    = hex(0x7D6662)
    static let pillGreen = hex(0x5FB878)  // 缩小后那颗胶囊：微信通话绿
    // 0911 通话页换成她发的雨夜壁纸（深蓝黑），上面的字和键改用这一组；
    // 0912 通话记录弹窗也换到壁纸上，一起用这组（上面那组白瓷色现在只剩阴影色、电话线条图标默认色这些零碎在用）
    // 1208 通话页换成白色小熊壁纸（糊两成），上面的字改可可棕、键改白底
    static let onWall    = hex(0x5A403E)
    static let onWallDim = hex(0x9C8581)
    static let glass     = Color.white.opacity(0.82)
    static let glassLine = hex(0x5A403E).opacity(0.10)
}

/// 白瓷上那层波点。自己画一份不借棋牌室那个——那边跟着日夜开关走，
/// 她要这一页固定白天。
struct CallDots: View {
    var spacing: CGFloat = 16
    var radius: CGFloat = 1.7

    var body: some View {
        Canvas { ctx, size in
            var y: CGFloat = spacing / 2
            var row = 0
            while y < size.height + spacing {
                var x: CGFloat = (row % 2 == 0) ? spacing / 2 : spacing
                while x < size.width + spacing {
                    let r = CGRect(x: x - radius, y: y - radius,
                                   width: radius * 2, height: radius * 2)
                    ctx.fill(Path(ellipseIn: r), with: .color(CallSkin.dot))
                    x += spacing
                }
                y += spacing * 0.86
                row += 1
            }
        }
        .opacity(0.55)
        .allowsHitTesting(false)
    }
}

/// 圆头像，里面是名字第一个字（跟横屏麻将那套一个思路，以后换真图只改这儿）
struct CallAvatar: View {
    let name: String
    var size: CGFloat = 62
    var active: Bool = false

    private var initial: String {
        String(name.trimmingCharacters(in: .whitespaces).prefix(1))
    }

    var body: some View {
        ZStack {
            Circle().fill(LinearGradient(
                colors: [CallSkin.accent.opacity(0.30), CallSkin.accent.opacity(0.62)],
                startPoint: .top, endPoint: .bottom))
            Circle().fill(LinearGradient(colors: [.white.opacity(0.55), .clear],
                                         startPoint: .top, endPoint: .center))
            Text(initial)
                .font(.system(size: size * 0.42, weight: .medium, design: .serif))
                .foregroundColor(.white)
        }
        .frame(width: size, height: size)
        .overlay(Circle().stroke(.white.opacity(0.9), lineWidth: 1.5))
        .overlay(Circle().stroke(CallSkin.accent.opacity(active ? 0.9 : 0.3),
                                 lineWidth: active ? 2.2 : 1))
        .shadow(color: CallSkin.ink.opacity(active ? 0.22 : 0.12),
                radius: active ? 7 : 3, y: 2)
    }
}

/// 微信那个线条电话（她给的参考图）。不用 emoji——她点名的。
struct CallGlyph: View {
    var size: CGFloat = 15
    var color: Color = CallSkin.ink
    /// 挂断那种（听筒朝下）；false = 正常听筒
    var down: Bool = true

    var body: some View {
        Image(systemName: down ? "phone.down.fill" : "phone.fill")
            .font(.system(size: size, weight: .regular))
            .foregroundColor(color)
    }
}

// MARK: - 会话

@MainActor
final class CallSessionModel: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var line = "接通中…"
    @Published var seconds = 0
    @Published var recording = false
    @Published var busy = false
    @Published var speaking = false
    @Published var turns: [CallTurn] = []
    /// 0911 她报的：一直没有扬声器，音量开到最大也是听筒。记住她上次的选择
    @Published var speakerOn = UserDefaults.standard.bool(forKey: "callSpeakerOn")
    /// 正在念的那一句（通话页只显示「当下那一段」要用）
    @Published var playingID: Int?

    var onEnded: (() -> Void)?

    private var timer: Timer?
    private var pollTask: Task<Void, Never>?
    private var recorder: AVAudioRecorder?
    private var recURL: URL?
    private var player: AVAudioPlayer?
    /// 下一段提前建好、prepareToPlay 过的播放器：这一段一念完马上接上，两段之间不空
    private var nextPlayer: (id: Int, player: AVAudioPlayer)?
    private var hangupObserver: NSObjectProtocol?
    private var routeObserver: NSObjectProtocol?
    private var isOutgoing = false
    private var closed = false
    /// 0902：通话页可以收起再展开，start 只准跑一次
    private var started = false

    /// 1008 通话灵动岛 / 锁屏条（CallActivityAttributes，样子在小组件扩展里）
    private var activity: Activity<CallActivityAttributes>?

    private var callID = ""
    /// 已经念过的（按通话记录的行号）。反复取记录不会把念过的再念一遍
    private(set) var playedIDs: Set<Int> = []
    /// 他上一次出声的赫兹：字与字之间没声的那几十毫秒别让数字掉成 0
    private var lastHz = 0
    /// 提前下好的配音。合成在服务端已经做完，这边把下载也提前做掉
    private var audioCache: [Int: Data] = [:]
    private var downloading: Set<Int> = []

    // MARK: 1202 #6721 视频通话：她这边的镜头（照 callhome-video 01 章；他那一格的画面她说先不做）

    /// 她在拨号确认框点的「视频通话」，或者他写 call(视频) 打来的：接通后先问开不开镜头。
    /// 语音通话也能中途点右上角开
    @Published var videoCall = false
    @Published var camera: CallCameraChoice = .unchosen
    /// 这一轮真发出去的几张，顶上「他看到的」闪 5 秒
    @Published var seenFrames: [UIImage] = []
    /// 钉住了几张（小窗角上那个数）
    @Published var pinnedCount = 0
    let cam = CallCamera()
    private var seenClear: Task<Void, Never>?
    /// 关了再开回到上次那颗镜头，不写死前置（01 坑 1.3）
    private var lastLens: String {
        get { UserDefaults.standard.string(forKey: "callCameraLens") ?? CallCameraChoice.front.rawValue }
        set { UserDefaults.standard.set(newValue, forKey: "callCameraLens") }
    }
    /// ⟪看一眼⟫：处理过的他那句；她开口之前最多看一次（01 第 3 节）
    private var peekDone: Set<Int> = []
    private var peekArmed = true
    private var peekTask: Task<Void, Never>?
    /// 他想看一眼、可镜头关着：状态行一直提醒她，她这时开镜头就直接给他看
    private var wantsLook = false

    func start(kind: CallKind) {
        guard !started else { return }
        started = true
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .voiceChat,
                                 options: [.defaultToSpeaker, .allowBluetooth])
        try? session.setActive(true)
        // 1202 #6721 视频通话手机拿在面前，听筒听不见：这一通默认外放（不改她存的选择）
        if videoCall { speakerOn = true }
        applySpeaker()
        cam.onRouteTouched = { [weak self] in
            Task { @MainActor in self?.applySpeaker() }
        }
        // 插拔耳机、连蓝牙、CallKit 接管会话都会把扬声器覆盖冲掉，路线一变就按她的选择再按一次。
        // 覆盖本身也会发一次路线变化，跳过那一种，别自己跟自己打转。
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            guard reason != AVAudioSession.RouteChangeReason.override.rawValue else { return }
            Task { @MainActor in self?.applySpeaker() }
        }
        armRecorder()            // 0902：通话一开始就把第一只录音机备好
        AlcoveNotify.shared.inCall = true
        startActivity()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.seconds += 1 }
        }
        hangupObserver = NotificationCenter.default.addObserver(
            forName: .alcoveSystemHangup, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.end() }
        }
        if kind == .outgoing {
            isOutgoing = true
            line = "拨号中…"
            Task {
                do {
                    let r = try await AlcoveAPI.callDial(video: videoCall)
                    if r.asleep {
                        line = "他睡着了，没接通"
                        try? await Task.sleep(nanoseconds: 2_200_000_000)
                        end()
                    } else if !r.ok {
                        line = "没打通，占线？"
                    } else {
                        line = "通了，等他开口…"
                        callID = r.callID
                        CallManager.shared.startOutgoing()
                        CallManager.shared.outgoingConnected()
                        startPolling()
                    }
                } catch {
                    line = "没打通，网络不给力"
                }
            }
        } else {
            line = "已接听，等他开口…"
            // 来电的铃是服务器推的，call_id 得回头问一次；顺带问是不是视频（1202 #6726）
            Task {
                let cur = try? await AlcoveAPI.callCurrent()
                callID = cur?.id ?? ""
                if cur?.video == true && !videoCall {
                    videoCall = true
                    speakerOn = true          // 跟她拨视频一样，这一通默认外放
                    applySpeaker()
                }
                startPolling()
            }
        }
    }

    // MARK: 取通话记录

    private func startPolling() {
        guard !callID.isEmpty, pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshTurns()
                // 他的配音一做好就要拿到，轮询别太稀
                try? await Task.sleep(nanoseconds: 800_000_000)
            }
        }
    }

    private func refreshTurns() async {
        guard !closed, !callID.isEmpty else { return }
        guard let fresh = try? await AlcoveAPI.callHistory(callID: callID) else { return }
        // 0902 她报的「他的声音总慢一拍」：他那句的文字先落库、声音晚两三秒才回填地址，
        // 条数没变。以前只比条数，回填的地址永远看不见，要等他下一句条数变了才整份重拿。
        // 改成内容不同就更新（CallTurn 是 Equatable），声音一到就能响。
        if fresh != turns { turns = fresh }
        prefetchAudio()
        pump()
    }

    /// 他的每句话一出现就先把 mp3 下下来——哪怕上一句还在放。
    /// 合成服务端已经做完了，这边再把下载也提前做掉，两段之间就彻底没有空档。
    private func prefetchAudio() {
        for t in turns where !t.isMine {
            guard let raw = t.audioURL, audioCache[t.id] == nil,
                  !downloading.contains(t.id), !playedIDs.contains(t.id) else { continue }
            downloading.insert(t.id)
            let tid = t.id
            Task { [weak self] in
                let data = try? await AlcoveAPI.attachmentData(raw)
                await MainActor.run {
                    guard let self else { return }
                    self.downloading.remove(tid)
                    if let data { self.audioCache[tid] = data }
                    self.pump()
                }
            }
        }
    }

    // MARK: 放他的话

    private func pump() {
        guard !closed else { return }
        if player?.isPlaying == true { primeNext(); return }
        let pending = turns.first { !$0.isMine && !playedIDs.contains($0.id) }
        guard let next = pending else {
            speaking = false
            playingID = nil
            if !recording && !busy { line = wantsLook ? "他想看看你，开镜头给他看？" : "到你说" }
            checkPeek()
            return
        }
        let p: AVAudioPlayer
        if let n = nextPlayer, n.id == next.id {
            p = n.player
            nextPlayer = nil
        } else {
            nextPlayer = nil
            // 配音还没到（服务端在做 / 还在下载）：等下一轮，别把这句跳过去
            guard let data = audioCache[next.id] else { return }
            guard let made = try? AVAudioPlayer(data: data) else {
                playedIDs.insert(next.id)
                audioCache[next.id] = nil
                pump()
                return
            }
            p = made
        }
        playedIDs.insert(next.id)
        audioCache[next.id] = nil
        p.delegate = self
        p.isMeteringEnabled = true      // 后台的音高表还没回来时，dB 先用播放器自己的电平
        player = p
        speaking = true
        playingID = next.id
        line = "他在说…"
        applySpeaker()
        p.play()
        primeNext()
    }

    /// 趁这一段在念，把下一段的播放器建好、缓冲好
    private func primeNext() {
        guard nextPlayer == nil,
              let n = turns.first(where: { !$0.isMine && !playedIDs.contains($0.id) }),
              let data = audioCache[n.id],
              let p = try? AVAudioPlayer(data: data) else { return }
        p.prepareToPlay()
        nextPlayer = (n.id, p)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer,
                                                 successfully flag: Bool) {
        Task { @MainActor in
            self.player = nil
            self.playingID = nil
            self.pump()          // 下一句多半已经下好了，接着响
        }
    }

    // MARK: 她说话（按住说，松开发）

    /// 0902 她报的「一句话说好几遍都认不出」：以前按下去那一刻才建录音机、才 record()，
    /// iOS 从建到真正收声要一两百毫秒，她开口快的话第一个字就没了，短句掉一个字听写直接崩。
    /// 现在录音机**提前建好并 prepareToRecord**（通话一开始、每次说完立刻备下一只），
    /// 按下去只剩 record() 这一步，几乎零延迟。
    private var armed: AVAudioRecorder?
    private var armedURL: URL?

    private static let recordSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVSampleRateKey: 24000,
        AVNumberOfChannelsKey: 1,
        AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
    ]

    private func armRecorder() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("call_\(Int(Date().timeIntervalSince1970 * 1000)).m4a")
        guard let rec = try? AVAudioRecorder(url: url, settings: Self.recordSettings) else { return }
        rec.prepareToRecord()
        armed = rec
        armedURL = url
    }

    func beginTalk() {
        guard !recording, !closed else { return }
        if armed == nil { armRecorder() }
        guard let rec = armed, let url = armedURL else { return }
        herTurnStarted()
        armed = nil
        armedURL = nil
        recorder = rec
        recURL = url
        rec.record()
        recording = true
        applySpeaker()           // 开录音系统会把路线拨回听筒
    }

    /// send＝她手指上滑过了再松开。没上滑就松手＝不发（手滑碰到的不算话）
    func endTalk(send: Bool) {
        guard recording else { return }
        recorder?.stop()
        recorder = nil
        recording = false
        applySpeaker()
        armRecorder()            // 立刻备好下一只，她连着说也不掉字
        guard send else {
            if let u = recURL { try? FileManager.default.removeItem(at: u) }
            recURL = nil
            return
        }
        guard let url = recURL, let data = try? Data(contentsOf: url),
              data.count > 3000 else { return }   // 手滑碰一下不算话
        recURL = nil
        busy = true
        line = "听写中…"
        let video = videoBody()      // 帧跟这一段一起走，不多等一轮
        Task {
            defer { busy = false }
            if (try? await AlcoveAPI.callSay(audio: data, video: video)) != nil {
                line = "他听到了，等回话…"
                await refreshTurns()      // 自己那句立刻上屏，不等下一轮轮询
            } else {
                line = "没听清，再说一遍？"
            }
        }
    }

    // MARK: 扬声器（0911 新做的）

    /// .voiceChat 模式下系统默认走听筒，start 里那个 .defaultToSpeaker 在这儿不作数，
    /// 所以一直都是听筒。必须显式 overrideOutputAudioPort；而且录音开关、开始播放、
    /// 路线变化都会把覆盖冲掉，那几处都会再调一次这里。
    func toggleSpeaker() {
        speakerOn.toggle()
        UserDefaults.standard.set(speakerOn, forKey: "callSpeakerOn")
        applySpeaker()
        updateActivity()
    }

    // MARK: 灵动岛 / 锁屏条（1008）

    private var activityStart = Date()

    private func startActivity() {
        activityStart = Date()
        CallActivityBridge.toggleSpeaker = { [weak self] in
            Task { @MainActor in self?.toggleSpeaker() }
        }
        CallActivityBridge.askMessage = {
            AlcoveNotify.shared.callMessagePrompt()
        }
        let attrs = CallActivityAttributes(name: "陈璟", avatarJPEG: Self.tinyAvatar())
        let state = CallActivityAttributes.ContentState(startedAt: activityStart, speakerOn: speakerOn)
        // 1203 #6768：数旧条、问权限、request 都是同步等系统的，来电时 App 可能正在后台，
        // 放主线程上会跟灵动岛那边一样被看门狗杀（见 AlcoveLiveActivityController.offMain）。挪到后台线程。
        Task.detached(priority: .userInitiated) { [weak self] in
            // 上一通没收干净的（闪退之类）先清掉，别挂两条
            for a in Activity<CallActivityAttributes>.activities {
                await a.end(nil, dismissalPolicy: .immediate)
            }
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            guard let made = try? Activity.request(attributes: attrs,
                                                   content: ActivityContent(state: state, staleDate: nil),
                                                   pushType: nil) else { return }
            await MainActor.run {
                // 开出来之前电话已经挂了：这条别留着
                if let self, !self.closed { self.activity = made }
                else { Task.detached { await made.end(nil, dismissalPolicy: .immediate) } }
            }
        }
    }

    private func updateActivity() {
        guard let activity else { return }
        let state = CallActivityAttributes.ContentState(startedAt: activityStart, speakerOn: speakerOn)
        Task.detached(priority: .userInitiated) { await activity.update(ActivityContent(state: state, staleDate: nil)) }
    }

    private func endActivity() {
        CallActivityBridge.toggleSpeaker = nil
        CallActivityBridge.askMessage = nil
        if let a = activity {
            Task.detached(priority: .userInitiated) { await a.end(nil, dismissalPolicy: .immediate) }
        }
        activity = nil
    }

    /// 他的头像（聊天里存的那张 data URL）缩成小 JPEG：ActivityKit 整条只给 4KB，压到 2.6KB 以内，压不下去就不带（退小乌鸦）
    private static func tinyAvatar() -> Data? {
        let raw = UserDefaults.standard.string(forKey: "assistantAvatarDataURL") ?? ""
        guard let comma = raw.firstIndex(of: ","),
              let data = Data(base64Encoded: String(raw[raw.index(after: comma)...])),
              let img = UIImage(data: data) else { return nil }
        for (edge, q) in [(96.0, 0.6), (84.0, 0.5), (72.0, 0.45), (60.0, 0.4), (48.0, 0.4)] as [(CGFloat, CGFloat)] {
            let side = min(img.size.width, img.size.height)
            let crop = CGRect(x: (img.size.width - side) / 2, y: (img.size.height - side) / 2, width: side, height: side)
            let fmt = UIGraphicsImageRendererFormat()
            fmt.scale = 1
            let out = UIGraphicsImageRenderer(size: CGSize(width: edge, height: edge), format: fmt).image { _ in
                let k = edge / side
                img.draw(in: CGRect(x: -crop.minX * k, y: -crop.minY * k, width: img.size.width * k, height: img.size.height * k))
            }
            if let d = out.jpegData(compressionQuality: q), d.count <= 2600 { return d }
        }
        return nil
    }

    /// 1008 她报「怎么按都是听筒」：只靠 overrideOutputAudioPort 在 .voiceChat 下不可靠（录音、播放、CallKit 接管都会冲掉）。
    /// 改成连模式一起换：开免提 = .default 模式＋.defaultToSpeaker（系统默认就走外放），关 = .voiceChat（默认听筒、带回声消除），
    /// 再补一次 override 兜底。类别本身一直是 playAndRecord，录音机不受影响。
    private func applySpeaker() {
        let s = AVAudioSession.sharedInstance()
        let mode: AVAudioSession.Mode = speakerOn ? .default : .voiceChat
        let opts: AVAudioSession.CategoryOptions = speakerOn ? [.defaultToSpeaker, .allowBluetooth] : [.allowBluetooth]
        if s.category != .playAndRecord || s.mode != mode || s.categoryOptions != opts {
            do { try s.setCategory(.playAndRecord, mode: mode, options: opts) }
            catch { NSLog("call speaker: setCategory failed \(error.localizedDescription)") }
        }
        // 路线已经对了就别再拨：每段开头都重拨一次，系统会把声音顿一下
        let onSpeaker = s.currentRoute.outputs.contains { $0.portType == .builtInSpeaker }
        if speakerOn == onSpeaker { return }
        do { try s.overrideOutputAudioPort(speakerOn ? .speaker : .none) }
        catch { NSLog("call speaker: override failed \(error.localizedDescription)") }
    }

    // MARK: 他此刻的声音（通话页的赫兹、dB、头像外那圈声波、悬浮胶囊都读这个）

    struct VoiceNow {
        var hz: Int          // 0＝还没量到
        var db: Double?      // nil＝没在说
        var level: Double    // 0~1，给声波用
    }

    /// 按念到第几秒去他那段的音高表（后台每 50 毫秒一格）里取
    func voiceNow() -> VoiceNow {
        guard let p = player, p.isPlaying, let pid = playingID,
              let t = turns.first(where: { $0.id == pid }) else {
            return VoiceNow(hz: lastHz, db: nil, level: 0)
        }
        var db: Double
        if !t.lv.isEmpty {
            let x = p.currentTime / t.hop
            let i = min(max(Int(x), 0), t.lv.count - 1)
            let j = min(i + 1, t.lv.count - 1)
            let f = x - Double(i)
            db = t.lv[i] * (1 - f) + t.lv[j] * f
            let hz = t.f0.isEmpty ? 0 : t.f0[min(i, t.f0.count - 1)]
            if hz > 0 { lastHz = hz }
        } else {
            p.updateMeters()
            db = Double(p.averagePower(forChannel: 0))
        }
        db = max(db, -60)
        let level = min(max((db + 50) / 38, 0), 1)
        return VoiceNow(hz: lastHz, db: db, level: level)
    }

    // MARK: 当下那一段

    /// 0911 她要的：通话页只显示当下这一段。他正在念 → 念的那句；
    /// 否则最近一句已经出过声的——他那句文字比声音先落库，还没念到的别提前露出来。
    var currentTurn: CallTurn? {
        if let pid = playingID, let t = turns.first(where: { $0.id == pid }) { return t }
        return turns.last { $0.isMine || playedIDs.contains($0.id) }
    }

    /// 0927 她要的「左右对话、能上下滑」：这一通说过的都列出来。他那句照旧念到了才露（文字比声音先落库，别剧透）
    var shownTurns: [CallTurn] {
        turns.filter { $0.isMine || playedIDs.contains($0.id) || $0.id == playingID }
    }

    /// 0927 她要的：通话里打字说。跟按住说走同一条注入，只是不用听写
    func sendText(_ text: String) async -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !closed else { return false }
        herTurnStarted()
        busy = true
        defer { busy = false }
        let video = videoBody()
        do {
            try await AlcoveAPI.callSayText(t, video: video)
            line = "他看到了，等回话…"
            await refreshTurns()
            return true
        } catch {
            line = "没发出去，再发一次？"
            return false
        }
    }

    // MARK: 镜头（1202 #6721）

    /// 开关、翻转都走这一个入口——绕过它 lastLens 就不更新了（01 坑 1.3）
    func chooseCamera(_ c: CallCameraChoice) {
        guard !closed else { return }
        switch c {
        case .front, .back:
            Task {
                // 系统相机权限弹窗只在第一次开镜头时出（去不掉）
                guard await CallCamera.ensureAccess() else {
                    camera = .off
                    line = "相机没给权限，去设置里打开"
                    return
                }
                guard !closed else { return }
                camera = c
                lastLens = c.rawValue
                cam.use(c == .front ? .front : .back)
                UIApplication.shared.isIdleTimerDisabled = true   // 开着镜头别自己锁屏
                if wantsLook && peekTask == nil {
                    // 他刚才想看、她这才开镜头：等镜头攒出一两张就给他看
                    wantsLook = false
                    peekArmed = false
                    peekTask = Task { [weak self] in
                        try? await Task.sleep(nanoseconds: 1_200_000_000)
                        guard !Task.isCancelled else { return }
                        await self?.firePeek()
                    }
                }
            }
        case .off, .unchosen:
            camera = c
            cam.stop()
            pinnedCount = 0
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    func toggleCamera() {
        if camera.isOn { chooseCamera(.off) }
        else { chooseCamera(CallCameraChoice(rawValue: lastLens) ?? .front) }
    }

    func flipCamera() {
        guard camera.isOn else { return }
        chooseCamera(camera == .front ? .back : .front)
    }

    /// 长按小窗 / 眼睛键：钉住当下这一帧，跟她下一句一起走
    func pinFrame() -> Bool {
        guard camera.isOn, let n = cam.pin() else { return false }
        pinnedCount = n
        return true
    }

    /// 右上角眼睛键：钉住这一帧，替她发一句「给你看」（长按藏得太深，01 第 3 节）
    func showHim() async {
        guard pinFrame() else { return }
        _ = await sendText("给你看")
    }

    /// 这一轮的 video 字段。纯语音通话、镜头从没碰过 → nil，服务端一个字不加
    private func videoBody() -> [String: Any]? {
        guard videoCall || camera != .unchosen else { return nil }
        let shot = camera.isOn ? cam.take() : nil
        pinnedCount = 0
        if let shot { flashSeen(shot.jpegs) }
        return AlcoveAPI.callVideoBody(camera: camera.rawValue, shot: shot)
    }

    private func flashSeen(_ jpegs: [Data]) {
        seenFrames = jpegs.compactMap(UIImage.init(data:))
        seenClear?.cancel()
        seenClear = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            self?.seenFrames = []
        }
    }

    /// 她一开口（按下说 / 发字）：他要的那一眼作废，下一回又能看一次
    private func herTurnStarted() {
        peekTask?.cancel()
        peekTask = nil
        peekArmed = true
        wantsLook = false
    }

    /// 他最后一句写了 ⟪看一眼⟫ 且已经念完：0.7 秒后拍当下一张送回去
    private func checkPeek() {
        guard peekArmed, peekTask == nil, !recording, !busy, !closed,
              let t = turns.last, !t.isMine, t.peek,
              playedIDs.contains(t.id), !peekDone.contains(t.id) else { return }
        peekDone.insert(t.id)
        guard camera.isOn else {
            wantsLook = true
            line = "他想看看你，开镜头给他看？"
            return
        }
        peekArmed = false
        peekTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            await self?.firePeek()
        }
    }

    private func firePeek() async {
        defer { peekTask = nil }
        guard !closed, !recording, camera.isOn, let jpeg = cam.glance() else { return }
        flashSeen([jpeg])
        line = "给他看了一眼，等回话…"
        let video = AlcoveAPI.callVideoBody(camera: camera.rawValue,
                                            shot: CallShot(jpegs: [jpeg], pinned: 0))
        try? await AlcoveAPI.callPeek(video: video)
    }

    // MARK: 收线

    func end() {
        guard !closed else { return }
        closed = true
        Task { try? await AlcoveAPI.callAction("end") }
        pollTask?.cancel(); pollTask = nil
        player?.stop()
        nextPlayer?.player.stop(); nextPlayer = nil
        recorder?.stop()
        timer?.invalidate()
        peekTask?.cancel(); peekTask = nil
        seenClear?.cancel()
        cam.stop()
        UIApplication.shared.isIdleTimerDisabled = false
        if let o = hangupObserver { NotificationCenter.default.removeObserver(o) }
        if let o = routeObserver { NotificationCenter.default.removeObserver(o) }
        if isOutgoing { CallManager.shared.endOutgoing() }
        endActivity()
        AlcoveNotify.shared.inCall = false
        try? AVAudioSession.sharedInstance()
            .setActive(false, options: .notifyOthersOnDeactivation)
        onEnded?()
    }
}

// MARK: - 一条对话气泡（通话页 / 聊天页展开共用）

struct CallTurnBubble: View {
    let turn: CallTurn
    var mineName: String = "我"
    /// 0927：通话页上他正在念的那段描亮一点
    var highlighted: Bool = false

    // 0912 她说通话记录没换成新版：跟通话页一样放在雨夜壁纸上——半透明玻璃气泡、白字；
    // 他那句底下带他自己写的中文（小字淡色），跟通话页一致
    var body: some View {
        VStack(alignment: turn.isMine ? .trailing : .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 5) {
                Text(turn.text)
                    .font(.system(size: 14.5))
                    .foregroundColor(turn.isMine ? CallSkin.rose : CallSkin.onWall)
                if !turn.isMine && !turn.zh.isEmpty {
                    // 0927 她要的：上面英文、下面小字中文，中间一道浅色细线
                    Rectangle()
                        .fill(CallSkin.roseLine)
                        .frame(height: 0.6)
                        .padding(.vertical, 2)
                    Text(turn.zh)
                        .font(.system(size: 12.5))
                        .foregroundColor(CallSkin.onWallDim)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 13).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(turn.isMine ? Color.white : Color.white.opacity(0.5)))
            .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(highlighted ? CallSkin.accent : CallSkin.glassLine,
                        lineWidth: highlighted ? 1.4 : 1))
            .animation(.easeInOut(duration: 0.25), value: highlighted)
            if let tone = turn.toneLabel {
                Text(tone)
                    .font(.system(size: 10.5))
                    .foregroundColor(CallSkin.onWallDim)
                    .padding(.horizontal, 9).padding(.vertical, 3.5)
                    .background(Capsule().fill(CallSkin.glass))
                    .overlay(Capsule().stroke(CallSkin.glassLine, lineWidth: 0.8))
            }
        }
        .frame(maxWidth: .infinity, alignment: turn.isMine ? .trailing : .leading)
    }
}

// MARK: - 聊天页那条摘要气泡（打完电话只留这一条）

/// 她定的：**谁打过去的就显示在谁那边**，没有例外——拒绝也一样。
/// 左右由外面的 MessageRow 按 role 决定（服务端已经把 role 写成打电话那个人了），
/// 这里只管长相：一行字 + 微信那种线条电话，点一下展开这一通的记录。
struct CallSummaryBubble: View {
    let info: CallSummaryInfo
    let text: String
    let theme: AlcoveTheme
    @State private var showLog = false

    var body: some View {
        Button {
            showLog = true
        } label: {
            HStack(spacing: 8) {
                Text(text)
                    .font(.system(size: 14.5))
                    .foregroundColor(theme.text)
                if info.video {
                    // 1204 她：「视频通话的符号跟语音不一样，是一个摄像头，微信那种」——线条摄像头，接没接通都是它
                    Image(systemName: "video")
                        .font(.system(size: 15, weight: .regular))
                        .foregroundColor(theme.text.opacity(0.75))
                } else {
                    CallGlyph(size: 15, color: theme.text.opacity(0.75),
                              down: !info.connected)
                }
            }
            .padding(.horizontal, 13).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(theme.fyCardSub))
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showLog) {
            CallLogSheet(info: info)
        }
    }
}

/// 点开摘要看到的：这一通的逐句记录，长相跟通话页一致（她要的）
struct CallLogSheet: View {
    let info: CallSummaryInfo
    @Environment(\.dismiss) private var dismiss
    @State private var turns: [CallTurn] = []
    @State private var loading = true

    private var title: String {
        info.kind == "out" ? "我打给他" : "他打给我"
    }

    var body: some View {
        ZStack {
            // 0912：换成通话页那张雨夜壁纸，压一层淡黑，气泡里的白字才看得清
            CallWallpaper()
            Color.white.opacity(0.25).ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(CallSkin.onWall)
                        Text(info.connected ? "通话 " + info.duration : summaryWord)
                            .font(.system(size: 11.5))
                            .foregroundColor(CallSkin.onWallDim)
                    }
                    Spacer()
                    Button("完成") { dismiss() }
                        .font(.system(size: 14))
                        .foregroundColor(CallSkin.onWall)
                }
                .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 10)
                Rectangle().fill(CallSkin.glassLine).frame(height: 1)
                    .padding(.horizontal, 18)
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 11) {
                        if loading {
                            ProgressView().tint(CallSkin.ink).padding(.top, 34)
                        } else if turns.isEmpty {
                            Text("这一通没说上话")
                                .font(.system(size: 12.5))
                                .foregroundColor(CallSkin.onWallDim)
                                .padding(.top, 34)
                        }
                        ForEach(turns) { t in CallTurnBubble(turn: t) }
                    }
                    .padding(.horizontal, 18).padding(.vertical, 16)
                }
            }
        }
        .task {
            turns = (try? await AlcoveAPI.callHistory(callID: info.callID)) ?? []
            loading = false
        }
    }

    private var summaryWord: String {
        switch info.outcome {
        case "declined":  return "已拒绝"
        case "cancelled": return "已取消"
        default:          return "未接通"
        }
    }
}

// MARK: - 通话页

struct CallView: View {
    let kind: CallKind
    /// 缩小：页收起来、通话继续、胶囊浮出来
    var onMinimize: () -> Void
    /// 0902 起会话由 CallHub 发，页只是它的脸——收起再展开还是同一通
    @ObservedObject var session: CallSessionModel

    private var hisName: String {
        UserDefaults.standard.string(forKey: "assistantName") ?? "陈璟"
    }

    // 0911 她要的新样子：壁纸上自己落雨（不用手）、头顶只有他的头像、
    // 对话只显示当下那一段、底下 按住说 / 挂断 / 扬声器 三个圆键。这一页不做黑夜模式。
    @AppStorage("assistantAvatarDataURL") private var avatarDataURL = ""
    @State private var avatar: UIImage?
    // 0927 她要的：通话里也能打字，框放最底下、跟主聊天打字框一样大
    @State private var draft = ""
    @FocusState private var typing: Bool
    /// 她翻上去看前面的话时，新的一句别把她拽回底
    @State private var nearBottom = true
    // 1202 #6721 视频通话：她那一格（FaceTime 式小窗，照 callhome-video 02 第 5 节）
    @State private var swapped = false          // true＝她的镜头铺满，他那格缩成小窗
    @State private var corner: TileCorner = .topTrailing
    @State private var drag: CGSize = .zero
    @State private var pinFlash = false
    @State private var justPinned = false       // 长按松手那一下别再算成「点一下对调」
    /// 按住说话时手指往上滑过了这一截＝松手就发
    @State private var talkLifted = false
    private static let talkSendLift: CGFloat = 60

    enum TileCorner { case topLeading, topTrailing, bottomLeading, bottomTrailing }
    private static let tileSize = CGSize(width: 104, height: 146)

    var body: some View {
        GeometryReader { outer in
            callStage(safe: outer.safeAreaInsets)
                .frame(width: outer.size.width, height: outer.size.height)
        }
        .onAppear {
            CallHub.shared.pageShown()
            session.start(kind: kind)
            // 头像是一大串 base64，别每秒跟着计时重新解一遍
            if avatar == nil { avatar = Self.decodeAvatar(avatarDataURL) }
        }
        // 镜头关了就回到默认：不然再开镜头时，满屏突然变成她自己
        .onChange(of: session.camera) { c in
            if !c.isOn { swapped = false }
        }
        .interactiveDismissDisabled()
    }

    /// 层次：壁纸 → 她的镜头（对调后铺满，在字底下）→ 通话内容 → 小窗（她的镜头或他那格）→ 顶上一排键
    private func callStage(safe: EdgeInsets) -> some View {
        ZStack {
            CallWallpaper()
                .onTapGesture { typing = false }
            cameraLayer(safe: safe)
                .zIndex(swapped ? 0.5 : 3)
            VStack(spacing: 0) {
                header
                transcript
                    .padding(.top, 14)
                if session.videoCall && session.camera == .unchosen {
                    cameraChoice
                }
                controls
                inputBar
            }
            .zIndex(1)
            hisMiniLayer(safe: safe)
                .zIndex(3)
            topBar
                .zIndex(4)
        }
    }

    // 0902 她要的缩小键：左上角，跟微信一个位置；计时挪到右上角
    // 1202 #6721：计时左边加镜头开关；镜头开着再多眼睛（给他看这一帧）和翻转
    private var topBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button(action: onMinimize) {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(CallSkin.onWall)
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                Spacer()
                if session.camera.isOn {
                    topKey("eye", on: false) { Task { await session.showHim() } }
                        .accessibilityLabel("给他看这一帧")
                    topKey("arrow.triangle.2.circlepath.camera", on: false) { session.flipCamera() }
                        .accessibilityLabel("翻转镜头")
                }
                topKey(session.camera.isOn ? "video.fill" : "video.slash.fill", on: session.camera.isOn) {
                    session.toggleCamera()
                }
                .accessibilityLabel(session.camera.isOn ? "关镜头" : "开镜头")
                Text(String(format: "%02d : %02d", session.seconds / 60, session.seconds % 60))
                    .font(.custom("CormorantGaramond-Medium", size: 18))
                    .tracking(1.5)
                    .foregroundColor(CallSkin.inkDim)
                    .padding(.leading, 6)
                    .padding(.trailing, 20)
            }
            .padding(.leading, 10)
            .padding(.top, 6)
            if !session.seenFrames.isEmpty {
                seenStrip
            }
            Spacer()
        }
        .animation(.easeInOut(duration: 0.2), value: session.seenFrames.isEmpty)
    }

    private func topKey(_ icon: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(on ? .white : CallSkin.cocoa)
                .frame(width: 34, height: 34)
                .background(Circle().fill(on ? CallSkin.cocoa : Color.white))
                .shadow(color: CallSkin.ink.opacity(0.12), radius: 6, y: 3)
        }
        .buttonStyle(.plain)
    }

    /// 这一轮真发出去的几张，闪 5 秒（01 第 2 节）：她知道他看见了什么
    private var seenStrip: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                ForEach(Array(session.seenFrames.enumerated()), id: \.offset) { _, img in
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 38, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Color.white.opacity(0.6), lineWidth: 0.8))
                }
            }
            Text("他看到的")
                .font(.system(size: 10.5))
                .foregroundColor(CallSkin.onWallDim)
        }
        .padding(.leading, 18)
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    // MARK: 1202 #6721 她的镜头

    /// 预览只建一个：小窗 / 铺满对调时只改它的大小和位置（02 第 5 节）
    @ViewBuilder
    private func cameraLayer(safe: EdgeInsets) -> some View {
        if session.camera.isOn {
            GeometryReader { geo in
                let full = geo.size
                let big = swapped
                let size = big ? full : Self.tileSize
                let pos = big ? CGPoint(x: full.width / 2, y: full.height / 2)
                              : tileCenter(full: full, safe: safe)
                CallCameraPreview(session: session.cam.session)
                    // 铺满时压一层淡白，上面的可可色字才看得清
                    .overlay(Color.white.opacity(big ? 0.35 : 0).allowsHitTesting(false))
                    .overlay(Color.white.opacity(pinFlash ? 0.6 : 0).allowsHitTesting(false))
                    .overlay(alignment: .topLeading) {
                        if !big && session.pinnedCount > 0 { pinBadge }
                    }
                    .frame(width: size.width, height: size.height)
                    .clipShape(RoundedRectangle(cornerRadius: big ? 0 : 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: big ? 0 : 14, style: .continuous)
                        .stroke(Color.white.opacity(big ? 0 : 0.7), lineWidth: 1))
                    .shadow(color: .black.opacity(big ? 0 : 0.3), radius: 8, y: 3)
                    .position(x: pos.x + (big ? 0 : drag.width), y: pos.y + (big ? 0 : drag.height))
                    .onTapGesture {
                        if justPinned { justPinned = false; return }
                        if !big { withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { swapped = true } }
                    }
                    // 长按 0.4 秒＝钉住这一帧。要 simultaneous：小窗身上还挂着拖动（01 坑 1.4）
                    .simultaneousGesture(LongPressGesture(minimumDuration: 0.4).onEnded { _ in
                        if !big { pinNow() }
                    })
                    .gesture(tileDrag(full: full, safe: safe), including: big ? .subviews : .all)
            }
            .ignoresSafeArea()
        }
    }

    /// 对调之后他那格缩成小窗：雨夜壁纸＋他的头像，点一下换回来
    @ViewBuilder
    private func hisMiniLayer(safe: EdgeInsets) -> some View {
        if session.camera.isOn && swapped {
            GeometryReader { geo in
                let pos = tileCenter(full: geo.size, safe: safe)
                ZStack {
                    CallWallpaper()
                    hisAvatar.scaleEffect(0.7)
                }
                .frame(width: Self.tileSize.width, height: Self.tileSize.height)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.white.opacity(0.7), lineWidth: 1))
                .shadow(color: .black.opacity(0.3), radius: 8, y: 3)
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .position(x: pos.x + drag.width, y: pos.y + drag.height)
                .onTapGesture {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { swapped = false }
                }
                .gesture(tileDrag(full: geo.size, safe: safe))
            }
            .ignoresSafeArea()
        }
    }

    /// 小窗拖到哪儿，松手吸到最近的角
    private func tileDrag(full: CGSize, safe: EdgeInsets) -> some Gesture {
        DragGesture()
            .onChanged { drag = $0.translation }
            .onEnded { v in
                let c = tileCenter(full: full, safe: safe)
                let x = c.x + v.translation.width, y = c.y + v.translation.height
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    corner = x < full.width / 2
                        ? (y < full.height / 2 ? .topLeading : .bottomLeading)
                        : (y < full.height / 2 ? .topTrailing : .bottomTrailing)
                    drag = .zero
                }
            }
    }

    /// 四个角：上面让开顶上那排键，下面让开按键和打字框
    private func tileCenter(full: CGSize, safe: EdgeInsets) -> CGPoint {
        let w = Self.tileSize.width, h = Self.tileSize.height
        let left = 16 + w / 2, right = full.width - 16 - w / 2
        let top = safe.top + 56 + h / 2
        let bottom = full.height - safe.bottom - 240 - h / 2
        switch corner {
        case .topLeading:     return CGPoint(x: left, y: top)
        case .topTrailing:    return CGPoint(x: right, y: top)
        case .bottomLeading:  return CGPoint(x: left, y: bottom)
        case .bottomTrailing: return CGPoint(x: right, y: bottom)
        }
    }

    private var pinBadge: some View {
        HStack(spacing: 2) {
            Image(systemName: "pin.fill").font(.system(size: 9, weight: .semibold))
            Text("\(session.pinnedCount)").font(.system(size: 10.5, weight: .semibold))
        }
        .foregroundColor(.white)
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(Capsule().fill(CallSkin.accent))
        .padding(6)
    }

    /// 钉住：轻震一下，小窗闪白 0.4 秒，角上出钉住张数
    private func pinNow() {
        guard session.pinFrame() else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        justPinned = true
        pinFlash = true
        withAnimation(.easeOut(duration: 0.4).delay(0.06)) { pinFlash = false }
        // 松手那下没变成点按的话，别把她下一次点按也吃掉
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { justPinned = false }
    }

    /// 视频通话接通后先问（01 第 1 节：不自动开），选完就收起
    private var cameraChoice: some View {
        VStack(spacing: 10) {
            Text("开镜头给他看吗")
                .font(.system(size: 13))
                .foregroundColor(CallSkin.onWallDim)
            HStack(spacing: 10) {
                choiceKey("不开", .off)
                choiceKey("前置", .front)
                choiceKey("后置", .back)
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 18)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(CallSkin.glass))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(CallSkin.glassLine, lineWidth: 1))
        .padding(.top, 8)
    }

    private func choiceKey(_ title: String, _ c: CallCameraChoice) -> some View {
        Button { session.chooseCamera(c) } label: {
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(CallSkin.onWall)
                .padding(.horizontal, 18).padding(.vertical, 8)
                .background(Capsule().fill(CallSkin.glass))
                .overlay(Capsule().stroke(CallSkin.glassLine, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    static func decodeAvatar(_ dataURL: String) -> UIImage? {
        guard !dataURL.isEmpty else { return nil }
        let parts = dataURL.split(separator: ",", maxSplits: 1)
        let b64 = parts.count == 2 ? String(parts[1]) : dataURL
        guard let data = Data(base64Encoded: b64) else { return nil }
        return UIImage(data: data)
    }

    // MARK: 上面：一行排完——左边头像（外面一圈声波）、名字和状态，右边赫兹和 dB

    private var header: some View {
        HStack(spacing: 0) {
            ZStack {
                CallVoiceHalo(session: session)
                    .frame(width: 104, height: 104)
                hisAvatar
            }
            .frame(width: 58, height: 58)
            .padding(.leading, 14)
            .padding(.trailing, 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(hisName)
                    .font(.custom("CormorantGaramondItalic-MediumItalic", size: 27))
                    .foregroundColor(CallSkin.ink)
                    .lineLimit(1)
                Text(session.line)
                    .font(.system(size: 10.5))
                    .tracking(2.4)
                    .foregroundColor(CallSkin.inkDim)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            CallVoiceMeter(session: session)
        }
        .padding(.horizontal, 28)
        .padding(.top, 52)
    }

    /// 他的头像：没有框，只一层软影子
    private var hisAvatar: some View {
        Group {
            if let img = avatar {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 58, height: 58)
                    .clipShape(Circle())
            } else {
                CallAvatar(name: hisName, size: 58, active: session.speaking)
            }
        }
        .shadow(color: CallSkin.ink.opacity(0.18), radius: 8, y: 4)
    }

    // MARK: 中间：这一通的对话，像歌词一样念到哪亮到哪

    /// 连着同一个人说的几段并成一块。他那块：英文一整段，念过的淡、正在念的最亮、没念到的更淡；
    /// 中文翻译整段在下面，一开口就全露出来。她那块：右边白色小气泡、灰玫瑰色字。
    private struct TalkBlock: Identifiable {
        let id: Int
        let mine: Bool
        let turns: [CallTurn]
    }

    private var blocks: [TalkBlock] {
        var out: [TalkBlock] = []
        for t in session.turns {
            if let last = out.last, last.mine == t.isMine {
                out[out.count - 1] = TalkBlock(id: last.id, mine: last.mine, turns: last.turns + [t])
            } else {
                out.append(TalkBlock(id: t.id, mine: t.isMine, turns: [t]))
            }
        }
        return out
    }

    private var transcript: some View {
        let all = blocks
        let liveID = all.last(where: { !$0.mine })?.id
        return ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if all.isEmpty && !session.recording {
                        Text("说话或打字就开始")
                            .font(.custom("CormorantGaramondItalic-MediumItalic", size: 16))
                            .foregroundColor(CallSkin.inkDim)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 30)
                    }
                    ForEach(all) { b in
                        Group {
                            if b.mine {
                                herBlock(b)
                            } else {
                                hisBlock(b, live: b.id == liveID)
                            }
                        }
                        .id(b.id)
                    }
                    if session.recording {
                        Text(talkLifted ? "松开就发给他" : "在听你说…")
                            .font(.system(size: 13))
                            .foregroundColor(CallSkin.rose)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    Color.clear.frame(height: 1).id("callTail")
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 22)
            }
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0),
                                         .init(color: .black, location: 0.07),
                                         .init(color: .black, location: 0.93),
                                         .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            .onScrollGeometryChange(for: Bool.self) { g in
                g.contentOffset.y + g.containerSize.height >= g.contentSize.height - 80
            } action: { _, near in
                if near != nearBottom { nearBottom = near }
            }
            .onAppear { proxy.scrollTo("callTail", anchor: .bottom) }
            .onChange(of: session.turns.count) { _ in
                guard nearBottom else { return }
                withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo("callTail", anchor: .bottom) }
            }
            .onChange(of: session.recording) { rec in
                guard rec else { return }
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("callTail", anchor: .bottom) }
            }
            .onChange(of: typing) { t in
                // 键盘顶上来以后把最新的话留在输入框上面
                guard t else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("callTail", anchor: .bottom) }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func herBlock(_ b: TalkBlock) -> some View {
        HStack(spacing: 0) {
            Spacer(minLength: 64)
            Text(b.turns.map(\.text).joined(separator: " "))
                .font(.system(size: 14))
                .lineSpacing(3)
                .foregroundColor(CallSkin.rose)
                .padding(.horizontal, 13)
                .padding(.vertical, 9)
                .background(UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 16,
                                                   bottomTrailingRadius: 4, topTrailingRadius: 16,
                                                   style: .continuous)
                    .fill(Color.white))
                .shadow(color: CallSkin.ink.opacity(0.08), radius: 8, y: 3)
        }
    }

    /// 他这一段在这一块里该多亮：念过 0.38、正在念 1、还没念到 0.18；前面的块整块统一
    private func segOpacity(_ t: CallTurn, live: Bool) -> Double {
        guard live else { return 1 }
        if t.id == session.playingID { return 1 }
        return session.playedIDs.contains(t.id) ? 0.38 : 0.18
    }

    /// live＝他最新这一块：按念的进度一段段亮。前面的块整块淡下去、字小一号
    private func hisBlock(_ b: TalkBlock, live: Bool) -> some View {
        let zh = b.turns.map(\.zh).filter { !$0.isEmpty }.joined()
        var en = Text("")
        for (k, t) in b.turns.enumerated() {
            let piece = t.text + (k < b.turns.count - 1 ? " " : "")
            en = en + Text(piece).foregroundColor(CallSkin.ink.opacity(segOpacity(t, live: live)))
        }
        return VStack(alignment: .leading, spacing: live ? 12 : 6) {
            en
                .font(.custom("CormorantGaramond-Medium", size: live ? 18 : 15))
                .lineSpacing(live ? 5 : 3)
                .animation(.easeInOut(duration: 0.45), value: session.playingID)
            if !zh.isEmpty {
                Text(zh)
                    .font(.system(size: live ? 13.5 : 12))
                    .lineSpacing(live ? 6 : 4)
                    .foregroundColor(CallSkin.zhInk)
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(CallSkin.roseLine).frame(width: 1.5)
                    }
            }
        }
        .opacity(live ? 1 : 0.45)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 最底下：打字框（0927）

    /// 白色胶囊，单行起、最多长到 4 行，有字才出发送键
    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("", text: $draft,
                      prompt: Text("想说的话，也可以打字").foregroundColor(CallSkin.inkDim.opacity(0.8)),
                      axis: .vertical)
                .lineLimit(1...4)
                .font(.system(size: 15))
                .foregroundColor(CallSkin.ink)
                .tint(CallSkin.cocoa)
                .focused($typing)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color.white.opacity(0.82)))
            if !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button {
                    let text = draft
                    draft = ""
                    Task {
                        // 没发出去就把字还给她，别吞
                        if !(await session.sendText(text)) && draft.isEmpty { draft = text }
                    }
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(CallSkin.cocoa))
                }
                .buttonStyle(.plain)
                .disabled(session.busy)
                .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.15), value: draft.isEmpty)
        .padding(.horizontal, 28)
        .padding(.bottom, 10)
    }

    // MARK: 下面：按住说 + 挂断 + 扬声器（三等分，挂断正好在屏幕正中）

    private var controls: some View {
        HStack(alignment: .top, spacing: 0) {
            controlSlot(session.busy ? "等一下…"
                        : (session.recording ? (talkLifted ? "松开发送" : "上滑发送") : "按住说话")) {
                micButton
            }
            controlSlot("挂断") { hangupButton }
            controlSlot("扬声器") { speakerButton }
        }
        .padding(.horizontal, 28)
        .padding(.top, 8)
        .padding(.bottom, 16)
    }

    private func controlSlot<Content: View>(_ label: String,
                                            @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 9) {
            content()
                .frame(height: 64)
            Text(label)
                .font(.system(size: 11))
                .tracking(1.6)
                .foregroundColor(CallSkin.inkDim)
        }
        .frame(maxWidth: .infinity)
    }

    private static func roundKey(_ fill: Color) -> some View {
        Circle()
            .fill(fill)
            .frame(width: 58, height: 58)
            .shadow(color: CallSkin.ink.opacity(0.14), radius: 9, y: 4)
    }

    /// 平时白底可可话筒；按住变灰玫瑰；往上滑过一截变可可底白箭头＝松手就发
    private var micButton: some View {
        let fill: Color = talkLifted ? CallSkin.cocoa : (session.recording ? CallSkin.accent : Color.white)
        let iconColor: Color = (talkLifted || session.recording) ? .white : CallSkin.cocoa
        return Self.roundKey(fill)
            .overlay(Image(systemName: talkLifted ? "arrow.up" : "mic")
                .font(.system(size: 21, weight: talkLifted ? .semibold : .regular))
                .foregroundColor(iconColor))
            .scaleEffect(session.recording ? 1.08 : 1)
            // 按住时头上一个小箭头：往上滑才发
            .overlay(alignment: .top) {
                if session.recording && !talkLifted {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(CallSkin.accent)
                        .offset(y: -24)
                        .transition(.opacity)
                }
            }
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: session.recording)
            .animation(.easeOut(duration: 0.15), value: talkLifted)
            // 跟微信反过来是她定的：按住说，往上滑过一截再松手才发；原地松手＝不发，手滑碰到也不会发出去
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    if !session.recording && !session.busy { session.beginTalk() }
                    let lifted = v.translation.height < -Self.talkSendLift
                    if lifted != talkLifted { talkLifted = lifted }
                }
                .onEnded { v in
                    session.endTalk(send: v.translation.height < -Self.talkSendLift)
                    talkLifted = false
                })
    }

    private var hangupButton: some View {
        Button {
            session.end()
        } label: {
            Self.roundKey(CallSkin.hangup)
                .overlay(CallGlyph(size: 22, color: .white, down: true))
        }
        .buttonStyle(.plain)
    }

    /// 开着：可可底白喇叭；关着：白底可可喇叭
    private var speakerButton: some View {
        Button {
            session.toggleSpeaker()
        } label: {
            Self.roundKey(session.speakerOn ? CallSkin.cocoa : Color.white)
                .overlay(Image(systemName: session.speakerOn ? "speaker.wave.2.fill" : "speaker.fill")
                    .font(.system(size: 19))
                    .foregroundColor(session.speakerOn ? .white : CallSkin.cocoa))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 1208 头像外那圈声波 / 右边的赫兹和 dB

/// 头像外两层半透明灰玫瑰软圈＋两道细波浪线，像水纹一样晃。
/// 他声音高，圈上的起伏就密、转得快；声音大，圈往外鼓得多；不说话就静成淡淡的圈。
struct CallVoiceHalo: View {
    @ObservedObject var session: CallSessionModel

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !session.speaking)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            let v = session.voiceNow()
            Canvas { ctx, size in
                Self.draw(&ctx, size: size, t: t, hz: v.hz, level: v.level)
            }
        }
        .allowsHitTesting(false)
    }

    /// 按 100 见方的设计稿画，跟效果图 k 版同一组半径和颜色
    static func draw(_ ctx: inout GraphicsContext, size: CGSize, t: Double, hz: Int, level: Double) {
        let u = min(size.width, size.height) / 100
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let h = Double(hz > 0 ? hz : 100)
        let k = Double(min(max(Int((h - 60) / 25) + 3, 3), 7))   // 起伏的峰数：赫兹越高越密
        let spin = t * (0.25 + h / 260)                          // 转速也跟赫兹
        let amp = CGFloat(0.6 + 3.4 * level) * u                 // 鼓出去多少跟响度
        ctx.drawLayer { l in
            l.addFilter(.blur(radius: 0.9 * u))
            l.fill(blob(c, 42 * u, amp, k, spin, k + 2, -spin * 1.3),
                   with: .color(CallSkin.hex(0xC9A3A8).opacity(0.42)))
            l.fill(blob(c, 39 * u, amp * 0.75, k + 1, -spin * 0.8 + 2.1, k + 3, spin + 0.3),
                   with: .color(CallSkin.accent.opacity(0.36)))
            l.fill(blob(c, 36.5 * u, amp * 0.5, k + 2, spin * 1.2 + 1, k, 2.6),
                   with: .color(Color.white.opacity(0.65)))
        }
        // 最外那道细线她要淡一点
        ctx.stroke(blob(c, 44 * u, amp * 0.9, k + 1, -spin + 0.9, k + 3, spin * 0.7 + 2.2),
                   with: .color(CallSkin.accent.opacity(0.3)), lineWidth: 0.75 * u)
        ctx.stroke(blob(c, 40.5 * u, amp * 0.7, k + 2, spin * 1.1 + 2.4, k, -spin + 0.6),
                   with: .color(CallSkin.accent.opacity(0.4)), lineWidth: 0.6 * u)
    }

    /// 一圈带起伏的闭合曲线：半径 r 上叠两组正弦（峰数 k、k2，相位 ph、ph2）
    static func blob(_ c: CGPoint, _ r: CGFloat, _ a: CGFloat,
                     _ k: Double, _ ph: Double, _ k2: Double, _ ph2: Double) -> Path {
        var p = Path()
        let n = 120
        for i in 0...n {
            let th = Double(i) / Double(n) * 2 * Double.pi
            let wob = sin(k * th + ph) + 0.45 * sin(k2 * th + ph2)
            let rr = r + a * CGFloat(wob)
            let pt = CGPoint(x: c.x + rr * CGFloat(cos(th)), y: c.y + rr * CGFloat(sin(th)))
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }
}

/// 右边那块读数：大号斜体赫兹，下面一行 dB。他没在说就留着上一个数，dB 变成一道横
struct CallVoiceMeter: View {
    @ObservedObject var session: CallSessionModel

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 10, paused: !session.speaking)) { _ in
            let v = session.voiceNow()
            VStack(alignment: .trailing, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(v.hz > 0 ? "\(v.hz)" : "—")
                        .font(.custom("CormorantGaramondItalic-MediumItalic", size: 32))
                        .foregroundColor(CallSkin.ink)
                        .monospacedDigit()
                    Text("Hz")
                        .font(.custom("CormorantGaramondItalic-MediumItalic", size: 15))
                        .foregroundColor(CallSkin.inkDim)
                }
                Text(Self.dbText(v.db))
                    .font(.custom("CormorantGaramondItalic-MediumItalic", size: 14))
                    .foregroundColor(CallSkin.ink.opacity(0.8))
            }
        }
    }

    static func dbText(_ db: Double?) -> String {
        guard let db else { return "— dB" }
        return "−" + String(format: "%.0f", abs(db)) + " dB"
    }
}

// MARK: - 名字下面那排声音竖条

/// 他在说、或她按住说的时候轻轻起伏；不接真音量（她说跟参考图差不多就行）
struct CallVoiceBars: View {
    let active: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !active)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3) {
                ForEach(0..<18, id: \.self) { i in
                    Capsule()
                        .fill(CallSkin.onWall.opacity(0.75))
                        .frame(width: 3, height: barHeight(i, t))
                }
            }
            .frame(height: 18)
        }
    }

    private func barHeight(_ i: Int, _ t: Double) -> CGFloat {
        guard active else { return 6 }
        let phase: Double = t * 5.2 + Double(i) * 0.7
        let wobble: Double = abs(sin(phase) * cos(t * 2.3 + Double(i) * 0.31))
        return CGFloat(6 + 12 * wobble)
    }
}

// MARK: - 0911 通话页壁纸

/// 她发的雨夜窗户。原本打算在上面做雨滴水波，她说「算了，不做动效了，直接替换这张壁纸」，就放静态图。
/// 图在 MistSplash 文件夹里：那是工程里整个打包的文件夹，往里放文件不用登记工程文件。
enum CallWallpaperAsset {
    static let image: UIImage? = Bundle.main
        .path(forResource: "call-wallpaper-bears", ofType: "jpg", inDirectory: "MistSplash")
        .flatMap(UIImage.init(contentsOfFile:))
}

struct CallWallpaper: View {
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.white
                if let img = CallWallpaperAsset.image {
                    // 她要的“虚化两成”：糊一层，小熊轮廓还认得出
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .blur(radius: 5, opaque: true)
                        .clipped()
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}
