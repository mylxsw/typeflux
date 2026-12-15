import Foundation
import os
import TypefluxChat

let imageTrackingLog = Logger(subsystem: "ai.gulu.app.typeflux", category: "AskImageTracking")

struct AskDeferredImageChange: Codable, Equatable, Sendable {
    let target: AskImageResultTarget
    let jobId: String
    let owner: String
    /// An absent job records the end of automatic polling without a terminal result.
    let result: AskCloudImageJob?
}

extension AskLocalEngine {
    struct ImageTracking {
        let id: UUID
        let task: Task<Void, Never>
    }

    func admitImageSubmission(_ target: AskImageResultTarget) throws {
        guard var record = records[target.conversationId], let index = record.imageCallIndex(target),
              record.conversation.run?.id == record.conversation.messages[index].runId,
              record.conversation.run?.status == "running",
              !record.didDispatchImage(target) else {
            throw CancellationError()
        }
        var attempts = record.conversation.messages[index].imageSubmissions ?? [:]
        attempts[target.callId] = .unconfirmed
        record.conversation.messages[index].imageSubmissions = attempts
        record.conversation.revision += 1
        try persist(record)
    }

    func recordImageSubmission(_ job: AskCloudImageJob, target: AskImageResultTarget) throws {
        guard let owner = (builtinTools as? AskDeviceBuiltinHost)?.imageOwner,
              var record = records[target.conversationId],
              let index = record.imageCallIndex(target), record.didDispatchImage(target) else { return }
        guard record.conversation.messages[index].imageJobs?[target.callId] == nil else { return }
        let stopped = record.conversation.messages[index].imageSubmissions?[target.callId] == .stopped
        let deadline = min(job.deadline.addingTimeInterval(60), now().addingTimeInterval(30 * 60))
        var jobs = record.conversation.messages[index].imageJobs ?? [:]
        jobs[target.callId] = .init(id: job.id, owner: owner, automaticUntil: stopped ? nil : deadline)
        record.conversation.messages[index].imageJobs = jobs
        record.conversation.revision += 1
        do { try persist(record) } catch {
            // Keep the paid receipt available to the engine for the next write.
            records[target.conversationId] = record
            throw error
        }
    }

    func resumeImageTracking(conversationID: String? = nil, excluding deleted: Set<String> = []) {
        guard let host = builtinTools as? AskDeviceBuiltinHost, let owner = host.imageOwner else { return }
        let candidates = conversationID.map { records[$0].map { [$0] } ?? [] } ?? Array(records.values)
        for record in candidates where !deleted.contains(record.conversation.id) {
            for target in record.imageTargets {
                guard let receipt = record.imageReceipt(target), receipt.owner == owner,
                      receipt.automaticUntil != nil,
                      record.deferredImageChanges?.contains(where: { $0.target == target }) != true,
                      !isWaitingForImage(target, record: record), imageTracking[target] == nil else { continue }
                let id = UUID()
                let task = Task { [weak self] in
                    guard let self else { return }
                    await self.trackImage(target, id: id, owner: owner, host: host)
                }
                imageTracking[target] = .init(id: id, task: task)
            }
        }
    }

    func cancelImageTracking(conversationID: String? = nil, runID: String? = nil) {
        let targets = Set(imageTracking.keys).union(imageResultReads.keys)
        for target in targets where conversationID == nil || target.conversationId == conversationID {
            if let runID, let record = records[target.conversationId], let index = record.imageCallIndex(target),
               record.conversation.messages[index].runId != runID { continue }
            imageTracking.removeValue(forKey: target)?.task.cancel()
            imageResultReads[target]?.cancel()
        }
    }

    private func trackImage(_ target: AskImageResultTarget, id: UUID, owner: String, host: AskDeviceBuiltinHost) async {
        defer { if imageTracking[target]?.id == id { imageTracking[target] = nil } }
        var delay = 2
        while !Task.isCancelled, let receipt = records[target.conversationId]?.imageReceipt(target),
              receipt.owner == owner, let deadline = receipt.automaticUntil {
            do {
                if now() >= deadline {
                    try? storeImageChange(target, receipt: receipt, result: nil)
                    imageTrackingLog.info("Image tracking ended: confirmation deadline")
                    return
                }
                if try await pollImage(target, receipt: receipt, host: host) { return }
                delay = 2
            } catch AuthError.unauthorized {
                imageTrackingLog.info("Image tracking paused: account unavailable")
                return
            } catch ChatAPIError.server(let code, _) where code == "IMAGE_NOT_FOUND" {
                guard !Task.isCancelled else { return }
                try? storeImageChange(target, receipt: receipt, result: nil)
                imageTrackingLog.info("Image tracking ended: job missing")
                return
            } catch {
                guard !Task.isCancelled else { return }
                imageTrackingLog.info("Image query interrupted: will retry")
                delay = min(delay * 2, 30)
            }
            do { try await host.imageRecoveryWait(.seconds(delay)) } catch { return }
        }
    }

