import SwiftUI
import UIKit

struct VideoPage: View {
    let a: Aweme
    let stage: Stage
    @State private var hearts: [Heart] = []
    @State private var boosting = false
    @State private var seek: Double?
    @State private var picture = 0
    @State private var slide: CGFloat = 0

    private struct Heart: Identifiable { let id = UUID(); let at: CGPoint }

    var body: some View {
        let slot = stage.hub.slots[a.id], current = stage.current?.id == a.id, insets = stage.insets
        GeometryReader { g in
            ZStack {
                // 画面没铺满时，四周用压暗的封面垫着
                RemoteImage(url: a.cover, fill: true, soft: true).opacity(0.32)
                if a.isGallery { gallery(g.size.width) }
                else if let slot { surface(slot, current) }
                else { RemoteImage(url: a.cover, fill: false, pixels: 1200) }

                Gestures(tap: { stage.paused.toggle() },
                         double: { p in
                             hearts.append(Heart(at: p))
                             UIImpactFeedbackGenerator(style: .light).impactOccurred()
                             if !app.social.isLiked(a) { app.social.like(a, true) }
                         },
                         press: { on in
                             guard !a.isGallery else { return }
                             boosting = on; slot?.speed(on ? 2 : stage.speed)
                         },
                         pan: { state, dx, vx in a.isGallery ? flip(state, dx, vx, g.size.width) : scrub(slot, state, dx, g.size.width) })

                if current && stage.paused && seek == nil {
                    Image(systemName: "play.fill").font(.system(size: 58)).foregroundStyle(.white.opacity(0.7)).allowsHitTesting(false).accessibilityIdentifier("pausedIcon")
                }
                if let slot, current, !a.isGallery {
                    if slot.failed {
                        VStack(spacing: 10) { Text("这条视频放不出来"); Button("重试") { slot.retry() }.buttonStyle(.bordered).tint(.white) }
                    } else if slot.buffering && !stage.paused { LateSpinner() }
                }
                if let s = seek { Text("\(clock(s)) / \(clock(slot?.duration ?? a.seconds))").font(.system(size: 24, weight: .semibold)).monospacedDigit().shadow(radius: 4).allowsHitTesting(false) }
                ForEach(hearts) { h in HeartMark().position(x: h.at.x, y: h.at.y - 30).onAppear { fade(h) } }.allowsHitTesting(false)

                VStack(spacing: 0) {
                    HStack {
                        Spacer()
                        if a.isGallery && a.images.count > 1 { pill("\(picture + 1)/\(a.images.count)") }
                    }.overlay { if boosting { pill("2 倍速播放中") } }.padding(.top, insets.top + 8).padding(.horizontal, 14)
                    Spacer()
                }.allowsHitTesting(false)

                if !stage.clean { overlay(slot, current, g.size) }
                else {
                    Button { withAnimation(.smooth(duration: 0.2)) { stage.clean = false } } label: { Image(systemName: "arrow.down.right.and.arrow.up.left").font(.system(size: 17)).foregroundStyle(.white.opacity(0.65)).frame(width: 48, height: 48) }
                        .buttonStyle(Tappable()).accessibilityLabel("退出清屏").accessibilityIdentifier("unclean")
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(.bottom, insets.bottom + 4).padding(.trailing, insets.trailing + 4)
                }
            }
            .frame(width: g.size.width, height: g.size.height).clipped()
        }
        .task(id: Turn(on: current && stage.running, picture: picture)) { await turn(current) }
        .onChange(of: current) { if !current { picture = 0; seek = nil } }
    }

    // MARK: 画面

    private func surface(_ slot: Slot, _ current: Bool) -> some View {
        let mode = app.prefs.enhance
        return ZStack {
            PlayerSurface(slot: slot)
            if !mode.isOff {
                DYEnhanceSurface(player: slot.player, watch: slot.tap, mode: mode, allowed: current && stage.active)
                    .onChange(of: mode, initial: true) { slot.tapIfNeeded() }
            }
            if !slot.firstFrame { RemoteImage(url: a.cover, fill: false, pixels: 1200) }
        }.allowsHitTesting(false)
    }

    private func gallery(_ w: CGFloat) -> some View {
        ZStack {
            ForEach(Array(a.images.enumerated()), id: \.offset) { i, url in
                if abs(i - picture) <= 1 { RemoteImage(url: url, fill: false, pixels: 1600).offset(x: CGFloat(i - picture) * w + slide) }
            }
        }.allowsHitTesting(false)
    }

