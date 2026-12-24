#if os(iOS)
import SwiftUI
import WidgetKit

@main
enum GoCoIOSWidgetsMain {
    static func main() {
        #if canImport(ActivityKit)
        if #available(iOS 18.0, *) {
            GoCoIOSWidgetsBundleIOS18.main()
        } else if #available(iOS 16.1, *) {
            GoCoIOSWidgetsBundleLegacy.main()
        }
        #endif
    }
}

#if canImport(ActivityKit)
@available(iOS 18.0, *)
struct GoCoIOSWidgetsBundleIOS18: WidgetBundle {
    var body: some Widget {
        GoCoPlaybackLiveActivityWidget()
    }
}

@available(iOS 16.1, *)
struct GoCoIOSWidgetsBundleLegacy: WidgetBundle {
    var body: some Widget {
        GoCoPlaybackLiveActivityLegacyWidget()
    }
}
#endif
#endif