    private func pollImage(_ target: AskImageResultTarget, receipt: AskImageJobReceipt,
                           host: AskDeviceBuiltinHost) async throws -> Bool {
        let token = try await host.token()
        guard let job = try await readImageJob(target, receipt: receipt, host: host, token: token) else { return false }
        try Task.checkCancellation()
        _ = try applyReadImageJob(job, target: target, receipt: receipt)
        return job.output != nil
    }

    private func storeImageChange(_ target: AskImageResultTarget, receipt: AskImageJobReceipt,
                                  result: AskCloudImageJob?) throws {
        guard var record = records[target.conversationId], record.imageReceipt(target) == receipt,
              receipt.state != .completed, receipt.state != .failed else { return }
        var changes = record.deferredImageChanges ?? []
        let change = AskDeferredImageChange(target: target, jobId: receipt.id, owner: receipt.owner, result: result)
        if let index = changes.firstIndex(where: { $0.target == target }) {
            guard changes[index].result == nil, result != nil else { return }
            changes[index] = change
        } else {
            changes.append(change)
        }
        record.deferredImageChanges = changes
        if record.applyDeferredImages(at: now()) { record.conversation.revision += 1 }
        do {
            try persist(record, replacingImageChanges: true)
        } catch {
            records[target.conversationId] = record
            throw error
        }
    }

    func checkImageResult(_ target: AskImageResultTarget, owner: String, token: String) async throws -> AskConversation {
        guard let host = builtinTools as? AskDeviceBuiltinHost, host.imageOwner == owner else {
            throw AskLocalError.message(L("ask.image.checkFailed"))
        }
        let original = try record(target.conversationId)
        guard let receipt = original.imageReceipt(target), receipt.owner == owner else {
            throw AskLocalError.message(L("ask.image.checkFailed"))
        }
        guard receipt.state != .completed, receipt.state != .failed else { return original.conversation }
        guard original.canCheckImageResult, !isWaitingForImage(target, record: original) else {
            throw AskLocalError.message(L("ask.image.checkFailed"))
        }
        guard let job = try await readImageJob(target, receipt: receipt, host: host, token: token) else {
            return original.conversation
        }
        try Task.checkCancellation()
        return try applyReadImageJob(job, target: target, receipt: receipt)
    }

    private func readImageJob(
        _ target: AskImageResultTarget, receipt: AskImageJobReceipt, host: AskDeviceBuiltinHost, token: String
    ) async throws -> AskCloudImageJob? {
        guard imageResultReads[target] == nil else { return nil }
        let read = Task {
            let session = try await host.imageSession()
            _ = try await host.token()
            try Task.checkCancellation()
            let job = try await host.readImageJob(id: receipt.id, token: token)
            guard try await host.imageSession() == session else { throw CancellationError() }
            _ = try await host.token()
            try Task.checkCancellation()
            return job
        }
        imageResultReads[target] = read
        defer { imageResultReads[target] = nil }
        return try await read.value
    }

    func applyReadImageJob(_ job: AskCloudImageJob, target: AskImageResultTarget,
                           receipt: AskImageJobReceipt) throws -> AskConversation {
        guard var latest = records[target.conversationId], let current = latest.imageReceipt(target),
              current.id == receipt.id, current.owner == receipt.owner else { throw CancellationError() }
        if job.output != nil {
            try storeImageChange(target, receipt: current, result: job)
            return records[target.conversationId]?.conversation ?? latest.conversation
        }
        guard latest.canCheckImageResult, latest.applyImageJob(job, target: target, at: now()) else {
            return latest.conversation
        }
        latest.conversation.revision += 1
        try persist(latest)
        return latest.conversation
    }
}

extension AskLocalRecord {
    /// Preserve results while a newer turn is staging its prompt. The journal
    /// lives beside the transcript and has no effect on the foreground revision.
    @discardableResult
    mutating func applyDeferredImages(at date: Date) -> Bool {
        guard canCheckImageResult, let changes = deferredImageChanges else { return false }
        deferredImageChanges = nil
        for change in changes { applyDeferredImage(change, at: date) }
        return true
    }

