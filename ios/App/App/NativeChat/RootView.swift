import SwiftUI
import UserNotifications

// App 根视图：原生聊天页 + 原生小屋页面。
struct RootView: View {
    @State private var housePage: HouseDestination?
    @ObservedObject private var stickerMask = StickerMaskStore.shared   // 1016 贴纸打码
    @State private var activeCall: CallKind?
    /// 1129 #6382 她：顶栏电话老误触——点了先问一句，按「打过去」才真拨（所有主题的电话键都走这里）
    @State private var confirmCall = false
    /// 0902 一起听大卡缩成小唱片。故意不持久化：每次新开一起听都是展开的
    @State private var listenMinimized = false
    @State private var showHouseDrawer = false
    @State private var showSplash = true
    @State private var showPermissions = false
    @State private var showTerminal = false
    // 0926 任务#2959：API 房间点他名字 / 头像不进终端（那是 tmux 的），弹上下文和换窗面板
    @AppStorage("alcove.chatRoom") private var chatRoom = "cli"
    @State private var showApiContext = false
    @State private var showRoundtable = false   // 0731 圆桌：她要全屏，所以不走面板那条 sheet
    @State private var groupRoom: GroupRoom = .home   // 1229 #8357 群聊页也给晞晞用（育儿室）
    @State private var showGroup = false   // 1126 #6134 群聊：跟圆桌一样全屏
    // 任务#1309/#1310：一起听开着且在放歌，大卡就钉在聊天页顶部，一直在；
    // 聊天在卡下面照聊。卡右上角小叉 = 结束一起听。
    @State private var showChatPlayer = false
    @State private var showChatInsight = false
    @ObservedObject private var listenMusic = MusicModel.shared
    // 1015 #3823 她：「日记页面为啥几秒卡一下」——这里原来 @ObservedObject 树屋顶栏的心率 / 模型名，
    // 心率 4 秒一跳，每跳一次整个根页面（聊天页＋盖在上面的日记页）全重算。改成顶栏两个小零件自己盯（TreehouseModelLabel / TreehouseBpmBadge）
    @State private var roundtableUnread = 0
    @State private var latestRoundtableID = 0
    @State private var thinkingEnabled = false
    @State private var thinkingKnown = false
    @State private var switchingThinking = false
    @State private var assistantAsleep = false
    @AppStorage("roundtableLastReadID") private var roundtableLastReadID = 0
    @AppStorage("roundtableReadInitialized") private var roundtableReadInitialized = false
    @AppStorage("liveActivityEnabled") private var liveActivityEnabled = true
    @State private var preparedPanelTexture: UIImage?
    @State private var preparedPanelTextureName = ""
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("assistantAvatarDataURL") private var avatarDataURL = ""
    @AppStorage("alcoveTheme") private var themeName = "haven"

    @AppStorage(AlcoveAppearance.key) private var houseAppearance = ""
    private var windowDark: Bool {
        _ = houseAppearance
        return AlcoveAppearance.isDark   // 0928 她拍板：整个 Alcove 就认一个黑白开关，不看主题
    }

    /// 1015 #3897 她：「图标上一直显示九条未读」——推送带的数字是「她最后说话之后他说了几条」，
    /// App 打开以后从来不清，看完了还挂着，要等下一条推送才变。打开 / 回前台就清零。
    static func clearIconBadge() {
        UNUserNotificationCenter.current().setBadgeCount(0) { _ in }
    }

    static func applyWindowStyle(dark: Bool) {
        for scene in UIApplication.shared.connectedScenes {
            guard let ws = scene as? UIWindowScene else { continue }
            for w in ws.windows { w.overrideUserInterfaceStyle = dark ? .dark : .light }
        }
    }
    @ObservedObject private var kakaoPacks = KakaoPackStore.shared
    // ↑ 0924 Kakao 换包重画顶栏颜色
    @AppStorage("chatFontSize") private var chatFontSize = 14   // 0924 晚：Kakao 顶栏名字跟正文字号一样大
    @AppStorage(MessagesPalette.stampKey) private var paletteStamp = 0.0
    private var theme: AlcoveTheme { _ = paletteStamp; return .named(themeName) }

    private var avatarImage: UIImage? {
        guard !avatarDataURL.isEmpty else { return nil }
        let parts = avatarDataURL.split(separator: ",", maxSplits: 1)
        let b64 = parts.count == 2 ? String(parts[1]) : avatarDataURL
        guard let data = Data(base64Encoded: b64) else { return nil }
        return UIImage(data: data)
    }

    private var glassStroke: Color { theme.glassBorder }
    private var textDim: Color { theme.textDim }

    // 0827 拍一拍：双击顶栏头像。名字跟着设置走，所以每次把当前设置名一起递过去，
    // 后端拿它生成那行字并存进消息里，以后改名不会倒改旧记录。
    // 1022 #4177–4182：双击发她在动作单里设的那个（默认拍了拍），长按弹动作单；头像按动作动一下
    private func sendPat() { PatStore.shared.send(nil) }

    private func longPressPat() {
        PatStore.shared.longPressedAt = Date()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        Task { await PatStore.shared.load() }
        PatStore.shared.showSheet = true
    }

    /// 长按松手时单击也会跟着认出来——刚长按过的那一下不开终端页
    private func tapHeader() {
        guard Date().timeIntervalSince(PatStore.shared.longPressedAt) > 0.8 else { return }
        openHeader()
    }

