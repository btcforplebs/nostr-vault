import SwiftUI

/// Settings > Feed: Following's public-relays switch. On by default.
struct FollowingPublicRelaysSection: View {
    @EnvironmentObject var configService: ConfigService

    var body: some View {
        Section {
            Toggle(FollowingPublicRelays.settingLabel, isOn: Binding(
                get: { configService.config.followingPublicRelays ?? true },
                set: { configService.config.followingPublicRelays = $0 }
            ))
        } header: {
            Text("Following")
        } footer: {
            Text(FollowingPublicRelays.settingFooter)
        }
    }
}
