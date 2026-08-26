import WidgetKit
import SwiftUI

@main
struct MPMMWidgetBundle: WidgetBundle {
    var body: some Widget {
        MPMMWidget()
        RecordingLiveActivityWidget()
    }
}