    var body: some View {
        ZStack(alignment: .top) {
            floatingHooks
            // 1129 #6382 打电话先确认：单独挂在一个零尺寸视图上，不往主链上加修饰（主链太长编译器会算不动）
            Color.clear.frame(width: 0, height: 0)
                .alert("给\(UserDefaults.standard.string(forKey: "assistantName") ?? "陈璟")打电话？", isPresented: $confirmCall) {
                    Button("取消", role: .cancel) {}
                    Button("语音通话") { if activeCall == nil { activeCall = .outgoing } }
                    // 1202 #6721 视频通话：同一个通话页，接通后先问开不开镜头（照 callhome-video 01 章）
                    Button("视频通话") {
                        guard activeCall == nil else { return }
                        CallHub.shared.nextIsVideo = true
                        activeCall = .outgoing
                    }
                }
                // 1129 糖玻璃：电话、音乐按钮在聊天页底栏，按了递到这里（拨号照旧先确认）
                .onReceive(NotificationCenter.default.publisher(for: .alcoveSugarCall)) { _ in confirmCall = true }
                .onReceive(NotificationCenter.default.publisher(for: .alcoveSugarMusic)) { _ in presentHouse(.music) }
            ChatView(
                thinkingEnabled: $thinkingEnabled,
                thinkingKnown: thinkingKnown,
                switchingThinking: switchingThinking,
                onToggleThinking: toggleThinking,
                messagesTopBar: theme.isMessages ? { AnyView(messagesTopBar) } : nil
            )
                .blur(radius: showHouseDrawer ? 5.0 : 0)
                .animation(.easeOut(duration: 0.22), value: showHouseDrawer)
            // 信息主题的顶栏挂在 ChatView 的 safeAreaBar 里（系统才给它画顶部渐进模糊），这里不再叠一份
            if !theme.isMessages {
                topBar
                    .blur(radius: showHouseDrawer ? 5.0 : 0)
                    .animation(.easeOut(duration: 0.22), value: showHouseDrawer)
            }
            // 1016 贴纸打码：盖在聊天页和顶栏上面（落在顶栏上的贴纸钉住不动）；开了别的房间 / 抽屉就先藏起来，回来还在
            if stickerMask.active && !showTerminal && !showRoundtable && !showGroup && !showHouseDrawer && housePage == nil {
                StickerMaskLayer(topBarHeight: theme.isTreehouse ? 84 : (theme.isKakao ? 44 : (theme.isMessages ? 52 : 60)))
                    .zIndex(7)
            }
            // 1210 聊天页小屏幕（Cjing's computer）：单独一个孩子、类型擦平，不往聊天页那串上叠层
            AnyView(BrowserCardHost(hidden: showTerminal || showRoundtable || showGroup || showHouseDrawer || housePage != nil))
                .zIndex(8)
            // 1006 她要的：一起听开着且在放歌 → 陈璟名字下面一条玻璃胶囊（原来的白瓷大卡撤了）。
            // 72 = 信息顶栏头像 45 + 名字胶囊 32 − 叠 15，再空 10；Kakao / 旧顶栏只有一行，往上提
            if listenMusic.nowPlaying != nil && listenMusic.togetherOn && !listenMinimized
                && !showTerminal && !showRoundtable && !showGroup && !showHouseDrawer {
                ListenCapsule(
                    model: listenMusic, dark: theme.isDark,
                    off: { withAnimation(.easeOut(duration: 0.22)) { listenMusic.togetherOn = false } },
                    openPlayer: { showChatPlayer = true },
                    minimize: { withAnimation(.easeOut(duration: 0.22)) { listenMinimized = true } })
                    .padding(.horizontal, 24)
                    .padding(.top, theme.isTreehouse ? 86 : (theme.isMessages && !theme.isKakao ? 72 : 50))
                    .frame(maxWidth: .infinity, alignment: .top)
                    .zIndex(6)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            PatSheetHost().zIndex(15)
            if showTerminal {
                ZStack {
                    Color(red: 0.1, green: 0.1, blue: 0.12).ignoresSafeArea()
                    // 1125 #6040 通道拨到 pi 时 pi 就跑在 main 里，终端照旧看 main
                    TerminalView(onDismiss: {
                        withAnimation(.easeOut(duration: 0.15)) { showTerminal = false }
                    })
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .zIndex(20)
            }
            if showRoundtable {
                RoundtableView(onDismiss: {
                    markRoundtableRead()
                    withAnimation(.easeOut(duration: 0.15)) { showRoundtable = false }
                })
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .zIndex(21)
            }
            if showGroup {
                GroupChatView(room: groupRoom, onDismiss: {
                    withAnimation(.easeOut(duration: 0.15)) { showGroup = false }
                })
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .zIndex(21)
            }
            if showHouseDrawer {
                Color.black.opacity(theme.isDark ? 0.045 : 0.025)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(.easeOut(duration: 0.22)) { showHouseDrawer = false } }
                    .transition(.opacity)
                    .zIndex(18)
                GeometryReader { drawerGeo in
                    let drawerWidth = drawerGeo.size.width * 0.80
                    HStack(spacing: 0) {
                        Color.clear
                            .frame(width: drawerGeo.size.width - drawerWidth)
                        NativeHouseDrawer(
                            drawerWidth: drawerWidth,
                            onClose: { withAnimation(.easeOut(duration: 0.22)) { showHouseDrawer = false } },
                            select: openFromDrawer,
                            roundtableUnread: roundtableUnread
                        )
                        .frame(width: drawerWidth, height: drawerGeo.size.height)
                    }
                    .contentShape(Rectangle())
                    .simultaneousGesture(
                        SpatialTapGesture().onEnded { value in
                            guard value.location.x < drawerGeo.size.width - drawerWidth else { return }
                            withAnimation(.easeOut(duration: 0.22)) { showHouseDrawer = false }
                        }
                    )
                }
                .ignoresSafeArea(.container, edges: .all)
                .transition(.move(edge: .trailing))
                .zIndex(19)
            }
            if showSplash {
                SplashView(onEnter: {
                    withAnimation(.easeOut(duration: 0.6)) { showSplash = false }
                })
                    .transition(.opacity)
                    .zIndex(90)
            }
            RemoteScreenSharePrompt()
                .zIndex(100)
        }
        .blur(radius: housePage == nil || theme.isPaper ? 0 : 2.2)
        .animation(.easeOut(duration: 0.20), value: housePage != nil)
        .onAppear {
            // 0925 她定的：玻璃主题和「你们两个」那个 App 图标都删了。还停在玻璃主题的换成信息主题（深浅照全屋开关），
            // 还用着那个图标的换回默认图标
            if AlcoveAppearance.family(of: themeName) == "glass" {
                themeName = AlcoveAppearance.themeName(family: "imessage", dark: AlcoveAppearance.isDark)
            }
            if UIApplication.shared.supportsAlternateIcons, UIApplication.shared.alternateIconName != nil {
                UIApplication.shared.setAlternateIconName(nil) { _ in }
            }
            prewarmPanelTexture()
            // 0829 原生来电与推送：要通知权限、把前台横幅代理挂上
            AlcoveNotify.shared.setup()
            Task { await refreshThinkingState() }
            // 0821 她要的图片缓存：开门就把最近三天的图悄悄存进手机
            Task.detached(priority: .utility) { await ImageDiskCache.shared.prewarmRecent(days: 3) }
            restoreLiveActivityIfEnabled()
            // 雾玻璃开屏一直停留；只有右下角 Enter 才进入聊天。
        }
        .task {
            while !Task.isCancelled {
                await refreshRoundtableUnread()
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
        }
        .task {
            // 0828 心跳降频：这个循环只驱动「他睡着没」的小图标，3s 一问烫手机；
            // 30s 足够——回前台（scenePhase）立刻补刷，消息气泡的沉睡标记走 send 的返回值，不靠它。
            while !Task.isCancelled {
                await refreshSleepState()
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
        .onChange(of: themeName) { _ in prewarmPanelTexture() }
        .preferredColorScheme(windowDark ? .dark : .light) // 跟全屋黑白开关走，不跟系统、不看主题（0928）
        // 0928 她报深色主题下相册白底白字：这个 app 的窗口是 AppDelegate 自己搭的，上面那句只管到根页面，
        // 弹出来的 sheet / fullScreenCover 认的是窗口的深浅＝手机系统的，systemBackground 这些系统色全跟手机走。
        // 在窗口上直接钉死，所有弹出页的系统色就都跟 App 主题了。
        // 0928 晚：Kakao 的 named() 恒报白天，上面那句钉成了白天、黑夜开关不认 → 相册白底白字。Kakao 下认全屋开关
        .onAppear {
            AlcoveAppearance.syncWithSystem()   // 1207 #7100 跟随系统：先对一下再钉窗口
            AlcoveAppearance.watchSystem()      // 1207 #7101 手机一切深浅马上跟
            Self.applyWindowStyle(dark: windowDark)
            Self.clearIconBadge()
        }
        .onChange(of: windowDark) { dark in Self.applyWindowStyle(dark: dark) }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                AlcoveAppearance.syncWithSystem()   // 1207 #7100 跟随系统
                Self.clearIconBadge()
                SensorReporter.shared.appActive()
                Task { await refreshThinkingState() }
                Task { await refreshSleepState() }
                // iOS 杀掉后台进程后，重新进入 Alcove 就把灵动岛恢复到
                // 当前状态，不必再去设置页手动关开一次。
                restoreLiveActivityIfEnabled()
                // 0829 回前台：不用无声音频吊着了
                KeepAlive.shared.stop()
                AlcoveNotify.shared.chatVisible = (housePage == nil)
            }
            else {
                AlcoveLiveActivityController.report("background", ["phase": "\(phase)"])   // 0922 灵动岛日志
                Task { await AlcoveLiveActivityController.settle() }   // 1203 #6798 锁屏别卡在“正在思考…”
                SensorReporter.shared.appBackground()
                AlcoveNotify.shared.chatVisible = false
                // 0829 锁屏保活：进后台瞬间起无声音频，轮询不断，来电和横幅照收
                // 0911 通话中不起：它会把声音会话改成 .playback（只放不录），锁屏打着电话就录不进声、
                // 扬声器也被冲回去。通话自己的录放已经把 App 吊着了，用不着它。
                if phase == .background && !AlcoveNotify.shared.inCall { KeepAlive.shared.start() }
            }
        }
        .onChange(of: housePage) { page in
            AlcoveNotify.shared.chatVisible = (page == nil)
            if page == nil {
                // 0904 她报的：工作室里键盘开着关页，主聊天列表被顶上去半屏不回落。
                // 先把还挂着的键盘收掉，再让主聊天列表无动画回到底（ChatView 收这个通知）。
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                to: nil, from: nil, for: nil)
                NotificationCenter.default.post(name: .alcoveHouseClosed, object: nil)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .alcoveCallAnswered)) { _ in
            housePage = nil
            activeCall = .incoming   // CallKit 接听 → 进通话页
        }
        .onReceive(NotificationCenter.default.publisher(for: .alcoveNotificationTapped)) { _ in
            housePage = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .alcoveDialRequested)) { _ in
            housePage = nil
            if activeCall == nil { activeCall = .outgoing }
        }
        // 0902 通话可缩小：页收起（activeCall=nil）通话不断，CallHub 浮出胶囊；点胶囊再展开。
        // 其余的 onChange/onReceive 挂在 floatingHooks 那个零尺寸视图上——这条链已经长到
        // 编译器算不动了（0902 第一次构建就报「无法在合理时间内进行类型校验」）。
        .fullScreenCover(item: $activeCall, onDismiss: { CallHub.shared.pageHidden() }, content: callPage)
        .onReceive(NotificationCenter.default.publisher(for: .alcoveShowPermissions)) { _ in
            housePage = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { showPermissions = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .alcoveJumpToMessage)) { _ in
            housePage = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .alcoveRequestJumpToMessage)) { note in
            guard let ts = note.object as? String, !ts.isEmpty else { return }
            housePage = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.48) {
                NotificationCenter.default.post(name: .alcoveJumpToMessage, object: ts)
            }
        }
        .sheet(isPresented: $showPermissions) {
            PermissionsView()
        }
        .sheet(isPresented: $showChatPlayer) {
            MusicPlayerSheet(model: listenMusic)
                .presentationDetents([.fraction(0.75)])
                .presentationDragIndicator(.visible)
                .presentationBackground(.ultraThinMaterial)
        }
        .sheet(isPresented: $showChatInsight) {
            if let song = listenMusic.nowPlaying {
                SongInsightSheet(song: song)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
        }
        .fullScreenCover(item: $housePage) { target in
            if target == .album {
                NativeAlbumView()
            } else {
                NativeHouseSheet(
                    initial: target,
                    preparedTexture: preparedPanelTexture,
                    preparedTextureName: preparedPanelTextureName,
                    showTerminal: { showTerminal = true },
                    showRoundtable: { markRoundtableRead(); showRoundtable = true },
                    roundtableUnread: roundtableUnread
                )
            }
        }
        .sheet(isPresented: $showApiContext) { ApiContextPanel() }
        .tint(Color(red: 0.86, green: 0.44, blue: 0.57))
    }

    private func restoreLiveActivityIfEnabled() {
        guard liveActivityEnabled else { return }
        Task {
            // 首次回前台时 ActivityKit 偶尔仍在恢复旧活动列表。短间隔复查两次，
            // 没有活动就重建，有活动则只刷新，不会生成重复灵动岛。
            for delay in [0.0, 0.7, 2.0] {
                if delay > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                }
                guard liveActivityEnabled else { return }
                await AlcoveLiveActivityController.ensureRunning()
            }
        }
    }

    private func refreshRoundtableUnread() async {
        guard let obj = try? await AlcoveAPI.getRaw("/api/roundtable/poll") else { return }
        let records = obj["records"] as? [[String: Any]] ?? []
        let newest = records.compactMap { $0["id"] as? Int }.max() ?? 0
        latestRoundtableID = newest
        if !roundtableReadInitialized {
            roundtableLastReadID = newest
            roundtableReadInitialized = true
            roundtableUnread = 0
            return
        }
        if showRoundtable {
            roundtableLastReadID = newest
            roundtableUnread = 0
        } else {
            roundtableUnread = records.reduce(into: 0) { count, record in
                guard let id = record["id"] as? Int, id > roundtableLastReadID else { return }
                count += 1
            }
        }
    }

    private func markRoundtableRead() {
        roundtableLastReadID = max(roundtableLastReadID, latestRoundtableID)
        roundtableUnread = 0
    }

    // 左头像｜中间留空｜右侧三枚按钮共用一块清透玻璃胶囊
    private func openHeader() {
        if chatRoom == "api" { showApiContext = true } else { showTerminal = true }
    }

    @ViewBuilder private var topBar: some View {
        if theme.isMessages { messagesTopBar } else { legacyTopBar }
    }

    @ViewBuilder private var messagesTopBar: some View {
        if theme.isSugar { sugarTopBar } else if theme.isTreehouse { treehouseTopBar } else { messagesTopBarCore }
    }

    /// 1129 糖玻璃顶栏（她 #6369 定的）：左边小房子亮面圆按钮＝房间（不写字）｜他的头像＋名字＋模型（💤）｜
    /// 右边粉心＋心跳数（没有框）、「菜单」亮面胶囊。药盒、电话、音乐挪到底栏那排；下面一根粉白条纹的上下文进度条，落在玻璃卡里。
    /// 高度跟树屋一样 84（聊天页、贴纸层、听歌胶囊那几处都按 84 对齐）
    private var sugarTopBar: some View {
        let gloss = SugarPalette.gloss(theme)
        return VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 9) {
                Button {
                    NotificationCenter.default.post(name: .alcoveOpenRoomPicker, object: nil)
                } label: {
                    SugarRoundLabel(systemName: "house.fill", gloss: gloss)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("选择房间")
                HStack(alignment: .center, spacing: 8) {
                    Group {
                        if let img = avatarImage {
                            Image(uiImage: img).resizable().scaledToFill()
                        } else {
                            Circle().fill(Color.white)
                                .overlay(Image(systemName: "sparkle").font(.system(size: 13)).foregroundColor(SugarPalette.heart))
                        }
                    }
                    .frame(width: 36, height: 36)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(SugarPalette.avatarRing.ring, lineWidth: 2))
                    .overlay(Circle().stroke(SugarPalette.avatarRing.line, lineWidth: 1).padding(-0.5))
                    .shadow(color: SugarPalette.avatarRing.shadow, radius: 2, x: 0, y: 2)
                    .patWiggle()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(UserDefaults.standard.string(forKey: "assistantName") ?? "陈璟")
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                            .tracking(0.5)
                            .foregroundColor(SugarPalette.name)
                            .lineLimit(1)
                        SugarModelLabel(asleep: assistantAsleep)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { sendPat() }
                .onTapGesture { tapHeader() }
                .onLongPressGesture(minimumDuration: 0.45) { longPressPat() }
                Spacer(minLength: 8)
                SugarHeartBadge()
                Button { presentHouse(.sidebar) } label: {
                    SugarPillLabel(text: "菜单", systemName: "line.3.horizontal", gloss: gloss)
                }
                .buttonStyle(.plain)
                .padding(.leading, 6)
            }
            .padding(.horizontal, 14)
            .frame(height: 56)
            TreehouseContextLine(room: chatRoom, sugar: true)
                .padding(.horizontal, 28)
                .padding(.top, 12)
        }
        .frame(height: 84, alignment: .top)
        // 1129 #6451/#6457 她：「顶栏往上移，空隙有点多」——整条（连上下文条）往上 14，玻璃卡上沿跟着（ChatView.sugarCardTop 58 → 44）
        .offset(y: -14)
    }

    /// 1009 树屋顶栏，照她成品：‹ ｜头像（36，奶白底）＋名字（宋体、字距拉开）＋模型（斜体灰）｜右边「● 心率」、电话、菜单，
    /// 都不垫玻璃，字外面一圈雾白的光晕压住壁纸；下面一整根上下文进度线。
    /// ‹ 开房间（原来左上角那扇门），点头像名字跟原来一样进终端 / 双击拍一拍
    private var treehouseTopBar: some View {
        let ink = TreehouseInk.ink
        return VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 0) {
                Button {
                    NotificationCenter.default.post(name: .alcoveOpenRoomPicker, object: nil)
                } label: {
                    // 1010 #3588–3601 她：门就用 ༒ 这个字本身（手机自己的字体画），跟头像差不多高
                    Text("༒").font(.system(size: 15))
                        .offset(x: -2)   // 她图里门的中心离屏幕左边 28，44 宽的框居中是 30
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("选择房间")
                HStack(alignment: .center, spacing: 10) {
                    ZStack(alignment: .topTrailing) {
                        Group {
                            if let img = avatarImage {
                                Image(uiImage: img).resizable().scaledToFill()
                            } else {
                                Circle().fill(TreehouseInk.night ? TreehouseInk.white : Color(red: 0xF3/255, green: 0xF0/255, blue: 0xEA/255))
                                    .overlay(Image(systemName: "sparkle").font(.system(size: 13))
                                        .foregroundColor(TreehouseInk.blue))
                            }
                        }
                        .frame(width: 36, height: 36)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(ink.opacity(0.06), lineWidth: 1))
                        .shadow(color: ink.opacity(0.18), radius: 5, x: 0, y: 4)
                        .patWiggle()
                        if assistantAsleep {
                            Text("💤").font(.system(size: 11)).offset(x: 5, y: -4)
                        }
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        // 1011 她：「聊天页顶栏就是换中文字体就变的巨大」——Pinyon 没有中文，汉字退回系统字还按 24 画；
                        // 英文照旧手写，汉字单独缩到跟手写体看着一样高
                        scriptNameText(UserDefaults.standard.string(forKey: "assistantName") ?? "陈璟",
                                       font: "PinyonScript-Regular", size: 24, cjkSize: 15)
                            .tracking(0)
                            .lineLimit(1)
                        TreehouseModelLabel()
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { sendPat() }
                .onTapGesture { tapHeader() }
                .onLongPressGesture(minimumDuration: 0.45) { longPressPat() }
                Spacer(minLength: 8)
                // 1010 她那张图：心率数字、电话、音符、菜单之间净空 16–18，菜单离屏幕右边 17。
                // 电话 / 音符 / 菜单的框左右各多 6 给手指点，所以间距 18 → 5（心率数字跟电话之间补回去）
                HStack(alignment: .center, spacing: 5) {
                    TreehousePillButton()   // 1116 #5428 她：药盒入口放顶栏心跳左边
                    TreehouseBpmBadge(icon: treehouseIcon(TreehousePulseIcon(), TreehousePulseIcon.size))
                    Button { confirmCall = true } label: {
                        treehouseIcon(TreehousePhoneIcon(), TreehousePhoneIcon.size)
                            .frame(width: TreehousePhoneIcon.size.width + 12, height: 44).contentShape(Rectangle())
                    }
                    if listenMusic.nowPlaying != nil {
                        Button { presentHouse(.music) } label: {
                            treehouseIcon(TreehouseNoteIcon(), TreehouseNoteIcon.size)
                                .frame(width: TreehouseNoteIcon.size.width + 12, height: 44).contentShape(Rectangle())
                        }
                        .transition(.opacity.combined(with: .scale(scale: 0.7)))
                    }
                    Button { presentHouse(.sidebar) } label: {
                        treehouseIcon(TreehouseMenuIcon(), TreehouseMenuIcon.size)
                            .frame(width: TreehouseMenuIcon.size.width + 12, height: 44).contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
                .animation(.easeInOut(duration: 0.2), value: listenMusic.nowPlaying != nil)
            }
            .foregroundColor(ink)
            .modifier(TreehouseTopGlow(night: TreehouseInk.night))
            .padding(.leading, 8).padding(.trailing, 11)   // 菜单框右边多的 6 算进去，线离屏幕右边 17
            TreehouseContextLine(room: chatRoom)
                .padding(.horizontal, 16)
                .padding(.top, 14)   // 1009 晚 她：「进度条往上一丢丢」22 → 14
                .overlay(alignment: .bottom) {
                    TreehousePillHint().offset(y: 18)   // 1116 装了药：线下面一行淡字「两颗药 · 跟你下一句走」
                }
        }
        .frame(height: 84, alignment: .top)
        // 1009 晚 她拿 Kakao 真机截图问「kakao 的上面就是完全不透的呀？」——是的，Kakao 顶栏整块实心，
        // 消息滑上去直接被盖住。树屋原来只有字外面一圈雾白光晕，壁纸一杂气泡就糊在名字上。
        // 改成同一套：从屏幕最顶（含状态栏）到进度线下沿整块纸白不透，再往下 22 渐隐到 0。
        // 1010 她：「我换壁纸之后 顶栏颜色对不上为什么」——原来这块铺的是写死的 TreehouseInk.fog（原壁纸的灰白），
        // 换了壁纸就成了一条色带。改成把聊天页那张壁纸（同一个 ChatWallpaperStore，含她换的图、模糊）原样再铺一层，
        // 跟下面严丝合缝；照旧不透明盖住滑上来的气泡，下沿照旧渐隐。
        .background(alignment: .top) {
            TreehouseTopWall()
                .frame(height: 150)          // 84 实心 + 66 渐隐（1010 她：原来 22 太短，像硬切）
                .ignoresSafeArea(edges: .top)
                .allowsHitTesting(false)
        }
    }

    /// 树屋顶栏照她图描的线图标：按图里的原尺寸画，颜色跟顶栏墨色走
    private func treehouseIcon<S: Shape>(_ shape: S, _ size: CGSize, lineWidth: CGFloat = 1) -> some View {
        shape.stroke(style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            .frame(width: size.width, height: size.height)
    }

    // 0822 她要的 iMessage 同款顶栏：大头像居中（点了照样进终端页），名字在下；
    // 左上角不放东西，右上角还是那三个胶囊。
    private var messagesTopBarCore: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 4) {
                if theme.isKakao {
                    // 0924 Kakao 聊天室顶栏：中间只有名字，没有大头像
                    kakaoTitle
                } else {
                ZStack(alignment: .topTrailing) {
                    Group {
                        if let img = avatarImage {
                            Image(uiImage: img).resizable().scaledToFill()
                        } else {
                            Circle().fill(theme.bubbleAI)
                                .overlay(Text("R").font(.system(size: 18, design: .serif)).foregroundColor(textDim))
                        }
                    }
                    // 1006 她要的：照一起听胶囊那张效果图——头像带一圈白边，名字装进同一种不染色玻璃胶囊、压在头像下沿，
                    // 整体比效果图小 20%（头像 56→45、名字胶囊 40→32）；1008 她「头像放大一丢丢 名字框缩小一丢丢」：头像 45→50、胶囊 32→29
                    .frame(width: 50, height: 50)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(.white.opacity(0.8), lineWidth: 1.6))
                    .patWiggle()
                    if assistantAsleep {
                        Text("💤").font(.system(size: 13)).offset(x: 5, y: -3)
                    }
                }
                HStack(spacing: 5) {
                    Text(UserDefaults.standard.string(forKey: "assistantName") ?? "陈璟")
                        .font(topBarNameFont(13.5, .semibold))
                    Image(systemName: "chevron.right").font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(textDim)
                }
                .foregroundColor(theme.text)
                .padding(.horizontal, 11)
                .frame(height: 29)
                .modifier(InteractiveTopBarGlassModifier(
                    fallbackTint: theme.capsuleTint,
                    fallbackBorder: glassStroke
                ))
                .padding(.top, -19)   // 外面 VStack 有 4 的间距，净叠 15
                if chatRoom == "api" { ApiContextHeaderBar(textColor: theme.text) }
                }
            }
            // 双击先声明才抢得到，单击照旧进终端页
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { sendPat() }
            .onTapGesture { tapHeader() }
            .onLongPressGesture(minimumDuration: 0.45) { longPressPat() }
            .frame(maxWidth: .infinity)
            HStack {
                // 0919 她要的：左上角一颗跟右边同款的玻璃胶囊，一扇门，点开挑房间（tmux / SDK / API）
                HStack(alignment: .center, spacing: 0) {
                    topBarControl("door.left.hand.open", size: 15) {
                        NotificationCenter.default.post(name: .alcoveOpenRoomPicker, object: nil)
                    }
                }
                .padding(.horizontal, 2)
                .frame(height: 40)
                .modifier(InteractiveTopBarGlassModifier(
                    fallbackTint: theme.capsuleTint,
                    fallbackBorder: glassStroke
                ))
                .shadow(color: .black.opacity(0.05), radius: 14, x: 0, y: 2)
                Spacer(minLength: 0)
                HStack(alignment: .center, spacing: 0) {
                    // 0917 她要的「按钮少一点」：搜索、听歌的入口搬到侧边栏 Alcove 右边；
                    // 音符只在正在放歌时冒出来（放起来之后切歌还是一下到位），歌停了就缩回去。
                    topBarControl("phone", size: 14) { confirmCall = true }
                    if listenMusic.nowPlaying != nil {
                        topBarControl("music.note", size: 14) { presentHouse(.music) }
                            .transition(.opacity.combined(with: .scale(scale: 0.7)))
                    }
                    topBarControl("line.3.horizontal", size: 15) { presentHouse(.sidebar) }
                }
                .padding(.horizontal, 2)
                .frame(height: 40)
                .animation(.easeInOut(duration: 0.2), value: listenMusic.nowPlaying != nil)
                .modifier(InteractiveTopBarGlassModifier(
                    fallbackTint: theme.capsuleTint,
                    fallbackBorder: glassStroke
                ))
                .shadow(color: .black.opacity(0.05), radius: 14, x: 0, y: 2)
            }
            .padding(.leading, 12)
            .padding(.trailing, 12)
        }
        .frame(height: (theme.isKakao ? 44 : 84) + (chatRoom == "api" ? 14 : 0))   // 0924 Kakao 顶栏矮一截，贴灵动岛下面；API 房间多一根上下文条
    }

    private var kakaoTitle: some View {
        VStack(spacing: 3) {
            HStack(spacing: 4) {
                Text(UserDefaults.standard.string(forKey: "assistantName") ?? "陈璟")
                    .font(topBarNameFont(CGFloat(chatFontSize), .semibold))   // 0924 晚她要的：跟正文字号走（原来写死 16）
                if assistantAsleep { Text("💤").font(.system(size: 13)) }
            }
            // 0926 任务#2959：API 房间名字下面一根上下文进度条
            if chatRoom == "api" { ApiContextHeaderBar(textColor: theme.text) }
        }
        .foregroundColor(theme.text)
        // 0925 她报「要点好几次」：名字就两个字，能点的只有字那么宽。框放宽，字还在正中，看着不变
        .frame(minWidth: 150, minHeight: 44)
    }

    /// 0924 晚她要的：顶栏上他的名字跟设置里选的全局字体走；选的是「系统」就还是原来的系统字粗细
    private func topBarNameFont(_ size: CGFloat, _ weight: Font.Weight) -> Font {
        kakaoPacks.fontName.map { Font.custom($0, fixedSize: size) } ?? .system(size: size, weight: weight)
    }

    private var legacyTopBar: some View {
        HStack(alignment: .center, spacing: 0) {
                ZStack(alignment: .topTrailing) {
                    glassCircle(size: 40) {
                        if let img = avatarImage {
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 40, height: 40)
                                .clipShape(Circle())
                        } else {
                            Text("R")
                                .font(.system(size: 14, design: .serif))
                                .foregroundColor(textDim)
                        }
                    }
                    .patWiggle()
                    if assistantAsleep {
                        Text("💤")
                            .font(.system(size: 15))
                            .offset(x: 7, y: -5)
                            .transition(.scale.combined(with: .opacity))
                            .accessibilityLabel("陈璟正在睡觉")
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { sendPat() }
                .onTapGesture { tapHeader() }
                .onLongPressGesture(minimumDuration: 0.45) { longPressPat() }
                .frame(width: 44, height: 44)

                // 0919 同上：门，挑房间
                HStack(alignment: .center, spacing: 0) {
                    topBarControl("door.left.hand.open", size: 15) {
                        NotificationCenter.default.post(name: .alcoveOpenRoomPicker, object: nil)
                    }
                }
                .padding(.horizontal, 2)
                .frame(height: 40)
                .modifier(InteractiveTopBarGlassModifier(
                    fallbackTint: theme.capsuleTint,
                    fallbackBorder: glassStroke
                ))
                .shadow(color: .black.opacity(0.05), radius: 14, x: 0, y: 2)
                .padding(.leading, 8)

                Spacer(minLength: 0)

                HStack(alignment: .center, spacing: 0) {
                    topBarControl("phone", size: 14) {
                        confirmCall = true
                    }
                    if listenMusic.nowPlaying != nil {   // 0917 同上：放歌时才冒出来
                        topBarControl("music.note", size: 14) {
                            presentHouse(.music)
                        }
                        .transition(.opacity.combined(with: .scale(scale: 0.7)))
                    }
                    topBarControl("line.3.horizontal", size: 15) {
                        presentHouse(.sidebar)
                    }
                }
                .padding(.horizontal, 2)
                .frame(height: 40)
                .animation(.easeInOut(duration: 0.2), value: listenMusic.nowPlaying != nil)
                .modifier(InteractiveTopBarGlassModifier(
                    fallbackTint: theme.capsuleTint,
                    fallbackBorder: glassStroke
                ))
                .shadow(color: .black.opacity(0.05), radius: 14, x: 0, y: 2)
                .frame(height: 44)
        }
        .frame(height: 44)
        .padding(.leading, 15)
        .padding(.trailing, 12)
    }

    private func refreshThinkingState() async {
        if let screen = try? await AlcoveAPI.terminalCapture(lines: 12),
           let enabled = thinkingState(in: screen) {
            thinkingEnabled = enabled
            thinkingKnown = true
        }
    }

    @MainActor private func refreshSleepState() async {
        guard let value = try? await NativeHouseAPI.object("/api/sleep/status") else { return }
        let asleep = value.string("state") == "asleep"
        if asleep != assistantAsleep {
            withAnimation(.easeInOut(duration: 0.2)) { assistantAsleep = asleep }
        }
    }

    private func thinkingState(in screen: String) -> Bool? {
        if screen.contains("thinking:on") { return true }
        if screen.contains("thinking:off") { return false }
        return nil
    }

    private func callPage(_ kind: CallKind) -> some View {
        CallView(kind: kind, onMinimize: { activeCall = nil },
                 session: CallHub.shared.session(for: kind))
    }

    /// 0902 通话胶囊 + 小唱片的联动都挂在这个看不见的零尺寸视图上，
    /// 不往 body 那条主链上再加修饰符（加一条编译器就多算一倍）。
    private var floatingHooks: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .onAppear { syncListenPill() }
            .onChange(of: listenMusic.nowPlaying?.id) { _ in syncListenPill() }
            .onChange(of: listenMusic.togetherOn) { on in
                if on { listenMinimized = false }   // 新开一起听：大卡展开
                syncListenPill()
            }
            .onChange(of: listenMinimized) { _ in syncListenPill() }
            .onChange(of: housePage) { _ in syncListenPill() }
            .onChange(of: showTerminal) { _ in syncListenPill() }
            .onChange(of: showRoundtable) { _ in syncListenPill() }
            // 0929 聊天小卡的跳转按钮：檐下 / 不忘（挂这儿不挂主链，主链编译器算不动）
            .onReceive(NotificationCenter.default.publisher(for: .alcoveOpenHouse)) { note in
                if let raw = note.object as? String, let target = HouseDestination(rawValue: raw) {
                    PendingHouseOpen.target = nil
                    presentHouse(target)
                }
            }
            // 1014 点工作室推送冷启动：通知发出时这里还没挂上，起来后补开
            .onAppear { openPendingHouse() }
            .onChange(of: scenePhase) { phase in if phase == .active { openPendingHouse() } }
            .onReceive(NotificationCenter.default.publisher(for: .alcoveListenRestore)) { _ in
                withAnimation(.easeOut(duration: 0.22)) { listenMinimized = false }
            }
            .onReceive(NotificationCenter.default.publisher(for: .alcoveCallRestore)) { _ in
                guard CallHub.shared.session != nil, activeCall == nil else { return }
                activeCall = CallHub.shared.kind
            }
            .onReceive(NotificationCenter.default.publisher(for: .alcoveCallEnded)) { _ in
                activeCall = nil
            }
    }

    /// 0902 小唱片的显示规则：歌在放 && （没开一起听 || 大卡缩小了）
    private func syncListenPill() {
        let show = listenMusic.nowPlaying != nil && (!listenMusic.togetherOn || listenMinimized)
        if show {
            // 只有主聊天页露着（没盖工作室/共读室那些整页）时，点唱片才把大卡叫回来；
            // 否则播放器从最上面那页弹，不顶掉正在看的页
            let canRestore = housePage == nil && !showTerminal && !showRoundtable
            FloatingOverlay.shared.show(id: "listen", defaultY: 230) {
                ListenRecordPill(model: listenMusic, canRestoreCard: canRestore)
            }
        } else {
            FloatingOverlay.shared.hide(id: "listen")
        }
    }

    private func toggleThinking() {
        guard thinkingKnown, !switchingThinking else { return }
        switchingThinking = true
        let oldValue = thinkingEnabled
        Task {
            defer { switchingThinking = false }
            guard let live = try? await AlcoveAPI.liveStream(), !live.active,
                  let screen = try? await AlcoveAPI.terminalCapture() else { return }
            let tail = screen.components(separatedBy: .newlines).suffix(12).joined(separator: "\n")
            guard tail.contains("❯") && !tail.localizedCaseInsensitiveContains("esc to interrupt") else { return }
            do {
                try await AlcoveAPI.terminalSendKey("M-t")
                try? await Task.sleep(nanoseconds: 350_000_000)
                // The picker focuses the current value: Enabled is row one,
                // Disabled row two. Move once toward the requested value.
                try await AlcoveAPI.terminalSendKey(oldValue ? "Down" : "Up")
                try await AlcoveAPI.terminalSendKey("Enter")
                // Mid-conversation changes add a second confirmation screen.
                // Wait for it instead of assuming the terminal renders instantly.
                for _ in 0..<6 {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    if let confirm = try? await AlcoveAPI.terminalCapture(lines: 20),
                       confirm.contains("Do you want to proceed?") {
                        try await AlcoveAPI.terminalSendKey("Enter")
                        break
                    }
                }
            } catch { return }
            for _ in 0..<12 {
                try? await Task.sleep(nanoseconds: 600_000_000)
                if let screen = try? await AlcoveAPI.terminalCapture(lines: 12),
                   let current = thinkingState(in: screen), current != oldValue {
                    thinkingEnabled = current
                    return
                }
            }
        }
    }

    private func topBarControl(
        _ systemName: String,
        size: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size, weight: .light))
                .foregroundColor(textDim)
                .frame(width: 36, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func openFromDrawer(_ target: HouseDestination) {
        switch target {
        case .chat:
            withAnimation(.easeOut(duration: 0.2)) { showHouseDrawer = false }
        case .terminal: showTerminal = true
        case .roundtable: markRoundtableRead(); showRoundtable = true
        case .group: groupRoom = .home; withAnimation(.easeOut(duration: 0.2)) { showGroup = true }
        case .nursery: groupRoom = .xixi; withAnimation(.easeOut(duration: 0.2)) { showGroup = true }
        default:
            presentHouse(target)
        }
    }

    private func openPendingHouse() {
        guard let raw = PendingHouseOpen.target, let target = HouseDestination(rawValue: raw) else { return }
        PendingHouseOpen.target = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { presentHouse(target) }
    }

    private func presentHouse(_ target: HouseDestination) {
        if target == .sidebar {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) { showHouseDrawer = true }
            return
        }
        if target == .group || target == .nursery {   // 1126 群聊全屏，不进面板；1229 晞晞那页同一个壳
            groupRoom = target == .nursery ? .xixi : .home
            withAnimation(.easeOut(duration: 0.2)) { showGroup = true }
            return
        }
        let asset = AlcoveTheme.panelNamed(themeName).panelTextureAsset

        if preparedPanelTextureName == asset, preparedPanelTexture != nil {
            housePage = target
            return
        }

        preparePanelTexture(named: asset) { image in
            guard AlcoveTheme.panelNamed(themeName).panelTextureAsset == asset else { return }
            preparedPanelTexture = image
            preparedPanelTextureName = asset
            housePage = target
        }
    }

    private func prewarmPanelTexture() {
        let asset = AlcoveTheme.panelNamed(themeName).panelTextureAsset
        guard preparedPanelTextureName != asset || preparedPanelTexture == nil else { return }

        preparePanelTexture(named: asset) { image in
            guard AlcoveTheme.panelNamed(themeName).panelTextureAsset == asset else { return }
            preparedPanelTexture = image
            preparedPanelTextureName = asset
        }
    }

    private func preparePanelTexture(
        named asset: String,
        completion: @escaping (UIImage?) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            let prepared = UIImage(named: asset)?.preparingForDisplay()
            DispatchQueue.main.async {
                completion(prepared)
            }
        }
    }

    private func glassCircle<Content: View>(size: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        ZStack { content() }
            .frame(width: size, height: size)
            .background(.ultraThinMaterial, in: Circle())
            .background(theme.glassTint, in: Circle())
            .overlay(Circle().stroke(glassStroke, lineWidth: 1))
            .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
            .contentShape(Circle())
    }
}

