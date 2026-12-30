import SwiftUI

/// Draws the active tutorial's card, pointing at its anchor. It sits over
/// the live app and never dims or blocks it: only the card takes touches.
///
/// On iPhone and iPad it lives in the banner window (SceneDelegate), so a
/// sheet or the navigation bar can't cover it. `onCardFrame` reports the
/// card's frame so that window knows which touches are the card's.
struct TutorialStage: View {
    var onCardFrame: (CGRect?) -> Void = { _ in }

    @ObservedObject private var center = TutorialCenter.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The card's height as laid out, nil while none shows.
    @State private var cardHeight: CGFloat?

    var body: some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .global).origin
            ZStack(alignment: .topLeading) {
                if center.showsCard, let id = center.active, let step = center.currentStep {
                    let anchor = center.targetFrame.map { $0.offsetBy(dx: -origin.x, dy: -origin.y) }
                    let placement = TutorialCardPlacement(anchor: anchor, cardHeight: cardHeight ?? 0, in: proxy.size)
                    if let anchor {
                        highlight(anchor)
                    }
                    CappedHeight(max: TutorialCardPlacement.maxHeight(in: proxy.size)) {
                        card(id: id, step: step, placement: placement)
                    }
                    .frame(width: placement.width)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardHeight = $0 }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { onCardFrame($0) }
                    .offset(x: placement.origin.x, y: placement.origin.y)
                    // Its height decides its place: not drawn before it is known.
                    .opacity(cardHeight == nil ? 0 : 1)
                    .transition(.opacity)
                    .id("\(id.rawValue).\(center.stepIndex)")
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .animation(reduceMotion ? nil : Motion.toggle, value: center.stepIndex)
        .animation(reduceMotion ? nil : Motion.toggle, value: center.active)
        #if os(iOS)
        .task(id: center.targetFrame != nil) { await stepAsideForMenus() }
        #endif
        .onChange(of: center.showsCard) { _, showing in
            if !showing {
                cardHeight = nil
                onCardFrame(nil)
            }
        }
    }

    #if os(iOS)
    /// The card draws over everything, the menu it just told you to open
    /// too: it steps aside while a menu is up. SwiftUI doesn't say when one
    /// opens or closes, so this looks, and only while a card has a target.
    private func stepAsideForMenus() async {
        guard center.targetFrame != nil else { return }
        while !Task.isCancelled {
            center.setCovered(Self.menuCover, Self.menuIsUp)
            try? await Task.sleep(for: .milliseconds(80))
        }
        center.setCovered(Self.menuCover, false)
    }

    private static let menuCover = "menu"

    private static var menuIsUp: Bool {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .contains { window in
                window.subviews.contains { String(describing: type(of: $0)).contains("ContextMenu") }
            }
    }
    #endif

    private var account: String { NostrService.shared.activeHexPubkey }

    /// A ring around what the card is about. Purely visual: touches go
    /// straight through to the button underneath.
    private func highlight(_ rect: CGRect) -> some View {
        RoundedRectangle(cornerRadius: min(rect.height / 2 + 6, 22), style: .continuous)
            .stroke(Color.havenPurple, lineWidth: 3)
            .shadow(color: Color.havenPurple.opacity(0.7), radius: 8)
            .frame(width: rect.width + 12, height: rect.height + 12)
            .position(x: rect.midX, y: rect.midY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func card(id: TutorialID, step: TutorialStep, placement: TutorialCardPlacement) -> some View {
        let count = id.steps.count
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(center.stepIndex + 1) of \(count)")
                    .font(.appCaption.weight(.semibold))
                    .foregroundColor(.secondary)
                Spacer()
                Button("Skip") { center.skip(id, account: account) }
                    .font(.appCaption.weight(.semibold))
                    .foregroundColor(.secondary)
                    .cardTextButton()
                    .accessibilityHint(Text("Closes this tutorial. Replay it from Settings, Tutorials."))
            }
            // Only the words scroll, and only when large text leaves no room:
            // Skip and Next stay in reach.
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(step.title)
                        .font(.appHeadline)
                        .foregroundColor(.ink)
                    Text(step.body)
                        .font(.appSubheadline)
                        .foregroundColor(.ink.opacity(0.85))
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            HStack {
                if center.stepIndex > 0 {
                    Button("Back") { center.back() }
                        .foregroundColor(.ink.opacity(0.85))
                        .cardTextButton()
                }
                Spacer()
                if center.isLastStep, let next = center.next(after: id) {
                    mainButton("Next: \(next.title)") { center.startNext(account: account) }
                } else {
                    mainButton(center.isLastStep ? "Done" : "Next") { center.next(account: account) }
                }
            }
            .padding(.top, 2)
        }
        .padding(16)
        .background {
            let shape = TutorialCardShape(tail: placement.tail)
            shape
                .fill(Color(light: Color.surface1, dark: Color(white: 0.12)))
                .shadow(color: Color.shade.opacity(0.5), radius: 16, y: 6)
                .overlay(shape.stroke(Color.havenPurple.opacity(0.6), lineWidth: 1))
        }
        .accessibilityElement(children: .contain)
    }

    /// The whole capsule takes the click, not only its words.
    private func mainButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.appBody.weight(.semibold))
                .foregroundColor(.onAccent)
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background(Capsule().fill(Color.havenPurple))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

