import SwiftUI

/// The image host list, the upload options and the sheet that adds or edits a host.
struct ImageHostSettingsSection: View {
    @StateObject private var model: ImageHostSettingsModel

    init(store: ImageHostSettingsStore) {
        _model = StateObject(wrappedValue: ImageHostSettingsModel(store: store))
    }

    var body: some View {
        TFFormSection(title: L("imageHost.settings.title"), identifier: "settings.imageHosts") {
            TFButton(title: L("imageHost.settings.add"), systemImage: "plus") { model.add() }
                .accessibilityIdentifier("imageHost.settings.add")
        } content: {
            if model.settings.hosts.isEmpty {
                emptyRow
            }
            ForEach(Array(model.settings.hosts.enumerated()), id: \.element.id) { index, host in
                if index > 0 { TFDivider.formWithIcon }
                hostRow(host)
            }
            TFDivider.form
            TFFormRow(title: L("imageHost.settings.copyFormat"), detail: L("imageHost.settings.copyFormat.detail")) {
                TFSegmentedControl(options: UploadLinkFormat.allCases.map { TFOption($0, $0.title) },
                                   selection: Binding(get: { model.settings.copyFormat }, set: model.setCopyFormat),
                                   identifier: { "imageHost.settings.copyFormat.\($0.rawValue)" })
            }
            TFDivider.form
            TFFormRow(title: L("imageHost.settings.imageFormat"), detail: L("imageHost.settings.imageFormat.detail")) {
                TFSegmentedControl(options: [TFOption(UploadImageFormat.png, "PNG"),
                                             TFOption(UploadImageFormat.jpeg, L("imageHost.settings.jpeg"))],
                                   selection: Binding(get: { model.settings.imageFormat }, set: model.setImageFormat))
            }
            TFDivider.form
            TFFormRow(title: L("imageHost.settings.keepLocal"), detail: L("imageHost.settings.keepLocal.detail")) {
                TFSwitch(title: L("imageHost.settings.keepLocal"),
                         isOn: Binding(get: { model.settings.keepsLocalCopy }, set: model.setKeepsLocalCopy))
            }
        }
        .onAppear { model.reload() }
        .sheet(isPresented: Binding(get: { model.draft != nil }, set: { if !$0 { model.cancelDraft() } })) {
            ImageHostEditorSheet(model: model)
        }
        .confirmationDialog(
            L("imageHost.settings.delete.title", model.pendingDeletion?.displayName ?? ""),
            isPresented: Binding(get: { model.pendingDeletion != nil }, set: { if !$0 { model.pendingDeletion = nil } })
        ) {
            Button(L("imageHost.settings.delete"), role: .destructive) {
                if let id = model.pendingDeletion?.id { model.delete(id) }
            }
        } message: {
            Text(L("imageHost.settings.delete.detail"))
        }
    }

