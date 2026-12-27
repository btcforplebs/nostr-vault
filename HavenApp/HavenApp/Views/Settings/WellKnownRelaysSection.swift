import SwiftUI

/// Settings › Relays › Advanced: "Check well-known relays for messages".
struct WellKnownRelaysSection: View {
    typealias Words = WellKnownRelaysSetting.Words

    @StateObject private var setting = WellKnownRelaysSetting(read: Self.engineState, set: { SetWellKnownRelaysC($0 ? 1 : 0) == 0 })

    var body: some View {
        Section {
            if let state = setting.state {
                Toggle(isOn: Binding(get: { state.on }, set: { on in Task { await setting.change(on) } })) {
                    Text(Words.title).font(.appBody)
                }
                .disabled(setting.saving)
                if setting.notSaved {
                    Text(Words.notSaved).font(.appCaption).foregroundColor(.red)
                }
                if !state.relays.isEmpty {
                    Text(state.relays.map(RelayMatrix.label).joined(separator: ", "))
                        .font(.appCaption)
                        .foregroundColor(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Words.title).font(.appBody)
                    Text(Words.notReady).font(.appCaption).foregroundColor(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text("Messages")
        } footer: {
            Text(Words.explained)
        }
        .task { await setting.follow() }
    }

    @Sendable nonisolated private static func engineState() -> WellKnownRelaysSetting.State? {
        guard let answer = WellKnownRelaysC() else { return nil }
        defer { free(answer) }
        return .parse(String(cString: answer))
    }
}
