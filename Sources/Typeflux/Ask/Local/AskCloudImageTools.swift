import Foundation
import os
import TypefluxChat

struct AskCloudImageCatalog: Decodable, Sendable {
    struct Model: Decodable, Sendable {
        var alias: String
        var generate: Bool
        var edit: Bool
        var aspectRatios: [String]? = nil
        var resolutions: [String]? = nil
    }
    var models: [Model]
    var defaultGenerateModel: String
    var defaultEditModel: String

    var definitions: [AskToolDefinition] {
        var result: [AskToolDefinition] = []
        if models.contains(where: { $0.alias == defaultGenerateModel && $0.generate }) {
            result.append(definition(edit: false))
        }
        if models.contains(where: { $0.alias == defaultEditModel && $0.edit }) {
            result.append(definition(edit: true))
        }
        return result
    }

    private func definition(edit: Bool) -> AskToolDefinition {
        let supported = models.filter { edit ? $0.edit : $0.generate }
        var properties: [String: Any] = [
            "prompt": ["type": "string"],
            "model": ["type": "string", "enum": supported.map(\.alias), "description": "Omit to use the configured default."],
            "aspect_ratio": ["type": "string", "description": "Omit unless the user requests a particular aspect ratio."],
            "resolution": ["type": "string", "description": "Omit unless the user requests a particular resolution."]
        ]
        for (name, values) in [("aspect_ratio", supported.flatMap { $0.aspectRatios ?? [] }),
                               ("resolution", supported.flatMap { $0.resolutions ?? [] })] where !values.isEmpty {
            properties[name] = ["type": "string", "enum": Array(Set(values)).sorted(),
                                "description": "Optional; omit to use the cloud default."]
        }
        if edit {
            properties["image_refs"] = ["type": "array", "items": ["type": "string"],
                "description": "asset_id from an earlier generated image, or a user image attachment ID."]
        }
        return .init(name: edit ? "image_edit" : "image_generate", description: """
        \(edit ? "Edit reference images" : "Generate an image") using Typeflux Cloud when the user asks for it.
        Produces one image at the published per-image Credit price. Omit model to use the cloud default.
        Results appear as image cards. Do not substitute scripts or SVG drawings for this tool.
        Never automatically repeat a failed, cancelled or uncertain image request.
        """, parameters: AskLocalWebTools.schema(properties, required: edit ? ["prompt", "image_refs"] : ["prompt"]))
    }
}

struct AskCloudImageRequest: Codable, Sendable {
    var operation: String
    var prompt: String
    var model: String?
    var aspectRatio: String?
    var resolution: String?
    var inputAssetIds: [String]
}

struct AskCloudImageJob: Codable, Equatable, Sendable {
    var id: String
    var state: String
    var imageUrl: String?
    var errorCode: String?
    var deadline: Date

    var output: AskBuiltinToolOutput? {
        if state == "succeeded" {
            guard let imageUrl else {
                return .init(text: "Image result URL is missing. Do not generate again automatically.", isError: true)
            }
            let image = AskGeneratedImage(assetId: id, url: imageUrl)
            guard image.safeURL != nil else { return .init(text: "Image result URL is invalid. Do not generate again automatically.", isError: true) }
            return .init(text: "Image created. asset_id=\(id) URL=\(imageUrl)", isError: false, generatedImage: image)
        }
        if state == "failed" {
            return .init(text: "Image generation failed (\(errorCode ?? "unknown")); job_id=\(id). Do not retry automatically.", isError: true)
        }
        return nil
    }
}

protocol AskCloudImageTransporting: Sendable {
    func catalog(token: String) async throws -> AskCloudImageCatalog
    func upload(dataURL: String, token: String) async throws -> String
    func create(_ request: AskCloudImageRequest, key: String, token: String) async throws -> AskCloudImageJob
    func job(id: String, token: String) async throws -> AskCloudImageJob
}

struct AskCloudImageTransport: AskCloudImageTransporting {
    var executor = CloudRequestExecutor()

    func catalog(token: String) async throws -> AskCloudImageCatalog {
        try await request("/image-models", token: token)
    }

    func upload(dataURL: String, token: String) async throws -> String {
        struct Uploaded: Decodable { var id: String }
        let body = try JSONSerialization.data(withJSONObject: ["data_url": dataURL])
        let result: Uploaded = try await request("/image-assets", body: body, token: token)
        return result.id
    }

    func create(_ value: AskCloudImageRequest, key: String, token: String) async throws -> AskCloudImageJob {
        try await request("/image-jobs", body: AskCoding.encoder().encode(value), key: key, token: token)
    }

    func job(id: String, token: String) async throws -> AskCloudImageJob {
        guard UUID(uuidString: id) != nil else { throw ChatAPIError.invalidResponse }
        return try await request("/image-jobs/\(id)", token: token)
    }

