import SwiftUI

/// The confirmation that a zap went out — anchored to the bolt button
/// itself, not the screen. A signed lightning payment doesn't need a
/// flashbang; it needs one crisp, unmistakable beat that reads as *sent*.
///
/// A single spring-driven `progress` value (0 → 1) drives a soft glow, an
/// expanding ring, and a small scatter of sparks together, so the whole
/// burst reads as one motion instead of a hand-timed sequence of stages.
///
/// Under Reduce Motion the same beat stays in place: the ring and glow light
/// up at one size and fade, with no sparks.
struct ZapBurstView: View {
    @Binding var isAnimating: Bool

    /// Identity of the burst on screen, if any. Nothing is drawn between
    /// zaps; each trigger mounts a fresh `Burst`, so it always plays from
    /// zero — even when the previous one hasn't finished.
    @State private var burstID: UUID?

    var body: some View {
        ZStack {
            if let burstID {
                Burst().id(burstID)
            }
        }
        .frame(width: 44, height: 44)
        .allowsHitTesting(false)
        .onChange(of: isAnimating) { _, newValue in
            if newValue { trigger() }
        }
    }

    private func trigger() {
        let id = UUID()
        burstID = id
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.46) {
            isAnimating = false
        }
        // Unmount once the spring has settled; a newer burst keeps its own.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            if burstID == id { burstID = nil }
        }
    }
}

/// One play of the burst, from mount to fully faded.
private struct Burst: View {
    @State private var progress: CGFloat = 0
    /// Read once, so a burst never changes its mind halfway.
    @State private var isStill = Motion.isReduced
    @State private var sparks: [Spark] = Self.makeSparks()

    private struct Spark: Identifiable {
        let id = UUID()
        let angle: Double      // radians
        let distance: CGFloat  // resting travel distance in points
        let size: CGFloat
    }

    private static func makeSparks(count: Int = 6) -> [Spark] {
        (0..<count).map { i in
            let baseAngle = (Double(i) / Double(count)) * 2 * .pi
            return Spark(
                angle: baseAngle + Double.random(in: -0.28...0.28),
                distance: CGFloat.random(in: 16...24),
                size: CGFloat.random(in: 2.5...4)
            )
        }
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [Color.havenZapGold.opacity(glowOpacity), Color.havenZapGold.opacity(0)],
                        center: .center, startRadius: 0, endRadius: 20
                    )
                )
                .scaleEffect(isStill ? 1 : 0.5 + progress * 0.9)

            Circle()
                .stroke(Color.havenZapGold.opacity(ringOpacity), lineWidth: 1.25)
                .scaleEffect(isStill ? 1 : 0.55 + progress * 1.35)

            ForEach(isStill ? [] : sparks) { spark in
                Circle()
                    .fill(Color.havenZapGold.opacity(sparkOpacity))
                    .frame(width: spark.size, height: spark.size)
                    .offset(
                        x: cos(spark.angle) * spark.distance * progress,
                        y: sin(spark.angle) * spark.distance * progress
                    )
            }
        }
        .onAppear {
            withAnimation(Motion.zapBurst) {
                progress = 1
            }
        }
    }

    /// Fast in, fast out — a beat of light rather than a lingering glow.
    private var glowOpacity: Double {
        if isStill { return 0.5 * Double(1 - progress) }
        return progress < 0.2 ? Double(progress / 0.2) * 0.5 : 0.5 * Double(1 - (progress - 0.2) / 0.8)
    }

    private var ringOpacity: Double {
        0.75 * Double(1 - progress)
    }

    private var sparkOpacity: Double {
        Double(1 - progress)
    }
}

#Preview {
    ZStack {
        Color.black
        ZapBurstView(isAnimating: .constant(true))
    }
}
