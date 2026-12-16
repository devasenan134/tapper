import SwiftUI
import TapperCore

/// The Taps page's main control: the laptop's deck seen from above, with the
/// three shortcuts for each side drawn on the palm rest you tap. The layout
/// itself explains left, right and tap counts. Click a slot to edit it; the
/// palm rest ripples the moment a tap is recognised, and a slot flashes
/// when its shortcut runs.
struct PalmRestMap: View {
    @ObservedObject var model: AppModel
    @Binding var selection: GestureSlot

    private let tileHeight: CGFloat = 34
    private let gap: CGFloat = 6
    private var columnHeight: CGFloat { tileHeight * 3 + gap * 2 }

    var body: some View {
        VStack(spacing: 12) {
            keyboard
            HStack(alignment: .center, spacing: 12) {
                column(.left)
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.03))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
                    .frame(width: 92, height: columnHeight + 12)
                    .accessibilityHidden(true)
                column(.right)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.primary.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }

    /// A hint of the keyboard, so the deck reads as a laptop.
    private var keyboard: some View {
        VStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { row in
                HStack(spacing: 4) {
                    ForEach(0..<14, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Color.primary.opacity(0.07))
                    }
                }
                .padding(.horizontal, row == 1 ? 10 : 0)
            }
        }
        .frame(height: 44)
        .padding(.horizontal, 28)
        .accessibilityHidden(true)
    }

    private func column(_ side: TapSide) -> some View {
        VStack(spacing: gap) {
            ForEach(1...3, id: \.self) { count in
                let slot = GestureSlot(side: side, count: count)
                SlotTile(model: model, slot: slot, selected: selection == slot) { selection = slot }
                    .frame(height: tileHeight)
            }
        }
        .frame(maxWidth: .infinity)
        .background(PalmRipple(model: model, side: side))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(side == .left ? "Left of the trackpad" : "Right of the trackpad")
    }
}

/// One slot on the map: how many taps, and what they do.
private struct SlotTile: View {
    @ObservedObject var model: AppModel
    let slot: GestureSlot
    let selected: Bool
    let select: () -> Void
    @State private var flash = 0.0
    /// An action from the panel is being dragged over this tile.
    @State private var targeted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var action: TapAction { model.binding(slot) }
    /// On an app's page, what an empty slot does instead (its All Apps shortcut).
    private var inherited: TapAction { model.editingApp == nil ? .none : model.action(slot, in: nil) }

    private var description: String {
        if !action.isNone { return action.title }
        return inherited.isNone ? "Nothing assigned" : "\(inherited.title), from All Apps"
    }

    var body: some View {
        Button(action: select) {
            HStack(spacing: 8) {
                TapCountGlyph(count: slot.count, side: slot.side, size: 5)
                    .frame(width: 24, alignment: .leading)
                    .environment(\.layoutDirection, .leftToRight)
                if action.isNone, !inherited.isNone {
                    Image(systemName: inherited.symbol)
                        .font(.system(size: 11))
                    Text(inherited.title)
                } else if action.isNone {
                    Text("Add…")
                } else {
                    Image(systemName: action.symbol)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.accentColor)
                    Text(action.title).foregroundStyle(.primary)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
            .font(.system(size: 12, weight: action.isNone ? .regular : .medium))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(action.isNone ? Color.clear : Color(nsColor: .controlBackgroundColor))
            )
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(flash * 0.25))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(selected || targeted ? Color.accentColor : Color.primary.opacity(action.isNone ? 0.18 : 0.1),
                                  style: StrokeStyle(lineWidth: selected || targeted ? 2 : 1, dash: action.isNone && !selected && !targeted ? [3, 3] : []))
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .scaleEffect(targeted ? 1.04 : 1)
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.25, dampingFraction: 1), value: targeted)
        .dropDestination(for: String.self) { items, _ in
            guard let a = items.first.flatMap(TapAction.init(dragPayload:)) else { return false }
            select()
            model.assign(a, to: slot)
            return true
        } isTargeted: { targeted = $0 }
        .help("\(slot.countName), \(slot.sideName.lowercased()): \(description)")
        .accessibilityLabel("\(slot.countName), \(slot.sideName)")
        .accessibilityValue(description)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onChange(of: model.lastFired) {
            guard let f = model.lastFired, f.slot == slot, Date().timeIntervalSince(f.date) < 0.5 else { return }
            flash = 1
            withAnimation(reduceMotion ? .easeOut(duration: 0.5) : .spring(response: 0.6, dampingFraction: 1)) { flash = 0 }
        }
    }
}

/// Instant feedback on press: a slight scale-down that springs back.
struct PressableStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(configuration.isPressed && reduceMotion ? 0.8 : 1)
            .animation(.spring(response: 0.2, dampingFraction: 1), value: configuration.isPressed)
    }
}

/// The palm rest lights and ripples on the frame a tap is recognised, before
/// it's grouped into a gesture, so the feedback is immediate.
private struct PalmRipple: View {
    @ObservedObject var model: AppModel
    let side: TapSide
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ripple: CGFloat = 2.6 // fully faded
    @State private var glow = 0.0

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.accentColor.opacity(glow * 0.18))
                .padding(-6)
            if !reduceMotion {
                Circle()
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .frame(width: 50, height: 50)
                    .scaleEffect(ripple)
                    .opacity(Double(max(0, 2.6 - ripple)) / 1.6)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: model.tapPulse) {
            guard model.tapSide == side else { return }
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { glow = 1; if !reduceMotion { ripple = 0.5 } }
            if !reduceMotion { withAnimation(.easeOut(duration: 0.55)) { ripple = 2.6 } }
            withAnimation(reduceMotion ? .easeOut(duration: 0.4) : .spring(response: 0.6, dampingFraction: 1)) { glow = 0 }
        }
    }
}
