import Foundation
import Testing
@testable import Typeflux

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct TerminalSessionPolishTests {


    @Test func sessionStatusTitleUsesFolderUntilACommandExists() throws {
        let process = FakeTerminalProcess()
        let history = TerminalCommandHistory(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        let center = TerminalSessionCenter(history: history, makeProcess: { process }, readGitStatus: { _ in nil })
        defer { center.terminateAll() }
        let session = try center.create()
        let home = URL(fileURLWithPath: NSHomeDirectory())
        process.emit(osc("7;" + home.absoluteString))
        #expect(session.statusRowTitle == "~")
        #expect(session.displayDirectory(session.cwd) == "~")

        let codes = home.appendingPathComponent("Workspace/codes")
        process.emit(osc("7;" + codes.absoluteString))
        #expect(session.statusRowTitle == "codes")
        #expect(session.displayDirectory(session.cwd) == "~/Workspace/codes")

        #expect(session.submit("pwd"))
        #expect(session.statusRowTitle == "pwd")
    }

    @Test func sessionStatusSubtitleAppearsOnlyWhenItDiffersFromTheTitle() throws {
        let process = FakeTerminalProcess()
        let history = TerminalCommandHistory(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        let center = TerminalSessionCenter(history: history, makeProcess: { process }, readGitStatus: { _ in nil })
        defer { center.terminateAll() }
        let session = try center.create()
        let home = URL(fileURLWithPath: NSHomeDirectory())
        process.emit(osc("7;" + home.absoluteString))
        #expect(session.statusRowTitle == "~")
        #expect(session.statusRowSubtitle == nil)

        let codes = home.appendingPathComponent("Workspace/codes")
        process.emit(osc("7;" + codes.absoluteString))
        #expect(session.statusRowSubtitle == "~/Workspace/codes")

        #expect(session.submit("~/Workspace/codes"))
        #expect(session.statusRowSubtitle == nil)
    }
    private func osc(_ command: String) -> String { "\u{1b}]" + command + "\u{7}" }
}