private struct InteractiveTopBarGlassModifier: ViewModifier {
    let fallbackTint: Color
    let fallbackBorder: Color

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = Capsule()
        if #available(iOS 26.0, *) {
            // 0917 她要的：跟打字框同一种原生玻璃。以前多染了一层 tint，深色下糊成一块黑；
            // 打字框是不染色的 .regular.interactive()，这里对齐。
            content
                .glassEffect(.regular.interactive(), in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .background(fallbackTint, in: shape)
                .overlay(shape.stroke(fallbackBorder, lineWidth: 1))
        }
    }
}

/// 1010：树屋顶栏底下那块。白天黑夜、换壁纸都跟着壁纸顶上的颜色走（原来写死的雾白换壁纸会出色带）
struct TreehouseTopWall: View {
    @ObservedObject private var wall = ChatWallpaperStore.shared
    var body: some View {
        // 1010 晚 她：「还是硬切到底怎么回事」——原来这块是把壁纸顶上那截再贴一层，指望跟下面的壁纸对齐；
        // 她手机上两层没对上（上面贴到照片黑的那截、下面露出来已经是亮的），交界就是一条硬边，拉长渐隐也救不了。
        // 改成不贴图：取壁纸顶上那截的平均色，整块从屏幕顶往下慢慢变透明，纯颜色没有边可切
        GeometryReader { proxy in
            let c = TreehouseTopTint.color(for: wall.descriptor, screen: UIScreen.main.bounds.size, depth: proxy.size.height)
                ?? TreehouseInk.fog
            // 下面最后 66 点慢慢淡掉，上面（状态栏 + 顶栏的字和进度线）实心，盖住滑上来的气泡
            let h = max(proxy.size.height, 1), solid = max(0, (h - 66) / h)
            LinearGradient(
                stops: [
                    .init(color: c, location: 0),
                    .init(color: c, location: solid),
                    .init(color: c.opacity(0.75), location: solid + (1 - solid) * 0.25),
                    .init(color: c.opacity(0.42), location: solid + (1 - solid) * 0.5),
                    .init(color: c.opacity(0.16), location: solid + (1 - solid) * 0.75),
                    .init(color: c.opacity(0), location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            )
        }
    }
}

/// 壁纸最顶上那一截（屏幕上 0…depth 那段，按 scaledToFill 对齐）的平均色；一张图只算一次
enum TreehouseTopTint {
    // 1229：原来按图的内存地址记，旧图扔掉后新图可能占同一个地址，拿到旧颜色；改成跟着图走，图没了就没了
    private static let cache = NSMapTable<UIImage, UIColor>.weakToStrongObjects()

    static func color(for d: ChatWallpaperDescriptor, screen: CGSize, depth: CGFloat) -> Color? {
        switch d.source {
        case .image(let image): return average(image, screen: screen, depth: depth)
        case .asset(let name): return UIImage(named: name).flatMap { average($0, screen: screen, depth: depth) }
        case .gradient(let colors): return colors.first
        case .layeredPanel(_, _, let gradient, _): return gradient.first
        }
    }

    private static func average(_ image: UIImage, screen: CGSize, depth: CGFloat) -> Color? {
        if let c = cache.object(forKey: image) { return Color(uiColor: c) }
        guard let cg = image.cgImage, screen.width > 0, screen.height > 0 else { return nil }
        let iw = CGFloat(cg.width), ih = CGFloat(cg.height)
        let k = max(screen.width / iw, screen.height / ih)              // scaledToFill 的放大倍数
        let x0 = (iw * k - screen.width) / 2 / k, y0 = (ih * k - screen.height) / 2 / k
        // 只取最顶上 40% 那段（硬边多半在更下面，取到它会把颜色带偏）
        let rect = CGRect(x: x0, y: y0, width: screen.width / k, height: max(1, depth * 0.4 / k)).integral
        guard let crop = cg.cropping(to: rect) else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let c = UIColor(red: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255, blue: CGFloat(px[2]) / 255, alpha: 1)
        cache.setObject(c, forKey: image)
        return Color(uiColor: c)
    }
}

/// 1229 #8407 她：换彩色壁纸后顶栏图标、名字、时间那行外面都露一圈白光——原来垫的是写死的 TreehouseInk.fog（原壁纸的灰白）。
/// 改成从壁纸上取色，跟底融在一起；自带的壁纸照旧用 fog，看着不变。
/// 壁纸跟墨色分不开（白天配很深的图、黑夜配很亮的图）时退回 fog，不然字看不清
@MainActor
enum TreehouseHalo {
    struct Tone { let color: Color; let strength: Double }
    private final class Box { let r, g, b, spread: Double; init(_ r: Double, _ g: Double, _ b: Double, _ s: Double) { self.r = r; self.g = g; self.b = b; spread = s } }
    // 按图弱引用存：图扔了这条自己就没，不会把旧图的颜色错给新图
    private static let cache = NSMapTable<UIImage, Box>.weakToStrongObjects()

    /// 聊天里的小字：取整屏壁纸的平均色；壁纸越花，光越淡，免得又露出一圈
    static func tone(_ d: ChatWallpaperDescriptor, night: Bool) -> Tone {
        let plain = Tone(color: TreehouseInk.fog, strength: 1)
        guard case .image(let image) = d.source, let m = measure(image), readable(m.r, m.g, m.b, night) else { return plain }
        return Tone(color: Color(red: m.r, green: m.g, blue: m.b), strength: max(0.35, 1 - m.spread * 4))
    }

    /// 顶栏：直接用顶栏底下铺的那个颜色（TreehouseTopWall 同一份），光就看不见了
    static func top(_ d: ChatWallpaperDescriptor, night: Bool) -> Color {
        guard case .image = d.source,
              let c = TreehouseTopTint.color(for: d, screen: UIScreen.main.bounds.size, depth: 150) else { return TreehouseInk.fog }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a),
              readable(Double(r), Double(g), Double(b), night) else { return TreehouseInk.fog }
        return c
    }

    private static func luma(_ r: Double, _ g: Double, _ b: Double) -> Double { 0.299 * r + 0.587 * g + 0.114 * b }
    private static func readable(_ r: Double, _ g: Double, _ b: Double, _ night: Bool) -> Bool {
        night ? luma(r, g, b) < 0.55 : luma(r, g, b) > 0.42
    }

    private static func measure(_ image: UIImage) -> Box? {
        if let hit = cache.object(forKey: image) { return hit }
        let screen = UIScreen.main.bounds.size
        guard let cg = image.cgImage, screen.width > 0, screen.height > 0 else { return nil }
        let iw = CGFloat(cg.width), ih = CGFloat(cg.height)
        let k = max(screen.width / iw, screen.height / ih)              // 跟聊天页铺壁纸一样 scaledToFill
        let rect = CGRect(x: (iw - screen.width / k) / 2, y: (ih - screen.height / k) / 2,
                          width: screen.width / k, height: screen.height / k).integral
        let w = 8, h = 16
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let crop = cg.cropping(to: rect) else { return nil }
        let drawn: Bool = px.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        var r = 0.0, g = 0.0, b = 0.0, l = 0.0, l2 = 0.0
        for i in 0..<(w * h) {
            let pr = Double(px[i * 4]) / 255, pg = Double(px[i * 4 + 1]) / 255, pb = Double(px[i * 4 + 2]) / 255
            let y = luma(pr, pg, pb)
            r += pr; g += pg; b += pb; l += y; l2 += y * y
        }
        let n = Double(w * h)
        let out = Box(r / n, g / n, b / n, max(0, l2 / n - (l / n) * (l / n)).squareRoot())
        cache.setObject(out, forKey: image)
        return out
    }
}

/// 压在壁纸上的小字外面那圈光（时间、trace · mind、蝴蝶、群聊的时间）。night 由外面传进来，切日夜时才会跟着重画
struct TreehouseHaloGlow: ViewModifier {
    var wide = true
    var night: Bool = TreehouseInk.night
    @Environment(\.chatWallpaperDescriptor) private var descriptor
    func body(content: Content) -> some View {
        let t = TreehouseHalo.tone(descriptor, night: night)
        content
            .shadow(color: t.color.opacity(0.9 * t.strength), radius: 2)
            .shadow(color: t.color.opacity(wide ? 0.7 * t.strength : 0), radius: 5)
    }
}

/// 顶栏图标、名字、头像外面那圈光
private struct TreehouseTopGlow: ViewModifier {
    let night: Bool
    @ObservedObject private var wall = ChatWallpaperStore.shared
    init(night: Bool) { self.night = night }
    func body(content: Content) -> some View {
        let c = TreehouseHalo.top(wall.descriptor, night: night)
        content
            .shadow(color: c, radius: 2)
            .shadow(color: c, radius: 5)
    }
}

/// 1011：手写体名字。手写字体（Pinyon / Snell Roundhand）没有中文，汉字会退回系统字还按手写体的字号画，
/// 手写体字形本来就小，一混排汉字就巨大。英文、数字走手写体；汉字（含全角标点）单独用系统字、按 cjkSize 画
func scriptNameText(_ s: String, font: String, size: CGFloat, cjkSize: CGFloat) -> Text {
    func isCJK(_ c: Character) -> Bool {
        c.unicodeScalars.contains { v in
            (0x2E80...0x9FFF).contains(v.value) || (0xF900...0xFAFF).contains(v.value) || (0xFF00...0xFFEF).contains(v.value)
        }
    }
    var out = Text("")
    var run = ""
    var runCJK: Bool?
    func flush() {
        guard !run.isEmpty, let cjk = runCJK else { return }
        out = out + Text(run).font(cjk ? .system(size: cjkSize) : .custom(font, size: size))
        run = ""
    }
    for c in s {
        let cjk = isCJK(c)
        if runCJK != nil, runCJK != cjk { flush() }
        runCJK = cjk
        run.append(c)
    }
    flush()
    return out
}

// 1015 #3823：树屋顶栏的模型名 / 心率各自盯 TreehouseHeaderModel，心率 4 秒一跳只重画这两个小零件，
// 不再把整个根页面（连带盖在上面的日记页）拉一遍。样子跟原来写在 RootView 里的一字不差
private struct TreehouseModelLabel: View {
    @ObservedObject private var header = TreehouseHeaderModel.shared
    var body: some View {
        Text(header.model.isEmpty ? " " : header.model)
            // 1010 #3563 她：模型名换 Cormorant 斜体，12.5 → 15
            .font(.custom("CormorantGaramondItalic-MediumItalic", size: 15))
            .tracking(0.2)
            .foregroundColor(TreehouseInk.gray)
            .lineLimit(1)
    }
}

private struct TreehouseBpmBadge<Icon: View>: View {
    let icon: Icon
    @ObservedObject private var header = TreehouseHeaderModel.shared
    var body: some View {
        if let bpm = header.bpm {
            HStack(spacing: 7) {
                // 1010 #3593 她挑 2：涂鸦心换成一道心电线，跟别的图标同一种细线
                icon
                // 1010 #3596–3601 她：数字用时间戳那个字体（Cormorant 默认的老式数字，3/4/5/7/9 往下伸、6/8 往上冒，不换样式）。
                // 对齐按 0/1/2 那种矮数字的高度：x 高那一截（基线上 0.193em）的正中对上图标正中，
                // 字框正中在基线上 (0.924 − 0.287)/2 = 0.3185em，差 0.1255em，往上提这么多；心率换成几都是同一个规矩
                Text("\(bpm)").font(.custom("CormorantGaramond-Medium", size: 18))
                    .offset(y: -0.1255 * 18)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
            .padding(.trailing, 5)
        }
    }
}

// MARK: - 1022 #4177–4182 拍一拍改版：长按头像弹动作单（点一行就发）＋编辑（改字/删/加/排序/选双击发哪个）＋保存；
// 被碰的头像按动作动一下（她挑的 B：拍＝左右晃、摸头＝往下压、捏脸＝横着挤、抱＝放大、戳＝歪一下，别的都按晃）。
// 动效全用弹簧收尾，不用生硬的来回补间。效果图 /root/rhysel/sanctus-kit/mock-pat/mock.html

struct PatAction: Identifiable, Equatable {
    var id: String
    var text: String
}

enum PatAnim { case shake, press, squeeze, hug, tilt }

@MainActor
final class PatStore: ObservableObject {
    static let shared = PatStore()
    @Published var actions: [PatAction] = []
    @Published var doubleID = "pat"
    @Published var showSheet = false
    @Published var tick = 0
    @Published var anim: PatAnim = .shake
    /// 长按松手那一下别再被当成单击去开终端页
    var longPressedAt = Date.distantPast

