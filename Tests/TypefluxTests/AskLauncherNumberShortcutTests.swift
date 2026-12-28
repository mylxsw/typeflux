import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Launcher number hints", .serialized, .exclusiveUIState)
@MainActor
struct AskLauncherNumberShortcutTests {
    @Test func chatActionUsesIntentionalInputAndShowsTheMatchingShortcut() {
        let empty = AskDraft(text: " \n ", screenshot: "captured", selection: "Automatic selection", source: "Safari")
        #expect(AskLauncherChatAction.resolve(draft: empty) == .openChat)
        #expect(AskLauncherChatAction.openChat.shortcut == "O")
        #expect(AskLauncherChatAction.resolve(draft: AskDraft(text: "ss")) == .askAI)
        let attached = AskDraft(attachments: [AskAttachment(kind: .file, name: "notes.txt", text: "Notes")])
        #expect(AskLauncherChatAction.resolve(draft: attached) == .askAI)
        #expect(AskLauncherChatAction.resolve(draft: empty, pluginOffersAskAI: true) == .askAI)
        #expect(AskLauncherChatAction.resolve(draft: empty, loadingAttachments: true) == .askAI)
        #expect(AskLauncherChatAction.askAI.shortcut == "↩")
        #expect(AskLauncherChatAction.askAI.hint.contains("⌘↩"))
    }

    @Test func numbersRequireCommandAloneAndStopAtNine() {
        typealias Shortcuts = AskLauncherNumberShortcuts
        for (index, code) in [UInt16(18), 19, 20, 21, 23, 22, 26, 28, 25].enumerated() {
            #expect(Shortcuts.number(at: index) == index + 1)
            #expect(Shortcuts.number(keyCode: code, modifiers: .command, characters: String(index + 1)) == index + 1)
            #expect(Shortcuts.number(keyCode: code, modifiers: .command, characters: nil) == index + 1)
            let otherModifiers: [NSEvent.ModifierFlags] = [[], .shift, [.command, .shift], [.command, .option], [.command, .control]]
            for flags in otherModifiers {
                #expect(Shortcuts.number(keyCode: code, modifiers: flags, characters: String(index + 1)) == nil)
            }
        }
        #expect(Shortcuts.number(at: -1) == nil)
        #expect(Shortcuts.number(at: 9) == nil)
        #expect(Shortcuts.number(keyCode: 29, modifiers: .command, characters: "0") == nil)
        #expect(Shortcuts.number(keyCode: 18, modifiers: .command, characters: "!") == nil)
        #expect(Shortcuts.number(keyCode: 92, modifiers: [.command, .numericPad], characters: "9") == 9)
    }

    @Test func `trigger contains Command only when its modifiers do`() {
        let optionSpace = HotkeyBinding(keyCode: 49, modifierFlags: UInt(NSEvent.ModifierFlags.option.rawValue))
        let commandOptionSpace = HotkeyBinding(
            keyCode: 49, modifierFlags: UInt(NSEvent.ModifierFlags.command.union(.option).rawValue)
        )
        #expect(HotkeyBinding.defaultAsk.containsCommand)
        #expect(commandOptionSpace.containsCommand)
        #expect(HotkeyBinding.rightCommandAsk.containsCommand)
        #expect(!optionSpace.containsCommand)
        #expect(!HotkeyBinding.rightOptionAsk.containsCommand)
        #expect(!HotkeyBinding.defaultActivation.containsCommand)
        #expect(HotkeyBinding(keyCode: 49, modifierFlags: 0, modifierKeyCodes: [55]).containsCommand)
    }

}