    private mutating func applyDeferredImage(_ change: AskDeferredImageChange, at date: Date) {
        let target = change.target
        guard let index = imageCallIndex(target), let receipt = imageReceipt(target),
              receipt.owner == change.owner, receipt.id == change.jobId,
              receipt.state != .completed, receipt.state != .failed else { return }
        guard let result = change.result else {
            conversation.messages[index].imageJobs?[target.callId]?.automaticUntil = nil
            conversation.messages[index].imageJobs?[target.callId]?.state = .unconfirmed
            return
        }
        let interruptedRun = conversation.run?.recovery?.blocksExecution == true
            && conversation.messages[index].runId == conversation.run?.id
            && conversation.run?.pending.contains(where: { $0.id == target.callId }) == true
        if applyImageJob(result, target: target, at: date), interruptedRun, conversation.run?.pending.isEmpty == true {
            conversation.run?.status = "cancelled"
            conversation.run?.recovery = nil
        }
    }

    var imageTargets: [AskImageResultTarget] {
        conversation.messages.flatMap { message in
            (message.imageJobs ?? [:]).keys.map {
                .init(conversationId: conversation.id, messageId: message.id, callId: $0)
            }
        }
    }

    func didDispatchImage(_ target: AskImageResultTarget) -> Bool {
        guard let index = imageCallIndex(target) else { return false }
        let message = conversation.messages[index]
        return message.imageJobs?[target.callId] != nil || message.imageSubmissions?[target.callId] != nil
    }

    mutating func stopImageWaits(runID: String) -> Bool {
        var changed = false
        for index in conversation.messages.indices where conversation.messages[index].runId == runID {
            let message = conversation.messages[index]
            for call in message.toolCalls ?? [] where AskImageCardState.isImageTool(call.function.name) {
                let receipt = message.imageJobs?[call.id]
                guard receipt != nil || message.imageSubmissions?[call.id] == .unconfirmed,
                      receipt?.state != .completed, receipt?.state != .failed,
                      message.imageSubmissions?[call.id] != .stopped else { continue }
                var attempts = conversation.messages[index].imageSubmissions ?? [:]
                attempts[call.id] = .stopped
                conversation.messages[index].imageSubmissions = attempts
                conversation.messages[index].imageJobs?[call.id]?.automaticUntil = nil
                changed = true
            }
        }
        if changed { imageTrackingLog.info("Image waiting stopped by user") }
        return changed
    }

    var canCheckImageResult: Bool {
        conversation.run?.isActive != true || conversation.run?.recovery?.blocksExecution == true
    }

    /// Receipt checkpoints can arrive after Stop, during a newer turn's adapter call.
    /// Only newly added receipts may be rebased onto that turn's staged work.
    mutating func mergeImageSubmissions(from latest: Self, since baseline: Self?) -> Bool {
        guard let baseline, baseline.conversation.revision == conversation.revision,
              baseline.conversation.messages.count == latest.conversation.messages.count else { return false }
        var normalized = latest
        var jobsByMessage: [String: [String: AskImageJobReceipt]] = [:]
        var added = 0
        for (index, old) in baseline.conversation.messages.enumerated() {
            let current = latest.conversation.messages[index]
            guard old.id == current.id else { return false }
            guard old.imageJobs != current.imageJobs else { continue }
            let before = old.imageJobs ?? [:], after = current.imageJobs ?? [:]
            guard before.allSatisfy({ after[$0.key] == $0.value }), after.count > before.count else { return false }
            added += after.count - before.count
            normalized.conversation.messages[index].imageJobs = old.imageJobs
            jobsByMessage[old.id] = after
        }
        normalized.conversation.revision -= Int64(added)
        guard added > 0, normalized.conversation == baseline.conversation else { return false }
        for index in conversation.messages.indices {
            if let jobs = jobsByMessage[conversation.messages[index].id] {
                conversation.messages[index].imageJobs = jobs
            }
        }
        conversation.revision = latest.conversation.revision
        return true
    }

    func imageCallIndex(_ target: AskImageResultTarget) -> Int? {
        guard conversation.id == target.conversationId else { return nil }
        return conversation.messages.firstIndex {
            $0.id == target.messageId && $0.role == "assistant" && $0.runId != nil
                && $0.toolCalls?.contains {
                    $0.id == target.callId && AskImageCardState.isImageTool($0.function.name)
                } == true
        }
    }

