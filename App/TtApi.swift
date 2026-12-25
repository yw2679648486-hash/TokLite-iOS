import Foundation

/// TikTok 网页接口，全部经隐藏网页发出
@MainActor
final class TtApi {
    typealias Params = [String: String]
    private var asked = 0
    private var usedFirst: Int?

    private func call(_ method: String, _ path: String, _ params: Params, platform: Bool, body: Params? = nil, scope: String? = nil,
                      anonymous: Bool = false) async -> (Reply, Json?) {
        let t0 = Date()
        let r = await app.bridge.request(method, path, params, platform: platform, body: body, scope: scope, anonymous: anonymous)
        let d = await Self.parse(r.text)
        // 主页地址里有用户名，不记
        Log.note("\(method) \(scope == nil ? path : "/@…") http=\(r.status) len=\(r.text.count) code=\(d.map { String($0.code) } ?? "-") captcha=\(r.captcha) \(Int(Date().timeIntervalSince(t0) * 1000))ms")
        return (r, d)
    }
    nonisolated private static func parse(_ text: String) async -> Json? { Json(text: text) }
    nonisolated private static func awemes(_ d: Json, _ key: String = "itemList") async -> [Aweme] { ItemParser.list(d.objs(key)) }

    /// 偶尔会收到空回应，隔一会儿再要一次；第二次换一种带法（有没有 device_platform，各接口、各账号要求不一样）
    private func read(_ path: String, _ params: Params, platform: Bool = true) async throws -> Json {
        var last = Reply(status: -1, text: "")
        for n in 0...2 {
            if n > 0 { try? await Task.sleep(for: .milliseconds(600)) }
            let (r, d) = await call("GET", path, params, platform: n == 1 && last.status == 200 ? !platform : platform)
            if r.status == 200, let d { return try checked(d) }
            last = r
            if r.captcha || n == 1 && r.status != 200 || r.status == -4 { break }
        }
        if last.captcha { throw ApiError(.blocked, "TikTok 要求安全验证") }
        if last.status == 200 {
            throw app.cookies.loggedIn ? ApiError(.blocked, "TikTok 没有返回内容，可能需要在网页里过一次验证") : ApiError(.login, "TikTok 没给游客看这里，登录后再试")
        }
        throw ApiError(.network, last.status == -4 ? "没能连上 TikTok，请检查网络" : "网络连接失败")
    }

    private func checked(_ d: Json) throws -> Json {
        switch d.code {
        case 0: return d
        case 8: throw ApiError(.login, "请先登录 TikTok")
        default: throw ApiError(.rejected, d.id("status_msg") ?? d.id("statusMsg") ?? "TikTok 返回了错误 \(d.code)")
        }
    }

    private func requireLogin() async throws {
        if !app.cookies.loggedIn { await app.cookies.refresh() }
        guard app.cookies.loggedIn else { throw ApiError(.login, "请先登录 TikTok") }
    }

    // MARK: 读取

    func recommend() async throws -> [Aweme] {
        // 网页自带的第一批直接用，打开就能看
        if await app.bridge.awaitReady(), let info = app.bridge.info, usedFirst != app.nav.session {
            usedFirst = app.nav.session
            let l = await Self.awemes(info, "items")
            if !l.isEmpty { asked += l.count; return l }
        }
        let d = try await read("/api/recommend/item_list/", ["count": "8", "from_page": "fyp", "pullType": asked == 0 ? "1" : "2", "itemID": "",
            "coverFormat": "2", "isNonPersonalized": "false", "vv_count": "\(asked)", "vv_count_fyp": "\(asked)"])
        let l = await Self.awemes(d)
        asked += l.count
        return l
    }

    private func page(_ d: Json, _ key: String = "itemList") async -> Page<Aweme> {
        Page(items: await Self.awemes(d, key).filter { !$0.isAd }, cursor: d.str("cursor") ?? "0", hasMore: d.flag("hasMore") || d.flag("has_more"))
    }

