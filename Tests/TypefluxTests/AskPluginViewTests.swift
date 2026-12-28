import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Ask plugin views", .exclusiveUIState)
struct AskPluginViewTests {
    @MainActor @Test(arguments: [false, true], AppLanguage.allCases)
    func reminderPermissionCardHasRoomForItsContentAndVisibleAction(dark: Bool, language: AppLanguage) async throws {
        let oldLanguage = AppLocalization.shared.language
        AppLocalization.shared.setLanguage(language)
        defer { AppLocalization.shared.setLanguage(oldLanguage) }
        for denied in [false, true] {
            let permission = AskPluginPermission(title: L("apple.search.permissionTitle"), icon: "apple-reminders")
            let message = L(denied ? "apple.search.accessDenied" : "apple.search.accessRequired")
            let action = AskPluginAction(kind: .rerun(["test": "true"]),
                                        title: L(denied ? "apple.search.reminderPermissions" : "apple.search.authorize"),
                                        symbol: "lock.open", shortcut: .enter)
            let actions = [action] + (denied ? [AskPluginAction(kind: .rerun(["test": "true"]),
                title: L("apple.search.recheckAccess"), symbol: "arrow.clockwise", shortcut: .commandR)] : [])
            let failure = AskPluginFailure(message: message, retry: false, actions: actions, permission: permission)
            let height = AskPluginResultsView.cardHeight(output: nil, failure: failure, comparing: false)
            #expect(height > 190 && height < 320)
            let display = AskPluginDisplay(title: "Reminders", symbol: "checklist",
                                           phase: .failed(.init(mode: .live, title: "Reminders"), failure))
            #expect(!AskPluginResultsView.showsSection(for: display))
            #expect(AskPluginResultsView.hint(for: display).isEmpty)
            let width = AskMetrics.launcherWidth - AskMetrics.launcherGutter * 2 - AskPluginResultsView.listPadding * 2
            let host = NSHostingView(rootView: AskPluginPermissionView(permission: permission, message: message,
                                                                     actions: actions, onAction: { _ in })
                .padding(16).frame(width: width + 32).background(AskTheme.composerSurface)
                .environment(\.controlActiveState, .key))
            let window = AskTestVoiceWindow(contentRect: .init(x: 0, y: 0, width: width + 32, height: height + 32),
                                            styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host; window.orderFront(nil)
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
            #expect(host.fittingSize.height <= height + 33)
        }
    }

    @MainActor
    @Test func largeListsScrollToKeyboardSelectionBeyondTheViewport() async throws {
        _ = NSApplication.shared
        NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        defer { NSApp.accessibilitySetValue(false, forAttribute: .init(rawValue: "AXEnhancedUserInterface")) }
        let plan = AskPluginPlan(mode: .live, title: "History")
        var output = AskPluginOutput(body: "", original: "", meta: [], source: "", actions: [], items:
            (0..<300).map { AskPluginItem(id: "row-\($0)", title: "History row \($0)") })
        func view() -> some View {
            AskPluginResultsView(display: AskPluginDisplay(title: "History", symbol: "doc.text",
                                                           phase: .done(plan, output), offersAskAI: false),
                                 question: "", onMain: {}, onAction: { _ in }, onAskAI: {}, onHighlight: { _ in })
        }
        let host = NSHostingView(rootView: view())
        let window = AskTestVoiceWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 400),
                                        styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(100))
        output.selectedItem = 299
        host.rootView = view()
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        var seen = Set<ObjectIdentifier>()
        func frame(of label: String, in node: Any) -> NSRect? {
            guard let object = node as? NSObject, seen.insert(ObjectIdentifier(object)).inserted else { return nil }
            if object.responds(to: NSSelectorFromString("accessibilityLabel")),
               object.value(forKey: "accessibilityLabel") as? String == label,
               object.responds(to: NSSelectorFromString("accessibilityFrame")) {
                return (object.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue
            }
            guard object.responds(to: NSSelectorFromString("accessibilityChildren")) else { return nil }
            for child in object.value(forKey: "accessibilityChildren") as? [Any] ?? [] {
                if let found = frame(of: label, in: child) { return found }
            }
            return nil
        }
        let selectedFrame = try #require(frame(of: "History row 299", in: window))
        #expect(selectedFrame.height > 0 && window.frame.intersects(selectedFrame),
                "Keyboard selection must bring an initially unbuilt row into the visible window")
    }

    @MainActor
    @Test func liveListKeepsTheSamePixelsWhileItsNextQueryRuns() async throws {
        _ = NSApplication.shared
        let plan = AskPluginPlan(mode: .live, title: "Keywords")
        let output = AskPluginOutput(body: "", original: "", meta: [], source: "", actions: [], items: [
            AskPluginItem(id: "notes", title: "Notes", actions: [])
        ])
        func view(_ pending: Bool) -> some View {
            AskPluginResultsView(display: AskPluginDisplay(title: "Keywords", symbol: "list.bullet",
                phase: pending ? .running(plan) : .done(plan, output), previous: pending ? output : nil),
                question: "note", onMain: {}, onAction: { _ in }, onAskAI: {}, onHighlight: { _ in })
                .background(AskTheme.composerSurface)
        }
        let size = NSSize(width: AskMetrics.launcherWidth, height: 160)
        let window = AskTestVoiceWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                                        backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let hosting = NSHostingView(rootView: view(false))
        window.contentView = hosting
        window.orderFront(nil)
        defer { window.close() }
        func pixels() throws -> Data {
            hosting.layoutSubtreeIfNeeded()
            let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            return try #require(bitmap.representation(using: .png, properties: [:]))
        }
        try await Task.sleep(for: .milliseconds(100))
        let settled = try pixels()
        hosting.rootView = view(true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(try pixels() == settled, "typing must not dim or rebuild the retained local list")
    }

    @MainActor
    @Test func historyListUsesTheExpandedViewportEvenWithABottomNote() async throws {
        _ = NSApplication.shared
        NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        defer { NSApp.accessibilitySetValue(false, forAttribute: .init(rawValue: "AXEnhancedUserInterface")) }
        let plan = AskPluginPlan(mode: .live, title: "History")
        let output = AskPluginOutput(body: "", original: "", meta: [], source: "", note: "Local chats",
                                     actions: [], items: (0..<30).map {
                                         AskPluginItem(id: "row-\($0)", title: "History row \($0)")
                                     })
        let viewport: CGFloat = 480
        let view = AskPluginResultsView(display: AskPluginDisplay(title: "History", symbol: "bubble.left.and.bubble.right",
            phase: .done(plan, output), offersAskAI: false), question: "", viewportHeight: viewport,
            onMain: {}, onAction: { _ in }, onAskAI: {}, onHighlight: { _ in })
        let window = AskTestVoiceWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: viewport),
                                        styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(100))
        window.contentView?.layoutSubtreeIfNeeded()
        var seen = Set<ObjectIdentifier>()
        func listFrame(in node: Any) -> NSRect? {
            guard let object = node as? NSObject, seen.insert(ObjectIdentifier(object)).inserted else { return nil }
            if object.responds(to: NSSelectorFromString("accessibilityIdentifier")),
               object.value(forKey: "accessibilityIdentifier") as? String == "ask.plugin.items",
               object.responds(to: NSSelectorFromString("accessibilityFrame")) {
                return (object.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue
            }
            guard object.responds(to: NSSelectorFromString("accessibilityChildren")) else { return nil }
            for child in object.value(forKey: "accessibilityChildren") as? [Any] ?? [] {
                if let frame = listFrame(in: child) { return frame }
            }
            return nil
        }
        let frame = try #require(listFrame(in: window))
        #expect(frame.height > 400, "the history list should use the space below its first six rows")
    }

    private let plan = AskPluginPlan(mode: .onSubmit, title: "Translate", meta: [AskPluginMeta(text: "English")])
    private func output(_ body: String = "Hola", note: String? = nil) -> AskPluginOutput {
        AskPluginOutput(body: body, original: "Hello", meta: [], source: "On this Mac", note: note, actions: [
            AskPluginAction(kind: .copy(body), title: "Copy", symbol: "doc", shortcut: .enter),
            AskPluginAction(kind: .writeBack(body), title: "Replace", symbol: "arrow", shortcut: .optionEnter)
        ])
    }

    private func display(_ phase: AskPluginSession.Phase, hint: AskKeyword? = nil, previous: AskPluginOutput? = nil,
                         comparing: Bool = false, highlighted: Int = 0) -> AskPluginDisplay {
        AskPluginDisplay(hint: hint, title: "Translate", symbol: "translate", phase: phase, previous: previous,
                         comparing: comparing, highlighted: highlighted)
    }

    @Test func theHintSaysWhatTheKeysDo() {
        #expect(AskPluginResultsView.hint(for: display(.waiting, hint: AskTranslatePlugin.keywords[0], highlighted: 1))
            == L("ask.plugin.hint.keyword"))
        #expect(AskPluginResultsView.hint(for: display(.waiting, hint: AskTranslatePlugin.keywords[0]))
            == L("ask.plugin.hint.keyword.enter"), "Return enters the highlighted keyword, and the bar says so")
        #expect(AskPluginResultsView.hint(for: display(.ready(plan), highlighted: 1)) == L("ask.launcher.hint"))
        #expect(AskPluginResultsView.hint(for: display(.waiting)).isEmpty, "esc closing goes without saying")
        #expect(AskPluginResultsView.hint(for: display(.ready(plan))) == L("ask.plugin.hint.ready"))
        #expect(AskPluginResultsView.hint(for: display(.running(plan))) == L("ask.plugin.hint.running"))
        #expect(AskPluginResultsView.hint(for: display(.done(plan, output())))
            == L("ask.plugin.hint.done", "Copy", "Replace") + " · " + L("ask.plugin.hint.askAI"))
        #expect(AskPluginResultsView.hint(for: display(.failed(plan, AskPluginFailure(message: "x")))) == L("ask.plugin.hint.failed"))
        #expect(AskPluginResultsView.hint(for: display(.failed(plan, AskPluginFailure(message: "x", retry: false)))).isEmpty)
        #expect(AskPluginResultsView.key(.enter) == "↩" && AskPluginResultsView.key(.optionEnter) == "⌥↩")
        #expect(AskPluginResultsView.key(.commandR) == "⌘R" && AskPluginResultsView.key(.commandD) == "⌘D")
        #expect(AskPluginResultsView.key(nil) == nil)
        #expect(AskPluginResultsView.key(.commandC) == "⌘C")
        #expect(display(.done(plan, output())).output?.body == "Hola")
        #expect(display(.waiting).output == nil && display(.waiting, highlighted: 1).asksAI)
    }

    @Test func chatHintsAvoidRepeatingTheActionButStillExplainAskAI() {
        let action = AskPluginAction(kind: .openChat, title: "Open chat", symbol: "macwindow", shortcut: .enter)
        let chat = AskPluginPlan(mode: .onSubmit, title: "Open chat", actions: [action])
        let hints: [AskKeyword?] = [AskOpenChatPlugin.keywords[0], nil]
        for hint in hints {
            #expect(AskPluginResultsView.hint(for: display(.ready(chat), hint: hint)).isEmpty)
            #expect(AskPluginResultsView.hint(for: display(.ready(chat), hint: hint, highlighted: 1))
                == L("ask.launcher.hint"))
        }
        #expect(AskPluginResultsView.rowHint(for: action) == "↩")
        #expect(AskPluginResultsView.rowHint(for: nil) == "↩")
        #expect(AskPluginResultsView.rowHint(for: output().action(for: .enter)) == "Copy  ↩")
    }

    @Test func hintsFollowThePluginsKeysAndActions() throws {
        let url = try #require(URL(string: "https://example.com/?q=x"))
        let search = AskPluginPlan(mode: .onSubmit, title: "Search", actions: [
            AskPluginAction(kind: .open(url), title: "Open", symbol: "safari", shortcut: .enter),
            AskPluginAction(kind: .copy(url.absoluteString), title: "Copy link", symbol: "link", shortcut: .commandC)
        ])
        var shown = display(.ready(search))
        shown.optionName = "Engine"
        #expect(AskPluginResultsView.hint(for: shown) == [L("ask.plugin.hint.action", "Open"), L("ask.plugin.hint.copy", "Copy link"),
                                                           L("ask.plugin.hint.option", "Engine"), L("ask.plugin.hint.askAI")]
                .joined(separator: " · "))
        shown.phase = .ready(plan)
        #expect(AskPluginResultsView.hint(for: shown) == L("ask.plugin.hint.ready") + " · " + L("ask.plugin.hint.option", "Engine"))
        let copyOnly = AskPluginOutput(body: "x", original: "y", meta: [], source: "s",
                                       actions: [AskPluginAction(kind: .copy("x"), title: "Copy", symbol: "doc", shortcut: .enter)])
        #expect(AskPluginResultsView.hint(for: display(.done(plan, copyOnly)))
            == L("ask.plugin.hint.action", "Copy") + " · " + L("ask.plugin.hint.askAI"))
        #expect(search.action(for: .commandC)?.title == "Copy link" && plan.action(for: .commandC) == nil)
    }

}

