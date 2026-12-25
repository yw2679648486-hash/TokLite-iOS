import Observation
import UIKit
import WebKit

/// 网页声明的浏览器：电脑版 Safari。隐藏网页、登录网页和取视频要一致，否则网页会给手机版、不停弹「打开 App」。
let USER_AGENT = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"

@MainActor
func desktopConfiguration() -> WKWebViewConfiguration {
    let c = WKWebViewConfiguration()
    c.websiteDataStore = .default()
    c.defaultWebpagePreferences.preferredContentMode = .desktop
    c.allowsInlineMediaPlayback = true
    c.mediaTypesRequiringUserActionForPlayback = .all
    return c
}

/// 只放行网页协议；也不让系统把 tiktok.com 的链接交给官方 App
func sitePolicy(_ url: URL?) -> WKNavigationActionPolicy {
    guard ["http", "https", "about", "blob", "data"].contains(url?.scheme?.lowercased() ?? "about") else { return .cancel }
    return WKNavigationActionPolicy(rawValue: WKNavigationActionPolicy.allow.rawValue + 2) ?? .allow
}

/// tiktok.com 的 cookie 副本：系统只给异步接口，界面要随时能读
@MainActor @Observable
final class SiteCookies {
    private(set) var loggedIn = false
    @ObservationIgnored private var values: [String: String] = [:]
    @ObservationIgnored private var waiting = false
    @ObservationIgnored private var watcher: Watcher?

    init() {
        let w = Watcher { [weak self] in self?.changed() }
        watcher = w
        WKWebsiteDataStore.default().httpCookieStore.add(w)
    }

    func value(_ name: String) -> String? { values[name].flatMap { $0.isEmpty ? nil : $0 } }

    func refresh() async {
        let all = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        var v: [String: String] = [:]
        for c in all where c.domain.hasSuffix("tiktok.com") { v[c.name] = c.value }
        values = v
        let on = value("sessionid") != nil || value("sessionid_ss") != nil
        if on != loggedIn { loggedIn = on }
    }

    /// 网页一秒能改好几次，攒一下再读
    private func changed() {
        guard !waiting else { return }
        waiting = true
        Task { try? await Task.sleep(for: .milliseconds(400)); waiting = false; await refresh() }
    }

    func clear() async {
        let store = WKWebsiteDataStore.default()
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        await refresh()
    }

    private final class Watcher: NSObject, WKHTTPCookieStoreObserver {
        let onChange: @MainActor () -> Void
        init(_ f: @escaping @MainActor () -> Void) { onChange = f }
        nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) { Task { @MainActor in self.onChange() } }
    }
}

struct Reply { let status: Int, text: String; var captcha = false }

/**
 看不见的 TikTok 电脑版网页。所有接口都在它里面发：请求由网页自己的安全脚本签名，公共参数照抄网页自己发过的请求。
 */