    private var emptyRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "icloud.and.arrow.up")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(TFColors.textSecondary)
                .frame(width: TFMetrics.iconTileSize, height: TFMetrics.iconTileSize)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("imageHost.settings.empty.title")).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(TFColors.textPrimary)
                Text(L("imageHost.settings.empty.detail")).font(.system(size: 12))
                    .foregroundStyle(TFColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: TFMetrics.formRowMinHeight)
    }

    private func hostRow(_ host: ImageHost) -> some View {
        let isDefault = model.settings.defaultHost?.id == host.id
        return HStack(spacing: 12) {
            ImageHostProviderBadge(provider: host.provider, size: TFMetrics.iconTileSize)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(host.displayName).font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(TFColors.textPrimary).lineLimit(1)
                    if isDefault {
                        Text(L("imageHost.settings.default"))
                            .font(.system(size: 10.5, weight: .medium)).foregroundStyle(TFColors.accent)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Capsule().fill(TFColors.accent.opacity(0.12)))
                    }
                    if host.linkKind == .presigned {
                        Text(L("imageHost.settings.presignedTag"))
                            .font(.system(size: 10.5, weight: .medium)).foregroundStyle(TFColors.textSecondary)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Capsule().fill(Color.primary.opacity(0.07)))
                    }
                }
                Text("\(host.summary) · \(host.addressSummary)")
                    .font(.system(size: 11.5)).foregroundStyle(TFColors.textSecondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            status(for: host)
            TFMenuButton(title: L("imageHost.settings.more"), systemImage: "ellipsis", kind: .plain, iconOnly: true,
                         actions: menu(for: host, isDefault: isDefault),
                         identifier: "imageHost.settings.menu.\(host.id.uuidString)")
        }
        .padding(.horizontal, 14)
        .frame(minHeight: TFMetrics.formRowMinHeight)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.edit(host.id) }
    }

    @ViewBuilder
    private func status(for host: ImageHost) -> some View {
        switch model.rowTests[host.id] ?? .idle {
        case .testing:
            TFStatusLabel(text: L("imageHost.settings.testing"), level: .accent)
        case let .succeeded(time):
            TFStatusLabel(text: L("imageHost.settings.testPassed", Int(time * 1000)), level: .success)
        case let .failed(message):
            TFStatusLabel(text: L("imageHost.settings.testFailed"), level: .danger).help(message)
        case .idle:
            if let check = host.lastCheck {
                let when = ClipboardEntryFormatter.relativeTime(from: host.lastUsed ?? check.date, to: Date())
                TFStatusLabel(text: L(check.succeeded ? "imageHost.settings.lastOK" : "imageHost.settings.lastFailed",
                                      when),
                              level: check.succeeded ? .success : .warning)
            } else {
                TFStatusLabel(text: L("imageHost.settings.untested"), level: .neutral)
            }
        }
    }

    private func menu(for host: ImageHost, isDefault: Bool) -> [TFMenuAction] {
        [
            .action(L("imageHost.settings.setDefault"), systemImage: "star", isEnabled: !isDefault) {
                model.setDefault(host.id)
            },
            .action(L("imageHost.settings.test"), systemImage: "bolt.horizontal") { model.test(host.id) },
            .action(L("imageHost.settings.edit"), systemImage: "pencil") { model.edit(host.id) },
            .action(L("imageHost.settings.duplicate"), systemImage: "plus.square.on.square") {
                model.duplicate(host.id)
            },
            .separator,
            .action(L("imageHost.settings.delete"), systemImage: "trash", destructive: true) {
                model.confirmDelete(host.id)
            }
        ]
    }
}

/// Adds or edits one host: provider, connection, link type, path and advanced options, with a test.
struct ImageHostEditorSheet: View {
    @ObservedObject var model: ImageHostSettingsModel
    @State private var showsAdvanced = false
    private let labelWidth: CGFloat = 112

    var body: some View {
        if let draft = model.draft {
            content(draft)
        }
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<ImageHostDraft, Value>, fallback: Value) -> Binding<Value> {
        Binding(get: { model.draft?[keyPath: keyPath] ?? fallback },
                set: { model.draft?[keyPath: keyPath] = $0 })
    }

