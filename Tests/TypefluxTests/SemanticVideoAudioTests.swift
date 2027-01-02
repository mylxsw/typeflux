import Foundation
import SQLite3
import Testing
@testable import Typeflux

@Suite("Embedded video audio windows and independent durable progress", .serialized)
struct SemanticVideoAudioTests {
    // swiftlint:disable:next function_body_length
    @Test func recipeMigrationReusesPublishedAndPartialFramesButRejectsOldAudio() throws {
        let root = try semanticFixture(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try SemanticFileStore(url: root.appendingPathComponent("index.sqlite"))
        let metadata = AskFileReadResponse(fileSize: 10, modified: Date(timeIntervalSince1970: 1), version: "v1")
        let path = root.appendingPathComponent("old.mov").path
        let gen = try store.beginMediaJob(path: path, metadata: metadata)
        let video = SemanticVideoProgress(next: 6, actual: 5.9,
            reference: Data(repeating: 1, count: 1024), complete: true)
        try store.saveMediaSegment(path: path, generation: gen, ordinal: 0,
            input: .init(kind: .image, path: "fixture", time: 0, endTime: 0), vector: semanticVector(),
            videoProgress: video)
        try store.saveMediaSegment(path: path, generation: gen, ordinal: 1,
            input: .init(kind: .audio, path: "fixture", time: 0, endTime: 30), vector: semanticVector(1))
        #expect(try store.commitMediaJob(path: path, generation: gen, metadata: metadata, segments: 2))
        try store.lock.withLock {
            try store.execute("UPDATE jobs SET recipe=? WHERE path=?", [SemanticFileStore.videoProvenance, path])
            try store.execute("UPDATE chunks SET provenance=? WHERE modality='audio'",
                [SemanticFileStore.mediaProvenance])
        }
        let reopened = try SemanticFileStore(url: store.url)
        let hits = try reopened.search(vector: semanticVector(), text: "video", query: .init("video"), type: .all,
            scope: semanticScope(root.path), limit: 5, cancelled: { false })
        #expect(hits.first?.evidence?.segmentKind == "video-frame")
        let incompatible = try reopened.search(vector: semanticVector(1), text: "audio", query: .init("audio"),
            type: .all, scope: semanticScope(root.path), limit: 5, cancelled: { false })
        #expect(incompatible.isEmpty, "legacy non-overlapping video audio cannot mix with the new audio recipe")
        #expect(try !reopened.mediaUnchanged(path: path, metadata: metadata))
        let replacement = try reopened.beginMediaJob(path: path, metadata: metadata)
        let cursor = try reopened.mediaCursor(path: path, generation: replacement)
        #expect(cursor.nextOrdinal == 1 && cursor.videoProgress?.complete == true && cursor.audioUntil == 0)
        let pending = root.appendingPathComponent("partial.mov").path
        let pendingGen = try reopened.beginMediaJob(path: pending, metadata: metadata)
        try reopened.saveMediaSegment(path: pending, generation: pendingGen, ordinal: 0,
            input: .init(kind: .image, path: "fixture", time: 0, endTime: 0), vector: semanticVector(),
            videoProgress: video)
        try reopened.saveMediaSegment(path: pending, generation: pendingGen, ordinal: 1,
            input: .init(kind: .audio, path: "fixture", time: 0, endTime: 30), vector: semanticVector(),
            audioProgress: .init(next: 30.0, covered: 30.0))
        try reopened.lock.withLock {
            try reopened.execute("UPDATE media_jobs SET recipe=? WHERE path=?",
                [SemanticFileStore.videoProvenance, pending])
        }
        let upgradedGen = try reopened.beginMediaJob(path: pending, metadata: metadata)
        #expect(upgradedGen != pendingGen)
        try reopened.saveAudioProgress(path: pending, generation: pendingGen,
            progress: .init(next: 65.0, covered: 65.0))
        try reopened.saveMediaSegment(path: pending, generation: pendingGen, ordinal: 1,
            input: .init(kind: .audio, path: "fixture", time: 0, endTime: 30), vector: semanticVector())
        #expect(try !reopened.hasMediaSegment(path: pending, generation: upgradedGen, ordinal: 1))
        let migrated = try reopened.mediaCursor(path: pending, generation: upgradedGen)
        #expect(migrated.nextOrdinal == 1 && migrated.videoProgress == video && migrated.audioUntil == 0)
        var changed = metadata; changed.version = "v2"
        let fresh = try reopened.beginMediaJob(path: path, metadata: changed)
        #expect(try reopened.mediaCursor(path: path, generation: fresh).nextOrdinal == 0)
    }
}