extension View {
    /// Skip, Back and "Not now" as plain words. The Mac's default style
    /// would draw a grey bezel around each.
    @ViewBuilder
    func cardTextButton() -> some View {
        #if os(macOS)
        buttonStyle(CardTextButtonStyle())
        #else
        self
        #endif
    }
}

/// Just the words, with room to click around them that moves nothing.
private struct CardTextButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(8)
            .contentShape(Rectangle())
            .padding(-8)
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// Its content's own height, up to `max` or what the screen offers.
struct CappedHeight: Layout {
    var max: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let card = subviews.first else { return .zero }
        let own = card.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: own.width, height: min(own.height, max ?? proposal.height ?? own.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// The card's rounded body with a speech-bubble tail, as one outline so the
/// border runs round the tail too.
struct TutorialCardShape: Shape {
    let tail: TutorialCardPlacement.Tail?

    func path(in rect: CGRect) -> Path {
        let r = min(TutorialCardPlacement.cornerRadius, rect.height / 2)
        let h = TutorialCardPlacement.tailHeight
        let w = TutorialCardPlacement.tailHalfWidth
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + r, y: rect.minY))
        if let tail, tail.edge == .top {
            p.addLine(to: CGPoint(x: rect.minX + tail.x - w, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.minX + tail.x, y: rect.minY - h))
            p.addLine(to: CGPoint(x: rect.minX + tail.x + w, y: rect.minY))
        }
        p.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.maxY), radius: r)
        p.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.maxY), radius: r)
        if let tail, tail.edge == .bottom {
            p.addLine(to: CGPoint(x: rect.minX + tail.x + w, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX + tail.x, y: rect.maxY + h))
            p.addLine(to: CGPoint(x: rect.minX + tail.x - w, y: rect.maxY))
        }
        p.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.minY), radius: r)
        p.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.minY), radius: r)
        p.closeSubpath()
        return p
    }
}

extension View {
    /// Brings the part of a scrolling page the card points at into view.
    /// The targets carry their anchor name as `.id`.
    func scrollsToTutorialTargets() -> some View { modifier(TutorialTargetScroll()) }
}

private struct TutorialTargetScroll: ViewModifier {
    @ObservedObject private var center = TutorialCenter.shared

    func body(content: Content) -> some View {
        ScrollViewReader { reader in
            content.onChange(of: center.currentStep?.anchor, initial: true) { _, target in
                guard let target else { return }
                // A page that just opened has nothing laid out to scroll to yet.
                DispatchQueue.main.async {
                    reader.scrollTo(target, anchor: UnitPoint(x: 0.5, y: 0.15))
                }
            }
        }
    }
}
