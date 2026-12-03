import SwiftUI
import PhotosUI

/// A group's name, about, photo and open/closed, as the create sheet and
/// an admin's edit sheet both set them. The photo is uploaded when picked
/// (the post upload, like a group chat photo, location removed) and its
/// https link goes in `picture`. Android twin: ui/screens/groups/GroupDetailsFields.kt.
struct GroupDetailsFields: View {
    @Binding var details: GroupAdmin.Details
    /// True while the photo uploads: the sheet holds its Create/Save until it's done.
    @Binding var uploading: Bool
    @State private var photoItem: PhotosPickerItem?
    @State private var photoFailure: String?

    var body: some View {
        Section {
            HStack(spacing: 14) {
                GroupPicture(url: URL(string: details.picture).flatMap { $0.scheme == "https" ? $0 : nil }, size: 64)
                    .overlay { if uploading { ProgressView() } }
                VStack(alignment: .leading, spacing: 6) {
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        Text(details.picture.isEmpty ? "Add a photo" : "Change photo")
                    }
                    .disabled(uploading)
                    if !details.picture.isEmpty {
                        Button("Remove photo", role: .destructive) { details.picture = "" }
                            .disabled(uploading)
                    }
                }
                .buttonStyle(.borderless)
            }
            if let photoFailure {
                Text(photoFailure).font(.appSystem(size: 13)).foregroundColor(.red)
            }
            TextField("Name", text: $details.name)
            TextField("About (optional)", text: $details.about, axis: .vertical)
                .lineLimit(1...5)
        }
        Section {
            Toggle("Invite only", isOn: $details.closed)
        } footer: {
            Text(details.closed
                 ? "People can't join by themselves. An admin adds them, or they use an invite code."
                 : "Anyone with the group's address can join.")
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            upload(item)
        }
    }

    private func upload(_ item: PhotosPickerItem) {
        uploading = true
        photoFailure = nil
        Task {
            defer { uploading = false; photoItem = nil }
            do {
                let photo = try await DMPickedMedia(source: .pickedPhoto(item, isGIF: false), preview: nil).preparedPhoto()
                let blob = try await ModePostPublisher.upload(data: photo.data, mimeType: photo.mimeType,
                                                              configService: ConfigService.shared,
                                                              nostrService: NostrService.shared)
                details.picture = blob.url.absoluteString
            } catch {
                photoFailure = error.localizedDescription
            }
        }
    }
}
