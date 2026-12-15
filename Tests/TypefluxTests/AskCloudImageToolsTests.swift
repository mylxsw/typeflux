import AppKit
import Foundation
import SwiftUI
import Testing
import TypefluxChat
@testable import Typeflux

private actor CloudImageFixture: AskCloudImageTransporting {
    var creates: [(AskCloudImageRequest, String)] = []
    var reads = 0
    var failFirstPoll = true
    var failCreate = false
    var enabled = true
    let id = "0d674b52-4549-4167-bde1-afebc7ce26e2"
    func configure(enabled: Bool = true, failCreate: Bool = false) { self.enabled = enabled; self.failCreate = failCreate }
    func catalog(token _: String) async throws -> AskCloudImageCatalog {
        .init(models: enabled ? [.init(alias: "image:gpt", generate: true, edit: true, aspectRatios: ["1:1", "16:9"], resolutions: ["1K"])] : [],
              defaultGenerateModel: "image:gpt", defaultEditModel: "image:gpt")
    }
    func upload(dataURL _: String, token _: String) async throws -> String { "uploaded-ref" }
    func create(_ request: AskCloudImageRequest, key: String, token _: String) async throws -> AskCloudImageJob {
        creates.append((request, key))
        if failCreate { throw URLError(.networkConnectionLost) }
        return .init(id: id, state: "processing", deadline: Date().addingTimeInterval(600))
    }
    func job(id: String, token _: String) async throws -> AskCloudImageJob {
        reads += 1
        if reads == 1 && failFirstPoll { throw URLError(.timedOut) }
        return .init(id: id, state: "succeeded", imageUrl: "https://example.com/image.png", deadline: Date())
    }
}

private actor CloudImageHTTP: CloudHTTPSession {
    var requests: [URLRequest] = []
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        let body = #"{"code":"OK","data":{"id":"0d674b52-4549-4167-bde1-afebc7ce26e2","state":"succeeded","image_url":"https://example.com/image.png","deadline":"2026-11-17T09:00:00Z"}}"#
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}
private struct CloudImageProber: CloudEndpointProbing {
    func probe(baseURL _: URL, nonce _: String, timeout _: TimeInterval) async throws -> CloudEndpointProbeResult {
        .init(latencyMs: 1, serverID: nil, serverVersion: nil, nonceMatches: true)
    }
}