    func load() async {
        guard let o = try? await NativeHouseAPI.object("/api/pat") else { return }
        if let raw = o["actions"] as? [[String: Any]] {
            actions = raw.compactMap { a in
                guard let id = a["id"] as? String, let text = a["text"] as? String else { return nil }
                return PatAction(id: id, text: text)
            }
        }
        if let d = o["double"] as? String { doubleID = d }
    }

    @discardableResult
    func save(_ list: [PatAction], double: String) async -> Bool {
        let body: [String: Any] = ["actions": list.map { ["id": $0.id, "text": $0.text] }, "double": double]
        guard let o = try? await NativeHouseAPI.object("/api/pat/actions", method: "POST", body: body),
              o["ok"] as? Bool == true else { return false }
        if let raw = o["actions"] as? [[String: Any]] {
            actions = raw.compactMap { a in
                guard let id = a["id"] as? String, let text = a["text"] as? String else { return nil }
                return PatAction(id: id, text: text)
            }
        }
        if let d = o["double"] as? String { doubleID = d }
        return true
    }

    static func anim(for text: String) -> PatAnim {
        if text.contains("捏") { return .squeeze }
        if text.contains("抱") { return .hug }
        if text.contains("戳") { return .tilt }
        if text.contains("头") && (text.contains("摸") || text.contains("揉") || text.contains("拍")) { return .press }
        return .shake
    }

