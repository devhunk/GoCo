import SwiftUI
import WidgetKit

@main
struct GoCoWatchWidgetsBundle: WidgetBundle {
    var body: some Widget {
        NowPlayingWidget()
        QuickPlayWidget()
    }
}