    func imageReceipt(_ target: AskImageResultTarget) -> AskImageJobReceipt? {
        guard let index = imageCallIndex(target) else { return nil }
        return conversation.messages[index].imageJobs?[target.callId]
    }

    /// Apply to the same call even when Stop or a newer run has replaced the original wait.
    mutating func applyImageJob(_ job: AskCloudImageJob, target: AskImageResultTarget, at date: Date) -> Bool {
        guard let index = imageCallIndex(target), let runId = conversation.messages[index].runId,
              let receipt = conversation.messages[index].imageJobs?[target.callId],
              UUID(uuidString: receipt.id) == UUID(uuidString: job.id),
              receipt.state != .completed, receipt.state != .failed else { return false }
        let output = job.output
        let state: AskImageJobReceipt.State = if let output {
            output.isError ? .failed : .completed
        } else {
            job.state == "unknown_outcome" ? .unconfirmed : .processing
        }
        guard state != receipt.state else { return false }
        conversation.messages[index].imageJobs?[target.callId]?.state = state
        if let output {
            conversation.messages[index].imageJobs?[target.callId]?.automaticUntil = nil
            if let resultIndex = conversation.messages.indices.first(where: {
                let message = conversation.messages[$0]
                return $0 > index && message.role == "tool" && message.runId == runId
                    && message.toolCallId == target.callId
            }) {
                conversation.messages[resultIndex].text = output.text
                conversation.messages[resultIndex].isError = output.isError
                conversation.messages[resultIndex].generatedImage = output.generatedImage
                conversation.messages[resultIndex].harness = nil
                conversation.messages[resultIndex].diagnostic = nil
            } else {
                conversation.messages.insert(.init(id: UUID().uuidString, role: "tool", text: output.text,
                    toolCallId: target.callId, isError: output.isError, createdAt: date, runId: runId,
                    generatedImage: output.generatedImage), at: index + 1)
            }
            if conversation.run?.id == runId {
                conversation.run?.pending.removeAll { $0.id == target.callId }
            }
            backfillImageUsage()
        }
        return true
    }

    /// Old built-ins wrote a fixed tool-result envelope and a local model invocation.
    /// The invocation ties the original assistant message to this engine's account
    /// directory. Imported transcripts and generic device results lack this evidence.
    mutating func backfillImageReceipts(owner: String) -> Bool {
        let invocations = localUsage?.invocations ?? []
        let localMessages = Set(invocations.compactMap { invocation -> String? in
            guard invocation.usage.purpose == "answer", let id = invocation.usage.messageId else { return nil }
            return invocation.usage.runId + "/" + id
        })
        var changed = false
        for (resultIndex, result) in conversation.messages.enumerated() where result.role == "tool"
            && result.isError == true && result.harness == nil
            && result.diagnostic == nil && result.generatedImage == nil {
            guard let runId = result.runId, let callId = result.toolCallId,
                  let jobId = Self.legacyInterruptedImageID(result.text),
                  let index = conversation.messages.firstIndex(where: {
                      $0.role == "assistant" && $0.runId == runId
                          && localMessages.contains(runId + "/" + $0.id)
                          && $0.toolCalls?.contains {
                              $0.id == callId && AskImageCardState.isImageTool($0.function.name)
                          } == true
                  }),
                  index < resultIndex, conversation.messages[index].createdAt <= result.createdAt,
                  conversation.messages[index].imageJobs?[callId] == nil else { continue }
            var jobs = conversation.messages[index].imageJobs ?? [:]
            jobs[callId] = AskImageJobReceipt(id: jobId, owner: owner)
            conversation.messages[index].imageJobs = jobs
            changed = true
        }
        return changed
    }

    private static func legacyInterruptedImageID(_ text: String) -> String? {
        // Accept only the built-in's fixed cancellation and polling deadline envelopes.
        let envelopes = [
            ("Image request did not complete: \(CancellationError().localizedDescription). job_id=",
             ". The cloud job may still finish. Do not automatically submit another image request."),
            ("Image job ", " is still awaiting confirmation. Do not generate again automatically.")
        ]
        for (prefix, suffix) in envelopes where text.hasPrefix(prefix) && text.hasSuffix(suffix) {
            let id = String(text.dropFirst(prefix.count).dropLast(suffix.count))
            if UUID(uuidString: id) != nil { return id }
        }
        return nil
    }
}
