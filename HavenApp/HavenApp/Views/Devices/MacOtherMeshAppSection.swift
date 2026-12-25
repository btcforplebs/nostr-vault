import SwiftUI

#if os(macOS)
/// More options on a Mac › Another connection app: list the .fips address
/// an app such as nostr-vpn gives this Mac in your photo storage, and which
/// address that is. Separate from Nostr Vault's own link (was Mesh › Share
/// With Others and Advanced). The account key is never an address here
/// (Tron S3).
struct MacOtherMeshAppSection: View {
    @ObservedObject var detection: FIPSDetectionService
    @EnvironmentObject var configService: ConfigService
    @FocusState private var typing: Bool
    /// The typed address as last published, so leaving the field unchanged
    /// publishes nothing.
    @State private var publishedNpub: String?

    /// A finished address goes into the public list; half of one doesn't.
    private func publishTyped() {
        let config = configService.config
        let typed = config.fipsCustomNpub.trimmingCharacters(in: .whitespacesAndNewlines)
        guard typed != publishedNpub, typed.isEmpty || NpubValidation.typedNpub(typed) != nil else { return }
        publishedNpub = typed
        guard config.fipsPublishEnabled else { return }
        NostrService.shared.publishServerList(fipsDetectedNpub: detection.detectedNpub)
    }

    var body: some View {
        Section {
            Toggle(isOn: Binding(
                get: { configService.config.fipsPublishEnabled },
                set: { on in
                    configService.config.fipsPublishEnabled = on
                    configService.save()
                    NostrService.shared.publishServerList(fipsDetectedNpub: detection.detectedNpub)
                }
            )) {
                Text("List its address in your photo storage")
                    .font(.appBody)
                    .settingInfo(.shareFIPS)
            }
            if let url = configService.config.fipsBlossomURL(detectedNpub: detection.detectedNpub) {
                HStack {
                    Text(url)
                        .font(.appSystem(size: 11, design: .monospaced))
                        .foregroundColor(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc").font(.appSystem(size: 12))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Copy address")
                }
            }
            Picker("Address", selection: Binding(
                get: { HavenConfig.fipsAddressSource(configService.config.fipsAddressSource) },
                set: { value in
                    configService.config.fipsAddressSource = value
                    configService.save()
                    NostrService.shared.publishServerList(fipsDetectedNpub: detection.detectedNpub)
                }
            )) {
                Text(detection.detectedNpub != nil ? "From nostr-vpn" : "From nostr-vpn (none yet)").tag("detected")
                Text("Typed in").tag("custom")
            }
            if configService.config.fipsAddressSource == "custom" {
                TextField("npub1...", text: Binding(
                    get: { configService.config.fipsCustomNpub },
                    set: { value in
                        configService.config.fipsCustomNpub = value
                        configService.save()
                    }
                ))
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
                .font(.appSystem(size: 12, design: .monospaced))
                .focused($typing)
                .onAppear { publishedNpub = configService.config.fipsCustomNpub.trimmingCharacters(in: .whitespacesAndNewlines) }
                .onSubmit { publishTyped() }
                .onChange(of: typing) { _, now in if !now { publishTyped() } }
                .onDisappear { publishTyped() }
            }
        } header: {
            Text("Another connection app")
        } footer: {
            Text("Only for an app such as nostr-vpn running on this Mac: lists the address it gives this Mac, so apps that use it can load your photos. That app must be running for it to answer.")
        }
    }
}
#endif