    /// actionID 为空＝双击：发她设的那个
    func send(_ actionID: String?) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let id = actionID ?? doubleID
        anim = Self.anim(for: actions.first { $0.id == id }?.text ?? "拍了拍 {他}")
        tick += 1
        var body: [String: Any] = ["actor": "chenji",
                                   "assistant_name": UserDefaults.standard.string(forKey: "assistantName") ?? "陈璟"]
        if let actionID { body["action_id"] = actionID } else { body["double"] = true }
        Task {
            _ = try? await NativeHouseAPI.object("/api/pat/send", method: "POST", body: body)
            await MainActor.run { NotificationCenter.default.post(name: .alcovePatSent, object: nil) }
        }
    }
}

extension Notification.Name {
    /// 1109 #4938：她拍一拍发出去了，聊天页马上拉一次，那行立刻出来
    static let alcovePatSent = Notification.Name("alcove.patSent")
}

/// 头像被碰的那一下。先用很短的缓动把形状推过去，再交给欠阻尼弹簧自己弹回来——回弹和余震都是弹簧算的，所以顺。
struct PatWiggle: ViewModifier {
    @ObservedObject private var store = PatStore.shared
    @State private var rot: Double = 0
    @State private var sx: CGFloat = 1
    @State private var sy: CGFloat = 1
    @State private var dx: CGFloat = 0
    @State private var dy: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .scaleEffect(x: sx, y: sy, anchor: .bottom)
            .rotationEffect(.degrees(rot), anchor: .bottom)
            .offset(x: dx, y: dy)
            .onChange(of: store.tick) { _ in play(store.anim) }
    }

