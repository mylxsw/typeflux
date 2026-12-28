import AppKit
import SwiftUI
import Testing
@testable import Typeflux

/// Pure logic behind the shared components in `UI/Components`.
@Suite("Shared component logic")
struct TFComponentLogicTests {
    @Test func keyboardSelectionWrapsAndRecovers() {
        #expect(TFSelectionStep.value(after: "b", in: ["a", "b", "c"], forward: true) == "c")
        #expect(TFSelectionStep.value(after: "c", in: ["a", "b", "c"], forward: true) == "a")
        #expect(TFSelectionStep.value(after: "a", in: ["a", "b", "c"], forward: false) == "c")
        #expect(TFSelectionStep.value(after: "x", in: ["a", "b"], forward: true) == "a")
        #expect(TFSelectionStep.value(after: "x", in: [String](), forward: true) == nil)
        #expect(TFMenuHighlight.move(nil, in: [1, 2, 3], down: true) == 1)
        #expect(TFMenuHighlight.move(nil, in: [1, 2, 3], down: false) == 3)
        #expect(TFMenuHighlight.move(3, in: [1, 2, 3], down: true) == 1)
        #expect(TFMenuHighlight.move(1, in: [1, 2, 3], down: false) == 3)
        #expect(TFMenuHighlight.move(9, in: [1, 2], down: true) == 1)
        #expect(TFMenuHighlight.move(1, in: [Int](), down: true) == nil)
    }

    @Test func searchMatchingIgnoresCaseWidthDiacriticsAndPadding() {
        #expect(TFSearchMatcher.matches("", "anything"))
        #expect(TFSearchMatcher.matches("   ", ["x"]))
        #expect(TFSearchMatcher.matches("CLOUD", "Typeflux Cloud"))
        #expect(TFSearchMatcher.matches(" asr ", "Alibaba", "Realtime ASR"))
        #expect(TFSearchMatcher.matches("cafe", "Café"))
        #expect(TFSearchMatcher.matches("abc", "ＡＢＣ"))
        #expect(TFSearchMatcher.matches("翻译", ["中文翻译"]))
        #expect(!TFSearchMatcher.matches("zzz", "Typeflux", "Cloud"))
        #expect(TFSearchMatcher.normalized("  hi\n") == "hi")
    }