    func following(_ cursor: String) async throws -> Page<Aweme> {
        try await requireLogin()
        return await page(try await read("/api/following/item_list/", ["cursor": cursor, "count": "10", "level": "1", "pullType": cursor == "0" ? "1" : "2",
            "coverFormat": "2", "from_page": "following"]))
    }

    // 评论接口带上 device_platform 会收到空回应
    func comments(_ id: String, _ cursor: String) async throws -> Page<Comment> {
        CommentParser.page(try await read("/api/comment/list/", ["aweme_id": id, "cursor": cursor, "count": "20"], platform: false))
    }
    func replies(_ id: String, _ comment: String, _ cursor: String) async throws -> Page<Comment> {
        CommentParser.page(try await read("/api/comment/list/reply/", ["item_id": id, "comment_id": comment, "cursor": cursor, "count": "10"], platform: false))
    }

    private func shelf(_ sec: String, _ cursor: String) -> Params { ["secUid": sec, "count": "16", "cursor": cursor, "coverFormat": "2", "from_page": "user"] }

    /// 作者的作品，从新到旧，游标是时间（毫秒）。网页自己用的 /api/post/item_list/ 经常不给内容（要验证或空回应），这个接口不挑；它也拿不到时再试那个。
    func works(_ sec: String, _ cursor: String) async throws -> Page<Aweme> {
        if cursor.hasPrefix("post:") { return try await posts(sec, String(cursor.dropFirst(5))) }
        var at = Int(cursor).flatMap { $0 > 0 ? $0 : nil } ?? Int(Date().timeIntervalSince1970 * 1000)
        do {
            for _ in 0..<2 {
                let d = try await read("/api/creator/item_list/", ["secUid": sec, "count": "15", "cursor": "\(at)", "type": "1"])
                let more = d.flag("hasMorePrevious")
                if let oldest = d.objs("itemList").map({ $0.num("createTime") }).filter({ $0 > 0 }).min() {
                    var p = await page(d)
                    p.cursor = "\(oldest * 1000 < at ? oldest * 1000 : at - 86_400_000)"; p.hasMore = more
                    return p
                }
                if !more { break }
                // 偶尔有一段是空的，往前跳一周再要
                at -= 7 * 86_400_000
            }
            return Page(items: [], cursor: "\(at)", hasMore: false)
        } catch {
            if cursor != "0" || error.asApi.kind == .network { throw error }
            return try await posts(sec, "0")
        }
    }
    private func posts(_ sec: String, _ cursor: String) async throws -> Page<Aweme> {
        var q = shelf(sec, cursor); q["post_item_list_request_type"] = "0"; q["needPinnedItemIds"] = "true"
        var p = await page(try await read("/api/post/item_list/", q))
        p.cursor = "post:\(p.cursor)"
        return p
    }

    /// 主页网页里带的资料：粉丝数、简介、有没有关注
    func profile(_ handle: String) async -> Profile? {
        guard !handle.isEmpty, await app.bridge.awaitReady() else { return nil }
        return await call("GET", "/@\(handle)", [:], platform: false, scope: "webapp.user-detail").1.flatMap(ProfileParser.map)
    }

    /// TikTok 自带的翻译；多行一起发时整段要是同一种语言。
    /// 美国机房的账号带着登录信息发会收到一个网页，翻译也用不着账号，所以不带
    func translate(_ text: String, from: String, to: String) async throws -> String {
        var body = ["content": text, "trg_lang": to, "scene": "2"]
        if !from.isEmpty { body["src_lang"] = from }
        let (r, d) = await call("POST", "/aweme/v1/content/translation/", [:], platform: true, body: body, anonymous: true)
        guard r.status == 200 else { throw ApiError(.network, "连不上 TikTok 翻译（\(r.status)）") }
        guard let d else { throw ApiError(.network, "TikTok 没有返回译文") }
        guard d.code == 0 else { throw ApiError(.network, "TikTok 返回错误 \(d.code)") }
        guard let t = d.str("translated_content") else { throw ApiError(.network, "没有译文") }
        return t
    }

