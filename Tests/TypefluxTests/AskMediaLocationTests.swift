import AppKit
import Testing
@testable import Typeflux
import TypefluxMediaRuntime

@MainActor private final class MediaLocationSearch: SemanticFileSearching {
    var isEnabled = true
    let hit: AskFileHit
    init(_ hit: AskFileHit) { self.hit = hit }
    func search(_ text: String, type: AskFileType, limit: Int) async -> [AskFileHit] { [hit] }
}

@Suite("Media time actions and native open capability", .exclusiveUIState)
@MainActor
struct AskMediaLocationTests {
    // swiftlint:disable:next function_body_length
    @Test func audioPreviewAndBothActionRoutesKeepTimeAndRevokeOwnership() async throws {
        let fixture = try AskTestFixture(); defer { fixture.model.resetSession() }
        let root = try semanticFixture(); defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("recording.wav")
        let samples = (0 ..< 32000).map { Float(sin(Double($0) * 0.17) * 0.1) }
        try samples.withUnsafeBytes { try SemanticMediaExtractor.wave(Data($0), to: file) }
        let reader = AskFileReader(); defer { reader.stop() }
        let info = try reader.read(.init(operation: .content, path: file.path,
            scope: semanticScope(root.path), readText: false), isCancelled: { false })
        let hit = AskFileHit(path: file.path, name: file.lastPathComponent, kind: .file,
            modified: try #require(info.modified),
            score: 1, evidence: .init(text: "", time: 1, version: info.version, chunkID: 42,
                                    segmentKind: "audio-window"))
        let content = try await AskFilePreviewRenderer.generate(hit, kind: .audio,
            pixels: CGSize(width: 400, height: 400), info: info, worker: MediaWorker(timeout: 3))
        #expect(content.startTime == 1 && content.waveform.count == 80)
        fixture.model.modelLibrary.settings.semanticFileSearch = .init(enabled: true)
        var settings = fixture.model.launcherSearchSettings
        settings.fileRoots = [root.path]; settings.excludedPaths = []
        fixture.model.modelLibrary.settings.askLauncherSearchSettings = settings
        fixture.model.fileExists = { _ in true }
        var opened: [URL] = [], looked: [AskFileHit] = [], notices: [String] = []
        fixture.model.openURL = { opened.append($0) }
        fixture.model.openFileWith = { url, _ in opened.append(url) }
        fixture.model.quickLookFile = { looked.append($0) }
        fixture.model.passiveNotice = { notices.append($0) }
        #expect(fixture.model.performQuickFileAction(.viewMatch, hit) == .preview(hit))
        #expect(fixture.model.performQuickFileAction(.open, hit) == .close)
        #expect(fixture.model.performQuickFileAction(.openIn(URL(fileURLWithPath: "/Applications/Player.app")), hit)
            == .close)
        #expect(fixture.model.performQuickFileAction(.quickLook, hit) == .stay)
        #expect(opened == [file, file] && looked == [hit])
        #expect(notices == [L("ask.quick.file.media.open"), L("ask.quick.file.media.open"),
                            L("ask.quick.file.media.quickLook")])
        let service = MediaLocationSearch(hit)
        fixture.model.plugins.replacePlugins([AskFileSearchPlugin(index: { AskTestFileIndex() }, settings: { .init() },
            semantic: { service })])
        fixture.model.plugins.enter(AskFileSearchPlugin.keywords[0])
        fixture.model.plugins.update(text: "recording", selection: nil, language: .english, runWhenPlanned: true)
        try await fixture.wait {
            fixture.model.plugins.isPlanCurrent && fixture.model.selectedPluginFile == hit
                && fixture.model.plugins.output?.selected?.actions.contains {
                    $0.kind == .fileAction(.viewMatch, hit)
                } == true
        }
        let actions = try #require(fixture.model.plugins.output?.selected?.actions)
        let view = try #require(actions.first { $0.kind == .fileAction(.viewMatch, hit) })
        #expect(fixture.model.performPluginFileAction(view) == .preview(hit))
        var stale = hit; stale.evidence?.time = 0
        #expect(fixture.model.performPluginFileAction(.init(kind: .fileAction(.viewMatch, stale),
            title: "", symbol: ""))
            == nil)
        fixture.model.modelLibrary.settings.semanticFileSearch = .init(enabled: false)
        #expect(fixture.model.performPluginFileAction(view) == .stay)
        fixture.model.modelLibrary.settings.semanticFileSearch = .init(enabled: true)
        settings.fileRoots = []; fixture.model.modelLibrary.settings.askLauncherSearchSettings = settings
        #expect(fixture.model.performQuickFileAction(.quickLook, hit) == .stay && looked == [hit])
        fixture.model.plugins.deactivate()
        #expect(fixture.model.performPluginFileAction(view) == nil)
    }
}
