import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Typeflux

@Suite("System info clipboard action", .serialized, .exclusiveUIState)
@MainActor
struct SystemInfoVisualTests {
    private func launcher(light: Bool = false, facts: SystemInfoFacts = SystemInfoFixtures.laptop(),
                          filter: String = "",
                          inspect: (NSWindow, AskConversationModel) async throws -> Void = { _, _ in },
                          prepare: (AskConversationModel) -> Void = { _ in }) async throws {
        let previousStore = KeychainTokenStore.useInMemoryStoreForTesting
        KeychainTokenStore.useInMemoryStoreForTesting = true
        _ = AuthState.shared
        KeychainTokenStore.useInMemoryStoreForTesting = previousStore
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        let model = fixture.model
        let store = SystemInfoStore(reader: FakeSystemInfoReader(facts), now: { SystemInfoFixtures.now })
        store.refresh()
        await store.settle()
        model.systemInfoStore = store
        model.launcherDraft.text = "sys"
        #expect(model.enterLauncherKeywordFromText(pluginID: AskSystemInfoPlugin.id))
        model.launcherDraft.text = filter
        prepare(model)
        let size = NSSize(width: AskMetrics.launcherWidth, height: 660)
        let window = AskTestVoiceWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                                        backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        let hosting = NSHostingView(rootView: AskLauncherView(model: model, onDismiss: {}, onHeightChange: { _ in })
            // Bitmap capture cannot reproduce the window server's translucent backdrop.
            .environment(\.askGlassMaterialOverride, .opaque)
            .frame(width: size.width, height: size.height, alignment: .top))
        hosting.frame = NSRect(origin: .zero, size: size)
        window.contentView = hosting
        window.orderFront(nil)
        defer { window.orderOut(nil); window.close() }
        try await Task.sleep(for: .milliseconds(400))
        #expect(model.showsSystemInfo)
        try await inspect(window, model)
    }

    @Test(arguments: AppLanguage.allCases, [false, true])
    func `summary copies through its accessibility action`(language: AppLanguage, light: Bool) async throws {
        _ = NSApplication.shared
        // SwiftUI only exposes its accessibility tree when an assistive client requests it.
        let attribute = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let previousAccessibility = NSApp.accessibilityAttributeValue(attribute)
        NSApp.accessibilitySetValue(true, forAttribute: attribute)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("system.info.summary.\(UUID().uuidString)"))
        let previous = AskQuickResults.pasteboard
        AskQuickResults.pasteboard = pasteboard
        defer {
            NSApp.accessibilitySetValue(previousAccessibility ?? false, forAttribute: attribute)
            AskQuickResults.pasteboard = previous
            pasteboard.releaseGlobally()
        }
        try await withSystemMonitorLanguageAsync(language) {
            try await launcher(light: light,
                               inspect: { window, model in
                                   let button = try SettingsBehaviorTestSupport.button(
                                       L("system.info.copySummary"),
                                       in: window
                                   )
                                   #expect(button
                                       .value("accessibilityIdentifier") as? String == "system.info.copySummary")
                                   try button.press()
                                   for _ in 0 ..< 100 where pasteboard.string(forType: .string) == nil {
                                       try await Task.sleep(for: .milliseconds(10))
                                   }
                                   let snapshot = try #require(model.systemInfoStore.snapshot)
                                   #expect(pasteboard.string(forType: .string) == SystemInfoReport.summary(snapshot))
                                   #expect(model.showsSystemInfo, "copying keeps the configuration open")
                               })
        }
    }

}
