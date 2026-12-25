import Foundation

/// 可以去放的一个地址；avc = H.264
struct Source: Equatable { let url: String; let avc: Bool }

extension Aweme {
    /// 按清晰度上限挑一档，再排出备用地址：H.265 都放不了时用同档的 H.264，最后是默认地址
    func sources(_ maxRes: Int) -> [Source] {
        func pick(_ l: [Gear]) -> Gear? { l.first { maxRes == 0 || $0.res <= maxRes } ?? l.last }
        let main = pick(gears).map { g in g.urls.map { Source(url: $0, avc: g.avc.contains($0)) } } ?? []
        let backup = pick(gears.filter { !$0.avc.isEmpty })?.avc.map { Source(url: $0, avc: true) } ?? []
        var seen = Set<String>()
        return (main + backup + (play.map { [Source(url: $0, avc: true)] } ?? [])).filter { seen.insert($0.url).inserted }
    }
}

/// 放完以后去哪一条；nil = 留在这条重放（连播关着、正在写评论、或者后面还没有）
func nextPage(from: Int, last: Int, autoNext: Bool, hold: Bool) -> Int? {
    autoNext && !hold && from + 1 <= last ? from + 1 : nil
}

// MARK: 显示

func short(_ n: Int) -> String {
    func cut(_ v: Double, _ unit: String) -> String {
        let s = String(format: "%.1f", v)
        return (s.hasSuffix(".0") ? String(s.dropLast(2)) : s) + unit
    }
    if n >= 100_000_000 { return cut(Double(n) / 1e8, "亿") }
    if n >= 10_000 { return cut(Double(n) / 1e4, "万") }
    return String(n)
}

func ago(_ seconds: Int, now: Date = Date()) -> String {
    guard seconds > 0 else { return "" }
    let d = Int(now.timeIntervalSince1970) - seconds
    if d < 60 { return "刚刚" }
    if d < 3600 { return "\(d / 60)分钟前" }
    if d < 86400 { return "\(d / 3600)小时前" }
    if d < 86400 * 7 { return "\(d / 86400)天前" }
    let c = Calendar.current.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(seconds)))
    let day = "\(c.month ?? 1)-\(c.day ?? 1)"
    return d < 86400 * 330 ? day : "\(c.year ?? 0)-\(day)"
}

func clock(_ seconds: Double) -> String {
    let s = seconds.isFinite ? max(0, Int(seconds)) : 0
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
}

func resName(_ v: Int) -> String { v == 0 ? "最高清" : "\(v)P" }

/// 逗号隔开的名单里有没有、加上或去掉
func listHas(_ list: String, _ name: String) -> Bool { list.split(separator: ",").contains { $0 == name } }
func listFlip(_ list: String, _ name: String) -> String {
    var l = list.split(separator: ",").map(String.init)
    if let i = l.firstIndex(of: name) { l.remove(at: i) } else { l.append(name) }
    return l.joined(separator: ",")
}

// MARK: 翻译

/// 要翻的一段：lang 是 TikTok 标的语言，不一定准
struct Foreign: Hashable { let text: String; let lang: String? }

struct TranslateTarget { let code: String, title: String, english: String
    static let all = [TranslateTarget(code: "zh-Hans", title: "简体中文", english: "Simplified Chinese"),
                      TranslateTarget(code: "zh-Hant", title: "繁體中文", english: "Traditional Chinese"),
                      TranslateTarget(code: "ja", title: "日本語", english: "Japanese"),
                      TranslateTarget(code: "en", title: "English", english: "English"),
                      TranslateTarget(code: "ko", title: "한국어", english: "Korean")]
}

private func base(_ s: String) -> String { String(s.lowercased().prefix { $0 != "-" && $0 != "_" }) }

/// 要不要翻；要翻就给出原文语言（空 = 让对方自己认），不用翻返回 nil
func sourceLang(_ f: Foreign, _ target: String) -> String? {
    let t = f.text.replacingOccurrences(of: #"https?://\S+|[@#]\S+"#, with: " ", options: .regularExpression)
    guard t.contains(where: \.isLetter) else { return nil }
    var han = 0, other = 0
    for u in t.unicodeScalars {
        switch u.value {
        case 0x3005, 0x3007, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF: han += 1
        case 0x3041...0x309F, 0x30A1...0x30FA, 0x31F0...0x31FF, 0xFF66...0xFF9F, 0x1100...0x11FF, 0x3131...0x318E, 0xAC00...0xD7A3: other += 1
        default: break
        }
    }
    let tagged = f.lang.map(base) ?? ""
    let lang = (2...3).contains(tagged.count) && tagged != "un" && tagged != "und" ? tagged : ""
    if base(target) == "zh" {
        if han > 0 && other == 0 && (lang == "zh" || lang.isEmpty) { return nil }
        // 标成中文但一个汉字都没有，是标错了
        return lang == "zh" ? "" : lang
    }
    return lang == base(target) ? nil : lang
}

/// 简介去掉话题标签
func plain(_ desc: String) -> String {
    desc.replacingOccurrences(of: #"#\S+"#, with: "", options: .regularExpression)
        .replacingOccurrences(of: " {2,}", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
}

/// 和原文一样、或者翻成了一串标点，都当没有译文
func tidy(_ source: String, _ out: String) -> String {
    let t = out.trimmingCharacters(in: .whitespacesAndNewlines)
    func bare(_ s: String) -> String { s.filter { !$0.isWhitespace }.lowercased() }
    return !t.contains(where: { $0.isLetter || $0.isNumber }) || bare(t) == bare(source) ? "" : t
}

/// 自己的翻译 API 回来的内容
func parseOwn(_ content: String, count: Int) throws -> [String] {
    guard let a = content.firstIndex(of: "{"), let b = content.lastIndex(of: "}"), a < b, let o = Json(text: String(content[a...b])) else {
        throw ApiError(.rejected, "返回里没有译文")
    }
    let t = o.arr("t")
    guard t.count == count else { throw ApiError(.rejected, "译文条数对不上") }
    return t.map { $0 as? String ?? "" }
}
