import AppKit
import SwiftUI

/// White and red (charcoal and red in dark mode), with Liquid Glass controls.
enum Theme {
    static let red = dynamic(light: 0xFF3B30, dark: 0xFF453A)
    static let redLight = dynamic(light: 0xFF6B5C, dark: 0xFF7066)
    static let redGradient = LinearGradient(colors: [redLight, red], startPoint: .top, endPoint: .bottom)
    static let green = dynamic(light: 0x24A148, dark: 0x30D158)
    static let knob = dynamic(light: 0xFFFFFF, dark: 0xF5F5F7)
    static let fill = Color.primary.opacity(0.06)
    static let track = Color.primary.opacity(0.08)
    static let spring = Animation.spring(response: 0.32, dampingFraction: 0.7)
    static let morph = Animation.bouncy(duration: 0.45, extraBounce: 0.05)

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        func color(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? color(dark) : color(light) })
    }
}

// MARK: View state without @State

final class Box<Value>: ObservableObject {
    @Published var value: Value
    init(_ value: Value) { self.value = value }
}

/// Works like @State, which is a macro whose plugin ships only with Xcode (this
/// project builds with the Command Line Tools).
@propertyWrapper
struct Local<Value>: DynamicProperty {
    @StateObject private var box: Box<Value>
    init(wrappedValue: @autoclosure @escaping () -> Value) { _box = StateObject(wrappedValue: Box(wrappedValue())) }
    var wrappedValue: Value {
        get { box.value }
        nonmutating set { box.value = newValue }
    }
    var projectedValue: Binding<Value> { $box.value }
}

/// Gives its content whether the pointer is over it.
struct Hoverable<Content: View>: View {
    @Local private var hovered = false
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        content(hovered).onHover { inside in withAnimation(Theme.spring) { hovered = inside } }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

// MARK: Buttons

/// Shrinks slightly while pressed. Pairs with GlassButton, which handles hover.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .brightness(configuration.isPressed ? -0.04 : 0)
            .animation(.spring(response: 0.2, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

/// A Liquid Glass button. `prominent` tints it red (or `tint`) for the primary action.
/// Give it a `glassID` to morph between layouts inside a GlassEffectContainer.
struct GlassButton<Label: View>: View {
    var prominent = false
    var tint: Color?
    var height: CGFloat = 36
    var horizontalPadding: CGFloat = 16
    var glassID: String?
    var namespace: Namespace.ID
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action) {
            Hoverable { hovered in
                label()
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(prominent ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, horizontalPadding)
                    .frame(height: height)
                    .background { if prominent { primaryFill(hovered: hovered) } }
                    .contentShape(Capsule())
                    .modifier(GlassUnlessProminent(prominent: prominent, glassID: glassID, namespace: namespace))
                    .shadow(color: prominent ? (tint ?? Theme.red).opacity(hovered ? 0.32 : 0.2) : .clear,
                            radius: hovered ? 7 : 4, y: hovered ? 3 : 2)
            }
        }
        .buttonStyle(PressStyle())
        .pointerStyle(.link)
    }

    /// Solid (not glass) so it stays red when the window is inactive. Hover just
    /// lifts it a touch: brighter, with a top sheen and a slightly deeper shadow.
    private func primaryFill(hovered: Bool) -> some View {
        Capsule()
            .fill(tint.map { AnyShapeStyle($0.gradient) } ?? AnyShapeStyle(Theme.redGradient))
            .overlay(Capsule().fill(LinearGradient(colors: [.white.opacity(hovered ? 0.22 : 0.12), .clear], startPoint: .top, endPoint: .center)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
            .brightness(hovered ? 0.04 : 0)
    }
}

private struct GlassUnlessProminent: ViewModifier {
    let prominent: Bool
    let glassID: String?
    let namespace: Namespace.ID

    func body(content: Content) -> some View {
        if prominent {
            content
        } else {
            content.glassEffect(.regular.interactive(), in: Capsule()).glassEffectID(glassID, in: namespace)
        }
    }
}

/// A round icon button that lights up on hover (music controls, the goal's − and +).
struct CircleButton: View {
    let symbol: String
    let label: String
    var iconSize: CGFloat = 9.5
    var size: CGFloat = 24
    var weight: Font.Weight = .semibold
    var enabled = true
    /// Grey until hovered (the goal's − and +), rather than the text colour.
    var quiet = false
    let action: () -> Void

    var body: some View {
        Hoverable { hovered in
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.system(size: iconSize, weight: weight))
                    .foregroundStyle(quiet && !(hovered && enabled) ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: size, height: size)
                    .background(Circle().fill(hovered && enabled ? Theme.fill : .clear))
                    .contentShape(Circle())
            }
            .buttonStyle(PressStyle())
            .pointerStyle(enabled ? .link : nil)
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.35)
            .accessibilityLabel(label)
            .help(label)
        }
    }
}

