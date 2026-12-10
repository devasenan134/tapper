import AppKit
import SwiftUI
import TapperCore

/// First launch: what Tapper does, every permission it needs in one place,
/// then an offer to calibrate. Nothing in the app prompts before this.
struct OnboardingView: View {
    @ObservedObject var model: AppModel
    @State private var page: Page
    @State private var firstTapDone = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Permissions change in System Settings, outside the app: check often while open.
    private let poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    enum Page: Int { case welcome, permissions, firstTap, calibrate }

    init(model: AppModel) {
        self.model = model
        _page = State(initialValue: model.resumeOnboardingAtPermissions ? .permissions : .welcome)
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                switch page {
                case .welcome: welcome.transition(slide)
                case .permissions: permissions.transition(slide)
                case .firstTap: FirstTapPage(model: model, done: $firstTapDone).transition(slide)
                case .calibrate: calibrate.transition(slide)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 36)
            .padding(.top, 32)

            Divider()
            HStack {
                PageDots(index: page.rawValue, count: 4)
                Spacer()
                buttons
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 500, height: 460)
        .onAppear { model.refreshPermissions() }
        .onReceive(poll) { _ in if page == .permissions { model.refreshPermissions() } }
    }

    // MARK: Pages

    private var welcome: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
            Text("Welcome to Tapper")
                .font(.system(size: 26, weight: .bold))
                .tracking(-0.3)
            Text("Tap the palm rest beside the trackpad to run a shortcut. One, two or three taps, on the left or the right — six shortcuts that never leave the keyboard.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Allow Tapper to Work")
                    .font(.system(size: 22, weight: .bold))
                    .tracking(-0.2)
                Text("Everything stays on this Mac. You can change these later in Tapper's General settings.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 0) {
                OnboardingPermission(
                    symbol: "mic", title: "Microphone",
                    detail: "Hears the knock of a tap to tell it from bumps. Never recorded or saved.",
                    granted: model.micStatus == .authorized,
                    request: model.requestMicrophone)
                Divider().padding(.leading, 44)
                OnboardingPermission(
                    symbol: "keyboard", title: "Input Monitoring",
                    detail: "Ignores jolts from typing and clicking. Tapper only sees when, never which key.",
                    granted: model.hasInputMonitoring,
                    request: model.requestInputMonitoring,
                    reopen: model.inputMonitoringAsked ? { model.reopen() } as () -> Void : nil)
                Divider().padding(.leading, 44)
                OnboardingPermission(
                    symbol: "accessibility", title: "Accessibility",
                    detail: "Lets shortcuts press keys for you, like screenshots and switching desktops.",
                    granted: model.hasAccessibility,
                    request: model.requestAccessibility)
            }
            .padding(.horizontal, 12)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
            Spacer(minLength: 0)
        }
    }

    private var calibrate: some View {
        VStack(spacing: 14) {
            Image(systemName: "hand.tap")
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(Color.accentColor)
                .frame(height: 96)
            Text("Teach Tapper Your Taps")
                .font(.system(size: 24, weight: .bold))
                .tracking(-0.3)
            Text("Rest your hands on the keyboard as if typing, then tap the palm rest with your thumb. Calibrating takes about two minutes and makes taps far more reliable.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    // MARK: Buttons

    @ViewBuilder private var buttons: some View {
        switch page {
        case .welcome:
            Button("Continue") { go(.permissions) }
                .keyboardShortcut(.defaultAction)
        case .permissions:
            Button("Back") { go(.welcome) }
            Button(allGranted ? "Continue" : "Continue Without All") { go(.firstTap) }
                .keyboardShortcut(.defaultAction)
        case .firstTap:
            Button("Back") { go(.permissions) }
            Button(firstTapDone ? "Continue" : "Skip") { go(.calibrate) }
                .keyboardShortcut(.defaultAction)
        case .calibrate:
            Button("Later") { model.finishOnboarding() }
            Button("Calibrate Now") {
                model.finishOnboarding()
                model.calibrateNew()
            }
            .keyboardShortcut(.defaultAction)
        }
    }

    private var allGranted: Bool {
        model.micStatus == .authorized && model.hasInputMonitoring && model.hasAccessibility
    }

    private func go(_ p: Page) {
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.4, dampingFraction: 1)) { page = p }
    }

    /// Forward slides in from the right and back returns the same way.
    private var slide: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(
            insertion: .opacity.combined(with: .offset(x: 24)),
            removal: .opacity.combined(with: .offset(x: -24)))
    }
}

