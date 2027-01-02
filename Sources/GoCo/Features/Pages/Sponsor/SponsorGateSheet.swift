#if os(iOS)
import GoCoMusicKit
import SwiftUI

/// Global TestFlight-safe sheet presented when a gated feature requests unlock UI.
struct SponsorGateSheet: View {
    let reason: SponsorGateReason
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SponsorEntitlementView(gateReason: reason, showsNavigationTitle: false)
                .navigationTitle("赞助权益")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                            .accessibilityIdentifier("sponsor.sheet.done")
                    }
                }
        }
    }
}
#endif
