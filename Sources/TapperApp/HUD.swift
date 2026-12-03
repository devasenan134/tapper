import AppKit
import SwiftUI
import TapperCore

/// A slim glass capsule that rises from the bottom edge of the screen on the
/// side that was tapped, says what the tap did, and sinks back the way it
/// came. Never takes focus or blocks clicks.
///
/// It slides with a critically damped spring; a new tap while it's showing
/// updates it in place. Reduce Motion: fade only.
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
    private static let size = NSSize(width: 340, height: 96)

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
        let sideChanged = state.visible && state.slot.side != slot.side
        state.slot = slot
        state.title = action.isNone ? "Nothing assigned" : action.title
        state.symbol = action.symbol
        state.problem = problem
        state.serial += 1

        if let screen = NSScreen.main {
            // The palm rests sit either side of the trackpad, below the middle
            // of the screen: rise from the bottom edge on that side.
            let f = screen.visibleFrame
            let centre = f.minX + f.width * (slot.side == .left ? 0.32 : 0.68)
            let origin = NSPoint(x: centre - Self.size.width / 2, y: f.minY)
            if sideChanged {
                // Jumping sides mid-show: start again from the edge on the new side.
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { state.visible = false }
            }
            panel.setFrameOrigin(origin)
        }
        panel.orderFrontRegardless()
        withAnimation(Self.motion) { state.visible = true }

        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            withAnimation(Self.motion) { self.state.visible = false }
            let serial = self.state.serial
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                if self.state.serial == serial, !self.state.visible { self.panel.orderOut(nil) }
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (problem == nil ? 1.1 : 2.6), execute: work)
    }

    private static var motion: Animation {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? .easeOut(duration: 0.18)
            : .spring(response: 0.34, dampingFraction: 1)
    }
}

private struct HUDView: View {
    @ObservedObject var state: HUD.State
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    var body: some View {
        VStack {
            Spacer()
            HStack(spacing: 10) {
                if state.problem == nil {
                    TapRippleGlyph()
                } else {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.orange)
                        .frame(width: 26, height: 26)
                }
                Text(state.problem ?? state.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text("\(state.slot.sideName) · \(state.slot.count)×")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            .padding(.leading, 8)
            .padding(.trailing, 16)
            .padding(.vertical, 7)
            .frame(maxWidth: 320)
            .fixedSize()
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.14)))
            .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
            .offset(y: state.visible || reduceMotion ? 0 : 70)
            .opacity(state.visible ? 1 : 0)
            .padding(.bottom, 14)
        }
        .frame(width: 340, height: 96)
        .accessibilityElement(children: .combine)
    }
}

/// The tap, drawn as a dot with a ring around it: the same mark as the app
/// icon and the palm-rest ripple, so the pop-up reads as "your tap did this".
struct TapRippleGlyph: View {
    var body: some View {
        ZStack {
            Circle().fill(Color.accentColor.opacity(0.22))
            Circle().fill(Color.accentColor).padding(6)
        }
        .frame(width: 26, height: 26)
        .accessibilityHidden(true)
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