    private func content(_ draft: ImageHostDraft) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L(draft.isNew ? "imageHost.editor.addTitle" : "imageHost.editor.editTitle"))
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(TFColors.textPrimary)
                .padding(.bottom, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    providerGrid(draft)
                    field(L("imageHost.editor.name")) {
                        TextField(draft.host.provider.displayName, text: binding(\.host.name, fallback: ""))
                            .textFieldStyle(TFTextFieldStyle())
                    }
                    connectionFields(draft)
                    TFDivider.form.padding(.vertical, 2)
                    linkFields(draft)
                    field(L("imageHost.editor.path"),
                          hint: L("imageHost.editor.path.preview",
                                  ImageHostPathTemplate.key(draft.host.pathTemplate, date: Date(), ext: "png",
                                                            filename: "screenshot", random: "a1b2c3"))) {
                        TextField(ImageHost.defaultPathTemplate, text: binding(\.host.pathTemplate, fallback: ""))
                            .textFieldStyle(TFTextFieldStyle(monospaced: true))
                    }
                    Text(L("imageHost.editor.path.variables", ImageHostPathTemplate.variables.joined(separator: " ")))
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(TFColors.textTertiary)
                        .padding(.leading, labelWidth + 12)
                        .fixedSize(horizontal: false, vertical: true)
                    advanced(draft)
                    HStack {
                        Text(L("imageHost.editor.makeDefault")).font(.system(size: 12.5))
                            .foregroundStyle(TFColors.textSecondary)
                        Spacer()
                        TFSwitch(title: L("imageHost.editor.makeDefault"),
                                 isOn: binding(\.makeDefault, fallback: false))
                    }
                }
                .padding(.trailing, 6)
            }
            .frame(maxHeight: 470)
            testResult
                .padding(.top, 10)
            footer(draft)
                .padding(.top, 12)
        }
        .padding(22)
        .frame(width: 560)
    }

    /// Where the bucket is and the keys to it.
    @ViewBuilder
    private func connectionFields(_ draft: ImageHostDraft) -> some View {
        field(L("imageHost.editor.endpoint"), required: true,
              error: draft.problems.contains(.endpoint) && !draft.host.endpoint.isEmpty
                  ? L("imageHost.editor.endpoint.invalid") : nil) {
            TextField(draft.host.provider.preset.endpoint.isEmpty ? "https://s3.example.com"
                      : draft.host.provider.preset.endpoint,
                      text: binding(\.host.endpoint, fallback: ""))
                .textFieldStyle(TFTextFieldStyle(monospaced: true))
                .accessibilityIdentifier("imageHost.editor.endpoint")
        }
        HStack(spacing: 12) {
            field(L("imageHost.editor.bucket"), required: true) {
                TextField("my-bucket", text: binding(\.host.bucket, fallback: ""))
                    .textFieldStyle(TFTextFieldStyle(monospaced: true))
                    .accessibilityIdentifier("imageHost.editor.bucket")
            }
            HStack(spacing: 8) {
                Text(L("imageHost.editor.region")).font(.system(size: 12.5))
                    .foregroundStyle(TFColors.textSecondary)
                TextField("us-east-1", text: binding(\.host.region, fallback: ""))
                    .textFieldStyle(TFTextFieldStyle(monospaced: true))
                    .frame(width: 120)
            }
        }
        field(L("imageHost.editor.accessKeyID"), required: true) {
            TextField("AKIA…", text: binding(\.host.accessKeyID, fallback: ""))
                .textFieldStyle(TFTextFieldStyle(monospaced: true))
                .accessibilityIdentifier("imageHost.editor.accessKeyID")
        }
        field(L("imageHost.editor.secret"), required: draft.storedSecretSuffix == nil,
              hint: draft.storedSecretSuffix.map { L("imageHost.editor.secret.stored", "••••" + $0) }
                  ?? L("imageHost.editor.secret.hint")) {
            TFSecureField(placeholder: draft.storedSecretSuffix == nil ? ""
                              : L("imageHost.editor.secret.keep"),
                          text: binding(\.secret, fallback: ""))
                .accessibilityIdentifier("imageHost.editor.secret")
        }
    }

    private func providerGrid(_ draft: ImageHostDraft) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 4)
        return LazyVGrid(columns: columns, spacing: 6) {
            ForEach(ImageHostProvider.allCases, id: \.self) { provider in
                let selected = draft.host.provider == provider
                Button { model.draft?.apply(provider) } label: {
                    HStack(spacing: 6) {
                        ImageHostProviderBadge(provider: provider, size: 20)
                        Text(provider.displayName).font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                            .lineLimit(1).minimumScaleFactor(0.8)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 7).frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(selected ? TFColors.accent.opacity(0.1) : Color.primary.opacity(0.04)))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(selected ? TFColors.accent : TFColors.border, lineWidth: selected ? 1.2 : 0.5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("imageHost.editor.provider.\(provider.rawValue)")
            }
        }
    }

    @ViewBuilder
    private func linkFields(_ draft: ImageHostDraft) -> some View {
        field(L("imageHost.editor.linkKind")) {
            TFSegmentedControl(options: [TFOption(ImageHost.LinkKind.public, L("imageHost.editor.link.public")),
                                         TFOption(ImageHost.LinkKind.presigned, L("imageHost.editor.link.presigned"))],
                               selection: binding(\.host.linkKind, fallback: .public))
        }
        if draft.host.linkKind == .public {
            field(L("imageHost.editor.customDomain"), hint: L("imageHost.editor.customDomain.hint")) {
                TextField("https://img.example.com", text: binding(\.host.customDomain, fallback: ""))
                    .textFieldStyle(TFTextFieldStyle(monospaced: true))
            }
        } else {
            field(L("imageHost.editor.expiry"), hint: L("imageHost.editor.expiry.hint")) {
                TFSegmentedControl(options: ImageHost.presignExpiryChoices.map {
                    TFOption($0, Self.expiryTitle($0))
                }, selection: binding(\.host.presignExpiry, fallback: 604_800))
            }
        }
    }

    static func expiryTitle(_ seconds: TimeInterval) -> String {
        switch seconds {
        case ..<86400: L("imageHost.editor.expiry.hour")
        case ..<604_800: L("imageHost.editor.expiry.day")
        default: L("imageHost.editor.expiry.week")
        }
    }

    private func advanced(_ draft: ImageHostDraft) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { withAnimation(.easeOut(duration: 0.15)) { showsAdvanced.toggle() } } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(showsAdvanced ? 90 : 0))
                    Text(L("imageHost.editor.advanced")).font(.system(size: 12.5, weight: .medium))
                }
                .foregroundStyle(TFColors.textSecondary).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showsAdvanced {
                toggleRow(L("imageHost.editor.pathStyle"), detail: L("imageHost.editor.pathStyle.detail"),
                          isOn: binding(\.host.usesPathStyle, fallback: true))
                toggleRow(L("imageHost.editor.acl"), detail: L("imageHost.editor.acl.detail"),
                          isOn: binding(\.host.setsPublicReadACL, fallback: false))
                field(L("imageHost.editor.cacheControl")) {
                    TextField(ImageHost.defaultCacheControl, text: binding(\.host.cacheControl, fallback: ""))
                        .textFieldStyle(TFTextFieldStyle(monospaced: true))
                }
            }
        }
    }

    private func toggleRow(_ title: String, detail: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12.5)).foregroundStyle(TFColors.textPrimary)
                Text(detail).font(.system(size: 11)).foregroundStyle(TFColors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            TFSwitch(title: title, isOn: isOn)
        }
        .padding(.leading, labelWidth + 12)
    }

    @ViewBuilder
    private var testResult: some View {
        switch model.draftTest {
        case .idle: EmptyView()
        case .testing:
            TFNotice(text: L("imageHost.editor.testing"), tone: .info)
        case let .succeeded(time):
            TFNotice(text: L("imageHost.editor.testPassed", Int(time * 1000)), tone: .success)
                .accessibilityIdentifier("imageHost.editor.testPassed")
        case let .failed(message):
            TFNotice(text: L("imageHost.editor.testFailed", message), tone: .danger)
                .accessibilityIdentifier("imageHost.editor.testFailed")
        }
    }

    private func footer(_ draft: ImageHostDraft) -> some View {
        HStack(spacing: 8) {
            TFButton(title: L("imageHost.editor.test"), systemImage: "bolt.horizontal",
                     isLoading: model.draftTest == .testing) { model.testDraft() }
                .disabled(!draft.canSave)
                .accessibilityIdentifier("imageHost.editor.test")
            Spacer()
            TFButton(title: L("imageHost.editor.cancel")) { model.cancelDraft() }
                .keyboardShortcut(.cancelAction)
            TFButton(title: L("imageHost.editor.save"), kind: .primary) { model.saveDraft() }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!draft.canSave)
                .accessibilityIdentifier("imageHost.editor.save")
        }
    }

    private func field<Content: View>(_ label: String, required: Bool = false, error: String? = nil,
                                      hint: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            HStack(spacing: 2) {
                Text(label).font(.system(size: 12.5)).foregroundStyle(TFColors.textSecondary)
                if required { Text("*").font(.system(size: 12.5)).foregroundStyle(TFColors.danger) }
            }
            .frame(width: labelWidth, alignment: .trailing)
            VStack(alignment: .leading, spacing: 4) {
                content()
                if let error {
                    TFFieldMessage(text: error)
                } else if let hint {
                    TFFieldMessage(text: hint, tone: .hint)
                }
            }
        }
    }
}
