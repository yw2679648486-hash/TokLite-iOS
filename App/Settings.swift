import SwiftUI
import UIKit

extension EnvironmentValues {
    /// 播放页弹出的小窗里，设置行排得紧一些
    @Entry var compact = false
}

/// 视频右侧的按钮，每个都能单独隐藏
enum RailItem: String, CaseIterable {
    case author = "头像", like = "赞", comment = "评论", collect = "收藏", share = "分享"
    @MainActor var shown: Bool { !listHas(app.prefs.railHidden, rawValue) }
    @MainActor func toggle() { app.prefs.railHidden = listFlip(app.prefs.railHidden, rawValue) }
}

/// 下栏的按钮；「显示」不能藏，藏了就没地方调回来
enum BarItem: String, CaseIterable {
    case side = "侧栏", auto = "连播", translate = "翻译", enhance = "增强", speed = "倍速", quality = "清晰度", clean = "清屏"
    @MainActor var shown: Bool { !listHas(app.prefs.barHidden, rawValue) }
    @MainActor func toggle() { app.prefs.barHidden = listFlip(app.prefs.barHidden, rawValue) }
}

// MARK: 设置行

struct Line<Trailing: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder var trailing: Trailing
    @Environment(\.compact) private var compact
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.app(compact ? 13.5 : 16))
                if !compact, let detail { Text(detail).font(.app(12.5)).foregroundStyle(Color.dim).fixedSize(horizontal: false, vertical: true) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }.frame(minHeight: compact ? 38 : 44)
    }
}

struct Switch: View {
    let title: String
    var detail: String?
    @Binding var on: Bool
    @Environment(\.compact) private var compact
    init(_ title: String, _ detail: String? = nil, _ on: Binding<Bool>) { self.title = title; self.detail = detail; _on = on }
    var body: some View {
        Line(title: title, detail: detail) {
            Toggle(title, isOn: $on).labelsHidden().tint(.accent).scaleEffect(compact ? 0.78 : 1, anchor: .trailing).accessibilityIdentifier("switch-\(title)")
        }
    }
}

struct Choice<T: Hashable>: View {
    let title: String
    let options: [(String, T)]
    @Binding var value: T
    @Environment(\.compact) private var compact
    var body: some View {
        Line(title: title) {
            Menu { Picker(title, selection: $value) { ForEach(options, id: \.1) { Text($0.0).tag($0.1) } } } label: {
                HStack(spacing: 5) { Text(options.first { $0.1 == value }?.0 ?? ""); Image(systemName: "chevron.up.chevron.down").font(.system(size: 10)) }.font(.app(compact ? 13.5 : 15)).foregroundStyle(Color.soft).frame(minHeight: 32).contentShape(Rectangle())
            }
        }
    }
}

struct Slide: View {
    let title: String
    let detail: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    /// 松手才生效：字号一变滑块自己也会挪位置
    var late = false
    @State private var drag: Double?
    @Environment(\.compact) private var compact
    var body: some View {
        let shown = drag ?? Double(value)
        HStack(spacing: 10) {
            Text(title).font(.system(size: compact ? 12.5 : 15)).lineLimit(1).frame(width: compact ? 60 : 82, alignment: .leading)
            Slider(value: Binding(get: { shown }, set: { drag = $0; if !late { value = Int($0) } }), in: Double(range.lowerBound)...Double(range.upperBound), step: late ? 5 : 1) { on in
                if !on, let d = drag { value = Int(d); drag = nil }
            }.tint(.accent).controlSize(compact ? .mini : .regular).accessibilityIdentifier("slide-\(title)")
            Text(late ? "\(Int(shown))%" : detail).font(.system(size: compact ? 11.5 : 13)).monospacedDigit().foregroundStyle(Color.dim).frame(width: compact ? 42 : 48, alignment: .trailing)
        }.frame(height: compact ? 36 : 44)
    }
}

