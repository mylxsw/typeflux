import Darwin
import Foundation
import Testing
@testable import Typeflux

@Suite(.exclusiveUIState)
@MainActor
struct FeatureRetirementTests {
    @Test func diagnosticsDoNotStartWorkersOrBlockIdleRetirement() async throws {
        let fixture = try RetirementPeerFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let supervisor = FeatureSupervisor(api: AskTestAPI(), cache: try AskConversationCache.inMemory(),
            auth: FeatureAuth.capture(), executableURL: fixture.executable, environment: fixture.environment,
            availability: { fixture.availability })

        do {
            try fixture.setMode("idle", for: .chat)
            let cold = await supervisor.featureDiagnostics()
            #expect(cold.count == FeatureRole.retirableRoles.count)
            #expect(cold.allSatisfy { $0.state == .standby && $0.resource == nil })
            #expect(await supervisor.runningFeatureOwners().isEmpty)

            let pid = try await ping(.chat, supervisor: supervisor)
            let live = await supervisor.featureDiagnostics().first { $0.role == .chat }
            #expect(live?.state == .running)
            #expect(live?.resource?.pid == pid)

            // Leave a snapshot unanswered so retirement competes with an in-flight sample.
            try fixture.setMode("sampling", for: .chat)
            async let sampling = supervisor.featureDiagnostics()
            try await waitUntil { fixture.log(for: .chat).contains("resourceSnapshot:sampling:") }
            _ = try await supervisor.route(.init(destination: .host, action: "retireFeature",
                payload: Data(FeatureRole.chat.rawValue.utf8)))
            let interrupted = await sampling.first { $0.role == .chat }
            #expect(interrupted?.resource == nil)
            try await waitUntil { kill(pid, 0) == -1 && errno == ESRCH }

            let after = await supervisor.featureDiagnostics().first { $0.role == .chat }
            #expect(after?.state == .reclaimed)
            #expect(await supervisor.runningFeatureOwners().isEmpty)
            #expect(fixture.log(for: .chat).components(separatedBy: "launch:").count - 1 == 1)
            #expect(FeatureRole.retirableRoles.subtracting([.chat]).allSatisfy { fixture.log(for: $0).isEmpty })
            print("Diagnostics fixture: cold owners=0; sampled chat PID \(pid); idle retirement during snapshot exited PID \(pid); final owners=0")
        } catch {
            _ = await supervisor.shutdown()
            throw error
        }
        #expect(await supervisor.shutdown())
    }

    @Test func disableDrainsWorkersAfterRefusalAndReenableCancelsPendingRetirement() async throws {
        let fixture = try RetirementPeerFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let previous = FeatureProcess.handle
        defer { FeatureProcess.handle = previous }
        FeatureProcess.handle = { command in
            if command.action == "settings" { try fixture.markHostApplied() }
            return Data()
        }
        let supervisor = FeatureSupervisor(api: AskTestAPI(), cache: try AskConversationCache.inMemory(),
            auth: FeatureAuth.capture(), executableURL: fixture.executable, environment: fixture.environment,
            availability: { fixture.availability })

        do {
            let roles: [FeatureRole] = [.voice, .screenshot, .chat, .background]
            var pids: [FeatureRole: Int32] = [:]
            for role in roles {
                try fixture.setMode("busy", for: role)
                pids[role] = try await ping(role, supervisor: supervisor)
            }

            fixture.setDisabled([.voice, .screenshot, .chat, .fileIndex])
            await supervisor.settingsChanged()
            try await waitUntil { roles.allSatisfy { fixture.log(for: $0).contains("idleAllowed:busy:applied") } }
            #expect(pids.values.allSatisfy { kill($0, 0) == 0 })
            let initial = roles.compactMap { role in pids[role].map { "\(role.rawValue)=\($0)" } }
            print("Retirement fixture after busy disable: " + initial.joined(separator: ", "))

            fixture.setDisabled([.voice, .chat, .fileIndex])
            await supervisor.settingsChanged()
            try fixture.setMode("idle", for: .screenshot)

            let draining = roles.filter { $0 != .screenshot }
            for role in draining { try fixture.setMode("refuse", for: role) }
            try await waitUntil { draining.allSatisfy { fixture.log(for: $0).contains("shutdownIfIdle:refuse:applied") } }
            #expect(pids.values.allSatisfy { kill($0, 0) == 0 })
            for role in draining {
                await #expect(throws: FeatureRPC.Failure.unavailable) { try await ping(role, supervisor: supervisor) }
                try fixture.setMode("idle", for: role)
            }

            let retired = draining.compactMap { pids[$0] }
            try await waitUntil { retired.allSatisfy { kill($0, 0) == -1 && errno == ESRCH } }
            for role in draining {
                await #expect(throws: FeatureRPC.Failure.unavailable) { try await ping(role, supervisor: supervisor) }
                #expect(fixture.log(for: role).components(separatedBy: "launch:").count - 1 == 1)
            }
            let screenshot = try await ping(.screenshot, supervisor: supervisor)
            #expect(screenshot == pids[.screenshot])
            print("Retirement fixture after refusal and retry: exited PIDs \(retired); cancelled screenshot retirement kept PID \(screenshot)")

            fixture.setDisabled([])
            await supervisor.settingsChanged()
            try await waitUntil { fixture.log(for: .background).components(separatedBy: "launch:").count - 1 == 2 }
            for role in draining {
                let pid = try await ping(role, supervisor: supervisor)
                #expect(pid != pids[role])
                print("Retirement fixture after re-enable: \(role.rawValue)=\(pid)")
            }
        } catch {
            _ = await supervisor.shutdown()
            throw error
        }
        #expect(await supervisor.shutdown())
    }

