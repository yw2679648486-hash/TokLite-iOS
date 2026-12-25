import AVFoundation
import SwiftUI
import UIKit

/// 全 App 共用的东西
@MainActor let app = Container()

@MainActor
final class Container {
    let prefs = Prefs()
    let nav = Nav()
    let cookies = SiteCookies()
    private(set) lazy var bridge = Bridge()
    let api = TtApi()
    let social = Social()
    let translator = Translator()
    let search = SearchState()
    private(set) lazy var recommend = VideoFeed { [api, prefs] _ in
        Page(items: try await api.recommend().filter { !($0.isAd && prefs.hideAds) }, cursor: "0", hasMore: true)
    }
    private(set) lazy var following = VideoFeed { [api] in try await api.following($0) }

    /// 登录、退出之后，所有数据按新账号重来
    func accountChanged() {
        social.reset()
        bridge.reload()
        recommend.refresh()
        following.clear()
        nav.session += 1
    }
}

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        #if DEBUG
        Log.watchMain()
        #endif
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        return true
    }
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let c = UISceneConfiguration(name: nil, sessionRole: session.role)
        c.delegateClass = SceneDelegate.self
        return c
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let w = UIWindow(windowScene: scene)
        w.overrideUserInterfaceStyle = .dark
        w.tintColor = UIColor(Color.accent)
        w.rootViewController = RootController()
        w.makeKeyAndVisible()
        window = w
    }
    func sceneDidBecomeActive(_ scene: UIScene) { app.nav.foreground = true }
    func sceneDidEnterBackground(_ scene: UIScene) { app.nav.foreground = false }
}

/// 隐藏网页垫在最底下：必须真的挂在窗口里，系统才不会停掉它的脚本。上面盖着不透明的界面。
final class RootController: UIViewController {
    private let host = UIHostingController(rootView: RootView())

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.clipsToBounds = true
        let web = app.bridge.web
        web.frame = CGRect(x: 0, y: 0, width: 1200, height: 800)
        web.isUserInteractionEnabled = false
        web.accessibilityElementsHidden = true
        view.addSubview(web)
        // 安全区由界面自己处理，横竖屏和评论栏开合时才不会来回跳
        host.safeAreaRegions = []
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        app.bridge.reload()
        app.recommend.more()
    }
    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        let s = view.safeAreaInsets
        app.nav.insets = EdgeInsets(top: s.top, leading: s.left, bottom: s.bottom, trailing: s.right)
    }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
}
