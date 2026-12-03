import AppKit
import Foundation
import Security
import SwiftUI

/// Keeps Tapper up to date from its GitHub releases.
///
/// Checking asks GitHub for the latest release (once a day when automatic
/// checks are on). Installing downloads the release's Tapper.zip, unpacks
/// it, and only accepts the new app if it is signed with the same
/// certificate as the running one (its designated requirement), so a
/// tampered download is refused. It then swaps the app in place and
/// relaunches.
///
/// "What's new" comes from the release notes: the section under a
/// "## What's new" heading if there is one, else the notes' first lines.
@MainActor
final class Updater: ObservableObject {
    static let repo = "devasenan134/tapper"
    static let assetName = "Tapper.zip"
    static let checkInterval: TimeInterval = 24 * 60 * 60

    struct Release: Equatable {
        var version: String
        var notes: [String]
        var downloadURL: URL
        var pageURL: URL
    }

    enum Status: Equatable {
        case idle
        case checking
        case upToDate
        case available(Release)
        case installing
        case failed(String)
    }

    @Published private(set) var status: Status = .idle
    @Published var showSheet = false
    /// After an update: the notes of the version now running, shown once.
    @Published var justUpdated: Release?

    @Published var autoCheck: Bool {
        didSet { defaults.set(autoCheck, forKey: "autoCheckUpdates"); schedule() }
    }
    @Published var autoInstall: Bool {
        didSet { defaults.set(autoInstall, forKey: "autoInstallUpdates") }
    }
    @Published private(set) var lastCheck: Date?

    /// Asks the app to bring its window forward (to show the sheet).
    var onPresent: () -> Void = {}

    private let defaults = UserDefaults.standard
    private var timer: Timer?

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    init() {
        autoCheck = defaults.object(forKey: "autoCheckUpdates") as? Bool ?? true
        autoInstall = defaults.bool(forKey: "autoInstallUpdates")
        lastCheck = defaults.object(forKey: "lastUpdateCheck") as? Date
    }

    /// Called once at launch.
    func start() {
        announceIfJustUpdated()
        schedule()
    }

    // MARK: Checking

