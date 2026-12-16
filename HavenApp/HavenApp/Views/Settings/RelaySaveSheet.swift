import SwiftUI

/// The confirm step of Settings › Relays' Save (RESEARCH/NV_RELAY_SETTINGS_SIMPLE_2026_12_11.md
/// §1.1): one sheet for both lists, in plain words, no kind numbers. When a
/// list couldn't be checked, its change is kept on this device and the sheet
/// says so. Twin of web's "Publish your relays?" dialog and Android
/// `RelaySaveSheet.kt`.
struct RelaySaveSheet: View {
    typealias W = RelaysPageLogic.Words

    let plan: RelayDraft.Plan
    let changes: Int
    let save: () -> Void
    /// False in setup's Change sheet: the key isn't stored yet, and setup publishes on Continue.
    var hasAccount = true
    /// Publishes a list found nowhere (`Plan.asksNoList`):
    /// Save planned again with `confirmedNoList`. Nil where it can't apply.
    var publishAnyway: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss

    private var held: Bool { plan.relayListHeld || plan.dmListHeld }

    /// No relay list or DM inbox anywhere: ask once, instead of keeping it here for good.
    private var asksNoList: Bool { hasAccount && plan.asksNoList && publishAnyway != nil }

    var body: some View {
        if asksNoList { noListBody } else { standardBody }
    }

    /// The one confirm for an account with no relay list found anywhere.
    private var noListBody: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Text(W.publishTitle)
                    .font(.appTitle3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(W.noListAsk(plan) ?? W.noListConfirm)
                    .font(.appBody.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(W.publishBody)
                    .font(.appBody)
                    .fixedSize(horizontal: false, vertical: true)
                if plan.heldForGood {
                    Text(W.held)
                        .font(.appCaption)
                        .foregroundColor(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button {
                    publishAnyway?()
                    dismiss()
                } label: {
                    Text(W.publish)
                        .font(.appBody.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.havenPurple)
                Button {
                    save()
                    dismiss()
                } label: {
                    Text(W.keepOnDevice)
                        .font(.appBody)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
            }
            .padding(20)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(W.keepEditing) { dismiss() }
                }
            }
        }
        #if os(iOS)
        .presentationDetents([.medium])
        #else
        .frame(minWidth: 420, minHeight: 280)
        #endif
    }

    private var standardBody: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Text(plan.publishes ? W.publishTitle : W.deviceTitle)
                    .font(.appTitle3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(plan.publishes ? W.publishBody : W.deviceBody)
                    .font(.appBody)
                    .fixedSize(horizontal: false, vertical: true)
                if held {
                    Text(hasAccount ? W.held : "Saved on this device. Setup publishes your relays when you tap Continue.")
                        .font(.appCaption)
                        .foregroundColor(hasAccount ? .orange : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button {
                    save()
                    dismiss()
                } label: {
                    Text(plan.publishes ? W.publish : W.deviceTitle)
                        .font(.appBody.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.havenPurple)
            }
            .padding(20)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(W.keepEditing) { dismiss() }
                }
            }
        }
        #if os(iOS)
        .presentationDetents([.medium])
        #else
        .frame(minWidth: 420, minHeight: 280)
        #endif
    }

    static func changesLabel(_ count: Int) -> String {
        count == 1 ? "1 change" : "\(count) changes"
    }
}
