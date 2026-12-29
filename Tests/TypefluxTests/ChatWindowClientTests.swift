import Darwin
import Foundation
import Testing
import TypefluxChatWindowProtocol
@testable import Typeflux

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct ChatWindowClientTests {
    @Test func helperRejectsStandaloneOrMalformedInvocation() async throws {
        let sourceRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let directory = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        defer { close(directory) }
        for arguments in [["--invalid"], ["--ipc-fd", "100"]] {
            let result = try await ManagedProcess().run(.init(executable: sourceRoot.appendingPathComponent(".build/debug/TypefluxChatWindowHelper").path,
                arguments: arguments, environment: ["PATH": "/usr/bin:/bin"], directoryDescriptor: directory, timeout: 5))
            #expect(result.exitCode == (arguments.count == 1 ? 64 : 70))
        }
    }

    @Test func mismatchedResponsesRetireConnection() async throws {
        for field in ["id", "generation", "kind", "sequence"] {
            let client = try AskChatWindowClient(run: { request in
                let peer = try ChatWindowSocket(owning: dup(request.ipcDescriptor!))
                request.onStarted?()
                return try await Task.detached {
                    let hello = try peer.receive(deadline: .now.advanced(by: .seconds(2)))
                    var reply = ChatWindowEnvelope(generation: hello.generation, id: hello.id, kind: .ready)
                    switch field {
                    case "id": reply.id = UUID()
                    case "generation": reply.generation = UUID()
                    case "kind": reply.kind = .pong
                    default: reply.kind = .acknowledged; reply.sequence = 1
                    }
                    try peer.send(reply, deadline: .now.advanced(by: .seconds(2)))
                    // Keep the peer alive until the client rejects the response.
                    _ = try? peer.receive(deadline: .now.advanced(by: .seconds(2)))
                    return ManagedProcess.Result(termination: .exited(0), exitCode: 0, stdout: "", stderr: "", outputTruncated: false)
                }.value
            })
            await #expect(throws: ChatWindowFailure.invalidProtocol) { try await client.connect() }
            await client.stopAndWait()
        }
    }
}
