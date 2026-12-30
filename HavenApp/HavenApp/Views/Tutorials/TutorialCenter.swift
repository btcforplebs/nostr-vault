import SwiftUI

/// UserDefaults as the store for tutorial progress.
final class UserDefaultsTutorialStore: TutorialStore {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func string(forKey key: String) -> String? { defaults.string(forKey: key) }

    func set(_ value: String?, forKey key: String) {
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
}

/// The app's one tutorial runner. Pages ask it to start their tutorial;
/// `TutorialStage` draws the cards for whichever one is active.
///
/// Fill your vault draws its own guide: it shows while
/// `isActive(.fillYourVault)` and calls `finish` or `skip` itself.
///
/// `account` is always the active account's hex pubkey: Fill your vault is
/// about whose follows you're looking at, and the page tutorials' gate reads
/// that same account's Fill your vault status.
@MainActor
final class TutorialCenter: ObservableObject {
    static let shared = TutorialCenter()

    @Published private var progress: TutorialProgress
    /// Which card of the active tutorial is showing.
    @Published private(set) var stepIndex = 0 {
        didSet { cardChanged() }
    }
    /// What the card points at didn't turn up in time: it shows without an
    /// arrow, so a replay always shows something and can be closed.
    @Published private(set) var floats = false
    /// The card has been up beside its target, so a target that goes now
    /// means its page was left.
    private var wasAtTarget = false
    /// Counts cards, so a delayed check of an earlier one does nothing.
    private var cardTurn = 0
    /// The account the card on screen was last turned on. A view that
    /// opens a page for it checks this: right after a switch the tutorial
    /// is still the last account's.
    private(set) var activeAccount = ""
    /// The Vault Dashboard is up, over the Vault tab's own targets.
    private var dashboardIsOpen = false

    /// A page takes a moment to slide in; a target next to the last one
    /// is there at once.
    private static let pageWait: Duration = .seconds(4)
    private static let stepWait: Duration = .seconds(1)
    /// A tab that is rebuilt drops its targets for a moment.
    private static let leaveWait: Duration = .seconds(0.4)
    /// Where each `.tutorialAnchor` is on screen, in global coordinates.
    @Published private(set) var anchors: [String: CGRect] = [:]
    /// Bumped when a status changes without the person closing anything:
    /// Fill your vault marked done quietly (an account that already follows
    /// people), or Settings resetting them all. Pages key their start on it,
    /// so the page on screen starts its tutorial then. Skip or Done doesn't
    /// bump it: the next tutorial waits for the person's next visit to a
    /// tab, not the screen they just closed one on.
    @Published private(set) var revision = 0

    init(store: TutorialStore = UserDefaultsTutorialStore()) {
        progress = TutorialProgress(store: store)
    }

    var active: TutorialID? { progress.active }

    func isActive(_ id: TutorialID) -> Bool { progress.active == id }

    /// See `TutorialProgress.held`. Fill your vault's coordinator sets it.
    var held: Bool {
        get { progress.held }
        set { if progress.held != newValue { progress.held = newValue } }
    }

    func status(_ id: TutorialID, account: String) -> TutorialStatus {
        progress.status(id, account: account)
    }

    func startIfEligible(_ id: TutorialID, account: String) {
        guard id.isAvailable else { return }
        // Its page asks a moment before its target is on screen, and a page
        // built behind another tab asks too: it starts when the target shows.
        if id != .fillYourVault, let target = id.steps.first?.anchor, anchors[target] == nil {
            progress.wait(id, account: account)
            return
        }
        guard progress.startIfEligible(id, account: account) else {
            if progress.active != nil { progress.wait(id, account: account) }
            return
        }
        stepIndex = 0
    }

    func replay(_ id: TutorialID) {
        guard id.isAvailable else { return }
        progress.replay(id)
        stepIndex = 0
        floatIfMissing(after: Self.pageWait)
    }

    func finish(_ id: TutorialID, account: String) {
        progress.finish(id, account: account)
    }

    /// Done without being shown, so the page on screen may start its own.
    func finishQuietly(_ id: TutorialID, account: String) {
        progress.finish(id, account: account)
        revision += 1
    }