/// A quiet link-like button whose text brightens on hover.
struct TextLink: View {
    let title: String
    var underline = false
    var onHover: ((Bool) -> Void)?
    let action: () -> Void

    var body: some View {
        Hoverable { hovered in
            Button(action: action) {
                Text(title)
                    .foregroundStyle(hovered ? .primary : .secondary)
                    .underline(underline && hovered, color: .secondary.opacity(0.6))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .onChange(of: hovered) { _, inside in onHover?(inside) }
        }
    }
}

// MARK: The dial

/// 60 tick marks like the Apple Watch timer. Lit ticks show the time left.
/// When `onDrag` is set it shows a knob and reports drags as a fraction (0...1).
struct TimerRing: View {
    var fraction: Double
    var tint: Color = Theme.red
    var onDrag: ((Double) -> Void)?
    /// Distance before a drag registers. Keeps a stray click from changing a running timer.
    var dragThreshold: CGFloat = 0
    /// Show the knob only while the pointer is over the dial (a running timer).
    var knobOnHover = false

    var body: some View {
        Hoverable { hovered in
            GeometryReader { geo in
                let editable = onDrag != nil, size = min(geo.size.width, geo.size.height), radius = size / 2
                let f = max(0, min(1, fraction))
                ZStack {
                    Ticks(major: false, from: f, to: 1).stroke(.secondary.opacity(0.3), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                    Ticks(major: true, from: f, to: 1).stroke(.secondary.opacity(0.6), style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                    Ticks(major: false, from: 0, to: f).stroke(tint, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                    Ticks(major: true, from: 0, to: f).stroke(tint, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                    if editable {
                        let knob: CGFloat = hovered ? 14 : 11
                        Circle()
                            .fill(Theme.knob)
                            .overlay(Circle().stroke(tint, lineWidth: 2))
                            .frame(width: knob, height: knob)
                            .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                            .offset(y: -(radius - 9))
                            .rotationEffect(.degrees(f * 360))
                            .opacity(knobOnHover && !hovered ? 0 : 1)
                    }
                }
                .frame(width: size, height: size)
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
                .contentShape(Circle())
                .pointerStyle(editable ? .grabIdle : nil)
                .gesture(
                    DragGesture(minimumDistance: dragThreshold).onChanged { value in
                        guard let onDrag else { return }
                        let dx = value.location.x - geo.size.width / 2, dy = value.location.y - geo.size.height / 2
                        // Ignore the middle, where the angle jumps around.
                        guard hypot(dx, dy) > radius * 0.45 else { return }
                        // 0 at 12 o'clock, increasing clockwise.
                        let angle = atan2(dx, -dy)
                        onDrag((angle < 0 ? angle + 2 * .pi : angle) / (2 * .pi))
                    },
                    including: editable ? .all : .subviews
                )
            }
        }
    }
}

/// The minor (every minute) or major (every 5) ticks whose positions fall in from..<to.
private struct Ticks: Shape {
    let major: Bool
    var from: Double
    var to: Double

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY), r = min(rect.width, rect.height) / 2
        let start = Int((from * 60).rounded()), end = Int((to * 60).rounded())
        var path = Path()
        guard start < end else { return path }
        for i in start..<end where (i % 5 == 0) == major {
            let a = Double(i) / 60 * 2 * .pi, outer = r - 3, inner = r - (major ? 15 : 10)
            path.move(to: CGPoint(x: c.x + outer * sin(a), y: c.y - outer * cos(a)))
            path.addLine(to: CGPoint(x: c.x + inner * sin(a), y: c.y - inner * cos(a)))
        }
        return path
    }
}

/// Lays children out left to right, wrapping onto new lines.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for i in row.indices {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var indices: [Int] = [], width: CGFloat = 0, height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows = [Row()]
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            if !rows[rows.count - 1].indices.isEmpty && rows[rows.count - 1].width + spacing + size.width > width { rows.append(Row()) }
            rows[rows.count - 1].width += (rows[rows.count - 1].indices.isEmpty ? 0 : spacing) + size.width
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
            rows[rows.count - 1].indices.append(i)
        }
        return rows.filter { !$0.indices.isEmpty }
    }
}

