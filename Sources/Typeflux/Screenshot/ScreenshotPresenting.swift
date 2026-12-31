import CoreGraphics
import Foundation

enum ScreenshotOutputAction: Equatable {
    case copy
    case save
    /// Save it and put it on the clipboard.
    case copyAndSave
    case record
    /// Keep it above other windows, where the region was.
    case pin
    /// Hand the image to the launcher: recognize its text, translate it or ask about it.
    case followUp(ScreenshotFollowUp)
    /// Upload it to an image host, the default one when nil, and copy the link.
    case upload(hostID: UUID?)
    /// An opened file: write the edits over it, the old version going to the Trash.
    case replaceOriginal
    /// Put the edited image in the stitch panel.
    case addToStitch
}

/// What happens in the full-screen overlay, reported to the coordinator.
enum ScreenshotOverlayEvent: Equatable {
    /// A region was chosen; the overlay now adjusts it instead of framing a new one.
    case committed
    /// Use the region with its annotations, both in global Quartz points on one display.
    case finish(ScreenshotOutputAction, displayID: CGDirectDisplayID, rect: CGRect,
                annotations: [ScreenshotAnnotation] = [], beautification: ScreenshotBeautification = .init())
    /// Capture the region (global Quartz points) again while it scrolls.
    case scroll(displayID: CGDirectDisplayID, rect: CGRect)
    /// ⇧ while the loupe shows: the color under the pointer, as hex.
    case colorPicked(String)
    case cancelled
    /// Opened from the stitch panel: leave the editor and show the panel again.
    case back
    /// "Add image host" or "Manage image hosts" in the upload menu: close the editor and open Settings.
    case openImageHostSettings
}

/// The frozen displays with the framing interface over them, one panel per display.
@MainActor
protocol ScreenshotOverlayPresenting: AnyObject {
    /// Creates hidden native windows without capturing pixels or taking focus.
    func prewarm()
    func present(_ snapshot: ScreenSnapshot, onEvent: @escaping (ScreenshotOverlayEvent) -> Void)
    func append(_ snapshot: ScreenSnapshot)
    /// Selects the whole display under the pointer.
    func selectFullScreen(displayID: CGDirectDisplayID)
    /// Hands the chosen region to a scrolling capture (`.scroll`), unless something is marked on it.
    func startScrollCapture()
    /// Uses the chosen region as the toolbar would (`.finish`); nothing happens without one.
    func finish(_ action: ScreenshotOutputAction)
    /// Keeps the region and its undo history available while an annotated export is delivered.
    func setExportInProgress(_ inProgress: Bool)
    /// Includes notes recoverable from undo or redo even when the selected output has no footer.
    func hasCounterNoteHistory(displayID: CGDirectDisplayID) -> Bool
    /// Closes every panel and lets go of the frozen images. Safe to call when nothing shows.
    func dismiss()
    /// A processed crop in native pixels, if background removal is active for this region.
    func backgroundRemovedImage(displayID: CGDirectDisplayID, rect: CGRect) -> CGImage?
}

extension ScreenshotOverlayPresenting {
    func prewarm() {}
    func append(_ snapshot: ScreenSnapshot) {}
    func setExportInProgress(_ inProgress: Bool) {}
    func hasCounterNoteHistory(displayID: CGDirectDisplayID) -> Bool { false }
    func backgroundRemovedImage(displayID: CGDirectDisplayID, rect: CGRect) -> CGImage? { nil }
}

/// The short message at the bottom of the screen after a screenshot.
enum ScreenshotToast: Equatable {
    case copied
    case saved(URL)
    case followUpSaved(URL)
    /// Saving failed, so the image went to the clipboard; the reason is shown.
    case savedAsCopy(reason: String)
    case colorCopied(String)
    /// The shortcut was pressed while a screenshot was still being taken or saved.
    case busy
    case recordingBusy
    case captureTimedOut
    case displayUnavailable
    /// A scrolling capture stopped at the size limit.
    case scrollLimitReached
    /// The region did not scroll, so only its first frame was kept.
    case scrollUnavailable
    /// The live capture stopped; what was joined so far is kept.
    case scrollInterrupted
    /// An opened file was written over; the old version is in the Trash.
    case replaced(URL)
    /// A file to edit or stitch could not be read as an image.
    case imageUnreadable
    /// A file to edit or stitch has more pixels than the editor takes.
    case imageTooLarge
    /// The stitch panel already holds as many images as it takes.
    case stitchFull
    case failed
}

@MainActor
protocol ScreenshotToastPresenting: AnyObject {
    func show(_ toast: ScreenshotToast)
}

/// What the Screen Recording guide's buttons do.
struct ScreenshotPermissionGuideActions {
    var openSettings: () -> Void
    /// Checks access again; true when it is granted now and the screenshot starts.
    var recheck: () -> Bool
    var restart: () -> Void
    var later: () -> Void
}

@MainActor
protocol ScreenshotPermissionGuidePresenting: AnyObject {
    func show(actions: ScreenshotPermissionGuideActions)
    func dismiss()
}
