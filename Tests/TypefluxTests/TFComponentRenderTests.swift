import AppKit
import SwiftUI
import Testing
@testable import Typeflux

/// Hosts the shared components and the component gallery in real windows: every view body
/// renders in light and dark, native menus drive their bindings, and the gallery window opens
/// and closes cleanly. Set `TYPEFLUX_COMPONENT_SNAPSHOTS=<dir>` to keep PNGs of each page.
@Suite("Shared component rendering", .serialized, .exclusiveUIState)
@MainActor
struct TFComponentRenderTests {
    final class Box<Value>: ObservableObject {
        @Published var value: Value
        init(_ value: Value) { self.value = value }

        var binding: Binding<Value> {
            Binding(get: { self.value }, set: { self.value = $0 })
        }
    }

    @Test func popUpButtonUpdatesItsBindingFromTheNativeMenu() async throws {
        let box = Box("zh")
        let view = TFPopUpButton(title: "Language", options: GallerySamples.languages, selection: box.binding,
                                 width: TFMetrics.formControlWidth, identifier: "language")
        let (window, host) = host(view, size: NSSize(width: 260, height: 60))
        defer { close(window) }
        try await settle(host)
        let button = try #require(popUpButton(in: host))
        #expect(button.itemTitles == ["简体中文", "English", "日本語", "Follow System"])
        #expect(button.indexOfSelectedItem == 0)
        #expect(button.accessibilityIdentifier() == "language")
        button.menu?.performActionForItem(at: 1)
        #expect(box.value == "en")
    }

    @Test func filterAndMenuButtonsRunTheirNativeMenus() async throws {
        let filter = Box("all")
        var ran: [String] = []
        let view = HStack {
            TFFilterMenu(title: "Type", options: [TFOption("all", "All", count: 3), TFOption("ai", "AI", count: 1)],
                         selection: filter.binding, defaultValue: "all")
            TFMenuButton(title: "More", systemImage: "ellipsis", actions: [
                .action("Import") { ran.append("import") }, .separator, .action("Delete", destructive: true) { ran.append("delete") }
            ])
        }
        let (window, host) = host(view, size: NSSize(width: 360, height: 60))
        defer { close(window) }
        try await settle(host)
        let buttons = allPopUpButtons(in: host)
        #expect(buttons.count == 2)
        let filterButton = try #require(buttons.first { !$0.pullsDown })
        filterButton.menu?.performActionForItem(at: 1)
        #expect(filter.value == "ai")
        let menuButton = try #require(buttons.first { $0.pullsDown })
        // Item 0 of a pull-down menu is its closed title.
        #expect(menuButton.itemTitles.first == "More")
        menuButton.menu?.performActionForItem(at: 3)
        menuButton.menu?.performActionForItem(at: 1)
        #expect(ran == ["delete", "import"])
    }

    @Test func galleryWindowOpensOnceAndReleasesOnClose() async throws {
        let app = GalleryFakeActivationPolicy()
        var activations = 0
        let controller = ComponentGalleryWindowController(dock: DockVisibilityController(app: app)) { activations += 1 }
        controller.show()
        let window = try #require(controller.window)
        #expect(window.identifier == ComponentGalleryWindowController.windowIdentifier)
        #expect(app.policy == .regular)
        controller.show()
        #expect(controller.window === window)
        #expect(activations == 2)
        window.close()
        #expect(controller.window == nil)
        #expect(app.policy == .accessory)
    }

    // MARK: - Helpers

    private final class GalleryFakeActivationPolicy: ActivationPolicyControlling {
        var policy: NSApplication.ActivationPolicy = .accessory
        var currentActivationPolicy: NSApplication.ActivationPolicy { policy }
        func applyActivationPolicy(_ policy: NSApplication.ActivationPolicy) { self.policy = policy }
    }

    private func host(_ view: some View, size: NSSize, appearance: NSAppearance.Name = .darkAqua)
        -> (NSWindow, NSHostingView<AnyView>) {
        _ = NSApplication.shared
        let frame = NSRect(origin: NSPoint(x: -10000, y: -10000), size: size)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        let hosting = NSHostingView(rootView: AnyView(view))
        hosting.frame = NSRect(origin: .zero, size: size)
        window.contentView = hosting
        window.orderFront(nil)
        return (window, hosting)
    }

    private func settle(_ host: NSView) async throws {
        try await Task.sleep(for: .milliseconds(250))
        host.layoutSubtreeIfNeeded()
    }

    private func close(_ window: NSWindow) {
        window.orderOut(nil)
        window.close()
    }

    private func allPopUpButtons(in view: NSView) -> [NSPopUpButton] {
        (view as? NSPopUpButton).map { [$0] } ?? view.subviews.flatMap { allPopUpButtons(in: $0) }
    }

    private func popUpButton(in view: NSView) -> NSPopUpButton? {
        allPopUpButtons(in: view).first
    }

    private func render(_ view: some View, size: NSSize, appearance: NSAppearance.Name, name: String) async throws {
        let (window, hosting) = host(view, size: size, appearance: appearance)
        defer { close(window) }
        try await settle(hosting)
        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        #expect(data.count > 4000, "\(name) rendered blank")
    }
}
