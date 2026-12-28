import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Library selection and actions", .serialized, .exclusiveUIState)
@MainActor
struct AskLibraryVisualConsistencyTests {
    @Test(arguments: [InterfaceStyle.liquidGlass, .classic])
    func wordBookPreservesSelectionAndActionsAcrossResizes(style: InterfaceStyle) async throws {
        try await SettingsBehaviorTestSupport.withFixture { settings in
            settings.interfaceStyle = style
            settings.appearanceMode = .dark
            AppLocalization.shared.setLanguage(.simplifiedChinese)
            let card = AskWordCard(headword: "Shipping Velocity",
                senses: [.init(pos: "n.", meanings: ["交付速度；软件功能从开发到上线的效率和速度",
                                                      "发货速度；商品出库配送的快慢",
                                                      "（口语）团队推进并交付工作的节奏"])],
                examples: [.init(source: "The team improved its **shipping velocity** by automating the release pipeline.",
                                 target: "该团队通过自动化发布流程提高了交付速度。")],
                synonyms: ["delivery speed", "release cadence", "deployment frequency", "throughput", "output rate"])
            let lookup = AskWordBookLookup(headword: card.headword, source: "en", target: "zh-Hans", card: card, model: "AI")
            let words = makeTestWordBook()
            try words.record(lookup, at: .now, counts: true)
            for (word, meaning) in [("简洁", "concise; succinct; brief and to the point"),
                                     ("渐变", "to change gradually; to evolve slowly"),
                                     ("狗粮", "dog food; public display of affection")] {
                try words.record(AskWordBookLookup(headword: word, source: "zh-Hans", target: "en", translation: meaning),
                             at: .now.addingTimeInterval(-60), counts: true)
            }
            let wordController = AskWordBookWindowController()
            let wordFrameName = "wordbook-visual-frame-\(UUID().uuidString)"
            wordController.frameAutosaveName = wordFrameName
            defer { NSWindow.removeFrame(usingName: wordFrameName) }
            wordController.configure(store: words, dictionary: AskTestWordLookup(answer: .card(card)),
                                     settings: settings, askAI: { _ in }, modelName: { "AI" })
            wordController.show(selecting: lookup.key)
            let wordWindow = try #require(wordController.window)
            let wordModel = try #require(wordController.model)
            defer { wordWindow.close() }
            try await Task.sleep(for: .milliseconds(180))
            for width in [1320, 1120, 1090, 1100, 900, 720, 1440, 1120] {
                let size = NSSize(width: width, height: 620)
                wordWindow.setContentSize(size)
                try await Task.sleep(for: .milliseconds(180))
                #expect(wordModel.selectedKey == lookup.key, "selection survives every collapse boundary")
            }

            wordWindow.setContentSize(NSSize(width: 720, height: 480))
            wordWindow.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(200))
            var copied: String?
            wordModel.copy = { copied = $0 }
            let host = try #require(wordWindow.contentView)
            try click(button(L("ask.plugin.action.copyDefinition"), in: host), in: wordWindow)
            try await SettingsBehaviorTestSupport.wait { copied != nil }
            #expect(copied?.contains("交付速度") == true, "the floating compact copy button works")
            let direction = try button(L("ask.wordBook.lookup.direction"), in: host)
            try click(direction, in: wordWindow)
            #expect(wordModel.targetPreset != nil, "lookup direction stays clickable at minimum size")
            try click(button(L("ask.sidebar.toggle"), in: host), in: wordWindow)
            try await SettingsBehaviorTestSupport.wait { !(wordWindow.childWindows ?? []).isEmpty }
            let popup = try #require(wordWindow.childWindows?.first)
            let shelf = try button(wordModel.title(of: .starred),
                                                               in: try #require(popup.contentView))
            try shelf.press()
            try await SettingsBehaviorTestSupport.wait { wordModel.shelf == .starred }
            try await SettingsBehaviorTestSupport.wait { (wordWindow.childWindows ?? []).isEmpty }

        }
    }

    private func button(_ label: String, in host: NSView) throws -> SettingsBehaviorTestSupport.Element {
        try #require(elements(in: host).first {
            $0.role == NSAccessibility.Role.button.rawValue && $0.label == label
        }, "Missing library button: \(label)")
    }

    /// Transparent hosting views expose some native controls through their subviews.
    private func elements(in host: NSView) -> [SettingsBehaviorTestSupport.Element] {
        var seen = Set<ObjectIdentifier>()
        func walk(_ node: Any) -> [SettingsBehaviorTestSupport.Element] {
            guard let object = node as? NSObject, seen.insert(ObjectIdentifier(object)).inserted else { return [] }
            let item = SettingsBehaviorTestSupport.Element(object: object)
            let children = (item.value("accessibilityChildren") as? [Any] ?? []).flatMap(walk)
            let subviews = (object as? NSView)?.subviews.flatMap(walk) ?? []
            return [item] + children + subviews
        }
        return walk(host)
    }

    private func click(_ element: SettingsBehaviorTestSupport.Element, in window: NSWindow) throws {
        let point = window.convertPoint(fromScreen: NSPoint(x: element.frame.midX, y: element.frame.midY))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
        }
    }

}
