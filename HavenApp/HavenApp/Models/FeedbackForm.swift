import Foundation

/// What was typed into Settings › Send feedback, and the one private message
/// it becomes. Every question may stay empty; one answer is enough to send.
struct FeedbackForm: Equatable {
    /// The Nostr Vault account (npub1fa05cayzx9xze32d2nhxnp7vhf42mkvpf9zr8xa9keq35tlrps5q7k0z97).
    /// Not the developer's own npub that Settings shows for abuse reports.
    static let recipient = "4f5f4c7482314c2cc54d54ee6987ccba6aadd9814944339ba5b6411a2fe30c28"

    enum Question: String, CaseIterable, Identifiable {
        case tried = "What did you try, and on which device?"
        case worked = "What worked well?"
        case broke = "What broke or felt wrong? Which step?"
        case confusing = "What felt slow or confusing?"
        case next = "One thing you'd want next."

        var id: String { rawValue }
    }

    var answers: [Question: String] = [:]
    /// The app version and device type, shown on the form word for word.
    let device: String
    /// Off leaves `device` out of the message.
    var addsDevice = true

    init(device: String) { self.device = device }

    /// "Nostr Vault 3.5.4 (168), iPhone"
    static func deviceLine(version: String, build: String, device: String) -> String {
        "Nostr Vault \(version) (\(build)), \(device)"
    }

    func answer(_ question: Question) -> String {
        (answers[question] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isAnswered: Bool { Question.allCases.contains { !answer($0).isEmpty } }

    /// The answered questions in order, then the device line. Nothing that
    /// isn't on the form is ever added. Nil with no answer.
    var message: String? {
        guard isAnswered else { return nil }
        var parts = Question.allCases.filter { !answer($0).isEmpty }.map { "\($0.rawValue)\n\(answer($0))" }
        if addsDevice { parts.append(device) }
        return (["Nostr Vault feedback"] + parts).joined(separator: "\n\n")
    }
}

/// How far a feedback message got, read from its bubble in Messages.
enum FeedbackProgress: Equatable {
    case idle
    /// Being signed. Nothing is in Messages yet, so the form must stay open.
    case signing
    /// In Messages, waiting for one of their relays to take it.
    case sending
    case sent
    case failed(String)

    var isBusy: Bool { self == .signing || self == .sending }

    /// `messages` is the chat the message `id` was put in. Your own relay's
    /// copy takes a sent bubble's place under another id (DMEchoMatch), and it
    /// only goes out after delivery, so a bubble that is gone was sent.
    static func of(_ id: String, in messages: [DMMessage]) -> FeedbackProgress {
        guard let message = messages.first(where: { $0.id == id }) else { return .sent }
        switch message.sendState {
        case .sending: return .sending
        case .failed: return .failed(message.sendFailure ?? DMDelivery.timedOut)
        case nil: return .sent
        }
    }
}