    private func play(_ a: PatAnim) {
        let push: Animation
        let release: Animation
        switch a {
        case .shake:
            push = .easeOut(duration: 0.07)
            release = .spring(response: 0.5, dampingFraction: 0.3)
        case .press:
            push = .easeOut(duration: 0.1)
            release = .spring(response: 0.42, dampingFraction: 0.42)
        case .squeeze:
            push = .easeOut(duration: 0.1)
            release = .spring(response: 0.4, dampingFraction: 0.4)
        case .hug:
            push = .easeOut(duration: 0.16)
            release = .spring(response: 0.5, dampingFraction: 0.5)
        case .tilt:
            push = .easeOut(duration: 0.09)
            release = .spring(response: 0.48, dampingFraction: 0.38)
        }
        withAnimation(push) {
            switch a {
            case .shake: rot = -11; dx = -1.5
            case .press: sy = 0.84; sx = 1.06; dy = 2
            case .squeeze: sx = 0.8; sy = 1.07
            case .hug: sx = 1.16; sy = 1.16
            case .tilt: rot = 15; dx = 2.5
            }
        }
        let wait: Double = a == .hug ? 0.16 : (a == .shake ? 0.07 : 0.1)
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            withAnimation(release) { rot = 0; sx = 1; sy = 1; dx = 0; dy = 0 }
        }
    }
}

extension View {
    func patWiggle() -> some View { modifier(PatWiggle()) }
}

