import SwiftUI

/// Your relays as a river, the Web of Trust's sister: notes come in at the
/// top, pass your vaults and groups, and your posts go out at the bottom.
/// Opened like the WOT tab's globe: inside a navigation stack, full bleed.
struct RelayRiverView: View {
    var body: some View {
        GlobeSpace()
            .environment(\.colorScheme, .dark)
    }
}
