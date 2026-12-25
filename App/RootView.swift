import SwiftUI

struct RootView: View {
    var body: some View {
        GeometryReader { g in
            let nav = app.nav, full = g.size, wide = full.width >= 600
            // 只在看视频时收起；没视频可看或在别的页面时留着，不然没法切走
            let hide = wide && app.prefs.sideHidden && watching
            let side: CGFloat = wide && !hide ? 72 + nav.insets.leading : 0
            let bar: CGFloat = wide ? 0 : 50 + max(0, nav.insets.bottom - 6)
            let inner = EdgeInsets(top: nav.insets.top, leading: side > 0 ? 0 : nav.insets.leading, bottom: wide ? nav.insets.bottom : 0, trailing: nav.insets.trailing)
            ZStack(alignment: .topLeading) {
                Color.page
                content(inner).frame(width: full.width - side, height: full.height - bar).clipped().offset(x: side)
                if wide {
                    SideBar().padding(.leading, nav.insets.leading).padding(.top, max(12, nav.insets.top)).padding(.bottom, max(8, nav.insets.bottom))
                        .frame(width: 72 + nav.insets.leading, height: full.height).background(Color.panel).offset(x: side - 72 - nav.insets.leading)
                } else {
                    BottomBar().frame(width: full.width, height: bar, alignment: .top).background(Color.black).offset(y: full.height - bar)
                }
                if let url = nav.image { ImageViewer(url: url).frame(width: full.width, height: full.height).transition(.opacity) }
                if let m = nav.message {
                    Text(m).font(.app(14)).foregroundStyle(.white).padding(.horizontal, 18).padding(.vertical, 11).background(Color.line.opacity(0.96), in: Capsule())
                        .frame(maxWidth: full.width - 40).position(x: full.width / 2, y: full.height * 0.78).transition(.opacity).allowsHitTesting(false)
                        .accessibilityIdentifier("toast")
                }
            }
            .animation(.smooth(duration: 0.26), value: side)
            .onChange(of: wide, initial: true) { nav.wide = wide }
        }
        .font(.app(15)).foregroundStyle(.white).tint(.accent).preferredColorScheme(.dark)
        .onChange(of: app.nav.tab) { if app.nav.tab == .following && app.following.items.isEmpty { app.following.more() } }
    }

    private var watching: Bool {
        if let s = app.nav.stack.last { if case .player = s.kind { return true } else { return false } }
        switch app.nav.tab {
        case .recommend: return !app.recommend.items.isEmpty
        case .following: return !app.following.items.isEmpty
        default: return false
        }
    }

    private func content(_ insets: EdgeInsets) -> some View {
        let nav = app.nav, top = nav.stack.isEmpty
        return ZStack {
            Group {
                switch nav.tab {
                case .recommend: StageView(feed: app.recommend, active: top, insets: insets).id("r\(nav.session)")
                case .following: StageView(feed: app.following, active: top, insets: insets).id("f\(nav.session)")
                case .search: SearchScreen(state: app.search, insets: insets)
                case .mine: MineScreen(insets: insets)
                case .settings: SettingsScreen(insets: insets)
                }
            }
            .accessibilityHidden(!top)
            ForEach(nav.stack) { s in
                let front = s.id == nav.stack.last?.id
                Pushed(front: front) {
                    switch s.kind {
                    case .player(let feed): StageView(feed: feed, active: front, insets: insets, back: true)
                    case .author(let a): AuthorScreen(from: a, insets: insets)
                    case .web(let url, let title, let login): WebScreen(screen: s, url: url, title: title, login: login, insets: insets)
                    }
                }
                .accessibilityHidden(!front)
                .transition(.move(edge: .trailing))
            }
        }
    }
}

/// 从左边缘往右划就返回，画面跟着手指走
private struct Pushed<Content: View>: View {
    let front: Bool
    @ViewBuilder let content: Content
    @State private var drag: CGFloat = 0
    var body: some View {
        content.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.page)
            .overlay(alignment: .leading) {
                if front {
                    Color.clear.frame(width: 18).contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 8, coordinateSpace: .global)
                            .onChanged { drag = max(0, $0.translation.width) }
                            .onEnded { v in
                                if v.translation.width > 90 || v.predictedEndTranslation.width > 240 { app.nav.back() } else { withAnimation(.smooth(duration: 0.24)) { drag = 0 } }
                            })
                }
            }
            .offset(x: drag)
    }
}

private struct SideBar: View {
    var body: some View {
        VStack(spacing: 4) {
            ForEach(Tab.allCases) { t in
                if t == .settings { Spacer(minLength: 0) }
                TabButton(tab: t).frame(width: 62, height: 52)
                    .background(app.nav.tab == t ? Color.white.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }
}

private struct BottomBar: View {
    var body: some View {
        HStack(spacing: 0) { ForEach(Tab.allCases) { TabButton(tab: $0).frame(maxWidth: .infinity).frame(height: 50) } }
    }
}

private struct TabButton: View {
    let tab: Tab
    var body: some View {
        let on = app.nav.tab == tab
        Button { app.nav.pick(tab) } label: {
            VStack(spacing: 3) {
                Image(systemName: tab.icon).font(.system(size: 19)).frame(height: 22)
                Text(tab.rawValue).font(.system(size: 10.5, weight: on ? .semibold : .regular))
            }
            .foregroundStyle(on ? .white : Color.dim).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(Tappable()).accessibilityIdentifier("tab-\(tab.rawValue)").accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// 全屏看图：双指放大，点一下关掉
private struct ImageViewer: View {
    let url: String
    @State private var scale: CGFloat = 1
    @State private var base: CGFloat = 1
    var body: some View {
        ZStack {
            Color.black.opacity(0.94)
            RemoteImage(url: url, fill: false, pixels: 2400).padding(12).scaleEffect(scale)
        }
        .contentShape(Rectangle())
        .onTapGesture { app.nav.back() }
        .gesture(MagnifyGesture().onChanged { scale = min(5, max(1, base * $0.magnification)) }.onEnded { _ in base = scale })
        .accessibilityIdentifier("imageViewer")
    }
}
