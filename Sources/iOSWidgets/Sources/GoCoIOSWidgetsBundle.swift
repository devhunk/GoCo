#if os(iOS)
import SwiftUI
import WidgetKit

@main
enum GoCoIOSWidgetsMain {
    static func main() {
        #if canImport(ActivityKit)
        if #available(iOS 18.0, *) {
            GoCoIOSWidgetsBundleIOS18.main()
        } else {
            GoCoIOSWidgetsBundleLegacy.main()
        }
        #else
        GoCoIOSWidgetsBundleLegacy.main()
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
#endif

struct GoCoIOSWidgetsBundleLegacy: WidgetBundle {
    var body: some Widget {
        #if canImport(ActivityKit)
        GoCoPlaybackLiveActivityLegacyWidget()
        #endif
    }
}
#endif
