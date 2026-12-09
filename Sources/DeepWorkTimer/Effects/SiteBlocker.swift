import AppKit
import Observation

struct BlockCategory: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var symbol: String
    var domains: [String]
    var isCustom = false
}

/// What to block. Built-in categories live in code; everything else is saved.
struct BlockSettings: Codable {
    var enabled = true
    var enabledCategories: Set<String> = ["social", "video"]
    var excludedDomains: Set<String> = []  // sites switched off inside an otherwise-enabled category
    var customSites: [String] = []
    var customCategories: [BlockCategory] = []
}

extension BlockCategory {
    static let builtIn: [BlockCategory] = [
        .init(id: "social", name: "Social", symbol: "bubble.left.and.bubble.right.fill",
              domains: ["x.com", "twitter.com", "instagram.com", "facebook.com", "tiktok.com", "reddit.com",
                        "threads.net", "bsky.app", "linkedin.com", "snapchat.com"]),
        .init(id: "video", name: "Video", symbol: "play.rectangle.fill",
              domains: ["youtube.com", "netflix.com", "twitch.tv", "primevideo.com", "disneyplus.com", "hulu.com", "max.com"]),
        .init(id: "news", name: "News", symbol: "newspaper.fill",
              domains: ["news.ycombinator.com", "cnn.com", "nytimes.com", "bbc.com", "theguardian.com",
                        "washingtonpost.com", "foxnews.com", "theverge.com", "techcrunch.com", "cbc.ca"]),
        .init(id: "shopping", name: "Shopping", symbol: "bag.fill",
              domains: ["amazon.com", "amazon.ca", "ebay.com", "etsy.com", "aliexpress.com", "temu.com", "walmart.com", "bestbuy.com"]),
        .init(id: "games", name: "Games", symbol: "gamecontroller.fill",
              domains: ["store.steampowered.com", "steamcommunity.com", "roblox.com", "epicgames.com", "chess.com", "lichess.org"]),
        .init(id: "sports", name: "Sports", symbol: "sportscourt.fill",
              domains: ["espn.com", "theathletic.com", "nba.com", "nhl.com", "sportsnet.ca", "tsn.ca"]),
        .init(id: "chat", name: "Chat", symbol: "message.fill",
              domains: ["discord.com", "web.whatsapp.com", "messenger.com", "web.telegram.org"]),
        // Web mail only: /etc/hosts can't touch the Mail app, and blocking icloud.com would break iCloud.
        .init(id: "mail", name: "Mail", symbol: "envelope.fill",
              domains: ["mail.google.com", "outlook.live.com", "outlook.office.com", "outlook.office365.com",
                        "mail.yahoo.com", "mail.proton.me", "app.fastmail.com", "app.hey.com"]),
    ]
}

