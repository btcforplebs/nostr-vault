#if os(iOS)
import SwiftUI
import UIKit

/// After Auto-Mirror is switched off: "Remove 2.1 GB of mirrored media from
/// this phone?" with Keep and Remove. The switch is off either way; Keep
/// deletes nothing. Remove frees only Auto-Mirror's own files, each one
/// only when another place proves it holds it
/// (`BlossomService.freeAutoMirrored`), then says what it freed and kept.
@MainActor
final class AutoMirrorFreeUp: ObservableObject {
    enum Phase: Equatable {
        case idle
        case asking(BlossomService.AutoMirrorFreeable)
        case removing(done: Int, total: Int)
        case finished(BlossomService.AutoMirrorFreed)
    }

    @Published private(set) var phase: Phase = .idle

    static var deviceName: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "phone"
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Called when the switch goes off: asks only when something is there to remove.
    func switchedOff() {
        guard phase == .idle || isFinished else { return }
        Task {
            let freeable = await service().autoMirrorFreeable()
            phase = freeable.hashes.isEmpty ? .idle : .asking(freeable)
        }
    }

    func keep() { phase = .idle }

    func remove() {
        guard case .asking(let freeable) = phase else { return }
        phase = .removing(done: 0, total: freeable.hashes.count)
        Task {
            let result = await service().freeAutoMirrored(freeable.hashes) { [weak self] done, total in
                self?.phase = .removing(done: done, total: total)
            }
            MediaCacheService.shared.blossomFolderIndex.invalidate()
            NotificationCenter.default.post(name: .blossomDirectoryChanged, object: nil)
            phase = .finished(result)
        }
    }

    private var isFinished: Bool {
        if case .finished = phase { return true }
        return false
    }

    private func service() -> BlossomService {
        BlossomService(configService: .shared, nostrService: .shared)
    }
}

/// The prompt, shown over the page the switch is on.
private struct AutoMirrorFreeUpAlert: ViewModifier {
    @ObservedObject var model: AutoMirrorFreeUp

    private var freeable: BlossomService.AutoMirrorFreeable? {
        if case .asking(let f) = model.phase { return f }
        return nil
    }

    func body(content: Content) -> some View {
        content.alert(
            "Remove \(AutoMirrorFreeUp.size(freeable?.bytes ?? 0)) of mirrored media from this \(AutoMirrorFreeUp.deviceName)?",
            isPresented: Binding(get: { freeable != nil }, set: { if !$0, freeable != nil { model.keep() } })
        ) {
            Button("Keep", role: .cancel) { model.keep() }
            Button("Remove", role: .destructive) { model.remove() }
        } message: {
            Text("Only files Auto-Mirror saved. Each one is removed only if your media servers or another device has it right now; the rest stay. Nothing is deleted anywhere else.")
        }
    }
}

/// Progress, then what was freed and kept, under the switch.
struct AutoMirrorFreeUpStatus: View {
    @ObservedObject var model: AutoMirrorFreeUp

    var body: some View {
        switch model.phase {
        case .removing(let done, let total):
            HStack(spacing: 10) {
                ProgressView(value: Double(done), total: Double(max(total, 1)))
                Text("Removing \(done) of \(total)")
                    .font(.appCaption)
                    .foregroundColor(.secondary)
                    .monospacedDigit()
            }
        case .finished(let result):
            Text(Self.summary(result))
                .font(.appCaption)
                .foregroundColor(.secondary)
        case .idle, .asking:
            EmptyView()
        }
    }

    static func summary(_ result: BlossomService.AutoMirrorFreed) -> String {
        var text = "Freed \(AutoMirrorFreeUp.size(result.bytes)) (\(result.removed) file\(result.removed == 1 ? "" : "s"))."
        if result.kept > 0 {
            text += " Kept \(result.kept): no other copy could be confirmed right now."
        }
        return text
    }
}

extension View {
    func autoMirrorFreeUpPrompt(_ model: AutoMirrorFreeUp) -> some View {
        modifier(AutoMirrorFreeUpAlert(model: model))
    }
}
#endif
