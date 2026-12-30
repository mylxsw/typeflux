import Foundation
import Testing
@testable import Typeflux

@Suite("Finder selection for stitching")
struct AskFinderSelectionTests {
    // MARK: - What Finder reported

    private func output(_ urls: [String]) throws -> String {
        try String(decoding: JSONEncoder().encode(urls), as: UTF8.self)
    }

    @Test func `one selected image opens the stitch panel with it`() throws {
        let request = try AskFinderSelection.stitchRequest(from: output(["file:///tmp/a.png"]))
        #expect(request.urls == [URL(fileURLWithPath: "/tmp/a.png")])
        #expect(request.intent == .stitch && !request.fromClipboard)
    }

    @Test func `selected images keep Finder's order`() throws {
        let request = try AskFinderSelection.stitchRequest(
            from: output(["file:///tmp/b.png", "file:///tmp/a.jpg", "file:///tmp/c.heic"])
        )
        #expect(request.urls.map(\.lastPathComponent) == ["b.png", "a.jpg", "c.heic"])
    }

    @Test func `only the images in a mixed selection are opened`() throws {
        let request = try AskFinderSelection.stitchRequest(from: output([
            "file:///tmp/notes.txt", "file:///tmp/a.png", "file:///tmp/report.pdf", "file:///tmp/clip.mp4",
            "file:///tmp/b.webp", "file:///tmp/photo.PNG", "file:///tmp/scan.jpeg", "file:///tmp/anim.gif"
        ]))
        #expect(request.urls.map(\.lastPathComponent) == ["a.png", "b.webp", "photo.PNG", "scan.jpeg", "anim.gif"])
    }

    @Test func `nothing selected or nothing to open falls back to the picker`() throws {
        let texts = try [output([]), output(["file:///tmp/notes.txt", "file:///tmp/report.pdf"]), "", "not json", "{}"]
        for text in texts {
            let request = AskFinderSelection.stitchRequest(from: text)
            #expect(request.urls.isEmpty && request.intent == .stitch)
        }
    }

    @Test func `only file URLs are opened`() throws {
        let request = try AskFinderSelection.stitchRequest(from: output([
            "https://example.com/a.png", "not a url", "", "file://localhost/tmp/a.png",
            "file:///tmp/My%20Photo%20%231.png"
        ]))
        #expect(request.urls.map(\.path) == ["/tmp/a.png", "/tmp/My Photo #1.png"])
    }

    @Test func `entries that are not URLs are ignored`() {
        let json = #"["file:///tmp/a.png",null,3,{"url":"file:///tmp/b.png"}]"#
        #expect(AskFinderSelection.imageURLs(from: json).map(\.path) == ["/tmp/a.png"])
    }

    @Test func `no more images are opened than the panel can hold`() throws {
        let many = (0 ..< 25).map { "file:///tmp/\($0).png" }
        #expect(try AskFinderSelection.imageURLs(from: output(many)).count == ScreenshotStitchModel.maxItems)
        #expect(try AskFinderSelection.imageURLs(from: output(["file:///tmp/a.png"]), limit: 0).isEmpty)
    }

    @Test func `the script asks the running Finder for its frontmost selection`() {
        #expect(AskFinderSelection.script.contains("Application('com.apple.finder')"))
        #expect(AskFinderSelection.script.contains("app.running()"))
        #expect(AskFinderSelection.script.contains("app.selection()"))
        #expect(AskFinderSelection.script.contains(".url()"))
    }

    // MARK: - Reading the selection

    private actor ScriptRunner: ProcessCommandRunning {
        enum Outcome: Sendable {
            case output(String)
            case failure
            case exited(Int32)
        }

        private var outcomes: [Outcome]
        private(set) var executables: [String] = []
        private(set) var arguments: [[String]] = []

        init(_ outcomes: Outcome...) {
            self.outcomes = outcomes
        }

        func run(executablePath: String, arguments: [String], environment _: [String: String]?,
                 currentDirectoryURL _: URL?) async throws -> ProcessCommandResult {
            executables.append(executablePath)
            self.arguments.append(arguments)
            guard !outcomes.isEmpty else { throw ProcessCommandFailure.timedOut }
            switch outcomes.removeFirst() {
            case let .output(stdout): return .init(stdout: stdout, stderr: "", exitCode: 0)
            case .failure: throw ProcessCommandFailure.timedOut
            case let .exited(code): return .init(stdout: "", stderr: "error", exitCode: code)
            }
        }
    }

