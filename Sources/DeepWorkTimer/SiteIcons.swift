import AppKit
import SwiftUI

/// Site logos for the blocked-sites stack. Fetched once and kept on disk, so they
/// still show during a session, when the sites themselves are blocked.
final class SiteIconStore: ObservableObject {
    static let shared = SiteIconStore()

    @Published private(set) var icons: [String: NSImage] = [:]
    private var loading = Set<String>()
    private let folder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Deep End/SiteIcons", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    func icon(for domain: String) -> NSImage? {
        if let image = icons[domain] { return image }
        load(domain)
        return nil
    }

    private func load(_ domain: String) {
        guard !loading.contains(domain), !domain.isEmpty else { return }
        loading.insert(domain)
        let file = folder.appendingPathComponent(domain + ".png")
        if let data = try? Data(contentsOf: file), let image = NSImage(data: data) {
            // Not inside the view update that asked for it.
            DispatchQueue.main.async { self.icons[domain] = image }
            return
        }
        // DuckDuckGo's icon service answers even while the site is blocked in /etc/hosts.
        guard let url = URL(string: "https://icons.duckduckgo.com/ip3/\(domain).ico") else { return }
        URLSession.shared.dataTask(with: url) { [weak self] data, response, _ in
            guard let self, let data, (response as? HTTPURLResponse)?.statusCode == 200,
                  let image = NSImage(data: data), let png = Self.png(image) else { return }
            try? png.write(to: file)
            DispatchQueue.main.async { self.icons[domain] = image }
        }.resume()
    }

    private static func png(_ image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}

/// Overlapping round site logos. They fan out while `spread` is on (on hover).
struct SiteIconStack: View {
    let domains: [String]
    var size: CGFloat = 16
    var spread = false
    @ObservedObject private var store = SiteIconStore.shared

    var body: some View {
        HStack(spacing: spread ? 2 : -size * 0.3) {
            ForEach(Array(domains.enumerated()), id: \.element) { index, domain in
                icon(domain)
                    .frame(width: size, height: size)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.25), radius: 1, x: 1)
                    .rotationEffect(.degrees(spread ? Double(index - domains.count / 2) * 4 : 0))
                    .zIndex(Double(domains.count - index))
            }
        }
        .animation(Theme.spring, value: spread)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func icon(_ domain: String) -> some View {
        if let image = store.icon(for: domain) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fill)
                .background(Color.white)
        } else {
            // Until the logo arrives (or if it never does): its first letter.
            Circle()
                .fill(Color.secondary.opacity(0.35))
                .overlay(
                    Text(domain.prefix(1).uppercased())
                        .font(.system(size: size * 0.5, weight: .bold))
                        .foregroundStyle(.white)
                )
        }
    }
}
