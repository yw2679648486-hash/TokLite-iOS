import SwiftUI

/// 作品网格，点开进连续播放
struct VideoGrid<Header: View>: View {
    let feed: VideoFeed
    let insets: EdgeInsets
    var empty = "这里还没有内容"
    var verify = "\(SITE)/foryou"
    @ViewBuilder var header: Header

    var body: some View {
        GeometryReader { g in
            let phone = g.size.width < 600
            ScrollView {
                header
                LazyVGrid(columns: [GridItem(.adaptive(minimum: phone ? 118 : 168), spacing: phone ? 3 : 10)], spacing: phone ? 3 : 10) {
                    ForEach(Array(feed.items.enumerated()), id: \.element.id) { i, a in
                        Button { feed.index = i; feed.resume = nil; app.nav.open(.player(feed)) } label: { Cell(a: a, radius: phone ? 4 : 10) }
                            .buttonStyle(Tappable()).accessibilityIdentifier("cell-\(i)")
                            .onAppear { if i >= feed.items.count - 8 && feed.error == nil { feed.more() } }
                    }
                }.padding(.horizontal, phone ? 3 : 12)
                Group {
                    if let e = feed.error { Problem(error: e, verify: verify) { feed.more() }.frame(height: 240) }
                    else if feed.loading || (feed.hasMore && feed.items.isEmpty) { ProgressView().tint(Color.dim) }
                    else if feed.items.isEmpty { Text(empty).foregroundStyle(Color.dim) }
                }.frame(maxWidth: .infinity, minHeight: feed.items.isEmpty ? 260 : 60)
                Color.clear.frame(height: insets.bottom)
            }
            .padding(.leading, insets.leading).padding(.trailing, insets.trailing)
        }
        .onAppear { if feed.items.isEmpty && feed.error == nil { feed.more() } }
        .accessibilityElement(children: .contain).accessibilityIdentifier("grid")
    }

    private struct Cell: View {
        let a: Aweme
        let radius: CGFloat
        var body: some View {
            RemoteImage(url: a.cover, pixels: 640).background(Color.panel).aspectRatio(3 / 4, contentMode: .fit)
                .overlay(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 3) {
                        if !a.desc.isEmpty { Text(a.desc).font(.system(size: 11.5)).lineLimit(2).multilineTextAlignment(.leading) }
                        HStack(spacing: 3) {
                            Image(systemName: "heart.fill").font(.system(size: 9)); Text(short(a.digg))
                            Spacer(minLength: 0)
                            Text(a.isGallery ? "图文" : clock(a.seconds))
                        }.font(.system(size: 11))
                    }.foregroundStyle(.white).padding(7).frame(maxWidth: .infinity, alignment: .leading)
                        .background(LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom))
                }
                .clipShape(RoundedRectangle(cornerRadius: radius))
        }
    }
}

private struct ProfileHeader: View {
    let p: Profile
    let own: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                RemoteImage(url: p.avatar, pixels: 300).frame(width: 78, height: 78).background(Color.line).clipShape(Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text(p.name).font(.app(20, .semibold)).lineLimit(2)
                    Text("@\(p.handle)").font(.app(13)).foregroundStyle(Color.dim).lineLimit(1)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if !own && !p.uid.isEmpty {
                    let a = Author(name: p.name, handle: p.handle, avatar: p.avatar, secUid: p.secUid, uid: p.uid, follow: p.follow), on = app.social.isFollowed(a)
                    Button { app.social.follow(a, !on) } label: { Text(on ? "已关注" : "关注").font(.app(14.5, .semibold)).padding(.horizontal, 18).padding(.vertical, 9).background(on ? Color.line : .accent, in: Capsule()) }.buttonStyle(Tappable())
                }
            }
            HStack(spacing: 18) { stat(p.likes, "获赞"); stat(p.following, "关注"); stat(p.followers, "粉丝"); stat(p.works, "作品") }
            if !p.signature.isEmpty { Text(p.signature).font(.app(13.5)).foregroundStyle(Color.soft).lineLimit(4) }
        }.padding(.horizontal, 16).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
    }
    private func stat(_ n: Int, _ name: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) { Text(short(n)).font(.app(15, .semibold)); Text(name).font(.app(12.5)).foregroundStyle(Color.dim) }.lineLimit(1).fixedSize()
    }
}

struct TopBar<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(spacing: 2) {
            Button { app.nav.back() } label: { Image(systemName: "chevron.left").font(.system(size: 19, weight: .semibold)).frame(width: 44, height: 48) }.buttonStyle(Tappable()).accessibilityLabel("返回").accessibilityIdentifier("back")
            Text(title).font(.app(17, .semibold)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }.padding(.horizontal, 4).frame(height: 48)
    }
}

struct AuthorScreen: View {
    let from: Aweme
    let insets: EdgeInsets
    @State private var feed: VideoFeed
    @State private var full: Profile?

    init(from: Aweme, insets: EdgeInsets) {
        self.from = from; self.insets = insets
        let sec = from.author.secUid ?? ""
        _feed = State(initialValue: VideoFeed { try await app.api.works(sec, $0) })
    }

