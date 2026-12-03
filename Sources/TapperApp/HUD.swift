import AppKit
import SwiftUI
import TapperCore

/// A small floating badge near the bottom of the screen, on the side that
/// was tapped, saying what the tap did. Never takes focus or blocks clicks.
///
/// It materialises (scale + fade, critically damped) and leaves the same way;
/// a new tap while it is showing just updates it in place. Reduce Motion:
/// fade only.
@MainActor
final class HUD {
    final class State: ObservableObject {
        @Published var visible = false
        @Published var slot = GestureSlot(side: .left, count: 1)
        @Published var title = ""
        @Published var symbol = "hand.tap"
        @Published var problem: String?
        @Published var serial = 0
    }

    private let panel: NSPanel
    private let state = State()
    private var hideWork: DispatchWorkItem?
    private static let size = NSSize(width: 300, height: 120)

    init() {
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false // the SwiftUI view draws its own, so it can fade with it
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSHostingView(rootView: HUDView(state: state))
        host.frame = NSRect(origin: .zero, size: Self.size)
        panel.contentView = host
    }

    func show(slot: GestureSlot, action: TapAction, problem: String?) {
        state.slot = slot
        state.title = action.isNone ? "Nothing assigned" : action.title
        state.symbol = action.symbol
        state.problem = problem
        state.serial += 1

        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            let x = slot.side == .left ? f.midX - Self.size.width - 24 : f.midX + 24
            panel.setFrameOrigin(NSPoint(x: x, y: f.minY + 48))
        }
        panel.orderFrontRegardless()
        withAnimation(Self.motion) { state.visible = true }

        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            withAnimation(Self.motion) { self.state.visible = false }
            let serial = self.state.serial
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                if self.state.serial == serial, !self.state.visible { self.panel.orderOut(nil) }
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (problem == nil ? 1.1 : 2.6), execute: work)
    }

    private static var motion: Animation {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? .easeOut(duration: 0.18)
            : .spring(response: 0.32, dampingFraction: 1)
    }
}

private struct HUDView: View {
    @ObservedObject var state: HUD.State
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    var body: some View {
        VStack {
            Spacer()
            HStack(spacing: 12) {
                Image(systemName: state.problem == nil ? state.symbol : "exclamationmark.triangle.fill")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(state.problem == nil ? Color.accentColor : Color.orange)
                    .frame(width: 28)
                    .contentTransition(.symbolEffect(.replace))
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.problem ?? state.title)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(2)
                    HStack(spacing: 5) {
                        TapCountGlyph(count: state.slot.count, side: state.slot.side)
                        Text("\(state.slot.countName) · \(state.slot.sideName)")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: 280)
            .fixedSize(horizontal: false, vertical: true)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.12)))
            .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
            .scaleEffect(state.visible || reduceMotion ? 1 : 0.92, anchor: .bottom)
            .opacity(state.visible ? 1 : 0)
            .padding(.bottom, 8)
        }
        .frame(width: 300, height: 120)
    }
}

/// One, two or three dots: how many taps a gesture is. Leans toward its side.
struct TapCountGlyph: View {
    let count: Int
    let side: TapSide
    var size: CGFloat = 5

    var body: some View {
        HStack(spacing: size * 0.6) {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(i < count ? Color.accentColor : Color.secondary.opacity(0.25))
                    .frame(width: size, height: size)
            }
        }
        .environment(\.layoutDirection, side == .left ? .leftToRight : .rightToLeft)
        .accessibilityHidden(true)
    }
}