/// Blocks sites during sessions via a marked section of /etc/hosts. That needs root, so a tiny helper is installed
/// once (admin password prompt) and a sudoers rule lets this user run just that helper.
@MainActor @Observable
final class SiteBlocker {
    static let shared = SiteBlocker()
    var settings: BlockSettings {
        didSet {
            if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: Self.settingsKey) }
            if isBlocking { apply() }
        }
    }
    private(set) var helperInstalled = false
    /// Installed by an earlier build; it still blocks, but needs the password once more to take the current script.
    private(set) var helperOutdated = false
    private(set) var lastError: String?
    nonisolated static let helperPath = "/usr/local/libexec/deepwork-block"
    private static let settingsKey = "block.settings", activeKey = "block.active", appliedKey = "block.applied"
    private var isBlocking: Bool { UserDefaults.standard.bool(forKey: Self.activeKey) }
    private init() {
        settings = UserDefaults.standard.data(forKey: Self.settingsKey).flatMap { try? JSONDecoder().decode(BlockSettings.self, from: $0) } ?? BlockSettings()
        refreshHelperStatus()
    }

    // MARK: Derived
    var allCategories: [BlockCategory] { BlockCategory.builtIn + settings.customCategories }
    func isOn(_ category: BlockCategory) -> Bool { settings.enabledCategories.contains(category.id) }
    func activeCount(in category: BlockCategory) -> Int { category.domains.filter { !settings.excludedDomains.contains($0) }.count }
    /// Every site that will be blocked, as typed (without www./m. variants).
    var blockedSites: [String] {
        guard settings.enabled else { return [] }
        var seen = Set<String>()
        let fromCategories = allCategories.filter(isOn).flatMap(\.domains).filter { !settings.excludedDomains.contains($0) }
        return (fromCategories + settings.customSites).filter { seen.insert($0).inserted }
    }
    /// Blocking will actually happen in a session: something's chosen and the helper is set up.
    var isLive: Bool { settings.enabled && helperInstalled && !blockedSites.isEmpty }
    /// With "Lock blocked sites" on, nothing can be unblocked until the running session ends.
    var isLocked: Bool { Pref.lockBlocklist.bool && TimerModel.live?.phase == .work }

    // MARK: Editing
    func toggle(_ category: BlockCategory) { settings.enabledCategories.formSymmetricDifference([category.id]) }
    func toggle(domain: String) { settings.excludedDomains.formSymmetricDifference([domain]) }
    /// Adds a site to your list (or to a custom category). Returns false if it isn't a valid domain.
    @discardableResult
    func add(site raw: String, to categoryID: String? = nil) -> Bool {
        guard let domain = Self.normalize(raw) else { return false }
        if let categoryID, let i = settings.customCategories.firstIndex(where: { $0.id == categoryID }) {
            if !settings.customCategories[i].domains.contains(domain) { settings.customCategories[i].domains.append(domain) }
        } else if !settings.customSites.contains(domain) { settings.customSites.append(domain) }
        return true
    }

    func remove(site: String, from categoryID: String? = nil) {
        if let categoryID, let i = settings.customCategories.firstIndex(where: { $0.id == categoryID }) {
            settings.customCategories[i].domains.removeAll { $0 == site }
        } else { settings.customSites.removeAll { $0 == site } }
    }
    @discardableResult
    func addCategory(named name: String) -> BlockCategory? {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        let category = BlockCategory(id: "custom-" + UUID().uuidString, name: name, symbol: "folder.fill", domains: [], isCustom: true)
        settings.customCategories.append(category)
        settings.enabledCategories.insert(category.id)
        return category
    }

    func deleteCategory(_ category: BlockCategory) {
        settings.customCategories.removeAll { $0.id == category.id }
        settings.enabledCategories.remove(category.id)
    }
    /// "https://www.Reddit.com/r/foo" → "reddit.com". Nil if it doesn't look like a domain.
    nonisolated static func normalize(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let url = URL(string: s.contains("://") ? s : "https://" + s), let host = url.host() { s = host }
        if s.hasPrefix("www.") { s.removeFirst(4) }
        let label = "[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?"
        guard s.count <= 253, s.range(of: "^\(label)(\\.\(label))+$", options: .regularExpression) != nil else { return nil }
        return s
    }

    // MARK: Enforcement
    func apply() {
        UserDefaults.standard.set(true, forKey: Self.activeKey)
        let sites = blockedSites
        guard helperInstalled else { return }
        // Cover the common variants a browser might hit.
        let hosts = sites.flatMap { d in d.split(separator: ".").count > 2 ? [d] : [d, "www." + d, "m." + d, "mobile." + d] }
        // Only a newly blocked site needs the browser's connections dropped, not an unblock or the same list again.
        let added = !Set(hosts).isSubset(of: UserDefaults.standard.stringArray(forKey: Self.appliedKey) ?? [])
        UserDefaults.standard.set(hosts, forKey: Self.appliedKey)
        runHelper(sites.isEmpty ? "clear" : "apply", input: hosts.joined(separator: "\n"), dropConnections: added)
    }

    func clear() {
        let wasActive = isBlocking
        UserDefaults.standard.set(false, forKey: Self.activeKey)
        UserDefaults.standard.removeObject(forKey: Self.appliedKey)
        if wasActive && helperInstalled { runHelper("clear", input: "") }
    }
    private func runHelper(_ command: String, input: String, dropConnections: Bool = false) {
        Task {
            do {
                try await Shell.run("/usr/bin/sudo", ["-n", Self.helperPath, command], input: input)
                lastError = nil
                if dropConnections { dropBrowserConnections() }
            } catch {
                NSLog("Deep End blocker %@ failed: %@", command, String(describing: error))
                lastError = "Couldn't update blocked sites."
            }
        }
    }

    /// A browser keeps using a connection it already has, whatever /etc/hosts says, so a site that's open would stay
    /// open. Ending a Chromium browser's network process drops them all, and the browser starts it again at once.
    private func dropBrowserConnections() {
        let browsers = Set(NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://example.com")!).map(\.path))
        for path in Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleURL?.path)) where browsers.contains(path) {
            Shell.spawn("/usr/bin/pkill", ["-f", NSRegularExpression.escapedPattern(for: path) + "/.*network\\.mojom\\.NetworkService"])
        }
    }

    // MARK: One-time setup
    func refreshHelperStatus() {
        helperInstalled = FileManager.default.isExecutableFile(atPath: Self.helperPath)
            && FileManager.default.fileExists(atPath: "/etc/sudoers.d/deepworktimer")
        helperOutdated = helperInstalled && (try? String(contentsOfFile: Self.helperPath, encoding: .utf8))?.contains("255.255.255.255 %s") != true
    }
    /// Installs the helper and sudoers rule; osascript shows the standard admin password prompt.
    func installHelper() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DeepWorkTimer", isDirectory: true)
        let helper = dir.appendingPathComponent("deepwork-block"), installer = dir.appendingPathComponent("install-blocker.sh")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Self.helperScript.write(to: helper, atomically: true, encoding: .utf8)
            try Self.installScript(user: NSUserName(), helper: helper.path).write(to: installer, atomically: true, encoding: .utf8)
        } catch {
            lastError = "Couldn't prepare the installer."
            return
        }
        let source = "do shell script \"/bin/sh \" & quoted form of \"\(installer.path)\" with administrator privileges"
        Task {
            var failed = false
            do { try await Shell.run("/usr/bin/osascript", ["-e", source]) } catch let error as Shell.Failure {
                failed = !error.output.contains("-128")  // -128: cancelled
                if failed { NSLog("Deep End blocker install failed: %@", error.output) }
            } catch { failed = true }
            refreshHelperStatus()
            if failed {
                lastError = "Setup failed."
            } else if helperInstalled {
                lastError = nil
                if isBlocking { apply() }
            }
        }
    }

    private static func installScript(user: String, helper: String) -> String {
        """
        #!/bin/sh
        set -e
        mkdir -p /usr/local/libexec
        install -o root -g wheel -m 755 '\(helper)' \(helperPath)
        rule=$(mktemp /tmp/deepworktimer-sudoers.XXXXXX)
        printf '%s ALL=(root) NOPASSWD: %s\\n' '\(user)' '\(helperPath)' > "$rule"
        # Never install a sudoers file that doesn't parse.
        visudo -cf "$rule"
        install -o root -g wheel -m 440 "$rule" /etc/sudoers.d/deepworktimer
        rm -f "$rule"
        """
    }
    /// Runs as root. Only writes block lines between its own markers, only for valid domain names.
    /// 255.255.255.255 fails at once and nothing can listen on it. 0.0.0.0 and :: reach this Mac, so a local dev proxy
    /// could answer for a blocked site with a valid certificate, and browsers kept that connection after unblocking.
    private static let helperScript = #"""
    #!/bin/bash
    # Deep Work Timer site blocker: deepwork-block apply|clear (domains on stdin for apply)
    set -euo pipefail
    HOSTS=/etc/hosts
    BEGIN="# >>> Deep Work Timer"
    END="# <<< Deep Work Timer"
    tmp=$(mktemp /tmp/deepwork-hosts.XXXXXX)
    trap 'rm -f "$tmp"' EXIT
    awk -v b="$BEGIN" -v e="$END" '$0==b{skip=1;next} $0==e{skip=0;next} !skip' "$HOSTS" > "$tmp"
    case "${1:-}" in
      apply)
        echo "$BEGIN" >> "$tmp"
        count=0
        while IFS= read -r d || [ -n "$d" ]; do
          d=$(printf '%s' "$d" | tr 'A-Z' 'a-z')
          [ ${#d} -le 253 ] || continue
          [[ "$d" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]] || continue
          printf '255.255.255.255 %s\n::ffff:255.255.255.255 %s\n' "$d" "$d" >> "$tmp"
          count=$((count + 1))
          [ $count -lt 5000 ] || break
        done
        echo "$END" >> "$tmp"
        ;;
      clear) ;;
      *) echo "usage: deepwork-block apply|clear" >&2; exit 2 ;;
    esac
    cat "$tmp" > "$HOSTS"
    dscacheutil -flushcache
    killall -HUP mDNSResponder 2>/dev/null || true
    """#
}
