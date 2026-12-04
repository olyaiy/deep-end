import AppKit
import SwiftUI

/// Site logos for the blocked-sites stack and the picker's chips.
///
/// Every built-in site ships with its logo (Resources/SiteIcons), so those are
/// always there, even offline or while the site is blocked. Sites you add are
/// fetched once from a favicon service (which still answers while the site is
/// blocked in /etc/hosts) and kept on disk.
final class SiteIconStore: ObservableObject {
    static let shared = SiteIconStore()

    @Published private(set) var fetched: [String: NSImage] = [:]
    private var bundled: [String: NSImage] = [:]
    private var missingFromBundle = Set<String>()
    private var loading = Set<String>()

    private let cacheFolder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Deep End/SiteIcons", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// The app bundle's copy, or the repo's when running a dev build (`swift run`, snapshots).
    private let bundleFolders: [URL] = {
        var folders: [URL] = []
        if let res = Bundle.main.resourceURL { folders.append(res.appendingPathComponent("SiteIcons")) }
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        folders.append(repo.appendingPathComponent("Resources/SiteIcons"))
        return folders
    }()

    /// Sites that share a logo: only the first is shown in the stack.
    private static let sameLogo: [String: String] = [
        "twitter.com": "x.com",
        "amazon.ca": "amazon.com",
        "steamcommunity.com": "store.steampowered.com",
    ]

    /// Up to `limit` sites with different logos, in order.
    static func distinct(_ domains: [String], limit: Int) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for domain in domains {
            let key = sameLogo[domain] ?? domain
            guard seen.insert(key).inserted else { continue }
            out.append(domain)
            if out.count == limit { break }
        }
        return out
    }

    func icon(for raw: String) -> NSImage? {
        let domain = raw.lowercased().replacingOccurrences(of: "www.", with: "")
        if let image = bundledIcon(domain) { return image }
        if let image = fetched[domain] { return image }
        load(domain)
        return nil
    }

    /// m.youtube.com and music.youtube.com borrow youtube.com's logo.
    private func bundledIcon(_ domain: String) -> NSImage? {
        var candidate = domain
        while true {
            if let image = bundled[candidate] { return image }
            if !missingFromBundle.contains(candidate) {
                for folder in bundleFolders {
                    if let image = NSImage(contentsOf: folder.appendingPathComponent(candidate + ".png")) {
                        bundled[candidate] = image
                        return image
                    }
                }
                missingFromBundle.insert(candidate)
            }
            let labels = candidate.split(separator: ".")
            guard labels.count > 2 else { return nil }
            candidate = labels.dropFirst().joined(separator: ".")
        }
    }

    private func load(_ domain: String) {
        guard !loading.contains(domain), !domain.isEmpty else { return }
        loading.insert(domain)
        let file = cacheFolder.appendingPathComponent(domain + ".png")
        if let image = NSImage(contentsOf: file) {
            // Not inside the view update that asked for it.
            DispatchQueue.main.async { self.fetched[domain] = image }
            return
        }
        let sources = [
            "https://www.google.com/s2/favicons?domain=\(domain)&sz=128",
            "https://icons.duckduckgo.com/ip3/\(domain).ico",
        ].compactMap(URL.init(string:))
        fetch(sources, domain: domain, file: file)
    }

    /// Tries each source in turn; a 16px result (usually a generic globe) doesn't count.
    private func fetch(_ sources: [URL], domain: String, file: URL) {
        guard let url = sources.first else { return }
        URLSession.shared.dataTask(with: url) { [weak self] data, response, _ in
            guard let self else { return }
            if let data, (response as? HTTPURLResponse)?.statusCode == 200,
               let rep = NSBitmapImageRep(data: data) ?? NSImage(data: data).flatMap({ $0.tiffRepresentation }).flatMap(NSBitmapImageRep.init(data:)),
               rep.pixelsWide >= 24, let png = rep.representation(using: .png, properties: [:]),
               let image = NSImage(data: png) {
                try? png.write(to: file)
                DispatchQueue.main.async { self.fetched[domain] = image }
            } else {
                self.fetch(Array(sources.dropFirst()), domain: domain, file: file)
            }
        }.resume()
    }
}

/// A site's logo as a small rounded square, or its first letter until it loads.
struct SiteIcon: View {
    let domain: String
    var size: CGFloat = 16
    @ObservedObject private var store = SiteIconStore.shared

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
        Group {
            if let image = store.icon(for: domain) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .background(Color.white)
            } else {
                Color(white: 0.55)
                    .overlay(
                        Text(domain.prefix(1).uppercased())
                            .font(.system(size: size * 0.55, weight: .bold))
                            .foregroundStyle(.white)
                    )
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .accessibilityHidden(true)
    }
}

/// Overlapping site logos. They fan out while `spread` is on (on hover).
struct SiteIconStack: View {
    let domains: [String]
    var size: CGFloat = 16
    var spread = false

    var body: some View {
        HStack(spacing: spread ? 3 : -size * 0.3) {
            ForEach(Array(domains.enumerated()), id: \.element) { index, domain in
                SiteIcon(domain: domain, size: size)
                    .shadow(color: .black.opacity(0.25), radius: 1, x: 1)
                    .rotationEffect(.degrees(spread ? Double(index - domains.count / 2) * 4 : 0))
                    .zIndex(Double(domains.count - index))
            }
        }
        .animation(Theme.spring, value: spread)
        .accessibilityHidden(true)
    }
}
