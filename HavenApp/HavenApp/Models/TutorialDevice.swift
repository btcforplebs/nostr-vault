import Foundation

/// What the tutorial cards call the device they run on. Their text is
/// written for a phone, the same words as Android's; an iPad or a Mac
/// swaps the word in here.
enum TutorialDevice: String {
    case phone, iPad, mac = "Mac"

    /// "a computer, box or spare phone" stays: that is another device.
    func words(_ text: String) -> String {
        guard self != .phone else { return text }
        return text
            .replacingOccurrences(of: "your phone", with: "your \(rawValue)")
            .replacingOccurrences(of: "this phone", with: "this \(rawValue)")
    }

    func words(_ step: TutorialStep) -> TutorialStep {
        TutorialStep(anchor: step.anchor, title: words(step.title), body: words(step.body))
    }
}