    var body: some View {
        // 主页网页里的资料最全；没取到就用作品里带的
        let p = full ?? brief(feed.items.first ?? from)
        VStack(spacing: 0) {
            TopBar(title: p.name) {}.padding(.leading, insets.leading)
            VideoGrid(feed: feed, insets: insets, verify: "\(SITE)/@\(p.handle)") { ProfileHeader(p: p, own: false) }
        }
        .padding(.top, insets.top)
        .task { full = await app.api.profile(from.author.handle) }
    }
    private func brief(_ a: Aweme) -> Profile {
        let u = a.author, s = a.authorStats
        return Profile(name: u.name, handle: u.handle, avatar: u.avatar, secUid: u.secUid ?? "", uid: u.uid ?? "",
                       followers: s.followers, following: s.following, likes: s.likes, works: s.works, follow: u.follow)
    }
}

struct MineScreen: View {
    private enum Shelf: String, CaseIterable { case works = "作品", liked = "喜欢", collected = "收藏" }
    let insets: EdgeInsets
    @State private var me: Profile?
    @State private var full: Profile?
    @State private var problem: ApiError?
    @State private var again = 0
    @State private var picked: Shelf?
    @State private var feeds: [Shelf: VideoFeed] = [:]

    var body: some View {
        // 没发过作品的账号先看喜欢
        let shelf = picked ?? (full?.works == 0 ? .liked : .works)
        Group {
            if let me {
                VStack(spacing: 0) {
                    ProfileHeader(p: full ?? me, own: true).padding(.leading, insets.leading).padding(.trailing, insets.trailing)
                    HStack(spacing: 0) {
                        ForEach(Shelf.allCases, id: \.self) { s in
                            Button { withAnimation(.snappy(duration: 0.25)) { picked = s } } label: {
                                VStack(spacing: 8) { Text(s.rawValue).font(.app(15, shelf == s ? .semibold : .regular)).foregroundStyle(shelf == s ? .white : Color.dim); Capsule().fill(shelf == s ? Color.accent : .clear).frame(width: 26, height: 3) }
                                    .frame(maxWidth: .infinity).padding(.top, 8)
                            }.buttonStyle(Tappable())
                        }
                    }.padding(.bottom, 6)
                    if let f = feeds[shelf] { VideoGrid(feed: f, insets: insets, verify: "\(SITE)/@\(me.handle)") {}.id(shelf) }
                }
            } else if let problem { Problem(error: problem) { again += 1 } } else { Busy() }
        }
        .padding(.top, insets.top)
        .task(id: "\(app.nav.session)-\(again)") {
            problem = nil
            do {
                let p = try await app.api.me()
                feeds = [.works: VideoFeed { try await app.api.works(p.secUid, $0) }, .liked: VideoFeed { try await app.api.liked(p.secUid, $0) },
                         .collected: VideoFeed { try await app.api.collected(p.secUid, $0) }]
                me = p
                full = await app.api.profile(p.handle)
            } catch { me = nil; full = nil; problem = error.asApi }
        }
    }
}

/// 搜索页的内容，切走再回来还在
@MainActor @Observable
final class SearchState {
    var word = ""
    var submitted: String?
    var feed: VideoFeed?
}

struct SearchScreen: View {
    @Bindable var state: SearchState
    let insets: EdgeInsets
    @State private var tips: [String] = []
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.dim)
                TextField("搜索视频", text: $state.word, prompt: Text("搜索视频").foregroundStyle(Color.dim)).font(.app(16)).focused($focused).submitLabel(.search).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .onSubmit { go(state.word) }.accessibilityIdentifier("searchInput")
                if !state.word.isEmpty { Button { state.word = ""; state.submitted = nil; state.feed = nil; focused = true } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.dim).frame(width: 36, height: 40) }.buttonStyle(Tappable()).accessibilityLabel("清除") }
            }
            .padding(.leading, 14).padding(.trailing, 4).frame(height: 44).background(Color.line.opacity(0.7), in: Capsule()).frame(maxWidth: 720).padding(.horizontal, 14).padding(.vertical, 8)
            .padding(.leading, insets.leading).padding(.trailing, insets.trailing)
            if let feed = state.feed, state.word == state.submitted {
                VideoGrid(feed: feed, insets: insets, empty: "没有搜到相关视频", verify: "\(SITE)/search/video?q=\(enc(state.word))") {}.id(state.submitted)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(tips, id: \.self) { w in
                            Button { go(w) } label: { HStack(spacing: 12) { Image(systemName: "magnifyingglass").font(.system(size: 14)).foregroundStyle(Color.dim); Text(w).lineLimit(1); Spacer() }.frame(height: 46) }.buttonStyle(Tappable())
                        }
                    }.padding(.horizontal, 20).padding(.leading, insets.leading)
                }.scrollDismissesKeyboard(.immediately)
            }
        }
        .padding(.top, insets.top)
        .task(id: state.word) {
            guard !state.word.trimmingCharacters(in: .whitespaces).isEmpty, state.word != state.submitted else { tips = []; return }
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled else { return }
            if let l = try? await app.api.suggest(state.word), !Task.isCancelled { tips = l }
        }
    }
    private func go(_ w: String) {
        let word = w.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { return }
        focused = false
        state.word = word; state.submitted = word
        state.feed = VideoFeed { try await app.api.search(word, $0) }
    }
}
