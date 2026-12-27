import AppKit
import SwiftUI

struct ModelSettingsPage<SpeechDetail: View>: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var library: AskModelLibrary
    @ObservedObject private var auth = AuthState.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isMoreExpanded = false
    @State private var moreRowsOpacity = 1.0
    @State private var moreRowsClickableAt: ContinuousClock.Instant?
    @State private var needsMoreScroll = false

    private var selectedProvider: String? {
        get { viewModel.selectedLanguageProviderID }
        nonmutating set { viewModel.selectedLanguageProviderID = newValue }
    }

    private var search: String {
        viewModel.modelSearchQuery
    }

    let speechDetail: () -> SpeechDetail

    var body: some View {
        VStack(spacing: 0) { content }
            // Attached to a container that outlives tab switches, so changing tabs does not refetch the catalog.
            .task(id: auth.accessToken) {
                library.adoptLegacySelectionIfNeeded()
                if library.automaticallyLoadsCatalog {
                    await library.refresh(token: auth.accessToken)
                    await library.probeOllama()
                }
            }
            .sheet(isPresented: $viewModel.isAddingModelEndpoint) {
                AddModelEndpointView(library: library) { providerID in
                    viewModel.modelSearchQuery = ""
                    selectedProvider = providerID
                }
            }
    }

    @ViewBuilder private var content: some View {
        switch viewModel.modelPageTab {
        case .scenes:
            modelScroll {
                scenes
                catalogError
            }
        case .speech:
            modelScroll {
                if viewModel.isShowingSpeechProviderDetail {
                    speechDetail()
                } else {
                    speechList
                }
            }
        case .language:
            languagePage
        }
    }

    private func modelScroll(@ViewBuilder content: () -> some View) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0, content: content)
                .padding(2)
                .padding(.bottom, StudioTheme.Layout.shellContentBottomInset)
        }
    }

    private var languagePage: some View {
        let showsDetail = viewModel.isShowingModelProviderDetail
        return ZStack {
            // Keep the list's scroll view mounted while editing a provider.
            modelScroll {
                languageList
                catalogError
            }
            .opacity(showsDetail ? 0 : 1)
            .allowsHitTesting(!showsDetail)
            .disabled(showsDetail)
            .accessibilityHidden(showsDetail)
            if showsDetail, let selectedProvider {
                modelScroll {
                    ProviderModelsView(library: library, providerID: selectedProvider) { self.selectedProvider = nil }
                }
                .id(selectedProvider)
            }
        }
    }

    @ViewBuilder private var catalogError: some View {
        if let error = library.catalogError {
            TFNotice(text: error, tone: .danger).padding(.top, 10)
        }
    }

    private var scenes: some View {
        TFFormSection {
            sceneRow("ask.models.speech", icon: "mic") {
                speechSceneMenu
            }
            TFDivider.formWithIcon
            sceneRow("ask.models.rewrite", icon: "pencil") {
                AskModelMenu(library: library, reference: $library.rewriteReference, scenario: "rewrite",
                             showsDefaultAction: false, fieldStyle: true)
            }
            TFDivider.formWithIcon
            sceneRow("models.askDefault", icon: "sparkles") {
                AskModelMenu(library: library, reference: $library.defaultReference, showsDefaultAction: false,
                             fieldStyle: true)
            }
            TFDivider.formWithIcon
            AuxiliaryModelSettingsRow(library: library)
        }
    }

    private var speechSceneMenu: some View {
        TFPopUpButton(
            title: speechModelName(viewModel.sttProvider)
                + (speechReason(viewModel.sttProvider).map { " — " + $0 } ?? ""),
            options: speechProviders.flatMap { provider -> [TFOption<SpeechModelSelection>] in
                if provider == .localModel {
                    return LocalSTTModel.displayOrder.filter { viewModel.isModelAvailable($0) }.map {
                        TFOption(SpeechModelSelection(provider: provider, localModel: $0), $0.displayName)
                    }
                }
                let name = speechModelName(provider)
                return [TFOption(SpeechModelSelection(provider: provider),
                                 name == provider.displayName ? name : provider.displayName + " · " + name)]
            },
            selection: Binding(
                get: { SpeechModelSelection(
                    provider: viewModel.sttProvider,
                    localModel: viewModel.sttProvider == .localModel ? viewModel.localSTTModel : nil
                ) },
                set: { selection in
                    if let model = selection.localModel {
                        viewModel.setLocalSTTModel(model)
                    }
                    viewModel.setSTTProvider(selection.provider)
                }
            ),
            width: 240,
            identifier: "models.scene.speech"
        )
    }

    private func sceneRow(_ title: String, icon: String,
                          @ViewBuilder content: () -> some View) -> some View {
        TFFormRow(title: L(title), icon: icon, control: content)
    }

    private var languageList: some View {
        let groups = ModelSettingsPresentation.languageGroups(
            library.configurationProviders,
            query: search,
            isAvailable: { library.unavailableReason($0, loggedIn: auth.isLoggedIn) == nil }
        )
        let rows: ([RegisteredProvider]) -> [ModelProviderRowData] = { items in
            items.map { provider in
                let reason = library.unavailableReason(provider, loggedIn: auth.isLoggedIn)
                let detail = if provider.isAwaitingModels {
                    ModelSettingsPresentation.endpointLabel(provider.baseURL)
                } else {
                    reason ?? ModelSettingsPresentation.languageProviderDetail(
                        modelCount: provider.configurationModels.count,
                        baseURL: endpoint(of: provider),
                        countFormat: L("models.count"),
                        managedLabel: provider.isCloud ? L("models.cloud.managedShort") : nil
                    )
                }
                return ModelProviderRowData(
                    id: provider.id,
                    name: provider.name,
                    detail: detail,
                    icon: provider.studioProviderID,
                    available: reason == nil,
                    statusText: provider.isAwaitingModels ? L("models.awaitingModels") : nil
                )
            }
        }
        // The provider catalog is small. Fixed layout avoids lazy height corrections
        // while the wheel moves across configured/unconfigured groups.
        return providerGroups(
            connected: rows(groups.connected),
            unconfigured: rows(groups.unconfigured),
            more: rows(groups.more)
        ) { selectedProvider = $0 }
    }

    private var speechProviders: [STTProvider] {
        speechProviderOrder.filter {
            if $0 == .localModel {
                return LocalSTTModel.displayOrder.contains { viewModel.isModelAvailable($0) }
            }
            return speechReason($0) == nil
        }
    }

    private var speechProviderOrder: [STTProvider] {
        var values = ModelAvailability.configurationSpeechProviders
        if viewModel.sttProvider == .appleSpeech {
            values.append(.appleSpeech)
        }
        return values
    }

    private var speechList: some View {
        let reasons = Dictionary(
            speechProviderOrder.map { ($0, speechReason($0)) },
            uniquingKeysWith: { first, _ in first }
        )
        let groups = ModelSettingsPresentation.partition(
            speechProviderOrder,
            query: search,
            isAvailable: { (reasons[$0] ?? nil) == nil },
            searchTerms: { [$0.displayName, speechModelName($0)] }
        )
        let rows: ([STTProvider]) -> [ModelProviderRowData] = { items in
            items.map { provider in
                let reason = reasons[provider] ?? nil
                return ModelProviderRowData(
                    id: provider.rawValue,
                    name: provider.displayName,
                    detail: reason ?? "",
                    icon: provider.studioProviderID,
                    available: reason == nil
                )
            }
        }
        return providerGroups(
            connected: rows(groups.connected),
            unconfigured: rows(groups.unconfigured)
        ) { id in
            guard let provider = STTProvider(rawValue: id) else { return }
            viewModel.focusModelProvider(provider.studioProviderID)
            viewModel.isShowingSpeechProviderDetail = true
        }
    }
}

