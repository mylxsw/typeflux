import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct AskWorkflowDescriptionHintTests {
    private typealias UI = SettingsBehaviorTestSupport

    @Test func `file examples and action placeholders survive in every language`() {
        let previous = AppLocalization.shared.language
        defer { AppLocalization.shared.setLanguage(previous) }
        for language in [AppLanguage.english, .simplifiedChinese, .traditionalChinese, .japanese, .korean] {
            AppLocalization.shared.setLanguage(language)
            let hint = AskWorkflowFilesCard.hint
            for snippet in ["import helper", "require('./helper')", "source ./lib.sh",
                            L("ask.workflow.editor.files.entry"), L("ask.workflow.editor.files.hintDirectory")] {
                #expect(hint.contains(snippet))
            }
            #expect(AskWorkflowOutputForm.actionHint(.onSuccess).hasSuffix("{output}"))
            #expect(AskWorkflowOutputForm.actionHint(.onFailure).hasSuffix("{error}"))
        }
    }

    private struct InteractionTimeout: Error {
        var reason: String
    }
}
