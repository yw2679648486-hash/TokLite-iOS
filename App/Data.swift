import Foundation
import Observation

/// 一串可以往下刷的作品：推荐、关注、搜索结果、主页作品都用它
@MainActor @Observable
final class VideoFeed {
    private(set) var items: [Aweme] = []
    private(set) var loading = false
    private(set) var error: ApiError?
    private(set) var hasMore = true
    /// 刷到第几条、那条看到哪里：切走再回来接着看
    @ObservationIgnored var index = 0
    @ObservationIgnored var resume: (id: String, at: Double)?
    @ObservationIgnored private var cursor = "0"
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let load: @MainActor (String) async throws -> Page<Aweme>

    init(_ load: @escaping @MainActor (String) async throws -> Page<Aweme>) { self.load = load }

    func more() {
        guard !loading, hasMore else { return }
        loading = true; error = nil
        let gen = generation
        Task {
            do {
                // 一整页都是看过的或被过滤掉时接着要下一页，最多三次
                for _ in 0..<3 {
                    let p = try await load(cursor)
                    guard gen == generation else { return }
                    cursor = p.cursor; hasMore = p.hasMore
                    var known = Set(items.map(\.id))
                    let fresh = p.items.filter { known.insert($0.id).inserted }
                    items += fresh
                    if !fresh.isEmpty || !hasMore { break }
                }
            } catch { if gen == generation { self.error = error.asApi } }
            if gen == generation { loading = false }
        }
    }

    func clear() {
        generation += 1
        items = []; cursor = "0"; hasMore = true; index = 0; resume = nil; loading = false; error = nil
    }
    func refresh() { clear(); more() }
}

/// 一楼里的回复
@MainActor @Observable
final class ReplyThread {
    var items: [Comment] = []
    var hasMore = true
    var loading = false
    var expanded = false
    @ObservationIgnored var cursor = "0"
}

/// thread = 一级评论编号；target = 楼中楼里被回复的那条，直接回复楼主时为空
struct ReplyTarget: Equatable { let thread: String; let target: String?; let name: String }

/// 一条作品的评论区
@MainActor @Observable
final class CommentThread {
    let awemeId: String
    var items: [Comment] = []
    var total: Int
    var hasMore = true
    var loading = false
    /// 第一页回来过没有
    var loaded = false
    var error: ApiError?
    var replies: [String: ReplyThread] = [:]
    var liked: [String: Bool] = [:]
    /// 没发出去的草稿跟着这条作品走，不会串到下一条视频
    var draft = ""
    var replyTo: ReplyTarget?
    @ObservationIgnored private var cursor = "0"

    init(_ id: String, _ count: Int) { awemeId = id; total = count }

    func more() {
        guard !loading, hasMore else { return }
        loading = true; error = nil
        Task {
            do {
                let p = try await app.api.comments(awemeId, cursor)
                var known = Set(items.map(\.id))
                let fresh = p.items.filter { known.insert($0.id).inserted }
                items += fresh
                app.translator.comments(fresh)
                if p.total > 0 { total = p.total }
                // 游标没动或者整页都见过，再拉也是同一页
                hasMore = p.hasMore && p.cursor != cursor && (!fresh.isEmpty || p.items.isEmpty)
                cursor = p.cursor
                loaded = true
            } catch { self.error = error.asApi }
            loading = false
        }
    }

    func moreReplies(_ id: String) {
        let t = replies[id] ?? ReplyThread()
        replies[id] = t
        t.expanded = true
        guard !t.loading, t.hasMore else { return }
        t.loading = true
        app.nav.attempt { [awemeId] in
            defer { t.loading = false }
            let p = try await app.api.replies(awemeId, id, t.cursor)
            var known = Set(t.items.map(\.id))
            let fresh = p.items.filter { known.insert($0.id).inserted }
            t.items += fresh
            app.translator.comments(fresh)
            t.hasMore = p.hasMore && p.cursor != t.cursor
            t.cursor = p.cursor
        }
    }
}

/// 最近看过的几十条作品的评论，划回去不用重新拉
@MainActor
final class CommentStore {
    private var map: [String: CommentThread] = [:]
    private var order: [String] = []
    func of(_ a: Aweme) -> CommentThread {
        if let t = map[a.id] { return t }
        let t = CommentThread(a.id, a.comments)
        map[a.id] = t; order.append(a.id)
        if order.count > 40 { map[order.removeFirst()] = nil }
        return t
    }
}

/// 点赞、收藏、关注的本机状态：先变界面，TikTok 没认再退回去。各页面共用，同一条作品处处一致。
@MainActor @Observable
final class Social {
    private var likes: [String: Bool] = [:]
    private var collects: [String: Bool] = [:]
    private var follows: [String: Bool] = [:]

    func isLiked(_ a: Aweme) -> Bool { likes[a.id] ?? a.digged }
    func likeCount(_ a: Aweme) -> Int { a.digg + (isLiked(a) ? 1 : 0) - (a.digged ? 1 : 0) }
    func isCollected(_ a: Aweme) -> Bool { collects[a.id] ?? a.collected }
    func collectCount(_ a: Aweme) -> Int { a.collects + (isCollected(a) ? 1 : 0) - (a.collected ? 1 : 0) }
    func isFollowed(_ a: Author) -> Bool { a.uid.flatMap { follows[$0] } ?? (a.follow != 0) }

    private func flip(_ path: ReferenceWritableKeyPath<Social, [String: Bool]>, _ key: String, _ to: Bool, _ send: @escaping () async throws -> Void) {
        let before = self[keyPath: path][key]
        self[keyPath: path][key] = to
        app.nav.attempt { do { try await send() } catch { self[keyPath: path][key] = before; throw error } }
    }
    func like(_ a: Aweme, _ on: Bool) { flip(\.likes, a.id, on) { try await app.api.like(a, on) } }
    func collect(_ a: Aweme, _ on: Bool) { flip(\.collects, a.id, on) { try await app.api.collect(a, on) } }
    func follow(_ a: Author, _ on: Bool) { if let id = a.uid { flip(\.follows, id, on) { try await app.api.follow(a, on) } } }
    func reset() { likes = [:]; collects = [:]; follows = [:] }
}
