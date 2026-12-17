import SwiftUI

/// Only failed AI rows observe account changes. Neither login nor balance refresh sends text.
struct AskTranslationRecoveryView: View {
    let failure: AskTranslationFailure
    let service: AskTranslationService
    let onAction: (AskPluginAction) -> Void
    @ObservedObject var auth = AuthState.shared
    @StateObject private var billing = BillingActionLifetime()
    @State private var awaitingPayment = false
    @State private var openedSettings = false
    @State private var refreshed = false
    @State private var linkFailed = false
    @Environment(\.openURL) private var openURL
    @Environment(\.pinTranslationForRecovery) private var pin

    var body: some View {
        HStack(spacing: 8) {
            switch failure.recovery {
            case let .credits(purchasable, remaining, plans):
                credits(purchasable: purchasable, remaining: remaining, plans: plans)
            case .setup, .signIn:
                if failure.recovery == .setup {
                    button("ask.translation.configureModel") {
                        openedSettings = true
                        perform(.configureTranslationModel)
                    }
                }
                Spacer(minLength: 0)
                if openedSettings {
                    button("ask.plugin.action.retry") { retry() }
                } else if auth.isLoggedIn {
                    if failure.recovery == .setup {
                        button("ask.translation.useCloud") { retry(cloud: true) }
                    } else {
                        button("ask.credits.continue") { retry() }
                    }
                } else {
                    button("ask.submission.signIn") { perform(.signIn) }
                }
            default:
                Text(failure.message).lineLimit(2)
                Spacer(minLength: 0)
                button("ask.translation.stack.configure") { perform(.configureTranslationModel) }
                button("ask.plugin.action.retry") { retry() }
            }
        }
        .disabled(billing.isBusy)
        .onDisappear { billing.cancel() }
        .onChange(of: auth.sessionGeneration) { _ in
            billing.cancel()
            awaitingPayment = false
            refreshed = false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if awaitingPayment {
                refresh()
            }
        }
    }

    @ViewBuilder private func credits(purchasable: Bool?, remaining: Double?, plans: Bool) -> some View {
        let balance = auth.usageCredits
        let ready = refreshed && !plans && (balance?.unlimited == true ||
            (balance?.spendableRemaining ?? 0) > (remaining ?? 0))
        if !ready {
            Text(linkFailed ? L("ask.translation.offline") : failure.message)
        }
        Spacer(minLength: 0)
        if !ready, !awaitingPayment, purchasable ?? auth.subscription.billingEnabled {
            button(plans ? "ask.credits.upgrade" : "ask.translation.buy") { purchase(plans: plans) }
        }
        if !ready, !plans {
            button("common.refresh") { refresh() }
        }
        if ready || plans || remaining == nil {
            button("ask.credits.continue") { retry() }
        }
    }

    private func refresh() {
        guard !billing.isBusy else { return }
        billing.start {
            if case .credits(_, _, true) = failure.recovery {
                auth.invalidateAccountSummary()
                await auth.refreshAccountSummary()
            } else {
                let usage = await auth.refreshUsage()
                guard !Task.isCancelled else { return }
                linkFailed = usage == nil
                if linkFailed { return }
            }
            guard !Task.isCancelled else { return }
            refreshed = true
            awaitingPayment = false
        }
    }

    private func purchase(plans: Bool) {
        linkFailed = false
        billing.start {
            await AccountBillingFlow.open {
                try await auth.requestBillingPageToken(tab: plans ? nil : BillingPlansLink.creditsTab)
            } onLink: { url in
                pin.wrappedValue = true
                awaitingPayment = true
                openURL(url)
            } onFailure: {
                _ in linkFailed = true
            }
        }
    }

    private func button(_ key: String, action: @escaping () -> Void) -> some View {
        Button(L(key), action: action).translationRecoveryStyle()
    }

    private func retry(cloud: Bool = false) {
        var options = ["retryService": service.id]
        if cloud {
            options["useCloud"] = service.id
        }
        perform(.rerun(options))
    }

    private func perform(_ kind: AskPluginAction.Kind) {
        onAction(.init(kind: kind, title: "", symbol: ""))
    }
}

extension EnvironmentValues {
    @Entry var pinTranslationForRecovery: Binding<Bool> = .constant(false)
}

extension View {
    func translationRecoveryStyle() -> some View {
        buttonStyle(.plain).font(.system(size: 12, weight: .semibold))
            .foregroundStyle(StudioTheme.textPrimary)
            .padding(.horizontal, 10).frame(height: 24)
            .background(AskTheme.hoverFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .fixedSize()
    }
}
