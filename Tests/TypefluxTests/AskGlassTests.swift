import SwiftUI
import Testing
@testable import Typeflux

@Suite("Ask launcher glass", .exclusiveUIState)
struct AskGlassTests {
    @Test func liquidGlassOnlyWhereTheSystemHasIt() {
        #expect(AskGlassMaterial.resolve(reduceTransparency: false, supportsLiquidGlass: true) == .liquidGlass)
        #expect(AskGlassMaterial.resolve(reduceTransparency: false, supportsLiquidGlass: false) == .visualEffect)
    }

    @Test func reduceTransparencyAlwaysWinsWithTheOpaqueSurface() {
        #expect(AskGlassMaterial.resolve(reduceTransparency: true, supportsLiquidGlass: true) == .opaque)
        #expect(AskGlassMaterial.resolve(reduceTransparency: true, supportsLiquidGlass: false) == .opaque)
    }

    @Test func defaultResolutionFollowsTheRunningSystem() {
        let expected: AskGlassMaterial = AskGlassMaterial.systemSupportsLiquidGlass ? .liquidGlass : .visualEffect
        #expect(AskGlassMaterial.resolve(reduceTransparency: false) == expected)
        if #unavailable(macOS 26.0) {
            #expect(!AskGlassMaterial.systemSupportsLiquidGlass)
        }
    }

    @Test func switchedOffSelectionStaysInTheDraftButIsNotSent() {
        var draft = AskDraft(text: "explain", selection: "let x = 1")
        #expect(draft.request(deviceId: "device", tools: []).selection == "let x = 1")
        draft.selectionOff = true
        #expect(draft.selection == "let x = 1")
        #expect(draft.sentSelection == nil)
        #expect(draft.request(deviceId: "device", tools: []).selection == nil)
        draft.selectionOff = nil
        #expect(draft.request(deviceId: "device", tools: []).selection == "let x = 1")
    }

    @Test func selectionToggleSurvivesDraftPersistence() throws {
        var draft = AskDraft(text: "q", selection: "s")
        draft.selectionOff = true
        let data = try AskCoding.encoder().encode(draft)
        let restored = try AskCoding.decoder().decode(AskDraft.self, from: data)
        #expect(restored.selectionOff == true)
        #expect(restored.sentSelection == nil)
        // Drafts saved before the toggle existed carry no such key and still send their selection.
        let legacyData = try AskCoding.encoder().encode(AskDraft(text: "q", selection: "s"))
        #expect(!String(decoding: legacyData, as: UTF8.self).contains("selection_off"))
        let legacy = try AskCoding.decoder().decode(AskDraft.self, from: legacyData)
        #expect(legacy.sentSelection == "s")
    }

    @Test func modelRowsShowOnlyImageCapability() {
        let plain = RegisteredModel(id: "a", name: "A")
        #expect(AskModelCapabilities.badges(plain).isEmpty)
        let both = RegisteredModel(id: "b", name: "B", vision: true, reasoning: true)
        #expect(AskModelCapabilities.badges(both).map(\.help) == [L("ask.models.supportsImages")])
        let vision = RegisteredModel(id: "c", name: "C", vision: true, reasoning: false)
        #expect(AskModelCapabilities.badges(vision).map(\.help) == [L("ask.models.supportsImages")])
        // Reasoning alone earns no badge: nearly every model reasons.
        #expect(AskModelCapabilities.badges(RegisteredModel(id: "d", name: "D", vision: false, reasoning: true)).isEmpty)
    }

}
