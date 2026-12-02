import AppKit
import SwiftUI

/// A short system-style square in the middle of the screen confirming a switch, as the volume HUD does.
@MainActor
enum PowerControlToast {
    struct Content: Equatable {
        var symbol: String
        var title: String
        var subtitle: String
    }

    static let identifier = NSUserInterfaceItemIdentifier("typeflux.powerControl.toast")
    static let visibleDuration: TimeInterval = 1.3
    private static var panel: NSPanel?
    private static var dismissal: Task<Void, Never>?

    static func show(_ content: Content) {
        dismissal?.cancel()
        panel?.orderOut(nil)
        panel = nil
        let hosting = NSHostingView(rootView: PowerControlToastView(content: content))
        let size = NSSize(width: 200, height: 200)
        hosting.frame = NSRect(origin: .zero, size: size)
        let panel = NSPanel(contentRect: hosting.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.identifier = identifier
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.contentView = hosting
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let frame = screen?.frame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.minY + frame.height * 0.3))
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        Self.panel = panel
        dismissal = Task { @MainActor in
            try? await Task.sleep(for: .seconds(visibleDuration))
            guard !Task.isCancelled else { return }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.25
                panel.animator().alphaValue = 0
            }, completionHandler: {
                Task { @MainActor in
                    // A newer toast took the place of this one: leave it be.
                    guard Self.panel === panel else { return }
                    panel.orderOut(nil)
                    Self.panel = nil
                }
            })
        }
    }
}

struct PowerControlToastView: View {
    var content: PowerControlToast.Content

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: content.symbol).font(.system(size: 54, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .frame(height: 70)
            Text(content.title).font(.system(size: 15, weight: .bold)).multilineTextAlignment(.center)
            Text(content.subtitle).font(.system(size: 12).monospacedDigit()).foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(.white)
        .padding(16)
        .frame(width: 200, height: 200)
        .background(PowerControlHUDMaterial().clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous)))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("power.toast")
    }
}
