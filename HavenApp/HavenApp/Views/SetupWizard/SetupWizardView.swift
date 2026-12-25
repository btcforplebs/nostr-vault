import SwiftUI

// MARK: - Ambient Gradient Background

private struct AmbientGradientView: View {
    @State private var phase: Double = 0

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: Motion.isReduced)) { timeline in
            Canvas { context, size in
                let t = timeline.date.timeIntervalSinceReferenceDate * 0.08
                let cx = size.width * 0.5 + sin(t) * size.width * 0.1
                let cy = size.height * 0.4 + cos(t * 0.7) * size.height * 0.08
                let radius = min(size.width, size.height) * 0.45

                let gradient = Gradient(colors: [
                    Color(red: 0.902, green: 0.451, blue: 0.149).opacity(0.15), // #E67326
                    Color(red: 0.702, green: 0.322, blue: 0.078).opacity(0.08), // #B35214
                    Color.clear
                ])
                let shading = GraphicsContext.Shading.radialGradient(
                    gradient,
                    center: CGPoint(x: cx, y: cy),
                    startRadius: 0,
                    endRadius: radius
                )
                context.fill(Path(CGRect(origin: .zero, size: size)), with: shading)
            }
        }
        .ignoresSafeArea()
    }
}

private struct StepDots: View {
    let totalSteps: Int
    let currentStep: Int
    @Namespace private var dotNamespace

    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<totalSteps, id: \.self) { index in
                Circle()
                    .fill(index <= currentStep ? WizardColors.accentPrimary : WizardColors.borderSubtle)
                    .frame(width: index == currentStep ? 10 : 6, height: index == currentStep ? 10 : 6)
                    .shadow(color: index == currentStep ? WizardColors.accentGlow : .clear, radius: 4)
            }
        }
        .animation(Motion.moving(WizardAnimations.springEnter), value: currentStep)
        .padding(.vertical, 16)
    }
}

// MARK: - Main Wizard View

struct SetupWizardView: View {
    @EnvironmentObject var configService: ConfigService
    @EnvironmentObject var relayManager: RelayProcessManager
    @Environment(\.dismiss) var dismiss

    // Navigation state
    @State private var currentStep = 0
    @State private var setupPath: SetupPath = .none
    @State private var direction: TransitionDirection = .forward

    // Identity state
    @State private var npub = ""
    @State private var nsec = ""
    @State private var nsecPassword = ""
    @State private var signingMode = "local"
    /// The signer this window connected, with its own link and app key.
    @State private var signer: SetupSignerPairing.Connected?
    /// New to Nostr's key, the same one for the whole run and after a
    /// restart (SetupNewKey).
    @State private var newKey = SetupNewKey(publicKey: SetupKeyTools.app.publicKey)
    @State private var askCarryOn = false

    @State private var keySaver = SetupKeySaver()

    // New account state: published once setup completes and the key can sign
    @State private var profileName = ""
    @State private var profilePhotoJPEG: Data?
    /// Their own relays picked in the relay check: the import reads them,
    /// nothing saves them.
    @State private var importOwnRelays: [String] = []
    @State private var importSkippedRelays: [String] = []

    /// "Couldn't reach your other device…", over the relay import it fell back to.
    @State private var fallbackNote: String?

    // Error state
    @State private var setupError: String?
    @State private var showSetupError = false

    let onComplete: () -> Void

    enum SetupPath {
        /// `useNostr` is "Bring an account": one key field decides read-only
        /// vs can-post.
        case none, newToNostr, useNostr
    }

    enum TransitionDirection {
        case forward, backward
    }

    // Map of actual step numbers to dot positions, one array per path. Single
    // source of truth for both the dot count and the highlighted index — they
    // used to be maintained separately and drifted apart, so the dots ran out
    // before the wizard did.
    //
    // Welcome (step 0) is the front door, not step 1 of N: it shows no dots,
    // and picking a way in there is what sets the path.
    private var pathSteps: [Int] {
        switch setupPath {
        case .none: return []
        // "Who showed you this app?" (15) is only for people new to Nostr (Logen 2026-11-05).
        // Setup screens r3 (Logen 2026-11-22): profile, people, key, lock,
        // then the feed. No Welcome to Nostr cards, relay list (Settings >
        // Relays) or done screen.
        // Key steps: this key is you (9), back up your key (18), lock it in (10).
        case .newToNostr: return [11, 15, 9, 18, 10]
        // People who already use Nostr: "New to Nostr Vault?" comes before the relay import.
        case .useNostr: return NewToVaultQuestion.steps
        }
    }

