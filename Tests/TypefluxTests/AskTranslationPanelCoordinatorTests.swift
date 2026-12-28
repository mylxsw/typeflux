import AppKit
import Testing
@testable import Typeflux

@MainActor
final class TranslationPanelInjector: TextInjector {
    var snapshot = TextSelectionSnapshot(processID: 42, selectedText: "Selected sentence.", isEditable: true,
                                         isFocusedTarget: true, replacementSafety: .verifiedPaste,
                                         selectionBounds: CGRect(x: 100, y: 200, width: 100, height: 20))
    var captures: [SelectionCaptureIntent] = []
    var delivered: [String] = []
    var replaced = false
    var deliveryResult: TextDeliveryResult = .delivered(.paste)
    var deliveryError: Error?
    var onCapture: (() async -> Void)?
    func makeReadOnlySelectionRequest() -> ReadOnlySelectionRequest {
        .init(processID: 42)
    }

    func readOnlySelectionSnapshot(for _: ReadOnlySelectionRequest) async -> TextSelectionSnapshot {
        snapshot
    }

    func selectionSnapshot(for intent: SelectionCaptureIntent) async -> TextSelectionSnapshot {
        captures.append(intent)
        await onCapture?()
        return snapshot
    }

    func currentInputTextSnapshot() async -> CurrentInputTextSnapshot {
        .init()
    }

    func currentInputText() async -> String? {
        nil
    }

    func deliver(text: String, to destination: TextDeliveryDestination) async throws -> TextDeliveryResult {
        if let deliveryError {
            throw deliveryError
        }
        delivered.append(text)
        if case .selection = destination {
            replaced = true
        }
        return deliveryResult
    }
}

struct TranslationPanelRecognizer: ImageTextRecognizing {
    var text: String? = "Recognized screenshot sentence."
    var fails = false
    var delay: Duration = .zero
    func recognizeText(in _: ImageTextSource) async throws -> RecognizedText {
        if delay != .zero {
            try await Task.sleep(for: delay)
        }
        if fails {
            throw URLError(.cannotDecodeContentData)
        }
        return RecognizedText(lines: text.map { [.init(text: $0, confidence: 1, boundingBox: .zero)] } ?? [])
    }
}

@MainActor
func translationPanelImage() -> ScreenshotFollowUpImage {
    let image = NSImage(size: NSSize(width: 220, height: 60))
    image.lockFocus()
    NSColor.white.setFill()
    NSRect(x: 0, y: 0, width: 220, height: 60).fill()
    ("The best way to predict the future\nis to invent it." as NSString).draw(at: NSPoint(x: 8, y: 16),
                                                                              withAttributes: [
                                                                                  .font: NSFont.systemFont(ofSize: 12),
                                                                                  .foregroundColor: NSColor.black
                                                                              ])
    image.unlockFocus()
    return .init(image: AskAttachmentFixture.decodeImage(image.tiffRepresentation!)!, scale: 1, isLongImage: false)
}

@Suite("Translation panel entry points", .exclusiveUIState)
@MainActor
struct AskTranslationPanelCoordinatorTests {
}

extension AskTranslationPanelCoordinatorTests {
    @Test func `a completed submitted launcher run moves its output without calling providers again`() async {
        _ = NSApplication.shared
        let fixture = TranslationPanelFixture()
        defer { fixture.clean() }
        let controller = AskTranslationPanelController(model: fixture.model)
        let entry = AskTranslationPanelCoordinator(model: fixture.model, controller: controller,
                                                   injector: TranslationPanelInjector(),
                                                   recognizer: TranslationPanelRecognizer())
        let session = AskPluginSession(plugins: [fixture.model.plugin]) { AskTranslatePlugin.keywords }
        session.debounce = .zero
        session.enter(AskTranslatePlugin.keywords[0])
        session.update(text: "A submitted launcher sentence.", selection: nil, language: .english, runWhenPlanned: true)
        for _ in 0 ..< 200 where session.output?.translation?.submitted != true {
            try? await Task.sleep(for: .milliseconds(5))
        }
        let before = fixture.ai.requests.count
        #expect(session.output?.translation?.submitted == true)
        #expect(entry.moveFromLauncher(session, closeLauncher: {}))
        #expect(fixture.model.output?.original == "A submitted launcher sentence.")
        #expect(fixture.model.pinned && !fixture.model.isDirty && fixture.ai.requests.count == before)
        let deviceCalls = fixture.device.requests.count
        fixture.model.moveSelection(1)
        fixture.model.shortcut(.commandR)
        await fixture.model.waitForTranslation()
        #expect(fixture.device.requests.count == deviceCalls && fixture.ai.requests.count == before + 1)
        #expect(fixture.model.stack.results.count == 2)
        session.deactivate()
    }
}

extension AskScreenshotFollowUpTests {
    @Test func `screenshot translation routes to the panel without launcher OCR`() throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        let model = fixture.model
        var images: [ScreenshotFollowUpImage] = []
        var opens = 0
        model.onShowLauncher = { then in opens += 1; then() }
        model.onTranslateScreenshot = { images.append($0) }
        model.screenshotTextRecognizer = TranslationPanelRecognizer()
        let image = translationPanelImage()
        model.handle(.translate, image: image)
        #expect(images.count == 1 && opens == 0 && model.launcherScreenshot == nil)
        model.launcherScreenshot = model.makeLauncherScreenshot(image)
        #expect(model.performScreenshotFollowUp(.translate) == .close)
        #expect(images.count == 2)
        model.releaseLauncherScreenshot()
    }
}

extension AskTranslationPanelCoordinatorTests {
    @Test func `private preview continues after moving and waits for return before calling AI`() async {
        _ = NSApplication.shared
        let fixture = TranslationPanelFixture()
        defer { fixture.clean() }
        fixture.device.delay = .milliseconds(80)
        let controller = AskTranslationPanelController(model: fixture.model)
        let entry = AskTranslationPanelCoordinator(model: fixture.model, controller: controller,
                                                   injector: TranslationPanelInjector(),
                                                   recognizer: TranslationPanelRecognizer())
        var plugin = fixture.model.plugin
        plugin.fanout = AskTranslationFanout()
        let session = AskPluginSession(plugins: [plugin]) { AskTranslatePlugin.keywords }
        session.debounce = .zero
        session.enter(AskTranslatePlugin.keywords[0])
        session.update(text: "The private launcher sentence.", selection: nil, language: .english)
        for _ in 0 ..< 200 where !session.isRunning {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(entry.moveFromLauncher(session, closeLauncher: { session.deactivate() }))
        for _ in 0 ..< 200 where fixture.model.running {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(fixture.model.output?.translation?.submitted == false)
        #expect(fixture.model.output?.translation?.results.first?.completedText == "Device answer")
        #expect(fixture.ai.requests.isEmpty)
        fixture.model.submit()
        await fixture.model.waitForTranslation()
        #expect(fixture.ai.requests.count == 1)
    }
}
