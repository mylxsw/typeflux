import AppKit
import Foundation
import Testing
@testable import Typeflux

/// Files in the real launcher, driven by key presses: Return opens, → shows the
/// actions, their shortcuts work on the highlighted file, ⌘↓ shows them all.
extension AskQuickResultsInteractionTests {
    /// What the launcher did with files instead of really doing it.
    @MainActor final class FileHost {
        let index: AskTestFileIndex
        var urls: [URL] = []
        var revealed: [URL] = []
        var trashed: [URL] = []
        var openedWith: [(URL, URL)] = []
        var exists = true

        init(_ index: AskTestFileIndex = AskTestFileIndex.sample) { self.index = index }

        func install(in model: AskConversationModel) {
            model.fileIndex = index
            model.openURL = { [unowned self] in urls.append($0) }
            model.revealFile = { [unowned self] in revealed.append($0) }
            model.trashFile = { [unowned self] in trashed.append($0); return true }
            model.openFileWith = { [unowned self] in openedWith.append(($0, $1)) }
            model.fileExists = { [unowned self] _ in exists }
        }
    }

    static let right: UInt16 = 124, keyR: UInt16 = 15, keyC: UInt16 = 8

    @Test func refreshingStartsTheFileIndex() throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        let files = AskTestFileIndex()
        fixture.model.fileIndex = files
        fixture.model.appIndex = AskTestAppIndex([])
        fixture.model.refreshQuickApps()
        #expect(files.starts == 1)
        #expect(fixture.model.quickFilesEnabled)
        #expect(fixture.model.launcherSearchSettings == AskLauncherSearchSettings())
    }
}
