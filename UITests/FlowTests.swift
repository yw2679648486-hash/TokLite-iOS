import XCTest

/// 以游客身份连真的 TikTok 走一遍，沿途截图。不登录，不点赞、关注、发评论。
final class FlowTests: XCTestCase {
    private var app: XCUIApplication!

    private func open() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        app.launchEnvironment["TOKLITE_LOG"] = "/tmp/toklite.log"
        app.launchArguments += ["-comments_open", "<false/>", "-max_res", "<integer>540</integer>"]
        app.launch()
    }
    private func shot(_ name: String) {
        let dir = "/tmp/shots"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().image.jpegData(compressionQuality: 0.7)?.write(to: URL(fileURLWithPath: "\(dir)/\(name).jpg"))
    }
    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    /// 前后几页都有同名按钮，挑能点到的那个
    private func tap(_ id: String) {
        let all = app.descendants(matching: .any).matching(identifier: id)
        _ = all.firstMatch.waitForExistence(timeout: 8)
        for i in 0..<all.count where all.element(boundBy: i).isHittable { all.element(boundBy: i).tap(); return }
        XCTFail("点不到 \(id)")
    }
    private func closeMenu() { app.windows.firstMatch.coordinate(withNormalizedOffset: .init(dx: 0.3, dy: 0.2)).tap(); wait(0.6) }
    private func wait(_ s: Double) { Thread.sleep(forTimeInterval: s) }
    private func feedReady() -> Bool {
        let ok = el("rail-评论").waitForExistence(timeout: 90)
        if !ok { shot("没有推荐") }
        XCTAssertTrue(ok, "推荐没有出来")
        return ok
    }
    private var position: String { (el("progress").value as? String) ?? "" }
    private func swipe() { el("feed").coordinate(withNormalizedOffset: .init(dx: 0.4, dy: 0.7)).press(forDuration: 0.02, thenDragTo: el("feed").coordinate(withNormalizedOffset: .init(dx: 0.4, dy: 0.15)), withVelocity: .fast, thenHoldForDuration: 0) }

    func test1Portrait() {
        open()
        wait(3); shot("01-启动")
        guard feedReady() else { return }
        wait(6); shot("02-推荐")
        let a = position; wait(2.5); XCTAssertNotEqual(a, position, "进度没有走")
        swipe(); wait(5); shot("03-第二条")
        el("feed").coordinate(withNormalizedOffset: .init(dx: 0.4, dy: 0.35)).tap(); wait(1); shot("04-暂停")
        el("feed").coordinate(withNormalizedOffset: .init(dx: 0.4, dy: 0.35)).tap(); wait(1)
        tap("rail-评论"); wait(8); shot("05-评论")
        XCTAssertTrue(el("commentCount").exists)
        if el("moreReplies").exists { el("moreReplies").tap(); wait(4); shot("06-回复") }
        swipe(); wait(7); shot("07-评论跟着换")
        tap("closeComments"); wait(1.5); shot("08-收起评论")
    }

    func test2Menus() {
        open()
        guard feedReady() else { return }
        wait(4)
        tap("chip-翻译"); wait(1); shot("11-翻译"); closeMenu()
        tap("chip-显示"); wait(1); shot("12-显示"); tap("pill-按钮"); wait(0.6); shot("13-按钮"); tap("pill-字号"); wait(0.6); shot("14-字号"); closeMenu()
        tap("chip-增强"); wait(1); tap("switch-超分"); wait(5); shot("15-超分"); tap("switch-超分"); closeMenu()
        tap("chip-倍速"); wait(1); shot("16-倍速"); app.buttons["1.5x"].firstMatch.tap(); wait(1)
        tap("chip-清屏"); wait(1); shot("17-清屏"); tap("unclean")
        wait(1); tap("rail-分享"); wait(2.5); shot("18-分享")
    }

    func test3Pages() {
        open()
        guard feedReady() else { return }
        tap("author"); wait(9); shot("21-作者")
        if el("cell-0").exists { el("cell-0").tap(); wait(6); shot("22-作者的视频"); tap("back"); wait(1) }
        tap("back"); wait(1)
        tap("tab-关注"); wait(4); shot("23-关注")
        tap("tab-搜索"); wait(1); tap("searchInput"); el("searchInput").typeText("cat"); wait(4); shot("24-搜索建议"); el("searchInput").typeText("\n"); wait(6); shot("25-搜索结果")
        tap("tab-我的"); wait(3); shot("26-我的")
        tap("tab-设置"); wait(1.5); shot("27-设置"); app.swipeUp(); wait(1); shot("28-设置下面"); app.swipeUp(); wait(1); shot("29-设置最下")
        app.swipeDown(); app.swipeDown()
    }

    func test4Landscape() {
        open()
        guard feedReady() else { return }
        wait(3)
        XCUIDevice.shared.orientation = .landscapeLeft; wait(3); shot("31-横屏")
        tap("rail-评论"); wait(7); shot("32-横屏评论")
        tap("chip-显示"); wait(1); shot("33-横屏小窗"); closeMenu()
        tap("chip-侧栏"); wait(1.5); shot("34-收起侧栏"); tap("chip-侧栏")
        XCUIDevice.shared.orientation = .portrait; wait(3); shot("35-转回竖屏")
    }

    func test5Login() {
        open()
        wait(4); tap("tab-设置"); wait(1); app.swipeUp()
        for _ in 0..<4 where !el("login").isHittable { app.swipeUp() }
        tap("login"); wait(12); shot("41-登录页")
        tap("back"); wait(1); shot("42-返回")
    }

    /// 连播：放着不动，看会不会自己换
    func test6AutoNext() {
        open()
        guard feedReady() else { return }
        tap("rail-评论"); wait(5)
        let log = { (try? String(contentsOfFile: "/tmp/toklite.log", encoding: .utf8)) ?? "" }
        let count = { log().components(separatedBy: " now page=").count }
        let a = count()
        for _ in 0..<30 { wait(4); if count() > a { break } }
        XCTAssertGreaterThan(count(), a, "两分钟没有自动换下一条")
        wait(5); shot("51-自动连播后")
    }
}
