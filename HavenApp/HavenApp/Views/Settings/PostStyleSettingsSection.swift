import SwiftUI

/// Settings › Appearance › Posts: Carded or Uncarded (`PostStyle`).
/// Twins: web `postStyle` setting (Ted), Android Appearance (Tao).
struct PostStyleSettingsSection: View {
    @AppStorage(PostStyle.storageKey) private var setting = PostStyle.carded.rawValue

    var body: some View {
        Section {
            Picker("Posts", selection: $setting) {
                ForEach(PostStyle.allCases) { style in
                    Text(style.title).tag(style.rawValue)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("appearance.postStyle")
        } header: {
            Text("Posts")
        } footer: {
            Text(PostStyle(setting: setting).isCarded
                 ? "Each post sits in its own card."
                 : "Posts run edge to edge, with a thin line in your accent color between them.")
        }
    }
}
