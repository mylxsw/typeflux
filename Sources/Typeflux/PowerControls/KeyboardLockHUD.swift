import AppKit
import Combine
import SwiftUI

/// While the keyboard is locked: a bar at the bottom of the screen with the time left, the
/// keys stopped so far and an Unlock button for the pointer. It never takes focus.
@MainActor
final class KeyboardLockHUDController {
    static let identifier = NSUserInterfaceItemIdentifier("typeflux.keyboardLock.hud")

    private let service: KeyboardLockService
    private var panel: NSPanel?
    private var subscription: AnyCancellable?
    private var resizing: AnyCancellable?
    /// Where the bar's centre sits, so it grows to both sides.
    private var centerX: CGFloat = 0

    init(service: KeyboardLockService) {
        self.service = service
    }

    func start() {
        subscription = service.$session
            .map { $0 != nil }
            .removeDuplicates()
            .sink { [weak self] locked in
                if locked { self?.show() } else { self?.hide() }
            }
    }

    func stop() {
        subscription = nil
        hide()
    }

    /// Grows or shrinks the bar around its content, keeping it centred where it is. The detail line
    /// gets longer once keys are stopped, and a bar sized only when it appeared would squeeze the
    /// Unlock button out of sight.
    func fitToContent() {
        guard let panel, let content = panel.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        let frame = NSRect(x: (centerX - size.width / 2).rounded(), y: panel.frame.minY,
                           width: size.width, height: size.height)
        guard frame != panel.frame else { return }
        panel.setFrame(frame, display: true)
    }

    var isVisible: Bool { panel?.isVisible == true }

    private func show() {
        hide()
        let hosting = NSHostingView(rootView: KeyboardLockHUDView(service: service) { [weak service] in
            service?.unlock(.manual)
        })
        let size = hosting.fittingSize
        let panel = KeyboardLockHUDPanel(contentRect: NSRect(origin: .zero, size: size),
                                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.identifier = Self.identifier
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.contentView = hosting
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: (frame.midX - size.width / 2).rounded(), y: frame.minY + 48))
        }
        centerX = panel.frame.minX + size.width / 2
        panel.orderFrontRegardless()
        self.panel = panel
        // `$session` publishes before SwiftUI redraws, so measure on the next turn of the run loop.
        resizing = service.$session
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.fitToContent() }
    }

    private func hide() {
        resizing = nil
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
    }
}

/// Clicks reach the Unlock button without making Typeflux the active app.
private final class KeyboardLockHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

struct KeyboardLockHUDView: View {
    @ObservedObject var service: KeyboardLockService
    var onUnlock: () -> Void

    /// How long the "keys are locked" note stays after a stopped key.
    static let noticeDuration: TimeInterval = 1.6

    var body: some View {
        TimelineView(.periodic(from: .now, by: service.session?.escapeHeldSince == nil ? 0.5 : 0.05)) { context in
            content(at: context.date)
        }
    }

    private func content(at date: Date) -> some View {
        let session = service.session
        let progress = service.escapeProgress(at: date)
        let noticing = session?.lastBlockedAt.map { date.timeIntervalSince($0) < Self.noticeDuration } == true
        return VStack(spacing: 8) {
            Text(progress > 0 ? L("power.keyboardLock.hud.escapeHolding")
                : PowerControlPreferences.current.keyboardLockEscapeUnlocks
                ? L("power.keyboardLock.hud.notice") : L("power.keyboardLock.hud.noticeNoEscape"))
                .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 10).frame(height: 22)
                .background(Color.orange.opacity(0.92), in: Capsule())
                .opacity(noticing || progress > 0 ? 1 : 0)
                .animation(.easeOut(duration: 0.2), value: noticing || progress > 0)
                .accessibilityHidden(!(noticing || progress > 0))
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.orange)
                    Image(systemName: "lock.fill").font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                    if progress > 0 {
                        Circle().trim(from: 0, to: progress)
                            .stroke(Color.white, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .rotationEffect(.degrees(-90)).padding(3)
                    }
                }
                .frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("power.keyboardLock.hud.title")).font(.system(size: 13.5, weight: .bold))
                    Text(detail(session, at: date)).font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.72))
                }
                .foregroundStyle(.white)
                .fixedSize()
                Button(action: onUnlock) {
                    Text(L("power.keyboardLock.unlock")).font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(Color.black.opacity(0.85))
                        .padding(.horizontal, 14).frame(height: 30)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityIdentifier("power.keyboardLock.unlock")
            }
            .padding(.leading, 12).padding(.trailing, 10).padding(.vertical, 10)
            .background(PowerControlHUDMaterial().clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.14)))
        }
        .padding(16)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("power.keyboardLock.hud")
    }

    private func detail(_ session: KeyboardLockSession?, at date: Date) -> String {
        guard let session else { return "" }
        let blocked = L("power.keyboardLock.hud.blocked", session.blockedKeys)
        guard let remaining = session.remaining(at: date) else {
            return L("power.keyboardLock.hud.untilUnlocked") + " · " + blocked
        }
        return L("power.keyboardLock.hud.remaining", PowerControlDuration.countdown(remaining)) + " · " + blocked
    }
}

/// The dark translucent material behind the power control HUDs.
struct PowerControlHUDMaterial: NSViewRepresentable {
    func makeNSView(context _: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_: NSVisualEffectView, context _: Context) {}
}