/// 盖在聊天页上：一层淡灰的遮罩＋居中一张 Sanctus 卡
struct PatSheetHost: View {
    @ObservedObject private var store = PatStore.shared
    var body: some View {
        ZStack {
            if store.showSheet {
                Color(red: 0.16, green: 0.17, blue: 0.2).opacity(0.18).ignoresSafeArea()
                    .onTapGesture { withAnimation(.easeOut(duration: 0.18)) { store.showSheet = false } }
                    .transition(.opacity)
                PatSheet()
                    .padding(.horizontal, 22)
                    .transition(.scale(scale: 0.96).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: store.showSheet)
    }
}

private struct PatSheet: View {
    @ObservedObject private var store = PatStore.shared
    @State private var editing = false
    @State private var draft: [PatAction] = []
    @State private var draftDouble = "pat"
    @State private var saving = false
    @State private var error: String?
    private let ink = SanctusCardInk()
    private var name: String { UserDefaults.standard.string(forKey: "assistantName") ?? "陈璟" }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("a little touch").font(.custom("PinyonScript-Regular", size: 27)).foregroundColor(ink.script)
                    Text(editing ? "EDIT · 改动作" : "PAT · 碰碰他").font(.custom("CormorantGaramond-Medium", size: 8))
                        .tracking(2.4).foregroundColor(ink.kicker)
                }
                Spacer()
                if !editing {
                    Button("编辑") { beginEdit() }
                        .font(.system(size: 10.5, design: .serif)).tracking(2).foregroundColor(ink.link)
                        .padding(.top, 6)
                }
            }
            if editing { editBody } else { pickBody }
        }
        .padding(.horizontal, 22).padding(.top, 22).padding(.bottom, 18)
        .background(LinearGradient(colors: [ink.fillTop, ink.fillBottom], startPoint: .top, endPoint: .bottom))
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12.5, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous).stroke(ink.frame, lineWidth: 0.6).padding(5))
        .overlay(RoundedRectangle(cornerRadius: 12.5, style: .continuous).stroke(ink.edge, lineWidth: 0.8))
        .frame(maxHeight: 600)
        .task { if store.actions.isEmpty { await store.load() } }
    }

    private func section(_ s: String) -> some View {
        Text(s).font(.custom("CormorantGaramond-Medium", size: 8)).tracking(2.4).foregroundColor(ink.kicker)
            .padding(.top, 18).padding(.bottom, 6)
    }

    private func line(_ text: String) -> String { "我" + text.replacingOccurrences(of: "{他}", with: "“\(name)”") }

    private var pickBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            section("TAP TO SEND · 点一下就发")
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    ForEach(store.actions) { a in
                        Button {
                            store.longPressedAt = .distantPast
                            withAnimation(.easeOut(duration: 0.18)) { store.showSheet = false }
                            store.send(a.id)
                        } label: {
                            HStack(spacing: 6) {
                                Text(line(a.text)).font(.system(size: 13, design: .serif)).foregroundColor(ink.body)
                                    .lineLimit(1)
                                if a.id == store.doubleID {
                                    Circle().fill(ink.dark ? Color(red: 0.23, green: 0.33, blue: 1) : Color(red: 0.04, green: 0.11, blue: 1))
                                        .frame(width: 5, height: 5)
                                }
                                Spacer()
                                Text(a.id == store.doubleID ? "double tap" : "send ›")
                                    .font(.custom("CormorantGaramondItalic-MediumItalic", size: 11)).foregroundColor(ink.sub)
                            }
                            .padding(.vertical, 10).padding(.horizontal, 2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if a.id != store.actions.last?.id { Rectangle().fill(ink.frame).frame(height: 0.6) }
                    }
                }
            }
            .frame(maxHeight: 380)
            Text("小蓝点＝双击头像发的那一个").font(.system(size: 10, design: .serif)).foregroundColor(ink.sub).padding(.top, 8)
        }
    }

    private var editBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            section("DOUBLE TAP · 双击头像发")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(draft) { a in
                        let label = a.text.replacingOccurrences(of: "{他}", with: "").replacingOccurrences(of: " ", with: "")
                        Button { draftDouble = a.id } label: {
                            Text(label.isEmpty ? "（空）" : label).font(.system(size: 10.5, design: .serif)).tracking(1)
                                .foregroundColor(draftDouble == a.id ? ink.body : ink.link)
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .overlay(Capsule().stroke(draftDouble == a.id ? ink.script : ink.pill, lineWidth: 0.6))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 1)
            }
            section("ACTIONS · 名字写成 {他}")
            List {
                ForEach($draft) { $a in
                    HStack(spacing: 8) {
                        Button {
                            withAnimation { draft.removeAll { $0.id == a.id } }
                        } label: {
                            Image(systemName: "minus").font(.system(size: 9, weight: .medium)).foregroundColor(ink.link)
                                .frame(width: 16, height: 16).overlay(Circle().stroke(ink.sub, lineWidth: 0.7))
                                .frame(width: 28, height: 28).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        TextField("动作 {他} …", text: $a.text)
                            .font(.system(size: 13, design: .serif)).foregroundColor(ink.body)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowSeparatorTint(ink.frame)
                }
                .onMove { from, to in draft.move(fromOffsets: from, toOffset: to) }
                .deleteDisabled(true)
                Button {
                    withAnimation { draft.append(PatAction(id: UUID().uuidString.prefix(8).lowercased(), text: " {他}")) }
                } label: {
                    Text("＋ 加一个动作").font(.system(size: 11.5, design: .serif)).tracking(1.8).foregroundColor(ink.link)
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, .constant(.active))
            .frame(height: min(CGFloat(draft.count + 1) * 46, 330))
            if let error {
                Text(error).font(.system(size: 10.5, design: .serif)).foregroundColor(ink.sub).padding(.top, 6)
            }
            HStack(spacing: 12) {
                Spacer()
                Button("取消") { withAnimation(.easeOut(duration: 0.18)) { editing = false; error = nil } }
                    .font(.system(size: 12, design: .serif)).tracking(3).foregroundColor(ink.link)
                    .padding(.horizontal, 18).padding(.vertical, 7)
                    .overlay(Capsule().stroke(ink.pill, lineWidth: 0.7))
                Button {
                    Task { await commit() }
                } label: {
                    Text(saving ? "保存中" : "保存").font(.system(size: 12, design: .serif)).tracking(3)
                        .foregroundColor(ink.dark ? Color(red: 0.11, green: 0.11, blue: 0.13) : .white)
                        .padding(.horizontal, 18).padding(.vertical, 7)
                        .background(ink.dark ? Color(red: 0.89, green: 0.89, blue: 0.91) : Color(red: 0.165, green: 0.165, blue: 0.18), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(saving)
            }
            .padding(.top, 14)
        }
    }

    private func beginEdit() {
        draft = store.actions
        draftDouble = store.doubleID
        error = nil
        withAnimation(.easeOut(duration: 0.18)) { editing = true }
    }

    @MainActor private func commit() async {
        let list = draft.map { PatAction(id: $0.id, text: $0.text.trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.text.replacingOccurrences(of: "{他}", with: "").trimmingCharacters(in: .whitespaces).isEmpty }
        guard !list.isEmpty else { error = "至少留一个动作"; return }
        saving = true
        let ok = await store.save(list, double: list.contains { $0.id == draftDouble } ? draftDouble : list[0].id)
        saving = false
        if ok { withAnimation(.easeOut(duration: 0.18)) { editing = false } } else { error = "没存上，网不好再按一次" }
    }
}

// MARK: - 1116 #5425–5429 药盒（照 pilulier 那个仓库）：顶栏心跳左边一颗药丸，点开挑药 / 写药，按「下一句发送」，
// 后台在她下一句最前面垫上「[药丸 · 名字] 正文」（alcove-backend/pills.py）。效果图 /root/rhysel/sanctus-kit/pill-preview/
// 仓库那步「吃完就删」我们做不到：药会留在这一窗，换窗才算吃完。

/// 顶栏药丸：一颗斜着的胶囊、中间一道缝，跟心电线 / 电话同一种 1 像素细线。框 12×12
/// 1116 #5430 她：「线条颜色不一致、高度不一致」——量了她截图：心电线高 26px、电话 28px（2.4px/pt），
/// 胶囊缩到 11.6×5，斜过来连线宽正好 26px，跟心电线一样高、中心对齐；颜色不另给，跟顶栏墨色走
struct TreehousePillIcon: Shape {
    static let size = CGSize(width: 12, height: 12)
    func path(in rect: CGRect) -> Path {
        let s = rect.width / Self.size.width
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let len: CGFloat = 11.6 * s, w: CGFloat = 5 * s
        var p = Path()
        p.addRoundedRect(in: CGRect(x: c.x - len / 2, y: c.y - w / 2, width: len, height: w),
                         cornerSize: CGSize(width: w / 2, height: w / 2))
        p.move(to: CGPoint(x: c.x, y: c.y - w / 2))
        p.addLine(to: CGPoint(x: c.x, y: c.y + w / 2))
        return p.applying(CGAffineTransform(translationX: -c.x, y: -c.y)
            .concatenating(CGAffineTransform(rotationAngle: -.pi / 4))
            .concatenating(CGAffineTransform(translationX: c.x, y: c.y)))
    }
}

struct PillItem: Identifiable, Equatable {
    let id: String
    var name: String
    var text: String
    var mine: Bool
}

@MainActor
final class PillStore: ObservableObject {
    static let shared = PillStore()
    @Published var items: [PillItem] = []
    @Published var pendingIds: [String] = []
    @Published var pendingOnce = ""
    @Published var count = 0
    static let maxPills = 8
    private var ticker: Task<Void, Never>?

    /// 顶栏要知道装没装：开着就 10 秒问一次（她一发消息药就吃掉了，图标要跟着变空）
    func start() {
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
        }
    }

    func refresh() async {
        guard let o = try? await NativeHouseAPI.object("/api/pills") else { return }
        apply(o)
    }

    private func apply(_ o: [String: Any]) {
        if let raw = o["items"] as? [[String: Any]] {
            items = raw.map { PillItem(id: $0.string("id"), name: $0.string("name"), text: $0.string("text"),
                                       mine: $0.string("from") == "她") }
        }
        let p = o["pending"] as? [String: Any] ?? [:]
        pendingIds = (p["ids"] as? [String]) ?? []
        pendingOnce = p.string("once")
        count = (p["count"] as? Int) ?? 0
    }

    @discardableResult
    private func post(_ path: String, _ body: [String: Any]) async -> [String: Any]? {
        guard let o = try? await NativeHouseAPI.object(path, method: "POST", body: body) else { return nil }
        apply(o)
        return o
    }

    func arm(_ ids: [String], once: String) async -> Bool { await post("/api/pills/arm", ["ids": ids, "once": once]) != nil }
    func disarm() async { await post("/api/pills/disarm", [:]) }
    func save(id: String?, name: String, text: String) async -> String? {
        var b: [String: Any] = ["name": name, "text": text]
        if let id { b["id"] = id }
        return (await post("/api/pills/save", b))?.string("id")
    }
    func delete(_ id: String) async { await post("/api/pills/delete", ["id": id]) }
}

/// 顶栏那颗：没装是空的细线胶囊；装了旁边跟一个心率那种老式数字（几颗）。点开药盒，长按清空
struct TreehousePillButton: View {
    @ObservedObject private var store = PillStore.shared
    @State private var open = false
    var body: some View {
        HStack(spacing: 4) {
            TreehousePillIcon()
                .stroke(style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
                .frame(width: TreehousePillIcon.size.width, height: TreehousePillIcon.size.height)
            if store.count > 0 {
                Text("\(store.count)").font(.custom("CormorantGaramond-Medium", size: 18))
                    .offset(y: -0.1255 * 18)
                    .fixedSize()
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 44)
        .contentShape(Rectangle())
        .onTapGesture { open = true }
        .onLongPressGesture(minimumDuration: 0.45) {
            guard store.count > 0 else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            Task { await store.disarm() }
        }
        .animation(.easeInOut(duration: 0.2), value: store.count)
        .accessibilityLabel(store.count > 0 ? "药盒，装了\(store.count)颗" : "药盒")
        .task { store.start() }
        .sheet(isPresented: $open, onDismiss: { Task { await store.refresh() } }) {
            PillBoxSheet()
                .presentationDetents([.fraction(0.64), .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(TreehouseInk.night ? TreehouseInk.white : Color(red: 0xFB/255, green: 0xFB/255, blue: 0xFA/255))
        }
    }
}

/// 顶栏线下面那行很淡的小字：「两颗药 · 跟你下一句走」
struct TreehousePillHint: View {
    @ObservedObject private var store = PillStore.shared
    private static let cn = ["", "一", "两", "三", "四", "五", "六", "七", "八"]
    var body: some View {
        if store.count > 0 {
            Text("\(Self.cn[min(store.count, 8)])颗药 · 跟你下一句走")
                .font(.system(size: 10.5, design: .serif)).tracking(1.2)
                .foregroundColor(TreehouseInk.gray)
                .padding(.horizontal, 10).padding(.vertical, 2)
                .background(Capsule().fill(TreehouseInk.fog.opacity(0.75)))
                .overlay(Capsule().stroke(TreehouseInk.gray.opacity(0.45), lineWidth: 0.6))
                .transition(.opacity)
                .allowsHitTesting(false)
        }
    }
}

/// 换行排的小胶囊
struct PillFlowLayout: Layout {
    var spacing: CGFloat = 7
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 320
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > maxW { x = 0; y += rowH + spacing; rowH = 0 }
            x += s.width + spacing; rowH = max(rowH, s.height)
        }
        return CGSize(width: maxW, height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing; rowH = max(rowH, s.height)
        }
    }
}

/// 药盒：上面写新药（存进药盒 / 只用这一次），下面盒里的药点选、长按改，底下「下一句发送」
struct PillBoxSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = PillStore.shared
    @State private var draft = ""
    @State private var draftName = ""
    @State private var editingId: String?          // 长按了哪一颗：上面的框就变成改这颗
    @State private var picked: [String] = []
    @State private var once = ""                   // 「只用这一次」那段
    @State private var previewId: String?          // 1116 #5451 她：「点击的话为什么没有内容预览」——点了哪颗，底下摆出它写的什么
    @State private var folded: Set<String> = []   // 1116 #5453 清单里收成一行的那几颗
    @State private var busy = false
    @State private var note = ""
    @FocusState private var typing: Bool

    private var ink: Color { TreehouseInk.ink }
    private var dim: Color { TreehouseInk.gray }
    private var total: Int { picked.count + (once.isEmpty ? 0 : 1) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text("the pill box").font(.custom("PinyonScript-Regular", size: 26)).foregroundColor(dim)
                    Spacer()
                    Text("PILULIER · 药盒").font(.custom("CormorantGaramond-Medium", size: 9)).tracking(2.4).foregroundColor(dim)
                }
                hair.padding(.top, 8)
                if editingId != nil {
                    TextField("药名", text: $draftName)
                        .font(.system(size: 13, design: .serif)).foregroundColor(ink)
                        .padding(.top, 12)
                }
                ZStack(alignment: .topLeading) {
                    if draft.isEmpty {
                        Text(editingId == nil ? "写一颗新药：想让他这一轮怎么做…" : "")
                            .font(.system(size: 13, design: .serif)).foregroundColor(dim.opacity(0.7))
                            .padding(.horizontal, 5).padding(.vertical, 8)
                    }
                    TextEditor(text: $draft)
                        .font(.system(size: 13, design: .serif)).foregroundColor(ink)
                        .scrollContentBackground(.hidden)
                        .focused($typing)
                        .frame(minHeight: 92, maxHeight: 160)
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 12).fill(TreehouseInk.fog.opacity(0.5)))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(dim.opacity(0.45), lineWidth: 0.6))
                .padding(.top, 10)
                HStack(spacing: 10) {
                    Spacer()
                    if let id = editingId {
                        capsuleButton("删掉") { Task { busy = true; await store.delete(id); picked.removeAll { $0 == id }; resetDraft(); busy = false } }
                        capsuleButton("取消") { resetDraft() }
                        capsuleButton("改好了") {
                            Task { busy = true; _ = await store.save(id: id, name: draftName, text: draft); resetDraft(); busy = false }
                        }
                    } else {
                        capsuleButton("存进药盒") {
                            let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !t.isEmpty else { return }
                            Task {
                                busy = true
                                if let id = await store.save(id: nil, name: "", text: t) {
                                    if total < PillStore.maxPills && !picked.contains(id) { picked.append(id) }
                                    draft = ""
                                } else { note = "没存上，网不好再按一次" }
                                busy = false
                            }
                        }
                        capsuleButton(once.isEmpty ? "只用这一次" : "只用这一次 ✓", on: !once.isEmpty) {
                            let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !once.isEmpty && (t.isEmpty || t == once) { once = ""; return }
                            guard !t.isEmpty, total < PillStore.maxPills || !once.isEmpty else { return }
                            once = t
                        }
                    }
                }
                .padding(.top, 10)
                HStack(spacing: 8) {
                    Text("IN THE BOX · 盒里的药").font(.custom("CormorantGaramond-Medium", size: 8.5)).tracking(2.2)
                    Text("点一下先看，再点选上，长按改名、改字、删").font(.system(size: 9, design: .serif))
                }
                .foregroundColor(dim)
                .padding(.top, 16)
                PillFlowLayout {
                    ForEach(store.items) { p in pillCapsule(p) }
                }
                .padding(.top, 10)
                // 1116 #5452–5453 她：多选的时候也要看得到——底下是「这一句会垫进去的药」清单，按点的顺序一颗一段，
                // 点药名收成一行；点一颗还没选的，先在最上面露出来给她看，不算选上，再点一下才选
                if previewId != nil || !picked.isEmpty || !once.isEmpty {
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 10) {
                            if let pid = previewId, !picked.contains(pid), let p = store.items.first(where: { $0.id == pid }) {
                                pillText(p.name, p.text, note: "先看看 · 再点一下这颗就选上", collapsed: false, onTitle: nil)
                                    .overlay(alignment: .topTrailing) {
                                        Button { withAnimation(.easeOut(duration: 0.15)) { previewId = nil } } label: {
                                            Image(systemName: "xmark").font(.system(size: 10, weight: .light)).foregroundColor(dim)
                                                .frame(width: 26, height: 22).contentShape(Rectangle())
                                        }.buttonStyle(.plain)
                                    }
                                if !picked.isEmpty || !once.isEmpty { hair }
                            }
                            ForEach(picked, id: \.self) { pid in
                                if let p = store.items.first(where: { $0.id == pid }) {
                                    pillText(p.name, p.text, note: "", collapsed: folded.contains(pid)) {
                                        withAnimation(.easeOut(duration: 0.15)) {
                                            if folded.contains(pid) { folded.remove(pid) } else { folded.insert(pid) }
                                        }
                                    }
                                }
                            }
                            if !once.isEmpty {
                                pillText("这一次", once, note: "只用这一次", collapsed: folded.contains("__once"), onTitle: {
                                    withAnimation(.easeOut(duration: 0.15)) {
                                        if folded.contains("__once") { folded.remove("__once") } else { folded.insert("__once") }
                                    }
                                })
                            }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 10)
                    }
                    .frame(maxHeight: 260)
                    .fixedSize(horizontal: false, vertical: true)
                    .background(RoundedRectangle(cornerRadius: 12).fill(TreehouseInk.fog.opacity(0.55)))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(dim.opacity(0.35), lineWidth: 0.6))
                    .padding(.top, 12)
                    .transition(.opacity)
                }
                if !note.isEmpty {
                    Text(note).font(.system(size: 10.5, design: .serif)).foregroundColor(dim).padding(.top, 10)
                }
                HStack {
                    Text("\(total) of \(PillStore.maxPills) · 已选\(total)颗")
                        .font(.custom("CormorantGaramondItalic-MediumItalic", size: 11.5)).foregroundColor(dim)
                    if store.count > 0 {
                        Button("清空装好的") { Task { await store.disarm(); picked = []; once = "" } }
                            .font(.system(size: 10.5, design: .serif)).foregroundColor(dim)
                            .padding(.leading, 8)
                    }
                    Spacer()
                    Button {
                        Task {
                            busy = true
                            let ok = await store.arm(picked, once: once)
                            busy = false
                            if ok { dismiss() } else { note = "没装上，网不好再按一次" }
                        }
                    } label: {
                        Text("下一句发送").font(.system(size: 12, design: .serif)).tracking(1.4)
                            .foregroundColor(TreehouseInk.fog)
                            .padding(.horizontal, 16).padding(.vertical, 7)
                            .background(Capsule().fill(ink))
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)
                }
                .padding(.top, 22).padding(.bottom, 24)
            }
            .padding(.horizontal, 22).padding(.top, 18)
        }
        .scrollDismissesKeyboard(.interactively)
        .task {
            await store.refresh()
            picked = store.pendingIds
            once = store.pendingOnce
        }
    }

    /// 清单里一颗：药名（点它收起 / 展开）＋全文
    private func pillText(_ name: String, _ text: String, note: String, collapsed: Bool, onTitle: (() -> Void)?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(name).font(.system(size: 12.5, design: .serif)).tracking(1).foregroundColor(ink)
                if !note.isEmpty { Text(note).font(.system(size: 9.5, design: .serif)).foregroundColor(dim) }
                if onTitle != nil {
                    Image(systemName: collapsed ? "chevron.down" : "chevron.up").font(.system(size: 8, weight: .light)).foregroundColor(dim)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture { onTitle?() }
            if !collapsed {
                Text(text).font(.system(size: 11.5, design: .serif)).foregroundColor(TreehouseInk.dark.opacity(0.85))
                    .lineSpacing(5).frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var hair: some View {
        LinearGradient(colors: [.clear, dim.opacity(0.45), dim.opacity(0.45), .clear], startPoint: .leading, endPoint: .trailing)
            .frame(height: 1)
    }

    private func resetDraft() {
        editingId = nil; draft = ""; draftName = ""; typing = false
    }

    private func capsuleButton(_ title: String, on: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11.5, design: .serif)).tracking(1.2)
                .foregroundColor(on ? TreehouseInk.fog : dim)
                .padding(.horizontal, 14).padding(.vertical, 5)
                .background(Capsule().fill(on ? ink : Color.clear))
                .overlay(Capsule().stroke(dim.opacity(on ? 0 : 0.55), lineWidth: 0.6))
        }
        .buttonStyle(.plain)
        .disabled(busy)
    }

    private func pillCapsule(_ p: PillItem) -> some View {
        let on = picked.contains(p.id)
        return Text(p.name).font(.system(size: 11.5, design: .serif)).tracking(0.6)
            .foregroundColor(on ? TreehouseInk.fog : TreehouseInk.dark.opacity(0.8))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(Capsule().fill(on ? ink : TreehouseInk.fog.opacity(0.5)))
            .overlay(Capsule().stroke(on ? Color.clear : (previewId == p.id ? ink.opacity(0.75) : dim.opacity(0.5)),
                                      style: StrokeStyle(lineWidth: previewId == p.id && !on ? 1 : 0.6, dash: p.mine ? [3, 2] : [])))   // 正在看的那颗描深一圈
            .contentShape(Capsule())
            .onTapGesture {
                // 1116 #5453：没选的先看（露在清单最上面），看着的那颗再点一下才选上；选上的点一下就取消
                withAnimation(.easeOut(duration: 0.15)) {
                    if on {
                        picked.removeAll { $0 == p.id }; folded.remove(p.id)
                        if previewId == p.id { previewId = nil }
                    } else if previewId != p.id {
                        previewId = p.id
                    } else if total < PillStore.maxPills {
                        picked.append(p.id); previewId = nil
                    } else { note = "最多 \(PillStore.maxPills) 颗" }
                }
            }
            .onLongPressGesture(minimumDuration: 0.45) {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                editingId = p.id; draftName = p.name; draft = p.text
            }
    }
}