    private func ping(_ role: FeatureRole, supervisor: FeatureSupervisor) async throws -> Int32 {
        let reply = try await supervisor.route(.init(destination: role, action: "ping"), timeout: .seconds(3))
        return try JSONDecoder().decode(Int32.self, from: reply)
    }

    private func waitUntil(_ reached: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while !reached(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
        try #require(reached())
    }
}

/// Headless process fixture for the supervisor's real inherited RPC channel.
/// A mode file controls the worker's idle decision and shutdown acknowledgement.
private final class RetirementPeerFixture: @unchecked Sendable {
    let root: URL
    let executable: URL
    let environment: [String: String]
    private let lock = NSLock()
    private var current = FeatureAvailability()

    var availability: FeatureAvailability { lock.withLock { current } }
    func setDisabled(_ features: Set<AppFeature>) {
        lock.withLock { current = FeatureAvailability(disabledFeatures: features) }
    }

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("typeflux-retirement-" + UUID().uuidString)
        executable = root.appendingPathComponent("worker")
        environment = ["PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin",
                       "TYPEFLUX_RETIREMENT_FIXTURE": root.path, "TMPDIR": root.path + "/"]
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        do {
            try Self.peer.write(to: executable, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    func setMode(_ mode: String, for role: FeatureRole) throws {
        try mode.write(to: root.appendingPathComponent(role.rawValue + ".mode"), atomically: true, encoding: .utf8)
    }

    func markHostApplied() throws {
        try Data().write(to: root.appendingPathComponent("host-applied"), options: .atomic)
    }

    func log(for role: FeatureRole) -> String {
        (try? String(contentsOf: root.appendingPathComponent(role.rawValue + ".log"), encoding: .utf8)) ?? ""
    }

    private static let peer = #"""
        #!/usr/bin/env python3
        import base64
        import json
        import os
        from pathlib import Path
        import socket
        import struct
        import sys

        root = Path(os.environ["TYPEFLUX_RETIREMENT_FIXTURE"])
        role = sys.argv[2]
        connection = socket.socket(fileno=int(sys.argv[4]))
        incoming = connection.makefile("rb")
        log = (root / (role + ".log")).open("a", buffering=1)
        print("launch:" + str(os.getpid()), file=log)
        applied = False

        while header := incoming.read(4):
            message = json.loads(incoming.read(struct.unpack(">I", header)[0]))
            if message["method"] == "_cancel":
                continue
            command = json.loads(base64.b64decode(message["payload"]))
            action = command["action"]
            mode = (root / (role + ".mode")).read_text()
            if action == "settings":
                applied = (root / "host-applied").exists()
            print(action + ":" + mode + ":" + ("applied" if applied else "unapplied"), file=log)
            if action == "resourceSnapshot" and mode == "sampling":
                continue
            reply = {"version": 1, "id": message["id"]}
            if action == "shutdownIfIdle" and mode not in ("idle", "sampling"):
                reply["failure"] = "unavailable"
            else:
                payload = {
                    "ping": str(os.getpid()).encode(),
                    "idleAllowed": b"true" if (applied or not command["payload"]) and mode != "busy" else b"false",
                    "resourceSnapshot": json.dumps({"role": role, "pid": os.getpid(), "startedAt": 1,
                        "uptime": 1, "managedOperations": 0, "helperSlots": 0}).encode(),
                }.get(action, b"")
                reply["payload"] = base64.b64encode(payload).decode()
            data = json.dumps(reply).encode()
            connection.sendall(struct.pack(">I", len(data)) + data)
        """#
}
