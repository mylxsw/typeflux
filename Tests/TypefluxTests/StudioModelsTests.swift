@testable import Typeflux
import XCTest

final class StudioModelsTests: XCTestCase {
    // MARK: - StudioSection

    func testStudioSectionAllCasesCount() {
        XCTAssertEqual(StudioSection.allCases.count, 10)
    }

    func testStudioSectionId() {
        for section in StudioSection.allCases {
            XCTAssertEqual(section.id, section.rawValue)
        }
    }

    func testStudioSectionTitlesAreNonEmpty() {
        for section in StudioSection.allCases {
            XCTAssertFalse(section.title.isEmpty, "\(section) title should not be empty")
        }
    }

    func testStudioSectionIconNamesAreNonEmpty() {
        for section in StudioSection.allCases {
            XCTAssertFalse(section.iconName.isEmpty, "\(section) iconName should not be empty")
        }
    }

    func testPersonasSectionUsesOutlineSidebarIcon() {
        XCTAssertEqual(StudioSection.personas.iconName, "person.crop.rectangle.stack")
    }

    func testStudioSectionEyebrowsAreNonEmpty() {
        for section in StudioSection.allCases {
            XCTAssertFalse(section.eyebrow.isEmpty, "\(section) eyebrow should not be empty")
        }
    }

    func testStudioSectionHeadingsAreNonEmpty() {
        for section in StudioSection.allCases {
            XCTAssertFalse(section.heading.isEmpty, "\(section) heading should not be empty")
        }
    }

    func testStudioSectionSearchPlaceholdersAreNonEmpty() {
        for section in StudioSection.allCases {
            XCTAssertFalse(section.searchPlaceholder.isEmpty, "\(section) searchPlaceholder should not be empty")
        }
    }

    func testSidebarUpperCases() {
        let upper = StudioSection.sidebarUpperCases
        XCTAssertEqual(upper, [.home, .models, .agent, .launcher, .ring, .settings])
    }

    func testVoiceInputCasesAreTheTabsInOrder() {
        XCTAssertEqual(StudioSection.voiceInputCases, [.home, .vocabulary, .personas])
    }

    func testIsVoiceInputOnlyForVoiceInputPages() {
        for section in StudioSection.allCases {
            XCTAssertEqual(section.isVoiceInput,
                           StudioSection.voiceInputCases.contains(section) || section == .history, "\(section)")
        }
    }

    func testVoiceInputPagesSelectTheVoiceInputSidebarEntry() {
        for section in StudioSection.voiceInputCases {
            XCTAssertEqual(section.sidebarSection, .home, "\(section)")
        }
        XCTAssertEqual(StudioSection.models.sidebarSection, .models)
        XCTAssertEqual(StudioSection.settings.sidebarSection, .settings)
    }

    func testVoiceInputSidebarEntryUsesGroupTitleAndIcon() {
        XCTAssertEqual(StudioSection.home.sidebarTitle, L("studio.section.voiceInput"))
        XCTAssertEqual(StudioSection.home.sidebarIconName, "waveform")
        XCTAssertEqual(StudioSection.launcher.sidebarTitle, StudioSection.launcher.title)
        XCTAssertEqual(StudioSection.launcher.sidebarIconName, StudioSection.launcher.iconName)
    }

    func testShellTitleNamesTheVoiceInputGroupForItsPages() {
        for section in StudioSection.voiceInputCases {
            XCTAssertEqual(section.shellTitle, L("studio.section.voiceInput"), "\(section)")
        }
        XCTAssertEqual(StudioSection.agent.shellTitle, StudioSection.agent.heading)
    }

    func testSidebarLowerCases() {
        let lower = StudioSection.sidebarLowerCases
        XCTAssertTrue(lower.isEmpty)
    }

    func testSubheadingNilForCertainSections() {
        XCTAssertNil(StudioSection.models.subheading)
        XCTAssertNil(StudioSection.personas.subheading)
        XCTAssertNil(StudioSection.history.subheading)
        XCTAssertNil(StudioSection.settings.subheading)
        XCTAssertNil(StudioSection.account.subheading)
    }

