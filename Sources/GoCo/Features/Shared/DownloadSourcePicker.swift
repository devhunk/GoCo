import SwiftUI

/// A song waiting for playback source selection.
struct DownloadSourceRequest: Identifiable {
    let id = UUID()
    let track: Track
}

/// One section per enabled custom source, one row per platform and tier.
struct CustomSourceSections: View {
    @ObservedObject var search: DownloadSourceSearch
    var bestPin: CustomSourcePin?
    var currentPin: CustomSourcePin?
    let action: (CustomSourcePin, DownloadCandidateResult.Found) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ForEach(search.sources) { source in
            Section {
                if let failure = source.failure {
                    Text(failure).font(.callout).foregroundStyle(.secondary)
                        .transition(.opacity)
                } else if source.platforms.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在加载音源").foregroundStyle(.secondary)
                    }
                    .transition(.opacity)
                }
                ForEach(source.platforms) { platform in
                    ForEach(platform.rows) { row in
                        candidateRow(row, platform: platform)
                    }
                }
            } header: {
                HStack(spacing: 6) {
                    Text(source.name)
                    if source.isLoading, source.failure == nil {
                        ProgressView().controlSize(.mini)
                            .transition(.opacity)
                    }
                }
                .animation(reduceMotion ? AppAnimation.quick : AppAnimation.quick, value: source.isLoading)
            }
            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: source.platforms.isEmpty)
            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: source.isLoading)
        }
    }

    private func candidateRow(_ row: DownloadSourceSearch.Row, platform: DownloadSourceSearch.Platform) -> some View {
        let requested = CustomSourcePin.quality(token: row.pin.token)
        let found: DownloadCandidateResult.Found? = if case .found(let value)? = row.result { value } else { nil }
        return Button {
            #if os(iOS)
            AppHaptics.lightImpact()
            #endif
            if let found { action(row.pin, found) }
        } label: {
            SourceOptionLabel(title: "\(platform.name) · \(requested.displayName)",
                              detail: Self.detail(row.result, requested: requested),
                              isLoading: row.result == nil, isAvailable: found != nil,
                              isBest: row.pin == bestPin, isCurrent: row.pin == currentPin)
        }
        .disabled(found == nil)
    }

    static func detail(_ result: DownloadCandidateResult?, requested: AudioQuality) -> String {
        switch result {
        case nil:
            return String(localized: "正在查询…")
        case .failed(let reason):
            return reason
        case .found(let found):
            var parts = [AudioQualityOption.unifiedTitle(quality: found.quality, bitrate: found.bitrate, estimated: true),
                         found.format.rawValue.uppercased(),
                         ByteCountFormatter.string(fromByteCount: found.byteCount, countStyle: .file),
                         String(format: String(localized: "%.1f 秒"), found.elapsed)]
            if DownloadSourceSearch.rank(found.quality) < DownloadSourceSearch.rank(requested) {
                parts[0] = String(localized: "实际为 \(parts[0])")
            }
            return parts.joined(separator: " · ")
        }
    }
}

/// A source row: title, a detail line, and its state on the trailing edge.
struct SourceOptionLabel: View {
    let title: String
    let detail: String
    var isLoading = false
    var isAvailable = true
    var isBest = false
    var isCurrent = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).foregroundStyle(isAvailable || isLoading ? .primary : .secondary)
                    if isBest {
                        Text("最佳")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Theme.accent.opacity(0.12), in: Capsule())
                            .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
                    }
                }
                .animation(reduceMotion ? AppAnimation.quick : AppAnimation.snappy, value: isBest)
                if !detail.isEmpty {
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            ZStack {
                ProgressView().controlSize(.small)
                    .opacity(isLoading ? 1 : 0)
                Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Theme.accent)
                    .opacity(!isLoading && isCurrent ? 1 : 0)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    .opacity(!isLoading && !isCurrent && isAvailable ? 1 : 0)
            }
            .frame(width: 20, height: 20)
            .animation(reduceMotion ? nil : AppAnimation.standard, value: isLoading)
            .animation(reduceMotion ? nil : AppAnimation.snappy, value: isCurrent)
            .animation(reduceMotion ? nil : AppAnimation.standard, value: isAvailable)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}