@Suite(.serialized, .exclusiveUIState)
@MainActor struct AskCloudImageToolsTests {
    private func host(_ images: CloudImageFixture) -> AskDeviceBuiltinHost {
        .init(transport: AskDeviceTransport(), token: { "account" }, images: images, imagePollWait: {})
    }
    private func conversation() -> AskConversation {
        .init(id: "conversation", title: "Image", revision: 1, updatedAt: Date(), messages: [],
              run: .init(id: "run", deviceId: "device", status: "running", steps: 1, updatedAt: Date(), tools: [], pending: []))
    }
    @Test func catalogControlsBothToolsWithoutLocalAPIKey() async throws {
        let images = CloudImageFixture(), host = host(images)
        #expect(await host.availableDefinitions().map(\.name).contains("image_generate"))
        #expect(await host.availableDefinitions().map(\.name).contains("image_edit"))
        let definitions = await host.availableDefinitions()
        let definition = try #require(definitions.first { $0.name == "image_generate" })
        let encoded = try AskCoding.encoder().encode(definition)
        let schema = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let properties = (schema["parameters"] as? [String: Any])?["properties"] as? [String: [String: Any]]
        #expect(properties?["aspect_ratio"]?["enum"] as? [String] == ["16:9", "1:1"])
        #expect(properties?["resolution"]?["enum"] as? [String] == ["1K"])
        await images.configure(enabled: false)
        #expect(await host.availableDefinitions().map(\.name) == host.definitions().map(\.name))
    }
    @Test func pollingFailureDoesNotResubmitAndReturnsImageCard() async throws {
        let images = CloudImageFixture()
        let output = await host(images).execute(.init(call: .init(id: "call", function: .init(name: "image_generate", arguments: #"{"prompt":"cat"}"#)), conversation: conversation(), budgeted: false))
        #expect(!output.isError && output.generatedImage?.assetId == images.id)
        #expect(await images.creates.count == 1)
        #expect(await images.reads == 2)
        #expect(await images.creates.first?.1.hasPrefix("device-image:") == true)
    }
    @Test func uncertainSubmissionIsNeverAutomaticallyRepeated() async throws {
        let images = CloudImageFixture()
        await images.configure(failCreate: true)
        let output = await host(images).execute(.init(call: .init(id: "call", function: .init(name: "image_generate", arguments: #"{"prompt":"cat"}"#)), conversation: conversation(), budgeted: false))
        #expect(output.isError && output.text.contains("Do not resubmit automatically"))
        #expect(await images.creates.count == 1)
        #expect(await images.reads == 0)
    }
    @Test func cancellationKeepsJobIdentityAndNeverResubmits() async throws {
        let images = CloudImageFixture()
        let host = AskDeviceBuiltinHost(transport: AskDeviceTransport(), token: { "account" }, images: images,
            imagePollWait: { throw CancellationError() })
        let output = await host.execute(.init(call: .init(id: "call", function: .init(name: "image_generate", arguments: #"{"prompt":"cat"}"#)), conversation: conversation(), budgeted: false))
        #expect(output.isError && output.generatedImage == nil)
        #expect(output.text.contains("job_id=" + images.id))
        #expect(await images.creates.count == 1)
        #expect(await images.reads == 0)
    }
    @Test func editingResolvesUserReferencesAndPreservesGeneratedAssetIDs() async throws {
        let images = CloudImageFixture()
        var c = conversation()
        c.messages = [.init(id: "upload", role: "user", text: "Edit", image: "data:image/png;base64,x", createdAt: Date())]
        let projected = AskLocalPrompt.message(c.messages[0])["content"] as? [[String: Any]]
        #expect((projected?.first?["text"] as? String)?.contains("\"upload\"") == true)
        let call = AskToolCall(id: "edit", function: .init(name: "image_edit", arguments: #"{"prompt":"blue","image_refs":["upload","previous-job"]}"#))
        let output = await host(images).execute(.init(call: call, conversation: c, budgeted: false))
        #expect(!output.isError)
        #expect(await images.creates.first?.0.operation == "edit")
        #expect(await images.creates.first?.0.inputAssetIds == ["uploaded-ref", "previous-job"])
    }
    @Test func transportUsesExistingCreditProtocolAndStableIdempotency() async throws {
        let http = CloudImageHTTP()
        let transport = AskCloudImageTransport(executor: .init(selector: .init(baseURLs: [URL(string: "https://cloud.example")!], prober: CloudImageProber()), session: http))
        let result = try await transport.create(.init(operation: "edit", prompt: "blue", inputAssetIds: ["ref"]), key: "stable", token: "account")
        #expect(result.output?.generatedImage?.url == "https://example.com/image.png")
        let request = try #require(await http.requests.first)
        #expect(request.value(forHTTPHeaderField: "X-Typeflux-Credit-Version") == "2")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer account")
        #expect(request.value(forHTTPHeaderField: "Idempotency-Key") == "stable")
        let data = try #require(request.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(body["input_asset_ids"] as? [String] == ["ref"])
    }
    @Test func workEngineOffersCloudImagesAndPersistsApprovedResult() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let images = CloudImageFixture()
        let engine = AskLocalEngine(directory: root, builtinTools: host(images), allowsCloudModels: true)
        var request = AskSendRequest(id: "message", deviceId: "device", text: "Generate a cat", tools: [], modelRef: "cloud:default")
        request.kind = "work"; request.clientToolApproval = true
        var c = try await engine.send(conversationId: "conversation", request: request, token: "")
        #expect(c.run?.cloudTools?.contains { $0.name == "image_generate" } == true)
        let call = AskToolCall(id: "call", function: .init(name: "image_generate", arguments: #"{"prompt":"cat"}"#))
        c = try await engine.inferenceResult(conversationId: c.id, request: .init(runId: #require(c.run?.id), deviceId: "device", inferenceId: #require(c.run?.inference?.id), content: "", toolCalls: [call], usage: .init(promptTokens: 1, completionTokens: 1, totalTokens: 2)), token: "")
        #expect(c.run?.status == "waiting_tool")
        #expect(await images.creates.isEmpty)
        c = try await engine.result(conversationId: c.id, request: .init(approveExecution: true, runId: #require(c.run?.id), deviceId: "device", toolCallId: "call", content: "", isError: false), token: "")
        #expect(c.messages.filter { $0.generatedImage != nil }.count == 1)
        #expect(await images.creates.count == 1)
        let reloaded = AskLocalEngine(directory: root, builtinTools: host(images), allowsCloudModels: true)
        let saved = try await reloaded.conversation(id: c.id, token: "")
        #expect(saved.messages.last?.generatedImage == c.messages.last?.generatedImage)
    }
}

private actor ImageRecoveryHTTP: CloudHTTPSession {
    static let id = "0d674b52-4549-4167-bde1-afebc7ce26e2"
    var requests: [URLRequest] = []
    var state = "processing"
    var delayRead = false
    var delayCreate = false
    var failCreate = false
    var failNextRead = false

    func failSubmission() { failCreate = true }
    func interruptNextRead() { failNextRead = true }

    private var response: String {
        let url = state == "succeeded" ? #","image_url":"https://example.com/recovered.png""# : ""
        return """
        {"code":"OK","data":{"id":"\(Self.id)","state":"\(state)","deadline":"2099-11-17T09:00:00Z"\(url)}}
        """
    }

    func setState(_ state: String, delayRead: Bool = false, delayCreate: Bool = false) {
        self.state = state
        self.delayRead = delayRead
        self.delayCreate = delayCreate
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        let body: String
        var status = 200
        switch request.url?.path {
        case "/api/v1/image-models":
            body = #"{"code":"OK","data":{"models":[{"alias":"image:gpt","generate":true,"edit":true}],"default_generate_model":"image:gpt","default_edit_model":"image:gpt"}}"#
        case "/api/v1/image-assets":
            body = #"{"code":"OK","data":{"id":"uploaded-ref"}}"#
        case "/api/v1/image-jobs":
            if failCreate { throw URLError(.networkConnectionLost) }
            for _ in 0..<500 where delayCreate { try? await Task.sleep(for: .milliseconds(10)); await Task.yield() }
            body = response
        case "/api/v1/image-jobs/" + Self.id:
            if failNextRead {
                failNextRead = false
                throw URLError(.networkConnectionLost)
            }
            for _ in 0..<500 where delayRead {
                if Task.isCancelled { break }
                try? await Task.sleep(for: .milliseconds(10))
            }
            if state == "missing" {
                status = 404
                body = #"{"code":"IMAGE_NOT_FOUND"}"#
            } else {
                body = response
            }
        default:
            throw URLError(.unsupportedURL)
        }
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status,
                                                httpVersion: nil, headerFields: nil)!)
    }
}

private struct ImageRecoveryHistory: AskDeviceTransporting {
    func list(token _: String, offset _: Int) async throws -> [AskConversationSummary] { [] }
    func snapshot(id _: String, token _: String) async throws -> AskDeviceSnapshot? { nil }
    func put(id _: String, snapshot _: AskDeviceSnapshot, token _: String) async throws { }
    func webTool(name _: String, arguments _: String, token _: String) async throws -> AskBuiltinToolOutput {
        Issue.record("Unexpected tool execution")
        throw URLError(.unsupportedURL)
    }
}

private actor ImageRecoveryModelClient: AskModelCompleting {
    private(set) var calls = 0

    func complete(provider _: RegisteredProvider, connection _: SettingsStore.TextLLMConfiguration,
                  payload _: String, onUsage _: (@Sendable (AskTokenUsage) async -> Void)?,
                  onProgress _: (@Sendable (AskStreamProgress) async -> Void)?) async throws -> (String, [AskToolCall]) {
        calls += 1
        throw URLError(.unsupportedURL)
    }
}

@Suite(.serialized, .exclusiveUIState)
@MainActor struct AskImageResultRecoveryTests {
    private func api(_ root: URL, http: ImageRecoveryHTTP) -> AskApplicationAPI {
        stack(root, http: http).app
    }

    private func stack(_ root: URL, http: ImageRecoveryHTTP,
                       foregroundWait: Duration = .seconds(15)) -> (app: AskApplicationAPI, device: AskDeviceAPI) {
        let history = ImageRecoveryHistory()
        let local = Self.makeLegacy(root)
        let device = AskDeviceAPI(root: root, legacy: local, transport: history, resolveAccount: { token in
            switch token {
            case "token-a": return "a"
            case "token-b": return "b"
            default: throw AuthError.unauthorized
            }
        }, factory: { owner, directory in
            Self.makeEngine(directory, owner: owner, http: http, foregroundWait: foregroundWait)
        })
        return (.routed(cloud: device, local: local), device)
    }

    private nonisolated static func makeLegacy(_ root: URL) -> AskLocalEngine {
        AskLocalEngine(directory: root.appendingPathComponent("legacy"))
    }

    private nonisolated static func makeEngine(_ directory: URL, owner: String, http: ImageRecoveryHTTP,
                                               foregroundWait: Duration) -> AskLocalEngine {
        let selector = CloudEndpointSelector(baseURLs: [URL(string: "https://cloud.example")!], prober: CloudImageProber())
        let images = AskCloudImageTransport(executor: .init(selector: selector, session: http))
        return AskLocalEngine(directory: directory, builtinTools: AskDeviceBuiltinHost(
            transport: ImageRecoveryHistory(), token: { "token-" + owner }, images: images, imageOwner: owner,
            imagePollWait: { try await Task.sleep(for: foregroundWait) },
            imageRecoveryWait: { _ in try await Task.sleep(for: .milliseconds(30)) }), allowsCloudModels: true)
    }

    private func propose(_ name: String, editing: Bool, api: AskApplicationAPI, temporary: Bool = false) async throws -> (AskConversation, AskImageResultTarget) {
        var request = AskSendRequest(id: "user-image", deviceId: "device", text: "Create an image", tools: [], modelRef: "cloud:default")
        request.kind = editing ? "chat" : "work"
        if editing { request.modelRef = "local:fixture" }
        request.deviceCreate = true
        request.temporary = temporary
        request.clientToolApproval = true
        if editing { request.image = "data:image/png;base64,eA==" }
        let start = try await api.send(conversationId: "conversation", request: request, token: "token-a")
        let run = try #require(start.run)
        let arguments = editing ? #"{"prompt":"blue","image_refs":["user-image"]}"# : #"{"prompt":"blue"}"#
        let call = AskToolCall(id: "image-call", function: .init(name: name, arguments: arguments))
        let pending = try await api.inferenceResult(conversationId: start.id, request: .init(
            runId: run.id, deviceId: run.deviceId, inferenceId: #require(run.inference?.id),
            content: "", toolCalls: [call], usage: .init(promptTokens: 1, completionTokens: 1, totalTokens: 2)), token: "token-a")
        let source = try #require(pending.messages.last)
        try #require(source.toolCalls == [call])
        return (pending, .init(conversationId: start.id, messageId: source.id, callId: call.id))
    }

    private func waitForRequest(_ http: ImageRecoveryHTTP, path: String, count: Int = 1) async throws {
        for _ in 0..<300 {
            if await http.requests.filter({ $0.url?.path == path }).count >= count { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(Bool(false), "Missing HTTP request: \(path)")
    }

    @Test(arguments: ["image_generate", "image_edit"], [true, false])
    func originalCardRecoversAcrossStopRestartAndDuplicateClicks(name: String, succeeds: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let http = ImageRecoveryHTTP(), app = api(root, http: http)
        let editing = name == "image_edit"
        let (pending, target) = try await propose(name, editing: editing, api: app)
        let runId = try #require(pending.run?.id)
        let waiting = Task {
            try await app.result(conversationId: pending.id, request: .init(approveExecution: true, runId: runId,
                deviceId: "device", toolCallId: target.callId, content: "", isError: false), token: "token-a")
        }
        defer { waiting.cancel() }
        try await waitForRequest(http, path: "/api/v1/image-jobs")
        // Wait for the acknowledgement to be checkpointed, before the first poll.
        for _ in 0..<300 {
            let live = try await app.conversation(id: pending.id, token: "token-a")
            if live.messages.last?.imageJobs?[target.callId]?.id == ImageRecoveryHTTP.id { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let checkpoint = try await app.conversation(id: pending.id, token: "token-a")
        try #require(checkpoint.messages.last?.imageJobs?[target.callId]?.id == ImageRecoveryHTTP.id)
        #expect((await http.requests.filter { $0.url?.path == "/api/v1/image-assets" }).count == (editing ? 1 : 0))

        let stopped = try await app.cancel(conversationId: pending.id, runId: runId, token: "token-a")
        _ = try await waiting.value
        #expect(stopped.run?.status == "cancelled")
        await http.setState("processing", delayRead: true)
        let reopened = api(root, http: http)
        let saved = try await reopened.conversation(id: pending.id, token: "token-a")
        #expect(saved.messages.first { $0.id == target.messageId }?.imageJobs?[target.callId]?.state == .unconfirmed)
        let originalResultID = try #require(saved.messages.last?.id)
        var otherRequest = AskSendRequest(id: "other-user", deviceId: "device", text: "Another conversation",
            tools: [], modelRef: "cloud:default")
        otherRequest.deviceCreate = true
        otherRequest.kind = "work"
        let otherConversation = try await reopened.send(conversationId: "other-conversation", request: otherRequest, token: "token-a")
        let beforeRecovery = await http.requests.count
        _ = try await reopened.list(token: "token-b", offset: 0)
        let other = AskImageResultTarget(conversationId: "other-conversation", messageId: target.messageId, callId: target.callId)
        for (invalid, token) in [(target, "token-b"), (other, "token-a"), (target, "wrong-token")] {
            await #expect(throws: (any Error).self) { try await reopened.checkImageResult(invalid, token: token) }
        }

        // Neither reopening nor an account switch should restart a stopped wait.
        try await Task.sleep(for: .milliseconds(80))
        #expect(await http.requests.count == beforeRecovery)
        await http.setState("processing")
        let processing = try await reopened.checkImageResult(target, token: "token-a")
        #expect(processing.messages.first { $0.id == target.messageId }?.imageJobs?[target.callId]?.state == .processing)
        let path = "/api/v1/image-jobs/" + ImageRecoveryHTTP.id
        await http.setState(succeeds ? "succeeded" : "failed", delayRead: true)
        let first = Task { try await reopened.checkImageResult(target, token: "token-a") }
        defer { first.cancel() }
        try await waitForRequest(http, path: path, count: 2)
        let selectedElsewhere = try await reopened.conversation(id: otherConversation.id, token: "token-a")
        #expect(selectedElsewhere.messages == otherConversation.messages)
        let duplicate = try await reopened.checkImageResult(target, token: "token-a")
        #expect(duplicate == processing)
        await http.setState(succeeds ? "succeeded" : "failed")
        let finished = try await first.value
        #expect(finished.run?.status == "cancelled" && finished.run?.inference == nil)
        #expect(finished.messages.last?.id == originalResultID)
        #expect(finished.messages.last?.isError == !succeeds)
        #expect(finished.messages.last?.generatedImage?.assetId == (succeeds ? ImageRecoveryHTTP.id : nil))
        let nextLaunch = api(root, http: http)
        #expect(try await nextLaunch.conversation(id: pending.id, token: "token-a").messages == finished.messages)
        _ = try await nextLaunch.checkImageResult(target, token: "token-a")

        let recoveryRequests = await Array(http.requests.dropFirst(beforeRecovery))
        #expect(recoveryRequests.count == 2)
        for read in recoveryRequests {
            #expect(read.httpMethod == "GET" && read.url?.path == path)
            #expect(read.value(forHTTPHeaderField: "Authorization") == "Bearer token-a")
            #expect(read.httpBody == nil && read.value(forHTTPHeaderField: "Idempotency-Key") == nil)
        }
    }

    @Test(arguments: [true, false])
    func terminalImageRecoveryKeepsStopMetadataOutOfModelAndCache(succeeds: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaultsName = "image-reconciliation-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: defaultsName))
        defer {
            defaults.removePersistentDomain(forName: defaultsName)
            try? FileManager.default.removeItem(at: root)
        }
        let http = ImageRecoveryHTTP(), app = api(root, http: http)
        let name = succeeds ? "image_edit" : "image_generate"
        let (pending, target) = try await propose(name, editing: succeeds, api: app)
        let runID = try #require(pending.run?.id)
        let waiting = Task {
            try await app.result(conversationId: pending.id, request: .init(approveExecution: true, runId: runID,
                deviceId: "device", toolCallId: target.callId, content: "", isError: false), token: "token-a")
        }
        defer { waiting.cancel() }
        try await waitForRequest(http, path: "/api/v1/image-jobs")
        for _ in 0..<300 {
            let live = try await app.conversation(id: pending.id, token: "token-a")
            if live.messages.last?.imageJobs?[target.callId] != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let stopped = try await app.cancel(conversationId: pending.id, runId: runID, token: "token-a")
        _ = try await waiting.value
        let cancelled = try #require(stopped.messages.last)
        try #require(cancelled.harness?.outcome?.safeStatus == .cancelled)
        try #require(cancelled.diagnostic != nil)

        let cacheURL = root.appendingPathComponent("presentation.sqlite")
        let cache = try AskConversationCache(url: cacheURL)
        let modelClient = ImageRecoveryModelClient()
        let library = AskModelLibrary(defaults: defaults, automaticallyLoadsCatalog: false)
        func makeModel(cache: AskConversationCache) -> AskConversationModel {
            let model = AskConversationModel(api: app, cache: cache, tools: AskTestTools(), capture: AskTestCapture(),
                deviceId: "device", modelLibrary: library, defaults: defaults,
                session: { ("a", "token-a") }, modelClient: modelClient)
            model.automaticRecoveryEnabled = false
            return model
        }

        let model = makeModel(cache: cache)
        defer { model.resetSession() }
        await model.select(pending.id)
        try #require(model.selected?.messages.last?.harness?.outcome?.safeStatus == .cancelled)
        let requestCount = await http.requests.count
        await http.setState(succeeds ? "succeeded" : "failed")
        try await model.checkImageResult(target)
        let displayed = try #require(model.selected)
        let result = try #require(displayed.messages.last)
        assertTerminalImageDisplay(in: displayed, target: target, resultID: cancelled.id, succeeds: succeeds)
        let recorded = try #require(try await cache.load(id: pending.id, owner: "a"))
        assertTerminalImageDisplay(in: recorded, target: target, resultID: cancelled.id, succeeds: succeeds)
        #expect(displayed.reconciling(stopped).messages.last == result)

        // A delayed observer can save the stopped revision after the GET completed.
        try await cache.save(stopped, owner: "a")
        let reopenedCache = try AskConversationCache(url: cacheURL)
        let stored = try #require(try await reopenedCache.load(id: pending.id, owner: "a"))
        assertTerminalImageDisplay(in: stored, target: target, resultID: cancelled.id, succeeds: succeeds)
        let reopened = makeModel(cache: reopenedCache)
        defer { reopened.resetSession() }
        await reopened.select(pending.id)
        let reopenedValue = try #require(reopened.selected)
        assertTerminalImageDisplay(in: reopenedValue, target: target, resultID: cancelled.id, succeeds: succeeds)

        // With no typed job receipt, preserve the generic legacy merge.
        var legacy = displayed
        let origin = try #require(legacy.messages.firstIndex { $0.id == target.messageId })
        legacy.messages[origin].imageJobs = nil
        #expect(legacy.reconciling(stopped).messages.last?.harness == cancelled.harness)
        #expect(legacy.reconciling(stopped).messages.last?.diagnostic == cancelled.diagnostic)
        legacy.messages[origin].imageJobs = stopped.messages[origin].imageJobs
        #expect(legacy.reconciling(stopped).messages.last?.harness == cancelled.harness)
        legacy.messages[origin].imageJobs = displayed.messages[origin].imageJobs
        legacy.messages[origin].toolCalls?[0].function.name = "web_fetch"
        #expect(legacy.reconciling(stopped).messages.last?.harness == cancelled.harness)

        let reads = await Array(http.requests.dropFirst(requestCount))
        let modelCalls = await modelClient.calls
        let read = try #require(reads.first)
        let path = "/api/v1/image-jobs/" + ImageRecoveryHTTP.id
        #expect(reads.count == 1 && read.httpMethod == "GET" && read.url?.path == path)
        let authorized = read.value(forHTTPHeaderField: "Authorization") == "Bearer token-a"
        #expect(authorized && read.httpBody == nil)
        #expect(modelCalls == 0)
        print("IMAGE_RECOVERY tool=\(name) success=\(succeeds) requests=\(reads.count) "
            + "method=\(read.httpMethod ?? "?") path=\(read.url?.path ?? "?") authenticated=\(authorized) "
            + "submissions=\(reads.filter { $0.httpMethod == "POST" && $0.url?.path == "/api/v1/image-jobs" }.count) "
            + "uploads=\(reads.filter { $0.url?.path == "/api/v1/image-assets" }.count) modelCalls=\(modelCalls)")
    }

    private func assertTerminalImageDisplay(in conversation: AskConversation, target: AskImageResultTarget,
                                            resultID: String, succeeds: Bool) {
        guard let result = conversation.messages.first(where: { $0.id == resultID }),
              let source = conversation.messages.first(where: { $0.id == target.messageId }) else {
            Issue.record("Missing the original assistant or tool message")
            return
        }
        #expect(result.isError == !succeeds)
        #expect(result.harness == nil && result.diagnostic == nil)
        #expect(result.generatedImage?.assetId == (succeeds ? ImageRecoveryHTTP.id : nil))
        #expect(AskPresentation.toolState(result: result) == (succeeds ? .done : .failed))
        let group = AskActivityGroup(id: source.id, messages: [source])
        let status = AskActivity.status(group, results: [result], streamingId: nil, approvalToolId: nil)
        #expect(status == (succeeds ? .done : .failed))
    }

    @Test(arguments: [true, false])
    func lateSubmissionRespectsStopBeforeReceipt(terminal: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let http = ImageRecoveryHTTP(), app = api(root, http: http)
        let (pending, target) = try await propose("image_generate", editing: false, api: app)
        let runId = try #require(pending.run?.id)
        let state = terminal ? "succeeded" : "processing"
        await http.setState(state, delayCreate: true)
        let waiting = Task {
            try await app.result(conversationId: pending.id, request: .init(approveExecution: true, runId: runId,
                deviceId: "device", toolCallId: target.callId, content: "", isError: false), token: "token-a")
        }
        defer { waiting.cancel() }
        try await waitForRequest(http, path: "/api/v1/image-jobs")
        let stopped = try await app.cancel(conversationId: pending.id, runId: runId, token: "token-a")
        #expect(stopped.messages.last?.generatedImage == nil)
        await http.setState(state)
        let late = try await waiting.value
        #expect(late.run?.status == "cancelled")
        #expect(late.messages.last?.id == stopped.messages.last?.id)
        #expect(late.messages.last?.generatedImage?.assetId == (terminal ? ImageRecoveryHTTP.id : nil))
        let reopened = api(root, http: http)
        let saved = try await reopened.conversation(id: pending.id, token: "token-a")
        let source = try #require(saved.messages.first { $0.id == target.messageId })
        #expect(source.imageJobs?[target.callId]?.id == ImageRecoveryHTTP.id)
        #expect(source.imageSubmissions?[target.callId] == .stopped)
        #expect(!saved.hasAutomaticImageWait(owner: "a", at: .now))
        try await Task.sleep(for: .milliseconds(80))
        #expect(await http.requests.map(\.httpMethod) == ["GET", "POST"])
    }

    @Test func legacyRecognitionRequiresOriginalLocallyExecutedImageCall() throws {
        let runId = "run"
        let resultText = "Image request did not complete: \(CancellationError().localizedDescription). job_id=\(ImageRecoveryHTTP.id). The cloud job may still finish. Do not automatically submit another image request."
        let call = AskToolCall(id: "call", function: .init(name: "image_edit", arguments: "{}"))
        let source = AskMessage(id: "source", role: "assistant", text: "", toolCalls: [call], createdAt: .distantPast, runId: runId)
        let result = AskMessage(id: "result", role: "tool", text: resultText, toolCallId: call.id, isError: true,
                                createdAt: .now, runId: runId)
        let value = AskConversation(id: "conversation", title: "", revision: 1, updatedAt: .now, messages: [source, result])
        var base = AskLocalRecord(conversation: value)
        base.localUsage = .init(since: source.createdAt, historicalGap: false, invocations: [
            .init(deviceId: "device", usage: .init(id: "inference", runId: runId, messageId: source.id,
                modelRef: "cloud:default", purpose: "answer", createdAt: source.createdAt, source: "client", status: "pending", version: 1))
        ])
        var trusted = base
        let migrated = trusted.backfillImageReceipts(owner: "a")
        #expect(migrated)
        #expect(trusted.conversation.messages[0].imageJobs?[call.id] == .init(id: ImageRecoveryHTTP.id, owner: "a"))
        let migratedAgain = trusted.backfillImageReceipts(owner: "a")
        #expect(!migratedAgain)

        var imported = base
        imported.localUsage = nil
        let migratedImported = imported.backfillImageReceipts(owner: "a")
        #expect(!migratedImported)
        var wrongTool = base
        wrongTool.conversation.messages[0].toolCalls?[0].function.name = "web_fetch"
        let migratedWrongTool = wrongTool.backfillImageReceipts(owner: "a")
        #expect(!migratedWrongTool)
        var plainText = base
        plainText.conversation.messages[1].text = "untrusted prefix " + resultText
        let migratedPlainText = plainText.backfillImageReceipts(owner: "a")
        #expect(!migratedPlainText)
        var wrongRole = base
        wrongRole.conversation.messages[1].role = "assistant"
        let migratedWrongRole = wrongRole.backfillImageReceipts(owner: "a")
        #expect(!migratedWrongRole)
        var wrongRun = base
        wrongRun.conversation.messages[1].runId = "other"
        let migratedWrongRun = wrongRun.backfillImageReceipts(owner: "a")
        #expect(!migratedWrongRun)
    }

    @Test func originalImageResultButtonTargetsItsCard() async throws {
        let accessibility = AskWorkspaceTestAccessibility()
        let previousLanguage = AppLocalization.shared.language
        AppLocalization.shared.setLanguage(.simplifiedChinese)
        defer {
            accessibility.restore()
            AppLocalization.shared.setLanguage(previousLanguage)
        }
        let call = AskToolCall(id: "original-image", function: .init(name: "image_edit", arguments: "{}"))
        let target = AskImageResultTarget(conversationId: "original-conversation", messageId: "original-step", callId: call.id)
        var checks: [AskImageResultTarget] = []
        let content = AskImageGenerationCard(call: call, result: nil, status: .paused, active: false,
            startedAt: nil, receipt: .init(id: UUID().uuidString, owner: "synthetic"), target: target)
            .environment(\.askCheckImageResult, { checks.append($0) })
            .padding(20).frame(width: 460, height: 510).background(AskTheme.surface)
            .environment(\.colorScheme, .dark)
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 460, height: 510),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: content)
        hosting.appearance = NSAppearance(named: .darkAqua)
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        let identifier = "ask.image.checkResult." + call.id
        for _ in 0..<100 {
            if AskWorkspaceTestAccessibility.element(identifier: identifier, in: window) != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        if let path = ProcessInfo.processInfo.environment["TYPEFLUX_ASK_STOP_EVIDENCE"] {
            let view = try #require(window.contentView)
            view.layoutSubtreeIfNeeded()
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: path).appendingPathComponent("image-original-result.png"))
        }
        let button = try #require(AskWorkspaceTestAccessibility.element(identifier: identifier, in: window))
        #expect(AskWorkspaceTestAccessibility.value(button, "accessibilityLabel") as? String == L("ask.image.checkResult"))
        let point = try AskWorkspaceTestAccessibility.center(identifier: identifier, in: window)
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
            NSApp.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
        }
        for _ in 0..<100 {
            if !checks.isEmpty { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(checks == [target])
    }

    @Test func recoveryCardDistinguishesJobStatesAndLocalizesControl() {
        var receipt = AskImageJobReceipt(id: ImageRecoveryHTTP.id, owner: "a")
        #expect(AskImageCardState.resolve(result: nil, status: .paused, active: true, started: true, receipt: receipt) == .interrupted)
        receipt.state = .processing
        #expect(AskImageCardState.resolve(result: nil, status: .paused, active: false, started: false, receipt: receipt) == .processing)
        receipt.state = .failed
        #expect(AskImageCardState.resolve(result: nil, status: .done, active: false, started: false, receipt: receipt) == .failed)
        for language in AppLanguage.allCases {
            for key in ["ask.image.checkResult", "ask.image.cloudProcessing", "ask.image.checkFailed",
                        "ask.image.stopWaiting", "ask.image.stopHint", "ask.image.cloudBillingHint",
                        "ask.image.submissionUnconfirmed"] {
                #expect(AppLocalization.shared.string(key, in: language) != key)
            }
        }
    }
}

extension AskImageResultRecoveryTests {
    @Test(arguments: ["image_generate", "image_edit"])
    func successfulImageWaitContinuesTheOriginalTurn(name: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let http = ImageRecoveryHTTP()
        let (app, _) = stack(root, http: http, foregroundWait: .milliseconds(80))
        let (pending, target) = try await propose(name, editing: name == "image_edit", api: app)
        let waiting = try approve(pending, target, app: app)
        defer { waiting.cancel() }
        try await waitForRequest(http, path: "/api/v1/image-jobs")
        await http.setState("succeeded")
        let result = try await waiting.value
        #expect(result.run?.id == pending.run?.id)
        #expect(result.run?.status == "waiting_inference" && result.run?.inference != nil)
        #expect(result.messages.last?.generatedImage?.assetId == ImageRecoveryHTTP.id)
        #expect((await http.requests).filter { $0.url?.path == "/api/v1/image-jobs" }.count == 1)
    }

    @Test(arguments: ["image_generate", "image_edit"])
    func cancelledWaitRecoversOnOriginalCardWithoutClick(name: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaultsName = "image-auto-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: defaultsName))
        defer {
            defaults.removePersistentDomain(forName: defaultsName)
            try? FileManager.default.removeItem(at: root)
        }
        let http = ImageRecoveryHTTP()
        let (app, device) = stack(root, http: http)
        let editing = name == "image_edit"
        let (pending, target) = try await propose(name, editing: editing, api: app)
        await http.setState("processing", delayCreate: !editing)
        let waiting = try approve(pending, target, app: app)
        defer { waiting.cancel() }
        try await waitForRequest(http, path: "/api/v1/image-jobs")
        let path = "/api/v1/image-jobs/" + ImageRecoveryHTTP.id
        if editing {
            // The original waiter has the receipt but is suspended before its first GET.
            for _ in 0..<150 {
                let value = try await app.imageResultSnapshot(id: pending.id, token: "token-a")
                if value.hasAutomaticImageWait(owner: "a", at: .now) { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            let checkpoint = try await app.imageResultSnapshot(id: pending.id, token: "token-a")
            try #require(checkpoint.hasAutomaticImageWait(owner: "a", at: .now))
        }
        await http.interruptNextRead()
        waiting.cancel()
        await http.setState("processing", delayRead: true)
        await #expect(throws: CancellationError.self) { try await waiting.value }
        let interrupted = try await app.imageResultSnapshot(id: pending.id, token: "token-a")
        let originalResultID = try #require(interrupted.messages.last?.id)
        #expect(interrupted.run?.status == "cancelled")
        #expect(interrupted.hasAutomaticImageWait(owner: "a", at: .now))
        try await waitForRequest(http, path: path, count: 2)
        let requestCount = await http.requests.count
        _ = try await app.checkImageResult(target, token: "token-a")
        #expect(await http.requests.count == requestCount)

        // Suspend the old engine's tracking, then restore from disk under the
        // same account. Keep the read in flight until selection is established.
        await device.imageAccountDidChange(token: nil)
        let (reopened, reopenedDevice) = stack(root, http: http)
        await reopenedDevice.imageAccountDidChange(token: "token-a")
        let cache = try AskConversationCache(url: root.appendingPathComponent("cache.sqlite"))
        let modelClient = ImageRecoveryModelClient()
        let model = AskConversationModel(api: reopened, cache: cache, tools: AskTestTools(), capture: AskTestCapture(),
            deviceId: "device", modelLibrary: AskModelLibrary(defaults: defaults, automaticallyLoadsCatalog: false),
            defaults: defaults, session: { ("a", "token-a") }, modelClient: modelClient)
        model.automaticRecoveryEnabled = false
        defer { model.resetSession() }
        await model.select(pending.id)
        try #require(model.selected?.messages.last?.generatedImage == nil)
        await http.setState("succeeded")
        for _ in 0..<350 {
            if model.selected?.messages.last?.generatedImage != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let displayed = try #require(model.selected)
        assertTerminalImageDisplay(in: displayed, target: target, resultID: originalResultID, succeeds: true)
        let cached = try #require(try await cache.load(id: pending.id, owner: "a"))
        #expect(cached.messages == displayed.messages)
        let requests = await http.requests
        let submissions = requests.filter { $0.url?.path == "/api/v1/image-jobs" }
        let uploads = requests.filter { $0.url?.path == "/api/v1/image-assets" }
        let reads = requests.filter { $0.url?.path == path }
        let modelCalls = await modelClient.calls
        #expect(submissions.count == 1 && submissions.first?.httpMethod == "POST")
        #expect(uploads.count == (editing ? 1 : 0))
        #expect(reads.count >= 3 && reads.allSatisfy {
            $0.httpMethod == "GET" && $0.httpBody == nil && $0.value(forHTTPHeaderField: "Authorization") == "Bearer token-a"
        })
        #expect(modelCalls == 0)
        print("IMAGE_AUTO tool=\(name) POST=\(submissions.count) upload=\(uploads.count) GET=\(reads.count) model=\(modelCalls) originalCard=\(displayed.messages.last?.id == originalResultID)")
    }

    @Test func reusedImageCallIDDoesNotDisplayAnOlderTurnsResult() throws {
        let date = Date()
        let call = AskToolCall(id: "reused", function: .init(name: "image_generate", arguments: "{}"))
        var source = AskMessage(id: "image-first", role: "assistant", text: "", toolCalls: [call],
                                createdAt: date, runId: "run-first")
        source.imageJobs = [call.id: .init(id: ImageRecoveryHTTP.id, owner: "a", state: .completed)]
        let image = AskGeneratedImage(assetId: ImageRecoveryHTTP.id, url: "https://example.com/result.png")
        let result = AskMessage(id: "result", role: "tool", text: "", toolCallId: call.id,
                                createdAt: date, runId: source.runId, generatedImage: image)
        let user = AskMessage(id: "user-next", role: "user", text: "Next", createdAt: date, runId: "run-next")
        let next = AskMessage(id: "image-next", role: "assistant", text: "", toolCalls: [call],
                              createdAt: date, runId: user.runId)
        let cache = AskActivityOutputCache()
        let items = cache.prepare(conversationID: "conversation", messages: [source, user, next], results: [result], changes: [:])
        #expect(cache.results(for: .init(id: source.id, messages: [source]), live: [:]) == [result])
        #expect(cache.results(for: .init(id: next.id, messages: [next]), live: [:]).isEmpty)
        #expect(items.flatMap(\.outputs.generatedImages) == [image])
    }

    @Test func terminalImageWaitDoesNotReplaceANewerTurn() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let http = ImageRecoveryHTTP()
        let (app, _) = stack(root, http: http)
        let (pending, target) = try await propose("image_generate", editing: false, api: app)
        let waiting = try approve(pending, target, app: app)
        defer { waiting.cancel() }
        try await waitForRequest(http, path: "/api/v1/image-jobs")
        await http.setState("processing", delayRead: true)
        waiting.cancel()
        _ = try? await waiting.value
        let path = "/api/v1/image-jobs/" + ImageRecoveryHTTP.id
        try await waitForRequest(http, path: path)
        let stopped = try await app.imageResultSnapshot(id: pending.id, token: "token-a")
        let resultID = try #require(stopped.messages.last?.id)
        let next = try await app.send(conversationId: pending.id, request: .init(
            id: "next-question", deviceId: "device", text: "What is next?", tools: [], modelRef: "cloud:default"), token: "token-a")
        let run = try #require(next.run)
        #expect(run.id != pending.run?.id)
        await http.setState("succeeded")
        let answer = try await app.inferenceResult(conversationId: pending.id, request: .init(
            runId: run.id, deviceId: run.deviceId, inferenceId: #require(run.inference?.id),
            content: "The new answer", usage: .init(promptTokens: 1, completionTokens: 1, totalTokens: 2)), token: "token-a")
        #expect(answer.run?.status == "completed")
        for _ in 0..<150 {
            let snapshot = try await app.imageResultSnapshot(id: pending.id, token: "token-a")
            if snapshot.messages.contains(where: { $0.id == resultID && $0.generatedImage != nil }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let latest = try await app.imageResultSnapshot(id: pending.id, token: "token-a")
        #expect(latest.run?.id == run.id && latest.run?.status == "completed")
        #expect(latest.messages.last?.text == "The new answer")
        #expect(latest.messages.first { $0.id == resultID }?.generatedImage?.assetId == ImageRecoveryHTTP.id)
        #expect((await http.requests).filter { $0.url?.path == "/api/v1/image-jobs" }.count == 1)
    }

    @Test func unknownSubmissionStaysUnconfirmedAfterReopen() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let http = ImageRecoveryHTTP(), app = api(root, http: http)
        let (pending, target) = try await propose("image_generate", editing: false, api: app)
        await http.failSubmission()
        let waiting = try approve(pending, target, app: app)
        defer { waiting.cancel() }
        let result = try await waiting.value
        #expect(result.run?.status == "cancelled")
        #expect(result.messages.last?.text.contains("submission is unconfirmed") == true)
        let reopened = api(root, http: http)
        let saved = try await reopened.conversation(id: pending.id, token: "token-a")
        let source = try #require(saved.messages.first { $0.id == target.messageId })
        #expect(source.imageSubmissions?[target.callId] == .unconfirmed)
        #expect(source.imageJobs?[target.callId] == nil)
        await #expect(throws: (any Error).self) { try await reopened.checkImageResult(target, token: "token-a") }
        #expect((await http.requests).map(\.httpMethod) == ["GET", "POST"])
    }

    @Test(arguments: [false, true])
    func deletingConversationDiscardsInFlightImageResult(temporary: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let http = ImageRecoveryHTTP()
        let (app, device) = stack(root, http: http)
        let (pending, target) = try await propose("image_generate", editing: false, api: app,
                                                  temporary: temporary)
        let waiting = try approve(pending, target, app: app)
        defer { waiting.cancel() }
        try await waitForRequest(http, path: "/api/v1/image-jobs")
        await http.setState("succeeded", delayRead: true)
        waiting.cancel()
        _ = try? await waiting.value
        let path = "/api/v1/image-jobs/" + ImageRecoveryHTTP.id
        try await waitForRequest(http, path: path)
        await device.imageAccountDidChange(token: "token-b")
        await #expect(throws: (any Error).self) { try await app.imageResultSnapshot(id: pending.id, token: "token-b") }
        try await app.delete(conversationId: pending.id, token: "token-a")
        await http.setState("succeeded")
        await device.imageAccountDidChange(token: "token-a")
        let reopened = api(root, http: http)
        await #expect(throws: (any Error).self) { try await reopened.conversation(id: pending.id, token: "token-a") }
        #expect((await http.requests).filter { $0.url?.path == path }.count == 1)
    }

    @Test func missingImageJobStopsAutomaticReadsAcrossReopen() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let http = ImageRecoveryHTTP()
        let (app, _) = stack(root, http: http)
        let (pending, target) = try await propose("image_generate", editing: false, api: app)
        let waiting = try approve(pending, target, app: app)
        defer { waiting.cancel() }
        try await waitForRequest(http, path: "/api/v1/image-jobs")
        waiting.cancel()
        _ = try? await waiting.value
        let path = "/api/v1/image-jobs/" + ImageRecoveryHTTP.id
        await http.setState("missing")
        try await waitForRequest(http, path: path)
        for _ in 0..<150 {
            let value = try await app.imageResultSnapshot(id: pending.id, token: "token-a")
            if !value.hasAutomaticImageWait(owner: "a", at: .now) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let count = await http.requests.count
        let reopened = api(root, http: http)
        let saved = try await reopened.conversation(id: pending.id, token: "token-a")
        #expect(!saved.hasAutomaticImageWait(owner: "a", at: .now))
        #expect(saved.messages.first { $0.id == target.messageId }?.imageJobs?[target.callId]?.state == .unconfirmed)
        try await Task.sleep(for: .milliseconds(80))
        #expect(await http.requests.count == count)
    }

    @Test func modelStopCancelsAnApprovedImageWait() async throws {
        let suite = "headless-stop-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let fixture = try AskTestFixture(defaults: defaults)
        let model = fixture.model
        defer {
            model.resetSession()
            try? FileManager.default.removeItem(at: fixture.root)
            defaults.removePersistentDomain(forName: suite)
        }
        model.setConversationKind(.chat, launcher: false)
        let definition = AskToolDefinition(name: "image_generate", description: "Generate an image",
                                           parameters: JSONValue(data: Data("{}".utf8)))
        await fixture.api.setCloudTools([definition])
        let (stream, response) = AsyncStream<Void>.makeStream()
        let blockedResponse = Task { for await _ in stream {} }
        defer { response.finish() }
        await fixture.api.holdCloudApprovalResponse(blockedResponse)
        await fixture.api.setTool(.init(id: "stop-image", function: .init(
            name: definition.name, arguments: #"{"prompt":"Blue square"}"#)))
        model.draft.text = "Create an image"
        model.draft.storesLocally = false
        try #require(model.submitDraft())
        try await fixture.wait { !model.pendingApprovals.isEmpty }
        let conversation = try #require(model.selected)
        model.approve(conversationId: conversation.id, allowed: true)
        try await fixture.wait { model.isGeneratingImage }
        model.stop()
        try await fixture.wait { model.selected?.run?.status == "cancelled" && !model.isBusy }
        let runId = try #require(conversation.run?.id)
        #expect(await fixture.api.cancellations == [runId])
        #expect(await fixture.api.results.isEmpty)
        #expect(!model.isGeneratingImage)
    }

    @Test func ordinaryTextStopStillSettlesTheActiveTurn() async throws {
        let suite = "headless-stop-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let fixture = try AskTestFixture(defaults: defaults)
        defer {
            fixture.model.resetSession()
            try? FileManager.default.removeItem(at: fixture.root)
            defaults.removePersistentDomain(forName: suite)
        }
        await fixture.api.setStreamsOnSend(true)
        fixture.model.launcherDraft.text = "Summarize this text"
        fixture.model.submitLauncher()
        try await fixture.wait { fixture.model.selected?.run?.isActive == true && !fixture.model.busyIds.isEmpty }
        let active = try #require(fixture.model.selected)
        fixture.model.stop()
        try await fixture.wait { fixture.model.selected?.run?.status == "cancelled" && fixture.model.busyIds.isEmpty }
        let runId = try #require(active.run?.id)
        #expect(await fixture.api.cancellations == [runId])
        #expect(fixture.model.selected?.run?.id == active.run?.id)
        #expect(fixture.model.selected?.messages.allSatisfy { $0.imageJobs == nil && $0.imageSubmissions == nil } == true)
    }

    private func approve(_ pending: AskConversation, _ target: AskImageResultTarget,
                         app: AskApplicationAPI) throws -> Task<AskConversation, Error> {
        let runId = try #require(pending.run?.id)
        return Task {
            try await app.result(conversationId: pending.id, request: .init(approveExecution: true, runId: runId,
                deviceId: "device", toolCallId: target.callId, content: "", isError: false), token: "token-a")
        }
    }
}
