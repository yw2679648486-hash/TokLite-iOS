import SwiftUI
import UIKit

enum PanelDrag { case moved(CGFloat), ended(CGFloat) }

/// 评论栏。跟着当前视频走：换一条就整块换成那条的评论，草稿、展开状态各归各的。
struct CommentPanel: View {
    let aweme: Aweme
    let thread: CommentThread
    let stage: Stage
    let bottom: CGFloat
    let onDrag: (PanelDrag) -> Void
    @State private var maxY: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            header
            CommentList(a: aweme, t: thread).id(thread.awemeId).transition(.opacity)
            Rectangle().fill(Color.line).frame(height: 1)
            Composer(a: aweme, t: thread, stage: stage).id("c\(thread.awemeId)")
        }
        .animation(.smooth(duration: 0.16), value: thread.awemeId)
        // 键盘弹起来时只抬输入框，不顶整个界面
        .padding(.bottom, max(bottom, maxY - Keyboard.shared.top))
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { maxY = $0 }
        .accessibilityElement(children: .contain).accessibilityIdentifier("comments")
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text("评论").font(.app(16, .semibold))
            Text(short(thread.total)).font(.app(14)).foregroundStyle(Color.dim).accessibilityIdentifier("commentCount")
            Spacer()
            Button { withAnimation(.smooth(duration: 0.32)) { app.prefs.commentsOpen = false } } label: { Image(systemName: "xmark").font(.system(size: 15, weight: .medium)).foregroundStyle(Color.dim).frame(width: 44, height: 44) }
                .buttonStyle(Tappable()).accessibilityLabel("收起评论").accessibilityIdentifier("closeComments")
        }
        .padding(.leading, 16).padding(.trailing, 4).contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { onDrag(.moved($0.translation.height)) }.onEnded { onDrag(.ended(max($0.translation.height, $0.predictedEndTranslation.height * 0.5))) })
    }
}

private struct CommentList: View {
    let a: Aweme
    let t: CommentThread

    var body: some View {
        let p = app.prefs
        Group {
            if t.items.isEmpty {
                if let e = t.error { Problem(error: e, verify: a.shareUrl) { t.more() } }
                else if t.loaded && !t.hasMore { Text("还没有评论").foregroundStyle(Color.dim).frame(maxWidth: .infinity, maxHeight: .infinity) }
                else { Busy() }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(t.items) { c in
                            CommentRow(c: c, a: a, t: t, floor: c.id, nested: false)
                            if let r = t.replies[c.id], r.expanded { ForEach(r.items) { CommentRow(c: $0, a: a, t: t, floor: c.id, nested: true) } }
                            if c.replies > 0 { MoreReplies(c: c, t: t) }
                        }
                        Group {
                            if t.error != nil { Button("没加载出来，点这里重试") { t.more() }.foregroundStyle(Color.dim) }
                            else if t.hasMore { ProgressView().tint(Color.dim) }
                            else { Text("没有更多评论了").foregroundStyle(Color.dim) }
                        }
                        .font(.app(12.5)).frame(maxWidth: .infinity).padding(18)
                        .onAppear { if t.error == nil { t.more() } }
                        .onChange(of: t.items.count) { if t.error == nil && t.items.count < 15 { t.more() } }
                    }.padding(.bottom, 10)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
        // 刚打开翻译、换了语言时，把已经在屏上的也翻了
        .task(id: "\(p.trComments)\(p.trTarget)\(p.trOwnApi)") { app.translator.comments(t.items + t.replies.values.flatMap(\.items)) }
    }
}

private struct MoreReplies: View {
    let c: Comment
    let t: CommentThread
    var body: some View {
        let r = t.replies[c.id], open = r?.expanded == true, left = c.replies - (r?.items.count ?? 0)
        HStack(spacing: 14) {
            if r?.loading == true { ProgressView().controlSize(.small).tint(Color.dim) }
            else {
                if !open || (r?.hasMore == true && left > 0) { Button(open ? "展开更多回复" : "展开 \(c.replies) 条回复") { t.moreReplies(c.id) }.foregroundStyle(Color.soft).accessibilityIdentifier("moreReplies") }
                if open { Button("收起") { r?.expanded = false }.foregroundStyle(Color.dim) }
            }
        }
        .buttonStyle(Tappable()).font(.app(13)).frame(minHeight: 32).padding(.leading, 62).padding(.bottom, 4)
    }
}

private struct CommentRow: View {
    let c: Comment
    let a: Aweme
    let t: CommentThread
    let floor: String
    let nested: Bool