    private struct Turn: Equatable { let on: Bool, picture: Int }
    /// 图文：每 3 秒翻一张（只有一张就停 6 秒），翻完算放完；自己划过就按划到的位置接着翻
    private func turn(_ current: Bool) async {
        guard a.isGallery, current, stage.running else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(a.images.count == 1 ? 6 : 3))
            guard !Task.isCancelled, slide == 0 else { continue }
            if picture < a.images.count - 1 { withAnimation(.smooth(duration: 0.35)) { picture += 1 } } else { stage.advance(a); picture = 0 }
        }
    }
    private func flip(_ state: UIGestureRecognizer.State, _ dx: CGFloat, _ vx: CGFloat, _ w: CGFloat) {
        if state == .changed { slide = dx; return }
        guard state != .began else { return }
        let step = state == .ended ? (dx + vx * 0.2 < -w * 0.35 ? 1 : dx + vx * 0.2 > w * 0.35 ? -1 : 0) : 0
        withAnimation(.smooth(duration: 0.28)) { picture = min(max(0, picture + step), a.images.count - 1); slide = 0 }
    }

    @State private var seekFrom = 0.0
    private func scrub(_ slot: Slot?, _ state: UIGestureRecognizer.State, _ dx: CGFloat, _ w: CGFloat) {
        guard let slot, slot.duration > 0 else { return }
        switch state {
        case .began: seekFrom = slot.position; seek = seekFrom
        case .changed: seek = min(max(0, seekFrom + Double(dx / w) * min(max(slot.duration, 20), 120)), slot.duration)
        case .ended: if let s = seek { slot.seek(s) }; seek = nil
        default: seek = nil
        }
    }
    private func fade(_ h: Heart) { Task { try? await Task.sleep(for: .milliseconds(750)); hearts.removeAll { $0.id == h.id } } }
    private func pill(_ s: String) -> some View { Text(s).font(.system(size: 12.5)).padding(.horizontal, 12).padding(.vertical, 5).background(.black.opacity(0.5), in: Capsule()) }

    // MARK: 上面的字和按钮

    private func overlay(_ slot: Slot?, _ current: Bool, _ size: CGSize) -> some View {
        let p = app.prefs, insets = stage.insets, mini = stage.mini
        return VStack(spacing: 0) {
            Spacer(minLength: 0)
            if !mini {
                HStack(alignment: .bottom, spacing: 14) {
                    if p.captionOpacity > 0 { Caption(a: a).opacity(Double(p.captionOpacity) / 100).padding(.bottom, 6) }
                    Spacer(minLength: 0)
                    Rail(a: a, tight: size.height < 480)
                }
                .padding(.leading, 14).padding(.trailing, 8).padding(.top, 40)
            }
            ControlBar(a: a, slot: slot, current: current, stage: stage, mini: mini)
        }
        .padding(.leading, insets.leading).padding(.trailing, insets.trailing).padding(.bottom, insets.bottom)
        .background(alignment: .bottom) {
            LinearGradient(colors: [.clear, .black.opacity(mini ? 0.35 : 0.6)], startPoint: .top, endPoint: .bottom).frame(height: mini ? 60 : 260).allowsHitTesting(false)
        }
    }
}

/// 加载超过半秒才转圈，切视频时不闪
private struct LateSpinner: View {
    @State private var show = false
    var body: some View {
        ProgressView().controlSize(.large).tint(.white.opacity(0.85)).opacity(show ? 1 : 0).allowsHitTesting(false)
            .task { try? await Task.sleep(for: .milliseconds(500)); show = true }
    }
}

private struct HeartMark: View {
    @State private var big = false
    @State private var gone = false
    var body: some View {
        Image(systemName: "heart.fill").font(.system(size: 84)).foregroundStyle(Color.accent).scaleEffect(big ? 1 : 0.3).opacity(gone ? 0 : 1).offset(y: gone ? -50 : 0)
            .onAppear {
                withAnimation(.spring(duration: 0.3, bounce: 0.35)) { big = true }
                withAnimation(.easeIn(duration: 0.28).delay(0.42)) { gone = true }
            }
    }
}

