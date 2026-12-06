import SwiftUI

/// How Deep End works, in the popover: one picture and one sentence per slide. Offered once in the footer, and
/// from the popover's right-click menu after that.
struct TourView: View {
    let step: Int
    @Environment(TimerModel.self) private var timer
    @Environment(PopoverState.self) private var ui
    @Namespace private var glass
    private var slide: Slide { Slide.allCases[step] }
    private var last: Bool { step == Slide.allCases.count - 1 }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                slide.picture.frame(maxWidth: .infinity).frame(height: 200)
                    .background(RadialGradient(colors: [slide.accent.opacity(0.13), .clear], center: UnitPoint(x: 0.5, y: 0.4), startRadius: 0, endRadius: 240))
                    .background(Color.primary.opacity(0.035))
                Divider().opacity(0.5)
                Text(slide.sentence).font(.system(size: 17, weight: .semibold)).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 46, alignment: .topLeading).padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 4)
            }
            .id(step).transition(.asymmetric(insertion: .push(from: .trailing), removal: .push(from: .trailing)))
            HStack(spacing: 12) {
                HStack(spacing: 5) {
                    ForEach(0..<Slide.allCases.count, id: \.self) { i in
                        Capsule().fill(i == step ? Theme.red : i < step ? Theme.red.opacity(0.45) : Color.primary.opacity(0.2))
                            .frame(width: i == step ? 18 : 6, height: 6)
                    }
                }
                Spacer()
                if !last {
                    Button("Skip") { ui.tourStep = nil }.buttonStyle(.plain).pointerStyle(.link).foregroundStyle(.tertiary).font(.system(size: 12.5))
                }
                GlassButton(prominent: last, height: 30, horizontalPadding: 14, glassID: "next", namespace: glass, action: next) {
                    if last { Label("Start focusing", systemImage: "play.fill") } else { Text("Next") }
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.leading, 20).padding(.trailing, 14).frame(height: 56)
        }
        .clipped()
        .background { Button("") { ui.tourStep = nil }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true) }
    }

    private func next() {
        guard last else { return withAnimation(Theme.morph) { ui.tourStep = step + 1 } }
        ui.tourStep = nil
        try? timer.start()
    }
}

private enum Slide: CaseIterable {
    case timer, plan, blocking, music, desk, silence, breaks, agents

    var sentence: String {
        switch self {
        case .timer: "Drag around the dial to set how long, then press Start."
        case .plan: "Click the dots to plan your day: a name and a few points for each session."
        case .blocking: "Pick the sites that pull you away. They stay blocked until the session ends."
        case .music: "Connect Spotify and your focus music starts with every session."
        case .desk: "Your desktop icons hide and the wallpaper goes calm while you work."
        case .silence: "Notifications stay quiet until the session is over."
        case .breaks: "When time is up, take the break. Every few sessions it’s a longer one."
        case .agents: "Or just ask Claude Code or Codex to start one for you."
        }
    }

    var accent: Color {
        switch self {
        case .timer, .plan, .blocking: Theme.red
        case .music, .breaks: Theme.green
        case .silence: .purple
        case .desk, .agents: .clear
        }
    }

    /// A screenshot of the part of the app the slide is about (Resources/Tour, named after the case).
    @MainActor var picture: some View { Screenshot(name: String(describing: self)) }
}

/// A real piece of the app, framed like a window. Loaded once and kept.
private struct Screenshot: View {
    let name: String
    private static var cache: [String: NSImage] = [:]
    var body: some View {
        Group {
            if let image = Self.image(name) {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
            }
        }
        .frame(maxWidth: 372, maxHeight: 168).accessibilityHidden(true)
    }

    private static func image(_ name: String) -> NSImage? {
        if let cached = cache[name] { return cached }
        // From the app's resources; when run from the build folder, from the repo.
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let image = [Bundle.main.resourceURL?.appendingPathComponent("Tour"), repo.appendingPathComponent("Resources/Tour")]
            .lazy.compactMap { $0.flatMap { NSImage(contentsOf: $0.appendingPathComponent(name + ".png")) } }.first
        cache[name] = image
        return image
    }
}
