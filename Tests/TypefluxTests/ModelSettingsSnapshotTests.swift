import AppKit
import SwiftUI
import Testing
@testable import Typeflux

/// Review artifacts use production views with isolated settings and no provider requests.
@Suite("Model settings screenshots", .serialized, .exclusiveUIState)
@MainActor
struct ModelSettingsSnapshotTests {
    @Test func moreProviders() async throws {
        guard let path = ProcessInfo.processInfo.environment["TYPEFLUX_MODEL_MORE_SNAPSHOTS"] else { return }
        let directory = URL(fileURLWithPath: path)
        try await SettingsBehaviorTestSupport.withFixture { settings in
            settings.appLanguage = .simplifiedChinese
            settings.interfaceStyle = .classic
            AppLocalization.shared.setLanguage(.simplifiedChinese)
            let library = AskModelLibrary(defaults: settings.defaults, automaticallyLoadsCatalog: false)
            for dark in [true, false] {
                settings.appearanceMode = dark ? .dark : .light
                let model = StudioViewModel(settingsStore: settings,
                                            historyStore: FileHistoryStore(baseDir: directory.appendingPathComponent("history")),
                                            initialSection: .models, localModelManager: FixtureLocalModels(), modelLibrary: library)
                model.selectModelPageTab(.language)
                let view = StudioView(viewModel: model)
                    .environment(\.colorScheme, dark ? .dark : .light)
                try await SettingsBehaviorTestSupport.withWindow(view, width: 1280, height: 640, nativeWindow: true) { window, host in
                    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    try await checkMoreProviders(model, window: window, host: host, directory: directory, dark: dark)
                }
            }
        }
    }

    private func checkMoreProviders(_ model: StudioViewModel, window: NSWindow, host: NSView,
                                    directory: URL, dark: Bool) async throws {
        typealias Support = SettingsBehaviorTestSupport
        let moreID = "models.providers.more"
        let providerIDs = ["aimlAPI", "haryai", "hopscotch", "infer", "martllm", "trustedRouter"]
            .map { "models.providers." + $0 }
        func element(_ id: String) -> Support.Element? {
            Support.elements(in: host).first { $0.value("accessibilityIdentifier") as? String == id }
        }
        func scrollViews(_ view: NSView) -> [NSScrollView] {
            ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
        }
        let scroll = try #require(scrollViews(host).first { ($0.documentView?.bounds.height ?? 0) > $0.contentSize.height })
        let document = try #require(scroll.documentView)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, document.bounds.height - scroll.contentSize.height)))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await Support.wait("collapsed More row") { element(moreID)?.text == "已收起" }
        let more = try #require(element(moreID))
        #expect(more.label == "更多, 6 项")
        #expect(providerIDs.allSatisfy { element($0) == nil })
        if dark { try Support.snapshotContent(host, name: "01-more-collapsed-macos", directory: directory) }

        try more.press()
        func allVisible() -> Bool {
            host.layoutSubtreeIfNeeded()
            let viewport = window.convertToScreen(scroll.contentView.convert(scroll.contentView.bounds, to: nil))
            return ([moreID] + providerIDs).allSatisfy { id in
                guard let frame = element(id)?.frame, !frame.isEmpty else { return false }
                return viewport.insetBy(dx: -1, dy: -1).contains(frame)
            }
        }
        try await Task.sleep(for: .milliseconds(410))
        try await Support.wait("More and all six rows within the viewport after animation") { allVisible() }
        if dark { try Support.snapshotContent(host, name: "02-more-expanded-macos", directory: directory) }
        let expandedOffset = scroll.contentView.bounds.origin
        try #require(element("models.providers.infer")).press()
        try await Support.wait("Infer detail") {
            model.selectedLanguageProviderID == "infer" && element("models.provider.back") != nil
        }
        try #require(element("models.provider.back")).press()
        try await Support.wait("restored expanded list") {
            model.selectedLanguageProviderID == nil && element(moreID)?.text == "已展开"
        }
        #expect(scroll.contentView.bounds.origin == expandedOffset)
        #expect(allVisible())

        model.modelSearchQuery = "Infer"
        try await Support.wait("ungrouped Infer search result") {
            element(moreID) == nil && element("models.providers.infer") != nil
        }
        if !dark { try Support.snapshotContent(host, name: "03-more-search-macos", directory: directory) }
        model.modelSearchQuery = ""
        try await Support.wait("restored disclosure state") { element(moreID)?.text == "已展开" }
        try #require(element(moreID)).press()
        try await Support.wait("collapsed provider rows") { providerIDs.allSatisfy { element($0) == nil } }
    }