    @Test func highlightingMarksTheFirstMatch() throws {
        let text = "Typeflux Cloud"
        let range = try #require(TFSearchMatcher.highlightRange(in: text, query: "cloud"))
        #expect(text[range] == "Cloud")
        #expect(TFSearchMatcher.highlightRange(in: text, query: " ") == nil)
        #expect(TFSearchMatcher.highlightRange(in: text, query: "zzz") == nil)
        let highlighted = TFSearchMatcher.highlighted(text, query: "cloud")
        let runs = highlighted.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }
        #expect(runs.count == 1)
        #expect(String(highlighted[try #require(runs.first).range].characters) == "Cloud")
        #expect(TFSearchMatcher.highlighted(text, query: "").runs.allSatisfy { $0.foregroundColor == nil })
    }

    @Test func escapeClearsBeforeLeavingTheField() {
        #expect(TFSearchEscapeAction.resolve(text: "query") == .clear)
        #expect(TFSearchEscapeAction.resolve(text: "") == .resignFocus)
    }

    @Test func richSectionsFilterAndDropEmptyGroups() {
        let sections = [
            TFRichSection("A", options: [TFRichOption(1, "Cloud", subtitle: "Default"), TFRichOption(2, "Local")]),
            TFRichSection("B", options: [TFRichOption(3, "GPT", trailing: "Set up")])
        ]
        #expect(TFRichSection.filter(sections, query: "").map(\.options.count) == [2, 1])
        #expect(TFRichSection.filter(sections, query: "default").map { $0.options.map(\.value) } == [[1]])
        #expect(TFRichSection.filter(sections, query: "set").map(\.title) == ["B"])
        #expect(TFRichSection.filter(sections, query: "zzz").isEmpty)
        #expect(sections[0].options[0].id == 1)
    }

    @Test func popUpSectionsFlattenWithHeadersSeparatorsAndTags() {
        let sections = [
            TFPopUpSection(title: "Built-in", options: [TFOption("a", "A")]),
            TFPopUpSection(options: [TFOption("b", "B", systemImage: "star", count: 3), TFOption("c", "C")])
        ]
        let entries = TFPopUpSection.entries(sections, selection: "b")
        #expect(entries.map(\.kind) == [.header, .item(tag: 0), .separator, .item(tag: 1), .item(tag: 2)])
        #expect(entries.filter(\.isSelected).map(\.title) == ["B"])
        #expect(entries[3].count == 3 && entries[3].systemImage == "star")
    }

    @Test func menuActionsMapTagsToHandlers() {
        var calls: [String] = []
        let menu = TFMenuAction.entries([
            .action("Import") { calls.append("import") },
            .separator,
            .action("Delete", systemImage: "trash", destructive: true) { calls.append("delete") }
        ])
        #expect(menu.entries.map(\.kind) == [.item(tag: 0), .separator, .item(tag: 1)])
        #expect(menu.entries[2].destructive && menu.entries[2].systemImage == "trash")
        menu.handlers[1]()
        menu.handlers[0]()
        #expect(calls == ["delete", "import"])
    }

    @Test func nativeMenusCarryHeadersChecksCountsAndDestructiveColor() throws {
        final class Target: NSObject {
            var tags: [Int] = []
            @objc func choose(_ sender: NSMenuItem) { tags.append(sender.tag) }
        }
        let target = Target()
        let entries: [TFNativeMenuEntry] = [
            .header("Group"),
            TFNativeMenuEntry(kind: .item(tag: 0), title: "All", count: 12, isSelected: true),
            .separator,
            TFNativeMenuEntry(kind: .item(tag: 1), title: "Delete", systemImage: "trash", destructive: true)
        ]
        let menu = TFNativeMenuEntry.makeMenu(entries, target: target, action: #selector(Target.choose(_:)))
        #expect(menu.items.count == 4)
        #expect(menu.items[1].state == .on && menu.items[3].state == .off)
        #expect(menu.items[1].attributedTitle?.string == "All\t12")
        #expect(menu.items[3].image != nil)
        let red = menu.items[3].attributedTitle?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(red == .systemRed)
        #expect(menu.items[2].isSeparatorItem)
        let delete = menu.items[3]
        #expect(delete.target === target && delete.action == #selector(Target.choose(_:)) && delete.tag == 1)
        target.choose(delete)
        #expect(target.tags == [1])
        #expect(TFNativeMenuEntry.countColumn(for: entries) > 36)
        #expect(TFNativeMenuEntry.countColumn(for: []) == 36)
    }

    @Test func filterMenuIsActiveAwayFromItsDefault() {
        #expect(!TFFilterMenu<String>.isActive(selection: "all", defaultValue: "all"))
        #expect(TFFilterMenu<String>.isActive(selection: "ai", defaultValue: "all"))
    }

    @Test func optionsAndPanesExposeStableIdentity() {
        let icon = TFOption<String>.icon("grid", systemImage: "square.grid.2x2", help: "Grid")
        #expect(icon.id == "grid" && icon.title.isEmpty && icon.help == "Grid")
        let pane = TFPaneItem("web", "Web", systemImage: "globe", status: .active)
        #expect(pane.id == "web" && pane.status == .active)
        #expect(TFPaneSection("Group", items: [pane]).id == "Group")
        #expect(TFPaneSection(items: [pane]).id == "web")
    }

    @Test func iconTilesUseTheFirstLetterOrDigit() {
        #expect(TFIconTile.initial(of: "  groq") == "G")
        #expect(TFIconTile.initial(of: "1Password") == "1")
        #expect(TFIconTile.initial(of: "中文翻译") == "中")
        #expect(TFIconTile.initial(of: "—") == "")
    }

    @Test func galleryAccessIsRestrictedToDevelopmentBuilds() {
        #expect(ComponentGalleryAccess.isAvailable(isDebugBuild: true))
        #expect(!ComponentGalleryAccess.isAvailable(isDebugBuild: false))
        for debug in [true, false] {
            #expect(ComponentGalleryAccess.opensAtLaunch(arguments: ["app", "--component-gallery"],
                                                        isDebugBuild: debug) == debug)
            #expect(!ComponentGalleryAccess.opensAtLaunch(arguments: ["app"], isDebugBuild: debug))
        }
    }

    @Test func galleryAppearancesAndSectionsAreComplete() {
        #expect(ComponentGalleryAppearance.system.nsAppearance == nil)
        #expect(ComponentGalleryAppearance.light.nsAppearance?.name == .aqua)
        #expect(ComponentGalleryAppearance.dark.nsAppearance?.name == .darkAqua)
        #expect(ComponentGalleryAppearance.allCases.map(\.title) == ["System", "Light", "Dark"])
        #expect(ComponentGalleryAppearance.dark.id == "dark")
        let listed = ComponentGallerySection.paneSections.flatMap(\.items).map(\.id)
        #expect(listed == ComponentGallerySection.allCases)
        #expect(Set(ComponentGallerySection.allCases.map(\.title)).count == ComponentGallerySection.allCases.count)
        #expect(ComponentGallerySection.allCases.allSatisfy { !$0.systemImage.isEmpty && $0.id == $0.rawValue })
    }

    @Test func disabledMenuActionsStayVisibleButInactive() {
        let menu = TFMenuAction.entries([
            .action("Reset", isEnabled: false) {},
            .action("Unset") {}
        ])
        #expect(menu.entries.map(\.isEnabled) == [false, true])
        final class Target: NSObject {
            @objc func choose(_: NSMenuItem) {}
        }
        let target = Target()
        let native = TFNativeMenuEntry.makeMenu(menu.entries, target: target, action: #selector(Target.choose(_:)))
        #expect(native.items.map(\.isEnabled) == [false, true])
    }

    @Test func richOptionsCanCarryAColoredTag() {
        let option = TFRichOption("a", "api.example.com", trailing: "42 ms", trailingTint: TFColors.success)
        #expect(option.trailing == "42 ms" && option.trailingTint == TFColors.success)
        #expect(TFRichOption("b", "Plain").trailingTint == nil)
    }
}