    private var totalVisibleSteps: Int { pathSteps.count }

    /// "I use Nostr" with only a public key: nothing to sign with.
    private var useNostrIsReadOnly: Bool { signingMode != "nip46" && nsec.isEmpty }

    private var currentDotIndex: Int {
        pathSteps.firstIndex(of: OtherVaultCopy.dotStep(currentStep)) ?? 0
    }

    var body: some View {
        ZStack {
            // Full-screen dark background
            WizardColors.bgPrimary.ignoresSafeArea()

            // Ambient gradient
            AmbientGradientView()

            if configService.config.hasCompletedSetup {
                // Setup finished, here or in another window: no step may show,
                // or it could still save over the live account. This window
                // closes; the Mac may leave another one open.
                #if os(macOS)
                Text("Setup is done. You can close this window.")
                    .foregroundColor(WizardColors.textSecondary)
                #endif
            } else if currentStep == 0 {
                // Outside the ScrollView so it can fill the height and pin
                // its buttons to the bottom.
                WelcomeStepView(onChoose: choosePath)
                    .alert("Carry on with your key?", isPresented: $askCarryOn) {
                        Button("Carry on") { startNewAccount { try newKey.carryOn() } }
                        Button("Start over with a new key", role: .destructive) {
                            startNewAccount { try newKey.startOver() }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("You already made a key on this device. If you backed it up, carry on with it. If you start over, it's removed from this device.")
                    }
                    .frame(maxWidth: 560)
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    // Back button
                    HStack {
                        Button(action: goBack) {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.left")
                                Text(String(localized: "setup.nav.back"))
                            }
                            .font(.appSystem(size: 14, weight: .medium))
                            .foregroundColor(WizardColors.textMuted)
                        }
                        .buttonStyle(.plain)
                        Spacer()
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 12)
                    .frame(height: 36)

                    // Content area
                    ScrollView {
                        VStack {
                            if let fallbackNote, currentStep != OtherVaultCopy.step {
                                Text(fallbackNote)
                                    .font(.appSystem(size: 13))
                                    .foregroundColor(WizardColors.textSecondary)
                                    .multilineTextAlignment(.center)
                                    .frame(maxWidth: 560)
                                    .padding(.horizontal, 24)
                                    .padding(.top, 8)
                            }
                            stepContent
                                .frame(maxWidth: 560)
                                .padding(.horizontal, 24)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    // Step dots
                    StepDots(totalSteps: totalVisibleSteps, currentStep: currentDotIndex)
                }
            }

            // Process kill alert overlay
            if relayManager.showProcessKillAlert {
                processKillOverlay
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if configService.config.hasCompletedSetup { dismiss() }
        }
        .onChange(of: configService.config.hasCompletedSetup) { _, done in
            if done { dismiss() }
        }
        .alert(String(localized: "setup.alert.error.title"), isPresented: $showSetupError) {
            Button(String(localized: "setup.alert.ok"), role: .cancel) {}
        } message: {
            Text(setupError ?? String(localized: "setup.alert.error.unknown"))
        }
    }

    @ViewBuilder
    private var stepContent: some View {
        switch currentStep {
        case 9:
            KeyIsYouStep(
                nsec: nsec,
                name: profileName,
                photoJPEG: profilePhotoJPEG,
                onMake: keepNewKey,
                onNext: { show(18) }
            )
        case 18:
            KeyBackupStep(nsec: nsec) { show(10) }
        case 10:
            KeyPasswordStep(
                nsecPassword: $nsecPassword,
                // The last new-account step: the key is locked, so in to the feed.
                onContinue: { saveAndComplete() }
            )
        case 11:
            EditProfileStep(
                name: $profileName,
                photoJPEG: $profilePhotoJPEG,
                onNext: { show(15) }
            )
        case 15:
            ReferrerStep(
                ownPubkey: NpubValidation.hexPubkey(fromNpub: npub),
                excludeOwnFollows: setupPath != .newToNostr,
                onFinish: { follows in
                    // Followed in saveAndComplete, once the key is stored.
                    SetupReferral().pendingFollows = follows
                    goForward()
                }
            )
        case 12:
            UseNostrKeyStep(
                npub: $npub,
                nsec: $nsec,
                nsecPassword: $nsecPassword,
                signingMode: $signingMode,
                signer: $signer,
                onContinue: { goForward() }
            )
        case OtherVaultCopy.step:
            BringItOverStep(onDone: bringItOverDone, onFallback: bringItOverFellBack,
                            onRelaysInstead: { goToRelayImport() })
        case NewToVaultQuestion.step:
            NewToVaultStep(
                onRelays: { goToRelayImport() },
                onCopyFromOtherVault: { go(to: OtherVaultCopy.step) }
            )
        case 14:
            RelayCheckStep(npub: npub, onStart: { own, off in
                importOwnRelays = own
                importSkippedRelays = off
                goForward()
            }, onSkip: { saveAndComplete() })
        case 13:
            ImportTourStep(isReadOnly: useNostrIsReadOnly, alsoFrom: importOwnRelays,
                           skipping: importSkippedRelays) { _ in
                // Kept running or not, setup carries on in the running relay.
                saveAndComplete()
            }
        default:
            EmptyView()
        }
    }

    /// The front door's buttons: "Create an account" starts at the profile,
    /// "Bring an account" at the key.
    private func choosePath(_ path: SetupPath) {
        // Setup's window can be opened again after it is done (the Mac's
        // Window menu): nothing here may touch the account then.
        guard !configService.config.hasCompletedSetup else { dismiss(); return }
        if path == .newToNostr {
            do {
                // Made before the app was closed, and maybe written down.
                askCarryOn = try newKey.hasEarlier()
                if !askCarryOn { startNewAccount {} }
            } catch { fail(error.localizedDescription) }
        } else {
            begin(path)
            // Nothing to save until its key step: saving here blanked the
            // npub beside a key still saved.
            show(12)
        }
    }

    /// "Create an account", once `prepare` has settled which key it is about.
    /// Nothing of it is saved before the lock step: quit halfway, the account
    /// already in config.json is as it was.
    private func startNewAccount(_ prepare: () throws -> Void) {
        guard !configService.config.hasCompletedSetup else { dismiss(); return }
        do { try prepare() } catch { fail(error.localizedDescription); return }
        begin(.newToNostr)
        // The new key is made now, silently: the people step leaves it out.
        // Coming back to this way, even via Bring an account, hands back the
        // same key: it may already be written down or copied as the spare.
        if let pair = newKey.take(orMake: NewKeyPair.generate) {
            npub = pair.npub
            nsec = pair.nsec
        }
        show(11)
    }

    private func begin(_ path: SetupPath) {
        // Another way in starts over: a key typed or generated for the
        // earlier way must not carry into this one (bug hunt 2026-11-05).
        if SetupOwnerKey.resetsTypedKeys(from: setupPath, to: path) {
            npub = ""
            nsec = ""
            nsecPassword = ""
            signer = nil
            signingMode = "local"
        }
        setupPath = path
        // Follows picked on an earlier way through are not this run's.
        SetupReferral().pendingFollows = []
    }

    /// The key about to be shown goes into the keychain first. False when the
    /// engine could not make one.
    private func keepNewKey() throws -> Bool {
        guard !configService.config.hasCompletedSetup else { dismiss(); return false }
        guard let pair = try newKey.keep(orMake: NewKeyPair.generate) else { return false }
        npub = pair.npub
        nsec = pair.nsec
        return true
    }

    private func fail(_ message: String) {
        setupError = message
        showSetupError = true
    }

    private func goForward() {
        switch currentStep {
        case NewToVaultQuestion.previous: go(to: NewToVaultQuestion.step) // your key → New to Nostr Vault?
        case NewToVaultQuestion.relayImportStep: go(to: 13) // relay check → import tour
        case 15: // people (new to Nostr) → your key
            // Not kept, not shown. Not made (false), the step offers to try again.
            do {
                _ = try keepNewKey()
                show(9)
            } catch { fail(error.localizedDescription) }
        default: break
        }
    }

    private func goBack() {
        direction = .backward
        withAnimation(WizardAnimations.springEnter) {
            switch currentStep {
            case 11, 12: currentStep = 0 // back to the front door
            case OtherVaultCopy.step: currentStep = OtherVaultCopy.backStep // the copy: back to the import choice
            case NewToVaultQuestion.step: currentStep = NewToVaultQuestion.previous
            case NewToVaultQuestion.relayImportStep: currentStep = NewToVaultQuestion.step
            case 13: currentStep = NewToVaultQuestion.relayImportStep // import tour: back to the relay check
            case 15: currentStep = 11 // people (new to Nostr only): back to Edit Profile
            case 9: currentStep = 15 // your key: back to people
            case 18: currentStep = 9 // backup: back to your key
            case 10: currentStep = 18 // lock: back to the backup
            default: break
            }
        }
    }

    private func show(_ step: Int) {
        direction = .forward
        withAnimation(WizardAnimations.springEnter) { currentStep = step }
    }

    /// Saves, then shows `step`. A save that failed says why and stays here:
    /// the next step (an import, say) would run for the account saved before.
    private func go(to step: Int) {
        guard saveIntermediateConfig() else { return }
        show(step)
    }

    /// Linked and copied: straight into the app. The engine's relay
    /// catch-up runs in the background; no relay import screen after a copy
    /// (Logen, 2026-11-06 15:28Z).
    private func bringItOverDone() {
        saveAndComplete()
    }

    /// Yes, new to Nostr Vault (or "Lost your other device?"): the relay import.
    private func goToRelayImport() {
        go(to: NewToVaultQuestion.relayImportStep)
    }

    /// No link or a stalled copy: one plain line, then today's relay setup.
    private func bringItOverFellBack() {
        fallbackNote = OtherVaultCopy.fallbackLine
        go(to: OtherVaultCopy.afterFallback)
    }

    /// False when nothing was saved. A failure to save the key shows why.
    private func saveIntermediateConfig(finishing: Bool = false) -> Bool {
        // Setup finished in another window: this one has nothing to save.
        guard !configService.config.hasCompletedSetup else {
            dismiss()
            return false
        }
        // The saved owner key must be this npub's: write this run's, or clear
        // one left from another account (SetupOwnerKey), with a copy kept.
        do {
            var config = configService.config
            try keySaver.save(npub: npub, nsec: nsec, password: nsecPassword,
                              signer: signingMode == "nip46", in: &config, tools: .app)
            configService.config = config
        } catch {
            fail("Your key was not saved: \(error.localizedDescription)")
            return false
        }
        configService.config.ownerNpub = npub
        configService.config.relayURL = SetupResume.relayAddress(configService.config)
        configService.config.dbEngine = "badger"
        // This window's signer or none: never the one another window is
        // connecting. The setup mode it carries is replaced just below.
        SetupSignerPairing.save(signingMode == "nip46" ? signer : nil, finishing: finishing, in: &configService.config)
        if setupPath == .newToNostr {
            configService.config.setupMode = "newuser"
            // Following when people were picked. With none, FeedService's
            // no-follows path moves a new user to the curated Global feed;
            // Popular is the unfiltered one, which is why it isn't the default.
            configService.config.defaultFeedMode = "FOLLOWING"
            if configService.config.blossomMirrors.isEmpty {
                configService.config.blossomMirrors = HavenConfig.newAccountBlossomMirrors
            }
        } else {
            // What was pasted decided it: a key or signer can post.
            configService.config.setupMode = useNostrIsReadOnly ? "browse" : "full"
        }
        configService.config.hasCompletedSetup = finishing
        configService.save()
        return true
    }

    private func saveAndComplete() {
        // The push switch is set by the answer to the notification prompt,
        // asked once you're in (NotificationAsk), not switched on before it.
        guard saveIntermediateConfig(finishing: true) else { return }
        // The only place the new key goes: any earlier, a quit or a save that
        // failed would lose the one the person backed up.
        let configFile = configService.relayDataDir.deletingLastPathComponent().appendingPathComponent("config.json")
        if SetupNewKey.isDone(configService.config, onDisk: try? Data(contentsOf: configFile)) { try? newKey.forget() }
        configService.refreshActiveAccountHex()

        // An existing account's DM inbox list (kind 10050) becomes this
        // device's. Setup doesn't publish one: the owner picks DM relays and
        // saves them in Settings > Relays (Logen 2026-10-31).
        Task { await NostrService.shared.adoptPublishedDMRelayList() }
        // An existing account's relay list (kind 10002) becomes this
        // device's read and write relays; the starters are only for none.
        Task { await NostrService.shared.adoptPublishedRelayList() }
        // An existing account's media servers (kind 10063) become upload servers.
        Task { await NostrService.shared.syncOwnerServerList() }

        if setupPath == .newToNostr {
            publishNewAccount()
        }

        // Who told you about Nostr Vault, and the people picked under them:
        // one follow-list edit, published once the list is known (a new key's
        // is empty; an existing key's is read first, so nothing is lost).
        let referralFollows = SetupReferral().takeFollows()
        if !referralFollows.isEmpty {
            FeedService.shared.followUsers(referralFollows)
        }

        // The notification prompt: once you're in, with no tutorial card or
        // guide on screen (NotificationAsk). The Mac opens its window first;
        // the prompt comes as it appears.
        #if os(macOS)
        MacWindow.openMainFromAppKit()
        #else
        PushNotificationService.shared.askWhenIn()
        #endif

        onComplete()
        dismiss()
    }

    /// The relay list a new account publishes: this device's Write relays
    /// others can reach. By default the five starter relays, the same as the
    /// read relays (Logen 2026-10-31). Setup no longer asks (r3, Logen
    /// 2026-11-22): it is changed in Settings > Relays.
    private var starterRelays: [String] {
        RelayConfiguration.newAccountRelayListTags(
            broadcastRelays: RelayConfiguration.directBroadcastRelays(
                kind: 10002, tags: [], blastrRelays: configService.config.activeBlastrRelays
            )
        ).map { $0[1] }
            .filter { RelayDraft.listable($0) }
    }

    /// Publishes what a brand-new account needs to exist for other people:
    /// the recommended relay list (`starterRelays`) and a profile. Its follow list starts with its first
    /// follow, in the Fill your feed guide. Runs once, after
    /// `saveAndComplete` has stored the key, because each event has to be
    /// signed by it. Only for the New to Nostr path, whose key was generated
    /// in this run — a key that cannot have any of these events yet.
    /// Both are signed as that key by name, not as whichever account is
    /// active when the photo upload (up to 30 s) finishes, and are dropped
    /// unless the signed pubkey is the new key's: a kind 0 or 10002 signed
    /// by another account would replace that account's own.
    private func publishNewAccount() {
        let ownerNpub = configService.config.ownerNpub
        guard let ownerHex = NpubValidation.hexPubkey(fromNpub: ownerNpub) else { return }
        FeedService.shared.markFreshAccount(ownerHex)
        // Straight into Fill your feed: this key follows nobody and can't
        // yet, so there is nothing to wait for (the follow-list check can
        // take 15s or more on slow relays, or never finish).
        FillYourVaultCoordinator.shared.start()
        FillYourVaultCoordinator.shared.requireFive(account: ownerHex)
        TutorialCenter.shared.startIfEligible(.fillYourVault, account: ownerHex)
        let name = profileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let photo = profilePhotoJPEG
        let relays = starterRelays
        let configService = self.configService

        Task { @MainActor in
            let nostr = NostrService.shared

            // The recommended list; Settings > Relays changes it later.
            let relayTags = RelayConfiguration.newAccountRelayListTags(broadcastRelays: relays)
            if !relayTags.isEmpty,
               let relayList = await nostr.signEventAsync(kind: 10002, content: "", tags: relayTags, signAsNpub: ownerNpub),
               relayList.pubkey.lowercased() == ownerHex.lowercased() {
                nostr.noteOwnRelayList(relayList)
                nostr.postEvent(relayList)
            }

            var profile: [String: String] = [:]
            if !name.isEmpty {
                profile[ProfileMetadataMerge.name] = name
                profile[ProfileMetadataMerge.displayName] = name
            }
            // The name goes out before the photo: the upload can take half a
            // minute and more, and an app closed meanwhile would leave the
            // account with neither.
            let named = await publishFirstProfile(profile, tags: [], as: ownerNpub, hex: ownerHex, after: nil)
            // The name is out: only the photo is still to add.
            if named != nil { profile = [:] }
            if let photo {
                // The upload signs with this key and stores the blob in the
                // device's relay before mirroring it, so wait for the relay.
                // A photo that can't be hosted outside is left off rather
                // than published as a URL only this phone can serve.
                _ = await RelayProcessManager.shared.ensureRelayReady(timeout: 30)
                if let blob = try? await ModePostPublisher.upload(
                    data: photo, mimeType: "image/jpeg", configService: configService, nostrService: nostr
                ) {
                    profile[ProfileMetadataMerge.picture] = blob.url.absoluteString
                } else {
                    ErrorNotificationManager.shared.show("Your profile photo didn't upload. You can add it in Edit Profile.", style: .warning)
                }
            }
            await fillFirstProfile(profile, as: ownerNpub, hex: ownerHex, named: named)
        }
    }

    /// Adds `missing` (the photo, and the name if it couldn't be signed
    /// before) to the new account's profile. A kind 0 replaces the whole
    /// profile, and a bio or lightning address may have been saved during the
    /// upload, so it starts from the newest one and keeps its fields and tags.
    /// If that can't be read, nothing is published (as in Edit Profile).
    @MainActor
    private func fillFirstProfile(_ missing: [String: String], as ownerNpub: String, hex: String, named: NostrEvent?) async {
        guard !missing.isEmpty else { return }
        let nostr = NostrService.shared
        let lookup = await nostr.lookupNewestReplaceable(kind: 0, for: hex, alsoAsk: RelayConfiguration.profileLookupRelays(
            ownerRelays: (nostr.outboxRelays[hex] ?? []) + (nostr.relayLists[hex] ?? [])))
        let base: NostrEvent?
        switch ProfileMetadataMerge.fillBase(found: lookup.event?.created_at, confirmedNone: lookup.confirmedNone,
                                             sent: named?.created_at, shown: nostr.profiles[hex]?.metadataCreatedAt) {
        case .found: base = lookup.event
        case .sent: base = named
        case .none: base = nil
        case .unknown:
            RelayProcessManager.shared.addLog("Setup: the newest profile couldn't be read; not finished", level: "WARN")
            ErrorNotificationManager.shared.show("Couldn't finish your profile. You can finish it in Edit Profile.", style: .warning)
            return
        }
        guard let filled = ProfileMetadataMerge.filling(missing, into: ProfileMetadataMerge.parseContent(base?.content)) else { return }
        if await publishFirstProfile(filled, tags: base?.tags ?? [], as: ownerNpub, hex: hex, after: base) == nil {
            ErrorNotificationManager.shared.show("Couldn't finish your profile. You can finish it in Edit Profile.", style: .warning)
        }
    }

    /// Publishes `profile` as the new key's kind 0, dated after `earlier` so
    /// it replaces it. nil when there was nothing to publish or no signature.
    @MainActor
    private func publishFirstProfile(_ profile: [String: Any], tags: [[String]], as ownerNpub: String, hex: String,
                                     after earlier: NostrEvent?) async -> NostrEvent? {
        let nostr = NostrService.shared
        guard !profile.isEmpty,
              let content = ProfileMetadataMerge.encode(profile),
              let metadata = await nostr.signEventAsync(kind: 0, content: content, tags: tags, signAsNpub: ownerNpub,
                notBefore: ListMerge.signedAt(now: Int64(Date().timeIntervalSince1970), base: earlier?.created_at)),
              ProfileSaveGuard.mayPublish(kind: metadata.kind, signedPubkey: metadata.pubkey,
                                          profilePubkey: hex, formLoadedFor: hex) else { return nil }
        nostr.postEvent(metadata)
        return metadata
    }

    private var processKillOverlay: some View {
        ZStack {
            Color.shade.opacity(0.8).ignoresSafeArea()

            VStack(spacing: 20) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.appSystem(size: 48))
                    .foregroundColor(WizardColors.accentPrimary)

                VStack(spacing: 6) {
                    Text(String(localized: "relay.error.processKill.title"))
                        .font(.title2.bold())
                        .foregroundColor(WizardColors.textPrimary)

                    Text(String(localized: "relay.error.processKill.message"))
                        .multilineTextAlignment(.center)
                        .foregroundColor(WizardColors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button(action: {
                    relayManager.showProcessKillAlert = false
                    relayManager.forceCleanAndRestart()
                }) {
                    Text(String(localized: "relay.error.processKill.retry"))
                        .font(.headline)
                        .foregroundColor(WizardColors.textPrimary)
                        .frame(width: 140, height: 36)
                        .background(WizardColors.accentPrimary)
                        .cornerRadius(8)
                }
                .buttonStyle(.plain)
            }
            .padding(30)
            .frame(width: 400)
            .background(WizardColors.bgCard)
            .cornerRadius(16)
            .transition(ShellMotion.grow(from: 0, anchor: .center))
        }
        .zIndex(100)
    }
}