    var body: some View {
        let p = app.prefs, size = p.fontComment, liked = t.liked[c.id] ?? c.digged
        let tr = p.trComments ? app.translator.of(c.text) : nil, only = tr != nil && !p.trBoth
        HStack(alignment: .top, spacing: 10) {
            Button { owner() } label: { RemoteImage(url: c.avatar, pixels: 120).frame(width: nested ? 26 : 36, height: nested ? 26 : 36).background(Color.line).clipShape(Circle()) }
                .buttonStyle(Tappable()).accessibilityLabel("\(c.name) 的主页")
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(c.name).font(.app(13, extra: size)).foregroundStyle(Color.dim).lineLimit(1).onTapGesture { owner() }
                    if c.uid != nil && c.uid == a.author.uid { Text("作者").font(.system(size: 10)).padding(.horizontal, 4).padding(.vertical, 1).background(Color.accent, in: RoundedRectangle(cornerRadius: 3)) }
                }
                if !c.text.isEmpty || c.replyToName != nil {
                    (reply + Text(only ? tr ?? "" : c.text)).font(.app(14.5, extra: size)).lineSpacing(3)
                    if let tr, !only { Text(tr).font(.app(14.5, extra: size)).foregroundStyle(Color.translated).lineSpacing(3).accessibilityIdentifier("translated") }
                }
                ForEach(Array(c.images.enumerated()), id: \.offset) { _, i in
                    let ratio = i.width > 0 && i.height > 0 ? min(2, max(0.5, CGFloat(i.width) / CGFloat(i.height))) : 1
                    Button { withAnimation(.smooth(duration: 0.2)) { app.nav.image = i.full } } label: { RemoteImage(url: i.thumb, pixels: 520).frame(width: 130 * ratio, height: 130).background(Color.line).clipShape(RoundedRectangle(cornerRadius: 8)) }
                        .buttonStyle(Tappable()).accessibilityLabel("评论图片").padding(.top, 4)
                }
                HStack(spacing: 14) { Text(ago(c.time)).foregroundStyle(Color.dim); Text("回复").foregroundStyle(Color.soft) }.font(.app(12, extra: size)).padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { like(!liked) } label: {
                VStack(spacing: 3) {
                    Image(systemName: liked ? "heart.fill" : "heart").font(.system(size: 15)).foregroundStyle(liked ? Color.accent : .dim)
                    let n = c.digg + (liked ? 1 : 0) - (c.digged ? 1 : 0)
                    if n > 0 { Text(short(n)).font(.system(size: 11)).foregroundStyle(Color.dim) }
                }.frame(width: 44).padding(.vertical, 6)
            }.buttonStyle(Tappable()).accessibilityLabel("赞")
        }
        .padding(.leading, nested ? 62 : 16).padding(.trailing, 4).padding(.top, 9).padding(.bottom, 6)
        .contentShape(Rectangle())
        .onTapGesture { t.replyTo = target }
        .contextMenu {
            Button("复制评论", systemImage: "doc.on.doc") { copy(c.text) }
            if let tr { Button("复制译文", systemImage: "character.bubble") { copy(tr) } }
            Button("回复", systemImage: "arrowshape.turn.up.left") { t.replyTo = target }
        }
    }

    private var reply: Text { c.replyToName.map { Text("回复 ") + Text($0).foregroundStyle(Color.dim) + Text("：") } ?? Text("") }
    private var target: ReplyTarget { ReplyTarget(thread: floor, target: nested ? c.id : nil, name: c.name) }
    private func copy(_ s: String) { UIPasteboard.general.string = s; app.nav.toast("已复制") }
    /// 进评论者主页：先用评论里有的资料，作品回来再补全
    private func owner() { app.nav.author(Aweme(id: c.id, author: Author(name: c.name, handle: c.handle, avatar: c.avatar, secUid: c.sec, uid: c.uid))) }
    private func like(_ on: Bool) {
        let before = t.liked[c.id]
        t.liked[c.id] = on
        app.nav.attempt { do { try await app.api.likeComment(a.id, c.id, on) } catch { t.liked[c.id] = before; throw error } }
    }
}

private struct Composer: View {
    let a: Aweme
    let t: CommentThread
    let stage: Stage
    @FocusState private var focused: Bool
    @State private var sending = false

    var body: some View {
        @Bindable var t = t
        VStack(alignment: .leading, spacing: 6) {
            if let r = t.replyTo {
                HStack {
                    Text("回复 \(r.name)").lineLimit(1)
                    Spacer()
                    Button { t.replyTo = nil } label: { Image(systemName: "xmark").frame(width: 30, height: 24) }.buttonStyle(Tappable()).accessibilityLabel("取消回复")
                }.font(.app(12.5)).foregroundStyle(Color.dim).padding(.leading, 6)
            }
            HStack(alignment: .bottom, spacing: 6) {
                if app.cookies.loggedIn {
                    TextField("留下你的精彩评论吧", text: $t.draft, prompt: Text("留下你的精彩评论吧").foregroundStyle(Color.dim), axis: .vertical).lineLimit(1...4).font(.app(15)).focused($focused).padding(.vertical, 10).accessibilityIdentifier("commentInput")
                    if !t.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button(sending ? "发送中" : "发送", action: send).font(.app(15, .semibold)).foregroundStyle(Color.accent).disabled(sending).frame(height: 40).padding(.horizontal, 6)
                    }
                } else {
                    Button { app.nav.login() } label: { Text("登录后发表评论").font(.app(14.5)).foregroundStyle(Color.dim).frame(maxWidth: .infinity, alignment: .leading).frame(height: 40) }
                        .buttonStyle(Tappable()).accessibilityIdentifier("loginToComment")
                }
            }.padding(.leading, 14).padding(.trailing, 6).background(Color(red: 0x23 / 255, green: 0x26 / 255, blue: 0x2F / 255), in: RoundedRectangle(cornerRadius: 12))
        }
        .padding(10)
        .onChange(of: focused || sending) { _, v in stage.typing = v }
        .onChange(of: t.replyTo) { if t.replyTo != nil && app.cookies.loggedIn { focused = true } }
        .onDisappear { stage.typing = false }
    }

    private func send() {
        let text = t.draft.trimmingCharacters(in: .whitespacesAndNewlines), to = t.replyTo
        guard !text.isEmpty, !sending else { return }
        sending = true
        app.nav.attempt {
            defer { sending = false }
            let c = try await app.api.publish(a.id, text, thread: to?.thread, replyTo: to?.target)
            if let to {
                let r = t.replies[to.thread] ?? ReplyThread()
                t.replies[to.thread] = r
                r.expanded = true; r.items.append(c)
            } else { t.items.insert(c, at: 0) }
            t.total += 1; t.draft = ""; t.replyTo = nil
            focused = false
            app.nav.toast("已发送")
        }
    }
}
