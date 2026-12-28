import AppKit
import SwiftUI
import Testing
@testable import Typeflux

extension OnboardingSpeechLLMTests {
    @Test func `native provider pages validate credentials and open their menus`(
    ) async throws {
        for language in [AppLanguage.english, .simplifiedChinese] {
            for appearance in [AppearanceMode.light, .dark] {
                try await fixture { settings, session, _, catalog, _ in
                    catalog.ollamaIDs = ["qwen2.5:7b", "llama3.1:8b"]
                    settings.appLanguage = language
                    AppLocalization.shared.setLanguage(language)
                    try await Controls.withWindow(OnboardingView(viewModel: session, appearanceMode: appearance),
                                                  width: 960, height: 664, nativeWindow: true) { window, host in
                        window.appearance = AppAppearance.nsAppearance(for: appearance)
                        session.currentStep = .speech
                        try await Controls.wait {
                            Controls.contains(OnboardingStrings.text("title", table: "OnboardingSpeech"), in: host)
                        }
                        session.currentStep = .llm
                        try await Controls.wait {
                            Controls.contains(OnboardingStrings.text("title", table: "OnboardingLlm"), in: host)
                        }
                        session.llmModel.selectProvider(.remote(.openAI))
                        session.llmModel.apiKey = "fixture"
                        try await Controls.wait { session.llmModel.validationStatus == .valid }
                        catalog.fails = true
                        session.llmModel.selectProvider(.ollama)
                        try await Controls.wait { !session.llmModel.isOllamaRunning }
                        catalog.fails = false
                        try await verifyProviderMenus(session, host: host)
                    }
                }
            }
        }
    }
}