    func skip(_ id: TutorialID, account: String) {
        progress.skip(id, account: account)
    }

    func stop(_ id: TutorialID) {
        progress.stop(id)
    }

    func resetAll(account: String) {
        progress.resetAll(account: account)
        revision += 1
    }

    // MARK: Cards

    static let device: TutorialDevice = {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad ? .iPad : .phone
        #else
        .mac
        #endif
    }()

    var currentStep: TutorialStep? {
        guard let id = progress.active else { return nil }
        let steps = id.steps
        return steps.indices.contains(stepIndex) ? Self.device.words(steps[stepIndex]) : nil
    }

    var isLastStep: Bool {
        guard let id = progress.active else { return true }
        return stepIndex >= id.steps.count - 1
    }

    func next(account: String) {
        guard let id = progress.active else { return }
        if isLastStep {
            finish(id, account: account)
        } else {
            stepIndex += 1
            floatIfMissing(after: Self.stepWait)
        }
    }

    /// The tutorial the last card of `id` hands over to. Wallet Connect is
    /// passed over once a wallet is linked: its cards point at the empty
    /// wallet, which isn't there then.
    func next(after id: TutorialID) -> TutorialID? {
        guard let next = id.next else { return nil }
        if next == .walletConnect && WalletState.shared.hasNWC {
            return self.next(after: next)
        }
        return next
    }

    /// Closes the active tutorial as done and starts the one after it.
    func startNext(account: String) {
        guard let id = progress.active, let next = next(after: id) else { return }
        finish(id, account: account)
        replay(next)
    }

    func back() {
        guard stepIndex > 0 else { return }
        stepIndex -= 1
        floatIfMissing(after: Self.stepWait)
    }

    // MARK: Leaving and coming back

    private var account: String { ConfigService.shared.activeAccountHexPubkey }

    /// The target of the card showing, on screen.
    var targetFrame: CGRect? { currentStep?.anchor.flatMap { anchors[$0] } }

    /// The card is drawn: nothing covers it, and its target is on screen or
    /// it doesn't need one.
    var showsCard: Bool {
        guard let step = currentStep, covered.isEmpty else { return false }
        return step.anchor == nil || floats || targetFrame != nil
    }

    private func cardChanged() {
        cardTurn += 1
        activeAccount = account
        wasAtTarget = targetFrame != nil
        if floats { floats = false }
    }