    func testSubheadingNonNilForOtherSections() {
        XCTAssertNotNil(StudioSection.home.subheading)
        XCTAssertNotNil(StudioSection.vocabulary.subheading)
        XCTAssertNotNil(StudioSection.agent.subheading)
    }

    // MARK: - StudioModelDomain

    func testStudioModelDomainCount() {
        XCTAssertEqual(StudioModelDomain.allCases.count, 2)
    }

    func testStudioModelDomainId() {
        XCTAssertEqual(StudioModelDomain.stt.id, "stt")
        XCTAssertEqual(StudioModelDomain.llm.id, "llm")
    }

    func testStudioModelDomainTitlesAreNonEmpty() {
        XCTAssertFalse(StudioModelDomain.stt.title.isEmpty)
        XCTAssertFalse(StudioModelDomain.llm.title.isEmpty)
    }

    func testStudioModelDomainSubtitlesAreNonEmpty() {
        XCTAssertFalse(StudioModelDomain.stt.subtitle.isEmpty)
        XCTAssertFalse(StudioModelDomain.llm.subtitle.isEmpty)
    }

    func testStudioModelDomainIconNames() {
        XCTAssertEqual(StudioModelDomain.stt.iconName, "waveform")
        XCTAssertEqual(StudioModelDomain.llm.iconName, "ellipsis.message")
    }

    // MARK: - Agent and Launcher panes

    func testAgentSettingsPanesInDisplayOrder() {
        XCTAssertEqual(AgentSettingsPane.allCases,
                       [.overview, .webSearch, .imageGeneration, .files, .codeExecution, .automation, .permissions, .skills, .mcpServers, .memory])
        XCTAssertEqual(AgentSettingsPane.sections.map { $0.panes }, [
            [.overview], [.webSearch, .imageGeneration, .files, .codeExecution, .automation, .permissions], [.skills, .mcpServers], [.memory],
        ])
        XCTAssertNil(AgentSettingsPane.sections.first?.title, "The overview needs no caption")
        XCTAssertEqual(AgentSettingsPane.sections.map { $0.title }.dropFirst().map { $0 ?? "" },
                       [L("agent.group.capabilities"), L("agent.section.extensions"), L("agent.group.personalization")])
    }

    func testAgentSettingsPanePresentation() {
        for pane in AgentSettingsPane.allCases {
            XCTAssertEqual(pane.id, pane.rawValue)
            XCTAssertFalse(pane.title.isEmpty, "\(pane) title should not be empty")
            XCTAssertFalse(pane.symbol.isEmpty, "\(pane) symbol should not be empty")
            if let capability = pane.capability {
                XCTAssertEqual(capability.pane, pane, "\(pane) round-trips through its capability")
                XCTAssertEqual(pane.title, capability.title)
                XCTAssertEqual(pane.symbol, capability.symbol)
            }
        }
        XCTAssertNil(AgentSettingsPane.overview.capability)
        XCTAssertNil(AgentSettingsPane.memory.capability)
        XCTAssertEqual(AgentSettingsPane.overview.title, L("agent.section.overview"))
        XCTAssertEqual(AgentSettingsPane.memory.title, L("agent.section.memory"))
    }

    func testLauncherSettingsPanes() {
        let expectedPanes: [LauncherSettingsPane] = [
            .basics, .search, .keywords, .translation, .clipboard, .capture, .workflows, .window,
        ]
        XCTAssertEqual(LauncherSettingsPane.allCases, expectedPanes)
        XCTAssertEqual(LauncherSettingsPane.sections.map { $0.panes }, [expectedPanes])
        XCTAssertNil(LauncherSettingsPane.sections.first?.title)
        for pane in LauncherSettingsPane.allCases {
            XCTAssertEqual(pane.id, pane.rawValue)
            XCTAssertFalse(pane.title.isEmpty)
            XCTAssertFalse(pane.symbol.isEmpty)
        }
        XCTAssertEqual(LauncherSettingsPane.keywords.title, L("ask.settings.plugins.title"))
        XCTAssertEqual(LauncherSettingsPane.workflows.title, L("ask.workflow.section"))
        XCTAssertEqual(LauncherSettingsPane.clipboard.title, L("launcher.pane.clipboard"))
        XCTAssertEqual(LauncherSettingsPane.capture.title, L("launcher.pane.capture"))
        XCTAssertEqual(LauncherSettingsPane.window.title, L("window.pane"))
        XCTAssertEqual(StudioSection.launcher.iconName, "command")
        XCTAssertNil(StudioSection.launcher.subheading)
    }