// MARK: Site logos

/// Site logos for the blocked-sites stack and the picker's chips.
///
/// Every built-in site ships with its logo (Resources/SiteIcons), so those are
/// always there, even offline or while the site is blocked. Sites you add are
/// fetched once from a favicon service (which still answers while the site is
/// blocked in /etc/hosts) and kept on disk.
@MainActor @Observable
final class SiteIconStore {
    static let shared = SiteIconStore()

    /// How a logo sits in its tile: already a square, a round badge, or a bare mark.
    enum Fit { case fills, round, glyph }
    struct Logo { let image: NSImage, fit: Fit }

    private(set) var fetched: [String: Logo] = [:]
    @ObservationIgnored private var bundled: [String: Logo?] = [:]
    @ObservationIgnored private var loading = Set<String>()

    private static let cacheFolder: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Deep End/SiteIcons", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// The app bundle's copy, or the repo's when running a dev build.
    static let resourceFolders: [URL] = [Bundle.main.resourceURL,
                                         URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                                             .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources")].compactMap { $0 }

    /// Sites that share a logo: only the first is shown in the stack.
    private static let sameLogo = ["twitter.com": "x.com", "amazon.ca": "amazon.com", "steamcommunity.com": "store.steampowered.com",
                                   "outlook.office.com": "outlook.live.com", "outlook.office365.com": "outlook.live.com"]

    /// Single-colour logos drawn in the text colour, so they read in light and dark.
    static let monochrome: Set<String> = ["nytimes.com", "bbc.com", "lichess.org", "sportsnet.ca"]

    /// Up to `limit` sites with different logos, in order.
    static func distinct(_ domains: [String], limit: Int) -> [String] {
        var seen = Set<String>()
        return Array(domains.filter { seen.insert(sameLogo[$0] ?? $0).inserted }.prefix(limit))
    }

    func logo(for raw: String) -> Logo? {
        let domain = raw.lowercased().replacingOccurrences(of: "www.", with: "")
        if let logo = bundledLogo(domain) ?? fetched[domain] { return logo }
        load(domain)
        return nil
    }

    /// m.youtube.com and music.youtube.com borrow youtube.com's logo.
    private func bundledLogo(_ domain: String) -> Logo? {
        var candidate = domain
        while true {
            if bundled[candidate] == nil {
                bundled[candidate] = Self.resourceFolders.lazy
                    .compactMap { NSImage(contentsOf: $0.appendingPathComponent("SiteIcons/\(candidate).png")) }.first.map(Self.logo)
            }
            if let logo = bundled[candidate] ?? nil { return logo }
            let labels = candidate.split(separator: ".")
            guard labels.count > 2 else { return nil }
            candidate = labels.dropFirst().joined(separator: ".")
        }
    }

    private static func logo(_ image: NSImage) -> Logo {
        var fit = Fit.glyph
        if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil), cg.width > 4,
           let ctx = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            let w = cg.width, h = cg.height, bytes = ctx.data!.assumingMemoryBound(to: UInt8.self)
            func opaque(_ x: Int, _ y: Int) -> Bool { bytes[y * w * 4 + x * 4 + 3] > 229 }
            let c = max(1, Int(Double(w) * 0.12)), e = max(1, Int(Double(w) * 0.06))
            if [(c, c), (w - 1 - c, c), (c, h - 1 - c), (w - 1 - c, h - 1 - c)].allSatisfy(opaque) { fit = .fills }
            else if [(w / 2, e), (w / 2, h - 1 - e), (e, h / 2), (w - 1 - e, h / 2)].allSatisfy(opaque) { fit = .round }
        }
        return Logo(image: image, fit: fit)
    }

    private func load(_ domain: String) {
        guard !domain.isEmpty, loading.insert(domain).inserted else { return }
        let file = Self.cacheFolder.appendingPathComponent(domain + ".png")
        if let image = NSImage(contentsOf: file) {
            // Not inside the view update that asked for it.
            DispatchQueue.main.async { self.fetched[domain] = Self.logo(image) }
            return
        }
        Task {
            // A 16px result (usually a generic globe) doesn't count.
            for source in ["https://www.google.com/s2/favicons?domain=\(domain)&sz=128", "https://icons.duckduckgo.com/ip3/\(domain).ico"] {
                guard let url = URL(string: source), let (data, response) = try? await URLSession.shared.data(from: url),
                      (response as? HTTPURLResponse)?.statusCode == 200,
                      let rep = NSBitmapImageRep(data: data) ?? NSImage(data: data)?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)),
                      rep.pixelsWide >= 24, let png = rep.representation(using: .png, properties: [:]), let image = NSImage(data: png) else { continue }
                try? png.write(to: file)
                fetched[domain] = Self.logo(image)
                return
            }
        }
    }
}

