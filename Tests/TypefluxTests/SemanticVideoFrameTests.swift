import AVFoundation
import Foundation
import SQLite3
import Testing
@testable import Typeflux

@Suite("Video short scenes, duplicate progress and actual decode times", .serialized)
struct SemanticVideoFrameTests {
    // swiftlint:disable:next function_body_length
    @Test func `recipe upgrade is video only and invalid progress rolls back vector`() throws {
        let root = try semanticFixture(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try SemanticFileStore(url: root.appendingPathComponent("index.sqlite"))
        let metadata = AskFileReadResponse(fileSize: 10, modified: Date(timeIntervalSince1970: 1), version: "v1")
        for name in ["tone.wav", "picture.gif", "scan.pdf", "movie.mov"] {
            let path = root.appendingPathComponent(name).path
            if name.hasSuffix("pdf") {
                try store.replace(path: path, modified: #require(metadata.modified), bytes: 10,
                                  chunks: [.init(text: "pdf", page: 0)], vectors: [semanticVector()]); continue
            }
            let gen = try store.beginMediaJob(path: path, metadata: metadata)
            try store.saveMediaSegment(path: path, generation: gen, ordinal: 0,
                                       input: .init(
                                           kind: name.hasSuffix("wav") ? .audio : .image,
                                           path: "fixture",
                                           time: 0,
                                           endTime: 1
                                       ),
                                       vector: semanticVector())
            #expect(try store.commitMediaJob(path: path, generation: gen, metadata: metadata, segments: 1))
        }
        try store.lock.withLock {
            try store.execute("UPDATE jobs SET recipe=? WHERE path LIKE '%.mov'", [SemanticFileStore.mediaProvenance])
        }
        let reopened = try SemanticFileStore(url: store.url)
        try reopened.lock.withLock {
            let row = try reopened.statement("SELECT path,priority FROM work_queue ORDER BY path")
            defer { sqlite3_finalize(row) }
            #expect(sqlite3_step(row) == SQLITE_ROW && reopened.string(row, 0).hasSuffix("movie.mov"))
            #expect(sqlite3_column_int(row, 1) == 3 && sqlite3_step(row) == SQLITE_DONE)
        }
        let path = root.appendingPathComponent("pending.mov").path
        let first = try reopened.beginMediaJob(path: path, metadata: metadata)
        var changed = metadata; changed.version = "v2"
        let second = try reopened.beginMediaJob(path: path, metadata: changed)
        let progress = SemanticVideoProgress(next: 0.5, actual: 0, reference: Data(repeating: 0, count: 1024))
        try reopened.saveVideoProgress(path: path, generation: first, progress: progress)
        #expect(try reopened.mediaCursor(path: path, generation: second).videoProgress == nil)
        var invalid = progress; invalid.next = .infinity
        #expect(throws: SemanticFileStore.Failure.self) {
            try reopened.saveMediaSegment(path: path, generation: second, ordinal: 0,
                                          input: .init(kind: .image, path: "fixture", time: 0, endTime: 0),
                                          vector: semanticVector(), videoProgress: invalid)
        }
        #expect(try !reopened.hasMediaSegment(path: path, generation: second, ordinal: 0))
        try reopened.saveVideoProgress(path: path, generation: second, progress: progress)
        var regressed = progress; regressed.next = 0
        #expect(throws: SemanticFileStore.Failure.self) {
            try reopened.saveVideoProgress(path: path, generation: second, progress: regressed)
        }
        #expect(try reopened.mediaCursor(path: path, generation: second).videoProgress == progress)
        #expect(throws: (any Error).self) {
            try SemanticVideoFrames.extract(AVURLAsset(url: root.appendingPathComponent("absent.mov")),
                                            folder: root, cursor: invalid) { _ in }
        }
    }
}
