import AppKit

extension AskConversationModel {
    /// Keep Awake or Lock Keyboard when its page fills the launcher.
    var powerControlCommand: AskSystemCommand? {
        guard let pluginID = plugins.keyword?.pluginID, let command = AskSystemCommand(pluginID: pluginID),
              command.isPowerControl else { return nil }
        return command
    }

    func powerControlState(at date: Date = Date()) -> PowerControlState {
        PowerControlState(keepAwake: keepAwake.session, keyboardLock: keyboardLock.session,
                          keyboardPermission: keyboardLock.hasPermission, preferences: .current, now: date,
                          needsScreenLockRestore: keepAwake.needsScreenLockRestore)
    }

    /// The page's rows for what is typed now.
    func powerControlRows(at date: Date = Date()) -> [PowerControlRow] {
        guard let command = powerControlCommand else { return [] }
        return PowerControlLauncherModel.rows(for: command, query: launcherDraft.text, state: powerControlState(at: date))
    }

    /// Opens a power control's page, with the keyword the user gave it, from search or the directory.
    func enterPowerControl(_ command: AskSystemCommand) -> PluginActionOutcome {
        let keyword = plugins.availableKeywords.first { $0.pluginID == command.id }
            ?? AskKeyword(keyword: command.defaultKeyword, pluginID: command.id)
        powerControl.reset()
        plugins.enter(keyword, waitingForInput: false)
        launcherDraft.text = ""
        plugins.update(text: "", selection: launcherDraft.sentSelection, language: AppLocalization.shared.language)
        return .stay
    }

    /// A key on the page: the arrows choose, Return and ⌘1… run.
    func handlePowerControlKey(_ key: PowerControlKey) -> PluginActionOutcome? {
        let effect = powerControl.handle(key, rows: powerControlRows())
        switch effect {
        case .unhandled: return nil
        case .handled: return .stay
        case let .perform(action): return performPowerControl(action)
        }
    }

    /// Carries out a row. A change the user can see elsewhere (the menu bar, the HUD) closes the launcher.
    func performPowerControl(_ action: PowerControlRow.Action) -> PluginActionOutcome {
        switch action {
        case let .keepAwake(.start(.withoutScreenLock, duration)):
            return requestWithoutScreenLock(duration: duration, switchingMode: false)
        case .keepAwake(.setMode(.withoutScreenLock)):
            return requestWithoutScreenLock(duration: nil, switchingMode: true)
        case let .keepAwake(command):
            do {
                try perform(command)
            } catch {
                confirm(L("power.keepAwake.failed"), for: .seconds(3))
                return .stay
            }
            if let toast = keepAwakeToast(for: command) { showPowerControlToast(toast) }
            finishPluginResult()
            return .close
        case let .lockKeyboard(duration):
            do {
                try keyboardLock.lock(duration: duration)
            } catch {
                confirm(L("power.keyboardLock.permission.title"), for: .seconds(3))
                return .stay
            }
            finishPluginResult()
            return .close
        case .unlockKeyboard:
            keyboardLock.unlock(.manual)
            return .stay
        case .openAccessibilitySettings:
            openAccessibilitySettings()
            return .stay
        }
    }

    private func requestWithoutScreenLock(duration: TimeInterval?, switchingMode: Bool) -> PluginActionOutcome {
        Task {
            await keepAwake.requestWithoutScreenLock(duration: duration, switchingMode: switchingMode)
        }
        finishPluginResult()
        return .close
    }

    private func perform(_ command: KeepAwakeCommand) throws {
        switch command {
        case let .start(mode, duration): try keepAwake.start(mode: mode, duration: duration)
        case .stop: keepAwake.stop(.manual)
        case let .extend(seconds): keepAwake.extend(by: seconds)
        case let .setDuration(seconds): keepAwake.setDuration(seconds)
        case let .setMode(mode): try keepAwake.setMode(mode)
        case .restoreScreenLock: keepAwake.retryScreenLockRestore()
        }
    }

    /// What the toast says after a change, read from the state the change left.
    func keepAwakeToast(for command: KeepAwakeCommand) -> PowerControlToast.Content? {
        guard let session = keepAwake.session else {
            return command == .stop ? .init(symbol: "moon.zzz.fill", title: L("power.keepAwake.toast.off"),
                                            subtitle: L("power.keepAwake.toast.offDetail")) : nil
        }
        let title = L(session.mode == .display ? "power.keepAwake.toast.on" : "power.keepAwake.toast.systemOn")
        let subtitle = session.endsAt.map { endsAt in
            PowerControlDuration.label(endsAt.timeIntervalSince(session.startedAt)) + " · "
                + L("power.keepAwake.endsAt", PowerControlDuration.clock(endsAt))
        } ?? L("power.keepAwake.untilOff")
        return .init(symbol: session.mode == .display ? "cup.and.saucer.fill" : "cup.and.saucer", title: title,
                     subtitle: subtitle)
    }
}
