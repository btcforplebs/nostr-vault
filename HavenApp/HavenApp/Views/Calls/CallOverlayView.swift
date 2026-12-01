import SwiftUI

/// What the call window shows: the incoming call, the call itself, or the
/// minimised bar (iPhone/iPad). `CallPresenter` hosts it in its own window.
struct CallOverlayView: View {
    @ObservedObject private var calls = CallService.shared
    @ObservedObject private var presenter = CallPresenter.shared

    var body: some View {
        Group {
            if let session = calls.session {
                switch calls.phase {
                case .incoming:
                    IncomingCallView(session: session)
                case .idle:
                    Color.clear
                default:
                    if presenter.isMinimized {
                        VStack(spacing: 0) {
                            CallBar(session: session, phase: calls.phase) { presenter.setMinimized(false) }
                            Spacer(minLength: 0)
                        }
                    } else {
                        CallView(session: session, phase: calls.phase, onMinimize: presenter.canMinimize ? { presenter.setMinimized(true) } : nil)
                    }
                }
            } else {
                Color.clear
            }
        }
        .preferredColorScheme(.dark)
    }
}
