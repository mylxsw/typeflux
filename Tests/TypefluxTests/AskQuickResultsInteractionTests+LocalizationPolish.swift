import AppKit
import Foundation
import Testing
@testable import Typeflux

extension AskQuickResultsInteractionTests {

    private struct SkippingPlugin: AskLauncherPlugin {
        let id = "skipping"
        let title = "Rows"
        let symbol = "list.bullet"
        var defaultKeywords: [AskKeyword] { [.init(keyword: "rows", pluginID: id)] }
        func placeholder(selectionLines: Int?) -> String { "" }
        func chipDetail(for keyword: AskKeyword, language: AppLanguage) -> String? { nil }
        func plan(_ request: AskPluginRequest) async -> AskPluginPlan { .init(mode: .onSubmit, title: title) }
        func run(_ request: AskPluginRequest, plan: AskPluginPlan,
                 progress: @escaping AskPluginProgress) async throws -> AskPluginOutput {
            let items: [AskPluginItem] = (0 ..< 5).map { index in
                let title = String(index)
                let action = AskPluginAction(kind: .copy(title), title: "Copy", symbol: "doc", shortcut: .enter)
                return AskPluginItem(id: title, title: title, valid: index % 2 == 1, actions: [action])
            }
            return AskPluginOutput(body: "", original: "", meta: [], source: "", actions: [], items: items)
        }
        func nextOptions(after plan: AskPluginPlan, request: AskPluginRequest, step: Int) -> [String: String]? { nil }
    }
}