    /// Answers its first call only once released, so a read can be held in flight.
    private actor GatedScriptRunner: ProcessCommandRunning {
        private let stdout: String
        private let gate: AsyncStream<Void>
        private let continuation: AsyncStream<Void>.Continuation
        private(set) var started = false
        private var calls = 0

        init(stdout: String) {
            self.stdout = stdout
            var continuation: AsyncStream<Void>.Continuation!
            gate = AsyncStream { continuation = $0 }
            self.continuation = continuation
        }

        func run(executablePath _: String, arguments _: [String], environment _: [String: String]?,
                 currentDirectoryURL _: URL?) async throws -> ProcessCommandResult {
            started = true
            calls += 1
            if calls == 1 {
                for await _ in gate {
                    break
                }
            }
            return .init(stdout: stdout, stderr: "", exitCode: 0)
        }

        func release() {
            continuation.yield()
            continuation.finish()
        }
    }

    private func reader(_ runner: any ProcessCommandRunning, running: Bool = true,
                        authorization: AskFinderSelectionReader.Authorization = .granted) -> AskFinderSelectionReader {
        AskFinderSelectionReader(runner: runner, running: { running }, authorization: { authorization })
    }

    @Test func `the selection is read with one osascript call`() async throws {
        let runner = try ScriptRunner(
            .output(output(["file:///tmp/a.png", "file:///tmp/notes.txt", "file:///tmp/b.jpg"]))
        )
        let request = try #require(await reader(runner).stitchRequest())
        #expect(request.urls.map(\.lastPathComponent) == ["a.png", "b.jpg"] && request.intent == .stitch)
        #expect(await runner.executables == ["/usr/bin/osascript"])
        #expect(await runner.arguments == [["-l", "JavaScript", "-e", AskFinderSelection.script]])
    }

    @Test func `Finder is not asked when it is not running`() async {
        let runner = ScriptRunner(.output(#"["file:///tmp/a.png"]"#))
        let request = await reader(runner, running: false).stitchRequest()
        #expect(request?.urls.isEmpty == true)
        #expect(await runner.executables.isEmpty)
    }

    @Test func `a refused grant falls back to the picker without asking`() async {
        let runner = ScriptRunner(.output(#"["file:///tmp/a.png"]"#))
        let request = await reader(runner, authorization: .denied).stitchRequest()
        #expect(request?.urls.isEmpty == true)
        #expect(await runner.executables.isEmpty)
    }

    @Test func `a grant not yet decided is asked for by the script`() async {
        let runner = ScriptRunner(.output(#"["file:///tmp/a.png"]"#))
        let request = await reader(runner, authorization: .undecided).stitchRequest()
        #expect(request?.urls.map(\.path) == ["/tmp/a.png"])
    }

    @Test func `a script that fails or exits with an error falls back to the picker`() async {
        for outcome in [ScriptRunner.Outcome.failure, .exited(1)] {
            let runner = ScriptRunner(outcome)
            #expect(await reader(runner).stitchRequest()?.urls.isEmpty == true)
            #expect(await runner.executables.count == 1)
        }
    }

    @Test func `a trigger while a read is in flight opens nothing, and later ones read again`() async throws {
        let runner = try GatedScriptRunner(stdout: output(["file:///tmp/a.png"]))
        let selection = reader(runner)
        let first = Task { await selection.stitchRequest() }
        for _ in 0 ..< 1000 {
            if await runner.started {
                break
            }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(await runner.started)
        #expect(await selection.stitchRequest() == nil)
        await runner.release()
        #expect(try #require(await first.value).urls.map(\.path) == ["/tmp/a.png"])
        #expect(await selection.stitchRequest()?.urls.map(\.path) == ["/tmp/a.png"])
    }
}
