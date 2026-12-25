import Foundation

struct Author: Equatable {
    var name = "", handle = ""
    var avatar: String?, secUid: String?, uid: String?
    var follow = 0
}

/// 一档清晰度：urls 是默认挑的文件（前面的先试），avc 是这一档的 H.264 文件
struct Gear: Equatable { let res: Int; let urls: [String]; let avc: [String] }

struct AuthorStats: Equatable { var followers = 0, following = 0, likes = 0, works = 0 }

struct Aweme: Identifiable, Equatable {
    let id: String
    var desc = ""
    var width = 0, height = 0
    var seconds = 0.0
    var play: String?
    var gears: [Gear] = []
    var cover: String?
    var images: [String] = []
    var author = Author()
    var publishedAt = 0
    var digg = 0, comments = 0, collects = 0, shares = 0
    var music = ""
    var musicUrl: String?
    var digged = false, collected = false, isAd = false
    var authorStats = AuthorStats()
    /// TikTok 标的简介语言
    var lang: String?

    var isGallery: Bool { !images.isEmpty }
    var shareUrl: String { "\(SITE)/@\(author.handle)/\(isGallery ? "photo" : "video")/\(id)" }
    static func == (a: Aweme, b: Aweme) -> Bool { a.id == b.id }
}

struct CommentImage: Equatable { let thumb: String, full: String; let width: Int, height: Int }

struct Comment: Identifiable, Equatable {
    let id: String
    var text = "", name = "", handle = ""
    var avatar: String?, sec: String?, uid: String?
    var digg = 0
    var digged = false
    var time = 0, replies = 0
    var images: [CommentImage] = []
    /// 楼中楼：回复的是同一楼里的谁；直接回复楼主时为空
    var replyToName: String?
    var lang: String?
}

struct Page<T> {
    var items: [T]
    var cursor: String
    var hasMore: Bool
    var total = 0
}

struct Profile: Equatable {
    var name = "", handle = ""
    var avatar: String?
    var signature = "", secUid = "", uid = ""
    var followers = 0, following = 0, likes = 0, works = 0, follow = 0
}

/// TikTok 没给内容的原因，决定界面上给什么按钮
struct ApiError: LocalizedError {
    enum Kind { case network, blocked, login, rejected }
    let kind: Kind
    let message: String
    init(_ kind: Kind, _ message: String) { self.kind = kind; self.message = message }
    var errorDescription: String? { message }
}

extension Error {
    var asApi: ApiError { self as? ApiError ?? ApiError(.network, "网络连接失败") }
}