struct Pill: View {
    let text: String
    let on: Bool
    var wide = false
    let act: () -> Void
    var body: some View {
        Button(action: act) {
            Text(text).font(.system(size: 12.5)).foregroundStyle(on ? .white : Color.dim.opacity(0.75)).padding(.horizontal, 10).frame(maxWidth: wide ? .infinity : nil).frame(height: 31)
                .background(on ? Color.white.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).stroke(on ? .clear : Color.line))
        }.buttonStyle(Tappable()).accessibilityIdentifier("pill-\(text)").accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// 从左往右排，放不下就换行
struct Flow: Layout {
    var gap: CGFloat = 6
    private func rows(_ width: CGFloat, _ s: Subviews) -> (points: [CGPoint], size: CGSize) {
        var x: CGFloat = 0, y: CGFloat = 0, h: CGFloat = 0, w: CGFloat = 0, out: [CGPoint] = []
        for v in s {
            let z = v.sizeThatFits(.unspecified)
            if x > 0 && x + z.width > width { x = 0; y += h + gap; h = 0 }
            out.append(CGPoint(x: x, y: y)); x += z.width + gap; h = max(h, z.height); w = max(w, x - gap)
        }
        return (out, CGSize(width: w, height: y + h))
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { rows(proposal.width ?? .infinity, subviews).size }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, p) in zip(subviews, rows(b.width, subviews).points) { v.place(at: CGPoint(x: b.minX + p.x, y: b.minY + p.y), proposal: .unspecified) }
    }
}

// MARK: 各组设置，设置页和播放页的小窗共用

struct OpacitySettings: View {
    var body: some View {
        @Bindable var p = app.prefs
        Slide(title: "右侧按钮", detail: "\(p.railOpacity)%", value: $p.railOpacity, range: 10...100)
        Slide(title: "下栏", detail: "\(p.barOpacity)%", value: $p.barOpacity, range: 10...100)
        Slide(title: "名字简介", detail: p.captionOpacity == 0 ? "不显示" : "\(p.captionOpacity)%", value: $p.captionOpacity, range: 0...100)
    }
}

struct ButtonSettings: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("右侧，点一下隐藏或恢复").font(.system(size: 11.5)).foregroundStyle(Color.dim)
            Flow { ForEach(RailItem.allCases, id: \.self) { b in Pill(text: b.rawValue, on: b.shown) { b.toggle() } } }
            Text("下栏").font(.system(size: 11.5)).foregroundStyle(Color.dim)
            Flow { ForEach(BarItem.allCases, id: \.self) { b in Pill(text: b.rawValue, on: b.shown) { b.toggle() } } }
        }.padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct FontSettings: View {
    var body: some View {
        @Bindable var p = app.prefs
        Slide(title: "整个界面", detail: "", value: $p.fontAll, range: 80...150, late: true)
        Slide(title: "评论", detail: "", value: $p.fontComment, range: 70...180, late: true)
        Slide(title: "名字简介", detail: "", value: $p.fontCaption, range: 70...180, late: true)
        if p.fontAll != 100 || p.fontComment != 100 || p.fontCaption != 100 {
            Button("字号恢复默认") { p.fontAll = 100; p.fontComment = 100; p.fontCaption = 100 }.font(.system(size: 13)).foregroundStyle(Color.accent).frame(height: 32)
        }
    }
}

/// 播放页的「显示」小窗：分三页，尽量少挡画面
struct DisplayMenu: View {
    @State private var page = 0
    var body: some View {
        switch page {
        case 0: OpacitySettings()
        case 1: ButtonSettings()
        default: FontSettings()
        }
        // 页签放最下面：窗口底边是固定的，各页高矮不同它也不会挪位置
        HStack(spacing: 6) { ForEach(Array(["透明度", "按钮", "字号"].enumerated()), id: \.offset) { i, t in Pill(text: t, on: page == i, wide: true) { page = i } } }.padding(.top, 6)
    }
}

