import Foundation

let SITE = "https://www.tiktok.com"

/// 接口返回的 JSON 对象。同一个字段有时是数字有时是字符串，类型对不上一律当没有。
struct Json {
    let d: [String: Any]
    init(_ d: [String: Any]) { self.d = d }
    init?(text: String) {
        guard let data = text.data(using: .utf8), !data.isEmpty,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        d = o
    }

    func has(_ k: String) -> Bool { d[k] != nil }
    func obj(_ k: String) -> Json? { (d[k] as? [String: Any]).map { Json($0) } }
    func arr(_ k: String) -> [Any] { d[k] as? [Any] ?? [] }
    func objs(_ k: String) -> [Json] { arr(k).compactMap { ($0 as? [String: Any]).map { Json($0) } } }
    func str(_ k: String) -> String? {
        if let s = d[k] as? String { return s }
        return (d[k] as? NSNumber)?.stringValue
    }
    func num(_ k: String) -> Int {
        if let s = d[k] as? String { return Int(s) ?? Double(s).flatMap(Json.whole) ?? 0 }
        guard let n = d[k] as? NSNumber else { return 0 }
        return Json.whole(n.doubleValue) == nil ? 0 : Int(n.int64Value)
    }
    func flag(_ k: String) -> Bool {
        if let s = d[k] as? String { return s == "true" || (Int(s) ?? 0) != 0 }
        return (d[k] as? NSNumber)?.doubleValue ?? 0 != 0
    }
    func id(_ k: String) -> String? { str(k).flatMap { $0.isEmpty || $0 == "0" ? nil : $0 } }
    func link(_ k: String) -> String? { str(k).flatMap { $0.hasPrefix("http") ? $0 : nil } }
    /// 接口的结果码：两套写法都有
    var code: Int { num(has("status_code") ? "status_code" : "statusCode") }

    private static func whole(_ v: Double) -> Int? { v.isFinite && abs(v) < 9e18 ? Int(v) : nil }
}

func enc(_ s: String) -> String {
    s.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")) ?? ""
}
