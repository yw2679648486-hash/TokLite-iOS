import Foundation

private func urls(_ o: Json?) -> [String] { (o?.arr("url_list") ?? []).compactMap { $0 as? String }.filter { $0.hasPrefix("http") } }

/// TikTok 网页的作品 JSON → Aweme
enum ItemParser {
    private static func usable(_ r: Json) -> Bool {
        let c = r.str("CodecType") ?? ""
        // 只要系统解码器放得了的：H.264 和 hvc1 封装的 H.265
        return (c.hasPrefix("h264") || c.hasPrefix("h265_hvc1")) && !links(r).isEmpty && res(r) > 0
    }
    /// 节点直链在前，要跳转的主站地址垫底
    private static func links(_ r: Json) -> [String] {
        let all = (r.obj("PlayAddr")?.arr("UrlList") ?? []).compactMap { $0 as? String }.filter { $0.hasPrefix("https") }
        return all.filter { !$0.contains("/aweme/v1/play/") } + all.filter { $0.contains("/aweme/v1/play/") }
    }
    private static func res(_ r: Json) -> Int { r.obj("PlayAddr").map { min($0.num("Width"), $0.num("Height")) } ?? 0 }
    private static func isHevc(_ r: Json) -> Bool { (r.str("CodecType") ?? "").hasPrefix("h265") }
    private static func score(_ r: Json) -> Double { Double(r.num("Bitrate")) * (isHevc(r) ? 1.4 : 1) }
    /// 横竖尺寸有零头（718、1276），归到标准档，免得选清晰度时对不上
    private static func tier(_ res: Int) -> Int { [2160, 1440, 1080, 720, 540, 480, 360].first { res >= $0 - 40 } ?? res }

    private static func gears(_ v: Json) -> [Gear] {
        Dictionary(grouping: v.objs("bitrateInfo").filter(usable)) { tier(res($0)) }.map { res, rs in
            let best = rs.max { score($0) < score($1) }
            let avc = rs.filter { !isHevc($0) }.max { score($0) < score($1) }
            return Gear(res: res, urls: best.map(links) ?? [], avc: avc.map(links) ?? [])
        }.sorted { $0.res > $1.res }
    }

    static func map(_ a: Json) -> Aweme? {
        guard let id = a.id("id") else { return nil }
        let v = a.obj("video") ?? Json([:])
        let images = (a.obj("imagePost")?.objs("images") ?? []).compactMap { x in
            (x.obj("imageURL")?.arr("urlList") ?? []).lazy.compactMap { $0 as? String }.first { $0.hasPrefix("http") }
        }
        let play = v.link("playAddr"), gears = gears(v)
        if images.isEmpty && play == nil && gears.isEmpty { return nil }
        let st = a.obj("statsV2") ?? a.obj("stats") ?? Json([:])
        let au = a.obj("author"), aus = a.obj("authorStatsV2") ?? a.obj("authorStats"), music = a.obj("music")
        let relation = au?.num("relation") ?? 0
        return Aweme(
            id: id, desc: a.str("desc") ?? "", width: v.num("width"), height: v.num("height"), seconds: Double(v.num("duration")),
            play: play, gears: gears, cover: v.link("originCover") ?? v.link("cover") ?? images.first, images: images,
            author: Author(name: au?.str("nickname") ?? "", handle: au?.str("uniqueId") ?? "", avatar: au?.link("avatarThumb"),
                           secUid: au?.id("secUid"), uid: au?.id("id"), follow: (1...2).contains(relation) ? relation : 0),
            publishedAt: a.num("createTime"), digg: st.num("diggCount"), comments: st.num("commentCount"),
            collects: st.num("collectCount"), shares: st.num("shareCount"),
            music: [music?.str("title"), music?.str("authorName")].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " - "),
            musicUrl: music?.link("playUrl"), digged: a.flag("digged"), collected: a.flag("collected"), isAd: a.flag("isAd"),
            authorStats: AuthorStats(followers: aus?.num("followerCount") ?? 0, following: aus?.num("followingCount") ?? 0,
                                     likes: aus?.num("heartCount") ?? 0, works: aus?.num("videoCount") ?? 0),
            lang: a.str("textLanguage"))
    }

    /// 直播卡片没有视频地址，map 会跳过
    static func list(_ l: [Json]) -> [Aweme] { l.compactMap(map) }
}

/// 主页网页里带的作者资料
enum ProfileParser {
    static func map(_ d: Json) -> Profile? {
        guard let info = d.obj("userInfo"), let u = info.obj("user"), let sec = u.id("secUid") else { return nil }
        let st = info.obj("statsV2") ?? info.obj("stats") ?? Json([:]), r = u.num("relation")
        return Profile(name: u.str("nickname") ?? "", handle: u.str("uniqueId") ?? "", avatar: u.link("avatarMedium") ?? u.link("avatarThumb"),
                       signature: u.str("signature") ?? "", secUid: sec, uid: u.id("id") ?? "", followers: st.num("followerCount"),
                       following: st.num("followingCount"), likes: max(st.num("heartCount"), st.num("heart")), works: st.num("videoCount"),
                       follow: (1...2).contains(r) ? r : 0)
    }
}

enum CommentParser {
    private static func image(_ o: Json?) -> (url: String, w: Int, h: Int)? {
        guard let o, let u = urls(o).first else { return nil }
        return (u, o.num("width"), o.num("height"))
    }

    static func map(_ c: Json) -> Comment? {
        guard let id = c.id("cid") else { return nil }
        let u = c.obj("user")
        var images: [CommentImage] = c.objs("image_list").compactMap { x in
            guard let m = image(x.obj("medium_url")) ?? image(x.obj("thumb_url")) ?? image(x.obj("crop_url")) ?? image(x.obj("origin_url")) else { return nil }
            let o = image(x.obj("origin_url")) ?? m
            return CommentImage(thumb: m.url, full: o.url, width: o.w > 0 ? o.w : m.w, height: o.h > 0 ? o.h : m.h)
        }
        if let s = c.obj("sticker"), let still = image(s.obj("static_url")) ?? image(s.obj("animate_url")) {
            let anim = image(s.obj("animate_url")) ?? still
            images.append(CommentImage(thumb: anim.url, full: anim.url, width: s.num("width") > 0 ? s.num("width") : still.w, height: s.num("height") > 0 ? s.num("height") : still.h))
        }
        let to = c.id("reply_to_reply_id") == nil ? nil : c.str("reply_to_username")
        return Comment(id: id, text: c.str("text") ?? "", name: u?.str("nickname") ?? "", handle: u?.str("unique_id") ?? "",
                       avatar: urls(u?.obj("avatar_thumb")).first, sec: u?.id("sec_uid"), uid: u?.id("uid"), digg: c.num("digg_count"),
                       digged: c.flag("user_digged"), time: c.num("create_time"), replies: c.num("reply_comment_total"), images: images,
                       replyToName: to?.isEmpty == false ? to : nil, lang: c.str("comment_language"))
    }

    static func page(_ d: Json) -> Page<Comment> {
        var seen = Set<String>()
        return Page(items: d.objs("comments").compactMap(map).filter { seen.insert($0.id).inserted },
                    cursor: String(d.num("cursor")), hasMore: d.flag("has_more"), total: d.num("total"))
    }
}
