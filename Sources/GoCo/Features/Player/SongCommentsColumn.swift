import SwiftUI

#if os(iOS)
struct SongCommentsColumn: View {
    let track: Track
    @ObservedObject private var model: SongCommentsStore
    @EnvironmentObject private var account: AccountStore
    @Environment(\.openLogin) private var openLogin
    @Environment(\.nowPlayingFlushPanelEdges) private var flushPanelEdges
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isComposing: Bool
    @State private var deleting: SongComment?

    init(track: Track, model: SongCommentsStore) {
        self.track = track
        self.model = model
    }

    private var trackProvider: MusicProvider { account.provider(for: track) }

    private var isSignedInOnTrackProvider: Bool {
        account.isLoggedIn(on: trackProvider)
    }

    private var signedInUserID: Int? {
        if trackProvider == .netease { return account.authenticatedAccountID }
        guard let userID = AggregateMode.shared.userID(of: trackProvider) else { return nil }
        return PlatformMusicAPI.identifier(provider: trackProvider, kind: "account", value: userID)
    }

    private var accountKey: String? {
        signedInUserID.map { "\(trackProvider.rawValue):\($0)" }
    }

    private var canPost: Bool {
        trackProvider == .netease || (PluginManager.shared.adapter(for: trackProvider)?.supportsPostingComments == true)
    }

    private var canLike: Bool {
        trackProvider == .netease || (PluginManager.shared.adapter(for: trackProvider)?.supportsLikingComments == true)
    }

    private var canDelete: Bool {
        trackProvider == .netease || (PluginManager.shared.adapter(for: trackProvider)?.supportsDeletingComments == true)
    }

    var body: some View {
        column
        .modifier(PlayerPanelKeyboardInset())
        .task(id: accountKey) {
            await model.open(accountKey: accountKey)
        }
        .alert("无法完成评论操作", isPresented: Binding(
            get: { model.actionError != nil },
            set: { if !$0 { model.actionError = nil } }
        )) {
            Button("好", role: .cancel) { model.actionError = nil }
        } message: {
            Text(model.actionError ?? "")
        }
        .confirmationDialog("要删除此评论吗？", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible) {
            if let comment = deleting {
                Button("删除评论", role: .destructive) {
                    Task { await model.delete(comment) }
                    deleting = nil
                }
            }
            Button("取消", role: .cancel) { deleting = nil }
        }
    }

