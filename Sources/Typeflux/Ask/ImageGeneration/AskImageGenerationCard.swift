import SwiftUI

/// Generation and image download are different operations; a download retry never creates a job.
enum AskImageCardState: Equatable {
    case hidden, generating, interrupted, submissionUnconfirmed, processing, failed, ready(AskGeneratedImage)

    static func isImageTool(_ name: String) -> Bool { ["image_generate", "image_edit"].contains(name) }

    static func resolve(result: AskMessage?, status: AskActivity.Status, active: Bool, started: Bool,
                        receipt: AskImageJobReceipt? = nil, submission: AskImageSubmission? = nil) -> Self {
        if result?.isError != true, let image = result?.generatedImage,
           AskRemoteImageLoader.eligible(image) != nil { return .ready(image) }
        if let receipt {
            switch receipt.state {
            case .completed, .failed: return .failed
            case .processing: return .processing
            case .unconfirmed:
                return result == nil && active && started && status != .paused ? .generating : .interrupted
            }
        }
        if submission == .stopped { return .interrupted }
        if submission == .unconfirmed, result != nil || !active || status == .paused { return .submissionUnconfirmed }
        if let result { return unresolvedResultState(result, started: started) }
        guard started else { return .hidden }
        if !active || status == .paused { return .interrupted }
        return .generating
    }

    private static func unresolvedResultState(_ result: AskMessage, started: Bool) -> Self {
        let outcome = result.harness?.outcome
        if let outcome,
           outcome.safeStatus == .denied || outcome.safeStatus == .invalid || outcome.eventDispatched == false ||
            (outcome.safeStatus == .cancelled && !started && outcome.eventDispatched != true) { return .hidden }
        return started || result.generatedImage != nil || outcome?.eventDispatched == true ? .failed : .hidden
    }
}

private struct AskEditGeneratedImageKey: EnvironmentKey {
    static let defaultValue: ((AskGeneratedImage) -> Void)? = nil
}
extension EnvironmentValues {
    var askEditGeneratedImage: ((AskGeneratedImage) -> Void)? {
        get { self[AskEditGeneratedImageKey.self] }
        set { self[AskEditGeneratedImageKey.self] = newValue }
    }
}

private struct AskCheckImageResultKey: EnvironmentKey {
    static let defaultValue: (@MainActor (AskImageResultTarget) async throws -> Void)? = nil
}

extension EnvironmentValues {
    var askCheckImageResult: (@MainActor (AskImageResultTarget) async throws -> Void)? {
        get { self[AskCheckImageResultKey.self] }
        set { self[AskCheckImageResultKey.self] = newValue }
    }
}

struct AskImageGenerationCard: View {
    let call: AskToolCall
    let result: AskMessage?
    let status: AskActivity.Status
    let active: Bool
    let startedAt: Date?

    var receipt: AskImageJobReceipt?
    var target: AskImageResultTarget?
    var submission: AskImageSubmission?
    @Environment(\.askCheckImageResult) private var checkResult
    @State private var checking = false
    @State private var checkFailed = false

    private var state: AskImageCardState {
        .resolve(result: result, status: status, active: active, started: startedAt != nil,
                 receipt: receipt, submission: submission)
    }

    private var cardID: String { "ask.image.card." + call.id }

    var body: some View {
        Group {
            switch state {
            case .ready(let image):
                AskRemoteImageView(asset: image).accessibilityIdentifier(cardID)
            case .hidden: EmptyView()
            case .generating:
                let startedAt = startedAt ?? .now
                TimelineView(.periodic(from: startedAt, by: 1)) { timeline in
                    AskImagePlaceholder(title: L("ask.image.creating"),
                        detail: L("ask.image.elapsed", max(0, Int(timeline.date.timeIntervalSince(startedAt)))),
                        hint: L("ask.image.waitHint"), spinning: true)
                }
                .accessibilityIdentifier(cardID)
            case .submissionUnconfirmed:
                AskImagePlaceholder(title: L("ask.image.submissionUnconfirmed"), detail: nil,
                                    hint: L("ask.image.interruptedHint"), spinning: false)
                    .accessibilityIdentifier(cardID)
            case .interrupted, .processing:
                let title = L(state == .processing ? "ask.image.cloudProcessing" : "ask.image.interrupted")
                VStack(alignment: .leading, spacing: 8) {
                    AskImagePlaceholder(title: title, detail: nil,
                                        hint: L("ask.image.interruptedHint"), spinning: false)
                        .accessibilityIdentifier(cardID)
                    if let target, let checkResult {
                        Button(L("ask.image.checkResult")) {
                            guard !checking else { return }
                            checking = true
                            checkFailed = false
                            Task { @MainActor in
                                defer { checking = false }
                                do {
                                    try await checkResult(target)
                                } catch is CancellationError {
                                    return
                                } catch {
                                    checkFailed = true
                                }
                            }
                        }
                        .disabled(checking)
                        .accessibilityIdentifier("ask.image.checkResult." + call.id)
                        if checking { ProgressView().controlSize(.small) }
                        if checkFailed {
                            Text(L("ask.image.checkFailed")).font(.caption).foregroundStyle(StudioTheme.textSecondary)
                        }
                    }
                }
            case .failed:
                AskImagePlaceholder(title: L("ask.image.failed"), detail: nil,
                                    hint: L("ask.image.failedHint"), spinning: false)
                    .accessibilityIdentifier(cardID)
            }
        }
        .frame(maxWidth: 400, alignment: .leading)
        .padding(.bottom, state == .hidden ? 0 : 10)
    }
}

struct AskImagePlaceholder: View {
    let title: String
    let detail: String?
    let hint: String
    let spinning: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18).fill(StudioTheme.textPrimary.opacity(0.045))
            VStack(spacing: 14) {
                if spinning { ProgressView().controlSize(.large) }
                else { Image(systemName: "photo").font(.system(size: 26)).foregroundStyle(StudioTheme.textSecondary) }
                Text(title).font(.system(size: 16, weight: .semibold))
                if let detail { Text(detail).font(.system(size: 13)).monospacedDigit().foregroundStyle(StudioTheme.textSecondary) }
                Text(hint).font(.system(size: 12)).foregroundStyle(StudioTheme.textSecondary)
                    .multilineTextAlignment(.center).padding(.top, 8)
            }
            .padding(24)
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: 400)
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(StudioTheme.textPrimary.opacity(0.09)))
        .accessibilityElement(children: .combine)
    }
}

/// Session-local display evidence recorded only after dispatch authorization succeeds.
struct AskImageExecutionStart {
    let identity: AskExecutionIdentity
    let date: Date
}