    private func schedule() {
        timer?.invalidate()
        timer = nil
        guard autoCheck, canUpdate else { return }
        // Shortly after launch if a day has passed, then hourly to see if it's time.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.checkIfDue() }
        timer = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkIfDue() }
        }
    }

    private func checkIfDue() {
        guard autoCheck else { return }
        if let lastCheck, Date().timeIntervalSince(lastCheck) < Self.checkInterval { return }
        Task { await check(userInitiated: false) }
    }

    /// `userInitiated`: from the Check Now button, so always show the result.
    func check(userInitiated: Bool) async {
        if case .installing = status { return }
        status = .checking
        do {
            let release = try await Self.fetchLatest()
            lastCheck = Date()
            defaults.set(lastCheck, forKey: "lastUpdateCheck")
            guard let release, Self.isNewer(release.version, than: Self.currentVersion) else {
                status = .upToDate
                return
            }
            status = .available(release)
            if autoInstall, !userInitiated, canUpdate {
                await install(release)
            } else {
                showSheet = true
                onPresent()
            }
        } catch {
            status = userInitiated ? .failed("Couldn't reach GitHub. Check your connection and try again.") : .idle
        }
    }

    private static func fetchLatest() async throws -> Release? {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Tapper-Updater", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 404 { return nil }
        guard http.statusCode == 200 else { throw URLError(.badServerResponse) }

        struct API: Decodable {
            struct Asset: Decodable { let name: String; let browser_download_url: URL }
            let tag_name: String
            let body: String?
            let html_url: URL
            let draft: Bool
            let prerelease: Bool
            let assets: [Asset]
        }
        let api = try JSONDecoder().decode(API.self, from: data)
        guard !api.draft, !api.prerelease,
              let asset = api.assets.first(where: { $0.name == assetName }) else { return nil }
        let version = api.tag_name.hasPrefix("v") ? String(api.tag_name.dropFirst()) : api.tag_name
        return Release(version: version, notes: whatsNew(api.body ?? ""), downloadURL: asset.browser_download_url, pageURL: api.html_url)
    }

    /// The bullet points under "## What's new", or the first few lines.
    static func whatsNew(_ body: String) -> [String] {
        let lines = body.components(separatedBy: .newlines)
        var section: [String] = []
        var inside = false
        for line in lines {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("#") {
                if inside { break }
                inside = t.lowercased().contains("what's new") || t.lowercased().contains("what’s new")
                continue
            }
            if inside, !t.isEmpty { section.append(t) }
        }
        let source = section.isEmpty ? Array(lines.prefix { !$0.hasPrefix("#") }) : section
        return source
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { $0.hasPrefix("- ") || $0.hasPrefix("* ") ? String($0.dropFirst(2)) : $0 }
            .prefix(8)
            .map { $0 }
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }
        let y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    // MARK: Installing

    /// Updating replaces the app where it is, so it must be a real, writable
    /// copy (not run from the zip, or from macOS's read-only translocation).
    var canUpdate: Bool {
        let path = Bundle.main.bundlePath
        return path.hasSuffix(".app") && !path.contains("/AppTranslocation/")
            && FileManager.default.isWritableFile(atPath: (path as NSString).deletingLastPathComponent)
    }

    var cannotUpdateReason: String? {
        guard !canUpdate else { return nil }
        return Bundle.main.bundlePath.hasSuffix(".app")
            ? "Move Tapper to the Applications folder to install updates."
            : "Updates install when Tapper runs as an app."
    }

    func install(_ release: Release) async {
        guard canUpdate else { status = .failed(cannotUpdateReason ?? "Can't update here."); return }
        status = .installing
        do {
            let newApp = try await Self.download(release)
            try Self.verify(newApp)
            let target = Bundle.main.bundleURL
            _ = try FileManager.default.replaceItemAt(target, withItemAt: newApp)
            defaults.set(release.version, forKey: "pendingWhatsNewVersion")
            defaults.set(release.notes, forKey: "pendingWhatsNewNotes")
            Self.relaunch(target)
        } catch let e as UpdateError {
            status = .failed(e.message)
        } catch {
            status = .failed("The update couldn't be installed. Try again later, or download it from GitHub.")
        }
    }

    struct UpdateError: Error { let message: String }

    private static func download(_ release: Release) async throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("TapperUpdate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var request = URLRequest(url: release.downloadURL)
        request.setValue("Tapper-Updater", forHTTPHeaderField: "User-Agent")
        let (file, response) = try await URLSession.shared.download(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError(message: "The download failed. Try again later.") }
        let zip = dir.appendingPathComponent("Tapper.zip")
        try FileManager.default.moveItem(at: file, to: zip)

        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", zip.path, dir.path]
        try unzip.run()
        unzip.waitUntilExit()
        let app = dir.appendingPathComponent("Tapper.app")
        guard unzip.terminationStatus == 0, FileManager.default.fileExists(atPath: app.path) else {
            throw UpdateError(message: "The download was damaged. Try again later.")
        }
        return app
    }

    /// The new app must be the same app (bundle id) and signed by the same
    /// certificate as the one running now.
    private static func verify(_ app: URL) throws {
        let refused = UpdateError(message: "The update wasn't signed by Tapper's developer, so it wasn't installed.")
        guard Bundle(url: app)?.bundleIdentifier == Bundle.main.bundleIdentifier else { throw refused }

        var me: SecCode?
        var myStatic: SecStaticCode?
        var requirement: SecRequirement?
        var newCode: SecStaticCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &myStatic) == errSecSuccess, let myStatic,
              SecCodeCopyDesignatedRequirement(myStatic, [], &requirement) == errSecSuccess,
              let requirement,
              SecStaticCodeCreateWithPath(app as CFURL, [], &newCode) == errSecSuccess, let newCode else { throw refused }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        guard SecStaticCodeCheckValidity(newCode, flags, requirement) == errSecSuccess else { throw refused }
    }

    /// Waits for this process to quit, then opens the new copy.
    private static func relaunch(_ app: URL) {
        let pid = ProcessInfo.processInfo.processIdentifier
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"", app.path]
        try? p.run()
        NSApp.terminate(nil)
    }

    /// First launch after an update: show what's new, once.
    private func announceIfJustUpdated() {
        guard let version = defaults.string(forKey: "pendingWhatsNewVersion") else { return }
        defaults.removeObject(forKey: "pendingWhatsNewVersion")
        let notes = defaults.stringArray(forKey: "pendingWhatsNewNotes") ?? []
        defaults.removeObject(forKey: "pendingWhatsNewNotes")
        guard version == Self.currentVersion, !notes.isEmpty else { return }
        justUpdated = Release(version: version, notes: notes,
                              downloadURL: URL(string: "https://github.com/\(Self.repo)/releases/latest")!,
                              pageURL: URL(string: "https://github.com/\(Self.repo)/releases/tag/v\(version)")!)
        showSheet = true
        DispatchQueue.main.async { self.onPresent() }
    }
}