    private var column: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.component) {
            HStack(alignment: .center, spacing: Theme.Spacing.component) {
                Text("歌曲评论")
                    .font(Theme.Typography.sectionTitle.weight(.bold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                Picker("评论排序", selection: Binding(
                    get: { model.sort },
                    set: { sort in Task { await model.select(sort) } }
                )) {
                    Text("热门").tag(SongCommentSort.hot)
                    Text("最新").tag(SongCommentSort.latest)
                }
                .pickerStyle(.segmented)
                .frame(width: 164)
                .disabled(model.isSubmitting)
            }

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if canPost { composer }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, flushPanelEdges ? 0 : Theme.Layout.contentInset)
        .padding(.top, flushPanelEdges ? 0 : Theme.Spacing.component)
        .padding(.bottom, flushPanelEdges ? 0 : Theme.Spacing.small)
    }

    private enum CommentsPhase: Equatable {
        case loading, error, empty, ready
    }

    private var commentsPhase: CommentsPhase {
        if model.comments.isEmpty {
            if model.isLoading { return .loading }
            if model.errorMessage != nil { return .error }
            return .empty
        }
        return .ready
    }

    private var content: some View {
        // Keep this ScrollView mounted throughout loading and refreshing. Its
        // refreshable task belongs to the scroll view's lifetime.
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: Theme.Spacing.section) {
                if model.comments.isEmpty {
                    if model.isLoading {
                        ProgressView().tint(.white)
                            .frame(maxWidth: .infinity, minHeight: 140)
                            .transition(.opacity)
                    } else if let error = model.errorMessage {
                        VStack(spacing: Theme.Spacing.component) {
                            Text(error).foregroundStyle(.white.opacity(0.65))
                            Button("重新加载") { Task { await model.reload() } }
                                .buttonStyle(.bordered)
                            if !isSignedInOnTrackProvider {
                                Button("登录\(trackProvider.name)", action: openLogin)
                            }
                        }
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, minHeight: 140)
                        .transition(.opacity)
                    } else {
                        Text("尚无评论")
                            .font(Theme.Typography.body)
                            .foregroundStyle(.white.opacity(0.6))
                            .frame(maxWidth: .infinity, minHeight: 140)
                            .transition(.opacity)
                    }
                }
                if let error = model.refreshError {
                    VStack(spacing: Theme.Spacing.small) {
                        Text(error).font(Theme.Typography.caption).foregroundStyle(.white.opacity(0.6))
                        Button("刷新") { Task { await model.reload() } }
                    }
                    .frame(maxWidth: .infinity)
                    .transition(.opacity)
                }
                ForEach(model.comments) { comment in
                    commentRow(comment)
                        .transition(.opacity)
                }
                if model.hasMore {
                    VStack(spacing: Theme.Spacing.small) {
                        if let error = model.loadMoreError {
                            Text(error).font(Theme.Typography.caption).foregroundStyle(.white.opacity(0.6))
                                .transition(.opacity)
                        }
                        Button {
                            Task { await model.loadMore() }
                        } label: {
                            Group {
                                if model.isLoadingMore {
                                    ProgressView().tint(.white)
                                        .transition(.opacity)
                                } else {
                                    Text(model.loadMoreError == nil ? "加载更多" : "重试")
                                        .transition(.opacity)
                                }
                            }
                            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.quick, value: model.isLoadingMore)
                        }
                        .disabled(model.isLoading || model.isLoadingMore)
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: model.loadMoreError != nil)
                }
            }
            .padding(.vertical, Theme.Spacing.control)
            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: commentsPhase)
            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: model.sort)
            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: model.refreshError != nil)
            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: model.comments.map(\.id))
        }
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
        .refreshable { await model.reload() }
    }

    private func commentRow(_ comment: SongComment) -> some View {
        HStack(alignment: .top, spacing: Theme.Spacing.control) {
            CachedAsyncImage(url: comment.user.avatarUrl?.resizedImageURL(96), animated: false)
                .frame(width: 34, height: 34)
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                        Text(comment.user.nickname)
                            .font(Theme.Typography.secondary.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.7))
                        Text(comment.date, style: .date)
                            .font(Theme.Typography.caption)
                            .foregroundStyle(.white.opacity(0.4))
                    }
                    Spacer(minLength: 4)
                    Button {
                        if requiresLogin() { return }
                        Task { await model.toggleLike(comment) }
                    } label: {
                        HStack(spacing: Theme.Spacing.tight) {
                            Text(comment.likedCount.formatted())
                                .font(Theme.Typography.caption)
                                .monospacedDigit()
                                .contentTransition(reduceMotion ? .identity : .numericText())
                            Image(systemName: comment.liked ? "hand.thumbsup.fill" : "hand.thumbsup")
                                .font(.system(size: 14))
                                .symbolTransition(comment.liked ? "hand.thumbsup.fill" : "hand.thumbsup")
                        }
                        .foregroundStyle(.white.opacity(comment.liked ? 1 : 0.5))
                        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.snappy, value: comment.liked)
                        .animation(reduceMotion ? nil : AppAnimation.quick, value: comment.likedCount)
                        .frame(minWidth: 44, minHeight: 34)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                    .disabled(model.busyCommentIDs.contains(comment.id) || !canLike)
                    .accessibilityLabel(comment.liked ? "取消点赞" : "点赞评论")
                }
                Text(comment.content)
                    .font(Theme.Typography.body)
                    .foregroundStyle(.white.opacity(0.9))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(Array(comment.beReplied.enumerated()), id: \.offset) { _, reply in
                    Text((reply.user.map { "@\($0.nickname)：" } ?? "")
                         + (reply.content ?? String(localized: "原评论已删除")))
                        .font(Theme.Typography.secondary)
                        .foregroundStyle(.white.opacity(0.55))
                        .padding(Theme.Spacing.control)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                }
                Button("回复") {
                    if requiresLogin() { return }
                    model.replyingTo = comment
                    isComposing = true
                }
                .disabled(!canPost)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.5))
                .buttonStyle(.pressable)
            }
        }
        .contextMenu {
            Button("回复") {
                if requiresLogin() { return }
                model.replyingTo = comment
                isComposing = true
            }
            .disabled(!canPost)
            if canDelete, let signedInUserID, signedInUserID == comment.user.userId {
                Button("删除评论", role: .destructive) { deleting = comment }
            }
        }
    }

    @ViewBuilder
    private var composer: some View {
        if !isSignedInOnTrackProvider {
            Button(action: openLogin) {
                Text("登录后参与评论")
                    .font(Theme.Typography.body.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.cardPress)
        } else {
            VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                if let reply = model.replyingTo {
                    HStack {
                        Text("回复 @\(reply.user.nickname)")
                            .font(Theme.Typography.caption)
                            .foregroundStyle(.white.opacity(0.65))
                            .lineLimit(1)
                        Spacer()
                        Button { model.replyingTo = nil } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.white.opacity(0.6))
                                .frame(width: 32, height: 32)
                        }
                        .buttonStyle(.pressable)
                        .accessibilityLabel("取消回复")
                    }
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
                HStack(alignment: .bottom, spacing: Theme.Spacing.control) {
                    TextField("发表评论…", text: $model.draft, axis: .vertical)
                        .font(Theme.Typography.body)
                        .lineLimit(1...4)
                        .focused($isComposing)
                        .disabled(model.isSubmitting)
                        .padding(Theme.Spacing.control)
                        .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                    Button {
                        Task {
                            if await model.send() {
                                isComposing = false
                                ToastCenter.shared.show(String(localized: "已发送评论"))
                            }
                        }
                    } label: {
                        Group {
                            if model.isSubmitting {
                                ProgressView().tint(.white)
                                    .transition(.opacity)
                            } else {
                                Image(systemName: "arrow.up").font(.system(size: 17, weight: .bold))
                                    .transition(.opacity)
                            }
                        }
                        .frame(width: 42, height: 42)
                        .background(.white.opacity(0.15), in: Circle())
                        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.quick, value: model.isSubmitting)
                    }
                    .buttonStyle(.pressable)
                    .disabled(model.isSubmitting || model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel(model.replyingTo == nil ? "发送评论" : "发送回复")
                }
            }
            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.snappy, value: model.replyingTo?.id)
        }
    }

    private func requiresLogin() -> Bool {
        guard isSignedInOnTrackProvider else {
            openLogin()
            return true
        }
        return false
    }
}

