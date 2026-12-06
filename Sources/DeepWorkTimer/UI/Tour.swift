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

    @ViewBuilder @MainActor var picture: some View {
        switch self {
        case .timer: TimerPicture()
        case .plan: PlanPicture()
        case .blocking: BlockingPicture()
        case .music: MusicPicture()
        case .desk: DeskPicture()
        case .silence: SilencePicture()
        case .breaks: BreaksPicture()
        case .agents: AgentsPicture()
        }
    }
}

/// The dial's ticks: `lit` of 60 in `color`, fading in from the start when `ramp` is on.
private struct TickRing: View {
    let radius: CGFloat, lit: Int, color: Color
    var ramp = false
    var body: some View {
        Canvas { context, size in
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            for i in 0..<60 {
                let a = Double(i) / 60 * 2 * .pi, major = i % 5 == 0, inner = radius - (major ? 11 : 6)
                var tick = Path()
                tick.move(to: CGPoint(x: c.x + radius * sin(a), y: c.y - radius * cos(a)))
                tick.addLine(to: CGPoint(x: c.x + inner * sin(a), y: c.y - inner * cos(a)))
                let shade = i < lit ? color.opacity(ramp ? 0.35 + 0.65 * Double(i) / Double(lit) : 1) : Color.primary.opacity(major ? 0.38 : 0.18)
                context.stroke(tick, with: .color(shade), style: StrokeStyle(lineWidth: major ? 2.5 : 1.6, lineCap: .round))
            }
        }
        .frame(width: radius * 2 + 4, height: radius * 2 + 4)
    }
}

private struct TimerPicture: View {
    var body: some View {
        let lit = 37, a = Double(lit) / 60 * 2 * .pi, r: CGFloat = 72
        ZStack {
            TickRing(radius: r, lit: lit, color: Theme.red, ramp: true)
            Text("55:00").font(.system(size: 34, weight: .light)).monospacedDigit()
            ZStack {
                Circle().fill(Theme.red.opacity(0.22)).frame(width: 26, height: 26)
                Circle().fill(Theme.knob).frame(width: 15, height: 15).shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                Image(systemName: "cursorarrow").font(.system(size: 17)).foregroundStyle(.primary).offset(x: 9, y: 12)
            }
            .offset(x: r * sin(a), y: -r * cos(a))
        }
    }
}

/// Three sessions as the footer's list shows them: a dot, a name, its points.
private struct PlanPicture: View {
    private let rows: [(SessionPlan.Kind, String, [String])] = [(.done(completed: true), "Inbox zero", ["Reply to Sam"]),
                                                                 (.next, "Essay", ["Outline", "Write the intro"]), (.planned, "Session 3", [])]
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(rows.indices, id: \.self) { i in
                HStack(alignment: .top, spacing: 12) {
                    SessionDot(kind: rows[i].0).frame(width: 10, height: 10).padding(.top, 4)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(rows[i].1).font(.system(size: 13.5, weight: i == 2 ? .medium : .semibold))
                            .foregroundStyle(i == 2 ? AnyShapeStyle(.tertiary) : i == 0 ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                        ForEach(rows[i].2, id: \.self) { point in
                            HStack(spacing: 8) {
                                Circle().fill(i == 0 ? AnyShapeStyle(Theme.red) : AnyShapeStyle(.tertiary)).frame(width: 4.5, height: 4.5)
                                Text(point).font(.system(size: 12)).strikethrough(i == 0, color: .secondary.opacity(0.5)).foregroundStyle(i == 0 ? .tertiary : .secondary)
                            }
                        }
                    }
                }
            }
        }
        .frame(width: 220, alignment: .leading)
    }
}

private struct BlockingPicture: View {
    var body: some View {
        VStack(spacing: 24) {
            HStack(spacing: 16) {
                ForEach(Array(["x.com", "instagram.com", "youtube.com", "reddit.com", "tiktok.com"].enumerated()), id: \.offset) { i, site in
                    SiteIcon(domain: site, size: 44).grayscale(1).opacity(0.35).offset(y: i % 2 == 0 ? 0 : 6)
                }
            }
            .overlay(Capsule().fill(Theme.red).frame(height: 2.5).padding(.horizontal, -10).rotationEffect(.degrees(-3.5)))
            Label("Blocked while you focus", systemImage: "lock.fill").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.redLight)
                .padding(.horizontal, 11).frame(height: 26).background(Capsule().fill(Theme.red.opacity(0.14)))
        }
    }
}

private struct MusicPicture: View {
    var body: some View {
        HStack(spacing: 0) {
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.green)
                .overlay(Image(systemName: "music.note").font(.system(size: 26, weight: .bold)).foregroundStyle(.white))
                .frame(width: 64, height: 64).shadow(color: .black.opacity(0.3), radius: 8, y: 4)
            Line().stroke(Theme.green.opacity(0.6), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [0.1, 6])).frame(width: 46, height: 2).padding(.horizontal, 8)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("FOCUS").font(.system(size: 9.5, weight: .bold)).tracking(0.8).foregroundStyle(Theme.green)
                    Spacer()
                    HStack(alignment: .bottom, spacing: 2) { ForEach([7, 12, 5, 10], id: \.self) { Capsule().fill(Theme.green).frame(width: 3, height: CGFloat($0)) } }
                }
                Text("Weightless").font(.system(size: 13, weight: .semibold))
                Text("Marconi Union").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(12).frame(width: 156).background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.fill))
        }
    }
}