@MainActor
final class Bridge: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    let web: WKWebView
    private var pending: [String: CheckedContinuation<String?, Never>] = [:]
    private var generation = 0
    /// 安全脚本已接管请求的那一代页面
    private var readyGeneration = -1
    private var failed = false
    private var rules = false
    private var crashes: [Date] = []

    /// 网页里带的账号信息（没登录时没有）和第一批视频
    private(set) var info: Json?
    var me: Json? { info?.obj("user") }

    override init() {
        let c = desktopConfiguration()
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1200, height: 800), configuration: c)
        super.init()
        web.customUserAgent = USER_AGENT
        web.navigationDelegate = self
        c.userContentController.add(self, name: "tl")
        c.userContentController.addUserScript(WKUserScript(source: Self.first, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        #if DEBUG
        web.isInspectable = true
        #endif
    }

    func reload() {
        generation += 1
        info = nil; failed = false
        let gen = generation
        Task {
            // 网页自己也想下图片和视频，和真正在放的抢网速，一律不给
            if !rules {
                let list = try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "quiet", encodedContentRuleList:
                    #"[{"trigger":{"url-filter":".*","resource-type":["image","media"]},"action":{"type":"block"}},{"trigger":{"url-filter":"/video/tos/"},"action":{"type":"block"}}]"#)
                if let list, !rules { rules = true; web.configuration.userContentController.add(list) }
            }
            guard gen == generation else { return }
            web.load(URLRequest(url: URL(string: "\(SITE)/foryou")!))
            try? await Task.sleep(for: .seconds(45))
            if gen == generation, readyGeneration != gen { failed = true; Log.note("page gen=\(gen) timeout") }
        }
    }

    // MARK: 网页回话

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let a = message.body as? [String], a.count == 2 else { return }
        finish(a[0], a[1])
    }
    private func finish(_ id: String, _ payload: String?) { pending.removeValue(forKey: id)?.resume(returning: payload) }
    private func answer(_ id: String, within seconds: Double, start: () -> Void) async -> String? {
        await withCheckedContinuation { k in
            pending[id] = k
            start()
            Task { [weak self] in try? await Task.sleep(for: .seconds(seconds)); self?.finish(id, nil) }
        }
    }

    // MARK: 页面

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let gen = generation, key = "ready-\(gen)"
        guard pending[key] == nil, readyGeneration != gen else { return }
        Task {
            let raw = await answer(key, within: 40) { web.evaluateJavaScript(Self.ready.replacingOccurrences(of: "%KEY%", with: key)) }
            guard gen == generation else { return }
            let o = raw.flatMap { Json(text: $0) }, ok = o?.flag("ok") == true
            Log.note("page gen=\(gen) ok=\(ok) first=\(o?.objs("items").count ?? 0) login=\(o?.obj("user") != nil) template=\(o?.str("from") ?? "-") \(o?.str("ms") ?? "-")ms")
            guard ok else { failed = true; return }
            await app.cookies.refresh()
            info = o
            readyGeneration = gen
        }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { broke(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { broke(error) }
    private func broke(_ e: any Error) {
        // -999 是被新的加载顶掉
        guard (e as NSError).code != NSURLErrorCancelled, readyGeneration != generation else { return }
        failed = true
        Log.note("page failed \((e as NSError).domain) \((e as NSError).code)")
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Log.note("page process ended")
        crashes = crashes.filter { $0.timeIntervalSinceNow > -60 } + [Date()]
        // 一分钟里连着没了好几次就先停，等下次要用时再开
        if crashes.count <= 3 { reload() } else { generation += 1; failed = true }
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy { sitePolicy(action.request.url) }

    func awaitReady(_ seconds: Double = 25) async -> Bool {
        if failed { reload() }
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if readyGeneration == generation { return true }
            if failed { return false }
            try? await Task.sleep(for: .milliseconds(80))
        }
        return false
    }

    /**
     在网页里发一个请求。写操作只发一次，结果不明也不自动重发。
     platform = 要不要带 device_platform，带错了会收到空回应。scope = 取的是网页，只要它自带数据里的这一块。
     anonymous = 不带登录信息：登录后请求会被分到账号所在的机房，有的机房没有翻译接口。
     */
    func request(_ method: String, _ path: String, _ params: [String: String], platform: Bool, body: [String: String]? = nil,
                 scope: String? = nil, anonymous: Bool = false) async -> Reply {
        guard await awaitReady() else { return Reply(status: -4, text: "") }
        let id = UUID().uuidString
        var args: [String: Any] = ["id": id, "method": method, "path": path, "platform": platform, "params": params]
        if let body { args["body"] = body }
        if let scope { args["scope"] = scope }
        if anonymous { args["anon"] = true }
        guard let data = try? JSONSerialization.data(withJSONObject: args), let json = String(data: data, encoding: .utf8) else { return Reply(status: -3, text: "") }
        let raw = await answer(id, within: 18) { web.evaluateJavaScript("window.__tl.send(\(json))") }
        guard let o = raw.flatMap({ Json(text: $0) }) else { return Reply(status: -3, text: "") }
        return Reply(status: o.num("s"), text: o.str("t") ?? "", captcha: o.flag("c"))
    }

    /// 写请求被拒后重开一次页面，下次操作就能用
    func rearm() async { reload(); _ = await awaitReady(15) }

    /// 网页打开时自己会要一批推荐，留一份给我们当第一页，省掉一次等待
    private static let first = """
    (() => {
      if (!/(^|\\.)tiktok\\.com$/.test(location.hostname)) return;
      try { performance.setResourceTimingBufferSize(3000) } catch (e) {}
      const f0 = window.fetch;
      window.fetch = function (input, init) {
        const r = f0.apply(this, arguments);
        const url = typeof input === 'string' ? input : (input && input.url) || '';
        if (!window.__tlFirst && url.includes('/api/recommend/item_list')) window.__tlFirst = r.then(x => x.clone().json()).catch(() => null);
        return r;
      };
    })()
    """

    private static let ready = """
    (async () => {
      if (window.__tl) return;
      const done = (id, s) => webkit.messageHandlers.tl.postMessage([id, s]);
      const COMMON = ['WebIdLastTime','aid','app_language','app_name','browser_language','browser_name','browser_online','browser_platform','browser_version','channel','cookie_enabled','data_collection_enabled','device_id','device_platform','focus_state','history_len','is_fullscreen','is_page_visible','odinId','os','priority_region','region','screen_height','screen_width','tz_name','user_is_login','verifyFp','webcast_language'];
      let scope = {};
      try { scope = JSON.parse(document.getElementById('__UNIVERSAL_DATA_FOR_REHYDRATION__').textContent).__DEFAULT_SCOPE__ } catch (e) {}
      const app = scope['webapp.app-context'] || {};
      let from = null;
      const ID = ['WebIdLastTime','device_id','odinId','user_is_login','verifyFp'];
      window.__tl = {
        send(a) {
          const u = new URL(a.path, location.origin);
          if (!a.scope) for (const k of COMMON) if (from.has(k) && (a.platform || k !== 'device_platform') && !(a.anon && ID.includes(k))) u.searchParams.set(k, from.get(k));
          for (const k in a.params) u.searchParams.set(k, a.params[k]);
          if (a.anon) {
            const stop = new AbortController(); setTimeout(() => stop.abort(), 12000);
            fetch(u.toString(), { method: a.method, credentials: 'omit', signal: stop.signal, headers: a.body ? { 'Content-Type': 'application/x-www-form-urlencoded' } : {}, body: a.body ? new URLSearchParams(a.body).toString() : undefined })
              .then(async r => done(a.id, JSON.stringify({ s: r.status, t: await r.text(), c: !!r.headers.get('bdturing-verify') })))
              .catch(() => done(a.id, JSON.stringify({ s: -1, t: '', c: false })));
            return;
          }
          const x = new XMLHttpRequest(); let sent = false;
          const fin = (s, t) => { if (sent) return; sent = true; let h = ''; try { h = (x.getAllResponseHeaders() || '').toLowerCase() } catch (e) {}
            if (a.scope && s === 200) { try { t = JSON.stringify(JSON.parse(new DOMParser().parseFromString(t, 'text/html').getElementById('__UNIVERSAL_DATA_FOR_REHYDRATION__').textContent).__DEFAULT_SCOPE__[a.scope] || null) } catch (e) { t = '' } }
            done(a.id, JSON.stringify({ s, t, c: h.includes('bdturing') })) };
          // 安全脚本偶尔会一直压着不回；写操作多等等，读取早点放弃
          setTimeout(() => { try { x.abort() } catch (e) {} fin(-3, '') }, a.method === 'GET' ? 9000 : 15000);
          x.open(a.method, u.toString()); x.withCredentials = true;
          if (a.method === 'POST') { x.setRequestHeader('Content-Type', 'application/x-www-form-urlencoded'); x.setRequestHeader('tt-csrf-token', app.csrfToken || ''); }
          x.onload = () => fin(x.status, x.responseText); x.onerror = () => fin(-1, '');
          x.send(a.body ? new URLSearchParams(a.body).toString() : null);
        }
      };
      const hooked = () => { try { return typeof window.byted_acrawler !== 'undefined' && !/native code/.test(XMLHttpRequest.prototype.send.toString()) } catch (e) { return false } };
      // 请求地址里已经带上签名，说明安全脚本接管好了，公共参数也照它的抄
      const seen = () => performance.getEntriesByType('resource').map(e => e.name).filter(u => /tiktok\\.com\\/api\\//.test(u) && u.includes('aid=') && u.includes('device_id=') && /X-(Bogus|Gnarly)=/.test(u));
      const t0 = Date.now(); let url = null;
      while (Date.now() - t0 < 22000) {
        const all = hooked() ? seen() : [];
        url = all.find(u => u.includes('/recommend/item_list')) || (Date.now() - t0 > 6000 ? all[0] : null);
        if (url) break;
        await new Promise(r => setTimeout(r, 120));
      }
      const user = app.user && app.user.uid ? { uid: app.user.uid, uniqueId: app.user.uniqueId, nickName: app.user.nickName, secUid: app.user.secUid, signature: app.user.signature, avatar: (app.user.avatarUri || [])[0] } : null;
      if (!url && !hooked()) { done('%KEY%', JSON.stringify({ ok: false, from: 'none ' + typeof window.byted_acrawler + ' ' + location.pathname, ms: String(Date.now() - t0) })); return; }
      // 网页自己没发过请求时，按网页给的编号自己拼一份
      from = url ? new URL(url).searchParams : new URLSearchParams({ WebIdLastTime: app.webIdCreatedTime || '', aid: '1988', app_language: app.language || 'en', app_name: 'tiktok_web', browser_language: navigator.language,
        browser_name: 'Mozilla', browser_online: 'true', browser_platform: navigator.platform, browser_version: navigator.appVersion, channel: 'tiktok_web', cookie_enabled: 'true', device_id: app.wid || '', device_platform: 'web_pc',
        odinId: app.odinId || '', os: 'mac', region: app.region || 'US', screen_height: screen.height, screen_width: screen.width, tz_name: Intl.DateTimeFormat().resolvedOptions().timeZone, user_is_login: String(!!user), webcast_language: app.language || 'en' });
      let items = scope['webapp.updated-items'] || [];
      if (!items.length && window.__tlFirst) items = ((await Promise.race([window.__tlFirst, new Promise(r => setTimeout(r, 1500))])) || {}).itemList || [];
      document.querySelectorAll('video,audio').forEach(v => { try { v.pause(); v.removeAttribute('src'); v.load(); } catch (e) {} });
      // 清空页面省电；清早了脚本装不全，请求会收到空回应，所以等到这里才清
      if (document.body) {
        document.body.replaceChildren();
        new MutationObserver(ms => ms.forEach(m => m.addedNodes.forEach(n => { if (n.nodeType === 1 && n.tagName !== 'SCRIPT' && n.tagName !== 'IFRAME') n.remove(); }))).observe(document.body, { childList: true });
      }
      document.querySelectorAll('style,link[rel=stylesheet]').forEach(e => e.remove());
      done('%KEY%', JSON.stringify({ ok: true, from: url ? new URL(url).pathname : 'context', ms: String(Date.now() - t0), user, items }));
    })(); 0
    """
}