    private func request<T: Decodable>(_ path: String, body: Data? = nil, key: String? = nil, token: String) async throws -> T {
        let path = "/api/v1" + path
        let build: @Sendable (URL) -> URLRequest = { base in
            var request = ChatRequest.make(baseURL: base, path: path, method: body == nil ? "GET" : "POST", body: body, token: token, timeout: 30)
            if let key { request.setValue(key, forHTTPHeaderField: "Idempotency-Key") }
            return request
        }
        let (data, response): (Data, HTTPURLResponse)
        if key != nil {
            let endpoint = await executor.configuredPrimaryEndpoint()
            var request = build(endpoint)
            TypefluxCloudRequestHeaders.applyClientInfo(to: &request)
            let (body, rawResponse) = try await executor.session.data(for: request)
            guard let http = rawResponse as? HTTPURLResponse else { throw ChatAPIError.invalidResponse }
            (data, response) = (body, http)
        } else {
            (data, response) = try await executor.execute(apiPath: path, build: build)
        }
        return try ChatRequest.decode(data: data, statusCode: response.statusCode)
    }
}

private enum ImageSubmissionError: Error {
    case unconfirmed
}

extension AskDeviceBuiltinHost {
    func availableDefinitions() async -> [AskToolDefinition] {
        guard let catalog = try? await images.catalog(token: token()) else { return definitions() }
        return definitions() + catalog.definitions
    }

    func readImageJob(id: String, token: String) async throws -> AskCloudImageJob {
        let job = try await images.job(id: id, token: token)
        guard let expected = UUID(uuidString: id), UUID(uuidString: job.id) == expected,
              ["queued", "submitting", "processing", "unknown_outcome", "succeeded", "failed"].contains(job.state),
              job.state != "succeeded" || job.output?.generatedImage != nil else {
            throw ChatAPIError.invalidResponse
        }
        return job
    }

    func executeImage(_ input: AskBuiltinToolInput) async -> AskBuiltinToolOutput {
        struct Arguments: Decodable {
            var prompt: String
            var model: String?
            var aspectRatio: String?
            var resolution: String?
            var imageRefs: [String]?
        }
        var submitted: AskCloudImageJob?
        do {
            let args = try AskCoding.decoder().decode(Arguments.self, from: Data(input.call.function.arguments.utf8))
            var refs: [String] = []
            for ref in args.imageRefs ?? [] {
                var dataURL: String?
                for message in input.conversation.messages where message.role == "user" {
                    if message.id == ref { dataURL = message.image }
                    if let attachment = message.attachments?.first(where: { $0.id == ref && $0.kind == .image }) { dataURL = attachment.image }
                }
                if let dataURL { refs.append(try await images.upload(dataURL: dataURL, token: token())) }
                else { refs.append(ref) }
            }
            try Task.checkCancellation()
            let key = "device-image:" + AskToolPolicy.digest([input.conversation.id, input.conversation.run?.id ?? "", input.call.id].joined(separator: ":"))
            let request = AskCloudImageRequest(operation: input.call.function.name == "image_edit" ? "edit" : "generate",
                prompt: args.prompt, model: args.model, aspectRatio: args.aspectRatio, resolution: args.resolution, inputAssetIds: refs)
            let session = try await imageSession()
            try Task.checkCancellation()
            // Once admitted, finish reading this one POST response even when the
            // conversation's structured wait is cancelled.
            let submission = Task {
                try await input.imageWillSubmit?()
                guard try await imageSession() == session else { throw CancellationError() }
                let credential = try await token()
                do {
                    let job = try await images.create(request, key: key, token: credential)
                    guard UUID(uuidString: job.id) != nil else { throw ChatAPIError.invalidResponse }
                    // This response belongs to the account that authorized the POST.
                    // The callback is bound to that engine and rejects deleted calls.
                    try await input.imageSubmitted?(job)
                    return job
                } catch {
                    throw ImageSubmissionError.unconfirmed
                }
            }
            var job = try await submission.value
            submitted = job
            guard try await imageSession() == session else { throw CancellationError() }
            _ = try await token()
            let waitUntil = min(job.deadline.addingTimeInterval(60), Date().addingTimeInterval(30 * 60))
            while true {
                if var output = job.output, job.state == "failed" || output.generatedImage != nil {
                    output.terminalImageJob = job
                    return output
                }
                try Task.checkCancellation()
                // The durable server job owns the generation deadline. A transient
                // polling error never repeats the paid POST or discards the job ID.
                guard Date() < waitUntil else {
                    return .init(text: "Image job \(job.id) is still awaiting confirmation. Do not generate again automatically.", isError: true)
                }
                try await imagePollWait()
                let credential = try await token()
                do {
                    job = try await readImageJob(id: job.id, token: credential)
                    guard try await imageSession() == session else { throw CancellationError() }
                    _ = try await token()
                    try Task.checkCancellation()
                } catch is CancellationError {
                    throw CancellationError()
                } catch ChatAPIError.unauthorized {
                    throw ChatAPIError.unauthorized
                } catch ChatAPIError.server(let code, let message) where code == "IMAGE_NOT_FOUND" {
                    throw ChatAPIError.server(code: code, message: message)
                } catch {
                    continue
                }
            }
        } catch {
            if let submitted {
                return .init(text: "Stopped waiting for the image result. job_id=\(submitted.id). The cloud job may still finish. Do not automatically submit another image request.", isError: true)
            }
            if error is ImageSubmissionError {
                imageTrackingLog.info("Image submission ended without a valid receipt")
                return .init(text: "Image submission is unconfirmed. The service may have received it. "
                             + "Do not resubmit automatically.", isError: true)
            }
            return .init(text: "Image request stopped before submission. "
                         + "Do not automatically submit another image request.", isError: true)
        }
    }
}
