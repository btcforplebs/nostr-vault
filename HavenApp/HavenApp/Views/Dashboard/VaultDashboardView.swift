import SwiftUI

/// The Vault Dashboard (v2): one page that answers four questions about the
/// vault, in order. Is it running? Is it safe? Who can reach me? Is it
/// complete? Relay internals, mirrors and raw logs sit under Advanced.
///
/// Replaces the relay dashboard with Blossom's sections stacked under it,
/// which had two Statistics sections, two Actions sections, two activity logs
/// and a Storage Overview repeating the tiles.
struct VaultDashboardView: View {
    @EnvironmentObject var relayManager: RelayProcessManager
    /// Connection count, read through relayManager; observed here so it stays live.
    @ObservedObject private var relayCounters = RelayCounters.shared
    @EnvironmentObject var configService: ConfigService
    @EnvironmentObject var nostrService: NostrService
    @EnvironmentObject var statsService: StatsService
    @Environment(\.vaultActivityBeside) private var activityBeside
    @ObservedObject private var mirrorService = MirrorService.shared
    @ObservedObject private var followingBackup = FollowingBackupService.shared
    @ObservedObject private var feedService = FeedService.shared
    @StateObject private var exporter = VaultExporter()
    @StateObject private var contents = VaultContentsModel()

