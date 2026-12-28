import Testing
@testable import Typeflux

extension OnboardingSpeechLLMTests {
    @Test func selectedLocalSpeechModelPersists() async throws {
        try await fixture { settings, session, _, _, _ in
            let model = session.speechModel
            model.selectProvider(.localModel)
            let next = try #require(LocalSTTModel.displayOrder.first { $0 != model.selectedLocalModel })
            model.selectLocalModel(next)
            #expect(settings.localSTTModel == next)
            #expect(model.selectedLocalModel == next)
        }
    }

    @Test func catalogSelectionUpdatesTheRewriteModelAndAllowsManualEntry() async throws {
        try await fixture { _, session, _, catalog, _ in
            session.currentStep = .llm
            let model = session.llmModel
            model.selectProvider(.remote(.openAI))
            model.apiKey = "fixture"
            try await Controls.wait { model.validationStatus == .valid }
            let next = try #require(model.availableModels.first { $0 != model.selectedModel })
            model.selectModel(next)
            #expect(model.selectedModel == next)
            #expect(session.modelLibrary.registry.resolve(session.modelLibrary.rewriteReference)?.1.id == next)

            catalog.ids = []
            model.apiKey = "another-fixture"
            try await Controls.wait { model.validationStatus == .invalid(message: L("models.noModels")) }
            #expect(model.canContinue == true)
            #expect(!model.selectedModel.isEmpty)
            model.selectModel("manually-entered-model")
            #expect(session.modelLibrary.registry.resolve(session.modelLibrary.rewriteReference)?.1.id
                == "manually-entered-model")
        }
    }
}
