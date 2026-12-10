import SwiftUI

/// The Wallet screen as a sheet with its own navigation stack (its deeper
/// pages push inside it): the Profile wallet button, and Settings on the Mac.
struct WalletSheet: View {
    @EnvironmentObject var configService: ConfigService
    @EnvironmentObject var nostrService: NostrService
    let onClose: () -> Void

    var body: some View {
        NavigationStack {
            WalletHomeView()
                .environmentObject(nostrService)
                .environmentObject(configService)
                .navigationTitle("Wallet")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", action: onClose)
                            .foregroundColor(.accentText)
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 500, minHeight: 600)
        #endif
    }
}