    @Test func screenshots() async throws {
        guard let directory = ProcessInfo.processInfo.environment["TYPEFLUX_MODEL_SNAPSHOTS"] else { return }
        let root = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try await SettingsBehaviorTestSupport.withFixture { settings in
            settings.appLanguage = .simplifiedChinese
            AppLocalization.shared.setLanguage(.simplifiedChinese)
            let library = AskModelLibrary(defaults: settings.defaults, automaticallyLoadsCatalog: false)
            for dark in [false, true] {
                settings.interfaceStyle = .classic
                settings.appearanceMode = dark ? .dark : .light
                let model = StudioViewModel(settingsStore: settings,
                                            historyStore: FileHistoryStore(baseDir: root
                                                .appendingPathComponent("history")),
                                            initialSection: .models, localModelManager: FixtureLocalModels(), modelLibrary: library)
                for name in [
                    "scenes",
                    "speech",
                    "language",
                    "provider",
                    "cloud",
                    "speech-provider",
                    "speech-google",
                    "speech-local",
                    "settings",
                    "hotkeys"
                ] {
                    model.navigate(to: name == "settings" || name == "hotkeys" ? .settings : .models)
                    model
                        .selectModelPageTab(name == "scenes" ? .scenes : name.hasPrefix("speech") ? .speech : .language)
                    if name == "provider" {
                        model.selectedLanguageProviderID = "openAI"
                    }
                    if name == "cloud" {
                        model.selectedLanguageProviderID = library.providers.first { $0.isCloud }?.id
                    }
                    if ["speech-provider", "speech-google", "speech-local"].contains(name) {
                        model.focusModelProvider(name == "speech-google" ? .googleCloud
                            : name == "speech-local" ? .localSTT : .whisperAPI)
                        model.isShowingSpeechProviderDetail = true
                    }
                    try await capture(
                        StudioView(viewModel: model, settingsPane: name == "hotkeys" ? .hotkeys : .appearance),
                        size: NSSize(width: 1100, height: 800),
                        style: .classic,
                        dark: dark,
                        file: root.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
                    )
                }
            }
        }
    }

    private func capture(_ view: some View, size: NSSize, style: InterfaceStyle = .liquidGlass,
                         dark: Bool = false, backdrop: Color = .black, file: URL) async throws {
        let screen = try #require(NSScreen.main)
        let inset: CGFloat = 20
        let area = NSRect(x: screen.visibleFrame.minX + 4,
                          y: screen.visibleFrame.maxY - size.height - inset * 2 - 4,
                          width: size.width + inset * 2, height: size.height + inset * 2)
        let back = NSWindow(contentRect: area, styleMask: .borderless, backing: .buffered, defer: false)
        back.isReleasedWhenClosed = false
        back.level = .floating
        back.contentView = NSHostingView(rootView: backdrop.frame(width: area.width, height: area.height))
        let panel = NSPanel(contentRect: area.insetBy(dx: inset, dy: inset),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        panel.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
            .environment(\.interfaceStyle, style).environment(\.colorScheme, dark ? .dark : .light))
        back.orderFrontRegardless()
        panel.orderFrontRegardless()
        defer {
            panel.orderOut(nil); panel.close()
            back.orderOut(nil); back.close()
        }
        try await Task.sleep(for: .milliseconds(900))
        panel.displayIfNeeded()
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = [
            "-x",
            "-R\(Int(area.minX)),\(Int(screen.frame.maxY - area.maxY)),\(Int(area.width)),\(Int(area.height))",
            file.path
        ]
        try capture.run()
        capture.waitUntilExit()
        #expect(capture.terminationStatus == 0)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }
}