/// 翻译开关；full = 设置页里的全部选项
struct TranslateSettings: View {
    let full: Bool
    @State private var editing = false
    var body: some View {
        @Bindable var p = app.prefs
        Switch("自动翻译评论", "包括展开的回复", $p.trComments)
        Switch("自动翻译视频简介", nil, $p.trCaption)
        Choice(title: "翻译成", options: TranslateTarget.all.map { ($0.title, $0.code) }, value: Binding(get: { p.trTarget }, set: { p.trTarget = $0; app.translator.retry() }))
        Switch("同时显示原文", "关掉就只显示译文", $p.trBoth)
        if !app.translator.status.isEmpty { Text(app.translator.status).font(.app(12)).foregroundStyle(Color.dim).padding(.vertical, 3).accessibilityIdentifier("trStatus") }
        if full {
            Switch("使用自己的翻译 API", p.trKey.isEmpty ? "默认用 TikTok 自带的翻译，不用 Key；想要更准可以填 DeepSeek 等 OpenAI 兼容的接口" : "模型：\(p.trModel)",
                   Binding(get: { p.trOwnApi }, set: { if $0 && p.trKey.isEmpty { editing = true } else { p.trOwnApi = $0; app.translator.retry() } }))
            if p.trOwnApi || !p.trKey.isEmpty { Line(title: "API 设置", detail: "地址、模型和 Key，只存在这台手机") { Button("修改") { editing = true }.buttonStyle(.borderless) } }
            Color.clear.frame(height: 0).listRowSeparator(.hidden).sheet(isPresented: $editing) { ApiSheet() }
        }
    }
}

private struct ApiSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var url = app.prefs.trUrl
    @State private var model = app.prefs.trModel
    @State private var key = app.prefs.trKey
    @State private var result = ""
    @State private var busy = false
    private var ready: Bool { url.trimmingCharacters(in: .whitespaces).hasPrefix("https://") && !model.isEmpty && !key.isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("API Key", text: $key)
                    TextField("地址（https，chat/completions）", text: $url).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("模型", text: $model).textInputAutocapitalization(.never).autocorrectionDisabled()
                } footer: { Text("打开后，评论和简介的文字会发给这个接口。") }
                Section {
                    Button(busy ? "测试中…" : "保存并测试") {
                        save(); busy = true
                        Task { do { result = "成功：\(try await app.translator.test())" } catch { result = "失败：\(error.localizedDescription)" }; busy = false }
                    }.disabled(!ready || busy)
                } footer: { Text(result) }
            }
            .navigationTitle("翻译 API").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("使用") { save(); app.prefs.trOwnApi = true; app.translator.retry(); dismiss() }.disabled(!ready) }
            }
        }.preferredColorScheme(.dark)
    }
    private func save() {
        let p = app.prefs, t = { (s: String) in s.trimmingCharacters(in: .whitespacesAndNewlines) }
        p.trUrl = t(url); p.trModel = t(model); p.trKey = t(key)
    }
}

/// 超分和插帧
struct EnhanceSettings: View {
    @State private var status = ""
    var body: some View {
        @Bindable var p = app.prefs
        let can = DYFrameProcessors.interpolationSupported
        Switch("超分", DYFrameProcessors.upscaleSupported ? "720P 及以下用系统的神经网络放大，更高清晰度用 MetalFX" : "用 MetalFX 放大并锐化，看低清视频时更清楚", $p.upscale)
        Switch("插帧", can ? "把每秒 20–45 帧的视频补成两倍，动作更连贯" : "这台设备的系统不支持", $p.interpolate).disabled(!can)
        if p.upscale || p.interpolate {
            Text("更费电、更热；手机发烫、低电量模式、HDR 视频时自动不用，算不过来也会自动停。" + (status.isEmpty ? "" : "\n最近一条视频：\(status)"))
                .font(.app(12)).foregroundStyle(Color.dim).padding(.vertical, 4).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("enhanceStatus")
                .task { while !Task.isCancelled { status = DYVideoEnhancer.shared.status; try? await Task.sleep(for: .seconds(1)) } }
        }
    }
}

