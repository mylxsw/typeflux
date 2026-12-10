import Darwin
import Foundation
import Testing
import TypefluxMediaProtocol
@testable import Typeflux

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct FeatureMediaJobsTests {
    @Test func jobsWaitForActualReapingAndCrashedOwnersLoseTheirDisposableFiles() async throws {
        let gate = MediaJobTestGate()
        var busy: [Bool] = []
        let jobs = FeatureMediaJobs(execution: { request, reaped in
            try await gate.run(request.id, reaped: reaped)
            return .init(termination: .exited(0), exitCode: 0, stdout: "fixture", stderr: "", outputTruncated: false)
        })
        jobs.onBusy = { busy.append($0) }
        let requests = try (0..<3).map { _ in try makeJob() }
        defer { requests.forEach { try? FileManager.default.removeItem(atPath: $0.directory) } }
        for request in requests { _ = try jobs.handle(command("media.submit", request)) }
        for _ in 0..<100 where await gate.count < 2 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(await gate.count == 2)
        let waiting = Task { try await jobs.wait(command("media.wait", requests[0].id)) }
        await gate.complete(requests[0].id)
        try await Task.sleep(for: .milliseconds(10))
        #expect(await gate.count == 2, "Returning host work must not release an unreaped helper slot")
        await gate.reap(requests[0].id)
        let reply = try JSONDecoder().decode(FeatureMediaReply.self, from: await waiting.value)
        #expect(reply.finished && reply.result?.stdout == "fixture")
        _ = try jobs.handle(command("media.ack", requests[0].id))
        for _ in 0..<100 where await gate.count < 3 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(await gate.count == 3)
        _ = try jobs.handle(command("media.cancel", requests[1].id))
        let cancelled = try JSONDecoder().decode(FeatureMediaReply.self, from: await jobs.wait(command("media.wait", requests[1].id)))
        #expect(cancelled.finished && cancelled.result == nil)
        _ = try jobs.handle(command("media.ack", requests[1].id))
        _ = try jobs.handle(command("media.ownerExited", FeatureRole.chat))
        for _ in 0..<100 where FileManager.default.fileExists(atPath: requests[2].directory) { try await Task.sleep(for: .milliseconds(2)) }
        #expect(!FileManager.default.fileExists(atPath: requests[2].directory))
        #expect(!jobs.isBusy && busy.last == false)
        jobs.stop()
    }

    @Test func acceptedQueueIsBoundedAndQueuedCancellationDoesNotStartAHelper() async throws {
        let jobs = FeatureMediaJobs(execution: { _, reaped in
            defer { reaped() }
            try await Task.sleep(for: .seconds(60))
            throw CancellationError()
        })
        let requests = try (0..<25).map { _ in try makeJob() }
        defer { requests.forEach { try? FileManager.default.removeItem(atPath: $0.directory) } }
        for request in requests.prefix(24) { _ = try jobs.handle(command("media.submit", request)) }
        let refusal = try JSONDecoder().decode(FeatureMediaAdmission.self, from: jobs.handle(command("media.submit", requests[24])))
        #expect(!refusal.accepted)
        _ = try jobs.handle(command("media.cancel", requests[23].id))
        let reply = try JSONDecoder().decode(FeatureMediaReply.self, from: await jobs.wait(command("media.wait", requests[23].id)))
        #expect(reply.finished && reply.result == nil)
        _ = try jobs.handle(command("media.ack", requests[23].id))
        jobs.stop()
        for _ in 0..<100 where jobs.isBusy { try await Task.sleep(for: .milliseconds(2)) }
        #expect(!jobs.isBusy)
    }

    @Test func queuedDeadlineReturnsBackpressureWithoutStartingAnExtraHelper() async throws {
        var starts = 0
        let jobs = FeatureMediaJobs(execution: { _, reaped in
            starts += 1
            defer { reaped() }
            try await Task.sleep(for: .seconds(60))
            throw CancellationError()
        })
        var requests = try (0..<3).map { _ in try makeJob() }
        requests[2] = .init(id: requests[2].id, owner: .chat, directory: requests[2].directory,
            input: requests[2].input, timeout: 0.03, outputLimit: 1024)
        defer { requests.forEach { try? FileManager.default.removeItem(atPath: $0.directory) } }
        for request in requests { _ = try jobs.handle(command("media.submit", request)) }
        let reply = try JSONDecoder().decode(FeatureMediaReply.self, from: await jobs.wait(command("media.wait", requests[2].id)))
        #expect(reply.finished && reply.busy && reply.result == nil)
        let completed = try JSONDecoder().decode(FeatureMediaReply.self, from: await jobs.wait(command("media.wait", requests[2].id)))
        #expect(completed.busy)
        #expect(starts == 2)
        _ = try jobs.handle(command("media.ack", requests[2].id))
        jobs.stop()
        for _ in 0..<100 where jobs.isBusy { try await Task.sleep(for: .milliseconds(2)) }
        #expect(!jobs.isBusy)
    }

    @Test func queuedPreviewKeepsItsFullExecutionTimeout() async throws {
        let gate = MediaJobTestGate()
        var executionTimeouts: [UUID: TimeInterval] = [:]
        let jobs = FeatureMediaJobs(execution: { request, reaped in
            executionTimeouts[request.id] = request.timeout
            try await gate.run(request.id, reaped: reaped)
            return .init(termination: .exited(0), exitCode: 0, stdout: "", stderr: "", outputTruncated: false)
        })
        var requests = try (0..<3).map { _ in try makeJob() }
        requests[2].separateQueueTimeout = true
        defer {
            jobs.stop()
            requests.forEach { try? FileManager.default.removeItem(atPath: $0.directory) }
        }
        for request in requests { _ = try jobs.handle(command("media.submit", request)) }
        for _ in 0..<100 where await gate.count < 2 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(executionTimeouts[requests[2].id] == nil)
        await gate.complete(requests[0].id)
        await gate.reap(requests[0].id)
        for _ in 0..<100 where await gate.count < 3 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(executionTimeouts[requests[2].id] == requests[2].timeout)
        await gate.complete(requests[2].id)
        await gate.reap(requests[2].id)
        let reply = try JSONDecoder().decode(FeatureMediaReply.self, from: await jobs.wait(command("media.wait", requests[2].id)))
        #expect(reply.finished && !reply.busy)
    }

    @Test func replacementWireCollectsTheSameJobWithoutSubmittingAgain() async throws {
        let listener = try FeatureReconnectListener()
        defer { listener.stop() }
        listener.setExpectedPeerPID(getpid())
        var sockets: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0)
        let caller = try FeatureRPC(descriptor: sockets[0], reconnect: { try await listener.acceptConnection() })
        let backend = try FeatureRPC(descriptor: sockets[1], reconnect: {
            try await FeatureReconnectListener.connect(path: listener.path, secret: listener.secret, expectedPeerPID: getpid())
        })
        let gate = MediaJobTestGate()
        let waits = MediaJobWaitCount()
        let jobs = FeatureMediaJobs { job, reaped in
            try await gate.run(job.id, reaped: reaped)
            return .init(termination: .exited(0), exitCode: 0, stdout: "fixture", stderr: "", outputTruncated: false)
        }
        let job = try makeJob()
        defer { jobs.stop(); try? FileManager.default.removeItem(atPath: job.directory) }
        await caller.start { _, data in data }
        await backend.start { action, data in
            let command = FeatureCommand(destination: .background, action: action, payload: data)
            if action == "media.wait" {
                await waits.increment()
                return try await jobs.wait(command)
            }
            return try await jobs.handle(command)
        }
        _ = try await caller.request("media.submit", payload: JSONEncoder().encode(job))
        let id = try JSONEncoder().encode(job.id)
        let lost = Task { try await caller.request("media.wait", payload: id, timeout: .seconds(3)) }
        for _ in 0..<100 where await waits.count == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await waits.count == 1)
        try #require(shutdown(sockets[0], SHUT_RDWR) == 0)
        await #expect(throws: FeatureRPC.Failure.unavailable) { try await lost.value }
        let resumed = Task { try await caller.request("media.wait", payload: id, timeout: .seconds(3)) }
        for _ in 0..<100 where await waits.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await waits.count == 2)
        #expect(jobs.isBusy)
        await gate.complete(job.id)
        await gate.reap(job.id)
        let reply = try JSONDecoder().decode(FeatureMediaReply.self, from: await resumed.value)
        #expect(reply.finished && reply.result?.stdout == "fixture")
        #expect(await gate.count == 1)
        _ = try await caller.request("media.ack", payload: id)
        #expect(!jobs.hasUnacknowledgedJobs)
        await caller.stop()
        await backend.stop()
    }

    @Test func completedJobKeepsRetirementBlockedUntilAckOrReplyExpiry() async throws {
        let jobs = FeatureMediaJobs(replyRetention: .milliseconds(400)) { _, reap in
            reap()
            return .init(termination: .exited(0), exitCode: 0, stdout: "fixture", stderr: "", outputTruncated: false)
        }
        let requests = try (0..<2).map { _ in try makeJob() }
        defer {
            jobs.stop()
            requests.forEach { try? FileManager.default.removeItem(atPath: $0.directory) }
        }
        let first = requests[0], second = requests[1]
        for request in requests {
            _ = try jobs.handle(command("media.submit", request))
            let poll = try command("media.poll", request.id)
            for _ in 0..<100 {
                if try JSONDecoder().decode(FeatureMediaReply.self, from: jobs.handle(poll)).finished { break }
                try await Task.sleep(for: .milliseconds(2))
            }
            #expect(!jobs.isBusy && jobs.hasUnacknowledgedJobs)
            let reply = try JSONDecoder().decode(FeatureMediaReply.self, from: await jobs.wait(command("media.wait", request.id)))
            #expect(reply.finished && reply.result?.stdout == "fixture")
            if request.id == first.id { _ = try jobs.handle(command("media.ack", first.id)) }
        }
        for _ in 0..<200 where jobs.hasUnacknowledgedJobs { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!jobs.hasUnacknowledgedJobs)
        #expect(FileManager.default.fileExists(atPath: second.directory))
        #expect(throws: FeatureRPC.Failure.unavailable) { try jobs.handle(command("media.poll", second.id)) }
    }

    @Test func collectionRejectsAnAlreadyOpenedLateAdmission() throws {
        let request = try makeJob()
        defer { try? FileManager.default.removeItem(atPath: request.directory) }
        let caller = try FeatureMediaOwnership(directory: request.directory, create: false)
        let delayed = try FeatureMediaOwnership(directory: request.directory, create: false)
        #expect(caller.disarmAfterCollection())
        #expect(throws: FeatureRPC.Failure.unavailable) { try delayed.accept() }
        let job = FeatureMediaJobs()
        #expect(throws: FeatureRPC.Failure.unavailable) { try job.handle(command("media.submit", request)) }
        #expect(!job.hasUnacknowledgedJobs)
    }

    @Test func shutdownCannotAcknowledgeAnUnreapedHelper() async throws {
        let gate = MediaJobTestGate()
        let jobs = FeatureMediaJobs(execution: { request, reaped in
            try await gate.run(request.id, reaped: reaped)
            return .init(termination: .exited(0), exitCode: 0, stdout: "fixture", stderr: "", outputTruncated: false)
        })
        let request = try makeJob()
        defer { try? FileManager.default.removeItem(atPath: request.directory) }
        _ = try jobs.handle(command("media.submit", request))
        for _ in 0..<100 where await gate.count < 1 { try await Task.sleep(for: .milliseconds(2)) }
        await gate.complete(request.id)
        try await Task.sleep(for: .milliseconds(10))
        await #expect(throws: FeatureRPC.Failure.busy) { try await jobs.shutdown(timeout: .milliseconds(30)) }
        #expect(jobs.isBusy)
        await gate.reap(request.id)
        try await jobs.shutdown(timeout: .seconds(1))
        #expect(!jobs.isBusy)
    }

    private func makeJob() throws -> FeatureMediaJob {
        let envelope = MediaRequest(operation: .image)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("typeflux-media-" + envelope.id.uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        _ = try FeatureMediaOwnership(directory: directory.path, create: true)
        return .init(id: envelope.id, owner: .chat, directory: directory.path, input: try JSONEncoder().encode(envelope), timeout: 3, outputLimit: 1024)
    }
    private func command<T: Encodable>(_ action: String, _ value: T) throws -> FeatureCommand {
        .init(destination: .background, action: action, payload: try JSONEncoder().encode(value))
    }
}

private actor MediaJobTestGate {
    private var pending: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var reapers: [UUID: @Sendable () -> Void] = [:]
    private(set) var count = 0
    func run(_ id: UUID, reaped: @escaping @Sendable () -> Void) async throws {
        count += 1; reapers[id] = reaped
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { pending[id] = $0 }
        } onCancel: { Task { await self.cancel(id) } }
    }
    func complete(_ id: UUID) { pending.removeValue(forKey: id)?.resume() }
    func reap(_ id: UUID) { reapers.removeValue(forKey: id)?() }
    private func cancel(_ id: UUID) { pending.removeValue(forKey: id)?.resume(throwing: CancellationError()); reap(id) }
}

private actor MediaJobWaitCount {
    private(set) var count = 0
    func increment() { count += 1 }
}
