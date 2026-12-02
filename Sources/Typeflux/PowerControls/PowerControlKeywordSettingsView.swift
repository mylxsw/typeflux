import SwiftUI

/// Settings → Keywords → Keep Awake or Lock Keyboard: what Return does and how the state shows.
struct PowerControlKeywordSettingsView: View {
    var command: AskSystemCommand

    @AppStorage(PowerControlPreferences.keepAwakeDefaultMinutesKey) private var keepAwakeMinutes = 0
    @AppStorage(PowerControlPreferences.keepAwakeShowsMenuBarItemKey) private var showsMenuBarItem = true
    @AppStorage(PowerControlPreferences.keepAwakeShowsCountdownKey) private var showsCountdown = true
    @AppStorage(PowerControlPreferences.keepAwakeStopsOnLowBatteryKey) private var stopsOnLowBattery = true
    @AppStorage(PowerControlPreferences.keyboardLockDefaultMinutesKey) private var lockMinutes = 10
    @AppStorage(PowerControlPreferences.keyboardLockEscapeUnlocksKey) private var escapeUnlocks = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if command == .keepAwake {
                Picker(L("power.settings.defaultDuration"), selection: $keepAwakeMinutes) {
                    ForEach(PowerControlPreferences.keepAwakeMinuteChoices, id: \.self) { minutes in
                        Text(minutes == 0 ? L("power.keepAwake.untilOff") : PowerControlDuration.label(TimeInterval(minutes * 60)))
                            .tag(minutes)
                    }
                }
                .accessibilityIdentifier("power.settings.keepAwake.duration")
                Toggle(L("power.settings.menuBar"), isOn: $showsMenuBarItem)
                Toggle(L("power.settings.countdown"), isOn: $showsCountdown).disabled(!showsMenuBarItem)
                    .padding(.leading, 18)
                Toggle(L("power.settings.lowBattery", KeepAwakeService.lowBatteryPercent), isOn: $stopsOnLowBattery)
                Text(L("power.settings.keepAwake.hint")).foregroundStyle(StudioTheme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Picker(L("power.settings.defaultDuration"), selection: $lockMinutes) {
                    ForEach(PowerControlPreferences.keyboardLockMinuteChoices, id: \.self) { minutes in
                        Text(minutes == 0 ? L("power.keyboardLock.untilUnlocked") : PowerControlDuration.label(TimeInterval(minutes * 60)))
                            .tag(minutes)
                    }
                }
                .accessibilityIdentifier("power.settings.keyboardLock.duration")
                Toggle(L("power.settings.escapeUnlocks"), isOn: $escapeUnlocks)
                Text(L("power.settings.keyboardLock.hint")).foregroundStyle(StudioTheme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 12))
    }
}
