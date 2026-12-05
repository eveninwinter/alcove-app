import SwiftUI
import ReplayKit
import ActivityKit

// 已经通过真机验证的系统联动入口。诊断信息不再暴露给日常设置页。
struct SystemFeaturesView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("liveActivityEnabled") private var liveActivityEnabled = true
    @State private var liveActivityStatus: String?
    @ObservedObject private var screenShare = ScreenShareCoordinator.shared

    var body: some View {
        NavigationStack {
            List {
                Section("灵动岛") {
                    Toggle(isOn: $liveActivityEnabled) {
                        Label("同步陈璟的工作状态", systemImage: "rectangle.inset.filled.and.person.filled")
                    }
                    .onChange(of: liveActivityEnabled) { enabled in
                        Task {
                            if enabled {
                                liveActivityStatus = await AlcoveLiveActivityController.start()
                            } else {
                                await AlcoveLiveActivityController.stop()
                                liveActivityStatus = "灵动岛已关闭。"
                            }
                        }
                    }
                    Text("聊天时把“正在思考、读文件、修改代码”等状态同步到灵动岛；关闭后会立即结束现有活动。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let liveActivityStatus {
                        Text(liveActivityStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("屏幕控制") {
                    Button {
                        screenShare.beginManualShare()
                    } label: {
                        Label("开始共享屏幕", systemImage: "rectangle.on.rectangle")
                            .foregroundStyle(.pink)
                            .frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .disabled(screenShare.preparing)
                    if !screenShare.message.isEmpty {
                        Text(screenShare.message).font(.caption).foregroundStyle(.secondary)
                    }
                    Text("由你亲手在系统面板中开始或停止。开启期间 iOS 会持续显示录屏提示。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("系统联动")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                if liveActivityEnabled {
                    liveActivityStatus = await AlcoveLiveActivityController.start()
                }
            }
        }
    }

}

struct BroadcastPicker: UIViewRepresentable {
    let trigger: Int

    final class Coordinator { var lastTrigger = 0 }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView()
        // 有些免费重签工具会改写子扩展 Bundle ID，不能写死构建时的地址。
        picker.preferredExtension = installedBroadcastBundleIdentifier
        picker.showsMicrophoneButton = false
        return picker
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {
        guard trigger > 0, trigger != context.coordinator.lastTrigger else { return }
        context.coordinator.lastTrigger = trigger
        DispatchQueue.main.async {
            uiView.subviews.compactMap { $0 as? UIButton }.first?.sendActions(for: .touchUpInside)
        }
    }
}

var installedBroadcastBundleIdentifier: String? {
    guard let directory = Bundle.main.builtInPlugInsURL else { return nil }
    let URLs = ((try? FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
    )) ?? []).filter { $0.pathExtension == "appex" }
    return URLs
            .first { $0.deletingPathExtension().lastPathComponent == "BroadcastUpload" }
            .flatMap { Bundle(url: $0)?.bundleIdentifier }
}

@MainActor
final class ScreenShareCoordinator: ObservableObject {
    static let shared = ScreenShareCoordinator()
    @Published var pickerTrigger = 0
    @Published var preparing = false
    @Published var message = ""
    @Published var request: AlcoveAPI.ScreenShareStatus?
    private var pollTask: Task<Void, Never>?
    private var lastPromptedID = ""

    func startPolling() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pollOnce()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private func pollOnce() async {
        guard let status = try? await AlcoveAPI.screenShareStatus(),
              status.status == "requested", status.expiresIn > 0,
              status.id != lastPromptedID else { return }
        lastPromptedID = status.id
        request = status
    }

    func decline() {
        guard request != nil else { return }
        request = nil
        Task {
            do {
                try await AlcoveAPI.declineScreenShare()
            } catch {
                message = "拒绝状态没有送达：\(error.localizedDescription)"
            }
        }
    }

    func acceptRequest() {
        request = nil
        armAndOpen()
    }

    func beginManualShare() { armAndOpen() }

    private func armAndOpen() {
        guard !preparing else { return }
        preparing = true
        message = "正在创建一次性截图任务…"
        Task {
            do {
                try await AlcoveAPI.armScreenShare()
                message = "请在系统面板中确认开始共享；只会上传第一张画面。"
                pickerTrigger += 1
            } catch {
                message = "创建截图任务失败：\(error.localizedDescription)"
            }
            preparing = false
        }
    }
}

struct RemoteScreenSharePrompt: View {
    @ObservedObject private var coordinator = ScreenShareCoordinator.shared

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .background(BroadcastPicker(trigger: coordinator.pickerTrigger).opacity(0.01))
            .onAppear { coordinator.startPolling() }
            .alert("想看一眼你的屏幕", isPresented: Binding(
                get: { coordinator.request != nil },
                set: { if !$0 { coordinator.decline() } }
            )) {
                Button("暂不共享", role: .cancel) { coordinator.decline() }
                Button("确认并选择屏幕") { coordinator.acceptRequest() }
            } message: {
                Text("\(coordinator.request?.requester ?? "陈璟")发来一次性查看请求。确认后仍需在 iOS 系统面板亲手开始；只上传第一张画面。")
            }
    }
}

@MainActor
enum AlcoveLiveActivityController {
    private static var pulseTask: Task<Void, Never>?
    private static var starting = false
    private static var retryTask: Task<Void, Never>?
    private static var watched: Set<String> = []

    /// 0922 任务#2587 她报的「岛一天自己没好几次」：把开/结束/被系统收/前后台连时间记到后端
    /// /island/log（落 logs/island.jsonl），看两天记录再定原因。记不上就算了，绝不影响岛本身。
    static func report(_ event: String, _ detail: [String: Any] = [:]) {
        var body: [String: Any] = ["event": event]
        for (k, v) in detail { body[k] = v }
        // 1105：数岛（activities）也是同步等系统的，别在主线程上数
        let payload = body
        Task.detached(priority: .utility) {
            var b = payload
            b["count"] = Activity<AlcoveLabAttributes>.activities.count
            _ = try? await NativeHouseAPI.object("/island/log", method: "POST", body: b)
        }
    }

    /// 每块活动挂一个观察者：系统把它结束/收走/标陈旧的时候记一笔（带活了多久）
    private static func watch(_ activity: Activity<AlcoveLabAttributes>, started: Date? = nil) {
        guard !watched.contains(activity.id) else { return }
        watched.insert(activity.id)
        // 1203 #6768：两个监听都在后台线程跑，开始时间也在那边读（读 content 是同步等系统的）
        // 1014：每块岛的推送号码交给服务器，app 被划掉以后服务器照样能刷它
        Task.detached(priority: .utility) {
            let started = started ?? activity.content.state.startedAt
            for await token in activity.pushTokenUpdates {
                RemotePush.register(kind: "liveactivity", token: token,
                                    extra: ["activity_id": activity.id,
                                            "started_at": started.timeIntervalSince1970])
            }
        }
        Task.detached(priority: .utility) {
            let started = started ?? activity.content.state.startedAt
            let id = activity.id
            for await state in activity.activityStateUpdates {
                let age = Int(Date().timeIntervalSince(started))
                await report("state", ["id": String(id.prefix(8)), "state": "\(state)", "age_s": age])
                if state == .ended || state == .dismissed {
                    await MainActor.run { _ = watched.remove(id) }
                    break
                }
            }
        }
    }

    private static func watchAll() async {
        for a in await liveActivities() { watch(a) }
    }

    private static func currentBPM() async -> Int {
        guard let raw = try? await AlcoveAPI.getRaw("/pulse/now") else { return 0 }
        if let value = raw["bpm"] as? Int { return value }
        if let value = raw["bpm"] as? NSNumber { return value.intValue }
        return 0
    }

    private static func ensurePulseUpdates() {
        guard pulseTask == nil else { return }
        // 1105 #4804 崩溃记录（App-2026-11-05-201508，0x8BADF00D）：这个循环原来跑在主线程上，每 4 秒读写一次实时活动，
        // ActivityKit 里面是同步等系统的。App 在后台、系统正好要关它时，主线程卡在这一步 5 秒没关上，被看门狗强杀。
        // 改成在后台线程跑（detached）：读写实时活动不再占主线程；要动主线程的东西（记日志、重建岛）才跳回去。
        pulseTask = Task.detached(priority: .utility) {
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard !Task.isCancelled else { break }
                guard UserDefaults.standard.object(forKey: "liveActivityEnabled") == nil
                        || UserDefaults.standard.bool(forKey: "liveActivityEnabled") else {
                    break
                }
                let bpm = await currentBPM()
                let activities = Activity<AlcoveLabAttributes>.activities
                if activities.isEmpty {
                    // 开关仍开着但活动被 iOS 清掉：App 还活着时直接重建。
                    await report("gone_while_awake")
                    _ = await start()
                    continue
                }
                // 1105：只把还没挂观察者的新岛交回主线程挂上；清点和读开始时间都在这边做完
                for activity in activities {
                    let id = activity.id
                    if await MainActor.run(body: { watched.contains(id) }) { continue }
                    let started = activity.content.state.startedAt
                    await watch(activity, started: started)
                }
                // 0922 任务#2585 她报的「胶囊有时自己消失、不更新」：
                // ① 系统给一次实时活动最多 8 小时，到点就自己没了。快到点（7.5h）App 还醒着就先结束再开一块新的。
                // ② 原来只在心率变了才写；现在每 15 拍（一分钟）不管变没变都写一次，防止某一块漏掉。
                // ③ 原来 start()/sync() 只写 activities.first，多出来的那块永远是旧字——这里和下面都改成全写。
                let expired = activities.filter { Date().timeIntervalSince($0.content.state.startedAt) > 7.5 * 3600 }
                if !expired.isEmpty {
                    await report("expire_recreate", ["n": expired.count])
                    for activity in expired { await activity.end(nil, dismissalPolicy: .immediate) }
                    _ = await start()
                    continue
                }
                tick += 1
                // 1204 #6880 她：他早说完了，锁屏还挂着“正在回复你…”。“正在…”过了九十秒（或者被写丢了过期时间）就在这里换回 idle
                var stuck = activities.filter {
                    $0.content.state.message.hasPrefix("正在")
                        && ($0.content.staleDate.map { $0 < Date() } ?? true)
                }
                // 1205 她：「还是正在思考」——App 自己记的“他在忙”会漏掉收尾（后台断流、没收到 turn_end），
                // 一直漏就一直往卡上续“正在…”，九十秒永远过不去。卡上挂着“正在…”时每 12 秒直接问服务器他到底在不在忙，
                // 服务器说没在忙就当场换回平时那句，不管 App 自己怎么以为
                if stuck.isEmpty, tick % 3 == 0,
                   activities.contains(where: { $0.content.state.message.hasPrefix("正在") }),
                   let now = try? await AlcoveAPI.liveStream(), !now.active {
                    stuck = activities.filter { $0.content.state.message.hasPrefix("正在") }
                    await report("busy_cleared_by_server", ["n": stuck.count])
                }
                if !stuck.isEmpty {
                    let idle = await idleMessage()
                    for activity in stuck {
                        var state = activity.content.state
                        state.message = idle
                        state.idle = idle
                        await activity.update(ActivityContent(state: state, staleDate: nil))
                    }
                }
                // 1125 全屋按钮切了白天/黑夜：锁屏条几秒内跟着换，也告诉服务器（它推的岛也带上）
                let dark = await MainActor.run { systemDark }   // 1203：跟手机系统，不跟全屋按钮
                let alpha = cardAlpha
                if activities.contains(where: { $0.content.state.dark != dark }) {
                    RemotePush.setIslandDark(dark)
                }
                // 1203：透明度对不上（服务器推的老岛、别处改了）也在这儿补齐
                if activities.contains(where: { $0.content.state.dark != dark || $0.content.state.alpha != alpha }) {
                    for activity in activities where activity.content.state.dark != dark || activity.content.state.alpha != alpha {
                        var state = activity.content.state
                        state.dark = dark
                        state.alpha = alpha
                        if bpm > 0 { state.bpm = bpm }
                        await activity.update(ActivityContent(state: state, staleDate: activity.content.staleDate))
                    }
                }
                guard bpm > 0 else { continue }
                for activity in activities where activity.content.state.bpm != bpm || tick % 15 == 0 {
                    var state = activity.content.state
                    state.bpm = bpm
                    state.dark = dark
                    await activity.update(ActivityContent(state: state, staleDate: activity.content.staleDate))
                }
            }
            await MainActor.run { pulseTask = nil }
        }
    }

    /// 1114 #5243 崩溃记录 App-2026-11-14-081210 / 081216（又是 0x8BADF00D，App 在后台时主线程卡死被看门狗杀）：
    /// 主线程在一个 Task 里调 ActivityKit，ActivityKit 里面是同步等系统的（dispatch_sync）。这个 enum 是 @MainActor，
    /// start / ensureRunning / sync / stop 里数岛、问权限都在主线程上同步等——聊天轮询每次都会走 sync()，后台时就可能卡死。
    /// 1105 只挪走了心跳循环那一处，这次把剩下的都换成下面两个：在后台线程问完再回来。
    nonisolated private static func liveActivities() async -> [Activity<AlcoveLabAttributes>] {
        await Task.detached(priority: .utility) { Activity<AlcoveLabAttributes>.activities }.value
    }

    nonisolated private static func activitiesEnabled() async -> Bool {
        await Task.detached(priority: .utility) { ActivityAuthorizationInfo().areActivitiesEnabled }.value
    }

    /// 1203 #6777：锁屏卡片不透明度（0 全透～1 实心），她在系统联动页拖。每次写岛都带上
    /// 1203 #6789 她：「要跟系统走啊 只有这张卡跟系统走」——锁屏卡片跟手机的深色模式，不跟全屋按钮。
    /// App 的窗口被全屋按钮盖过深浅（RootView overrideUserInterfaceStyle），要看场景自己的，那是系统给的
    static var systemDark: Bool {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return (scene?.traitCollection.userInterfaceStyle ?? .light) == .dark
    }

    /// 手机切深色/浅色时场景会收到通知，马上把锁屏卡片换过来（App 在后台被系统叫起来拍快照时也会收到）
    private static var watchingSystem = false
    static func watchSystemAppearance() {
        guard !watchingSystem,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        watchingSystem = true
        scene.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (_: UIWindowScene, _: UITraitCollection) in
            Task { await AlcoveLiveActivityController.refreshLook() }
        }
    }

    nonisolated static var cardAlpha: Double {
        UserDefaults.standard.object(forKey: "liveActivityAlpha") as? Double ?? 0.6
    }

    /// 滑条松手：存下来、告诉服务器（它推的岛也带上）、手上所有岛马上换
    static func setAlpha(_ alpha: Double) async {
        UserDefaults.standard.set(alpha, forKey: "liveActivityAlpha")
        RemotePush.setIslandAlpha(alpha)
        let all = await liveActivities()
        await offMain {
            for activity in all {
                var state = activity.content.state
                state.alpha = alpha
                await activity.update(ActivityContent(state: state, staleDate: activity.content.staleDate))
            }
        }
    }

    /// 1203 #6787 她：「切换深色它没变化啊」——原来只靠心跳循环四秒一看，App 一退后台循环就停。
    /// #6789 起深浅跟手机系统：手机一切深浅（watchSystemAppearance）就直接把所有岛的深浅（顺带透明度）改掉，也报给服务器
    static func refreshLook() async {
        let dark = systemDark, alpha = cardAlpha
        RemotePush.setIslandDark(dark)
        let all = await liveActivities()
        await offMain {
            for activity in all {
                var state = activity.content.state
                state.dark = dark
                state.alpha = alpha
                await activity.update(ActivityContent(state: state, staleDate: activity.content.staleDate))
            }
        }
    }

    /// 1203 #6798：App 退到后台的那一下——后面多半没机会再写了，卡上要是“正在…”这种临时状态，先换回他写的那句（没有就“等待任务”）
    static func settle() async {
        let msg = await idleMessage()
        let all = await liveActivities()
        await offMain {
            for activity in all where activity.content.state.message.hasPrefix("正在") {
                var state = activity.content.state
                state.message = msg
                state.idle = msg
                await activity.update(ActivityContent(state: state, staleDate: nil))
            }
        }
    }

    /// 1203 #6786：陈璟写 island() 留在锁屏上的那句（没过期才有）。App 自己刷卡片时拿它代替“等待任务”，
    /// 不然聊天一轮询就被盖回去。20 秒内用缓存，问不到就还是“等待任务”
    private static var lineCache: (line: String, at: Date)?
    static func idleMessage() async -> String {
        if let c = lineCache, Date().timeIntervalSince(c.at) < 20 {
            return c.line.isEmpty ? "等待任务" : c.line
        }
        let raw = try? await AlcoveAPI.getRaw("/island/line")
        let line = (raw?["line"] as? String) ?? ""
        lineCache = (line, Date())
        return line.isEmpty ? "等待任务" : line
    }

    /// 1203 #6768 崩溃记录 App-2026-12-03-163340（第三回 0x8BADF00D）：后台被拉起来 6 秒就要关，
    /// 主线程卡在 ActivityKit 的同步等里，同一刻系统的 pushTokenClientQueue 正往回送号码、攥着 ActivityKit 里的锁，两边互等。
    /// 1105、1114 只挪走了数岛和问权限；读 content、update、end、request、号码/状态监听、启动就挂的远程开岛监听还在主线程上。
    /// 这回全挪：碰 ActivityKit 的一律包进 offMain，或者本身就是 Task.detached。
    nonisolated private static func offMain<T: Sendable>(_ work: @escaping @Sendable () async -> T) async -> T {
        await Task.detached(priority: .utility) { await work() }.value
    }

    static func start() async -> String {
        guard await activitiesEnabled() else {
            return "系统未允许实时活动，请在 iPhone 设置中开启。"
        }
        RemotePush.setIslandEnabled(true)
        RemotePush.setIslandDark(systemDark)
        watchSystemAppearance()
        guard !starting else { return "灵动岛正在刷新。" }
        starting = true
        defer { starting = false }

        let state = AlcoveLabAttributes.ContentState(
            message: await idleMessage(), startedAt: .now, bpm: await currentBPM(), dark: systemDark,
            alpha: cardAlpha, idle: await idleMessage()
        )
        let existing = await liveActivities()
        if !existing.isEmpty {
            await offMain {
                for activity in existing {   // 0922：全写，别只写 first
                    await activity.update(ActivityContent(state: state, staleDate: nil))
                }
            }
            ensurePulseUpdates()
            return "灵动岛已开启。"
        }

        do {
            _ = try await requestIsland(
                attributes: AlcoveLabAttributes(
                    name: UserDefaults.standard.string(forKey: "assistantName") ?? "陈璟"
                ),
                content: ActivityContent(state: state, staleDate: nil)
            )
            ensurePulseUpdates()
            // 0819 她点刷新一路显示「已开启」，锁屏和灵动岛却都是空的。
            // request 不抛错 ≠ 系统真的收下了：配额满、僵尸活动占位的时候
            // 它照样安静返回。ensureRunning() 那条路早就不信这个返回值了
            // （会回头读 activities 再补试），手点刷新这条却一直在说假话。
            // 回头看一眼真实的活动列表再开口。
            try? await Task.sleep(nanoseconds: 500_000_000)
            await watchAll()
            let after = await liveActivities()
            report("requested", ["ok": !after.isEmpty])
            if after.isEmpty {
                scheduleRetry()
                return "系统收下了请求，但活动没出现——正在补试三次。还是不出来的话：先把这个开关关掉等两秒再开，仍然没有就重启一次手机。"
            }
            return "灵动岛已开启。"
        } catch {
            report("request_failed", ["error": error.localizedDescription])
            return "灵动岛启动失败：\(error.localizedDescription)"
        }
    }

    static func ensureRunning() async {
        watchSystemAppearance()
        guard UserDefaults.standard.object(forKey: "liveActivityEnabled") == nil
                || UserDefaults.standard.bool(forKey: "liveActivityEnabled") else { return }
        guard await activitiesEnabled() else { return }
        report("foreground")
        await watchAll()
        let existing = await liveActivities()
        if !existing.isEmpty {
            let bpm = await currentBPM()
            await offMain {
                for activity in existing where bpm > 0 {   // 0922：回前台每块都刷一遍
                    var state = activity.content.state
                    state.bpm = bpm
                    state.alpha = cardAlpha
                    await activity.update(ActivityContent(state: state, staleDate: activity.content.staleDate))
                }
            }
            ensurePulseUpdates()
        } else {
            let result = await start()
            // 冷启动时 ActivityKit 偶尔尚未接纳首个 request。不要只相信返回文案，
            // 重新读取系统活动列表；仍为空就继续补试，直到真的出现或 App 被挂起。
            if await liveActivities().isEmpty,
               !result.contains("系统未允许") {
                scheduleRetry()
            }
        }
    }

    private static func scheduleRetry() {
        guard retryTask == nil else { return }
        retryTask = Task {
            defer { retryTask = nil }
            for delay in [1.5, 3.0, 6.0] {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled,
                      UserDefaults.standard.object(forKey: "liveActivityEnabled") == nil
                        || UserDefaults.standard.bool(forKey: "liveActivityEnabled") else { return }
                if !(await liveActivities()).isEmpty {
                    ensurePulseUpdates()
                    return
                }
                _ = await start()
            }
        }
    }

    static func sync(_ live: AlcoveAPI.LiveState?) async {
        guard UserDefaults.standard.object(forKey: "liveActivityEnabled") == nil
                || UserDefaults.standard.bool(forKey: "liveActivityEnabled") else {
            await stop()
            return
        }
        guard let live, live.active || live.finishing else {
            // 实时工作流结束只代表陈璟回到空闲，不代表用户关闭了灵动岛。
            // 保留活动并切回等待态；真正结束只允许走设置开关的 stop()。
            _ = await start()
            return
        }

        let message: String
        if !live.tool.isEmpty {
            message = "正在\(live.tool)…"
        } else if !live.pendingSay.isEmpty || !live.say.isEmpty {
            message = "正在回复你…"
        } else {
            message = "正在思考…"
        }

        let state = AlcoveLabAttributes.ContentState(
            message: message, startedAt: .now, bpm: await currentBPM(), dark: systemDark,
            alpha: cardAlpha, idle: await idleMessage()
        )
        // 1203 #6798：“正在…”只挂一分半，App 被挂起没人改回来时卡片自己退回 idle 那句
        let stale = Date().addingTimeInterval(90)
        let existing = await liveActivities()
        if !existing.isEmpty {
            await offMain {
                for activity in existing {   // 0922：全写，别只写 first
                    await activity.update(ActivityContent(state: state, staleDate: stale))
                }
            }
            ensurePulseUpdates()
            return
        }
        guard await activitiesEnabled() else { return }
        _ = try? await requestIsland(
            attributes: AlcoveLabAttributes(name: UserDefaults.standard.string(forKey: "assistantName") ?? "陈璟"),
            content: ActivityContent(state: state, staleDate: stale)
        )
        ensurePulseUpdates()
    }

    /// 1014：先要带推送号码的岛；没有推送权限的签名（自签的旧包）会被拒，退回不带号码的老样子
    /// 1203：request 也是同步等系统的，在后台线程开
    @discardableResult
    nonisolated private static func requestIsland(attributes: AlcoveLabAttributes,
                                                  content: ActivityContent<AlcoveLabAttributes.ContentState>) async throws -> Activity<AlcoveLabAttributes> {
        try await Task.detached(priority: .utility) {
            do {
                return try Activity.request(attributes: attributes, content: content, pushType: .token)
            } catch {
                await report("request_token_failed", ["error": error.localizedDescription])
                return try Activity.request(attributes: attributes, content: content, pushType: nil)
            }
        }.value
    }

    /// 1014：「远程开岛」的号码。岛被系统收掉（8 小时到点、被清）以后，服务器用它把岛重新拉起来
    private static var pushToStartWatching = false
    static func observePushToStart() {
        guard !pushToStartWatching else { return }
        pushToStartWatching = true
        // 1203 #6768：这两个监听是 App 一启动（包括后台被拉起）就挂的，原来跟着 @MainActor 跑在主线程上，
        // 这次闪退就是它们跟系统送号码的线程互等。挪到后台线程；挂观察者那一下才回主线程。
        Task.detached(priority: .utility) {
            for await token in Activity<AlcoveLabAttributes>.pushToStartTokenUpdates {
                RemotePush.register(kind: "la_start", token: token)
            }
        }
        // 远程拉起来的岛也要挂观察者、交号码
        Task.detached(priority: .utility) {
            for await activity in Activity<AlcoveLabAttributes>.activityUpdates {
                let started = activity.content.state.startedAt
                await watch(activity, started: started)
            }
        }
    }

    static func stop() async {
        RemotePush.setIslandEnabled(false)
        report("stop_by_switch")
        retryTask?.cancel()
        retryTask = nil
        pulseTask?.cancel()
        pulseTask = nil
        let all = await liveActivities()
        await offMain {
            for activity in all {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }
}
