import CoreGraphics
import Foundation

struct ScreenCaptureRequest: Equatable {
    enum Displays: Equatable {
        case all
        /// The display with this ID, or the first display when it is missing or nil.
        case preferred(CGDirectDisplayID?)
    }

    enum Resolution: Equatable {
        /// One image pixel per display pixel.
        case native
        /// The display's point size scaled down so the longer side fits.
        case fitting(maxDimension: Int)
    }

    enum WindowExclusion: Equatable {
        /// Automatic AI screen context omits the app's own UI.
        case ownApplication
        /// Explicit screenshots keep app pages and omit only capture controls.
        case screenshotControls
    }

    var displays: Displays = .all
    var resolution: Resolution = .native
    var includesWindows = true
    var windowExclusion: WindowExclusion = .ownApplication
}

enum ScreenCaptureError: Error, Equatable {
    case permissionDenied
    /// No display to capture, or the system returned no usable image.
    case unavailable
}

protocol ScreenCapturing {
    var recoveryCapturer: any ScreenCapturing { get }
    /// Captures the requested displays at once. Never asks for Screen Recording access:
    /// throws `permissionDenied` instead, so a prompt only follows an explicit user action.
    func snapshot(_ request: ScreenCaptureRequest) async throws -> ScreenSnapshot
    func progressiveSnapshot(preferredDisplayID: CGDirectDisplayID?,
                             expectedDisplayIDs: [CGDirectDisplayID],
                             receive: @escaping @MainActor (ScreenSnapshot) -> Void) async throws -> ScreenSnapshot
}

extension ScreenCapturing {
    var recoveryCapturer: any ScreenCapturing { self }

    func progressiveSnapshot(preferredDisplayID: CGDirectDisplayID?,
                             expectedDisplayIDs: [CGDirectDisplayID],
                             receive: @escaping @MainActor (ScreenSnapshot) -> Void) async throws -> ScreenSnapshot {
        let result = try await snapshot(.init(windowExclusion: .screenshotControls))
        try Task.checkCancellation()
        await receive(result)
        return result
    }
}

/// Freezes displays and lists windows through `ScreenCaptureContent`, applying the same
/// exclusion policy to the pixels and selectable windows.
struct ScreenCaptureService: ScreenCapturing {
    private let permission: any ScreenCapturePermissionProviding
    private let loadContent: () async throws -> ScreenCaptureContent
    private var loadDirectContent: (() async throws -> ScreenCaptureContent)?
    private let ownProcessID: pid_t
    private let captureControlWindowIDs: @MainActor () -> [CGWindowID]

    // Avoid repeating a stalled direct capture on macOS 26. The filtered
    // backend still applies the current screenshot window exclusions.
    var recoveryCapturer: any ScreenCapturing {
        var copy = self
        copy.loadDirectContent = nil
        return copy
    }