private struct Caption: View {
    let a: Aweme
    @State private var open = false
    var body: some View {
        let p = app.prefs, size = p.fontCaption, tr = app.translator.captionOf(a)
        VStack(alignment: .leading, spacing: 6) {
            Button { app.nav.author(a) } label: {
                HStack(spacing: 6) {
                    Text("@\(a.author.name)").font(.app(16.5, .semibold, extra: size)).lineLimit(1)
                    Text("· \(ago(a.publishedAt))").font(.app(12.5, extra: size)).foregroundStyle(.white.opacity(0.7)).fixedSize()
                }
            }.buttonStyle(Tappable()).accessibilityIdentifier("author")
            if !a.desc.isEmpty && (tr == nil || p.trBoth) { Text(a.desc).font(.app(14.5, extra: size)).lineLimit(open ? 12 : 2).lineSpacing(2).onTapGesture { toggle() } }
            if let tr { Text(tr).font(.app(14.5, extra: size)).foregroundStyle(Color.translated).lineLimit(open ? 12 : 2).lineSpacing(2).onTapGesture { toggle() }.accessibilityIdentifier("captionTranslated") }
            if !a.music.isEmpty { Label(a.music, systemImage: "music.note").labelStyle(.titleAndIcon).font(.app(12.5, extra: size)).foregroundStyle(.white.opacity(0.75)).lineLimit(1) }
        }
        .shadow(color: .black.opacity(0.45), radius: 2, y: 1).frame(maxWidth: 560, alignment: .leading)
        .task(id: "\(a.id)\(p.trCaption)\(p.trTarget)\(p.trOwnApi)") { app.translator.caption(a) }
    }
    private func toggle() { withAnimation(.smooth(duration: 0.2)) { open.toggle() } }
}

private struct Rail: View {
    let a: Aweme
    let tight: Bool
    var body: some View {
        let p = app.prefs, s = app.social
        VStack(spacing: tight ? 6 : 14) {
            if RailItem.author.shown {
                Button { app.nav.author(a) } label: {
                    RemoteImage(url: a.author.avatar, pixels: 160).frame(width: tight ? 38 : 46, height: tight ? 38 : 46).background(Color.line).clipShape(Circle()).overlay(Circle().stroke(.white, lineWidth: 1.5))
                }
                .buttonStyle(Tappable()).accessibilityLabel("作者主页").accessibilityIdentifier("rail-作者").padding(.bottom, 9)
                .overlay(alignment: .bottom) {
                    if !s.isFollowed(a.author) {
                        Button { s.follow(a.author, true) } label: { Image(systemName: "plus").font(.system(size: 10, weight: .bold)).frame(width: 20, height: 20).background(Color.accent, in: Circle()) }
                            .buttonStyle(Tappable()).accessibilityLabel("关注")
                    }
                }
            }
            let liked = s.isLiked(a), kept = s.isCollected(a)
            if RailItem.like.shown { button("heart.fill", short(s.likeCount(a)), liked ? .accent : .white, "赞") { s.like(a, !liked) } }
            if RailItem.comment.shown { button("ellipsis.bubble.fill", short(a.comments), .white, "评论") { withAnimation(.smooth(duration: 0.32)) { p.commentsOpen.toggle() } } }
            if RailItem.collect.shown { button("star.fill", short(s.collectCount(a)), kept ? Color(red: 1, green: 0.77, blue: 0.24) : .white, "收藏") { s.collect(a, !kept) } }
            if RailItem.share.shown { button("arrowshape.turn.up.right.fill", short(a.shares), .white, "分享") { share("\(a.desc.prefix(60)) \(a.shareUrl)") } }
        }.opacity(Double(p.railOpacity) / 100)
    }
    private func button(_ icon: String, _ label: String, _ tint: Color, _ name: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: tight ? 23 : 29)).foregroundStyle(tint).frame(height: tight ? 25 : 32)
                Text(label).font(.system(size: 11.5, weight: .medium))
            }.frame(width: 54).shadow(color: .black.opacity(0.35), radius: 2, y: 1)
        }.buttonStyle(Tappable()).accessibilityLabel("\(name) \(label)").accessibilityIdentifier("rail-\(name)")
    }
}

@MainActor
func share(_ text: String) {
    guard let w = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first, var top = w.rootViewController else { return }
    while let p = top.presentedViewController { top = p }
    let v = UIActivityViewController(activityItems: [text], applicationActivities: nil)
    v.popoverPresentationController?.sourceView = w
    v.popoverPresentationController?.sourceRect = CGRect(x: w.bounds.midX, y: w.bounds.midY, width: 1, height: 1)
    top.present(v, animated: true)
}

/// 放到哪了。单独放着，只有进度条和时间跟着它变，整排按钮不用陪着重画
@MainActor @Observable
private final class Clock {
    var position = 0.0
    var duration = 0.0
    var dragging: Double?
    var shown: Double { dragging.map { $0 * duration } ?? position }
}

private struct ControlBar: View {
    let a: Aweme
    let slot: Slot?
    let current: Bool
    let stage: Stage
    let mini: Bool
    @State private var time = Clock()

    private struct Key: Equatable { let on: Bool, playing: Bool, jumps: Int }