    private func floatIfMissing(after wait: Duration) {
        guard currentStep?.anchor != nil, targetFrame == nil else { return }
        // These cards point at the empty wallet, which another account or a
        // linked wallet never shows: nothing to wait for.
        if isActive(.walletConnect), !walletShowsTargets { floats = true; return }
        let turn = cardTurn
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: wait)
            guard let self, self.cardTurn == turn, self.currentStep != nil, self.targetFrame == nil else { return }
            self.floats = true
        }
    }

    private var walletShowsTargets: Bool {
        !WalletState.shared.hasNWC && account == ConfigService.shared.ownerHexPubkeyCached
    }

    private func leaveIfGone() {
        let turn = cardTurn
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.leaveWait)
            guard let self, self.cardTurn == turn, self.wasAtTarget, self.targetFrame == nil,
                  self.covered.isEmpty else { return }
            // Its last card says to flip to Web of Relays: that is done then.
            if self.isActive(.wot), self.isLastStep, WebSideStore.shared.side == .relays {
                self.finish(.wot, account: self.account)
                self.resumeWaiting()
                return
            }
            self.putAway()
        }
    }

    private func putAway() {
        progress.putAway(step: stepIndex)
        resumeWaiting()
    }

    /// Starts the waiting tutorial whose target is on screen, if nothing
    /// else is up.
    private func resumeWaiting() {
        guard progress.active == nil, covered.isEmpty else { return }
        for id in TutorialID.allCases {
            guard let entry = progress.waiting[id], id.steps.indices.contains(entry.step),
                  !(id == .vault && dashboardIsOpen),
                  let target = id.steps[entry.step].anchor, anchors[target] != nil,
                  let step = progress.resume(id, account: account) else { continue }
            stepIndex = step
            return
        }
    }

    /// Another account: its predecessor's card doesn't carry over. An
    /// unfinished one starts again on its page. Fill your feed is stopped by
    /// its coordinator, which knows whose guide is up.
    func accountSwitched() {
        guard let id = progress.active, !id.isPerAccount, !id.runsDuringSetup else { return }
        progress.stop(id)
    }

    /// The Vault Dashboard opened. "Tap Vault" is then done, and the
    /// dashboard's own tutorial takes over.
    func dashboardOpened(account: String) {
        dashboardIsOpen = true
        if isActive(.vault) {
            if isLastStep { finish(.vault, account: account) } else { putAway() }
        } else if progress.waiting[.vault]?.step == TutorialID.vault.steps.count - 1 {
            // The dashboard slid over the card just before this.
            finish(.vault, account: account)
        }
        startIfEligible(.pocketRelay, account: account)
    }

    func dashboardClosed() {
        dashboardIsOpen = false
        resumeWaiting()
    }

    // MARK: Anchors

    func setAnchor(_ name: String, frame: CGRect?) {
        guard anchors[name] != frame else { return }
        let wasThere = anchors[name] != nil
        anchors[name] = frame
        if currentStep?.anchor == name {
            if frame == nil { leaveIfGone() } else { wasAtTarget = true }
        } else if frame != nil, !wasThere {
            resumeWaiting()
        }
    }

    /// Pages whose anchors a sheet is hiding. The stage draws over sheets,
    /// so a page whose card points under one says so here, and the card
    /// waits until the sheet goes.
    @Published private(set) var covered: Set<String> = []

    func setCovered(_ page: String, _ isCovered: Bool) {
        guard covered.contains(page) != isCovered else { return }
        if isCovered { covered.insert(page) } else { covered.remove(page) }
        guard covered.isEmpty else { return }
        // The page may have been left from what covered it.
        if targetFrame == nil { leaveIfGone() }
        resumeWaiting()
    }
}

extension View {
    /// Marks this view as something a tutorial card can point at.
    /// `isActive` false leaves the name to another view that carries it:
    /// the Vault tab's two halves both stay alive, and only the one showing
    /// should be pointed at.
    func tutorialAnchor(_ name: String, isActive: Bool = true) -> some View {
        modifier(TutorialAnchorModifier(name: name, isActive: isActive))
    }
}

/// Reports the view's frame under `name`, and takes it back when the view
/// goes. A tab that stays alive comes back with the same frame, so
/// `onGeometryChange` has nothing new to say then; the frame kept here is
/// put back on appear, or the card for that tab waits forever.
private struct TutorialAnchorModifier: ViewModifier {
    let name: String
    let isActive: Bool
    @State private var frame: CGRect?
    /// A page behind another tab is laid out too (an account switch rebuilds
    /// the WoT globe there), and would start its tutorial from there.
    @State private var isInWindow = Self.assumesInWindow

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect?.self) { isActive ? $0.frame(in: .global) : nil } action: { new in
                frame = new
                if new != nil { report() }
            }
            .onAppear { report() }
            .onDisappear {
                if isActive { TutorialCenter.shared.setAnchor(name, frame: nil) }
            }
            #if os(iOS)
            .background {
                WindowProbe { inWindow in
                    isInWindow = inWindow
                    if inWindow { report() } else if isActive { TutorialCenter.shared.setAnchor(name, frame: nil) }
                }
                .accessibilityHidden(true)
            }
            #endif
    }

    private func report() {
        guard isInWindow, let frame else { return }
        TutorialCenter.shared.setAnchor(name, frame: frame)
    }

    #if os(iOS)
    private static let assumesInWindow = false
    #else
    private static let assumesInWindow = true
    #endif
}

#if os(iOS)
/// Says when the view it sits behind enters or leaves the window.
private struct WindowProbe: UIViewRepresentable {
    let onChange: (Bool) -> Void

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) { probe.onChange = onChange }

    final class Probe: UIView {
        var onChange: ((Bool) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // Not during the view update that moved it.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.onChange?(self.window != nil)
            }
        }
    }
}
#endif