    func liked(_ sec: String, _ cursor: String) async throws -> Page<Aweme> { await page(try await read("/api/favorite/item_list/", shelf(sec, cursor))) }
    func collected(_ sec: String, _ cursor: String) async throws -> Page<Aweme> { await page(try await read("/api/user/collect/item_list/", shelf(sec, cursor))) }

    /// 自己的账号；粉丝数这些另外从主页网页取
    func me() async throws -> Profile {
        try await requireLogin()
        guard await app.bridge.awaitReady() else { throw ApiError(.network, "没能连上 TikTok，请检查网络") }
        guard let u = app.bridge.me else { throw ApiError(.login, "请先登录 TikTok") }
        return Profile(name: u.str("nickName") ?? "", handle: u.str("uniqueId") ?? "", avatar: u.link("avatar"), signature: u.str("signature") ?? "",
                       secUid: u.str("secUid") ?? "", uid: u.id("uid") ?? "")
    }

    /// 游标是「偏移|search_id」：第二页起要带上第一页的 search_id
    func search(_ word: String, _ cursor: String) async throws -> Page<Aweme> {
        let parts = cursor.split(separator: "|", maxSplits: 1).map(String.init), sid = parts.count > 1 ? parts[1] : ""
        var q = ["keyword": word, "offset": parts.first ?? "0", "count": "12", "from_page": "search"]
        if !sid.isEmpty { q["search_id"] = sid }
        let d = try await read("/api/search/item/full/", q)
        var p = await page(d, "item_list")
        p.cursor = "\(p.cursor)|\(sid.isEmpty ? d.obj("log_pb")?.str("impr_id") ?? "" : sid)"
        return p
    }
    func suggest(_ word: String) async throws -> [String] { try await read("/api/search/general/sug/", ["keyword": word]).objs("sug_list").compactMap { $0.str("content") } }

    // MARK: 写操作

    private func write(_ path: String, _ params: Params) async throws -> Json {
        try await requireLogin()
        let (r, d) = await call("POST", path, params, platform: true)
        if r.captcha && d?.code != 0 { throw ApiError(.blocked, "TikTok 要求安全验证") }
        if r.status == 403 { await app.bridge.rearm(); throw ApiError(.network, "TikTok 拒绝了这次操作，请再点一次") }
        // 空回应 = 不知道有没有生效，不自动重发
        guard r.status == 200, let d else { throw ApiError(.network, "没有收到 TikTok 的确认，请稍后查看是否生效") }
        return try checked(d)
    }

    func like(_ a: Aweme, _ on: Bool) async throws { _ = try await write("/api/commit/item/digg/", ["aweme_id": a.id, "type": on ? "1" : "0"]) }
    func collect(_ a: Aweme, _ on: Bool) async throws {
        _ = try await write("/api/item/collect/", ["itemId": a.id, "secUid": a.author.secUid ?? "", "action": on ? "1" : "2", "from_page": "video"])
    }
    func follow(_ a: Author, _ on: Bool) async throws {
        let t = on ? "1" : "0"
        _ = try await write("/api/commit/follow/user/", ["user_id": a.uid ?? "", "sec_user_id": a.secUid ?? "", "type": t, "action_type": t,
            "channel_id": "0", "from": "18", "fromWeb": "1", "from_pre": "0"])
    }
    func likeComment(_ aweme: String, _ cid: String, _ on: Bool) async throws {
        _ = try await write("/api/comment/digg/", ["aweme_id": aweme, "cid": cid, "digg_type": on ? "1" : "2"])
    }
    func publish(_ aweme: String, _ text: String, thread: String?, replyTo: String?) async throws -> Comment {
        var q = ["aweme_id": aweme, "text": text, "text_extra": "[]"]
        if let thread { q["reply_id"] = thread; q["reply_to_reply_id"] = replyTo ?? "0" }
        guard let c = try await write("/api/comment/publish/", q).obj("comment").flatMap(CommentParser.map) else {
            throw ApiError(.network, "没有收到 TikTok 的确认，请稍后查看是否发出")
        }
        return c
    }
}
