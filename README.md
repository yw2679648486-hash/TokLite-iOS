# TokLite iOS

自己写界面的 TikTok 客户端（SwiftUI，iOS 26 起，iPhone / iPad）。功能照安卓平板版 TokLite 0.2.1，数据来自 TikTok 网页接口。不是官方 App 的插件，也不改官方 App。

## 结构
- `Core/`：纯逻辑（JSON、解析、选清晰度、翻译规则），`tools/check.sh` 在 Windows 上就能跑检查。
- `App/Bridge.swift`：看不见的 tiktok.com 电脑版网页。所有接口在它里面用 XHR 发，网页自己的安全脚本负责签名；公共参数照抄网页自己发过的推荐请求，准备好后清空页面。
- `App/TtApi.swift`：接口；`App/Data.swift`：列表、评论、点赞状态；`App/Translator.swift`：自动翻译。
- `App/Player.swift`：AVPlayer，系统画面层直接上屏；只带 `tt_chain_token` 这一项 cookie 取视频。`App/Enhance/`：超分、插帧（来自 DouDuo）。
- `App/StageView.swift`、`Pager.swift`、`VideoPage.swift`：上下刷的播放页；`CommentPanel.swift`：评论栏。

## 和安卓版不一样的地方
- 手机竖屏评论在下方（可以往下拖收起），横屏和 iPad 在右侧。
- 没有视频磁盘缓存：只保留前后几条在内存里。
- 没有「视频最高刷新率」和键盘快捷键；插帧固定补成两倍。
- 设置 → 运行记录：真机出问题时让用户复制过来看。

接口的坑见安卓工程的 README。

## 编译
Windows 上没法编 iOS，推送后用 `sh tools/ci.sh <标记>` 在 GitHub 上编；测试在模拟器里以游客身份连真的 TikTok 并截图。改版本号改 `VERSION`。IPA 未签名，由用户自己签。