    init(permission: any ScreenCapturePermissionProviding = ScreenCapturePermission.live,
         ownProcessID: pid_t = ProcessInfo.processInfo.processIdentifier,
         captureControlWindowIDs: @escaping @MainActor () -> [CGWindowID] = ScreenshotCaptureWindowPolicy.excludedWindowIDs,
         loadDirectContent: (() async throws -> ScreenCaptureContent)? = nil,
         loadContent: (() async throws -> ScreenCaptureContent)? = nil) {
        self.permission = permission
        self.ownProcessID = ownProcessID
        self.captureControlWindowIDs = captureControlWindowIDs
        self.loadContent = loadContent ?? ScreenCaptureContent.system
        self.loadDirectContent = loadDirectContent
        if loadContent == nil, loadDirectContent == nil, #available(macOS 26.0, *) {
            self.loadDirectContent = ScreenCaptureContent.direct
        }
    }

    func snapshot(_ request: ScreenCaptureRequest) async throws -> ScreenSnapshot {
        try await snapshot(request, preferredDisplayID: nil, expectedDisplayIDs: [], receive: nil)
    }

    func progressiveSnapshot(preferredDisplayID: CGDirectDisplayID?,
                             expectedDisplayIDs: [CGDirectDisplayID],
                             receive: @escaping @MainActor (ScreenSnapshot) -> Void) async throws -> ScreenSnapshot {
        try await snapshot(.init(windowExclusion: .screenshotControls),
                           preferredDisplayID: preferredDisplayID, expectedDisplayIDs: expectedDisplayIDs, receive: receive)
    }

    private func snapshot(_ request: ScreenCaptureRequest, preferredDisplayID: CGDirectDisplayID?,
                          expectedDisplayIDs: [CGDirectDisplayID],
                          receive: (@MainActor (ScreenSnapshot) -> Void)?) async throws -> ScreenSnapshot {
        try Task.checkCancellation()
        guard permission.isGranted else { throw ScreenCaptureError.permissionDenied }
        let controls = request.windowExclusion == .screenshotControls ? await captureControlWindowIDs() : []
        try Task.checkCancellation()
        let useDirect = request.windowExclusion == .screenshotControls && controls.isEmpty && loadDirectContent != nil
        let content: ScreenCaptureContent
        do {
            content = try await measuredContent(direct: useDirect)
        } catch {
            try Task.checkCancellation()
            guard useDirect, let receive else { throw error }
            content = try await measuredContent(direct: false)
            return try await progressiveCapture(content, preferredDisplayID: preferredDisplayID,
                                                expectedDisplayIDs: expectedDisplayIDs,
                                                excluded: [], allowFallback: false, receive: receive)
        }
        try Task.checkCancellation()
        let excludedWindows: [CGWindowID]
        switch request.windowExclusion {
        case .ownApplication:
            excludedWindows = content.windows.filter { $0.processID == ownProcessID }.map(\.id)
        case .screenshotControls:
            let controls = Set(controls)
            try Task.checkCancellation()
            excludedWindows = content.windows.filter {
                $0.processID == ownProcessID && controls.contains($0.id)
            }.map(\.id)
        }
        if let receive {
            return try await progressiveCapture(content, preferredDisplayID: preferredDisplayID,
                                                expectedDisplayIDs: expectedDisplayIDs,
                                                excluded: excludedWindows, allowFallback: useDirect, receive: receive)
        }
        let displays = Self.displays(content.displays, matching: request.displays)
        guard !displays.isEmpty else { throw ScreenCaptureError.unavailable }
        let images = try await withThrowingTaskGroup(of: (Int, CGImage).self) { group in
            for (index, display) in displays.enumerated() {
                try Task.checkCancellation()
                let size = ScreenCaptureGeometry.pixelSize(pointSize: display.frame.size, scale: display.scale,
                                                           resolution: request.resolution)
                group.addTask {
                    try Task.checkCancellation()
                    let captured = try await Self.capture(content, display: display, excluded: excludedWindows,
                                                          size: size, index: index + 1, count: displays.count)
                    try Task.checkCancellation()
                    // The macOS 13 fallback always returns native pixels.
                    ShortcutLatency.record(.imageResizeStarted, itemIndex: index + 1, itemCount: displays.count)
                    defer { ShortcutLatency.record(.imageResizeFinished, itemIndex: index + 1, itemCount: displays.count) }
                    guard let image = ScreenCaptureGeometry.resized(captured, to: size) else {
                        throw ScreenCaptureError.unavailable
                    }
                    return (index, image)
                }
            }
            var images = [CGImage?](repeating: nil, count: displays.count)
            for try await (index, image) in group { images[index] = image }
            return images.compactMap { $0 }
        }
        try Task.checkCancellation()
        let snapshot = ScreenSnapshot(
            displays: zip(displays, images).map { display, image in
                ScreenSnapshot.Display(id: display.id, frame: display.frame, scale: display.scale, image: image)
            },
            windows: request.includesWindows ? (content.latestWindows?() ?? content.windows).filter { !excludedWindows.contains($0.id) } : []
        )
        ShortcutLatency.record(.captureAssembled)
        return snapshot
    }

    private func progressiveCapture(_ content: ScreenCaptureContent, preferredDisplayID: CGDirectDisplayID?,
                                    expectedDisplayIDs: [CGDirectDisplayID],
                                    excluded: [CGWindowID], allowFallback: Bool,
                                    receive: @MainActor (ScreenSnapshot) -> Void) async throws -> ScreenSnapshot {
        // Capture the displays present at invocation, even if the first backend omits some.
        var ids = expectedDisplayIDs.isEmpty ? content.displays.map(\.id) : expectedDisplayIDs
        if let preferredDisplayID {
            ids.insert(preferredDisplayID, at: 0)
        }
        var seen = Set<CGDirectDisplayID>()
        ids = ids.filter { $0 != kCGNullDirectDisplay && seen.insert($0).inserted }
        var captured: [ScreenSnapshot.Display] = []
        var firstError: Error?
        var excludedWindowIDs = Set(excluded)
        func windows() -> [ScreenSnapshot.Window] {
            (content.latestWindows?() ?? content.windows).filter { !excludedWindowIDs.contains($0.id) }
        }

        func captureDisplays(_ targets: [CGDirectDisplayID], from source: ScreenCaptureContent,
                             excluding windowsToExclude: [CGWindowID]) async throws -> [CGDirectDisplayID] {
            var failures: [CGDirectDisplayID] = []
            for id in targets {
                try Task.checkCancellation()
                do {
                    let index = (ids.firstIndex(of: id) ?? 0) + 1
                    let value = try await Self.captureDisplay(id, from: source, excluding: windowsToExclude,
                                                              index: index, count: ids.count)
                    captured.append(value)
                    await receive(ScreenSnapshot(displays: [value], windows: windows()))
                } catch {
                    try Task.checkCancellation()
                    firstError = firstError ?? error
                    failures.append(id)
                }
            }
            return failures
        }

        // Publish working displays before waiting on enumeration or retrying failed targets.
        var failed = try await captureDisplays(ids, from: content, excluding: excluded)
        if allowFallback, !failed.isEmpty {
            do {
                let fallback = try await measuredContent(direct: false)
                let controls = Set(await captureControlWindowIDs())
                let fallbackExclusions = fallback.windows.filter {
                    $0.processID == ownProcessID && controls.contains($0.id)
                }.map(\.id)
                excludedWindowIDs.formUnion(fallbackExclusions)
                failed = try await captureDisplays(failed, from: fallback, excluding: fallbackExclusions)
            } catch {
                try Task.checkCancellation()
            }
        }
        try Task.checkCancellation()
        guard !captured.isEmpty else { throw firstError ?? ScreenCaptureError.unavailable }
        return ScreenSnapshot(displays: captured, windows: windows(), failedDisplayIDs: failed)
    }

    private static func captureDisplay(_ id: CGDirectDisplayID, from source: ScreenCaptureContent,
                                       excluding excludedWindows: [CGWindowID], index: Int,
                                       count: Int) async throws -> ScreenSnapshot.Display {
        guard let display = source.displays.first(where: { $0.id == id }) else {
            throw ScreenCaptureError.unavailable
        }
        let size = ScreenCaptureGeometry.pixelSize(pointSize: display.frame.size, scale: display.scale,
                                                   resolution: .native)
        let raw = try await capture(source, display: display, excluded: excludedWindows, size: size,
                                    index: index, count: count)
        try Task.checkCancellation()
        guard let image = ScreenCaptureGeometry.resized(raw, to: size) else {
            throw ScreenCaptureError.unavailable
        }
        return .init(id: id, frame: display.frame, scale: display.scale, image: image)
    }

    private func measuredContent(direct: Bool) async throws -> ScreenCaptureContent {
        ShortcutLatency.record(.contentLoadStarted)
        defer { ShortcutLatency.record(.contentLoadFinished) }
        if direct, let loadDirectContent {
            ShortcutLatency.record(.directCaptureSelected)
            return try await loadDirectContent()
        }
        return try await loadContent()
    }

    private static func capture(_ content: ScreenCaptureContent, display: ScreenCaptureContent.Display,
                                excluded: [CGWindowID], size: ScreenPixelSize, index: Int, count: Int) async throws -> CGImage {
        ShortcutLatency.record(.displayCaptureStarted, itemIndex: index, itemCount: count)
        defer { ShortcutLatency.record(.displayCaptureFinished, itemIndex: index, itemCount: count) }
        return try await content.capture(display, excluded, size)
    }

    static func displays(_ displays: [ScreenCaptureContent.Display],
                         matching selection: ScreenCaptureRequest.Displays) -> [ScreenCaptureContent.Display] {
        switch selection {
        case .all:
            return displays
        case let .preferred(id):
            return [displays.first { $0.id == id } ?? displays.first].compactMap { $0 }
        }
    }
}
