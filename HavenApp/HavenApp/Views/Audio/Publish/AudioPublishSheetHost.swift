import SwiftUI

/// Presents the Audio sheet for `AudioPublishSheetState`. Attached once at
/// each window root (iOS `ContentView`, Mac `MenuBarView`).
struct AudioPublishSheetHost: ViewModifier {
    @ObservedObject private var state = AudioPublishSheetState.shared

    func body(content: Content) -> some View {
        content.sheet(item: $state.request) { request in
            AudioPublishSheet(request: request)
                .environmentObject(NostrService.shared)
                .environmentObject(ConfigService.shared)
        }
    }
}
