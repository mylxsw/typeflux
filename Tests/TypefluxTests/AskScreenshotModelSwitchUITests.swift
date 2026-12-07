import AppKit
import Testing
@testable import Typeflux

@Suite("Screenshot model switch in the launcher", .serialized, .exclusiveUIState)
@MainActor
struct AskScreenshotModelSwitchUITests {
    private let question = "这张读书记录里，哪一天读得最久？"
    private let textModel = "文本模型"
    private let imageModel = "图像模型"
    private static let previews = MediaExtractionModule(worker: .previews, healthDirectory: FileManager.default
        .temporaryDirectory.appendingPathComponent("ask-image-switch-" + UUID().uuidString), domain: .mediaPreviews)
    private static let previewRegistry = ModuleRegistry([previews.registration])

    @Test(arguments: [NSAppearance.Name.darkAqua, .aqua])
    func switchingModelsUpdatesTheVisibleLauncherAndSendsBothImages(appearance: NSAppearance.Name) async throws {
        let accessibility = AskWorkspaceTestAccessibility()
        defer { accessibility.restore() }
        let previousLanguage = AppLocalization.shared.language
        AppLocalization.shared.setLanguage(.simplifiedChinese)
        defer { AppLocalization.shared.setLanguage(previousLanguage) }

        let directory = ProcessInfo.processInfo.environment["TYPEFLUX_ASK_IMAGE_SWITCH_EVIDENCE"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        if directory != nil { try await Self.previewRegistry.start(.mediaPreviews) }

        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        let model = fixture.model
        model.modelLibrary.settings.askQuickAppSearchEnabled = false
        model.modelLibrary.settings.askQuickFileSearchEnabled = false
        await fixture.api.setCloudModels([
            .init(id: "text", name: textModel, vision: false),
            .init(id: "vision", name: imageModel, vision: true)
        ])
        await model.modelLibrary.refresh(api: fixture.api, token: "token")

        let controller = AskConversationWindowController(settings: model.modelLibrary.settings, model: model)
        controller.showLauncher()
        let window = try #require(controller.launcherWindow)
        window.appearance = NSAppearance(named: appearance)
        defer {
            AskGlassMenuPresenter.shared.hide()
            controller.dismissLauncher()
            controller.conversationWindow?.close()
        }
        try await wait { !model.capturing && model.owner == "owner" }
        model.selectModel("cloud:text", launcher: true)
        model.handle(.askAI, image: try readingLog())
        try await wait { model.launcherDraft.attachedImageCount == 2 }
        model.launcherDraft.storesLocally = false
        let attachments = try #require(model.launcherDraft.attachments)
        let editor = try #require(window.firstResponder as? AskComposerTextView.Editor)
        editor.insertText(question, replacementRange: NSRange(location: NSNotFound, length: 0))
        try await wait { model.launcherDraft.text == question && hasNotice(in: window) }
        try await wait { !controller.launcherIsResizing }

        let name = appearance == .aqua ? "light" : "dark"
        if let directory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        // A warm-up click gives the macOS menu a chance to lay out and load icons.
        // Time the subsequent real clicks from mouse-down to the AX notice disappearing.
        var samples: [Double] = []
        let count = directory == nil ? 1 : 12
        for attempt in 0 ... count {
            let selection = try await openModelList(in: window)
            let point = try #require(center(imageModel, in: selection))
            let start = ContinuousClock.now
            try click(point, in: selection)
            try await wait("Select the image model for sample \(attempt)") {
                model.modelReference(launcher: true) == "cloud:vision"
            }
            try await wait("Remove the attachment notice for sample \(attempt)") { !hasNotice(in: window) }
            let elapsed = milliseconds(start.duration(to: .now))
            if attempt > 0 { samples.append(elapsed) }
            #expect(model.launcherDraft.attachments == attachments)
            #expect(editor.string == question)
            AskGlassMenuPresenter.shared.hide()
            if attempt == 0, let directory {
                try await snapshot(window, to: directory.appendingPathComponent("\(name)-after.png"))
            }
            if attempt == 0 {
                let options = try await openModelList(in: window)
                try click(try #require(center(textModel, in: options)), in: options)
                AskGlassMenuPresenter.shared.hide()
            } else {
                model.selectModel("cloud:text", launcher: true)
            }
            try await wait { model.modelReference(launcher: true) == "cloud:text" && hasNotice(in: window) }
            if attempt == 0, let directory {
                try await snapshot(window, to: directory.appendingPathComponent("\(name)-before.png"))
            }
        }

        // An attempted send on the text model is rejected locally. Its retry hint should
        // disappear along with the attachment notice once the model can read the images.
        try await Task.sleep(for: .milliseconds(250))
        let enter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, characters: "\r",
                                                 charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        editor.keyDown(with: enter)
        try await wait("Reject the text-only model before sending") { model.submissionIssues[true] != nil }
        try await wait { center("ask.submission.models", key: "accessibilityIdentifier", in: window) != nil }
        #expect(await fixture.api.sends.isEmpty)
        if let directory {
            try await snapshot(window, to: directory.appendingPathComponent("\(name)-rejected.png"))
        }
        let choices = try await openModelList(in: window)
        try click(try #require(center(imageModel, in: choices)), in: choices)
        try await wait("Clear the attachment and retry notices after choosing the image model") {
            !hasNotice(in: window) && center("ask.submission.models", key: "accessibilityIdentifier", in: window) == nil
        }
        AskGlassMenuPresenter.shared.hide()
        #expect(model.launcherDraft.attachments == attachments)
        #expect(editor.string == question)
        try await Task.sleep(for: .milliseconds(250))
        let start = ContinuousClock.now
        try click(AskWorkspaceTestAccessibility.center(identifier: "ask.launcher.openChat", in: window), in: window)
        try await wait { model.selected?.run?.status == "completed" }
        let responseTime = milliseconds(start.duration(to: .now))
        let requests = await fixture.api.sends
        #expect(requests.count == 1)
        let sent = try #require(requests.first)
        #expect(sent.modelRef == "cloud:vision")
        #expect(sent.text == question)
        #expect(sent.attachments?.map(\.image) == attachments.map(\.image))
        if let directory {
            let conversation = try #require(controller.conversationWindow)
            conversation.appearance = NSAppearance(named: appearance)
            try await snapshot(conversation, to: directory.appendingPathComponent("\(name)-sent.png"))
            let metrics: [String: Any] = ["switchToNoticeHiddenMS": samples,
                                          "mockSendToCompletedMS": responseTime,
                                          "sentScreenshotCount": sent.attachments?.count ?? 0]
            let data = try JSONSerialization.data(withJSONObject: metrics, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: directory.appendingPathComponent("\(name)-metrics.json"))
        }
    }

    private func openModelList(in window: NSWindow) async throws -> NSPanel {
        let presenter = AskGlassMenuPresenter.shared
        try await Task.sleep(for: .milliseconds(100))
        try click(AskWorkspaceTestAccessibility.center(identifier: "ask.composer.model", in: window), in: window)
        try await wait { presenter.isShowing }
        let panel = try #require(presenter.panel)
        try await wait { center(L("ask.reasoning.changeModel"), in: panel) != nil }
        try await Task.sleep(for: .milliseconds(160))
        try click(try #require(center(L("ask.reasoning.changeModel"), in: panel)), in: panel)
        try await wait { center(imageModel, in: panel) != nil && center(textModel, in: panel) != nil }
        // AX elements can exist before the child panel has completed its resize.
        try await Task.sleep(for: .milliseconds(160))
        return panel
    }

    private func hasNotice(in window: NSWindow) -> Bool {
        center("ask.notice.attachment", key: "accessibilityIdentifier", in: window) != nil
    }

    private func center(_ value: String, key: String = "accessibilityLabel", in window: NSWindow) -> NSPoint? {
        var visited: Set<ObjectIdentifier> = []
        func attribute(_ key: String, of node: NSObject) -> Any? {
            node.responds(to: NSSelectorFromString(key)) ? node.value(forKey: key) : nil
        }
        func find(_ node: NSObject) -> NSPoint? {
            guard visited.insert(ObjectIdentifier(node)).inserted else { return nil }
            if let title = attribute(key, of: node) as? String,
               key == "accessibilityIdentifier" ? title == value : title.hasPrefix(value),
               let frame = (attribute("accessibilityFrame", of: node) as? NSValue)?.rectValue, !frame.isEmpty {
                let local = window.convertFromScreen(frame)
                return NSPoint(x: local.midX, y: local.midY)
            }
            for child in attribute("accessibilityChildren", of: node) as? [NSObject] ?? [] {
                if let point = find(child) { return point }
            }
            return nil
        }
        return find(window) ?? window.contentView.flatMap(find)
    }

    private func click(_ point: NSPoint, in window: NSWindow) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                        timestamp: ProcessInfo.processInfo.systemUptime,
                                                        windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                        clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            NSApp.sendEvent(event)
        }
    }

    private func wait(_ detail: String = "The launcher did not reach the expected state",
                      until condition: () -> Bool, source: SourceLocation = #_sourceLocation) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(4)) }
        try #require(condition(), Comment(rawValue: detail), sourceLocation: source)
    }

    private func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
    }

    private func snapshot(_ window: NSWindow, to url: URL) async throws {
        try await Task.sleep(for: .milliseconds(500))
        let content = try #require(window.contentView)
        content.layoutSubtreeIfNeeded()
        let bitmap = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
    }

    private func readingLog() throws -> ScreenshotFollowUpImage {
        let width = 600, height = 3_600
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor(calibratedRed: 0.92, green: 0.96, blue: 0.94, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        for (index, minutes) in [25, 45, 30, 55, 35, 20, 40].enumerated() {
            let y = height - 400 - index * 460
            NSColor.white.setFill()
            NSRect(x: 26, y: y, width: 548, height: 335).fill()
            NSColor(calibratedRed: 0.22, green: 0.50, blue: 0.37, alpha: 1).setFill()
            NSRect(x: 64, y: y + 68, width: minutes * 8, height: 36).fill()
            ("第 \(index + 1) 天 · \(minutes) 分钟" as NSString).draw(at: NSPoint(x: 64, y: y + 196), withAttributes: [
                .font: NSFont.systemFont(ofSize: 42, weight: .semibold), .foregroundColor: NSColor.black
            ])
        }
        return .init(image: try #require(bitmap.cgImage), scale: 1, isLongImage: true)
    }
}
