import Foundation
import Observation

private func load<T>(_ key: String, _ def: T) -> T { UserDefaults.standard.object(forKey: key) as? T ?? def }
private func save(_ key: String, _ v: Any) { UserDefaults.standard.set(v, forKey: key) }

/// 设置项：改了马上存，界面跟着变
@MainActor @Observable
final class Prefs {
    /// 自动连播：播完放下一条；关掉就单条循环
    var autoNext = load("auto_next", true) { didSet { save("auto_next", autoNext) } }
    /// 评论栏开着就一直开着，下次打开也是
    var commentsOpen = load("comments_open", false) { didSet { save("comments_open", commentsOpen) } }
    var hideAds = load("hide_ads", true) { didSet { save("hide_ads", hideAds) } }
    /// 清晰度上限，0 = 有多清晰用多清晰
    var maxRes = load("max_res", 1080) { didSet { save("max_res", maxRes) } }
    /// 右侧评论栏宽度，0 = 自动
    var panelWidth = load("panel_width", 0) { didSet { save("panel_width", panelWidth) } }

    /// 超分：放大时补细节并锐化
    var upscale = load("upscale", false) { didSet { save("upscale", upscale) } }
    /// 插帧：每秒 20–45 帧的视频补成两倍
    var interpolate = load("interpolate", false) { didSet { save("interpolate", interpolate) } }

    /// 看视频时收起左边的模块栏（横屏、iPad）
    var sideHidden = load("side_hidden", false) { didSet { save("side_hidden", sideHidden) } }
    /// 右侧一排按钮、下栏、左下角名字简介的不透明度，百分比
    var railOpacity = load("rail_opacity", 100) { didSet { save("rail_opacity", railOpacity) } }
    var barOpacity = load("bar_opacity", 100) { didSet { save("bar_opacity", barOpacity) } }
    var captionOpacity = load("caption_opacity", 100) { didSet { save("caption_opacity", captionOpacity) } }
    /// 不显示的按钮，逗号隔开
    var railHidden = load("rail_hidden", "") { didSet { save("rail_hidden", railHidden) } }
    var barHidden = load("bar_hidden", "") { didSet { save("bar_hidden", barHidden) } }

    /// 字号，百分比：整个界面、评论、名字简介；后两个在整体之上再乘
    var fontAll = load("font_all", 100) { didSet { save("font_all", fontAll) } }
    var fontComment = load("font_comment", 100) { didSet { save("font_comment", fontComment) } }
    var fontCaption = load("font_caption", 100) { didSet { save("font_caption", fontCaption) } }

    /// 自动翻译
    var trComments = load("tr_comments", true) { didSet { save("tr_comments", trComments) } }
    var trCaption = load("tr_caption", true) { didSet { save("tr_caption", trCaption) } }
    var trTarget = load("tr_target", "zh-Hans") { didSet { save("tr_target", trTarget) } }
    /// 原文下面跟译文；关掉就只显示译文
    var trBoth = load("tr_both", true) { didSet { save("tr_both", trBoth) } }
    /// 用自己的 API（OpenAI 兼容）；Key 只存在本机
    var trOwnApi = load("tr_own_api", false) { didSet { save("tr_own_api", trOwnApi) } }
    var trKey = load("tr_key", "") { didSet { save("tr_key", trKey) } }
    var trUrl = load("tr_url", "https://api.deepseek.com/chat/completions") { didSet { save("tr_url", trUrl) } }
    var trModel = load("tr_model", "deepseek-chat") { didSet { save("tr_model", trModel) } }

    var enhance: DYVideoEnhance.Mode { .init(interpolate: interpolate && DYFrameProcessors.interpolationSupported, upscale: upscale) }
}
