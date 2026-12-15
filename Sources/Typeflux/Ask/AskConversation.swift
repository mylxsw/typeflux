import Foundation
import TypefluxChat

struct AskToolDefinition: Codable, Equatable, Sendable {
    var name: String
    var description: String
    var parameters: JSONValue
    var mcpServer: String? = nil
}

typealias AskToolCall = ChatToolCall

struct AskGeneratedImage: Codable, Equatable, Sendable {
    var assetId: String
    var url: String

    var safeURL: URL? {
        guard let value = URL(string: url), value.scheme == "https", value.host != nil,
              value.user == nil, value.password == nil else { return nil }
        return value
    }
}

struct AskImageJobReceipt: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable { case unconfirmed, processing, failed, completed }

    let id: String
    let owner: String
    var state: State = .unconfirmed
    /// Only receipts created under automatic tracking have a deadline.
    var automaticUntil: Date?

    func isAutomaticallyTracked(at date: Date) -> Bool {
        state != .completed && state != .failed && (automaticUntil.map { date < $0 } ?? false)
    }
}

enum AskImageSubmission: String, Codable, Sendable {
    case unconfirmed, stopped
}

struct AskImageResultTarget: Codable, Hashable, Sendable {
    let conversationId: String
    let messageId: String
    let callId: String
}

struct AskMessage: Codable, Identifiable, Equatable, Sendable {
    var answerOnly: Bool? = nil
    var id: String
    var role: String
    var text: String
    var selection: String?
    var source: String?
    var image: String?
    var toolCalls: [AskToolCall]?
    var toolCallId: String?
    var isError: Bool?
    var createdAt: Date
    var reasoning: String? = nil
    var reasoningMilliseconds: Int? = nil
    var reasoningEffort: String? = nil
    var references: [AskReference]? = nil
    var runId: String? = nil
    /// Sent into a run that was already working ("jumped the queue").
    var steered: Bool? = nil
    var attachments: [AskAttachment]? = nil
    /// Skills and MCP servers the user chose for this question with a slash command.
    var skills: [AskSkillUse]? = nil
    var skillCatalog: [AskSkillCatalogEntry]? = nil
    var mcpServers: [String]? = nil
    var harness: AskHarnessContract? = nil
    var diagnostic: AskResultDiagnostic? = nil
    var generatedImage: AskGeneratedImage? = nil
    /// Job receipts keyed by tool call on the original assistant message.
    var imageJobs: [String: AskImageJobReceipt]?
    /// Durable evidence of a dispatched request or an explicit stop, keyed by call.
    var imageSubmissions: [String: AskImageSubmission]?

    /// A correctable precondition is diagnostic detail, not a failed user task.
    var isRecoverableToolRefusal: Bool {
        role == "tool" && harness?.version == 1 && harness?.outcome?.safeStatus == .invalid
            && harness?.outcome?.eventDispatched == false
    }

    /// The screenshot or an attached image; such a conversation needs a vision model.
    var hasImage: Bool { image != nil || attachments?.contains { $0.kind == .image } == true }
}

/// Explicit wire policy; absent values preserve legacy bounded execution.
enum AskExecutionMode: String, Codable, Sendable {
    case bounded, continuous
}

struct AskRun: Codable, Equatable, Sendable {
    var agentBinding: AskAgentBinding? = nil
    var contextRetries: Int? = nil
    var contextInputTarget: Int? = nil
    var clientToolApproval: Bool? = nil
    /// A recovery inspection may observe state but cannot dispatch mutations.
    var recoveryCheck: Bool? = nil
    var internalRecovery: AskInternalRecovery? = nil
    var cloudTools: [AskToolDefinition]? = nil

    func permitsRecoveryTool(_ call: AskToolCall) -> Bool {
        internalRecovery == nil ? AskRecoveryObservation.permits(call) : AskInternalRecovery.permits(call)
    }

    func approvalTool(for call: AskToolCall) -> AskToolDefinition? {
        guard clientToolApproval == true else { return nil }
        if internalRecovery != nil, call.function.name == AskInternalRecovery.toolName { return AskInternalRecovery.tool }
        return cloudTools?.first { $0.name == call.function.name }
    }

    var id: String
    var deviceId: String
    var status: String
    var error: String?
    var errorCode: String? = nil

