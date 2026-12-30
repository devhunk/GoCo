import GoCoMusicKit
import SwiftUI

struct WatchUpdateSheetView: View {
    let release: AppReleaseInfo
    let currentVersion: String
    var onPostpone: () -> Void
    var onSkip: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var didTrackShown = false

    private var updateChannel: String {
        if release.appStoreURL != nil { return "appstore" }
        if release.testFlightURL != nil { return "testflight" }
        return "none"
    }

    private var guidanceText: String {
        switch (release.appStoreURL != nil, release.testFlightURL != nil) {
        case (true, false):
            return "请在 iPhone 的 App Store 中更新 GoCo，手表端将同步更新。"
        case (false, true), (false, false):
            return "请在 iPhone 的 TestFlight 中更新 GoCo，手表端将同步更新。"
        case (true, true):
            return "请在 iPhone 的 App Store 或 TestFlight 中更新 GoCo，手表端将同步更新。"
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("发现新版本")
                            .font(.headline)
                        Text("v\(currentVersion) → v\(release.version)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(WatchTheme.accent)
                    }
                    .padding(.vertical, 2)
                    .accessibilityElement(children: .combine)
                }

                if let notes = release.notes?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !notes.isEmpty {
                    Section("更新说明") {
                        Text(notes)
                            .font(.caption2)
                            .foregroundStyle(WatchTheme.secondaryText)
                    }
                }

                Section {
                    Text(guidanceText)
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.secondaryText)

                    if let appStoreURL = release.appStoreURL {
                        Button {
                            TelemetryManager.shared.track(.updatePrompt, properties: [
                                "action": .string("clicked_update"),
                                "target_version": .string(release.version),
                                "update_channel": .string("appstore"),
                                "outcome": .string("clicked_update"),
                            ])
                            openURL(appStoreURL)
                        } label: {
                            Label("打开 App Store", systemImage: "bag.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(WatchTheme.accent)
                        }
                    }

                    Button("稍后提醒") {
                        trackPostponed()
                        onPostpone()
                        dismiss()
                    }
                    .font(.caption)

                    Button("跳过此版本") {
                        onSkip()
                        dismiss()
                    }
                    .font(.caption)
                    .foregroundStyle(WatchTheme.secondaryText)
                }
            }
            .watchLibraryBackground()
            .navigationTitle("更新")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        trackPostponed()
                        onPostpone()
                        dismiss()
                    }
                }
            }
            .onAppear {
                guard !didTrackShown else { return }
                didTrackShown = true
                TelemetryManager.shared.track(.updatePrompt, properties: [
                    "action": .string("shown"),
                    "target_version": .string(release.version),
                    "update_channel": .string(updateChannel),
                    "outcome": .string("shown"),
                ])
            }
        }
    }

    private func trackPostponed() {
        TelemetryManager.shared.track(.updatePrompt, properties: [
            "action": .string("postponed"),
            "target_version": .string(release.version),
            "update_channel": .string(updateChannel),
            "outcome": .string("postponed"),
        ])
    }
}
