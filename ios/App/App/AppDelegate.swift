import UIKit
import SwiftUI
import Capacitor
import Intents

/// 横屏锁（0901 任务#1230）。
///
/// ‼️她抓的「横屏有时候手机一竖它自己就变回竖屏了」：
/// requestGeometryUpdate 只是**请求**转一次，Info.plist 里竖屏照样是允许的，
/// 所以她把手机竖过来，系统就名正言顺地把 app 转回竖屏了——横屏布局被塞进竖窗口，
/// 就是她那张截图的样子。
///
/// 治法：横屏麻将桌开着的时候把竖屏**禁掉**，系统就没得选了。
/// 用完必须放开（横屏页的 onDisappear 里），否则整个 app 会卡在横屏。
enum AlcoveOrientation {
    static var landscapeLocked = false {
        didSet {
            guard landscapeLocked != oldValue else { return }
            DispatchQueue.main.async {
                UIApplication.shared.connectedScenes
                    .compactMap { $0 as? UIWindowScene }
                    .forEach { $0.keyWindow?.rootViewController?
                        .setNeedsUpdateOfSupportedInterfaceOrientations() }
            }
        }
    }
}

@UIApplicationMain
class AppDelegate: UIResponder, UIApplicationDelegate {

    var window: UIWindow?

    /// 0921 任务#2505 文字效果：给全 app 的编辑菜单（拷贝/粘贴那排）加一项「文字效果」。
    /// 只在聊天打字框聚焦时才塞（TextEffectBridge.chatInputFocused），点了由 ChatView 接手。
    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .context, let action = TextEffectBridge.menuAction() else { return }
        builder.insertChild(UIMenu(options: .displayInline, children: [action]), atStartOfMenu: .standardEdit)
    }

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        AlcoveOrientation.landscapeLocked ? .landscape : .allButUpsideDown
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        AppDiag.start()   // 1130 #6488 看门＋苹果卡顿报告：卡住了自己报到服务器（AlcoveAPI.swift 最后）
        AppDiag.mark("launch")
        HomeDoor.shared.start()        // 1230 #8411 看网、挑门
        AlcoveAPI.installKeyCookie()   // 1112 #5044 锁门：开 App 先把钥匙 cookie 放好，图片、语音、网页都靠它
        // 0827 一个按钮管全屋：旧的“跟随系统”在这里落定成白天或黑夜，
        // 之后全 app 只认 houseInterfaceAppearance 这一个值。
        AlcoveAppearance.migrate(systemDark: UITraitCollection.current.userInterfaceStyle == .dark)

        // SwiftUI 原生聊天页接管根视图；其余页面走常驻 WebHouse WebView
        let win = UIWindow(frame: UIScreen.main.bounds)
        WallSchemes.startAutoSave()   // 1121 #5901 聊天页的调节一改就记进当前方案
        let host = UIHostingController(rootView: RootView())
        // 深浅由 RootView 按 PWA 主题设置，不在这里锁死
        host.view.backgroundColor = .clear
        win.backgroundColor = UIColor(red: 0.06, green: 0.06, blue: 0.07, alpha: 1)
        win.rootViewController = host
        win.makeKeyAndVisible()
        window = win
        // 1118 #5667 晴岛厨房：开着 App 就盯着锅（他开锅了浮窗出来，聊天页小卡的倒计时也读它）
        Task { @MainActor in KitchenStore.shared.start() }
        // 显著位置变化会把已经被划掉的 app 重新拉起来，
        // 那一下必须让 SensorReporter 先活过来把 delegate 挂上，否则回调没人接
        _ = SensorReporter.shared
        // 1019 苹果健康：被健康的新数据拉起来时也得先把监听挂上
        HealthReporter.shared.appLaunched()
        if launchOptions?[.location] != nil {
            SensorReporter.shared.appActive()
        }
        // 1014 真推送：消息横幅跟苹果领号码；VoIP 必须在启动这一刻就挂上，
        // 被来电推送拉起来的时候系统要马上找到接电话的人
        application.registerForRemoteNotifications()
        VoipPush.shared.start()
        Task { @MainActor in AlcoveLiveActivityController.observePushToStart() }
        return true
    }

    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        RemotePush.register(kind: "alert", token: deviceToken)
    }

    func application(_ application: UIApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: Error) {
        NSLog("APNs register failed: \(error.localizedDescription)")
        Task { _ = try? await NativeHouseAPI.object("/island/log", method: "POST",
                                                    body: ["event": "apns_register_failed",
                                                           "error": error.localizedDescription]) }
    }

    func applicationWillResignActive(_ application: UIApplication) {
        // Sent when the application is about to move from active to inactive state. This can occur for certain types of temporary interruptions (such as an incoming phone call or SMS message) or when the user quits the application and it begins the transition to the background state.
        // Use this method to pause ongoing tasks, disable timers, and invalidate graphics rendering callbacks. Games should use this method to pause the game.
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        // Use this method to release shared resources, save user data, invalidate timers, and store enough application state information to restore your application to its current state in case it is terminated later.
        // If your application supports background execution, this method is called instead of applicationWillTerminate: when the user quits.
    }

    func applicationWillEnterForeground(_ application: UIApplication) {
        // Called as part of the transition from the background to the active state; here you can undo many of the changes made on entering the background.
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        // Restart any tasks that were paused (or not yet started) while the application was inactive. If the application was previously in the background, optionally refresh the user interface.
    }

    func applicationWillTerminate(_ application: UIApplication) {
        // Called when the application is about to terminate. Save data if appropriate. See also applicationDidEnterBackground:.
    }

    func application(_ app: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
        // Called when the app was launched with a url. Feel free to add additional processing here,
        // but if you want the App API to support tracking app url opens, make sure to keep this call
        return ApplicationDelegateProxy.shared.application(app, open: url, options: options)
    }

    func application(_ application: UIApplication, continue userActivity: NSUserActivity, restorationHandler: @escaping ([UIUserActivityRestoring]?) -> Void) -> Bool {
        // 系统"最近通话"里点 Alcove 的条目回拨（任务#1137）
        if userActivity.interaction?.intent is INStartCallIntent {
            NotificationCenter.default.post(name: .alcoveDialRequested, object: nil)
            return true
        }
        // Called when the app was launched with an activity, including Universal Links.
        // Feel free to add additional processing here, but if you want the App API to support
        // tracking app url opens, make sure to keep this call
        return ApplicationDelegateProxy.shared.application(application, continue: userActivity, restorationHandler: restorationHandler)
    }

}
