import Foundation
import Testing
@testable import Typeflux

@Suite("Image edit keyword", .exclusiveUIState)
@MainActor
struct AskImageEditPluginTests {
    private func request(_ keyword: AskKeyword) -> AskPluginRequest {
        AskPluginRequest(text: "", origin: .argument, keyword: keyword, options: keyword.options,
                         interfaceLanguage: .english)
    }

    private let edit = AskImageEditPlugin.keywords[0]
    private let stitch = AskImageEditPlugin.keywords[2]

    @Test func `keywords and registration`() {
        #expect(AskImageEditPlugin.keywords.map(\.keyword) == ["bj", "编辑图片", "pj", "拼图", "pt", "拼接"])
        #expect(AskPluginRegistry.pluginIDs.contains(AskImageEditPlugin.id))
        let defaults = AskPluginRegistry.defaultKeywords.filter { $0.pluginID == AskImageEditPlugin.id }
        #expect(defaults.map(\.allKeywords) == [["bj", "编辑图片"], ["pj", "拼图", "pt", "拼接"]])
        let plugin = AskImageEditPlugin(latestClipboardImage: { nil })
        #expect(plugin.runsWithoutInput && !plugin.usesSelectionInput && plugin.entersOnReturn)
        #expect(plugin.title == L("imageEdit.title"))
        #expect(plugin.inputChipTitle(for: edit) == L("imageEdit.edit"))
        #expect(plugin.inputChipTitle(for: stitch) == L("imageEdit.stitch"))
        #expect(plugin.placeholder(selectionLines: nil) == L("imageEdit.placeholder"))
        #expect(plugin.chipDetail(for: edit, language: .english) == nil)
        #expect(AskLauncherFeatureIcons.name(for: edit) == "screenshot")
    }

    @Test func `stitching is listed as its own action`() {
        #expect(AppLocalization.shared.string("imageEdit.stitch", in: .simplifiedChinese) == "拼接图片")
        #expect(AppLocalization.shared.string("imageEdit.title", in: .simplifiedChinese) == "编辑图片")
        let plugin = AskImageEditPlugin(latestClipboardImage: { nil })
        for keyword in AskImageEditPlugin.keywords {
            let expected = AskImageEditPlugin.stitches(keyword.options) ? L("imageEdit.stitch") : L("imageEdit.title")
            #expect(plugin.title(for: keyword) == expected)
            #expect(AskConversationModel.chipTitle(plugin: plugin, keyword: keyword, language: .english) == expected)
        }
    }

    @Test func `return opens the newest copied image or says there is none`() async {
        let image = URL(fileURLWithPath: "/tmp/copied.png")
        let plan = await AskImageEditPlugin(latestClipboardImage: { image }).plan(request(edit))
        #expect(plan.mode == .onSubmit)
        #expect(plan.meta.isEmpty)
        #expect(plan.action(for: .enter)?.kind == .openImages(stitch: false))

        let empty = await AskImageEditPlugin(latestClipboardImage: { nil }).plan(request(edit))
        #expect(empty.meta == [AskPluginMeta(text: L("imageEdit.noImage"), emphasized: true)])
        #expect(empty.action(for: .enter) == nil)
    }

    @Test func `one return opens the stitch panel`() async throws {
        let model = try AskTestFixture().model
        var opened: [Bool] = []
        model.onOpenImages = { opened.append($0) }
        #expect(model.launcherOpensOnSelection(stitch) && !model.launcherOpensOnSelection(edit))
        #expect(model.enterSelectedLauncherKeyword(stitch, run: false) == .close)
        for _ in 0 ..< 50 where opened.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(opened == [true])
    }

    @Test func `the stitch keyword always opens the panel`() async throws {
        let plugin = AskImageEditPlugin(latestClipboardImage: { nil })
        let plan = await plugin.plan(request(stitch))
        #expect(plan.title == L("imageEdit.stitch"))
        #expect(plan.action(for: .enter)?.kind == .openImages(stitch: true))
        #expect(plugin.nextOptions(after: plan, request: request(stitch), step: 0) == nil)
        await #expect(throws: CancellationError.self) {
            _ = try await plugin.run(request(stitch), plan: plan) { _ in }
        }
    }
}