    @State private var macSync: RelayConfiguration.MacSyncStatus?
    @State private var isPreparingImport = false
    /// Moving in also looks for older list versions on history relays only
    /// when ticked (ListHistoryScan).
    @State private var lookForOldLists = ListHistoryScan.defaultOn
    @State private var didCopyAddress = false
    @State private var haloPulse = false
    @State private var showingFullActivity = false
    @State private var showingShareSheet = false
    /// Bumped when a "last ran" date changes, since `VaultHistory` lives in
    /// UserDefaults and nothing observes it.
    @State private var historyRevision = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                statusCard
                YourDevicesSection(macDetail: macSyncDetail)
                #if os(iOS)
                DesktopVaultStatusCard(framed: true)
                #endif
                ListWipeBanner()
                safetySection
                reachSection
                VaultContentsSection(model: contents)
                StillToBringInSection()
                keepItFullSection
                settingsSection
                if !activityBeside { activitySection }
                advancedSection
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background(Color.platformWindowBackground.ignoresSafeArea())
        .refreshable {
            // A light top-up, never a full import (see DashboardView).
            if relayManager.isRunning && !relayManager.isImporting { RequestRelaySyncC() }
            await refresh()
        }
        .task { await refresh() }
        .onAppear { relayManager.markVaultDashboardViewed(dmUnread: DMService.shared.totalUnreadCount) }
        .onChange(of: relayManager.isRunning) { _, running in
            if running { Task { await refresh() } }
        }
        .onChange(of: relayManager.importCompleted) { _, completed in
            if completed {
                isPreparingImport = false
                historyRevision += 1
                Task { await refresh() }
            }
        }
        .onChange(of: relayManager.isImporting) { _, importing in
            if importing { isPreparingImport = false }
        }
        .onChange(of: mirrorService.lastMirrorDate) { _, _ in historyRevision += 1 }
        .onChange(of: exporter.running == nil) { _, _ in historyRevision += 1 }
        .onChange(of: exporter.shareURL) { _, url in showingShareSheet = url != nil }
        // The Pocket Relay tutorial starts the first time the dashboard opens.
        .task(id: TutorialCenter.shared.revision) {
            TutorialCenter.shared.dashboardOpened(account: NostrService.shared.activeHexPubkey)
        }
        .onDisappear { TutorialCenter.shared.dashboardClosed() }
        .scrollsToTutorialTargets()
        #if os(iOS)
        .sheet(isPresented: $showingShareSheet, onDismiss: { exporter.shareClosed() }) {
            if let url = exporter.shareURL {
                BackupShareSheet(file: url) { exporter.shareEnded(completed: $0, error: $1) }
            }
        }
        #endif
        .sheet(isPresented: $showingFullActivity) {
            NavigationStack {
                RelayActivityWindow(logStore: relayManager.logStore) {
                    showingFullActivity = false
                }
                .environmentObject(relayManager)
                .environmentObject(configService)
            }
        }
    }

    private var config: HavenConfig { configService.config }

    private func refresh() async {
        statsService.refreshStats()
        macSync = RelayConfiguration.macSyncStatus(under: configService.relayDataDir)
        await contents.load(owner: nostrService.activeHexPubkey, relayManager: relayManager,
                            configService: configService, statsService: statsService)
    }

    // MARK: - Status

    private enum RunState {
        case running, syncing, starting, paused, needsFix
    }

    private var runState: RunState {
        if relayManager.isLocked || relayManager.isPortConflict { return .needsFix }
        if relayManager.isBooting { return .starting }
        guard relayManager.isRunning else { return .paused }
        return relayManager.isWotSyncing ? .syncing : .running
    }

    private var statusColor: Color {
        switch runState {
        case .running: return .havenOnline
        case .syncing, .starting: return .orange
        case .paused, .needsFix: return .orange
        }
    }

    private var statusTitle: String {
        switch runState {
        case .running, .syncing: return "Your vault is running"
        case .starting: return "Your vault is starting…"
        case .paused: return "Your vault is paused"
        case .needsFix: return "Your vault needs a restart"
        }
    }

    /// Plain words for what is wrong and what the one button does.
    private var problemText: String? {
        switch runState {
        case .paused:
            return "It isn't saving new notes or messages. Start it to catch up."
        case .needsFix:
            return relayManager.isPortConflict
                ? "Another app is blocking your vault. Restarting clears it."
                : "The last session didn't shut down cleanly. Restarting clears the lock."
        default:
            return nil
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 14) {
                statusDot

                VStack(alignment: .leading, spacing: 3) {
                    Text(statusTitle)
                        .font(.appSystem(size: 17, weight: .bold))
                        .foregroundColor(.primary)
                    statusSubtitle
                    addressButton
                }
                .accessibilityElement(children: .contain)

                Spacer(minLength: 8)

                statusMenu
            }

            #if os(macOS)
            // The Mac keeps its recovery banner: Force Restart, Clear Locks Only.
            if runState == .needsFix {
                MacVaultLockBanner()
            } else if let problemText {
                problemFix(problemText)
            }
            #else
            if let problemText {
                problemFix(problemText)
            }
            #endif
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(problemText == nil ? Color.platformCardBackground : Color.orange.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(problemText == nil ? Color.platformCardBorder : Color.orange.opacity(0.35), lineWidth: 1)
        )
        .animation(Motion.toggle, value: problemText == nil)
        .tutorialAnchor(TutorialContent.relayStatus)
        .id(TutorialContent.relayStatus)
    }

    @ViewBuilder
    private func problemFix(_ problemText: String) -> some View {
        Text(problemText)
            .font(.appSystem(size: 13))
            .foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)

        Button(action: fixRelay) {
            Text(runState == .paused ? "Start vault" : "Restart vault")
                .font(.appSystem(size: 15, weight: .semibold))
                .foregroundColor(.onAccent)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 44)
                .background(Color.havenPurple, in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }

    /// The halo pulses through a value-scoped animation on the halo alone, so
    /// the sheet's own controls never inherit the repeating transaction (the
    /// cause of the old dashboard's pulsing Done button).
    private var statusDot: some View {
        let pulses = runState == .running || runState == .syncing || runState == .starting
        return ZStack {
            Circle()
                .fill(statusColor.opacity(0.18))
                .frame(width: 28, height: 28)
                .scaleEffect(pulses && haloPulse ? 1.25 : 1.0)
                .animation(pulses ? Motion.ambientPulse : nil, value: haloPulse)
            Circle()
                .fill(statusColor)
                .frame(width: 12, height: 12)
        }
        .frame(width: 32, height: 32)
        .onAppear { haloPulse = true }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var statusSubtitle: some View {
        switch runState {
        case .starting:
            if !relayManager.bootStatusMessage.isEmpty {
                Text(relayManager.bootStatusMessage)
                    .font(.appSystem(size: 13))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        case .syncing:
            Text("Updating who can reach you…")
                .font(.appSystem(size: 13))
                .foregroundColor(.secondary)
        case .running:
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text(uptimeLine(now: context.date))
                    .font(.appSystem(size: 13))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        case .paused, .needsFix:
            EmptyView()
        }
    }

    private func uptimeLine(now: Date) -> String {
        var parts: [String] = []
        if let start = relayManager.startDate {
            let seconds = max(0, Int(now.timeIntervalSince(start)))
            let days = seconds / 86_400, hours = (seconds % 86_400) / 3_600, minutes = (seconds % 3_600) / 60
            let up = days > 0 ? "\(days)d \(hours)h" : hours > 0 ? "\(hours)h \(minutes)m" : "\(minutes)m"
            parts.append("Up \(up)")
        }
        let count = relayManager.activeConnections
        parts.append(count == 1 ? "1 connection" : "\(count) connections")
        return parts.joined(separator: " · ")
    }

    private var addressButton: some View {
        Button(action: copyAddress) {
            HStack(spacing: 5) {
                Text(config.vaultCardAddress)
                    .font(.appSystem(size: 11, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: didCopyAddress ? "checkmark" : "doc.on.doc")
                    .font(.appSystem(size: 9, weight: .semibold))
                    .foregroundColor(didCopyAddress ? .havenOnline : nil)
            }
            .foregroundColor(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Vault address"))
        .accessibilityValue(Text(config.vaultCardAddress))
        .accessibilityHint(Text("Copies the address"))
        .tutorialAnchor(TutorialContent.relayAddress)
        .id(TutorialContent.relayAddress)
    }

    private var statusMenu: some View {
        Menu {
            Button(action: copyAddress) {
                Label("Copy Address", systemImage: "doc.on.doc")
            }
            if relayManager.isRunning {
                Button {
                    relayManager.stopRelay { relayManager.startRelay(config: config) }
                } label: {
                    Label("Restart", systemImage: "arrow.clockwise")
                }
                Button(role: .destructive) {
                    relayManager.stopByOwner()
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
            } else if !relayManager.isBooting {
                Button {
                    relayManager.startRelay(config: config)
                } label: {
                    Label("Start", systemImage: "play.fill")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.appSystem(size: 15, weight: .semibold))
                .foregroundColor(.secondary)
                .frame(width: 36, height: 36)
                .background(Color.platformControlBackground, in: Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .disabled(relayManager.isBooting)
        .accessibilityLabel("Vault controls")
    }

    private func fixRelay() {
        if runState == .needsFix {
            relayManager.forceCleanAndRestart()
        } else {
            relayManager.startRelay(config: config)
        }
    }

    private func copyAddress() {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(config.vaultCardAddress, forType: .string)
        #else
        UIPasteboard.general.string = config.vaultCardAddress
        #endif
        withAnimation(Motion.control) { didCopyAddress = true }
        Task {
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            withAnimation(Motion.control) { didCopyAddress = false }
        }
    }

    // MARK: - Is it safe?

    private var activeNpub: String {
        let active = config.activeAccountNpub.trimmingCharacters(in: .whitespacesAndNewlines)
        return active.isEmpty ? config.ownerNpub : active
    }

    private var hasLocalKey: Bool {
        activeNpub == config.ownerNpub ? !config.ownerNcryptsec.isEmpty : configService.hasCredential(forNpub: activeNpub)
    }

    private var usesSigner: Bool { config.activeSigningMode() == "nip46" && configService.hasBunkerConfig(forNpub: activeNpub) }

    private var safetyDoneCount: Int {
        // The Mac's copy moved to Your devices (pairing plan §6).
        [hasLocalKey || usesSigner, !followingBackup.snapshots.isEmpty, VaultHistory.lastNotesBackup != nil]
            .filter { $0 }.count
    }

    private var safetySection: some View {
        let _ = historyRevision
        return DashboardSection(title: "Is it safe?", detail: "\(safetyDoneCount) of 3") {
            DashboardRowLink(
                icon: "key.fill",
                title: usesSigner ? "Your key is in a signer app" : hasLocalKey ? "Your key is on this device" : "No key on this device",
                detail: usesSigner ? "Nostr Vault asks it to sign." : hasLocalKey ? "Encrypted with your password." : "You can read, but not post or sign.",
                state: hasLocalKey || usesSigner ? .done : .todo
            ) {
                AccountsSettingsView().settingsPage("Accounts")
            }
            DashboardDivider()
            DashboardRowLink(
                icon: "person.2.fill",
                title: "Follow list saved",
                detail: followingBackup.snapshots.last.map { "Last saved \(relative($0.capturedAt))." } ?? "Not saved yet. If a client wipes it, you can't get it back.",
                state: followingBackup.snapshots.isEmpty ? .todo : .done
            ) {
                ListVersionsView(key: FollowListCopies.key)
            }
            DashboardDivider()
            DashboardRowLink(
                icon: "clock.arrow.circlepath",
                title: "List backups",
                detail: "Your vault keeps old versions of every list and your profile.",
                state: .info
            ) {
                ListBackupView().settingsPage("List backups")
            }
            DashboardDivider()
            DashboardRow(
                icon: "doc.zipper",
                title: "Backup file",
                detail: VaultHistory.lastNotesBackup.map { "Last made \(relative($0))." } ?? "Never made. Keep one somewhere off this device.",
                state: VaultHistory.lastNotesBackup == nil ? .todo : .done
            ) {
                RowButton(title: VaultHistory.lastNotesBackup == nil ? "Make one" : "Make new", isLoading: exporter.running == .notes) {
                    exporter.export(.notes, relayManager: relayManager, config: config)
                }
                .disabled(exporter.isBusy || !relayManager.isRunning)
            }
        }
    }

    private var macSyncDetail: String {
        RelayConfiguration.macSyncRowDetail(macSync, macURL: config.macRelayURLInEffect, relative: relative)
    }

    // MARK: - Who can reach you

    private var reachSection: some View {
        DashboardSection(title: "Who can reach you") {
            DashboardRowLink(
                icon: "person.3.fill",
                title: feedService.wotPubkeys.isEmpty
                    ? "Trust list not built yet"
                    : "\(feedService.wotPubkeys.count.formatted()) people can reach your inbox",
                detail: FollowDistanceWords.reachDetail(config.reach(for: config.reachAccountNpub).depth),
                state: .info
            ) {
                RelayAccessSettingsView().settingsPage("Who Can Reach You")
            }
            DashboardDivider()
            DashboardRowLink(
                icon: "hand.raised.fill",
                title: "Blocked",
                detail: blockedDetail,
                state: .info
            ) {
                BlockedSettingsView().settingsPage("Blocked")
            }
        }
    }

    private var blockedDetail: String {
        let count = configService.activeAccountBlockedHexPubkeys.count
        return count == 0 ? "Nobody blocked." : count == 1 ? "1 person blocked." : "\(count) people blocked."
    }

    // MARK: - Keep it full

    private var actionsEnabled: Bool { relayManager.isRunning || relayManager.isImporting }

    private var keepItFullSection: some View {
        let _ = historyRevision
        return DashboardSection(title: "Keep it full") {
            DashboardRow(
                icon: "arrow.down.circle.fill",
                title: "Import notes",
                detail: ImportRowDetail.text(
                    isImporting: relayManager.isImporting,
                    liveStatus: relayManager.importStatusMessage,
                    outcome: relayManager.importOutcome,
                    startFailed: relayManager.importStartFailed,
                    couldNotStartLine: ImportStartGate.couldNotStart,
                    idle: "Since \(importStartText). " + (VaultHistory.lastNotesImport.map { "Last ran \(relative($0))." } ?? "Never ran.")),
                state: .info,
                progress: relayManager.isImporting ? relayManager.importProgress : nil
            ) {
                RowButton(title: "Import", isLoading: isPreparingImport || relayManager.isImporting) {
                    isPreparingImport = true
                    relayManager.importNotes(config: config, listHistory: lookForOldLists)
                }
                .disabled(isPreparingImport || relayManager.isImporting || !actionsEnabled)
            }
            Group {
                if relayManager.isImporting || relayManager.listHistoryNote != nil {
                    ListHistoryScanStatus()
                } else {
                    ListHistoryOptInToggle(isOn: $lookForOldLists)
                }
            }
            .padding(.leading, 56)
            .padding(.trailing, 14)
            .padding(.bottom, 10)
            DashboardDivider()
            DashboardRow(
                icon: "photo.on.rectangle.angled",
                title: "Import media",
                detail: mirrorService.state == .mirroring
                    ? (mirrorService.statusText.isEmpty ? "Copying media…" : mirrorService.statusText)
                    : VaultHistory.lastMediaImport.map { "Last ran \(relative($0))." } ?? "Copies the media in your notes here.",
                state: .info,
                progress: mirrorProgress
            ) {
                RowButton(title: "Import", isLoading: mirrorService.state == .mirroring) {
                    mirrorService.runMirror(configService: configService, nostrService: nostrService)
                }
                .disabled(mirrorService.state == .mirroring || !actionsEnabled)
            }
            DashboardDivider()
            DashboardRow(
                icon: "photo.stack",
                title: "Back up media",
                detail: VaultHistory.lastMediaBackup.map { "Last made \(relative($0))." } ?? "Never made.",
                state: .info
            ) {
                RowButton(title: "Back up", isLoading: exporter.running == .media) {
                    exporter.export(.media, relayManager: relayManager, config: config)
                }
                .disabled(exporter.isBusy || !actionsEnabled)
            }
            DashboardDivider()
            DashboardRow(
                icon: "arrow.up.doc.fill",
                title: "Export notes",
                detail: VaultHistory.lastNotesBackup.map { "Last made \(relative($0))." } ?? "Never made.",
                state: .info
            ) {
                RowButton(title: "Export", isLoading: exporter.running == .notes) {
                    exporter.export(.notes, relayManager: relayManager, config: config)
                }
                .disabled(exporter.isBusy || !actionsEnabled)
            }
            #if os(macOS)
            if MacVaultImportProgress.isVisible(relayManager: relayManager, mirror: mirrorService) {
                DashboardDivider()
                MacVaultImportProgress()
            }
            #endif
            DashboardDivider()
            RestoreBackupRow()
            if !actionsEnabled || !exporter.statusMessage.isEmpty {
                DashboardDivider()
                HStack(spacing: 6) {
                    if !exporter.statusMessage.isEmpty {
                        Image(systemName: exporter.statusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundColor(exporter.statusIsError ? .orange : .havenOnline)
                    }
                    Text(exporter.statusMessage.isEmpty ? "Start your vault to import or back up." : exporter.statusMessage)
                        .foregroundColor(.secondary)
                    Spacer(minLength: 0)
                }
                .font(.appCaption)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
    }

    private var mirrorProgress: Double? {
        guard mirrorService.state == .mirroring, let p = mirrorService.progress, p.total > 0 else { return nil }
        return Double(p.completed) / Double(p.total)
    }

    private var importStartText: String {
        let parser = DateFormatter()
        parser.dateFormat = "yyyy-MM-dd"
        parser.locale = Locale(identifier: "en_US_POSIX")
        guard let date = parser.date(from: config.importStartDate) else { return config.importStartDate }
        return date.formatted(.dateTime.month(.abbreviated).year())
    }

    // MARK: - Vault settings

    /// Counted the way Settings › Relays counts its "N relays" chip, so the
    /// two never disagree: every relay in any column, plus your own.
    private var relayCount: Int {
        let ownRelay = config.ownPublicRelays.first { !$0.isEmpty } ?? ""
        let lists = RelayMatrix.Lists(
            read: config.feedRelays,
            write: config.blastrRelays,
            dms: config.dmRelays,
            search: SearchRelaySettings.relays,
            importing: config.importSeedRelays)
        return RelayMatrix.rows(lists, pinned: [ownRelay, config.ownHavenDMInboxURL]).count + (ownRelay.isEmpty ? 0 : 1)
    }

    private var settingsSection: some View {
        DashboardSection(title: "Vault settings") {
            SettingLink(icon: "antenna.radiowaves.left.and.right", title: "Relays", value: "\(relayCount)") {
                RelayMatrixView().settingsPage("Relays")
            }
            DashboardDivider()
            SettingLink(icon: "person.badge.shield.checkmark", title: "Who Can Reach You", value: FollowDistanceWords.short(config.reach(for: config.reachAccountNpub).depth)) {
                RelayAccessSettingsView().settingsPage("Who Can Reach You")
            }
            DashboardDivider()
            // What uploads use: typed servers, the Mac, this device's mesh address.
            SettingLink(icon: "server.rack", title: "Media Servers", value: "\(config.activeBlossomMirrors.count)") {
                BlossomSettingsView().settingsPage("Media Servers")
            }
            #if os(iOS)
            // A phone's link to its desktop vault; on a Mac this vault is the desktop one.
            DashboardDivider()
            SettingLink(icon: "laptopcomputer", title: "Desktop Vaults", value: "\(config.desktopVaultsInEffect.count)") {
                MacSyncSettingsPage().settingsPage("Desktop Vaults")
            }
            #endif
            DashboardDivider()
            Toggle(isOn: Binding(
                get: { configService.config.autoStartRelay },
                set: { configService.config.autoStartRelay = $0; configService.save() }
            )) {
                RowLabel(icon: "power", title: "Start automatically")
            }
            .tint(.havenPurple)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    // MARK: - Activity

    private var activitySection: some View {
        RelayActivityCard(logStore: relayManager.logStore) {
            showingFullActivity = true
        }
        .tutorialAnchor(TutorialContent.relayActivity)
        .id(TutorialContent.relayActivity)
    }

    // MARK: - Advanced

    private var advancedSection: some View {
        DashboardSection(title: "Advanced") {
            SettingLink(icon: "server.rack", title: "Relay details", value: nil) {
                RelayDetailsPage().settingsPage("Relay details")
            }
            // Mesh settings is in Your Devices on every platform (YourDevicesSection), its one home here.
            #if os(macOS)
            DashboardDivider()
            MacVaultAdvancedRows()
            #endif
        }
    }

    private func relative(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named))
    }
}