    func testPaneListFoldsIntoMenuWhenNarrow() {
        XCTAssertTrue(SettingsPaneMetrics.isCompact(contentWidth: 600))
        XCTAssertFalse(SettingsPaneMetrics.isCompact(contentWidth: SettingsPaneMetrics.compactWidth))
        XCTAssertFalse(SettingsPaneMetrics.isCompact(contentWidth: 1160))
    }

    // MARK: - StudioModelProviderID

    func testSTTProvidersDomain() {
        let sttProviders: [StudioModelProviderID] = [
            .appleSpeech, .localSTT, .freeSTT, .whisperAPI, .multimodalLLM, .aliCloud, .doubaoRealtime,
            .googleCloud
        ]
        for provider in sttProviders {
            XCTAssertEqual(provider.domain, .stt, "\(provider) should be in STT domain")
        }
    }

    func testLLMProvidersDomain() {
        let llmProviders: [StudioModelProviderID] = [
            .ollama, .freeModel, .customLLM, .openRouter, .aimlAPI, .hopscotch, .martllm, .openAI, .anthropic,
            .gemini, .deepSeek, .kimi, .qwen, .zhipu, .minimax, .grok, .xiaomi, .infer, .trustedRouter,
            .quickSilverPro
        ]
        for provider in llmProviders {
            XCTAssertEqual(provider.domain, .llm, "\(provider) should be in LLM domain")
        }
    }

    func testAllProvidersCoveredInDomain() {
        for provider in StudioModelProviderID.allCases {
            let domain = provider.domain
            XCTAssertTrue(domain == .stt || domain == .llm, "\(provider) should have a valid domain")
        }
    }

    func testTypefluxOfficialDoesNotShowManualSaveButton() {
        XCTAssertFalse(StudioModelProviderID.typefluxOfficial.showsManualSaveButton)
    }

    func testOtherProvidersStillShowManualSaveButton() {
        XCTAssertTrue(StudioModelProviderID.whisperAPI.showsManualSaveButton)
        XCTAssertTrue(StudioModelProviderID.openAI.showsManualSaveButton)
    }

    func testTypefluxOfficialRequiresLoginForConnectionTest() {
        XCTAssertTrue(StudioModelProviderID.typefluxOfficial.requiresLoginForConnectionTest)
        XCTAssertTrue(StudioModelProviderID.typefluxCloud.requiresLoginForConnectionTest)
        XCTAssertFalse(StudioModelProviderID.whisperAPI.requiresLoginForConnectionTest)
    }

    func testTypefluxOfficialUsesExpandedLogo() {
        XCTAssertTrue(StudioModelProviderID.typefluxOfficial.usesExpandedLogo)
        XCTAssertFalse(StudioModelProviderID.openAI.usesExpandedLogo)
    }

    func testTypefluxProvidersUseTypefluxBranding() {
        XCTAssertTrue(StudioModelProviderID.typefluxOfficial.usesTypefluxBranding)
        XCTAssertTrue(StudioModelProviderID.typefluxCloud.usesTypefluxBranding)
        XCTAssertFalse(StudioModelProviderID.openAI.usesTypefluxBranding)
    }

    // MARK: - HistoryPipelineStatPresentationItem

    func testPipelineStatItem() {
        let item = HistoryPipelineStatPresentationItem(
            id: "test",
            title: "Latency",
            value: "120ms",
            style: .duration
        )
        XCTAssertEqual(item.id, "test")
        XCTAssertEqual(item.title, "Latency")
        XCTAssertEqual(item.value, "120ms")
    }

