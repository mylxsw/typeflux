import AppKit
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Typeflux

/// Hosts the attachment and command views in a real window and drives the
/// composer with key presses, so the palette flow is checked end to end.
@Suite("Ask command rendering", .serialized, .exclusiveUIState)
@MainActor
struct AskCommandRenderTests {
    @MainActor
    final class Host {
        let window: AskTestVoiceWindow
        let view: NSView

        init<V: View>(_ root: V, size: NSSize = NSSize(width: 900, height: 700)) {
            window = AskTestVoiceWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let hosting = NSHostingView(rootView: root.environment(\.askGlassMaterialOverride, .opaque))
            hosting.frame = NSRect(origin: .zero, size: size)
            window.contentView = hosting
            view = hosting
            window.makeKeyAndOrderFront(nil)
        }

        /// Lays out and draws once so every visible body is evaluated.
        func draw() {
            view.layoutSubtreeIfNeeded()
            if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) { view.cacheDisplay(in: view.bounds, to: bitmap) }
        }

        func close() { window.orderOut(nil); window.close() }

        var editor: AskComposerTextView.Editor? {
            func find(_ view: NSView) -> AskComposerTextView.Editor? {
                if let editor = view as? AskComposerTextView.Editor { return editor }
                return view.subviews.lazy.compactMap(find).first
            }
            return find(view)
        }
    }

    private func settle(_ milliseconds: Int = 120) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }

    private func press(_ characters: String, keyCode: UInt16 = 0, in editor: NSTextView) async throws {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                     windowNumber: editor.window?.windowNumber ?? 0, context: nil, characters: characters,
                                     charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)!
        editor.keyDown(with: event)
        try await settle()
    }

    private func type(_ text: String, in editor: NSTextView) async throws {
        for character in text { try await press(String(character), in: editor) }
    }

    private func fixture() throws -> (AskTestFixture, Recorder) {
        let f = try AskTestFixture()
        let recorder = Recorder()
        f.model.commandSources = AskCommandSources(
            skills: { AskBuiltinSkills.all },
            mcpServers: { [AskMCPServerSummary(name: "github", enabled: true)] },
            remember: { recorder.notes.append($0) },
            privateByDefault: { false }
        )
        return (f, recorder)
    }

    final class Recorder { var notes: [String] = [] }

    @Test func openPaletteHidesCommandsWhenTheirStateChanges() async throws {
        let accessibility = AskWorkspaceTestAccessibility()
        defer { accessibility.restore() }
        let (fixture, _) = try fixture()
        defer { fixture.model.resetSession() }
        let host = Host(VStack {
            Spacer(minLength: 0)
            AskComposer(model: fixture.model, launcher: false)
        })
        defer { host.close() }
        try await settle(300)
        let editor = try #require(host.editor)
        host.window.makeFirstResponder(editor)
        func paletteVisible() -> Bool {
            SettingsBehaviorTestSupport.elements(in: host.window).contains {
                $0.value("accessibilityIdentifier") as? String == "ask.command.palette"
            }
        }
        try await type("/memory", in: editor)
        #expect(paletteVisible())
        fixture.model.setTemporary(true, launcher: false)
        try await SettingsBehaviorTestSupport.wait { !paletteVisible() }
        #expect(fixture.model.draft.text == "/memory")
        fixture.model.setTemporary(false, launcher: false)
        fixture.model.draft.text = ""
        try await settle()
        try await type("/memory", in: editor)
        #expect(paletteVisible(), "The command becomes visible again when it is available")
    }

    @Test(arguments: [false, true]) func theWorkspacePaletteRunsCommandsFromTheKeyboard(compact: Bool) async throws {
        let (f, recorder) = try fixture()
        let photo = AskAttachment(kind: .image, name: "shot.png",
                                  image: AskAttachmentLoader.jpegDataURL(AskAttachmentFixture.image(width: 40, height: 30)))
        f.model.draft.append([photo, AskAttachment(kind: .file, name: "a.pdf", text: "x", truncated: true, pages: 2),
                              AskAttachment(kind: .folder, name: "src", path: "/tmp/src")])
        f.model.draft.skills = ["meeting-notes"]
        f.model.draft.mcpServers = ["github"]
        f.model.confirm("Done", for: .seconds(5))
        f.model.attachmentNotice = .message("Notice")
        let workspace = compact ? AnyView(VStack {
            Spacer(minLength: 0)
            AskComposer(model: f.model, compact: true, launcher: false)
        }) : AnyView(AskConversationView(model: f.model))
        let host = Host(workspace, size: compact ? NSSize(width: 360, height: 280) : NSSize(width: 1100, height: 760))
        defer { host.close(); f.model.resetSession() }
        try await settle(400)
        host.draw()
        let editor = try #require(host.editor)
        host.window.makeFirstResponder(editor)

        // "/" opens the palette; the arrows move; Escape closes it and keeps the text.
        try await press("/", in: editor)
        host.draw()
        try await press("", keyCode: 125, in: editor)
        try await press("", keyCode: 126, in: editor)
        try await press("\u{1b}", keyCode: 53, in: editor)
        #expect(f.model.draft.text == "/")
        try await type("x", in: editor)
        #expect(f.model.draft.text == "/x", "an escaped token stays closed while it is edited")
        f.model.draft.text = ""
        try await settle()

        // Tab opens a submenu; Return picks the highlighted model and clears the token.
        try await type("/model", in: editor)
        host.draw()
        try await press("\t", keyCode: 48, in: editor)
        #expect(f.model.draft.text == "/model ")
        host.draw()
        try await press("\r", keyCode: 36, in: editor)
        #expect(f.model.draft.text.isEmpty)
        #expect(f.model.commandFeedback != nil)

        // An argument command waits for its text, then runs with it.
        try await type("/remem", in: editor)
        try await press("\r", keyCode: 36, in: editor)
        #expect(f.model.draft.text == "/remember ")
        try await press("\r", keyCode: 36, in: editor)
        #expect(recorder.notes.isEmpty, "nothing to remember yet")
        try await type("Go", in: editor)
        host.draw()
        try await press("\r", keyCode: 36, in: editor)
        #expect(recorder.notes == ["Go"])
        #expect(f.model.draft.text.isEmpty)

        // Help lists everything again; a toggle runs at once.
        try await type("/help", in: editor)
        try await press("\r", keyCode: 36, in: editor)
        #expect(f.model.draft.text == "/")
        f.model.draft.text = ""
        try await settle()
        let memory = f.model.memorySwitchedOff(launcher: false)
        try await type("/memory", in: editor)
        try await press("\r", keyCode: 36, in: editor)
        #expect(f.model.memorySwitchedOff(launcher: false) != memory)

        // A slash command can still toggle the skill scope.
        try await type("/meeting", in: editor)
        try await press("\r", keyCode: 36, in: editor)
        #expect(f.model.draft.skills == [])

        // Text with no matching command stays text.
        try await type("/zzzz", in: editor)
        #expect(f.model.draft.text == "/zzzz")
        host.draw()
        f.model.draft.text = ""
        try await settle()

        // Tab on a plain command writes it out; search hands over to the window's palette.
        try await type("/sea", in: editor)
        try await press("\t", keyCode: 48, in: editor)
        #expect(f.model.draft.text == "/search")
        try await press("\r", keyCode: 36, in: editor)
        #expect(f.model.searchRequest == 1)
    }

    @Test(arguments: [false, true]) func emptyBackspaceDoesNotChangeHiddenSkillSelection(compact: Bool) async throws {
        let (f, _) = try fixture()
        defer { f.model.resetSession() }
        f.model.draft.skills = ["meeting-notes"]
        let host = Host(AskComposer(model: f.model, compact: compact, launcher: false),
                        size: NSSize(width: compact ? 360 : 760, height: 260))
        defer { host.close() }
        try await settle()
        host.draw()
        let editor = try #require(host.editor)
        host.window.makeFirstResponder(editor)
        try await press("\u{7f}", keyCode: 51, in: editor)
        #expect(f.model.draft.skills == ["meeting-notes"])
    }

    @Test func launcherTreatsSlashTextAsDraftAndEscapeDismisses() async throws {
        let (f, _) = try fixture()
        var dismissed = false
        // Keep quick search independent of the apps installed on this Mac.
        f.model.appIndex = AskTestAppIndex([])
        f.model.launcherDraft = AskDraft(includeScreenshot: false)
        f.model.launcherDraft.append([AskAttachment(kind: .file, name: "a.txt", text: "x")])
        let host = Host(VStack {
            AskLauncherView(model: f.model, onDismiss: { dismissed = true })
            Spacer()
        }, size: NSSize(width: 720, height: 640))
        defer { host.close(); f.model.resetSession() }
        try await settle(400)
        let editor = try #require(host.editor)
        host.window.makeFirstResponder(editor)
        try await type("/me", in: editor)
        #expect(f.model.launcherDraft.text == "/me")
        try await press("\u{1b}", keyCode: 53, in: editor)
        try await settle()
        #expect(dismissed, "Escape closes the launcher directly")
        #expect(f.model.launcherDraft.text == "/me")
    }

    @Test func droppedProvidersBecomeSources() async throws {
        let dir = try AskAttachmentFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.txt")
        try "a".write(to: file, atomically: true, encoding: .utf8)
        let png = AskAttachmentFixture.encode(AskAttachmentFixture.image(width: 4, height: 4), type: .png)
        let image = NSItemProvider(item: png as NSData, typeIdentifier: UTType.png.identifier)
        image.suggestedName = "drop.png"
        let fileProvider = NSItemProvider(item: file as NSURL, typeIdentifier: UTType.fileURL.identifier)
        let sources = await AskAttachmentSource.load(from: [fileProvider, image, NSItemProvider()])
        #expect(sources.count == 2)
        #expect(sources.first == .file(file))
        if case let .image(data, name) = sources.last { #expect(name == "drop.png"); #expect(!data.isEmpty) } else { Issue.record("expected image") }
    }
}
