import SwiftUI

/// Choose what gets blocked during focus: built-in categories (with per-site
/// opt-outs), your own categories, and one-off sites.
///
/// During a session the list is locked: you can block more, but nothing can be
/// unblocked until the session ends. That's the point of blocking.
struct BlockPickerView: View {
    /// When the running session ends. Set while a session is blocking sites.
    var lockedUntil: Date?
    @ObservedObject var blocker = SiteBlocker.shared
    @StateObject private var ui = BlockPickerUI()

    private var locked: Bool { lockedUntil != nil }
    private var query: String { ui.newSite.trimmingCharacters(in: .whitespaces).lowercased() }

    var body: some View {
        VStack(spacing: 0) {
            header
            if !blocker.helperInstalled { setupBanner }
            if let error = blocker.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
            // One field: type to find a site or category, Return to block it.
            SiteField(placeholder: "Add a site, or search", icon: "magnifyingglass", text: $ui.newSite) { blocker.add(site: $0) }
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
                .disabled(!blocker.settings.enabled)
            Divider().opacity(0.5)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if let newDomain { addRow(newDomain) }
                    let builtIn = BlockCategory.builtIn.filter(matches)
                    if !builtIn.isEmpty {
                        SectionLabel("Categories").padding(.top, 4)
                        ForEach(builtIn) { CategoryRow(category: $0, ui: ui, locked: locked, forceOpen: !query.isEmpty) }
                    }

                    let custom = blocker.settings.customCategories.filter(matches)
                    if query.isEmpty || !custom.isEmpty {
                        SectionLabel("Your categories").padding(.top, 10)
                        ForEach(custom) { CategoryRow(category: $0, ui: ui, locked: locked, forceOpen: !query.isEmpty) }
                    }
                    if query.isEmpty { newCategoryRow }

                    let sites = blocker.settings.customSites.filter { query.isEmpty || $0.contains(query) }
                    if !sites.isEmpty {
                        SectionLabel("Your sites").padding(.top, 10)
                        FlowLayout(spacing: 6) {
                            ForEach(sites, id: \.self) { site in
                                SiteChip(site: site, isOn: true, tint: Theme.red,
                                         onRemove: locked ? nil : { blocker.remove(site: site) })
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.top, 2)
                    }

                    if !query.isEmpty && builtIn.isEmpty && custom.isEmpty && sites.isEmpty && newDomain == nil {
                        Text("No matches. Type a full address like example.com to block it.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 10)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
                .disabled(!blocker.settings.enabled)
                .opacity(blocker.settings.enabled ? 1 : 0.45)
            }
            .frame(maxHeight: 420)
            if locked {
                Divider().opacity(0.5)
                Text("You can add sites during a session. Removing them waits until it ends.")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
            }
        }
        .frame(width: 340)
        .tint(Theme.red)
        .animation(Theme.spring, value: ui.expanded)
        .animation(Theme.spring, value: query.isEmpty)
        .animation(Theme.spring, value: blocker.settings.customCategories.count)
    }

    /// What typing would add: a valid address that isn't already blocked.
    private var newDomain: String? {
        guard let domain = SiteBlocker.normalize(ui.newSite), !blocker.blockedSites.contains(domain) else { return nil }
        return domain
    }

    /// "Block example.com": the visible way to add what you typed (Return does the same).
    private func addRow(_ domain: String) -> some View {
        Hoverable { hovered in
            Button {
                if blocker.add(site: domain) { ui.newSite = "" }
            } label: {
                HStack(spacing: 12) {
                    SiteIcon(domain: domain, size: 18).frame(width: 46, alignment: .leading)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Block \(domain)").font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                        Text("Added to your sites").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Text("↩").font(.system(size: 12, weight: .semibold)).foregroundStyle(.tertiary)
                    Image(systemName: "plus.circle.fill").font(.system(size: 18)).foregroundStyle(Theme.red)
                        .frame(width: 26, height: 26)
                }
                .padding(.horizontal, 8)
                .frame(height: 42)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.red.opacity(hovered ? 0.16 : 0.1)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
        }
        .padding(.bottom, 6)
    }

    /// A category shows while searching if its name or one of its sites matches.
    private func matches(_ category: BlockCategory) -> Bool {
        query.isEmpty || category.name.lowercased().contains(query) || category.domains.contains { $0.contains(query) }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Blocked while focusing").font(.system(size: 15, weight: .bold))
                HStack(spacing: 4) {
                    if locked { Image(systemName: "lock.fill").font(.system(size: 9, weight: .semibold)) }
                    Text(summary)
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }
            Spacer()
            // Mid-session blocking can't be switched off, so the switch steps aside
            // (a disabled switch reads as "off").
            if !(locked && blocker.settings.enabled) {
                Toggle("Block distractions", isOn: $blocker.settings.enabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 12)
    }

    private var summary: String {
        guard blocker.settings.enabled else { return "Off" }
        let n = blocker.blockedSites.count
        let sites = n == 1 ? "1 site" : "\(n) sites"
        if let lockedUntil {
            return "Locked until \(lockedUntil.formatted(date: .omitted, time: .shortened)) · \(sites)"
        }
        return "\(sites), during focus sessions"
    }

    private var setupBanner: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("One-time setup").font(.system(size: 12, weight: .semibold))
                Text("macOS asks for your password once so the timer can block sites.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button("Set Up…") { blocker.installHelper() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.red.opacity(0.08)))
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private var newCategoryRow: some View {
        if ui.addingCategory {
            HStack(spacing: 12) {
                Image(systemName: "folder.badge.plus").foregroundStyle(.secondary).frame(width: 46, alignment: .leading)
                TextField("Category name", text: $ui.newCategoryName)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .onSubmit(createCategory)
                    .onExitCommand { ui.addingCategory = false; ui.newCategoryName = "" }
                Button("Add", action: createCategory)
                    .buttonStyle(.borderless)
                    .font(.system(size: 12, weight: .semibold))
                    .disabled(ui.newCategoryName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, 8)
            .frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.fill))
        } else {
            Hoverable { hovered in
                Button { ui.addingCategory = true } label: {
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
                            .frame(width: 18, height: 18)
                            .overlay(Image(systemName: "plus").font(.system(size: 9, weight: .bold)))
                            .frame(width: 46, alignment: .leading)
                        Text("New category").font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(hovered ? Theme.red : Theme.red.opacity(0.8))
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                    .padding(.horizontal, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
            }
        }
    }

    private func createCategory() {
        guard let category = blocker.addCategory(named: ui.newCategoryName) else { return }
        ui.newCategoryName = ""
        ui.addingCategory = false
        ui.expanded.insert(category.id)
    }
}

/// UI-only state (no @State: its macro needs full Xcode).
final class BlockPickerUI: ObservableObject {
    @Published var expanded: Set<String> = []
    @Published var newSite = ""
    @Published var newCategoryName = ""
    @Published var addingCategory = false
    @Published var categoryInputs: [String: String] = [:]
}

// MARK: Rows

/// A category: its sites' logos, name and count. Clicking the row blocks or
/// unblocks it; the arrow opens it to show (and allow) individual sites.
private struct CategoryRow: View {
    let category: BlockCategory
    @ObservedObject var ui: BlockPickerUI
    var locked = false
    /// Open while searching, so matching sites are visible.
    var forceOpen = false
    @ObservedObject var blocker = SiteBlocker.shared

    private var isOn: Bool { blocker.isOn(category) }
    private var isExpanded: Bool { forceOpen || ui.expanded.contains(category.id) }
    private var active: Int { blocker.activeCount(in: category) }
    private var partial: Bool { isOn && active < category.domains.count }
    /// During a session you can block a category but not unblock it.
    private var canToggle: Bool { !(locked && isOn) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Hoverable { hovered in
                // Three separate click targets, none nested: the name area and the
                // tick both block/unblock, the arrow opens the category.
                HStack(spacing: 12) {
                    Button(action: toggle) {
                        HStack(spacing: 12) {
                            logos(spread: hovered)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(category.name).font(.system(size: 13.5, weight: .medium))
                                Text(lockNudge.value ? "Locked until the session ends" : countText)
                                    .font(.system(size: 11))
                                    .foregroundStyle(lockNudge.value ? AnyShapeStyle(Theme.red) : isOn ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
                                    .monospacedDigit()
                                    .contentTransition(.opacity)
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .accessibilityLabel(isOn ? "Unblock \(category.name)" : "Block \(category.name)")

                    Button {
                        if ui.expanded.contains(category.id) { ui.expanded.remove(category.id) } else { ui.expanded.insert(category.id) }
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(hovered || isExpanded ? .secondary : .tertiary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .frame(width: 24, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .help(isExpanded ? "Hide sites" : "Show sites")
                    .accessibilityLabel(isExpanded ? "Hide \(category.name) sites" : "Show \(category.name) sites")

                    CheckToggle(state: !canToggle ? .locked : partial ? .partial : isOn ? .on : .off, tint: Theme.red, action: toggle)
                        .help(canToggle ? "" : "Locked until the session ends")
                        .accessibilityLabel(isOn ? "Unblock \(category.name)" : "Block \(category.name)")
                }
                .padding(.horizontal, 8)
                .frame(height: 42)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hovered || isExpanded ? Theme.fill : .clear))
                .animation(Theme.spring, value: lockNudge.value)
            }

            if isExpanded {
                expandedContent
                    .padding(.leading, 66)
                    .padding(.trailing, 8)
                    .padding(.vertical, 8)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    /// Briefly says why a click did nothing, instead of silently ignoring it.
    @StateObject private var lockNudge = Flag()

    private func toggle() {
        guard canToggle else {
            lockNudge.value = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { lockNudge.value = false }
            NSSound.beep()
            return
        }
        blocker.toggle(category)
    }

    @ViewBuilder
    private func logos(spread: Bool) -> some View {
        let domains = SiteIconStore.distinct(category.domains, limit: 3)
        Group {
            if domains.isEmpty {
                Image(systemName: "folder.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.tertiary)
            } else {
                SiteIconStack(domains: domains, size: 18, spread: spread)
            }
        }
        .frame(width: 46, alignment: .leading)
        .saturation(isOn ? 1 : 0.35)
        .opacity(isOn ? 1 : 0.75)
    }

    private var countText: String {
        let total = category.domains.count
        if total == 0 { return "No sites yet" }
        if !isOn { return total == 1 ? "1 site" : "\(total) sites" }
        return active == total ? "All \(total)" : "\(active) of \(total)"
    }

    @ViewBuilder
    private var expandedContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !category.domains.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(category.domains, id: \.self) { domain in
                        if category.isCustom {
                            SiteChip(site: domain, isOn: isOn, tint: Theme.red,
                                     onRemove: locked ? nil : { blocker.remove(site: domain, from: category.id) })
                        } else {
                            let on = isOn && !blocker.settings.excludedDomains.contains(domain)
                            SiteChip(site: domain, isOn: on, tint: Theme.red,
                                     // Locked: an allowed site can be blocked again, a blocked one can't be allowed.
                                     onTap: locked && on ? nil : { blocker.toggle(domain: domain) })
                        }
                    }
                }
            }
            if category.isCustom {
                SiteField(placeholder: "Add a site to \(category.name)", text: Binding(
                    get: { ui.categoryInputs[category.id] ?? "" },
                    set: { ui.categoryInputs[category.id] = $0 }
                )) { blocker.add(site: $0, to: category.id) }
                if !locked {
                    Button(role: .destructive) { blocker.deleteCategory(category) } label: {
                        Label("Delete category", systemImage: "trash").font(.system(size: 11.5))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.red)
                }
            } else if !locked {
                Text("Click a site to allow it.").font(.system(size: 10.5)).foregroundStyle(.tertiary)
            }
        }
    }
}

/// Round checkbox: a red check when on, a red dash when only some sites are.
private struct CheckToggle: View {
    enum State { case on, partial, off, locked }
    let state: State
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18))
                .foregroundStyle(state == .off ? AnyShapeStyle(.tertiary) : state == .locked ? AnyShapeStyle(tint.opacity(0.75)) : AnyShapeStyle(tint))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .pointerStyle(state == .locked ? nil : .link)
    }

    private var symbol: String {
        switch state {
        case .on: "checkmark.circle.fill"
        case .partial: "minus.circle.fill"
        case .off: "circle"
        case .locked: "lock.circle.fill"
        }
    }
}

/// A site as a capsule. Tap to toggle it, or ✕ to remove it.
private struct SiteChip: View {
    let site: String
    let isOn: Bool
    let tint: Color
    var onTap: (() -> Void)?
    var onRemove: (() -> Void)?

    var body: some View {
        Hoverable { hovered in
            HStack(spacing: 5) {
                SiteIcon(domain: site, size: 14)
                    .saturation(isOn ? 1 : 0)
                    .opacity(isOn ? 1 : 0.6)
                Text(site)
                    .strikethrough(!isOn, color: .secondary)
                    .foregroundStyle(isOn ? .primary : .secondary)
                if onRemove != nil {
                    Button { onRemove?() } label: {
                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                            .foregroundStyle(hovered ? .primary : .tertiary)
                            .frame(width: 14, height: 14)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(site)")
                }
            }
            .font(.system(size: 11.5))
            .padding(.leading, 5)
            .padding(.trailing, onRemove == nil ? 9 : 5)
            .frame(height: 24)
            .background(Capsule().fill(isOn ? tint.opacity(hovered ? 0.18 : 0.11) : Theme.fill))
            .overlay(Capsule().strokeBorder(isOn ? tint.opacity(0.25) : .clear))
            .contentShape(Capsule())
            .pointerStyle(onTap != nil ? .link : nil)
            .onTapGesture { onTap?() }
        }
    }
}

/// A text field that adds a site on Return, and shakes off bad input.
private struct SiteField: View {
    let placeholder: String
    var icon = "plus.circle.fill"
    @Binding var text: String
    let onAdd: (String) -> Bool
    @StateObject private var invalid = Flag()

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: text.isEmpty ? icon : "plus.circle.fill")
                .foregroundStyle(text.isEmpty ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Theme.red))
                .frame(width: 14)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .onSubmit(submit)
                .onChange(of: text) { invalid.value = false }
            if invalid.value {
                Text("Not a website").font(.system(size: 11)).foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Capsule().fill(Theme.fill))
        .overlay(Capsule().strokeBorder(invalid.value ? Color.orange.opacity(0.6) : .clear))
    }

    private func submit() {
        guard !text.isEmpty else { return }
        if onAdd(text) { text = "" } else { invalid.value = true }
    }
}

final class Flag: ObservableObject { @Published var value = false }

private struct SectionLabel: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        Text(title)
            .font(.system(size: 10.5, weight: .semibold))
            .textCase(.uppercase)
            .tracking(0.6)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.bottom, 2)
    }
}

/// Lays children out left to right, wrapping onto new lines.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width ?? width, height: height)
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

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            if !rows[rows.count - 1].indices.isEmpty && rows[rows.count - 1].width + spacing + size.width > width {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width += (row.indices.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.indices.append(i)
            rows[rows.count - 1] = row
        }
        return rows.filter { !$0.indices.isEmpty }
    }
}
