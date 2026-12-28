import AppKit
import SwiftUI
import Testing
@testable import Typeflux

/// The "+" menu holds the context switches the bar no longer shows, the selected
/// text keeps its icon chip, and a task's folders and permission share one control.
@Suite("Ask composer add menu", .serialized, .exclusiveUIState)
@MainActor
struct AskComposerAddMenuTests {
    private func items(screenshot: AskScreenshotState = .off, source: String? = nil, selection: String? = nil,
                       selectionOff: Bool = false, memory: AskMemory? = nil, memoryOff: Bool = false,
                       pinned: AskMemory? = nil) -> [AskContextItem] {
        AskContextChips.items(screenshot: screenshot, source: source, sourceBundleID: nil, selection: selection,
                              selectionOff: selectionOff, memory: memory, memoryOff: memoryOff,
                              memoryPinned: pinned != nil, pinnedMemory: pinned)
    }

    // MARK: - Switches

    @Test func switchesFollowTheMenuOrderAndLeaveSourceOut() {
        let switches = AskAddMenuSwitch.make(
            items: items(source: "Safari — Docs", selection: "a\nb", memory: AskMemory(global: "short")),
            selectionText: "a\nb", actions: { _ in {} })
        #expect(switches.map(\.kind) == [.screenshot, .memory, .selection])
        #expect(switches.map(\.title) == [L("ask.add.screenshot"), L("ask.memory"), L("ask.selection")])
        let allEnabled = switches.allSatisfy { $0.enabled }
        #expect(allEnabled)
    }

    @Test func screenshotSwitchReflectsEveryCaptureState() throws {
        let image = NSImage(size: NSSize(width: 4, height: 4))
        func screenshot(_ state: AskScreenshotState, action: Bool = true) -> AskAddMenuSwitch? {
            AskAddMenuSwitch.make(items: items(screenshot: state), selectionText: nil, screenshot: image,
                                  actions: { _ in action ? {} : nil }).first
        }
        let off = try #require(screenshot(.off))
        #expect(!off.isOn)
        #expect(off.detail == L("ask.add.screenshot.offDetail"))
        let attached = screenshot(.attached)
        #expect(attached?.isOn == true)
        #expect(attached?.detail == L("ask.context.screen.scope"))
        #expect(attached?.thumbnail === image)
        let failed = screenshot(.failed(permission: true, message: "Allow screen recording"))
        #expect(failed?.isOn == true, "A failed capture is still included until switched off")
        #expect(failed?.warning == true)
        #expect(failed?.detail == "Allow screen recording")
        #expect(failed?.thumbnail == nil)
        let unavailable = screenshot(.unavailable(reason: "No vision"), action: false)
        #expect(unavailable?.enabled == false)
        #expect(unavailable?.detail == "No vision")
        #expect(unavailable?.thumbnail == nil)
    }

    @Test func memorySwitchDescribesNewAndPinnedMemory() {
        let fresh = AskAddMenuSwitch.make(items: items(memory: AskMemory(global: "short"), memoryOff: true),
                                          selectionText: nil, actions: { _ in {} })
        let freshMemory = fresh.last
        #expect(freshMemory?.kind == .memory)
        #expect(freshMemory?.isOn == false)
        #expect(freshMemory?.detail == L("ask.memory.help"))
        let pinned = AskAddMenuSwitch.make(items: items(pinned: AskMemory(global: "short")),
                                           selectionText: nil, actions: { _ in {} })
        let pinnedMemory = pinned.last
        #expect(pinnedMemory?.kind == .memory)
        #expect(pinnedMemory?.isOn == true)
        #expect(pinnedMemory?.detail == L("ask.memory.pinned"))
        let none = AskAddMenuSwitch.make(items: items(), selectionText: nil, actions: { _ in {} })
        #expect(none.map(\.kind) == [.screenshot], "No memory, no switch")
    }

    @Test func selectionSwitchNamesItsAppLinesAndPreview() throws {
        let text = "first line\nsecond line\nthird"
        let withApp = try #require(AskAddMenuSwitch.make(
            items: items(source: "Safari — Docs", selection: text), selectionText: text,
            actions: { _ in {} }).last)
        #expect(withApp.kind == .selection && withApp.isOn)
        #expect(withApp.detail == L("ask.add.selection.detail", "Safari", 3))
        #expect(withApp.preview == AskContextChips.selectionPreview(text))
        let off = try #require(AskAddMenuSwitch.make(items: items(selection: text, selectionOff: true),
                                                     selectionText: text, actions: { _ in nil }).last)
        #expect(!off.isOn && !off.enabled)
        #expect(off.detail == L("ask.selection.lines", 3))
    }

    @Test func switchActionRunsTheComposerToggle() throws {
        var toggled: [AskContextItem.Kind] = []
        let switches = AskAddMenuSwitch.make(items: items(selection: "x", memory: AskMemory(global: "m")),
                                             selectionText: "x", actions: { kind in { toggled.append(kind) } })
        switches.forEach { $0.action() }
        #expect(toggled == [.screenshot, .memory, .selection])
    }

}
