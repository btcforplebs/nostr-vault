import Foundation

/// For short questions to a media server, where no answer is an answer too:
/// the composer's check before an upload, and the delete that takes a photo
/// back. `BlossomService.remoteSession` waits for connectivity, and while it
/// waits a request's own `timeoutInterval` does not count: a server that never
/// answers held these for up to 15 minutes. Here the request's limit holds.
/// Uploads stay on `remoteSession`.
enum BlossomPromptSession {
    static let shared = URLSession(configuration: configuration)

    static var configuration: URLSessionConfiguration {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 600  // each request sets its own, shorter
        config.timeoutIntervalForResource = 900
        config.waitsForConnectivity = false
        return config
    }
}
