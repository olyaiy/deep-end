import SwiftUI

/// One dot per session in today's plan: filled for done, filling up for the one
/// running (like the dial), hollow for what's left of the goal. All green once
/// the goal is met; sessions past the goal keep adding dots.
struct SessionDots: View {
    let plan: SessionPlan
    var goalMet = false
    /// Which dot the pointer is on; the footer shows its details in place of the time.
    @ObservedObject var hover: HoveredSegment
    /// More than this and the rest collapse into "+N".
    private let maxDots = 8
    private let size: CGFloat = 10

    var body: some View {
        let segments = Array(plan.segments.prefix(maxDots))
        let hidden = plan.segments.count - segments.count
        HStack(spacing: 6) {
            ForEach(segments.indices, id: \.self) { i in
                dot(segments[i])
                    .frame(width: size, height: size)
                    .scaleEffect(hover.index == i ? 1.35 : 1)
                    .opacity(hover.index == nil || hover.index == i ? 1 : 0.55)
                    // A bigger target than the 10pt dot, so it's easy to land on.
                    .padding(3)
                    .contentShape(Rectangle())
                    .padding(-3)
                    .onHover { inside in
                        withAnimation(Theme.spring) {
                            if inside { hover.index = i } else if hover.index == i { hover.index = nil }
                        }
                    }
            }
            if hidden > 0 {
                Text("+\(hidden)")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(plan.doneCount) of \(plan.segments.count) sessions done today")
    }

    @ViewBuilder
    private func dot(_ segment: SessionPlan.Segment) -> some View {
        switch segment.kind {
        case .done:
            Circle().fill(goalMet ? Theme.green : Theme.red)
        case .current(let progress):
            PieDot(progress: progress, color: Theme.red)
        case .next, .planned:
            Circle().strokeBorder(Color.secondary.opacity(0.45), lineWidth: 1.5)
        }
    }

    /// What a dot stands for, as (name, detail): "Reading", "50m".
    static func describe(_ segment: SessionPlan.Segment, index: Int) -> (name: String, detail: String) {
        let name = segment.title.trimmingCharacters(in: .whitespaces)
        switch segment.kind {
        case .done(let completed):
            return (name.isEmpty ? "Session \(index + 1)" : name,
                    DailyStats.durationText(segment.seconds) + (completed ? "" : " · ended early"))
        case .current(let progress):
            return (name.isEmpty ? "Now" : name,
                    "\(DailyStats.durationText(segment.seconds * progress)) of \(DailyStats.durationText(segment.seconds))")
        case .next:
            return ("Up next", DailyStats.durationText(segment.seconds))
        case .planned:
            return ("Later", DailyStats.durationText(segment.seconds))
        }
    }

    private func tooltip(_ segment: SessionPlan.Segment, index: Int) -> String {
        let name = segment.title.trimmingCharacters(in: .whitespaces)
        switch segment.kind {
        case .done(let completed):
            return "\(name.isEmpty ? "Session \(index + 1)" : name) · \(DailyStats.durationText(segment.seconds))\(completed ? "" : " (ended early)")"
        case .current(let progress):
            return "\(name.isEmpty ? "This session" : name) · \(DailyStats.durationText(segment.seconds * progress)) of \(DailyStats.durationText(segment.seconds))"
        case .next:
            return "Up next · \(DailyStats.durationText(segment.seconds))"
        case .planned:
            return "Still to go · \(DailyStats.durationText(segment.seconds))"
        }
    }
}

/// A ring that fills clockwise like a pie, as the running session goes on.
private struct PieDot: View {
    let progress: Double
    let color: Color

    var body: some View {
        ZStack {
            Circle().strokeBorder(color, lineWidth: 1.6)
            PieSlice(fraction: max(0.04, min(1, progress)))
                .fill(color)
                .padding(2.6)
        }
    }
}

private struct PieSlice: Shape {
    var fraction: Double
    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        var p = Path()
        p.move(to: c)
        p.addArc(center: c, radius: min(rect.width, rect.height) / 2,
                 startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * fraction), clockwise: false)
        p.closeSubpath()
        return p
    }
}

/// The track and its art, no card around it. Hovering swaps the moving
/// waveform for ⏮ ⏯ ⏭; with nothing to show it offers to play.
struct MusicStrip: View {
    /// Just the art and waveform, leaving room for a hovered session's details.
    var compact = false
    @ObservedObject private var music = MusicController.shared
    @AppStorage(Prefs.Key.focusPlaylist) private var playlist = ""

    var body: some View {
        Hoverable { hovered in
            HStack(spacing: 8) {
                if let track = music.track {
                    if !compact {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(track.title)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text(track.artist)
                            .font(.system(size: 10.5))
                            .foregroundStyle(hovered ? .secondary : .tertiary)
                    }
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 110, alignment: .trailing)
                    .transition(.opacity)
                    }
                    artwork(track)
                    controls(expanded: hovered)
                } else if compact {
                    controls(expanded: false)
                } else {
                    Button { music.playPause() } label: {
                        HStack(spacing: 6) {
                            Image(systemName: music.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 9, weight: .bold))
                            Text(music.isPlaying ? "Pause" : idleTitle)
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(hovered ? .primary : .secondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    if hovered && music.isPlaying { controls(expanded: true) }
                }
            }
            .animation(Theme.spring, value: hovered)
            .animation(Theme.spring, value: compact)
            .animation(Theme.spring, value: music.track)
        }
    }

    private var idleTitle: String {
        music.usesSpotify && MusicController.spotifyURI(from: playlist) != nil ? "Play focus music" : "Play music"
    }

    /// The waveform at rest; ⏮ ⏯ ⏭ while you point at the music.
    @ViewBuilder
    private func controls(expanded: Bool) -> some View {
        if expanded {
            HStack(spacing: 0) {
                MusicButton.make("backward.fill", label: "Previous track") { music.previous() }
                MusicButton.playPause(music)
                MusicButton.make("forward.fill", label: "Next track") { music.next() }
            }
            .padding(.trailing, -5)
            .transition(.opacity)
        } else {
            Image(systemName: "waveform")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(music.isPlaying ? AnyShapeStyle(Theme.red) : AnyShapeStyle(.tertiary))
                .symbolEffect(.variableColor.iterative.dimInactiveLayers, options: .repeating, isActive: music.isPlaying)
                .frame(width: 18)
                .transition(.opacity)
        }
    }

    private func artwork(_ track: MusicController.Track) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return Group {
            if let url = track.artworkURL {
                AsyncImage(url: url) { image in
                    image.resizable().aspectRatio(contentMode: .fill)
                } placeholder: {
                    Theme.fill
                }
            } else {
                ZStack {
                    Theme.fill
                    Image(systemName: "music.note").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 20, height: 20)
        .clipShape(shape)
        .opacity(music.isPlaying ? 1 : 0.6)
    }
}
