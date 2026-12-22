import Foundation

/// Follows no redirect. A request to one of the owner's own vaults goes over
/// the mesh; a vault that answers with a `Location` must not be able to send
/// it, and its signature or file, anywhere else. The 3xx comes back as the
/// answer, which no caller takes for a success.
final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func session() -> URLSession {
        URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
    }
}
