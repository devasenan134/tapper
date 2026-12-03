import AppKit
import SwiftUI
import TapperCore

/// Moving the laptop from a desk to a lap is the most common reason taps
/// start failing: the calibrated profile no longer fits. When several taps
/// in a short time come out unsure, this checks whether another saved
/// surface would have recognised them, and suggests switching to it, or
/// calibrating here.
@MainActor
final class SurfaceHints {
    enum Suggestion: Equatable {
        case switchTo(String)
        case recalibrate(String)
        case calibrate
    }

    private struct Unsure {
        var time: Double
        var shape: [Double]
        var mic: [Double]
        var context: [Double]
    }

    /// Unsure taps needed before suggesting anything, and how close together.
    static let needed = 3
    static let within = 40.0
    /// Don't suggest again for this long after a suggestion.
    static let quiet: TimeInterval = 10 * 60

    private var unsure: [Unsure] = []
    private var lastShown = Date.distantPast
    private let panel = HintPanel()

    /// Called for every candidate that reached the detector's decision.
    func note(_ e: TapEvent, active: TapProfile?, all: [TapProfile], model: AppModel) {
        if e.side != nil {
            // A recognised tap: the current surface works.
            unsure.removeAll()
            return
        }
        guard e.passedFilters, let shape = e.shape else { return }
        unsure.append(Unsure(time: e.time, shape: shape, mic: e.features.micVector, context: e.features.context))
        unsure.removeAll { e.time - $0.time > Self.within }
        guard unsure.count >= Self.needed, Date().timeIntervalSince(lastShown) > Self.quiet else { return }

        let suggestion = suggest(active: active, all: all)
        unsure.removeAll()
        lastShown = Date()
        panel.show(suggestion, activeName: active?.name) { [weak model] in
            guard let model else { return }
            switch suggestion {
            case .switchTo(let name): model.useProfile(named: name)
            case .recalibrate(let name): model.recalibrate(name)
            case .calibrate: model.calibrateNew()
            }
        }
    }

    /// The saved surface that would have been sure about most of the unsure
    /// taps (at least two thirds of them), otherwise a recalibration.
    private func suggest(active: TapProfile?, all: [TapProfile]) -> Suggestion {
        var best: (name: String, score: Int)?
        for p in all where p.name != active?.name {
            let score = unsure.filter { u in
                let isTap = (p.probabilityTap(shape: u.shape, context: u.context) ?? 1) >= 0.5
                let sure = abs(p.probabilityRight(shape: u.shape, mic: u.mic) - 0.5) >= 0.25
                return isTap && sure
            }.count
            if score > (best?.score ?? 0) { best = (p.name, score) }
        }
        if let best, best.score * 3 >= unsure.count * 2 { return .switchTo(best.name) }
        if let active { return .recalibrate(active.name) }
        return .calibrate
    }
}

/// A small card in the top-right corner, like a notification. It doesn't
/// take focus, and goes away by itself after a while.
@MainActor
private final class HintPanel {
    final class State: ObservableObject {
        @Published var visible = false
        @Published var title = ""
        @Published var detail = ""
        @Published var button = ""
        var accept: () -> Void = {}
        var dismiss: () -> Void = {}
    }

    private let panel: NSPanel
    private let state = State()
    private var hideWork: DispatchWorkItem?
    private static let size = NSSize(width: 360, height: 150)

    init() {
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let host = NSHostingView(rootView: HintView(state: state))
        host.frame = NSRect(origin: .zero, size: Self.size)
        panel.contentView = host
        state.dismiss = { [weak self] in self?.hide() }
    }

    func show(_ s: SurfaceHints.Suggestion, activeName: String?, accept: @escaping () -> Void) {
        let here = activeName.map { "on \($0)" } ?? "here"
        switch s {
        case .switchTo(let name):
            state.title = "Taps feel like \(name)"
            state.detail = "Several taps were missed \(here). They match your \(name) calibration. Switch to \(name)?"
            state.button = "Switch"
        case .recalibrate(let name):
            state.title = "Taps are being missed"
            state.detail = "Several taps were missed on \(name). If the laptop has moved to a new spot, a quick calibration here will help."
            state.button = "Calibrate…"
        case .calibrate:
            state.title = "Taps are being missed"
            state.detail = "Calibrating takes about two minutes and makes taps far more reliable."
            state.button = "Calibrate…"
        }
        state.accept = { [weak self] in
            accept()
            self?.hide()
        }

        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: f.maxX - Self.size.width - 8, y: f.maxY - Self.size.height - 8))
        }
        panel.orderFrontRegardless()
        withAnimation(Self.motion) { state.visible = true }
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: work)
    }

    private func hide() {
        hideWork?.cancel()
        withAnimation(Self.motion) { state.visible = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, !self.state.visible else { return }
            self.panel.orderOut(nil)
        }
    }

    private static var motion: Animation {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? .easeOut(duration: 0.18)
            : .spring(response: 0.35, dampingFraction: 1)
    }
}

private struct HintView: View {
    @ObservedObject var state: HintPanel.State
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    var body: some View {
        VStack {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "square.stack.3d.up")
                        .foregroundStyle(Color.accentColor)
                    Text(state.title).font(.system(size: 13, weight: .semibold))
                }
                Text(state.detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Spacer()
                    Button("Not Now") { state.dismiss() }
                    Button(state.button) { state.accept() }
                        .buttonStyle(.borderedProminent)
                }
                .controlSize(.small)
            }
            .padding(14)
            .frame(width: 340, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.12)))
            .shadow(color: .black.opacity(0.18), radius: 14, y: 5)
            // Arrives from the right edge and leaves the same way.
            .offset(x: state.visible || reduceMotion ? 0 : 40)
            .opacity(state.visible ? 1 : 0)
            Spacer(minLength: 0)
        }
        .frame(width: 360, height: 150, alignment: .top)
        .padding(.top, 2)
    }
}