private struct Line: Shape {
    func path(in rect: CGRect) -> Path { Path { $0.move(to: CGPoint(x: 0, y: rect.midY)); $0.addLine(to: CGPoint(x: rect.maxX, y: rect.midY)) } }
}

private struct DeskPicture: View {
    var body: some View {
        HStack(spacing: 18) {
            screen(busy: true, caption: "Before")
            Image(systemName: "arrow.right").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.red).padding(.bottom, 22)
            screen(busy: false, caption: "During a session")
        }
    }

    private func screen(busy: Bool, caption: String) -> some View {
        let wallpaper = busy ? AnyShapeStyle(LinearGradient(colors: [.orange, .pink, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                             : AnyShapeStyle(RadialGradient(colors: [Color(red: 0.14, green: 0.19, blue: 0.24), Color(red: 0.06, green: 0.08, blue: 0.11)], center: .topLeading, startRadius: 0, endRadius: 170))
        let icons: [(CGFloat, CGFloat, Color)] = [(10, 14, .blue), (10, 38, .yellow), (10, 62, .white), (32, 14, .cyan), (32, 38, .green), (54, 14, .purple),
                                                   (124, 14, .white), (124, 38, .blue), (124, 62, .white), (102, 62, .yellow)]
        return VStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(wallpaper).frame(width: 150, height: 96)
                .overlay(alignment: .topLeading) {
                    if busy { ForEach(icons.indices, id: \.self) { i in RoundedRectangle(cornerRadius: 2.5).fill(icons[i].2.opacity(0.9)).frame(width: 14, height: 12).offset(x: icons[i].0, y: icons[i].1) } }
                }
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.3), radius: 10, y: 5)
            Text(caption).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.tertiary)
        }
    }
}

private struct SilencePicture: View {
    var body: some View {
        VStack(spacing: -4) {
            ZStack(alignment: .top) {
                banner("messenger.com", "Are you free for a quick call?").frame(width: 236).opacity(0.25)
                banner("mail.google.com", "Re: Thursday planning").frame(width: 256).opacity(0.45).offset(y: 18)
                banner("discord.com", "12 new messages in #general").frame(width: 276).opacity(0.75).offset(y: 36)
            }
            .frame(height: 76, alignment: .top)
            Circle().fill(Color(red: 0.17, green: 0.16, blue: 0.23)).frame(width: 64, height: 64)
                .overlay(Image(systemName: "moon.fill").font(.system(size: 26)).foregroundStyle(Color(red: 0.73, green: 0.66, blue: 1)))
                .shadow(color: .purple.opacity(0.45), radius: 20)
        }
    }

    private func banner(_ site: String, _ text: String) -> some View {
        HStack(spacing: 8) {
            SiteIcon(domain: site, size: 22)
            Text(text).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).frame(height: 40)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(.regularMaterial))
    }
}

private struct BreaksPicture: View {
    @AppStorage(.shortBreakMinutes) private var shortBreak: Int
    @AppStorage(.longBreakMinutes) private var longBreak: Int
    @AppStorage(.sessionsPerLongBreak) private var perLongBreak: Int
    var body: some View {
        HStack(spacing: 26) {
            TickRing(radius: 52, lit: 60, color: Theme.green)
                .overlay(Image(systemName: "checkmark").font(.system(size: 30, weight: .semibold)).foregroundStyle(Theme.green))
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    ForEach(0..<max(perLongBreak, 2), id: \.self) { i in
                        let done = i < max(perLongBreak, 2) - 1
                        Circle().fill(done ? Theme.green : .clear).overlay(Circle().strokeBorder(done ? Theme.green : Color.primary.opacity(0.3), lineWidth: 1.6)).frame(width: 13, height: 13)
                    }
                }
                Text("\(shortBreak) min break now,\n\(longBreak) min after the next").font(.system(size: 11)).foregroundStyle(.secondary).lineSpacing(2)
            }
        }
    }
}

private struct AgentsPicture: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Start a 90 minute session on the essay").font(.system(size: 12)).padding(.horizontal, 12).padding(.vertical, 8)
                .background(UnevenRoundedRectangle(cornerRadii: .init(topLeading: 14, bottomLeading: 14, bottomTrailing: 4, topTrailing: 14), style: .continuous).fill(Theme.fill))
                .frame(maxWidth: .infinity, alignment: .trailing)
            HStack(spacing: 8) {
                AgentIcon(client: .claudeCode)
                Label("Started · ends at 4:12 PM", systemImage: "play.fill").font(.system(size: 12)).foregroundStyle(Theme.redLight)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(UnevenRoundedRectangle(cornerRadii: .init(topLeading: 14, bottomLeading: 4, bottomTrailing: 14, topTrailing: 14), style: .continuous).fill(Theme.red.opacity(0.14)))
            }
        }
        .frame(width: 300)
    }
}
