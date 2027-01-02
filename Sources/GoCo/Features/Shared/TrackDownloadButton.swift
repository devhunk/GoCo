import SwiftUI

/// A fixed-width row action shown only for already-downloaded tracks or legacy pending jobs.
struct TrackDownloadButton: View {
    let track: Track
    var isVisible = true

    @ObservedObject private var state: TrackDownloadState
    @FocusState private var isFocused: Bool
    @State private var isSubmitting = false
    @State private var confirmRemoval = false
    @State private var isRemoving = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(track: Track, isVisible: Bool = true) {
        self.track = track
        self.isVisible = isVisible
        _state = ObservedObject(wrappedValue: DownloadManager.shared.trackState(for: track.id))
    }

    private var downloads: DownloadManager { .shared }
    private var status: DownloadStatus? { state.status }
    private var isDownloaded: Bool { state.isDownloaded }
    private var isActive: Bool { status?.isInProgress == true }
    private var showsControl: Bool { track.platformSong?.kugouCloud == nil && (isDownloaded || status != nil) }
    private var title: String {
        if isActive || isSubmitting { return String(localized: "停止下载") }
        if isDownloaded { return String(localized: "移除下载") }
        return String(localized: "取消下载")
    }
    var body: some View {
        Button(action: activate) {
            TrackDownloadButtonIcon(isActive: isActive || isSubmitting, isComplete: isDownloaded && status == nil,
                                    showsFraction: isActive, progress: state.progress)
                .foregroundStyle(isDownloaded && status == nil && !isSubmitting ? Color.secondary : Theme.accent)
                .frame(width: 24, height: 24)
                .contentShape(Circle())
        }
        .buttonStyle(.pressable)
        .focused($isFocused)
        .opacity(showsControl ? 1 : 0)
        .animation(reduceMotion ? nil : AppAnimation.quick, value: showsControl)
        .animation(reduceMotion ? nil : AppAnimation.quick, value: isDownloaded)
        .animation(reduceMotion ? nil : AppAnimation.quick, value: isSubmitting)
        .animation(reduceMotion ? nil : AppAnimation.quick, value: status)
        .allowsHitTesting(showsControl)
        .accessibilityHidden(!showsControl)
        .disabled(isSubmitting || isRemoving)
        .accessibilityLabel(title)
        .accessibilityHint(track.name)
        .accessibilityIdentifier("track-download-\(track.id)")
        .help(title)
        .alert("要移除此下载吗？", isPresented: $confirmRemoval) {
            Button("移除下载", role: .destructive) { removeDownload() }
            Button("取消", role: .cancel) {}
        }
        .contextMenu {
            if let jobID = state.jobID, let status {
                if [.queued, .resolving, .downloading, .waitingNetwork].contains(status) {
                    Button("暂停下载") {
                        #if os(iOS)
                        AppHaptics.lightImpact()
                        #endif
                        Task { await downloads.pause(jobID) }
                    }
                }
                Button("取消下载") {
                    #if os(iOS)
                    AppHaptics.lightImpact()
                    #endif
                    Task { await downloads.cancel(jobID) }
                }
            } else if isDownloaded {
                Button("移除下载", role: .destructive) { confirmRemoval = true }
            }
        }
    }

    private func activate() {
        guard !isSubmitting, !isRemoving else { return }
        if let jobID = state.jobID {
            #if os(iOS)
            AppHaptics.lightImpact()
            #endif
            isSubmitting = true
            Task {
                defer { isSubmitting = false }
                await downloads.cancel(jobID)
            }
            return
        }
        if isDownloaded {
            confirmRemoval = true
        }
    }

    private func removeDownload() {
        guard !isRemoving else { return }
        #if os(iOS)
        AppHaptics.lightImpact()
        #endif
        isRemoving = true
        Task {
            defer { isRemoving = false }
            let succeeded = await downloads.deleteLocalAudio(trackIDs: [track.id])
            #if os(iOS)
            await MainActor.run { AppHaptics.notification(succeeded ? .success : .error) }
            #endif
            if !succeeded { ToastCenter.shared.show(String(localized: "部分下载未能移除，请重试")) }
        }
    }
}

/// The ring is the only part that follows the byte counter, so it observes the
/// per-track fraction on its own and leaves the button's body alone.
private struct TrackDownloadButtonIcon: View {
    let isActive: Bool
    let isComplete: Bool
    let showsFraction: Bool
    @ObservedObject var progress: TrackProgressState

    var body: some View {
        DownloadButtonIcon(isActive: isActive, isComplete: isComplete, progress: showsFraction ? progress.fraction : nil,
                           size: 16, symbolSize: 12, completedSymbol: "arrow.down.circle.fill")
    }
}
