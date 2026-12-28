import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct HotkeySettingsViewTests {
    private let binding = HotkeyBinding(
        keyCode: 15,
        modifierFlags: UInt(NSEvent.ModifierFlags.control.union(.option).rawValue)
    )

    @Test func `feature triggers share bindings and reject occupied keys`() async throws {
        try await SettingsBehaviorTestSupport.withFixture { store in
            let model = HotkeySettingsModel(settingsStore: store, workflows: .shared)
            #expect(model.setHotkey(binding, for: BuiltInHotkey.ask) == nil)
            #expect(store.askHotkey == binding)
            #expect(model.row(for: .builtIn(.ask))?.binding == binding)
            #expect(model.setHotkey(binding, for: AppHotkeyAction.openChat) != nil)
            #expect(store.actionHotkeys[.openChat] == nil)
            store.setHotkey(nil, for: BuiltInHotkey.ask)
            #expect(model.setHotkey(binding, for: AppHotkeyAction.openChat) == nil)
            #expect(model.row(for: .action(.openChat))?.binding == binding)
            #expect(model.setHotkey(binding, for: BuiltInHotkey.ask) != nil)
            #expect(store.askHotkey == nil)
        }
    }

    @Test func `feature triggers follow their page grouping and clear the shared binding`() async throws {
        try await SettingsBehaviorTestSupport.withFixture { store in
            AppLocalization.shared.setLanguage(.simplifiedChinese)
            store.askAgentExecutionMode = .bounded
            for feature in [FeatureTriggerSettingsView.Feature.launcher, .chat] {
                store.askHotkey = binding
                store.setHotkey(binding, for: AppHotkeyAction.openChat)
                let page = feature == .launcher
                    ? AnyView(LauncherSettingsView(settings: store))
                    : AnyView(AskToolsSettingsView(settings: store))
                try await render(page.padding(20), size: NSSize(width: 600, height: 1400),
                                 name: feature.identifier) { window in
                    let controls = SettingsBehaviorTestSupport.elements(in: window)
                    let triggerControl = controls.first {
                        $0.value("accessibilityIdentifier") as? String == feature.identifier
                    }
                    let trigger = try #require(triggerControl)
                    #expect(trigger.frame.width > 0)
                    for other in controls {
                        let identifier = other.value("accessibilityIdentifier") as? String
                        if identifier == "launcher.settings.position"
                            || identifier == "agent.settings.newConversationStorage" {
                            #expect(trigger.frame.minY > other.frame.maxY)
                        }
                    }
                    if feature == .chat {
                        let summaryControl = controls.first {
                            $0.value("accessibilityIdentifier") as? String == "agent.overview.summary"
                        }
                        let summary = try #require(summaryControl)
                        #expect(summary.frame.minY > trigger.frame.maxY)
                        #expect(SettingsBehaviorTestSupport.contains(L("agent.section.general"), in: window))
                        for removedHeading in ["ask.steps.section", "ask.title.section", "ask.temporary.settings.section"] {
                            #expect(!SettingsBehaviorTestSupport.contains(L(removedHeading), in: window))
                        }
                        #expect(!controls.contains {
                            $0.value("accessibilityIdentifier") as? String == "agent.settings.confirmLeavingTemporary"
                        })
                        var previousFrame = trigger.frame
                        for identifier in ["agent.settings.newConversationStorage", "agent.settings.executionMode",
                                           "agent.settings.maxSteps",
                                           "agent.settings.automaticTitles"] {
                            let nextControl = controls.first {
                                $0.value("accessibilityIdentifier") as? String == identifier
                            }
                            let next = try #require(nextControl)
                            #expect(previousFrame.minY > next.frame.maxY)
                            // Adjacent rows belong to one card rather than separate sections.
                            #expect(previousFrame.minY - next.frame.maxY < 50)
                            previousFrame = next.frame
                        }
                    }
                    try trigger.press()
                    try await SettingsBehaviorTestSupport.wait {
                        SettingsBehaviorTestSupport.contains(L("hotkeys.recording"), in: window)
                    }
                    // Clicking again cancels recording without changing the stored shortcut.
                    try trigger.press()
                    try await SettingsBehaviorTestSupport.wait {
                        !SettingsBehaviorTestSupport.contains(L("hotkeys.recording"), in: window)
                    }
                    let clearControl = SettingsBehaviorTestSupport.elements(in: window).first {
                        $0.value("accessibilityIdentifier") as? String == feature.identifier + ".unset"
                    }
                    let clear = try #require(clearControl)
                    try clear.press()
                    if feature == .launcher {
                        #expect(store.askHotkey == nil)
                    } else {
                        #expect(store.actionHotkeys[.openChat] == nil)
                    }
                }
            }
        }
    }

    private func render(_ view: some View, size: NSSize, name: String, light: Bool = false,
                        check: (NSWindow) async throws -> Void = { _ in }) async throws {
        _ = NSApplication.shared
        NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        defer { NSApp.accessibilitySetValue(false, forAttribute: .init(rawValue: "AXEnhancedUserInterface")) }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        let hosting = NSHostingView(rootView: view.frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(StudioTheme.windowBackground))
        hosting.frame = NSRect(origin: .zero, size: size)
        window.contentView = hosting
        window.orderFront(nil)
        defer { window.orderOut(nil); window.close() }
        try await Task.sleep(for: .milliseconds(180))
        hosting.layoutSubtreeIfNeeded()
        try await check(window)
    }

    @Test func `clipboard change shortcut opens the shortcuts tab`() async throws {
        try await SettingsBehaviorTestSupport.withFixture { store in
            let model = StudioViewModel(settingsStore: store, historyStore: SQLiteHistoryStore(
                baseDir: FileManager.default.temporaryDirectory.appendingPathComponent("hotkeys-link-\(UUID())")
            ), initialSection: .launcher)
            try await SettingsBehaviorTestSupport.withWindow(StudioView(viewModel: model, launcherPane: .clipboard),
                                                              width: 1100, height: 1000) { window, _ in
                try SettingsBehaviorTestSupport.button(L("clipboard.settings.shortcut.change"), in: window).press()
                try await SettingsBehaviorTestSupport.wait {
                    SettingsBehaviorTestSupport.contains(BuiltInHotkey.history.title, in: window)
                }
                #expect(model.currentSection == .settings)
                #expect(!SettingsBehaviorTestSupport.contains(L("settings.launchAtLogin.title"), in: window))
            }
        }
    }

    @Test func `keyword templates open a preselected draft without saving on cancel`() async throws {
        try await SettingsBehaviorTestSupport.withFixture { store in
            let viewModel = StudioViewModel(settingsStore: store, historyStore: SQLiteHistoryStore(
                baseDir: FileManager.default.temporaryDirectory.appendingPathComponent("hotkeys-template-\(UUID())")
            ), initialSection: .settings)
            try await SettingsBehaviorTestSupport.withWindow(
                HotkeySettingsView(viewModel: viewModel, settingsStore: store, compact: true), width: 520, height: 980
            ) { window, _ in
                try await Task.sleep(for: .milliseconds(100))
                let elements = SettingsBehaviorTestSupport.elements(in: window)
                let containsTextField = elements.contains { $0.role == NSAccessibility.Role.textField.rawValue }
                #expect(!containsTextField)
                let templates = elements.filter {
                    ($0.value("accessibilityIdentifier") as? String ?? "").hasPrefix("hotkeys.keyword.template.")
                }
                #expect(templates.count == 3)
                let template = try #require(templates.first {
                    $0.value("accessibilityIdentifier") as? String == "hotkeys.keyword.template.rw"
                })
                for item in templates {
                    #expect(abs(item.frame.height - TFControlSize.regular.height) < 1)
                }
                try template.press()
                try await SettingsBehaviorTestSupport.wait { window.attachedSheet != nil }
                let sheet = try #require(window.attachedSheet)
                try await SettingsBehaviorTestSupport.wait {
                    SettingsBehaviorTestSupport.elements(in: sheet).contains {
                        $0.role == NSAccessibility.Role.popUpButton.rawValue && $0.text.contains("rw")
                    }
                }
                let picker = try #require(SettingsBehaviorTestSupport.elements(in: sheet).first {
                    $0.role == NSAccessibility.Role.popUpButton.rawValue
                })
                #expect(picker.text.contains("rw"))
                #expect(store.keywordHotkeys.isEmpty)
                try SettingsBehaviorTestSupport.button(L("hotkeys.keyword.sheet.record"), in: sheet).press()
                try await SettingsBehaviorTestSupport.wait {
                    SettingsBehaviorTestSupport.contains(L("hotkeys.recording"), in: sheet)
                }
                try SettingsBehaviorTestSupport.button(L("ask.workflow.cancel"), in: sheet).press()
                try await SettingsBehaviorTestSupport.wait { window.attachedSheet == nil }
                #expect(store.keywordHotkeys.isEmpty)

                // Canceling a draft also releases its recorder before another row records.
                let keys = try #require(SettingsBehaviorTestSupport.elements(in: window).first {
                    $0.value("accessibilityIdentifier") as? String == "hotkeys.binding.builtIn.activation"
                })
                try keys.press()
                try await SettingsBehaviorTestSupport.wait {
                    SettingsBehaviorTestSupport.contains(L("hotkeys.recording"), in: window)
                }
                try keys.press()
            }
        }
    }

    @Test func `keyword edit ends row recording and preserves the shortcut on save`() async throws {
        try await SettingsBehaviorTestSupport.withFixture { store in
            let shortcut = KeywordHotkey(binding: binding, keyword: "fy", pluginID: AskTranslatePlugin.id)
            store.keywordHotkeys = [shortcut]
            let viewModel = StudioViewModel(settingsStore: store, historyStore: SQLiteHistoryStore(
                baseDir: FileManager.default.temporaryDirectory.appendingPathComponent("hotkeys-edit-\(UUID())")
            ), initialSection: .settings)
            try await SettingsBehaviorTestSupport.withWindow(
                HotkeySettingsView(viewModel: viewModel, settingsStore: store, compact: true), width: 520, height: 980
            ) { window, _ in
                @MainActor func control(_ identifier: String) throws -> SettingsBehaviorTestSupport.Element {
                    try #require(SettingsBehaviorTestSupport.elements(in: window).first {
                        $0.value("accessibilityIdentifier") as? String == identifier
                    })
                }
                try await Task.sleep(for: .milliseconds(100))
                try control("hotkeys.binding.keyword." + shortcut.id.uuidString).press()
                try await SettingsBehaviorTestSupport.wait {
                    SettingsBehaviorTestSupport.contains(L("hotkeys.recording"), in: window)
                }
                try control("hotkeys.keyword.edit." + shortcut.id.uuidString).press()
                try await SettingsBehaviorTestSupport.wait { window.attachedSheet != nil }
                let sheet = try #require(window.attachedSheet)
                try await SettingsBehaviorTestSupport.wait {
                    SettingsBehaviorTestSupport.elements(in: sheet).contains {
                        $0.value("accessibilityIdentifier") as? String == "hotkeys.keyword.sheet.keyword"
                    }
                }
                #expect(!SettingsBehaviorTestSupport.contains(L("hotkeys.recording"), in: window.contentView!))
                let save = try #require(SettingsBehaviorTestSupport.elements(in: sheet).first {
                    $0.value("accessibilityIdentifier") as? String == "hotkeys.keyword.sheet.save"
                })
                try save.press()
                try await SettingsBehaviorTestSupport.wait { window.attachedSheet == nil }
                #expect(store.keywordHotkeys == [shortcut])
            }
        }
    }

}
