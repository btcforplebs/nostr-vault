import PhotosUI
import SwiftUI

/// Cover art for a show, episode or song: pick a photo, it's sent as a JPEG
/// (location stripped) to the public servers, and `url` gets the hosted
/// link. A pasted https link works too.
struct PublishCoverPicker: View {
    @Binding var url: String
    /// True while a picked photo is on its way up; Publish waits for it.
    @Binding var uploading: Bool
    @State private var item: PhotosPickerItem?
    @State private var error: String?
    @ObservedObject private var config = ConfigService.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                MusicArtwork(url: URL(string: url).flatMap { ShowPublishFlow.isHTTPS(url) ? $0 : nil }, size: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 6) {
                    PhotosPicker(selection: $item, matching: .images) {
                        Label(url.isEmpty ? "Choose cover" : "Change cover", systemImage: "photo")
                    }
                    .disabled(uploading)
                    if uploading { ProgressView().controlSize(.small) }
                }
            }
            TextField("or paste an https image link", text: $url)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
            if let error {
                Text(error).font(.appSystem(size: 12)).foregroundColor(.secondary)
            }
        }
        .onChange(of: item) { _, picked in
            guard let picked else { return }
            upload(picked)
        }
    }

    private func upload(_ picked: PhotosPickerItem) {
        uploading = true
        error = nil
        Task {
            defer { uploading = false; item = nil }
            guard let raw = try? await picked.loadTransferable(type: Data.self),
                  let jpeg = ImageCompressor.jpeg(from: raw, maxPixels: 3000, quality: 0.85) else {
                error = "Couldn't read that photo."
                return
            }
            do {
                let blob = try await ModePostPublisher.upload(data: jpeg, mimeType: "image/jpeg",
                                                              configService: config, nostrService: .shared)
                url = blob.url.absoluteString
            } catch {
                self.error = "The cover didn't upload. Try again, or paste a link."
            }
        }
    }
}
