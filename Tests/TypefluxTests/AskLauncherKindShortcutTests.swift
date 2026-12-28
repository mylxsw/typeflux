import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Launcher mode shortcuts", .serialized, .exclusiveUIState)
@MainActor
struct AskLauncherKindShortcutTests {
    @Test func modeKeyRequiresCommandMAndLeavesCopyAndCloseAlone() throws {
        for text in ["m", "M", ""] {
            #expect(AskLauncherKindShortcuts.matches(try event(46, text)))
        }
        for flags: NSEvent.ModifierFlags in [[], .shift, [.command, .shift], [.command, .option], [.command, .control]] {
            #expect(!AskLauncherKindShortcuts.matches(try event(46, "m", flags)))
        }
        for (code, text) in [(UInt16(8), "c"), (13, "w"), (0, "")] {
            #expect(!AskLauncherKindShortcuts.matches(try event(code, text)))
        }
    }

    private func event(_ code: UInt16, _ characters: String,
                       _ flags: NSEvent.ModifierFlags = .command) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: 0, windowNumber: 0, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }
}