// MARK: 设置页

struct SettingsScreen: View {
    let insets: EdgeInsets
    @State private var leaving = false
    @State private var cache = ImageStore.shared.diskBytes

    var body: some View {
        @Bindable var p = app.prefs
        List {
            Section("播放") {
                Switch("自动连播", "放完自动下一条，评论栏开着也一样；正在写评论时会等你写完", $p.autoNext)
                Switch("保持评论栏展开", "横屏和 iPad 在右侧，手机竖屏在下方", $p.commentsOpen)
                Switch("隐藏推荐里的广告", nil, $p.hideAds)
                Choice(title: "清晰度上限", options: [0, 1080, 720, 540].map { (resName($0), $0) }, value: $p.maxRes)
            }
            Section("播放页不透明度") { OpacitySettings() }
            Section("播放页按钮") {
                ButtonSettings()
                Switch("隐藏左侧模块栏", "横屏和 iPad 看视频时收起；下栏的「侧栏」按钮可以随时切换", $p.sideHidden)
                if p.panelWidth > 0 { Line(title: "右侧评论栏宽度", detail: "\(p.panelWidth)，拖动评论栏左边缘可以调") { Button("恢复自动") { p.panelWidth = 0 }.buttonStyle(.borderless) } }
            }
            Section("字号") { FontSettings() }
            Section("自动翻译") { TranslateSettings(full: true) }
            Section("画质增强") { EnhanceSettings() }
            Section("账号") {
                Line(title: "TikTok 账号", detail: app.cookies.loggedIn ? "已登录" : "未登录，推荐按游客给") {
                    Button(app.cookies.loggedIn ? "退出登录" : "登录") { if app.cookies.loggedIn { leaving = true } else { app.nav.login() } }.buttonStyle(.borderless).accessibilityIdentifier("login")
                }
                Line(title: "打开网页版 TikTok", detail: "遇到安全验证时在这里完成") { Button("打开") { app.nav.open(.web(url: "\(SITE)/foryou", title: "网页版 TikTok", login: false)) }.buttonStyle(.borderless) }
            }
            Section {
                Line(title: "图片缓存", detail: "已用 \(cache / 1_048_576) MB，最多 300 MB") { Button("清除") { ImageStore.shared.clear(); cache = 0 }.buttonStyle(.borderless) }
                Line(title: "运行记录", detail: "出问题时复制发给开发者；不含登录信息和评论内容") { Button("复制") { UIPasteboard.general.string = report; app.nav.toast("已复制运行记录") }.buttonStyle(.borderless).accessibilityIdentifier("copyLog") }
            } header: { Text("其他") } footer: {
                Text("TokLite \(version)\n第三方客户端，基于 DouDuo（GPL-3.0），与 TikTok 官方无关").padding(.top, 8)
            }
        }
        .listStyle(.insetGrouped).scrollContentBackground(.hidden).background(Color.page)
        .contentMargins(.top, insets.top + 6, for: .scrollContent).contentMargins(.bottom, insets.bottom + 12, for: .scrollContent)
        .padding(.leading, insets.leading).padding(.trailing, insets.trailing)
        .confirmationDialog("退出 TikTok 登录？只清除这台设备上的登录信息。", isPresented: $leaving, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) { Task { await app.cookies.clear(); app.accountChanged() } }
        }
    }

    private var version: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] ?? "") (\(i?["CFBundleVersion"] ?? ""))"
    }
    private var report: String {
        let d = UIDevice.current
        return "TokLite \(version) iOS \(d.systemVersion) 已登录=\(app.cookies.loggedIn) 机房=\(app.cookies.value("tt-target-idc") ?? "-") 增强=\(DYVideoEnhancer.shared.status)\n\(Log.text)"
    }
}