    var body: some View {
        let p = app.prefs, video = !a.isGallery && slot != nil
        VStack(spacing: 0) {
            if let slot, video { Progress(slot: slot, time: time) }
            if !mini {
                HStack(spacing: 0) {
                    if video { ClockText(time: time).padding(.leading, 6) }
                    // 窄的时候放不下，可以横着划
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            // 侧栏收着的时候这个按钮一定留着，不然切不了页面
                            if app.nav.wide && (BarItem.side.shown || p.sideHidden) { chip("sidebar.left", "侧栏", p.sideHidden) { p.sideHidden.toggle() } }
                            if BarItem.auto.shown { chip("play.square.stack", "连播", p.autoNext) { p.autoNext.toggle() } }
                            if BarItem.translate.shown { chip("translate", "翻译", p.trComments || p.trCaption) { stage.menu = .translate } }
                            chip("slider.horizontal.3", "显示", false) { stage.menu = .display }
                            if video {
                                if BarItem.enhance.shown { chip("sparkles", "增强", p.upscale || p.interpolate) { stage.menu = .enhance } }
                                if BarItem.speed.shown {
                                    Menu { Picker("倍速", selection: Binding(get: { stage.speed }, set: { stage.speed = $0 })) { ForEach([2, 1.5, 1.25, 1, 0.75, 0.5] as [Float], id: \.self) { Text("\($0.formatted())x").tag($0) } } }
                                        label: { face("speedometer", stage.speed == 1 ? "倍速" : "\(stage.speed.formatted())x", stage.speed != 1) }.accessibilityIdentifier("chip-倍速")
                                }
                                if BarItem.quality.shown {
                                    Menu { Picker("清晰度上限", selection: Binding(get: { p.maxRes }, set: { p.maxRes = $0; stage.hub.reselect() })) { ForEach([0, 1080, 720, 540], id: \.self) { Text(resName($0)).tag($0) } } }
                                        label: { face("tv", resName(p.maxRes), false) }.accessibilityIdentifier("chip-清晰度")
                                }
                            }
                            if BarItem.clean.shown { chip("arrow.up.left.and.arrow.down.right", "清屏", false) { withAnimation(.smooth(duration: 0.2)) { stage.clean = true } } }
                        }
                    }.defaultScrollAnchor(.trailing).frame(height: 46)
                }
            }
        }
        .padding(.horizontal, 8).padding(.bottom, mini ? 4 : 2).opacity(Double(p.barOpacity) / 100)
        .task(id: Key(on: current, playing: slot?.playing ?? false, jumps: slot?.jumps ?? 0)) {
            guard let slot, current else { return }
            repeat {
                time.position = slot.position; time.duration = slot.duration
                // 长视频的进度条挪一格要很久，不用刷那么勤
                try? await Task.sleep(for: .milliseconds(slot.duration > 180 ? 500 : 250))
            } while slot.playing && !Task.isCancelled
        }
    }

    private func chip(_ icon: String, _ text: String, _ on: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { face(icon, text, on) }.buttonStyle(Tappable()).accessibilityIdentifier("chip-\(text)")
    }
    private func face(_ icon: String, _ text: String, _ on: Bool) -> some View {
        VStack(spacing: 2) {
            Image(systemName: icon).font(.system(size: 17)).frame(height: 21)
            Text(text).font(.system(size: 10)).lineLimit(1).fixedSize()
        }.foregroundStyle(on ? Color.accent : .white).frame(minWidth: 44).frame(height: 44).contentShape(Rectangle())
    }
}

private struct ClockText: View {
    let time: Clock
    var body: some View { Text("\(clock(time.shown)) / \(clock(time.duration))").font(.system(size: 12)).monospacedDigit().fixedSize() }
}

private struct Progress: View {
    let slot: Slot
    let time: Clock
    var body: some View {
        GeometryReader { g in
            let w = max(1, g.size.width - 12), on = time.dragging != nil
            let part = min(1, max(0, time.dragging ?? (time.duration > 0 ? time.position / time.duration : 0)))
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.28)).frame(height: on ? 5 : 3)
                Capsule().fill(.white).frame(width: w * part, height: on ? 5 : 3)
                Circle().fill(.white).frame(width: on ? 15 : 9).offset(x: w * part - (on ? 7.5 : 4.5))
            }
            .frame(width: w, height: g.size.height).padding(.horizontal, 6).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { time.dragging = min(1, max(0, ($0.location.x - 6) / w)) }
                .onEnded { _ in if let d = time.dragging { time.position = d * time.duration; slot.seek(time.position) }; time.dragging = nil })
        }
        .frame(height: 24).accessibilityElement().accessibilityLabel("播放进度").accessibilityIdentifier("progress")
        .accessibilityValue("\(clock(time.position)) / \(clock(time.duration))")
        .accessibilityAdjustableAction { d in slot.seek(max(0, slot.position + (d == .increment ? 5 : -5))) }
    }
}
