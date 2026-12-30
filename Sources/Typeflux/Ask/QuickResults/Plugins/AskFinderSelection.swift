import AppKit
import Carbon
import Foundation

/// The images selected in Finder (or on the Desktop) when the launcher's stitch keyword runs.
enum AskFinderSelection {
    static let bundleID = "com.apple.finder"

    /// Asks Finder for the selection in its frontmost window as file URLs. `running()` keeps Finder
    /// from being launched just to be asked, and an item without a URL is left out; the result is
    /// always a JSON array.
    static let script = """
    (function() {
      var app = Application('\(bundleID)');
      if (!app.running()) return '[]';
      var urls = [], selection = [];
      try { selection = [].concat(app.selection()); } catch (error) { return '[]'; }
      for (var index = 0; index < selection.length; index++) {
        try { urls.push(selection[index].url()); } catch (error) {}
      }
      return JSON.stringify(urls);
    })();
    """

    /// The image files in the script's output, in Finder's order; other files and anything that is
    /// not a `file:` URL are ignored. `limit` is as many as the stitch panel can hold.
    static func imageURLs(from output: String, limit: Int = ScreenshotStitchModel.maxItems) -> [URL] {
        guard limit > 0, let data = output.data(using: .utf8),
              let entries = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return [] }
        var urls: [URL] = []
        for entry in entries {
            guard urls.count < limit else { break }
            guard let string = entry as? String, let url = URL(string: string), url.isFileURL,
                  ScreenshotImageLoader.isImage(url) else { continue }
            urls.append(url)
        }
        return urls
    }

    /// What the stitch keyword opens for `output`: the selected images, or the panel's own picker
    /// when nothing was selected that it can open.
    static func stitchRequest(from output: String) -> FeatureScreenshotOpenRequest {
        FeatureScreenshotOpenRequest(urls: imageURLs(from: output), intent: .stitch)
    }
}

/// Reads Finder's selection for the stitch keyword. Only one read runs at a time: a trigger that
/// arrives while an earlier read still waits on Finder (or on the automation prompt its first Apple
/// event raises) gets nil and opens nothing, because the earlier read opens the panel.
actor AskFinderSelectionReader {
    /// What the system has recorded about automating Finder.
    enum Authorization: Sendable {
        case granted
        /// Not granted yet: the first Apple event asks the user for it.
        case undecided
        case denied
    }

    private let runner: any ProcessCommandRunning
    private let running: @MainActor @Sendable () -> Bool
    private let authorization: @Sendable () -> Authorization
    private var reading: Task<FeatureScreenshotOpenRequest, Never>?

    init(runner: (any ProcessCommandRunning)? = nil,
         running: @escaping @MainActor @Sendable () -> Bool = {
             !NSRunningApplication.runningApplications(withBundleIdentifier: AskFinderSelection.bundleID).isEmpty
         },
         authorization: @escaping @Sendable () -> Authorization = {
             let target = NSAppleEventDescriptor(bundleIdentifier: AskFinderSelection.bundleID)
             let status = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, false)
             if status == noErr {
                 return .granted
             }
             // Only a recorded refusal is final; the script's first event asks for anything else.
             return status == errAEEventNotPermitted ? .denied : .undecided
         }) {
        self.runner = runner ?? AskAutomationScriptRunner(timeout: 20, outputLimit: 1_000_000)
        self.running = running
        self.authorization = authorization
    }

    /// The stitch request for the images selected in Finder, or nil while another read is in flight.
    /// Finder not running, nothing selected, no image among the selection, a script that failed and
    /// a refused grant all give the empty request: the panel's own picker, as when nothing is read.
    func stitchRequest() async -> FeatureScreenshotOpenRequest? {
        guard reading == nil else { return nil }
        let task = Task { await read() }
        reading = task
        let request = await task.value
        reading = nil
        return request
    }

    private func read() async -> FeatureScreenshotOpenRequest {
        let empty = FeatureScreenshotOpenRequest(urls: [], intent: .stitch)
        guard await running() else { return empty }
        if case .denied = authorization() {
            return empty
        }
        guard let result = try? await runner.run(executablePath: "/usr/bin/osascript",
                                                 arguments: ["-l", "JavaScript", "-e", AskFinderSelection.script],
                                                 environment: nil, currentDirectoryURL: nil),
            result.exitCode == 0 else { return empty }
        return AskFinderSelection.stitchRequest(from: result.stdout)
    }
}
