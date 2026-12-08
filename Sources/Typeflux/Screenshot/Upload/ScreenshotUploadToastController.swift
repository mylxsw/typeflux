import AppKit
import Combine
import ImageIO
import SwiftUI

/// The upload cards at the bottom of the screen: progress with a cancel button, then the link with a format
/// switch, or the reason it failed with ways out. Successful cards go away after a few seconds unless the
/// pointer is on them; failed ones stay until the user acts.
@MainActor
final class ScreenshotUploadToastController {
    static let successDuration: TimeInterval = 6
    static let maximumVisibleJobs = 3

    private let service: ImageHostUploadService
    private let openURL: (URL) -> Void
    private let reveal: (URL) -> Void
    private(set) var panel: NSPanel?
    private var subscription: AnyCancellable?
    private var hideWork: [UUID: DispatchWorkItem] = [:]
    private var hovered = false
    private var screenFrame: CGRect?
    /// Decoded once per job: a full screenshot is too big to decode on every progress tick.
    private var thumbnails: [UUID: NSImage] = [:]
    /// How long a successful card stays; tests shorten it.
    var hideDelay = ScreenshotUploadToastController.successDuration

    init(service: ImageHostUploadService, openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) },
         reveal: @escaping (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }) {
        self.service = service
        self.openURL = openURL
        self.reveal = reveal
        subscription = service.$jobs.receive(on: DispatchQueue.main).sink { [weak self] jobs in
            MainActor.assumeIsolated { self?.update(jobs) }
        }
    }

    /// The jobs on screen, newest last.
    static func visibleJobs(_ jobs: [ImageHostUploadJob]) -> [ImageHostUploadJob] {
        Array(jobs.filter { $0.state != .cancelled }.suffix(maximumVisibleJobs))
    }

    private func update(_ jobs: [ImageHostUploadJob]) {
        for job in jobs {
            switch job.state {
            case .cancelled:
                service.dismiss(job.id)
                return
            case .succeeded:
                if hideWork[job.id] == nil, !hovered { scheduleHide(job.id) }
            case .uploading, .failed:
                hideWork.removeValue(forKey: job.id)?.cancel()
            }
        }
        let visible = Self.visibleJobs(jobs)
        thumbnails = thumbnails.filter { id, _ in visible.contains { $0.id == id } }
        for job in visible where thumbnails[job.id] == nil {
            thumbnails[job.id] = Self.thumbnail(of: job.png)
        }
        guard !visible.isEmpty else {
            panel?.orderOut(nil)
            panel?.contentView = nil
            screenFrame = nil
            return
        }
        let panel = panel ?? makePanel()
        self.panel = panel
        let view = ScreenshotUploadToastStack(
            jobs: visible, thumbnails: thumbnails, hosts: service.hostSettings.hosts,
            action: { [weak self] action in self?.perform(action) },
            onHover: { [weak self] inside in self?.setHovered(inside) }
        ).screenshotAppearance()
        if let host = panel.contentView as? ScreenshotToastHostingView<AnyView> {
            host.rootView = AnyView(view)
        } else {
            panel.contentView = ScreenshotToastHostingView(rootView: AnyView(view))
        }
        let size = panel.contentView?.fittingSize ?? .zero
        // Stay on the screen the first card appeared on, even if the pointer moves.
        let pointerScreen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
        let area = screenFrame ?? (pointerScreen ?? NSScreen.main)?
            .visibleFrame ?? CGRect(x: 0, y: 0, width: 800, height: 600)
        screenFrame = area
        panel.setFrame(CGRect(x: area.midX - size.width / 2, y: area.minY + 72, width: size.width,
                              height: size.height), display: true)
        panel.orderFrontRegardless()
    }

    enum Action {
        case cancel(UUID), dismiss(UUID), retry(UUID, host: UUID?), format(UUID, UploadLinkFormat)
        case open(UUID), saveLocally(UUID), reveal(URL), settings(UUID)
    }

    func perform(_ action: Action) {
        switch action {
        case let .cancel(id): service.cancel(id)
        case let .dismiss(id): service.dismiss(id)
        case let .retry(id, host): service.retry(id, on: host)
        case let .format(id, format): service.copy(id, as: format)
        case let .open(id):
            guard let job = service.jobs.first(where: { $0.id == id }),
                  case let .succeeded(url, _) = job.state, let link = URL(string: url) else { return }
            openURL(link)
        case let .saveLocally(id):
            service.saveLocally(id)
        case let .reveal(url):
            reveal(url)
        case let .settings(id):
            service.dismiss(id)
            service.openSettings()
        }
    }

    func setHovered(_ inside: Bool) {
        guard hovered != inside else { return }
        hovered = inside
        if inside {
            hideWork.values.forEach { $0.cancel() }
            hideWork.removeAll()
        } else {
            for job in service.jobs where job.link != nil { scheduleHide(job.id) }
        }
    }

    private func scheduleHide(_ id: UUID) {
        hideWork[id]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.hideWork[id] = nil
            self?.service.dismiss(id)
        }
        hideWork[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + hideDelay, execute: work)
    }

    static func thumbnail(of png: Data, edge: Int = 120) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: edge,
                  kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                            defer: true)
        panel.identifier = ScreenshotCaptureWindowPolicy.toastIdentifier
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        return panel
    }
}

/// Up to three upload cards, oldest on top.
struct ScreenshotUploadToastStack: View {
    let jobs: [ImageHostUploadJob]
    let thumbnails: [UUID: NSImage]
    let hosts: [ImageHost]
    let action: (ScreenshotUploadToastController.Action) -> Void
    let onHover: (Bool) -> Void

