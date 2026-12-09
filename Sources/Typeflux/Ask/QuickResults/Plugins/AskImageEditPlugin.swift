import Foundation

/// Opens images from the launcher: `bj` / `编辑图片` edits the newest copied image, `pj` / `拼图` opens the
/// stitch panel (with the newest copied images to pick from under its "+").
struct AskImageEditPlugin: AskLauncherPlugin {
    static let id = "imageEdit"
    static let actionOption = "action"
    static let stitchAction = "stitch"
    static let keywords = [
        AskKeyword(keyword: "bj", pluginID: id),
        AskKeyword(keyword: "编辑图片", pluginID: id),
        AskKeyword(keyword: "pj", pluginID: id, options: [actionOption: stitchAction]),
        AskKeyword(keyword: "拼图", pluginID: id, options: [actionOption: stitchAction])
    ]

    /// Whether the newest copied image exists; read in the plan, so the launcher can say there is none.
    var latestClipboardImage: @Sendable () -> URL? = {
        ScreenshotImageLoader.recentImages(
            in: TypefluxDataDirectories.data.appendingPathComponent("clipboard-images", isDirectory: true), limit: 1
        ).first
    }

    var id: String { Self.id }
    var title: String { L("imageEdit.title") }
    var symbol: String { "photo.on.rectangle" }
    var defaultKeywords: [AskKeyword] { Self.keywords }
    var runsWithoutInput: Bool { true }
    var usesSelectionInput: Bool { false }
    var entersOnReturn: Bool { true }

    static func stitches(_ options: [String: String]) -> Bool { options[actionOption] == stitchAction }

    func inputChipTitle(for keyword: AskKeyword) -> String {
        L(Self.stitches(keyword.options) ? "imageEdit.stitch" : "imageEdit.edit")
    }

    func placeholder(selectionLines _: Int?) -> String { L("imageEdit.placeholder") }

    func chipDetail(for _: AskKeyword, language _: AppLanguage) -> String? { nil }

    func plan(_ request: AskPluginRequest) async -> AskPluginPlan {
        if Self.stitches(request.options) {
            return AskPluginPlan(mode: .onSubmit, title: L("imageEdit.stitch"), meta: [], actions: [
                AskPluginAction(kind: .openImages(stitch: true), title: L("imageEdit.stitch.open"),
                                symbol: "square.split.1x2", shortcut: .enter)
            ])
        }
        guard latestClipboardImage() != nil else {
            return AskPluginPlan(mode: .onSubmit, title: L("imageEdit.edit"),
                                 meta: [AskPluginMeta(text: L("imageEdit.noImage"), emphasized: true)], actions: [])
        }
        return AskPluginPlan(mode: .onSubmit, title: L("imageEdit.edit"), meta: [], actions: [
            AskPluginAction(kind: .openImages(stitch: false), title: L("imageEdit.edit.open"), symbol: symbol,
                            shortcut: .enter)
        ])
    }

    func run(_: AskPluginRequest, plan _: AskPluginPlan,
             progress _: @escaping AskPluginProgress) async throws -> AskPluginOutput {
        // The launcher carries out the plan's action; there is nothing to run.
        throw CancellationError()
    }

    func nextOptions(after _: AskPluginPlan, request _: AskPluginRequest, step _: Int) -> [String: String]? { nil }
}
