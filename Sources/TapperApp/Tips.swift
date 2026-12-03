import SwiftUI
import TapperCore

/// One tip: an SF Symbol, a short bold lead and a sentence.
struct TipRow: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 22)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Shown on the first calibration screen, before anything is recorded.
struct CalibrationTips: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TipRow(symbol: "keyboard",
                   title: "Sit the way you'll use it",
                   detail: "Hands on the keyboard as if typing. Drop a thumb onto the palm rest, like hitting the space bar.")
            TipRow(symbol: "hand.point.up.left",
                   title: "Mix it up",
                   detail: "Thumb and other fingers, light and firm, a little nearer and further from the trackpad. Variety teaches Tapper more.")
            TipRow(symbol: "metronome",
                   title: "One tap at a time",
                   detail: "About a second apart, with the laptop where it will stay. Tapper guides you through each step.")
        }
    }
}

/// "How to Tap": reachable any time from the Taps page.
struct TappingTipsView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("How to Tap")
                .font(.system(size: 20, weight: .bold))
                .tracking(-0.2)
                .padding(.bottom, 18)

            VStack(alignment: .leading, spacing: 16) {
                TipRow(symbol: "hand.tap",
                       title: "Where",
                       detail: "On the palm rest beside the trackpad, left or right. With your hands in typing position, drop a thumb onto it like hitting the space bar.")
                TipRow(symbol: "2.circle",
                       title: "Double and triple taps",
                       detail: "Tap with the rhythm of a double-click: about 0.15 to 0.3 seconds between taps. Taps more than a third of a second apart count as separate single taps. Turn on Test Taps to practise the rhythm.")
                TipRow(symbol: "bolt",
                       title: "Single taps are instant",
                       detail: "When a side has only a single tap assigned, it runs right away. Assigning a double or triple tap makes single taps there wait a third of a second.")
                TipRow(symbol: "keyboard.badge.ellipsis",
                       title: "Pause after typing",
                       detail: "Taps right after a key press, a click or a trackpad touch are ignored, so typing and the trackpad never trigger anything.")
                TipRow(symbol: "square.stack.3d.up",
                       title: "One calibration per surface",
                       detail: "A desk, your lap and a sofa each feel different. If taps get missed or land on the wrong side, calibrate again where you are.")
            }

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 22)
        }
        .padding(24)
        .frame(width: 460)
    }
}

/// Tap twice and see the gap between the taps against the window Tapper
/// accepts for a double tap (green). Turns "tap like a double-click" into
/// something you can see and tune your rhythm to. Always on the Taps page;
/// dimmed and idle until Test Taps is on, so practising never runs a shortcut.
struct RhythmPractice: View {
    @ObservedObject var model: AppModel
    var active: Bool

    /// The strip spans this many seconds.
    private let span = 0.6
    /// Taps closer than this are one tap ringing (the detector's refractory period).
    private let minGap = 0.12
    private var maxGap: Double { TapDetectorConfig().followUpWindow }

    /// The latest run of same-side taps that are close enough to be one gesture,
    /// or the last two taps if they weren't.
    private var run: [AppModel.TapMark] {
        guard active, let last = model.recentTaps.last else { return [] }
        var out = [last]
        for t in model.recentTaps.dropLast().reversed() {
            guard t.side == last.side, out[0].time - t.time <= span else { break }
            out.insert(t, at: 0)
            if out.count == 3 { break }
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Practise the rhythm")
                .font(.system(size: 13, weight: .semibold))
            GeometryReader { geo in
                let w = geo.size.width
                let x = { (t: Double) in CGFloat(t / span) * w }
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                    Rectangle()
                        .fill(Color.green.opacity(0.16))
                        .frame(width: x(maxGap - minGap))
                        .offset(x: x(minGap))
                    if let first = run.first {
                        ForEach(Array(run.enumerated()), id: \.offset) { _, t in
                            Capsule()
                                .fill(Color.accentColor)
                                .frame(width: 4, height: 22)
                                .offset(x: max(4, x(t.time - first.time + 0.02)) - 2)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
            }
            .frame(height: 34)
            .animation(.spring(response: 0.3, dampingFraction: 1), value: model.recentTaps)
            HStack {
                Text("0 s")
                Spacer()
                verdict
                Spacer()
                Text(String(format: "%.1f s", span))
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        }
        .opacity(active ? 1 : 0.45)
        .saturation(active ? 1 : 0)
        .allowsHitTesting(active)
        .animation(.easeOut(duration: 0.2), value: active)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var verdict: some View {
        let r = run
        if !active {
            Text("Turn on Test Taps to practise")
        } else if r.count < 2 {
            Text(r.isEmpty ? "Tap twice on one side" : "Now tap again")
        } else {
            let gaps = zip(r.dropFirst(), r).map { $0.time - $1.time }
            let worst = gaps.max() ?? 0
            let name = r.count == 3 ? "Triple tap" : "Double tap"
            if worst <= maxGap {
                Text(String(format: "%@ · %.2f s apart", name, gaps.last ?? 0))
                    .foregroundStyle(Color.green)
                    .fontWeight(.semibold)
            } else {
                Text(String(format: "%.2f s apart: a little quicker", worst))
                    .foregroundStyle(Color.orange)
                    .fontWeight(.semibold)
            }
        }
    }
}
