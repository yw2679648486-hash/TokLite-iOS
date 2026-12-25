import Foundation

/// 最近几百条运行记录，只在内存里。设置里可以看和复制，不记登录信息和评论内容。
enum Log {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var lines: [String] = []
    private static let time: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f }()

    static func note(_ s: String) {
        lock.lock(); defer { lock.unlock() }
        let line = "\(time.string(from: Date())) \(s)"
        lines.append(line)
        if lines.count > 400 { lines.removeFirst(100) }
        #if DEBUG
        // 自动测试时另存一份，方便看
        if let path = ProcessInfo.processInfo.environment["TOKLITE_LOG"] {
            if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
            if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(Data((line + "\n").utf8)); try? h.close() }
        }
        #endif
    }
    #if DEBUG
    /// 自动测试时盯着主线程，卡住半秒以上就记一笔
    static func watchMain() {
        guard ProcessInfo.processInfo.environment["TOKLITE_LOG"] != nil else { return }
        Thread.detachNewThread {
            while true {
                let t = Date(), gate = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { gate.signal() }
                gate.wait()
                let d = Date().timeIntervalSince(t)
                if d > 0.5 { note("main stalled \(Int(d * 1000))ms") }
                Thread.sleep(forTimeInterval: 0.25)
            }
        }
    }
    #endif
    static var text: String { lock.lock(); defer { lock.unlock() }; return lines.joined(separator: "\n") }
}
