import Foundation

extension LLMFeatureContext {
    static var isTranslation: Bool {
        feature == .translation || feature == .wordCard
    }
}

/// Validate the resolved connection, including when translation follows text processing.
enum AskTranslationAccess: Error {
    case missingKey, missingModel

    static func validate(_ config: SettingsStore.TextLLMConfiguration) throws {
        if config.provider == .typefluxCloud {
            return
        }
        guard !config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw missingModel }
        if config.provider == .freeModel {
            return
        }
        guard !config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw missingModel }
        if config.provider != .custom, config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw missingKey
        }
    }

    static func shouldRetry(_ error: Error) -> Bool {
        guard LLMFeatureContext.isTranslation else { return true }
        if error is AskTranslationAccess || error is TypefluxCloudLLMError || error is AskTranslationServiceError {
            return false
        }
        let http = error as NSError
        return !["SSE", "LLM"].contains(http.domain) || !(400 ... 499).contains(http.code)
    }

    static func failure(_ error: Error, interface: AppLanguage) -> AskTranslationFailure? {
        switch error {
        case missingKey:
            return .init(message: L("ask.translation.error.notConfigured"), recovery: .setup)
        case missingModel:
            return .init(message: L("ask.models.unavailable"), recovery: .setup)
        case TypefluxCloudLLMError.notLoggedIn:
            return .init(message: "", recovery: .signIn)
        case let exhausted as CloudCreditsExhaustedError:
            let details = exhausted.details
            let remaining = details.map { max(0, $0.monthlyRemaining) + max(0, $0.addonRemaining) }
            var message = L((remaining ?? 0) > 0 ? "ask.translation.low" : "ask.credits.exhausted.title")
            if let end = details?.periodEnd.flatMap(ISO8601DateFormatter.typefluxBillingDate(from:)) {
                message += " · " + L("ask.translation.reset", end.formatted(.dateTime.month().day()
                    .locale(Locale(identifier: interface.localeIdentifier))))
            }
            return .init(message: message, recovery: .credits(purchasable: details?.purchasable,
                                                              remaining: remaining, plans: false))
        case let billing as TypefluxCloudBillingError:
            let plans = billing.reason == .subscriptionRequired
            return .init(message: plans ? billing.title : L("ask.translation.low"),
                         recovery: .credits(purchasable: nil, remaining: nil, plans: plans))
        case AskTranslationServiceError.quota:
            return .init(message: L("ask.translation.error.quota"), recovery: .configure)
        default:
            let http = error as NSError
            guard ["LLM", "SSE"].contains(http.domain) else { return nil }
            switch http.code {
            case 401: return .init(message: L("ask.translation.error.authentication"), recovery: .configure)
            case 403, 404: return .init(message: L("ask.models.unavailable"), recovery: .configure)
            case 429: return .init(message: L("ask.translation.error.rateLimited"), recovery: .retry)
            default: return nil
            }
        }
    }
}
