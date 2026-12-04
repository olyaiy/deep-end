import AppKit
import CryptoKit

/// Keeps Deep End up to date from the GitHub repo's releases.
///
/// Every few hours it asks GitHub for the latest release. A newer one is
/// downloaded, its signature checked against the public key in Info.plist
/// (release.sh signs each zip with the matching private key, so only a build
/// you published can install itself), and swapped in over this copy. Then the
/// app restarts into it the same way build.sh does (see Relaunch), so a running
/// session carries on. Automatic installs wait until no session is running.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    enum Status: Equatable {
        case idle
        case checking
        case upToDate
        case downloading(String)
        /// Downloaded and checked; installs once the session ends.
        case waitingForSession(String)
        case installing(String)
        case failed(String)
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var lastChecked = UserDefaults.standard.object(forKey: lastCheckedKey) as? Date

    nonisolated static let repository = "olyaiy/deep-end"
    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// Updates need the signing key and a real app bundle to replace (not
    /// `swift run` or the binary in .build).
    static var canUpdate: Bool { publicKey != nil && Bundle.main.bundlePath.hasSuffix(".app") }

    var isBusy: Bool {
        switch status {
        case .checking, .downloading, .installing: true
        default: false
        }
    }

    private static let lastCheckedKey = "updateLastChecked"
    private static let checkInterval: TimeInterval = 6 * 60 * 60
    private var pending: Staged?
    private var timer: Timer?

    private struct Staged {
        let version: String
        /// Holds "Deep End.app" and "Deep Work Focus.app", unpacked and verified.
        let folder: URL
    }

    private nonisolated static var publicKey: Curve25519.Signing.PublicKey? {
        guard let text = Bundle.main.object(forInfoDictionaryKey: "DEUpdatePublicKey") as? String,
              let raw = Data(base64Encoded: text) else { return nil }
        return try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
    }

    /// GitHub's latest release, or another feed with the same shape for testing
    /// (`defaults write com.olyaiy.DeepWorkTimer updateFeedURL http://…`).
    private nonisolated static var feedURL: URL {
        if let custom = UserDefaults.standard.string(forKey: "updateFeedURL"), let url = URL(string: custom) { return url }
        return URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    }

    func start() {
        guard Self.canUpdate, timer == nil else { return }
        // Not right at launch: let the app settle (and an update's restart finish) first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.tick() }
        // Often enough to install soon after a session ends; it only asks GitHub every few hours.
        timer = Timer.scheduledTimer(withTimeInterval: 5 * 60, repeats: true) { _ in
            MainActor.assumeIsolated { Updater.shared.tick() }
        }
    }

    private func tick() {
        guard Prefs.autoUpdate, !isBusy else { return }
        if pending != nil { return installIfIdle() }
        if let lastChecked, Date().timeIntervalSince(lastChecked) < Self.checkInterval { return }
        Task { await check() }
    }

    /// Asks GitHub for a newer release and, if there is one, downloads and
    /// installs it. Checking by hand installs right away, even mid-session.
    func check(byHand: Bool = false) async {
        guard Self.canUpdate, !isBusy else { return }
        if pending != nil { return installIfIdle(byHand: byHand) }
        status = .checking
        do {
            guard let release = try await Self.latestRelease() else {
                status = .upToDate  // No releases published yet.
                markChecked()
                return
            }
            markChecked()
            let version = release.version
            guard Self.isVersion(version, newerThan: Self.currentVersion) else {
                status = .upToDate
                return
            }
            guard let zip = release.assets.first(where: { $0.name.hasSuffix(".zip") }),
                  let signature = release.assets.first(where: { $0.name == zip.name + ".sig" }) else {
                throw UpdateError("Version \(version) has no download yet.")
            }
            status = .downloading(version)
            let folder = try await Self.stage(zip: zip.url, signature: signature.url, version: version)
            pending = Staged(version: version, folder: folder)
            installIfIdle(byHand: byHand)
        } catch {
            status = .failed((error as? UpdateError)?.message ?? error.localizedDescription)
        }
    }

    private func markChecked() {
        lastChecked = Date()
        UserDefaults.standard.set(lastChecked, forKey: Self.lastCheckedKey)
    }

    private func installIfIdle(byHand: Bool = false) {
        guard let pending else { return }
        if !byHand, let timer = TimerModel.live, timer.phase != .idle {
            status = .waitingForSession(pending.version)
            return
        }
        status = .installing(pending.version)
        do {
            try Self.install(from: pending.folder)
            Relaunch.now()
        } catch {
            self.pending = nil
            status = .failed((error as? UpdateError)?.message ?? error.localizedDescription)
        }
    }

    // MARK: GitHub

    private struct Release: Decodable {
        let tagName: String
        let assets: [Asset]
        var version: String { tagName.hasPrefix("v") ? String(tagName.dropFirst()) : tagName }

        struct Asset: Decodable {
            let name: String
            let url: URL
            enum CodingKeys: String, CodingKey {
                case name, url = "browser_download_url"
            }
        }

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name", assets
        }
    }

    private nonisolated static func latestRelease() async throws -> Release? {
        var request = URLRequest(url: feedURL, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { return nil }
        guard code == 200 else { throw UpdateError("GitHub didn't answer (error \(code)).") }
        return try JSONDecoder().decode(Release.self, from: data)
    }

    /// 0.10.0 is newer than 0.9.2; missing parts count as 0.
    nonisolated static func isVersion(_ a: String, newerThan b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }
        let y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    // MARK: Download and check

    private nonisolated static func stage(zip: URL, signature: URL, version: String) async throws -> URL {
        guard let key = publicKey else { throw UpdateError("This build can't verify updates.") }
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("DeepEndUpdate-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let (download, zipResponse) = try await URLSession.shared.download(from: zip)
        let zipData = try Data(contentsOf: download)
        try? fm.removeItem(at: download)
        let (sigData, sigResponse) = try await URLSession.shared.data(from: signature)
        guard (zipResponse as? HTTPURLResponse)?.statusCode == 200,
              (sigResponse as? HTTPURLResponse)?.statusCode == 200 else {
            throw UpdateError("The download failed.")
        }

        // Only a zip signed with the release key gets any further.
        let sigText = String(decoding: sigData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let sig = Data(base64Encoded: sigText), key.isValidSignature(sig, for: zipData) else {
            throw UpdateError("Version \(version) isn't signed by Deep End's release key, so it wasn't installed.")
        }

        let archive = dir.appendingPathComponent("update.zip")
        try zipData.write(to: archive)
        let unpacked = dir.appendingPathComponent("unpacked", isDirectory: true)
        try run("/usr/bin/ditto", ["-x", "-k", archive.path, unpacked.path])

        // The version inside must match the release, so an old signed zip can't
        // be passed off as a new one to downgrade the app.
        let app = unpacked.appendingPathComponent("Deep End.app")
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
              info?["CFBundleShortVersionString"] as? String == version else {
            throw UpdateError("Version \(version)'s download doesn't match its release.")
        }
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
        return unpacked
    }

    // MARK: Install

    /// Swaps the new app in over this one, and the Focus helper too if it
    /// changed. Replacing the helper costs its Full Disk Access grant, so an
    /// unchanged one is left alone (the same check as build.sh).
    private nonisolated static func install(from folder: URL) throws {
        let installed = URL(fileURLWithPath: Bundle.main.bundlePath)
        try replace(installed, with: folder.appendingPathComponent("Deep End.app"))

        let fm = FileManager.default
        let newHelper = folder.appendingPathComponent("Deep Work Focus.app")
        let helper = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Deep Work Focus.app")
        let buildID = "Contents/Resources/build-id"
        if fm.fileExists(atPath: newHelper.path),
           (try? String(contentsOf: newHelper.appendingPathComponent(buildID), encoding: .utf8))
            != (try? String(contentsOf: helper.appendingPathComponent(buildID), encoding: .utf8)) {
            try? fm.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
            try replace(helper, with: newHelper)
        }
        try? fm.removeItem(at: folder.deletingLastPathComponent())
    }

    /// Copies `new` next to `target`, then trades places, putting the old copy
    /// back if the move fails. A running copy carries on until it restarts.
    private nonisolated static func replace(_ target: URL, with new: URL) throws {
        let fm = FileManager.default
        let parent = target.deletingLastPathComponent()
        let incoming = parent.appendingPathComponent(".\(target.lastPathComponent).new")
        let outgoing = parent.appendingPathComponent(".\(target.lastPathComponent).old")
        try? fm.removeItem(at: incoming)
        try? fm.removeItem(at: outgoing)
        do {
            try run("/usr/bin/ditto", [new.path, incoming.path])
        } catch {
            throw UpdateError("Couldn't write to \(parent.path). Move Deep End somewhere you can change, like ~/Applications.")
        }
        // Downloaded by the app itself, so nothing should be quarantined; make sure.
        try? run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", incoming.path])

        let exists = fm.fileExists(atPath: target.path)
        if exists { try fm.moveItem(at: target, to: outgoing) }
        do {
            try fm.moveItem(at: incoming, to: target)
        } catch {
            if exists { try? fm.moveItem(at: outgoing, to: target) }
            throw error
        }
        try? fm.removeItem(at: outgoing)
    }

    private nonisolated static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw UpdateError("\(URL(fileURLWithPath: tool).lastPathComponent) failed: \(message.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }
}

struct UpdateError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}
