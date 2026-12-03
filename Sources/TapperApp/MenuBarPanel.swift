import AppKit
import SwiftUI
import TapperCore

/// What the menu-bar panel's buttons do (set by the app delegate).
struct PanelActions {
    var openApp: () -> Void
    var openSettings: () -> Void
    var calibrate: () -> Void
    var quit: () -> Void
}

/// The small panel under the menu-bar icon: on/off, the surface, the last
/// tap, and the important buttons.
struct MenuBarPanel: View {
    @ObservedObject var model: AppModel
    let actions: PanelActions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header: name, state, master switch
            HStack(spacing: 10) {
                Image(systemName: model.enabled ? "hand.tap.fill" : "hand.raised.slash")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(model.enabled ? Color.accentColor : .secondary)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.primary.opacity(0.07)))
                    .contentTransition(.symbolEffect(.replace))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Tapper").font(.system(size: 13, weight: .semibold))
                    Text(status).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Toggle("Respond to taps", isOn: $model.enabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 10)

            // Last tap
            HStack {
                LastTapCaption(model: model)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 12)

            Divider().padding(.horizontal, 8)

            // Surface
            VStack(spacing: 2) {
                Menu {
                    Picker("Surface", selection: Binding(
                        get: { model.activeProfile ?? "" },
                        set: { model.useProfile(named: $0.isEmpty ? nil : $0) })) {
                        Text("Not Calibrated").tag("")
                        ForEach(model.profiles, id: \.name) { p in Text(p.name).tag(p.name) }
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Button("Calibrate New Surface…", action: actions.calibrate)
                } label: {
                    PanelRowLabel(symbol: "square.stack.3d.up", title: "Surface", trailing: model.activeProfile ?? "Not Calibrated")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .buttonStyle(PanelRowStyle())

                HStack(spacing: 10) {
                    Image(systemName: "text.bubble").font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 18)
                    Text("Show Pop-up").font(.system(size: 13))
                    Spacer()
                    Toggle("Show Pop-up", isOn: $model.showHUD).toggleStyle(.switch).labelsHidden().controlSize(.mini)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)

                if model.anyBindingNeedsAccessibility && !model.hasAccessibility {
                    Button { model.requestAccessibility() } label: {
                        PanelRowLabel(symbol: "exclamationmark.triangle.fill", title: "Allow Accessibility…", tint: .orange)
                    }
                    .buttonStyle(PanelRowStyle())
                }
            }
            .padding(6)

            Divider().padding(.horizontal, 8)

            VStack(spacing: 2) {
                Button(action: actions.openApp) { PanelRowLabel(symbol: "macwindow", title: "Open Tapper") }
                Button(action: actions.calibrate) { PanelRowLabel(symbol: "scope", title: "Calibrate…") }
                Button(action: actions.openSettings) { PanelRowLabel(symbol: "gearshape", title: "Settings…", shortcut: "⌘,") }
            }
            .buttonStyle(PanelRowStyle())
            .padding(6)

            Divider().padding(.horizontal, 8)

            Button(action: actions.quit) { PanelRowLabel(symbol: "power", title: "Quit Tapper", shortcut: "⌘Q") }
                .buttonStyle(PanelRowStyle())
                .padding(6)
        }
        .frame(width: 300)
        .onAppear { model.reloadProfiles(); model.refreshPermissions() }
    }

    private var status: String {
        if model.sensorProblem != nil { return "Motion sensor unavailable" }
        if !model.enabled { return "Paused" }
        let n = model.boundCount
        let surface = model.activeProfile.map { "Calibrated for \($0)" } ?? "Not calibrated"
        return "\(surface) · \(n == 0 ? "no shortcuts yet" : n == 1 ? "1 shortcut" : "\(n) shortcuts")"
    }
}

struct PanelRowLabel: View {
    let symbol: String
    let title: String
    var trailing: String? = nil
    var shortcut: String? = nil
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundStyle(tint)
                .frame(width: 18)
            Text(title).font(.system(size: 13))
            Spacer()
            if let trailing {
                Text(trailing).font(.system(size: 12)).foregroundStyle(.secondary)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
            }
            if let shortcut {
                Text(shortcut).font(.system(size: 12)).foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
    }
}

/// Menu-like rows: highlight on hover, darker the instant they're pressed.
struct PanelRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration)
    }

    private struct Row: View {
        let configuration: ButtonStyleConfiguration
        @State private var hover = false

        var body: some View {
            configuration.label
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(configuration.isPressed ? 0.14 : hover ? 0.07 : 0))
                )
                .onHover { hover = $0 }
                .animation(.easeOut(duration: 0.1), value: hover)
        }
    }
}
