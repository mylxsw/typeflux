import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@MainActor
@Suite(.exclusiveUIState)
struct ClipboardPreviewMotionTests {
    @Test func rapidReversalsKeepTheCurrentFrameAndLandOnTheLastRequestedState() async throws {
        try await withPanel { controller, model, panel, host in
            let center = panel.frame.midX
            let top = panel.frame.maxY
            model.togglePreview()
            try await Task.sleep(for: .milliseconds(80))
            let middle = panel.frame
            #expect(middle.width > 512 && middle.width < 792)
            model.togglePreview()
            #expect(panel.frame == middle, "Reversing cannot snap to either endpoint")
            try await Task.sleep(for: .milliseconds(40))
            let reversing = panel.frame
            model.togglePreview()
            #expect(panel.frame == reversing)
            for _ in 0 ..< 150 where controller.isResizingPreview {
                try await Task.sleep(for: .milliseconds(10))
                checkSynchronized(controller: controller, panel: panel, host: host, center: center, top: top)
            }
            #expect(!controller.isResizingPreview)
            #expect(panel.frame.width == 792)
            #expect(model.showsPreview)
        }
    }

    @Test func dismissalCancelsTheMotionAndReopeningUsesTheRequestedSize() async throws {
        try await withPanel { controller, model, panel, host in
            model.togglePreview()
            try await Task.sleep(for: .milliseconds(40))
            controller.dismiss()
            let stopped = panel.frame
            #expect(!controller.isResizingPreview)
            try await Task.sleep(for: .milliseconds(60))
            #expect(panel.frame == stopped)
            controller.present(model)
            #expect(controller.presentedWindow === panel)
            #expect(panel.frame.width == 792)
            #expect(!controller.isResizingPreview)
            checkSynchronized(controller: controller, panel: panel, host: host, center: try #require(panel.screen).visibleFrame.midX,
                              top: panel.frame.maxY)
        }
    }

    private func checkSynchronized(controller: ClipboardPanelController, panel: NSWindow, host: NSHostingView<AnyView>,
                                   center: CGFloat, top: CGFloat) {
        #expect(abs(panel.frame.midX - center) <= 0.5)
        #expect(abs(panel.frame.maxY - top) <= 0.5)
        #expect(host.frame.size == panel.frame.size)
        #expect(controller.contentViewportWidth == panel.frame.width)
    }

    private func snapshot(_ host: NSHostingView<AnyView>, name: String) throws {
        guard let output = ProcessInfo.processInfo.environment["TYPEFLUX_CLIPBOARD_SNAPSHOT_DIR"] else { return }
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let canvas = NSImage(size: ClipboardPanelView.size(showsPreview: true))
        canvas.lockFocus()
        NSColor(white: 0.08, alpha: 1).setFill()
        NSRect(origin: .zero, size: canvas.size).fill()
        rep.draw(in: NSRect(x: (canvas.size.width - host.bounds.width) / 2, y: 0,
                            width: host.bounds.width, height: host.bounds.height))
        canvas.unlockFocus()
        let tiff = try #require(canvas.tiffRepresentation)
        let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: output).appendingPathComponent("clipboard-motion-\(name).png"))
    }

    private func withPanel(
        _ body: (ClipboardPanelController, ClipboardPanelModel, NSWindow, NSHostingView<AnyView>) async throws -> Void
    ) async throws {
        let suite = "ClipboardPreviewMotionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.appearanceMode = .dark
        let controller = ClipboardPanelController(settingsStore: settings)
        controller.reduceMotion = { false }
        let model = ClipboardPanelModel()
        model.reset(entries: [ClipboardTestSupport.entry(.text, text: "A preview that stays visible while closing.")])
        controller.present(model)
        defer { controller.dismiss() }
        let panel = try #require(controller.presentedWindow)
        let host = try #require(panel.contentView as? NSHostingView<AnyView>)
        #expect(abs(panel.frame.midX - (panel.screen?.visibleFrame.midX ?? panel.frame.midX)) < 1)
        try await body(controller, model, panel, host)
    }
}
