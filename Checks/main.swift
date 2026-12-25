import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) { if !ok { failures += 1; print("✗ 第 \(line) 行：\(what)") } }
func same<T: Equatable>(_ a: T, _ b: T, _ what: String = "", line: Int = #line) { check(a == b, "\(what) 应为 \(a)，实际 \(b)", line: line) }

same(4, nextPage(from: 3, last: 9, autoNext: true, hold: false)); same(nil, nextPage(from: 3, last: 9, autoNext: true, hold: true), "写评论时不换")
same(nil, nextPage(from: 3, last: 9, autoNext: false, hold: false)); same(nil, nextPage(from: 9, last: 9, autoNext: true, hold: false))

func gear(_ codec: String, _ w: Int, _ h: Int, _ rate: Int, _ tag: String) -> String {
    #"{"CodecType":"\#(codec)","Bitrate":\#(rate),"PlayAddr":{"Width":\#(w),"Height":\#(h),"UrlList":["https://www.tiktok.com/aweme/v1/play/?v=\#(tag)","https://v16.tiktok.com/\#(tag)"]}}"#
}
let a = ItemParser.map(Json(text: #"{"id":"1","desc":"d","author":{"nickname":"n","uniqueId":"u","id":"9","secUid":"s","relation":-1},"stats":{"diggCount":5},"statsV2":{"diggCount":"12000"},"video":{"width":1080,"height":1920,"duration":9,"playAddr":"https://v16.tiktok.com/def","bitrateInfo":[\#(gear("h265_hvc1", 1080, 1920, 1800, "a")),\#(gear("h264", 1080, 1920, 2000, "b")),\#(gear("h266_bvc2", 1080, 1920, 9000, "c")),\#(gear("h264", 1276, 718, 900, "d"))]}}"#)!)!
same([1080, 720], a.gears.map(\.res), "解不了的编码不要，零头归到标准档")
same("https://v16.tiktok.com/a", a.gears[0].urls[0]); same("https://v16.tiktok.com/b", a.gears[0].avc[0])
same(12000, a.digg); same(9, a.seconds); same(0, a.author.follow)
same("https://v16.tiktok.com/d", a.sources(720)[0].url); same(true, a.sources(720)[0].avc)
same("https://v16.tiktok.com/def", a.sources(1080).last!.url)
same("https://v16.tiktok.com/b", a.sources(1080).first { $0.avc }!.url, "H.265 放不了时换同档 H.264")
check(ItemParser.map(Json(text: #"{"id":"1"}"#)!) == nil, "没有视频的跳过"); check(Json(text: "blocked") == nil && Json(text: "") == nil, "不是 JSON")

let p = CommentParser.page(Json(text: #"{"comments":[{"cid":"11","text":"好","digg_count":3,"reply_comment_total":2,"user":{"nickname":"u","uid":"7"},"image_list":[{"origin_url":{"url_list":["https://a/o"],"width":10,"height":20},"medium_url":{"url_list":["https://a/m"]}}]},{"cid":"0"},{"cid":"12","reply_id":"11","reply_to_reply_id":"0","reply_to_username":"x"}],"cursor":20,"has_more":1,"total":99}"#)!)
same(["11", "12"], p.items.map(\.id)); same("https://a/o", p.items[0].images[0].full); same(20, p.items[0].images[0].height)
same(nil, p.items[1].replyToName, "直接回复楼主不写「回复 某人」"); check(p.hasMore, "还有"); same("20", p.cursor); same(99, p.total)

func lang(_ t: String, _ l: String?, _ to: String = "zh-Hans") -> String? { sourceLang(Foreign(text: t, lang: l), to) }
same(nil, lang("这个好看", "zh")); same(nil, lang("太厉害了", nil)); same("ja", lang("カッコいい", "ja")); same("ja", lang("最高", "ja"), "汉字写的日语也要翻")
same("", lang("yuji fan", "zh"), "标错成中文的英文"); same(nil, lang("😂😂 @bob #fyp 123", "en")); same(nil, lang("カッコいい", "ja", "ja"))
same("en", lang("nice", "en", "ja")); same("", lang("nice", "un"))
same("", tidy("虎杖短気", " , , , .")); same("", tidy("Yuji Win", "yuji win")); same("赢了", tidy("win", " 赢了\n"))
same("Best cake ever", plain("Best cake #food  ever #fyp"))
same(["一", "二"], (try? parseOwn("```{\"t\":[\"一\",\"二\"]}```", count: 2)) ?? []); check((try? parseOwn("{\"t\":[\"一\"]}", count: 2)) == nil, "条数不对要报错")

let pr = ProfileParser.map(Json(text: #"{"userInfo":{"user":{"id":"7","uniqueId":"u","nickname":"n","secUid":"s","relation":1,"signature":"hi"},"statsV2":{"followerCount":"98225239","heartCount":"5","videoCount":"0"}}}"#)!)!
same(98225239, pr.followers); same(0, pr.works); same(1, pr.follow); check(ProfileParser.map(Json(text: #"{"statusCode":10221}"#)!) == nil, "没有资料")

same("9999", short(9999)); same("1万", short(10000)); same("14.4万", short(144_000)); same("1.2亿", short(123_000_000))
same("00:05", clock(5.9)); same("1:01:01", clock(3661)); same("00:00", clock(.nan))
same("3分钟前", ago(1_000_000, now: Date(timeIntervalSince1970: 1_000_200)))
same("A,B", listFlip("A", "B")); same("B", listFlip("A,B", "A")); check(listHas("A,B", "B") && !listHas("AB", "A"), "名单")
same("a%20b%26%E4%B8%AD", enc("a b&中"))

print(failures == 0 ? "全部通过" : "\(failures) 项失败")
exit(failures == 0 ? 0 : 1)
