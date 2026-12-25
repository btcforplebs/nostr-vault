import Foundation

/// Words that didn't send go back in the box ahead of anything typed since,
/// not instead of it.
enum UnsentWords {
    static func back(_ unsent: String, typedSince: String) -> String {
        let since = typedSince.trimmingCharacters(in: .whitespacesAndNewlines)
        return since.isEmpty || since == unsent.trimmingCharacters(in: .whitespacesAndNewlines) ? unsent : unsent + " " + since
    }
}

extension Error {
    /// The load was called off (scrolled away, or the screen closed): nothing
    /// is wrong with the file, and it loads when it is back on screen.
    var isCancelledLoad: Bool {
        self is CancellationError || (self as? URLError)?.code == .cancelled
    }
}
