import SwiftUI
import Combine

/// One profile's picture URL, read off `NostrService.profiles` without
/// observing the whole service.
///
/// A view that holds `@ObservedObject NostrService` redraws on every profile
/// that arrives, and a feed load brings in hundreds. Chrome that shows one
/// picture (the Mac rail, the account menu) wraps just that picture in this
/// instead: it redraws only when that one URL changes.
struct ProfilePictureReader<Content: View>: View {
    let pubkey: String
    @ViewBuilder let content: (URL?) -> Content

    @State private var url: URL?

    init(pubkey: String, @ViewBuilder content: @escaping (URL?) -> Content) {
        self.pubkey = pubkey
        self.content = content
        _url = State(initialValue: NostrService.shared.profiles[pubkey]?.pictureURL)
    }

    var body: some View {
        content(url)
            .onReceive(Self.pictureURL(of: pubkey)) { if url != $0 { url = $0 } }
    }

    static func pictureURL(of pubkey: String) -> AnyPublisher<URL?, Never> {
        NostrService.shared.$profiles
            .map { $0[pubkey]?.pictureURL }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }
}
