import AppKit
import AVFoundation
import SwiftUI
import Testing
@testable import Typeflux

@Suite(.exclusiveUIState)
@MainActor
struct ScreenRecordingUIInteractionTests {
    @Test func `shortcut hints appear without moving their controls`() async throws {
        for key in ["R", "Space", "⇧⌘Z"] {
            func control(visible: Bool) -> some View {
                Image(systemName: "rectangle")
                    .frame(width: 30, height: 30)
                    .modifier(EditorShortcutHint(key: key, visible: visible))
                    .padding(10)
            }
            let idle = try await ScreenshotSnapshotSupport.bitmap(of: control(visible: false))
            let held = try await ScreenshotSnapshotSupport.bitmap(of: control(visible: true))
            #expect(idle.size == held.size)
            #expect(idle.representation(using: .png, properties: [:]) !=
                held.representation(using: .png, properties: [:]))
        }
    }

    @Test func `toolbar buttons drive source format devices and capture controls`() async throws {
        _ = NSApplication.shared
        NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        defer { NSApp.accessibilitySetValue(false, forAttribute: .init(rawValue: "AXEnhancedUserInterface")) }
        let fixture = ScreenRecordingCoordinatorTests.Fixture()
        await fixture.setup()
        let presenter = ScreenRecordingWindowController(preview: ScreenRecordingVisualTests.Devices())
        presenter.show(fixture.model)
        try await Task.sleep(for: .milliseconds(150))
        try press(L("recording.source.window"), in: #require(presenter.window))
        #expect(fixture.model.sourceKind == .window)
        try press(L("recording.source.region"), in: #require(presenter.window))
        #expect(fixture.model.sourceKind == .region)
        try press(L("recording.source.display"), in: #require(presenter.window))
        try press("GIF", in: #require(presenter.window))
        #expect(fixture.model.options.format == .gif)
        try press("MP4", in: #require(presenter.window))
        try press(L("recording.systemAudio"), in: #require(presenter.window))
        #expect(fixture.model.options.systemAudio)
        try press(L("recording.microphone"), in: #require(presenter.window))
        try press(L("recording.camera"), in: #require(presenter.window))
        #expect(fixture.model.options.microphone && fixture.model.options.camera)
        try await Task.sleep(for: .milliseconds(80))
        #expect(presenter.cameraPanel != nil)
        try press(L("recording.camera"), in: #require(presenter.window))
        #expect(!fixture.model.options.camera)
        fixture.model.options.countdown = 0
        try press(L("recording.start"), in: #require(presenter.window))
        await fixture.model.pendingTask?.value
        try await Task.sleep(for: .milliseconds(120))
        #expect(fixture.model.state == .recording)
        try press(L("recording.pause"), in: #require(presenter.window))
        #expect(fixture.model.state == .paused)
        try press(L("recording.resume"), in: #require(presenter.window))
        #expect(fixture.model.state == .recording)
        try press(L("recording.stop"), in: #require(presenter.window))
        await fixture.model.pendingTask?.value
        #expect(fixture.model.state == .preview)
        presenter.hide(); await presenter.deviceTask?.value
        await fixture.clean()
    }

    @Test func `permission omission returns to a usable toolbar`() async throws {
        let fixture = ScreenRecordingCoordinatorTests
            .Fixture(authorize: { _ in throw ScreenRecordingFailure.microphonePermission })
        await fixture.setup()
        let presenter = ScreenRecordingWindowController(preview: ScreenRecordingVisualTests.Devices())
        presenter.show(fixture.model)
        fixture.model.setDevice(.audio, enabled: true)
        try await Task.sleep(for: .milliseconds(180))
        #expect(!fixture.model.canStart)
        fixture.model.setDevice(.audio, enabled: false)
        try await Task.sleep(for: .milliseconds(100))
        #expect(fixture.model.canStart)
        presenter.requestClose()
        await fixture.model.pendingTask?.value
        presenter.hide(); await presenter.deviceTask?.value
        await fixture.clean()
    }

    @Test func `saved and recovery toasts keep owned windows and file actions`() async throws {
        _ = NSApplication.shared
        NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        defer { NSApp.accessibilitySetValue(false, forAttribute: .init(rawValue: "AXEnhancedUserInterface")) }
        let fixture = ScreenRecordingCoordinatorTests.Fixture()
        fixture.model.loadTimeline = { _ in .init(audio: .absent) }
        await fixture.recording()
        fixture.model.stop(); await fixture.model.pendingTask?.value
        let source = try #require(fixture.model.sourceURL)
        let toast = ScreenRecordingToastController()
        toast.showRecovery(source, open: {}, discard: {})
        await toast.model.task?.value
        let panel = try #require(toast.panel)
        #expect(!ScreenshotCaptureWindowPolicy.excludes(panel))
        #expect(panel.isVisible)
        toast.hide()
        var copied: URL?
        toast.copyFile = { copied = $0 }
        toast.showSaved(source, thumbnail: AskAttachmentFixture.image(width: 160, height: 100), duration: 1.2)
        await toast.model.task?.value
        let savedPanel = try #require(toast.panel)
        #expect(toast.model.ready)
        func copyButton() -> SettingsBehaviorTestSupport.Element? {
            SettingsBehaviorTestSupport.elements(in: savedPanel).first {
                ($0.label == L("recording.copy") || $0.value("accessibilityTitle") as? String == L("recording.copy")) &&
                    $0.object.responds(to: NSSelectorFromString("accessibilityPerformPress"))
            }
        }
        do { try await SettingsBehaviorTestSupport.wait { copyButton() != nil } }
        catch {
            print("Toast accessibility tree:", SettingsBehaviorTestSupport.elements(in: savedPanel).map {
                [$0.role, $0.label, $0.value("accessibilityTitle") as? String ?? ""]
            })
            throw error
        }
        let copy = try #require(copyButton())
        try copy.press()
        // SwiftUI may schedule the button action after accessibilityPerformPress returns.
        try await SettingsBehaviorTestSupport.wait { copied != nil }
        await toast.model.actionTask?.value
        #expect(copied == source)
        toast.hide()
        #expect(toast.panel == nil)
        await fixture.clean()
    }

    private func press(_ title: String, in window: NSWindow) throws {
        let content = try #require(window.contentView)
        let nodes = SettingsBehaviorTestSupport.elements(in: content)
        let button = try #require(nodes.first { node in
            (node.label == title || node.value("accessibilityTitle") as? String == title) &&
                node.object.responds(to: NSSelectorFromString("accessibilityPerformPress"))
        }, "Missing button: \(title)")
        #expect(window.isVisible && window.frame.width > 0 && window.frame.height > 0)
        #expect(button.frame.width > 0 && button.frame.height > 0)
        #expect(window.frame.contains(button.frame), "The button must be inside the visible native panel")
        try button.press()
    }
}
