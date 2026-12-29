import SwiftUI

struct ProofOfWorkSettingsView: View {
    @ObservedObject private var prefs = PowPreferences.shared

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $prefs.notePowEnabled) {
                    Text("Enable for Notes").settingInfo(.advPow)
                }
                if prefs.notePowEnabled {
                    Stepper("Difficulty: \(prefs.noteDifficulty) bits",
                            value: $prefs.noteDifficulty,
                            in: PowPreferences.minDifficulty...PowPreferences.maxDifficulty)
                }
            } header: {
                Text("Notes & Replies")
            }
        }
        .warmFormBackground()
        #if os(iOS)
        .navigationTitle("Proof of Work")
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}
