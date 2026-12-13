#if os(iOS)
import ComusicMusicKit
import SwiftUI

/// GoCo's iPhone root: watch status, the imported library, and the way in.
/// It stays a small standalone screen rather than a copy of the Comusic home:
/// GoCo never reads a platform account, download or playlist of another
/// product, so its first milestone is its own library plus a watch hand-off.
public struct GoCoRootView: View {
    @Environment(\.colorScheme) private var colorScheme

    public init() {}

    public var body: some View {
        NavigationStack {
            ScrollView {
                GoCoHomeView()
                    .padding(20)
            }
            .background(background)
            .navigationTitle("GoCo")
            .navigationBarTitleDisplayMode(.large)
        }
    }

    private var background: some View {
        LinearGradient(
            colors: colorScheme == .dark
                ? [Color(red: 0.10, green: 0.12, blue: 0.11), Color(red: 0.16, green: 0.14, blue: 0.12)]
                : [Color(red: 0.97, green: 0.96, blue: 0.93), Color(red: 0.92, green: 0.93, blue: 0.90)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .ignoresSafeArea()
    }
}
#endif
