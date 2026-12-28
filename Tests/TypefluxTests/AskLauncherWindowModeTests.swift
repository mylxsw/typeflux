import AppKit
import Testing
@testable import Typeflux

@Suite("Launcher window mode", .exclusiveUIState)
@MainActor
struct AskLauncherWindowModeTests {
    @Test func `defaults to complete and persists both modes`() throws {
        let suite = "launcher-window-mode-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        #expect(settings.askLauncherWindowMode == .complete)
        for mode in AskLauncherWindowMode.allCases {
            settings.askLauncherWindowMode = mode
            #expect(SettingsStore(defaults: defaults).askLauncherWindowMode == mode)
        }
        defaults.set("unknown", forKey: "ask.launcher.windowMode")
        #expect(settings.askLauncherWindowMode == .complete)
    }

    @Test func `settings selection writes through and reloads`() throws {
        let suite = "launcher-window-mode-view-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = StudioViewModel(settingsStore: settings, historyStore: SQLiteHistoryStore(baseDir: root),
                                    initialSection: .settings,
                                    modelLibrary: AskModelLibrary(defaults: defaults, automaticallyLoadsCatalog: false))
        model.setLauncherWindowMode(.simple)
        #expect(model.launcherWindowMode == .simple)
        #expect(settings.askLauncherWindowMode == .simple)
        model.setLauncherWindowMode(.complete)
        #expect(model.launcherWindowMode == .complete)
        #expect(settings.askLauncherWindowMode == .complete)
    }

    @Test func `simple only collapses an idle draft and ignores captured context`() {
        var draft = AskDraft(includeScreenshot: true, screenshot: "image", selection: "Selected text", source: "Safari")
        #expect(AskLauncherWindowMode.simple.isCollapsed(draft: draft))
        #expect(!AskLauncherWindowMode.complete.isCollapsed(draft: draft))
        #expect(!AskLauncherWindowMode.simple.isCollapsed(draft: draft, engaged: true))
        draft.text = "query"
        #expect(!AskLauncherWindowMode.simple.isCollapsed(draft: draft))
        draft.text = ""
        draft.references = [.init(messageId: "m", text: "Quote")]
        #expect(!AskLauncherWindowMode.simple.isCollapsed(draft: draft))
        draft.references = []
        draft.attachments = [.init(kind: .file, name: "notes.txt", text: "Notes")]
        #expect(!AskLauncherWindowMode.simple.isCollapsed(draft: draft))
        draft.attachments = []
        draft.skills = ["skill"]
        #expect(!AskLauncherWindowMode.simple.isCollapsed(draft: draft))
        draft.skills = []
        draft.mcpServers = ["server"]
        #expect(!AskLauncherWindowMode.simple.isCollapsed(draft: draft))
        draft.mcpServers = []
        #expect(AskLauncherWindowMode.simple.isCollapsed(draft: draft))
    }

}
