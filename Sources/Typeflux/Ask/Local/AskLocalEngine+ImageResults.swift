import Foundation

extension AskLocalEngine {
    func recordImageSubmission(_ id: String, target: AskImageResultTarget) throws {
        guard let owner = (builtinTools as? AskDeviceBuiltinHost)?.imageOwner,
              var record = records[target.conversationId],
              let index = record.imageCallIndex(target) else { return }
        guard record.conversation.messages[index].imageJobs?[target.callId] == nil else { return }
        var jobs = record.conversation.messages[index].imageJobs ?? [:]
        jobs[target.callId] = .init(id: id, owner: owner)
        record.conversation.messages[index].imageJobs = jobs
        record.conversation.revision += 1
        do { try persist(record) } catch {
            // Preserve the paid receipt in memory until another snapshot can be written.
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
        guard imageResultReads.insert(target).inserted else { return original.conversation }
        defer { imageResultReads.remove(target) }

        let job = try await host.readImageJob(id: receipt.id, token: token)
        try Task.checkCancellation()
        guard var latest = records[target.conversationId], let current = latest.imageReceipt(target),
              current.id == receipt.id, current.owner == owner else { throw CancellationError() }
        guard latest.canCheckImageResult else { throw AskLocalError.message(L("ask.image.checkFailed")) }
        // A late normal completion may have saved the result during this GET.
        let interruptedRun = latest.conversation.run?.recovery?.blocksExecution == true
            && latest.conversation.run?.pending.contains(where: { $0.id == target.callId }) == true
        guard latest.applyImageJob(job, target: target, at: now()) else { return latest.conversation }
        if interruptedRun, latest.conversation.run?.pending.isEmpty == true {
            latest.conversation.run?.status = "cancelled"
            latest.conversation.run?.recovery = nil
        }
        latest.conversation.revision += 1
        try persist(latest)
        return latest.conversation
    }
}

extension AskLocalRecord {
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