/// Opt-in renders of the launcher in keyword mode (set TYPEFLUX_ASK_SNAPSHOTS).
@Suite("Ask plugin snapshots", .serialized, .exclusiveUIState)
@MainActor
struct AskPluginVisualTests {
    func render<V: View>(_ view: V, size: NSSize, appearance: NSAppearance.Name, file: URL) async throws {
        let window = AskTestVoiceWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                                        backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: size)
        window.contentView = hosting
        window.orderFront(nil)
        defer { window.orderOut(nil); window.close() }
        try await Task.sleep(for: .milliseconds(600))
        hosting.layoutSubtreeIfNeeded()
        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: file)
    }

}

extension AskPluginVisualTests {
}

/// Real-looking translations for the screenshots.
private struct SnapshotEngine: AskTranslationEngine {
    func canTranslate(from source: String?, to target: String) async -> Bool { true }
    func translate(_ text: String, from source: String?, to target: String) async throws -> String {
        if text.hasPrefix("This update") { return "这次更新修复了外接显示器上超级搜索框位置偏移的问题，并让会议中的语音输入更加稳定。" }
        return "There is a meeting at 3 p.m. tomorrow; remember to bring the weekly report."
    }
}

extension AskPluginVisualTests {
}

/// A single word translated on this Mac, for the screenshots.
private struct SnapshotWordEngine: AskTranslationEngine {
    func canTranslate(from source: String?, to target: String) async -> Bool { true }
    func translate(_ text: String, from source: String?, to target: String) async throws -> String { "机缘巧合" }
}
