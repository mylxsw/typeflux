import AppKit
import Testing
@testable import Typeflux

@Suite("Transcript background preparation", .serialized, .exclusiveUIState)
@MainActor struct AskTranscriptPreparationTests {
    private final class Deferred: LatestBackgroundWorking {
        var jobs: [(work: () -> Void, complete: (Result<Void, Error>) -> Void)] = []
        func submit(_ work: @escaping () -> Void, completion: @escaping (Result<Void, Error>) -> Void) {
            jobs.append((work, completion))
        }
        func cancel() {}
        func finish(_ index: Int) { jobs[index].work(); jobs[index].complete(.success(())) }
    }
}


@Suite("Transcript navigation reuse", .exclusiveUIState)
@MainActor struct AskTranscriptNavigationReuseTests {
    private final class CountingWork: LatestBackgroundWorking {
        var submissions = 0
        func submit(_ work: @escaping () -> Void, completion: @escaping (Result<Void, Error>) -> Void) {
            submissions += 1
            work()
            completion(.success(()))
        }
        func cancel() {}
    }

    @Test func cacheSeparatesThemeAndLiteralTextAndCopiesMutableInput() {
        let cache = AskTranscriptRenderCache()
        let value = NSMutableAttributedString(string: "Original")
        cache.insert(value, text: "**Original**", markdown: true, dark: false)
        value.mutableString.setString("Modified")
        #expect(cache.value(text: "**Original**", markdown: true, dark: false)?.string == "Original")
        #expect(cache.value(text: "**Original**", markdown: true, dark: true) == nil)
        #expect(cache.value(text: "**Original**", markdown: false, dark: false) == nil)
        #expect(cache.value(text: "Other", markdown: true, dark: false) == nil)
        cache.insert(value, text: "Oversized", markdown: false, dark: false)
        let oversized = NSAttributedString(string: String(repeating: "x", count: 600_000))
        cache.insert(oversized, text: "Too large", markdown: false, dark: false)
        #expect(cache.value(text: "Too large", markdown: false, dark: false) == nil)
    }
}
