import Observation
import SwiftUI
import UIKit

enum Tab: String, CaseIterable, Identifiable {
    case recommend = "推荐", following = "关注", search = "搜索", mine = "我的", settings = "设置"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .recommend: "house.fill"
        case .following: "person.2.fill"
        case .search: "magnifyingglass"
        case .mine: "person.fill"
        case .settings: "gearshape.fill"
        }
    }
}

/// 盖在主页上面的一层
struct Screen: Identifiable {
    enum Kind {
        /// 从列表点开的连续播放，和推荐页同一套
        case player(VideoFeed)
        case author(Aweme)
        case web(url: String, title: String, login: Bool)
    }
    let id = UUID()
    let kind: Kind
}

@MainActor @Observable
final class Nav {
    var tab = Tab.recommend
    var stack: [Screen] = []
    /// 正在全屏看的图片
    var image: String?
    /// 登录成功或退出后加一，各页面据此重新取数据
    var session = 0
    var insets = EdgeInsets()
    /// 宽屏：模块栏在左边
    var wide = false
    var foreground = true
    private(set) var message: String?
    @ObservationIgnored private var hide: Task<Void, Never>?

    func open(_ k: Screen.Kind) { withAnimation(.smooth(duration: 0.3)) { stack.append(Screen(kind: k)) } }
    func back() {
        withAnimation(.smooth(duration: 0.28)) { if image != nil { image = nil } else { _ = stack.popLast() } }
    }
    func close(_ s: Screen) { withAnimation(.smooth(duration: 0.28)) { stack.removeAll { $0.id == s.id } } }
    func login() {
        guard !stack.contains(where: { if case .web(_, _, true) = $0.kind { true } else { false } }) else { return }
        open(.web(url: "\(SITE)/login", title: "登录 TikTok", login: true))
    }
    func author(_ a: Aweme) { if a.author.secUid != nil { open(.author(a)) } }

    func pick(_ t: Tab) {
        if tab == t && stack.isEmpty {
            if t == .recommend { app.recommend.refresh() }
            if t == .following { app.following.refresh() }
        }
        stack = []
        tab = t
    }

    func toast(_ s: String) {
        withAnimation(.smooth(duration: 0.2)) { message = s }
        hide?.cancel()
        hide = Task {
            try? await Task.sleep(for: .seconds(2.2))
            if !Task.isCancelled { withAnimation(.smooth(duration: 0.2)) { message = nil } }
        }
    }

    /// 跑一个会联网的操作，失败时按原因提示或带去登录
    func attempt(_ block: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await block() } catch {
                let e = error.asApi
                switch e.kind {
                case .login: toast("请先登录 TikTok"); login()
                case .blocked: toast("TikTok 要求安全验证，完成后再试一次"); open(.web(url: "\(SITE)/foryou", title: "TikTok 安全验证", login: false))
                default: toast(e.message)
                }
            }
        }
    }
}

// MARK: 颜色、字号、公共小件

extension Color {
    static let accent = Color(red: 0xFE / 255, green: 0x2C / 255, blue: 0x55 / 255)
    static let page = Color(red: 0x0E / 255, green: 0x0F / 255, blue: 0x13 / 255)
    static let panel = Color(red: 0x16 / 255, green: 0x18 / 255, blue: 0x1F / 255)
    static let line = Color(red: 0x2A / 255, green: 0x2D / 255, blue: 0x36 / 255)
    static let dim = Color(red: 0x9A / 255, green: 0x9D / 255, blue: 0xA8 / 255)
    static let soft = Color(red: 0xC6 / 255, green: 0xC8 / 255, blue: 0xD0 / 255)
    /// 译文
    static let translated = Color(red: 0xA9 / 255, green: 0xC7 / 255, blue: 0xF2 / 255)
}

extension Font {
    /// 按设置里的字号放大缩小；extra 是评论、简介自己的那一档
    @MainActor static func app(_ size: CGFloat, _ weight: Font.Weight = .regular, extra: Int = 100) -> Font {
        .system(size: size * CGFloat(TokLite.app.prefs.fontAll) / 100 * CGFloat(extra) / 100, weight: weight)
    }
}

/// 按下时变淡一点
struct Tappable: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle()).opacity(configuration.isPressed ? 0.55 : 1)
    }
}

struct Busy: View {
    var body: some View { ProgressView().controlSize(.large).tint(.white.opacity(0.8)).frame(maxWidth: .infinity, maxHeight: .infinity) }
}

/// 出错时的占位：按原因给对应的出路
struct Problem: View {
    let error: ApiError
    var verify = "\(SITE)/foryou"
    let retry: () -> Void
    var body: some View {
        VStack(spacing: 16) {
            Text(error.message).foregroundStyle(Color.dim).multilineTextAlignment(.center).font(.app(15))
            HStack(spacing: 12) {
                if error.kind == .login { Button("登录 TikTok") { app.nav.login() }.buttonStyle(.borderedProminent).tint(.accent) }
                if error.kind == .blocked { Button("去验证") { app.nav.open(.web(url: verify, title: "TikTok 安全验证", login: false)) }.buttonStyle(.borderedProminent).tint(.accent) }
                Button("重试", action: retry).buttonStyle(.bordered).tint(.white)
            }.font(.app(15))
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 键盘顶边在屏幕上的位置；收着的时候是无穷大
@MainActor @Observable
final class Keyboard {
    static let shared = Keyboard()
    private(set) var top = CGFloat.infinity
    private init() {
        NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { [weak self] n in
            let f = (n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
            MainActor.assumeIsolated { self?.move(f) }
        }
        NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.move(.zero) }
        }
    }
    private func move(_ f: CGRect) {
        let t = f.height < 80 ? CGFloat.infinity : f.minY
        guard t != top else { return }
        // 和系统键盘同一条弹簧
        withAnimation(.interpolatingSpring(mass: 3, stiffness: 1000, damping: 500)) { top = t }
    }
}