    // MARK: - StudioModelCard

    func testModelCard() {
        let card = StudioModelCard(
            id: "whisper",
            name: "Whisper",
            summary: "OpenAI Whisper",
            badge: "Free",
            metadata: "v3",
            isSelected: true,
            isMuted: false,
            actionTitle: "Select"
        )
        XCTAssertEqual(card.id, "whisper")
        XCTAssertTrue(card.isSelected)
        XCTAssertFalse(card.isMuted)
    }
}

// MARK: - Extended StudioModels tests

extension StudioModelsTests {
    // MARK: - StudioModelProviderID

    func testProviderIDRawValueRoundTrip() {
        for providerID in StudioModelProviderID.allCases {
            let raw = providerID.rawValue
            let recovered = StudioModelProviderID(rawValue: raw)
            XCTAssertEqual(recovered, providerID)
        }
    }

    func testAllProviderIDsHaveNonEmptyRawValues() {
        for providerID in StudioModelProviderID.allCases {
            XCTAssertFalse(providerID.rawValue.isEmpty, "\(providerID) should have a non-empty raw value")
        }
    }

    func testProviderIDIdentifiableID() {
        for providerID in StudioModelProviderID.allCases {
            XCTAssertEqual(providerID.id, providerID.rawValue)
        }
    }

    func testSTTProvidersDomainIsSTT() {
        let sttProviders: [StudioModelProviderID] = [
            .whisperAPI, .appleSpeech, .localSTT, .doubaoRealtime, .aliCloud, .freeSTT, .multimodalLLM,
            .googleCloud
        ]
        for provider in sttProviders {
            XCTAssertEqual(provider.domain, .stt, "\(provider) should be in STT domain")
        }
    }

    func testLLMProvidersDomainIsLLM() {
        let llmProviders: [StudioModelProviderID] = [
            .openAI, .anthropic, .gemini, .deepSeek, .kimi
        ]
        for provider in llmProviders {
            XCTAssertEqual(provider.domain, .llm, "\(provider) should be in LLM domain")
        }
    }

    // MARK: - HistoryPipelineStatPresentationItem

    func testPipelineStatItemEquality() {
        let item1 = HistoryPipelineStatPresentationItem(
            id: "latency", title: "Latency", value: "100ms", style: .duration
        )
        let item2 = HistoryPipelineStatPresentationItem(
            id: "latency", title: "Latency", value: "100ms", style: .duration
        )
        XCTAssertEqual(item1.id, item2.id)
        XCTAssertEqual(item1.title, item2.title)
        XCTAssertEqual(item1.value, item2.value)
    }

    func testPipelineStatItemStyles() {
        let durationItem = HistoryPipelineStatPresentationItem(
            id: "d", title: "Duration", value: "500ms", style: .duration
        )
        let timestampItem = HistoryPipelineStatPresentationItem(
            id: "t", title: "Timestamp", value: "12:00", style: .timestamp
        )
        XCTAssertEqual(durationItem.style, .duration)
        XCTAssertEqual(timestampItem.style, .timestamp)
    }

    // MARK: - StudioModelCard

    func testModelCardNotSelectedNotMuted() {
        let card = StudioModelCard(
            id: "gpt-4o",
            name: "GPT-4o",
            summary: "OpenAI GPT-4o",
            badge: "",
            metadata: "",
            isSelected: false,
            isMuted: false,
            actionTitle: "Use"
        )
        XCTAssertFalse(card.isSelected)
        XCTAssertFalse(card.isMuted)
        XCTAssertTrue(card.badge.isEmpty)
        XCTAssertTrue(card.metadata.isEmpty)
    }

    func testModelCardWithNilBadgeAndMetadata() {
        let card = StudioModelCard(
            id: "test-model",
            name: "Test Model",
            summary: "Summary",
            badge: "",
            metadata: "",
            isSelected: false,
            isMuted: true,
            actionTitle: "Configure"
        )
        XCTAssertTrue(card.isMuted)
        XCTAssertTrue(card.badge.isEmpty)
        XCTAssertTrue(card.metadata.isEmpty)
    }
}