/// A site's logo as a small rounded tile, or its first letter until it loads.
/// Logos that fill their square are shown edge to edge; ones with a transparent
/// background sit inset on a solid tile, so overlapping ones don't show through.
struct SiteIcon: View {
    let domain: String
    var size: CGFloat = 16
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if let logo = SiteIconStore.shared.logo(for: domain) {
                let image = Image(nsImage: logo.image).resizable().interpolation(.high)
                if SiteIconStore.monochrome.contains(domain) {
                    tile.overlay(image.renderingMode(.template).aspectRatio(contentMode: .fit).foregroundStyle(.primary).padding(size * 0.14))
                } else {
                    switch logo.fit {
                    case .fills: image.aspectRatio(contentMode: .fit)
                    case .round: image.aspectRatio(contentMode: .fit).clipShape(Circle())
                    case .glyph: tile.overlay(image.aspectRatio(contentMode: .fit).padding(size * 0.14))
                    }
                }
            } else {
                Color(white: 0.55).overlay(Text(domain.prefix(1).uppercased()).font(.system(size: size * 0.55, weight: .bold)).foregroundStyle(.white))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
        .accessibilityHidden(true)
    }

    /// Solid, so a logo stacked on top never lets the one beneath show through.
    private var tile: Color { colorScheme == .dark ? Color(white: 0.23) : Color(white: 0.94) }
}

/// Overlapping site logos. They fan out while `spread` is on (on hover).
struct SiteIconStack: View {
    let domains: [String]
    var size: CGFloat = 16
    var spread = false

    var body: some View {
        HStack(spacing: spread ? 3 : -size * 0.22) {
            ForEach(Array(domains.enumerated()), id: \.element) { index, domain in
                SiteIcon(domain: domain, size: size)
                    .rotationEffect(.degrees(spread ? Double(index - domains.count / 2) * 4 : 0))
                    .zIndex(Double(domains.count - index))
            }
        }
        .animation(Theme.spring, value: spread)
        .accessibilityHidden(true)
    }
}