    var failureLocalizationKey: String? {
        switch errorCode {
        case AskAgentBinding.errorCode: return "ask.implementationUnavailable"
        case "MODEL_OUTPUT_LIMIT": return "ask.failure.outputLimit"
        case "MODEL_TIMEOUT": return "ask.failure.timeout"
        case "MODEL_STREAM_INTERRUPTED": return "ask.failure.interrupted"
        case "MODEL_EMPTY_RESPONSE": return "ask.failure.empty"
        case "MODEL_REQUEST_FAILED": return "ask.failure.request"
        default:
            if error == "The answer reached the output limit and was cut off; retry or ask to continue" {
                return "ask.failure.outputLimit"
            }
            return nil
        }
    }
    var steps: Int
    /// Maximum model replies pinned when this run started; nil for older runs.
    var maxSteps: Int? = nil
    var executionMode: AskExecutionMode? = nil
    var reachedStepLimit: Bool {
        if executionMode == .continuous, recoveryCheck != true { return false }
        return steps >= (maxSteps ?? AskLocalEngine.maxSteps) + (extraSteps ?? 0)
    }

    var updatedAt: Date
    var tools: [AskToolDefinition]
    var pending: [AskToolCall]
    var assistantId: String? = nil
    var reasoning: String? = nil
    var reasoningMilliseconds: Int? = nil
    var previewTools: [AskToolCall]? = nil
    var preview: String? = nil
    var modelRef: String? = nil
    var inference: AskInference? = nil

    var reasoningEffort: String? = nil
    /// The model's latest update_plan list.
    var plan: [AskPlanItem]? = nil
    var taskProgress: AskTaskProgress? = nil
    var taskResolution: AskTaskResolution? = nil
    /// Extra steps granted after messages were sent into the running run.
    var extraSteps: Int? = nil

    var budgetEnabled: Bool? = nil
    var budgetRootId: String? = nil
    var budgetDeadline: Date? = nil
    var budgetLimits: AskBudgetResources? = nil
    var budget: AskBudgetSummary? = nil
    var stopReason: String? = nil
    var recovery: AskRunRecovery?
    /// When the server paused the run because the account ran out of credits.
    var creditsPausedAt: Date? = nil

    var isActive: Bool { !["completed", "failed", "cancelled"].contains(status) }
    /// Waits for credits at a known checkpoint: nothing ran, nothing is ambiguous,
    /// and only `resume` continues it.
    var isPausedForCredits: Bool { status == Self.pausedCreditsStatus }
    var needsRecoveryInspection: Bool {
        recovery?.blocksExecution == true
            || !["running", "waiting_tool", "waiting_inference", Self.pausedCreditsStatus,
                 "completed", "failed", "cancelled"].contains(status)
    }

    static let pausedCreditsStatus = "paused_credits"
}

struct AskPlanItem: Codable, Equatable, Sendable, Hashable {
    var step: String
    var status: String
}

struct AskConversation: Codable, Identifiable, Equatable, Sendable {
    var auxiliaryModelRef: String? = nil
    var titleRevision: Int64? = nil
    var titlePolicy: AskTitlePolicy? = nil
    var titleSource: String? = nil
    var titleGeneration: AskTitleGeneration? = nil
    /// Optional, inert contract metadata. Legacy snapshots have no envelope.
    var harness: AskHarnessContract? = nil
    @AskConversationID var id: String
    var title: String
    var revision: Int64
    var updatedAt: Date
    var messages: [AskMessage]
    var run: AskRun?
    var summary: String?
    var summaryThrough: Int?
    var modelRef: String? = nil
    var usage: AskConversationUsage? = nil
    var contextUsage: AskContextUsage? = nil
    /// Memory pinned by the server when the conversation started.
    var memory: AskMemory? = nil
    /// The latest question asked without the pinned memory; the snapshot stays.
    var memoryOff: Bool?
    /// "chat" or "work", fixed by the opening message; nil before kinds existed.
    /// Read it through `resolvedKind`.
    var kind: String? = nil
    /// Set when this copy was read from another device's synchronized history:
    /// only that device may continue the conversation.
    var hostDeviceId: String? = nil
    var hostDeviceName: String? = nil
}

typealias AskConversationSummary = ChatConversationSummary