/// The player ignores the system keyboard inset, so panels with text fields
/// shorten themselves while the keyboard is over them.
struct PlayerPanelKeyboardInset: ViewModifier {
    var enabled = true
    #if os(iOS)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var keyboardFrame = CGRect.null
    @State private var keyboardWindow = CGRect.zero
    @State private var keyboardAnimation: Animation?
    #endif

    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(iOS)
        if enabled {
            GeometryReader { geometry in
                let bottomInset = SongCommentsKeyboardLayout.bottomInset(
                    column: geometry.frame(in: .global), keyboard: keyboardFrame, window: keyboardWindow
                )
                content
                    .padding(.bottom, bottomInset)
                    .animation(keyboardAnimation, value: bottomInset)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) {
                update($0)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) {
                update($0, hiding: true)
            }
        } else {
            content
        }
        #else
        content
        #endif
    }

    #if os(iOS)
    private func animation(duration: Double, curve: Int) -> Animation? {
        guard duration > 0, !reduceMotion else { return nil }
        switch curve {
        case UIView.AnimationCurve.easeInOut.rawValue:
            return .easeInOut(duration: duration)
        case UIView.AnimationCurve.easeIn.rawValue:
            return .easeIn(duration: duration)
        case UIView.AnimationCurve.easeOut.rawValue:
            return .easeOut(duration: duration)
        case UIView.AnimationCurve.linear.rawValue:
            return .linear(duration: duration)
        default:
            // UIKit keyboard curve 7 uses a fast-out deceleration profile.
            return .timingCurve(0.32, 0.72, 0, 1, duration: duration)
        }
    }

    private func update(_ notification: Notification, hiding: Bool = false) {
        let info = notification.userInfo ?? [:]
        let duration = info[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
        let curve = info[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int ?? 7
        let screenFrame = info[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect ?? .null
        keyboardAnimation = animation(duration: duration, curve: curve)
        // Hiding needs no window: the app may be leaving the foreground.
        guard !hiding, !screenFrame.isNull else {
            keyboardFrame = .null
            return
        }
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .filter({ $0.activationState == .foregroundActive })
            .flatMap(\.windows).first(where: \.isKeyWindow) else { return }
        keyboardWindow = window.bounds
        keyboardFrame = window.convert(screenFrame, from: window.screen.coordinateSpace)
    }
    #endif
}
#endif

/// Frames are in the hosting window's coordinates, including in Split View.
/// Floating keyboards should not resize an entire column.
enum SongCommentsKeyboardLayout {
    static func bottomInset(column: CGRect, keyboard: CGRect, window: CGRect) -> CGFloat {
        guard !keyboard.isNull, !keyboard.isEmpty, !window.isEmpty,
              keyboard.width >= window.width * 0.9,
              keyboard.maxY >= window.maxY - 1,
              column.intersects(keyboard) else { return 0 }
        return min(column.height, max(0, column.maxY - keyboard.minY + 12))
    }
}