extension ModelSettingsPage {
    private func endpoint(of provider: RegisteredProvider) -> String {
        if provider.isCloud || provider.remote == .freeModel {
            return ""
        }
        if let remote = provider.remote {
            return library.settings.llmBaseURL(for: remote)
        }
        return provider.isOllama ? library.settings.ollamaBaseURL : provider.baseURL
    }

    private func providerGroups(
        connected: [ModelProviderRowData],
        unconfigured: [ModelProviderRowData],
        more: [ModelProviderRowData] = [],
        onSelect: @escaping (String) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: TFMetrics.sectionSpacing) {
            if !connected.isEmpty {
                providerGroup(L("models.configured"), connected, onSelect: onSelect)
            }
            if !more.isEmpty {
                unconfiguredGroup(unconfigured, more: more, onSelect: onSelect)
            } else if !unconfigured.isEmpty {
                providerGroup(L("models.notConfigured"), unconfigured, onSelect: onSelect)
            }
            if connected.isEmpty, unconfigured.isEmpty, ModelSettingsPresentation.isSearching(search) {
                TFSearchEmptyState(query: search, onClear: { viewModel.modelSearchQuery = "" })
            }
        }
    }

    private func providerGroup(_ title: String, _ rows: [ModelProviderRowData],
                               onSelect: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            TFSectionHeader(title: title, count: rows.count)
            TFListGroup(rows) { row in
                ModelProviderRow(row: row) { onSelect(row.id) }
            }
        }
    }

    private func unconfiguredGroup(_ rows: [ModelProviderRowData], more: [ModelProviderRowData],
                                   onSelect: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            TFSectionHeader(title: L("models.notConfigured"), count: rows.count + more.count)
            TFCard {
                ForEach(rows) { row in
                    if row.id != rows.first?.id { TFDivider() }
                    ModelProviderRow(row: row) { onSelect(row.id) }
                }
                if !rows.isEmpty { TFDivider() }
                VStack(spacing: 0) {
                    TFDisclosureRow(
                        title: L("models.more"),
                        count: more.count,
                        isExpanded: Binding(get: { isMoreExpanded }, set: setMoreExpanded)
                    )
                    .accessibilityIdentifier("models.providers.more")
                    if isMoreExpanded {
                        VStack(spacing: 0) {
                            ForEach(more) { row in
                                TFDivider()
                                ModelProviderRow(row: row) {
                                    if isMoreExpanded, let moreRowsClickableAt,
                                       ContinuousClock.now >= moreRowsClickableAt {
                                        onSelect(row.id)
                                    }
                                }
                            }
                        }
                        .opacity(moreRowsOpacity)
                        .transition(.opacity)
                        .onAppear {
                            if reduceMotion {
                                withAnimation(.easeOut(duration: 0.1)) { moreRowsOpacity = 1 }
                            }
                        }
                    }
                }
                .background {
                    if isMoreExpanded {
                        MoreProvidersScrollAnchor(pending: $needsMoreScroll, animated: !reduceMotion)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
    }

    private func setMoreExpanded(_ expanded: Bool) {
        needsMoreScroll = expanded
        moreRowsClickableAt = expanded ? ContinuousClock.now + .milliseconds(400) : nil
        moreRowsOpacity = expanded && reduceMotion ? 0 : 1
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
            isMoreExpanded = expanded
        }
    }

    private func speechReason(_ provider: STTProvider) -> String? {
        // Only local/Cloud availability needs to inspect local model files.
        let needsLocal = provider == .localModel || (provider == .typefluxOfficial && !auth.isLoggedIn)
        return ModelAvailability.speechReason(provider, settings: library.settings, loggedIn: auth.isLoggedIn,
                                              localModelAvailable: needsLocal && viewModel.isModelAvailable(
                                                  provider == .typefluxOfficial ? .senseVoiceSmall : viewModel
                                                      .localSTTModel
                                              ),
                                              googleAuthorized: viewModel.googleCloudOAuthAuthorized)
    }

    private func speechModelName(_ provider: STTProvider) -> String {
        switch provider {
        case .localModel: viewModel.localSTTModel.displayName
        case .whisperAPI: viewModel.whisperModel
        case .multimodalLLM: viewModel.multimodalLLMModel
        case .aliCloud: viewModel.aliCloudModel
        case .googleCloud: viewModel.googleCloudModel
        case .groq: viewModel.groqSTTModel
        case .soniox: viewModel.sonioxModel
        case .freeModel: viewModel.freeSTTModel
        case .doubaoRealtime: viewModel.doubaoResourceID
        case .typefluxOfficial, .appleSpeech: provider.displayName
        }
    }
}

/// Reveals the expanded rows after the native document view has laid them out.
private struct MoreProvidersScrollAnchor: NSViewRepresentable {
    @Binding var pending: Bool
    let animated: Bool

    func makeNSView(context _: Context) -> NSView {
        NSView()
    }

    func updateNSView(_ anchor: NSView, context _: Context) {
        guard pending else { return }
        DispatchQueue.main.async { [weak anchor] in
            guard pending, let anchor else { return }
            pending = false
            reveal(anchor)
            if animated {
                // SwiftUI can adjust the native scroll offset again as the height transition settles.
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(220)) { [weak anchor] in
                    if let anchor { reveal(anchor) }
                }
            }
        }
    }

    private func reveal(_ anchor: NSView) {
        guard let scroll = anchor.enclosingScrollView else { return }
        scroll.layoutSubtreeIfNeeded()
        let clip = scroll.contentView
        let viewport = clip.bounds
        let group = clip.convert(anchor.bounds, from: anchor)

        // Scroll just enough to reveal the last row, stopping at the disclosure
        // when the viewport is shorter than the group.
        let offset: CGFloat
        if clip.isFlipped {
            offset = min(group.maxY - viewport.maxY, group.minY - viewport.minY)
            guard offset > 0 else { return }
        } else {
            offset = max(group.minY - viewport.minY, group.maxY - viewport.maxY)
            guard offset < 0 else { return }
        }
        clip.scroll(to: viewport.offsetBy(dx: 0, dy: offset).origin)
        scroll.reflectScrolledClipView(clip)
    }
}

extension STTProvider {
    var studioProviderID: StudioModelProviderID {
        switch self {
        case .typefluxOfficial: .typefluxOfficial
        case .freeModel: .freeSTT
        case .localModel: .localSTT
        case .whisperAPI: .whisperAPI
        case .multimodalLLM: .multimodalLLM
        case .aliCloud: .aliCloud
        case .doubaoRealtime: .doubaoRealtime
        case .googleCloud: .googleCloud
        case .groq: .groqSTT
        case .soniox: .soniox
        case .appleSpeech: .appleSpeech
        }
    }
}

/// Keeps local model identity alongside its provider when selecting a speech scene.
private struct SpeechModelSelection: Hashable {
    let provider: STTProvider
    var localModel: LocalSTTModel?
}
