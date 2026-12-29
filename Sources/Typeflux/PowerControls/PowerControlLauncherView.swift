import SwiftUI

/// The Keep Awake and Lock Keyboard pages inside the launcher: a card with the current state,
/// then the choices for it. Return runs the chosen one; for Keep Awake that is always the opposite
/// of the current state, so the keyword and Return switch it.
struct PowerControlLauncherView: View {
    var command: AskSystemCommand
    /// What the editor holds after the keyword: a duration such as `45m` or `18:30`.
    var query: String
    @ObservedObject var model: PowerControlLauncherModel
    @ObservedObject var keepAwake: KeepAwakeService
    @ObservedObject var keyboardLock: KeyboardLockService
    @ObservedObject var sleepSettings: SystemSleepSettingsStore
    var feedback: String?
    /// The launcher's results area; the list takes up any extra so the footer stays at the bottom.
    var viewportHeight: CGFloat = Self.height
    var now: () -> Date = Date.init
    var onPerform: (PowerControlRow.Action) -> Void

    @State private var hovered: String?

    static let height: CGFloat = 430
    static let rowHeight: CGFloat = 46

    var body: some View {
        // A running countdown ticks every second; otherwise the times of day only move by the minute.
        TimelineView(.periodic(from: now(), by: ticking ? 1 : 30)) { _ in
            let state = state(at: now())
            let rows = PowerControlLauncherModel.rows(for: command, query: query, state: state)
            let selected = model.selectedIndex(in: rows)
            VStack(spacing: 0) {
                Rectangle().fill(AskTheme.separator).frame(height: 1).padding(.horizontal, 12)
                statusCard(state).padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 8)
                Text(L(sectionKey(state))).font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(StudioTheme.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22).padding(.bottom, 4)
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            rowView(row, number: number(of: index, in: rows), selected: index == selected)
                        }
                    }
                    .padding(.horizontal, 8)
                }
                .frame(maxHeight: .infinity)
                Rectangle().fill(AskTheme.separator).frame(height: 1).padding(.horizontal, 12)
                footer(rows: rows, selected: selected)
            }
        }
        .frame(height: max(Self.height, viewportHeight), alignment: .top)
        .onAppear { if command == .keepAwake { sleepSettings.refresh() } }
        .onChange(of: query) { _ in model.queryChanged() }
        .onDisappear { model.reset() }
        .accessibilityIdentifier("power.launcher.\(command.rawValue)")
    }

    private var ticking: Bool {
        switch command {
        case .keepAwake: keepAwake.session?.endsAt != nil
        default: keyboardLock.session != nil
        }
    }

    private func state(at date: Date) -> PowerControlState {
        PowerControlState(keepAwake: keepAwake.session, keyboardLock: keyboardLock.session,
                          keyboardPermission: keyboardLock.hasPermission, preferences: .current, now: date,
                          needsScreenLockRestore: keepAwake.needsScreenLockRestore)
    }

    private func sectionKey(_ state: PowerControlState) -> String {
        switch command {
        case .keepAwake: state.keepAwake == nil ? "power.keepAwake.section.start" : "power.keepAwake.section.change"
        default: "power.keyboardLock.section"
        }
    }

    private func number(of index: Int, in rows: [PowerControlRow]) -> Int? {
        guard rows[index].action != nil else { return nil }
        let position = rows[..<index].filter { $0.action != nil }.count + 1
        return position <= 9 ? position : nil
    }

    // MARK: Status

    @ViewBuilder
    private func statusCard(_ state: PowerControlState) -> some View {
        switch command {
        case .lockKeyboard: keyboardStatus(state)
        default: keepAwakeStatus(state)
        }
    }

    private func keepAwakeStatus(_ state: PowerControlState) -> some View {
        let session = state.keepAwake
        let title: String, badge: String, detail: String
        if let session {
            title = session.mode == .withoutScreenLock ? L("power.keepAwake.unlocked")
                : L(session.mode == .display ? "power.keepAwake.status.on" : "power.keepAwake.status.systemOn")
            badge = session.remaining(at: state.now).map { L("power.keepAwake.remainingShort",
                                                              PowerControlDuration.countdown($0)) }
                ?? L("power.keepAwake.untilOff")
            let elapsed = L("power.keepAwake.elapsed", PowerControlDuration.label(max(60, state.now.timeIntervalSince(session.startedAt))))
            detail = session.endsAt.map { L("power.keepAwake.endsAt", PowerControlDuration.clock($0)) + " · " + elapsed }
                ?? elapsed
        } else {
            title = L("power.keepAwake.status.off")
            badge = L("power.status.off")
            detail = sleepSettings.settings?.summary ?? L("power.keepAwake.status.offDetail")
        }
        return card(active: session != nil, tint: StudioTheme.success,
                    icon: AnyView(keepAwakeIcon(session, now: state.now)),
                    title: title, badge: badge, detail: detail, switchOn: session != nil)
    }

    @ViewBuilder
    private func keepAwakeIcon(_ session: KeepAwakeSession?, now: Date) -> some View {
        if let session, let fraction = session.fractionRemaining(at: now) {
            ZStack {
                Circle().stroke(StudioTheme.success.opacity(0.22), lineWidth: 4)
                Circle().trim(from: 0, to: fraction)
                    .stroke(StudioTheme.success, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: "cup.and.saucer.fill").font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(StudioTheme.success)
            }
            .padding(3)
        } else {
            Image(systemName: session == nil ? "moon.zzz.fill" : "cup.and.saucer.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(session == nil ? StudioTheme.textSecondary : StudioTheme.success)
        }
    }

    private func keyboardStatus(_ state: PowerControlState) -> some View {
        let escape = state.preferences.keyboardLockEscapeUnlocks
        let title: String, detail: String, badge: String
        if state.keyboardLock != nil {
            title = L("power.keyboardLock.hud.title"); badge = L("power.status.on")
            detail = L("power.keyboardLock.status.lockedDetail")
        } else if !state.keyboardPermission {
            title = L("power.keyboardLock.permission.title"); badge = L("power.status.needsAccess")
            detail = L("power.keyboardLock.permission.detail")
        } else {
            title = L("power.keyboardLock.status.title"); badge = L("power.status.off")
            detail = L(escape ? "power.keyboardLock.status.detail" : "power.keyboardLock.status.detailNoEscape")
        }
        return card(active: state.keyboardLock != nil, tint: StudioTheme.warning,
                    icon: AnyView(Image(systemName: state.keyboardPermission ? "keyboard" : "hand.raised.fill")
                        .font(.system(size: 19, weight: .semibold)).foregroundStyle(StudioTheme.warning)),
                    title: title, badge: badge, detail: detail, switchOn: nil, attention: !state.keyboardPermission)
    }

    private func card(active: Bool, tint: Color, icon: AnyView, title: String, badge: String, detail: String,
                      switchOn: Bool?, attention: Bool = false) -> some View {
        HStack(spacing: 14) {
            icon.frame(width: 46, height: 46)
                .background((active || attention ? tint : StudioTheme.textTertiary).opacity(active ? 0.14 : 0.12),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(title).font(.system(size: 15, weight: .bold)).foregroundStyle(StudioTheme.textPrimary)
                        .lineLimit(1)
                    Text(badge).font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(active || attention ? tint : StudioTheme.textSecondary)
                        .padding(.horizontal, 7).frame(height: 19)
                        .background((active || attention ? tint : StudioTheme.textTertiary).opacity(0.15), in: Capsule())
                        .accessibilityIdentifier("power.status.badge")
                }
                Text(detail).font(.system(size: 12)).foregroundStyle(StudioTheme.textSecondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let switchOn {
                Capsule().fill(switchOn ? StudioTheme.success : StudioTheme.textTertiary.opacity(0.35))
                    .frame(width: 38, height: 22)
                    .overlay(alignment: switchOn ? .trailing : .leading) {
                        Circle().fill(.white).shadow(color: .black.opacity(0.2), radius: 1, y: 1).padding(2)
                    }
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(active ? tint.opacity(0.08) : AskTheme.panelCard,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(active ? tint.opacity(0.35) : AskTheme.cardBorder))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("power.status")
    }

    // MARK: Rows

    private func rowView(_ row: PowerControlRow, number: Int?, selected: Bool) -> some View {
        Button {
            guard let action = row.action else { return }
            model.select(row)
            onPerform(action)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: row.symbol).font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(row.action == nil ? StudioTheme.textTertiary
                        : row.tone == .stop ? StudioTheme.danger : selected ? AskTheme.accent : StudioTheme.textSecondary)
                    .frame(width: 32, height: 32)
                    .background(AskTheme.launcherTile, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title).font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(row.action == nil ? StudioTheme.textSecondary : StudioTheme.textPrimary)
                    Text(row.subtitle).font(.system(size: 11.5)).foregroundStyle(AskTheme.launcherResultDetail)
                }
                .lineLimit(1)
                Spacer(minLength: 8)
                if selected {
                    keycap("↩")
                } else if let number {
                    keycap("⌘\(number)")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: Self.rowHeight)
            .background(selected ? AskTheme.launcherSelection : hovered == row.id && row.action != nil
                ? AskTheme.hoverFill : Color.clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(row.action == nil)
        .onHover { hovered = $0 ? row.id : (hovered == row.id ? nil : hovered) }
        .accessibilityLabel(row.title)
        .accessibilityValue(row.subtitle)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("power.row.\(row.id)")
    }

    private func keycap(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(StudioTheme.textTertiary)
            .padding(.horizontal, 6).frame(height: 20)
            .background(AskTheme.launcherShortcutFill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(AskTheme.launcherShortcutEdge))
    }

    private func footer(rows: [PowerControlRow], selected: Int?) -> some View {
        HStack(spacing: 14) {
            Text(feedback ?? L(command == .keepAwake ? "power.keepAwake.keys" : "power.keyboardLock.keys"))
                .lineLimit(1)
            Spacer(minLength: 8)
            if let selected, rows.indices.contains(selected) {
                Text(rows[selected].title + " ↩").lineLimit(1).foregroundStyle(StudioTheme.textSecondary)
            }
        }
        .font(.system(size: 11.5)).foregroundStyle(StudioTheme.textTertiary)
        .padding(.horizontal, 14).frame(height: 30)
    }
}