struct AskSendRequest: Codable, Equatable, Sendable {
    var answerOnly: Bool? = nil
    /// Host-created identity; distinguishes a new offline conversation from a
    /// missing local execution snapshot of an existing synchronized conversation.
    var deviceCreate: Bool? = nil
    var auxiliaryModelRef: String? = nil
    var maxSteps: Int? = nil
    var executionMode: AskExecutionMode? = nil
    var titlePolicy: AskTitlePolicy? = nil
    var clientToolApproval: Bool? = nil
    var recoveryCheck: Bool? = nil
    var imageResults: Bool? = true
    var id: String
    var deviceId: String
    var text: String
    var selection: String?
    var source: String?
    var image: String?
    var tools: [AskToolDefinition]
    var modelRef: String? = nil
    var reasoningEffort: String? = nil
    var references: [AskReference]? = nil
    var attachments: [AskAttachment]? = nil
    var skills: [AskSkillUse]? = nil
    var skillCatalog: [AskSkillCatalogEntry]? = nil
    var mcpServers: [String]? = nil
    var memory: AskMemory? = nil
    /// A follow-up asked without the conversation's pinned memory; omitted otherwise.
    var memoryOff: Bool?
    /// Device context for the server's environment prompt (IANA zone, BCP 47 locale).
    var timeZone: String? = TimeZone.current.identifier
    var locale: String? = Locale.current.identifier(.bcp47)
    /// Creates a temporary conversation: kept out of every history list and
    /// deleted when it ends or expires. Only the opening message sets it.
    var temporary: Bool? = nil
    /// The conversation's kind ("chat" or "work"). Only the opening message sets it.
    var kind: String? = nil
}

/// A skill the user chose for one question, with the instructions it carries,
/// so the model follows it without first having to load it.
struct AskSkillUse: Codable, Equatable, Sendable {
    var name: String
    var instructions: String
}

extension AskSendRequest {
    var sendsImage: Bool { image != nil || attachments?.contains { $0.kind == .image } == true }
}

/// Replaces the latest assistant reply with a fresh run on the same question.
/// The model and tools are optional: the server falls back to the conversation's
/// current model and the previous run's toolset.
struct AskRegenerateRequest: Codable, Equatable, Sendable {
    var maxSteps: Int? = nil
    var executionMode: AskExecutionMode? = nil
    var clientToolApproval: Bool? = nil
    var messageId: String
    var deviceId: String
    var modelRef: String? = nil
    var tools: [AskToolDefinition]? = nil
}

/// Hands a message to the active run; the model reads it at its next step boundary.
struct AskSteerRequest: Codable, Equatable, Sendable {
    var runId: String
    var deviceId: String
    var id: String
    var text: String
    var selection: String?
    var source: String?
    var image: String?
    var references: [AskReference]? = nil
    var attachments: [AskAttachment]? = nil
    var skills: [AskSkillUse]? = nil
    var skillCatalog: [AskSkillCatalogEntry]? = nil
    var mcpServers: [String]? = nil

    init(runId: String, message: AskSendRequest) {
        self.runId = runId; deviceId = message.deviceId; id = message.id; text = message.text
        selection = message.selection; source = message.source; image = message.image; references = message.references
        attachments = message.attachments; skills = message.skills; mcpServers = message.mcpServers
        skillCatalog = message.skillCatalog
    }
}

struct AskToolResultRequest: Codable, Equatable, Sendable {
    var approveExecution: Bool? = nil
    var runId: String
    var deviceId: String
    var toolCallId: String
    var content: String
    var isError: Bool
    var image: String? = nil
    /// Raw result metadata, independent of the conservative legacy projection.
    var harness: AskHarnessContract? = nil
}

struct AskDraft: Codable, Equatable, Sendable {
    var answerOnly: Bool? = nil
    var reasoningEffort: String? = nil
    var text = ""
    var includeScreenshot = true
    var screenshot: String?
    var selection: String?
    var source: String?
    /// Bundle identifier of `source`'s app; nil for drafts saved before it existed.
    var sourceBundleID: String? = nil
    /// The user excluded source metadata from this question. Keep the local
    /// identity for inspection and re-enabling; older drafts inherit inclusion.
    var sourceOff: Bool? = nil
    var capturedAt: Date?
    var modelRef: String? = nil

