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
                       detail: "Tap with the rhythm of a double-click: about 0.15 to 0.3 seconds between taps. Taps more than a third of a second apart count as separate single taps.")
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
        .frame(width: 440)
    }
}