private struct OnboardingPermission: View {
    let symbol: String
    let title: String
    let detail: String
    let granted: Bool
    let request: () -> Void
    /// Offered once the permission was asked for and still reads as off.
    var reopen: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 16))
                .foregroundStyle(Color.accentColor)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(reopen != nil && !granted ? "Switch Tapper on in System Settings, then reopen Tapper." : detail)
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if granted {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 18))
                    .foregroundStyle(.green)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                    .help("Allowed")
            } else if let reopen {
                HStack(spacing: 6) {
                    Button("Settings…", action: request)
                    Button("Reopen", action: reopen)
                        .help("Quit and open Tapper again")
                }
                .transition(.opacity)
            } else {
                Button("Allow…", action: request)
                    .transition(.opacity)
            }
        }
        .padding(.vertical, 10)
        .animation(.spring(response: 0.35, dampingFraction: 1), value: granted)
        .animation(.easeOut(duration: 0.2), value: reopen != nil)
    }
}

private struct PageDots: View {
    let index: Int
    let count: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(i == index ? Color.accentColor : Color.secondary.opacity(0.3))
                    .frame(width: i == index ? 14 : 6, height: 6)
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 1), value: index)
        .accessibilityHidden(true)
    }
}

/// "Tap the right palm rest": one real tap before anything else, so the
/// first thing a new user does with Tapper is succeed. Works before
/// calibration, with the built-in rules. No shortcut runs meanwhile.
private struct FirstTapPage: View {
    @ObservedObject var model: AppModel
    @Binding var done: Bool
    @State private var side: TapSide?
    @State private var ripple: CGFloat = 1
    @State private var rippleOpacity = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle().strokeBorder(Color.accentColor.opacity(0.18), lineWidth: 3).frame(width: 120, height: 120)
                Circle().strokeBorder(Color.accentColor.opacity(0.4), lineWidth: 3).frame(width: 76, height: 76)
                Circle()
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .frame(width: 76, height: 76)
                    .scaleEffect(ripple)
                    .opacity(rippleOpacity)
                Circle()
                    .fill(done ? Color.green : Color.accentColor)
                    .frame(width: 34, height: 34)
                    .overlay(
                        Image(systemName: "checkmark")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .opacity(done ? 1 : 0)
                    )
                    .scaleEffect(done ? 1.15 : 1)
            }
            .frame(height: 130)
            .accessibilityHidden(true)

            VStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 24, weight: .bold))
                    .tracking(-0.3)
                    .contentTransition(.opacity)
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .onAppear { model.beginPractice() }
        .onDisappear { model.endPractice() }
        .onChange(of: model.tapPulse) {
            side = model.tapSide
            if !reduceMotion {
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { ripple = 1; rippleOpacity = 1 }
                withAnimation(.easeOut(duration: 0.6)) { ripple = 2.2; rippleOpacity = 0 }
            }
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.4, dampingFraction: 0.75)) { done = true }
        }
    }

    private var title: String {
        guard let side else { return model.sensorProblem == nil ? "Tap the Right Palm Rest" : "Motion Sensor Unavailable" }
        return side == .right ? "That’s a Tap" : "That’s a Tap, on the Left"
    }

    private var detail: String {
        if let problem = model.sensorProblem, side == nil { return problem }
        guard let side else {
            return "With your hands on the keyboard, drop your right thumb onto the flat space right of the trackpad. A light tap is enough."
        }
        return side == .right
            ? "Tapper felt it on the right. Try the left too, or a quick double tap. Calibrating next makes it even more reliable."
            : "Tapper felt it on the left. Try the right too. Calibrating next makes it even more reliable."
    }
}