// MARK: - Views

/// "Tapper 0.3.0 is available" with what's new, or "Updated to 0.3.0".
struct UpdateSheet: View {
    @ObservedObject var updater: Updater
    @Environment(\.dismiss) private var dismiss

    private var release: Updater.Release? {
        if let r = updater.justUpdated { return r }
        if case .available(let r) = updater.status { return r }
        return nil
    }
    private var installed: Bool { updater.justUpdated != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text(installed ? "Tapper is up to date" : "A new version of Tapper is available")
                        .font(.system(size: 17, weight: .bold))
                        .tracking(-0.2)
                    Text(installed
                         ? "You're now on version \(release?.version ?? "")."
                         : "Version \(release?.version ?? "") is ready. You have \(Updater.currentVersion).")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }

            if let notes = release?.notes, !notes.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("What's New")
                        .font(.system(size: 13, weight: .semibold))
                    ForEach(Array(notes.enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Circle().fill(Color.accentColor).frame(width: 5, height: 5)
                                .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 1 }
                            Text(LocalizedStringKey(line))
                                .font(.system(size: 12))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
            }

            if case .failed(let message) = updater.status {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
            }
            if !installed, let reason = updater.cannotUpdateReason {
                Text(reason).font(.system(size: 12)).foregroundStyle(.secondary)
            }

            HStack {
                if let release {
                    Link("Release Notes", destination: release.pageURL).font(.system(size: 12))
                }
                Spacer()
                if installed {
                    Button("Done") { close() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Later") { close() }
                    Button {
                        if let release { Task { await updater.install(release) } }
                    } label: {
                        if updater.status == .installing {
                            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Installing…") }
                        } else {
                            Text("Install and Relaunch")
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(updater.status == .installing || !updater.canUpdate)
                }
            }
        }
        .padding(22)
        .frame(width: 440)
    }

    private func close() {
        updater.justUpdated = nil
        updater.showSheet = false
        dismiss()
    }
}

/// The Updates section of General.
struct UpdatesSection: View {
    @ObservedObject var updater: Updater

    var body: some View {
        Section {
            Toggle("Check for updates automatically", isOn: $updater.autoCheck)
            Toggle("Install updates automatically", isOn: $updater.autoInstall)
                .disabled(!updater.autoCheck)
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tapper \(Updater.currentVersion)")
                    Text(statusText)
                        .font(.system(size: 11))
                        .foregroundStyle(statusIsProblem ? Color.orange : .secondary)
                }
                Spacer()
                if case .available = updater.status {
                    Button("What's New…") { updater.showSheet = true }
                }
                Button("Check Now") { Task { await updater.check(userInitiated: true) } }
                    .disabled(updater.status == .checking || updater.status == .installing)
            }
        } header: {
            Text("Updates")
        } footer: {
            Text("Tapper checks its page on GitHub once a day. Updates are only installed if they're signed by Tapper's developer.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var statusIsProblem: Bool {
        if case .failed = updater.status { return true }
        return false
    }

    private var statusText: String {
        switch updater.status {
        case .checking: return "Checking…"
        case .upToDate: return "Up to date"
        case .available(let r): return "Version \(r.version) is available"
        case .installing: return "Installing…"
        case .failed(let m): return m
        case .idle:
            if let reason = updater.cannotUpdateReason { return reason }
            guard let d = updater.lastCheck else { return "Not checked yet" }
            return "Last checked \(d.formatted(.relative(presentation: .named)))"
        }
    }
}
