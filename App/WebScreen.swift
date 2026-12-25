import SwiftUI
import WebKit

/// TikTok 官方网页：登录、安全验证都由用户自己在这里完成，App 不经手账号密码
struct WebScreen: View {
    let screen: Screen
    let url: String
    let title: String
    let login: Bool
    let insets: EdgeInsets
    @State private var box = WebBox()

    var body: some View {
        VStack(spacing: 0) {
            TopBar(title: title) { Button { box.web.reload() } label: { Image(systemName: "arrow.clockwise").font(.system(size: 17)).frame(width: 44, height: 48) }.buttonStyle(Tappable()).accessibilityLabel("刷新") }
                .padding(.leading, insets.leading).padding(.trailing, insets.trailing)
            WebHost(box: box)
        }
        .padding(.top, insets.top).padding(.bottom, insets.bottom)
        .onAppear { if box.web.url == nil, let u = URL(string: url) { box.web.load(URLRequest(url: u)) } }
        .task {
            guard login else { return }
            while !Task.isCancelled {
                await app.cookies.refresh()
                if app.cookies.loggedIn { break }
                try? await Task.sleep(for: .milliseconds(800))
            }
            guard !Task.isCancelled else { return }
            // 登录成功后网页还要写几项 cookie，稍等再收起
            try? await Task.sleep(for: .milliseconds(1500))
            app.accountChanged()
            app.nav.toast("登录成功")
            app.nav.close(screen)
        }
        // 过完验证，隐藏网页也要用上新的 cookie
        .onDisappear { if !login { app.bridge.reload() } }
    }
}

/// 网页和它弹出来的小窗（用 Google、Apple 等账号登录时会弹）
@MainActor
final class WebBox: NSObject, WKNavigationDelegate, WKUIDelegate {
    private(set) lazy var web: WKWebView = make(desktopConfiguration())
    let holder = UIView()

    private func make(_ c: WKWebViewConfiguration) -> WKWebView {
        let w = WKWebView(frame: holder.bounds, configuration: c)
        w.customUserAgent = USER_AGENT
        w.navigationDelegate = self; w.uiDelegate = self
        w.allowsBackForwardNavigationGestures = true
        w.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        w.scrollView.contentInsetAdjustmentBehavior = .never
        return w
    }
    func mount() { if web.superview == nil { web.frame = holder.bounds; holder.addSubview(web) } }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy { sitePolicy(action.request.url) }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let w = make(configuration)
        holder.addSubview(w)
        return w
    }
    func webViewDidClose(_ webView: WKWebView) { if webView !== web { webView.removeFromSuperview() } }
}

private struct WebHost: UIViewRepresentable {
    let box: WebBox
    func makeUIView(context: Context) -> UIView { box.mount(); return box.holder }
    func updateUIView(_ v: UIView, context: Context) {}
}