    var body: some View {
        VStack(spacing: 8) {
            ForEach(jobs) { job in
                ScreenshotUploadToastCard(job: job, thumbnail: thumbnails[job.id],
                                          otherHosts: hosts.filter { $0.id != job.hostID },
                                          action: action)
            }
        }
        .padding(12)
        .onHover(perform: onHover)
        .fixedSize()
    }
}

struct ScreenshotUploadToastCard: View {
    @Environment(\.interfaceStyle) private var style
    let job: ImageHostUploadJob
    let thumbnail: NSImage?
    let otherHosts: [ImageHost]
    let action: (ScreenshotUploadToastController.Action) -> Void

    static let width: CGFloat = 400

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            thumbnailView
            VStack(alignment: .leading, spacing: 6) {
                header
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .frame(width: Self.width)
        .screenshotSurface(corner: 12, elevation: nil, placement: .floating, classicFill: .black)
        .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
        .accessibilityElement(children: .contain)
    }

    private var primary: Color { style == .classic ? .white : StudioTheme.textPrimary }
    private var secondary: Color { style == .classic ? .white.opacity(0.7) : StudioTheme.textSecondary }

    private var thumbnailView: some View {
        Group {
            if let image = thumbnail {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Color.gray.opacity(0.2)
            }
        }
        .frame(width: 52, height: 52)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            ImageHostProviderBadge(provider: job.provider, size: 18).offset(x: 5, y: 5)
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            statusIcon
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(title)
            Spacer(minLength: 4)
            closeButton
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch job.state {
        case .uploading: ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 14, height: 14)
        case .succeeded: Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.green)
        case .failed, .cancelled: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.orange)
        }
    }

    private var title: String {
        switch job.state {
        case .uploading: L("imageHost.toast.uploading", job.hostName)
        case .succeeded: L("imageHost.toast.uploaded", job.hostName, job.format.title)
        case .failed, .cancelled: L("imageHost.toast.failed", job.hostName.isEmpty ? "—" : job.hostName)
        }
    }

    private var closeButton: some View {
        Button {
            if case .uploading = job.state { action(.cancel(job.id)) } else { action(.dismiss(job.id)) }
        } label: {
            Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(secondary)
                .frame(width: 18, height: 18).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(job.isFinished ? L("imageHost.toast.close") : L("imageHost.toast.cancel"))
        .accessibilityIdentifier("imageHost.toast.close")
    }

    @ViewBuilder
    private var content: some View {
        switch job.state {
        case let .uploading(progress):
            HStack(spacing: 8) {
                ProgressView(value: max(0.02, progress)).progressViewStyle(.linear)
                Text(verbatim: "\(Int(progress * 100))%")
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(secondary)
                    .frame(width: 36, alignment: .trailing)
            }
            Text(ByteCountFormatter.string(fromByteCount: Int64(job.png.count), countStyle: .file))
                .font(.system(size: 11)).foregroundStyle(secondary)
        case let .succeeded(_, expiresAt):
            Text(job.link ?? "")
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(secondary)
                .lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled)
            HStack(spacing: 8) {
                formatPicker
                Spacer(minLength: 0)
                Button(L("imageHost.toast.open")) { action(.open(job.id)) }
                    .buttonStyle(.link).font(.system(size: 12, weight: .medium))
            }
            if let expiresAt {
                Text(L("imageHost.toast.expires", Self.expiry(expiresAt)))
                    .font(.system(size: 11)).foregroundStyle(secondary)
            }
        case let .failed(error):
            Text(error.message).font(.system(size: 12)).foregroundStyle(secondary)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            Text(L("imageHost.toast.clipboardUnchanged")).font(.system(size: 11)).foregroundStyle(secondary)
            failureActions(error)
        case .cancelled:
            EmptyView()
        }
    }

    private var formatPicker: some View {
        HStack(spacing: 0) {
            ForEach(UploadLinkFormat.allCases, id: \.self) { format in
                let selected = format == job.format
                Button { action(.format(job.id, format)) } label: {
                    Text(format.title)
                        .font(.system(size: 11, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? primary : secondary)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(selected ? Color.primary.opacity(0.14) : .clear,
                                    in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("imageHost.toast.format.\(format.rawValue)")
            }
        }
        .padding(2)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func failureActions(_ error: ImageHostError) -> some View {
        HStack(spacing: 12) {
            if error != .noHost {
                Button(L("imageHost.toast.retry")) { action(.retry(job.id, host: nil)) }
                    .accessibilityIdentifier("imageHost.toast.retry")
            }
            if !otherHosts.isEmpty {
                Menu(L("imageHost.toast.otherHost")) {
                    ForEach(otherHosts) { host in
                        Button(host.displayName) { action(.retry(job.id, host: host.id)) }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            if let saved = job.savedLocally {
                Button(L("screenshot.toast.showInFinder")) { action(.reveal(saved)) }
            } else {
                Button(L("imageHost.toast.saveLocally")) { action(.saveLocally(job.id)) }
            }
            if error.needsSettings {
                Button(L("imageHost.toast.settings")) { action(.settings(job.id)) }
            }
        }
        .buttonStyle(.link)
        .font(.system(size: 12, weight: .medium))
    }

    static func expiry(_ date: Date, now: Date = Date()) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        formatter.locale = AppLocalization.shared.locale
        return formatter.localizedString(for: date, relativeTo: now)
    }
}
