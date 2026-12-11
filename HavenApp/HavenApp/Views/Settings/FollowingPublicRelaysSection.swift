import SwiftUI

/// Settings > Feed: the switch behind Following's one-time public-relays card
/// (`FollowingPublicRelaysCard`). Off by default.
struct FollowingPublicRelaysSection: View {
    @EnvironmentObject var configService: ConfigService

    var body: some View {
        Section {
            Toggle(FollowingPublicRelays.settingLabel, isOn: Binding(
                get: { configService.config.followingPublicRelays ?? false },
                set: { configService.config.followingPublicRelays = $0 }
            ))
        } header: {
            Text("Following")
        } footer: {
            Text(FollowingPublicRelays.settingFooter)
        }
    }
}