    var references: [AskReference]? = nil
    /// `nil` means memory has not been resolved for this draft; an empty value
    /// means it is unavailable or the user removed it.
    var memory: AskMemory? = nil
    /// The user switched memory off for this question. The captured memory is
    /// kept so the chip can switch it back on; nil in drafts saved before this.
    /// In a follow-up nil inherits the conversation's latest choice, and false
    /// switches pinned memory back on.
    var memoryOff: Bool? = nil
    /// The user switched the selected text off for this question. Like memory it
    /// is kept, so the chip can switch it back on; nil in drafts saved before this.
    var selectionOff: Bool? = nil
    /// Files, images and folders the user added; nil when there are none.
    var attachments: [AskAttachment]? = nil
    /// Nil offers all enabled skills; an empty array offers none. Nonempty names
    /// restrict the next message's catalog without loading full instructions.
    var skills: [String]? = nil
    var mcpServers: [String]? = nil
    /// Where a new conversation is kept: true on this Mac, false in Typeflux Cloud,
    /// nil for the default from settings. Ignored once the conversation exists.
    var storesLocally: Bool? = nil
    /// Starts a temporary conversation that never enters history or memory;
    /// nil or false for an ordinary one. Ignored once the conversation exists.
    var temporary: Bool? = nil
    /// Chat or work for a new conversation; nil follows the last choice.
    /// Ignored once the conversation exists.
    var kind: String? = nil

    private enum CodingKeys: String, CodingKey {
        case answerOnly, text, includeScreenshot, screenshot, selection, source, sourceOff, capturedAt, modelRef
        case references, memory, memoryOff, selectionOff, attachments, skills, mcpServers,
             storesLocally,
             temporary, kind
        // convertFromSnakeCase maps source_bundle_id to sourceBundleId.
        case sourceBundleID = "sourceBundleId"
    }

    /// The selection that rides with the question: nil once switched off.
    var sentSelection: String? { selectionOff == true ? nil : selection }

    /// Source metadata is independent of selected text, screenshots and memory.
    var sentSource: String? { sourceOff == true ? nil : source }

    /// Whitespace alone does not count as typed content; preserve the editor's original text.
    var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Attachments alone are a question too: "what is in this file" is implied.
    var canSend: Bool {
        hasText ||
            (references ?? []).contains { !$0.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ||
            !(attachments ?? []).isEmpty
    }

    /// A conversation opened with attachments only is named after the first one.
    var title: String {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty ? attachments?.first?.name ?? typed : typed
    }

    /// A screenshot or an attached image rides with the question.
    var sendsImage: Bool { (includeScreenshot && screenshot != nil) || attachedImageCount > 0 }

    var referencesWithinLimit: Bool {
        let items = references ?? []
        return items.count <= 32 && items.reduce(0) { $0 + $1.text.utf8.count + $1.question.utf8.count } <= 64000
    }

    func request(deviceId: String, tools: [AskToolDefinition], id: String = UUID().uuidString) -> AskSendRequest {
        let sentAttachments = attachments?.map { item -> AskAttachment in
            var copy = item
            copy.localSourcePath = nil
            copy.screenshot = nil
            return copy
        }
        return AskSendRequest(
            answerOnly: answerOnly,
            id: id, deviceId: deviceId, text: text.trimmingCharacters(in: .whitespacesAndNewlines),
            selection: sentSelection, source: sentSource,
            image: includeScreenshot ? screenshot : nil, tools: tools, modelRef: modelRef, references: references,
            attachments: sentAttachments, mcpServers: mcpServers
        )
    }

    /// A card supplies the question itself. Keep deliberate image attachments and model/storage choices.
    func askingAboutWord(_ prompt: String) -> Self {
        var card = Self(answerOnly: true, text: prompt, includeScreenshot: false, modelRef: modelRef)
        card.attachments = attachments?.filter { $0.kind == .image }
        card.memoryOff = true
        card.skills = []
        card.storesLocally = storesLocally
        card.temporary = temporary
        card.kind = kind
        card.reasoningEffort = reasoningEffort
        return card
    }

    static var followUp: AskDraft { AskDraft(includeScreenshot: false) }
}

typealias AskCoding = ChatCoding
typealias AskConversationID = ChatConversationID

extension AskConversation {
    func hasAutomaticImageWait(owner: String, at date: Date) -> Bool {
        messages.contains { message in
            message.imageJobs?.values.contains { $0.owner == owner && $0.isAutomaticallyTracked(at: date) } == true
        }
    }
}
