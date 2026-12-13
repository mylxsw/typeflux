import AppKit
import SwiftUI

/// A short message at the bottom of the screen with the pointer: "Copied",
/// "Saved to Desktop · Show in Finder". It takes no focus and goes away by itself.
@MainActor
final class ScreenshotToastController: ScreenshotToastPresenting {
    struct Content: Equatable {
        var message: String
        var symbol: String
        var isError = false
        /// "Show in Finder" reveals this file.
        var revealURL: URL?
        /// "Edit" opens this file in the editor.
        var editURL: URL?
        var duration: TimeInterval = 2
    }

    private(set) var panel: NSPanel?
    private(set) var content: Content?
    private var hideWork: DispatchWorkItem?
    private let reveal: (URL) -> Void
    /// "Edit" in a saved notice: open the file in the editor.
    var onEdit: ((URL) -> Void)?

    init(reveal: @escaping (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }) {
        self.reveal = reveal
    }

    static func content(for toast: ScreenshotToast) -> Content {
        switch toast {
        case .copied:
            Content(message: L("screenshot.toast.copied"), symbol: "doc.on.clipboard")
        case let .saved(url):
            Content(message: L("screenshot.toast.saved", url.deletingLastPathComponent().lastPathComponent),
                    symbol: "checkmark.circle", revealURL: url, editURL: url, duration: 4)
        case let .replaced(url):
            Content(message: L("screenshot.toast.replaced"), symbol: "checkmark.circle", revealURL: url, duration: 4)
        case .imageUnreadable:
            Content(message: L("screenshot.toast.imageUnreadable"), symbol: "exclamationmark.triangle",
                    isError: true, duration: 4)
        case .imageTooLarge:
            Content(message: L("screenshot.toast.imageTooLarge"), symbol: "exclamationmark.triangle",
                    isError: true, duration: 4)
        case .stitchFull:
            Content(message: L("screenshot.toast.stitchFull", ScreenshotStitchModel.maxItems),
                    symbol: "square.stack", isError: true, duration: 3)
        case let .followUpSaved(url):
            Content(message: L("feature.screenshotSaved"), symbol: "exclamationmark.triangle",
                    isError: true, revealURL: url, duration: 8)
        case let .savedAsCopy(reason):
            Content(message: L("screenshot.toast.savedAsCopy", reason), symbol: "exclamationmark.triangle",
                    isError: true, duration: 5)
        case let .colorCopied(hex):
            Content(message: L("screenshot.toast.colorCopied", hex), symbol: "eyedropper")
        case .busy:
            Content(message: L("screenshot.toast.busy"), symbol: "hourglass")
        case .recordingBusy:
            Content(message: L("screenshot.toast.recordingBusy"), symbol: "record.circle", duration: 4)
        case .captureTimedOut:
            Content(message: L("screenshot.toast.captureTimedOut"), symbol: "exclamationmark.triangle",
                    isError: true, duration: 5)
        case .displayUnavailable:
            Content(message: L("screenshot.toast.displayUnavailable"), symbol: "exclamationmark.triangle",
                    isError: true, duration: 5)
        case .scrollLimitReached:
            Content(message: L("screenshot.toast.scrollLimit"), symbol: "ruler", duration: 3)
        case .scrollUnavailable:
            Content(message: L("screenshot.toast.scrollUnavailable"), symbol: "arrow.up.arrow.down",
                    isError: true, duration: 3)
        case .scrollInterrupted:
            Content(message: L("screenshot.toast.scrollInterrupted"), symbol: "exclamationmark.triangle",
                    isError: true, duration: 4)
        case .failed:
            Content(message: L("screenshot.toast.failed"), symbol: "exclamationmark.triangle", isError: true,
                    duration: 4)
        }
    }

    func show(_ toast: ScreenshotToast) {
        let content = Self.content(for: toast)
        self.content = content
        let panel = panel ?? makePanel()
        self.panel = panel
        let edit: (() -> Void)? = content.editURL.flatMap { url in
            onEdit.map { onEdit in { [weak self] in
                self?.hide()
                onEdit(url)
            } }
        }
        let host = ScreenshotToastHostingView(rootView: ScreenshotToastView(content: content, onReveal: { [weak self] in
            if let url = content.revealURL { self?.reveal(url) }
            self?.hide()
        }, onEdit: edit).screenshotAppearance())
        panel.contentView = host
        let size = host.fittingSize
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 800, height: 600)
        panel.setFrame(CGRect(x: area.midX - size.width / 2, y: area.minY + 72, width: size.width, height: size.height),
                       display: true)
        panel.orderFrontRegardless()
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + content.duration, execute: work)
    }

    func hide() {
        hideWork?.cancel()
        hideWork = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        content = nil
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                            defer: true)
        // Above the screenshot overlay, so a picked color's notice shows over it.
        panel.identifier = ScreenshotCaptureWindowPolicy.toastIdentifier
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        return panel
    }
}

struct ScreenshotToastView: View {
    @Environment(\.interfaceStyle) private var style
    let content: ScreenshotToastController.Content
    let onReveal: () -> Void
    var onEdit: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: content.symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(content.isError ? Color.orange : Color(nsColor: ScreenshotOverlayChromeView.accent))
            Text(content.message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(style == .classic ? Color.white : StudioTheme.textPrimary)
                .lineLimit(2)
                .frame(maxWidth: 420, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            if let onEdit {
                Button(L("screenshot.toast.edit"), action: onEdit)
                    .buttonStyle(.link)
                    .font(.system(size: 13, weight: .medium))
                    .accessibilityIdentifier("screenshot.toast.edit")
            }
            if content.revealURL != nil {
                Button(L("screenshot.toast.showInFinder"), action: onReveal)
                    .buttonStyle(.link)
                    .font(.system(size: 13, weight: .medium))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .screenshotSurface(corner: 12, elevation: nil, placement: .floating, classicFill: .black)
        .fixedSize()
    }
}

/// Toasts stay non-key, but their actions must respond to the first click.
final class ScreenshotToastHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
