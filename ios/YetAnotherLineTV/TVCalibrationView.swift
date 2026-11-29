import SwiftUI

/// Measures how far behind the picture and the remote run together. A dot circles at a steady pace and
/// the player clicks each time it crosses the mark; how late the clicks land is the delay.
struct TVCalibrationView: View {
    @Bindable var model: GameModel
    let done: () -> Void

    @State private var started = Date()
    @State private var startedUptime = ProcessInfo.processInfo.systemUptime
    @State private var offsets: [Double] = []
    @State private var result: Double?
    @FocusState private var focusOnDone: Bool

    private static let period = 1.2
    private static let taps = 10
    /// The first clicks are the player finding the rhythm.
    private static let warmUp = 3

    var body: some View {
        VStack(spacing: 36) {
            Text("REMOTE DELAY")
                .font(.display(48, .black))
                .tracking(6)
                .foregroundStyle(.white)

            TimelineView(.animation) { timeline in
                dial(phase: timeline.date.timeIntervalSince(started) / TVCalibrationView.period)
            }
            .frame(width: 420, height: 420)

            if let result {
                Text("\(Int((result * 1000).rounded())) ms")
                    .font(.display(64, .black))
                    .monospacedDigit()
                    .foregroundStyle(Color.spaceCyan)
                Text(result < 0.045
                     ? "That's low. Your TV is quick."
                     : "The game now takes your clicks that much earlier. If it's over about 80 ms, try your TV's Game Mode and measure again.")
                    .font(.system(size: 26, weight: .medium))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(maxWidth: 900)
                HStack(spacing: 24) {
                    TVButton(title: "DONE", systemImage: "checkmark", prominent: true, action: done)
                        .focused($focusOnDone)
                    TVButton(title: "MEASURE AGAIN", systemImage: "arrow.clockwise") { begin() }
                }
                .frame(maxWidth: 800)
            } else {
                Text("Click the remote each time the dot crosses the line at the top.")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(.white.opacity(0.8))
                Text("\(offsets.count) / \(TVCalibrationView.taps)")
                    .font(.display(36, .heavy))
                    .monospacedDigit()
                    .foregroundStyle(Color.spaceCyan)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.spaceInk.ignoresSafeArea())
        .onAppear { begin() }
        .onDisappear { model.calibrationTap = nil }
        .onExitCommand(perform: done)
    }

    private func dial(phase: Double) -> some View {
        let angle = Angle(degrees: phase.truncatingRemainder(dividingBy: 1) * 360)
        return ZStack {
            Circle().strokeBorder(.white.opacity(0.2), lineWidth: 3)
            Rectangle().fill(Color.spaceGold).frame(width: 6, height: 54).offset(y: -210)
            Circle().fill(.white).frame(width: 34, height: 34)
                .shadow(color: .spaceCyan, radius: 16)
                .offset(y: -210)
                .rotationEffect(angle)
        }
    }

    private func begin() {
        offsets = []
        result = nil
        started = Date()
        startedUptime = ProcessInfo.processInfo.systemUptime
        model.calibrationTap = { uptime in tapped(at: uptime) }
    }

    private func tapped(at uptime: TimeInterval) {
        // How far past the nearest crossing the click landed, from half a lap early to half a lap late.
        let laps = (uptime - startedUptime) / TVCalibrationView.period
        let offset = (laps - laps.rounded()) * TVCalibrationView.period
        offsets.append(offset)
        model.feedback.tap()
        guard offsets.count >= TVCalibrationView.taps else { return }
        model.calibrationTap = nil
        let delay = TVCalibrationView.delay(from: offsets)
        model.inputDelay = delay
        result = delay
        focusOnDone = true
    }

    /// The median of the clicks after the warm-up, kept to a sensible range.
    static func delay(from offsets: [Double]) -> Double {
        let counted = offsets.dropFirst(warmUp).sorted()
        guard !counted.isEmpty else { return GameModel.defaultInputDelay }
        let median = counted[counted.count / 2]
        return min(max((median * 200).rounded() / 200, 0), 0.25)
    }
}
