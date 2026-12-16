import AppKit

extension ScreenRecordingWindowController {
    func windowShouldClose(_: NSWindow) -> Bool {
        if let model, [.preview, .exporting].contains(model.state) {
            model.cancel(keepRecording: true)
        } else {
            requestClose()
        }
        return false
    }

    func requestClose() {
        guard let model, ![.starting, .stopping].contains(model.state) else { return }
        if model.state == .exporting {
            model.cancelExport(); return
        }
        if [.recording, .paused, .preview].contains(model.state),
           !Self.confirmDiscard(keepTitle: model.state == .preview ? "recording.continueEditing" : "recording.keep") {
            return
        }
        model.cancel()
    }

    static func confirmDiscard(keepTitle: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = L("recording.discardQuestion"); alert.informativeText = L("recording.discardHint")
        alert.addButton(withTitle: L(keepTitle))
        alert.addButton(withTitle: L("recording.discard"))
        return alert.runModal() == .alertSecondButtonReturn
    }

    func chooseDirectory() {
        guard let model, [.setup, .preview].contains(model.state) else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.canCreateDirectories = true; panel.allowsMultipleSelection = false
        panel.directoryURL = model.destinationDirectory
        if panel.runModal() == .OK, let url = panel.url {
            model.outputDirectory = url
        }
    }

    func saveAs() {
        guard let model, model.canExport else { return }
        let panel = NSSavePanel()
        let format = model.options.format
        let source = model.sourceURL
        let selection = ScreenRecordingSavePanelSelection(format: format, capture: model.captureSaveAsDestination)
        panel.delegate = selection
        panel.directoryURL = model.destinationDirectory
        panel.nameFieldStringValue = ScreenRecordingLayout.fileName(model.fileName) + "." + format.rawValue
        panel.allowedContentTypes = format == .gif ? [.gif] : [.mpeg4Movie]
        guard panel.runModal() == .OK, let url = panel.url,
              self.model === model, model.sourceURL == source, model.options.format == format else { return }
        do {
            model.export(approvedDestination: try selection.approvedDestination(for: url))
        } catch {
            NSApp.presentError(error)
        }
    }

    func indicator(_ title: String?) {
        guard let title else {
            if let statusItem {
                NSStatusBar.system.removeStatusItem(statusItem)
            }
            statusItem = nil; return
        }
        if statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.button?.target = self; item.button?.action = #selector(stop)
            statusItem = item
        }
        statusItem?.button?.window?.identifier = Self.identifier
        let color = title.hasPrefix("Ⅱ") ? NSColor.systemOrange : .systemRed
        statusItem?.button?.wantsLayer = true
        statusItem?.button?.layer?.cornerRadius = 5
        statusItem?.button?.layer?.backgroundColor = color.cgColor
        statusItem?.button?.attributedTitle = NSAttributedString(
            string: " ■ " + title.replacingOccurrences(of: "● ", with: "").replacingOccurrences(of: "Ⅱ ", with: ""),
            attributes: [
                .foregroundColor: title.hasPrefix("Ⅱ") ? NSColor.black : NSColor.white,
                .font: NSFont.monospacedDigitSystemFont(
                    ofSize: 12,
                    weight: .semibold
                )
            ]
        )
    }

    @objc func stop() {
        model?.stop()
    }
}

// AppKit calls the confirmed-filename delegate before presenting its replacement dialog.
@MainActor
final class ScreenRecordingSavePanelSelection: NSObject, NSOpenSavePanelDelegate {
    private let format: ScreenRecordingFormat
    private let capture: (URL) throws -> ScreenRecordingPublication.ApprovedDestination
    private var selection: ScreenRecordingPublication.ApprovedDestination?

    init(format: ScreenRecordingFormat, capture: @escaping (URL) throws -> ScreenRecordingPublication.ApprovedDestination) {
        self.format = format
        self.capture = capture
    }

    func panel(_ sender: Any, userEnteredFilename filename: String, confirmed: Bool) -> String? {
        guard confirmed else { return filename }
        selection = nil
        guard let panel = sender as? NSSavePanel, let directory = panel.directoryURL else { return nil }
        do {
            try captureSelection(filename, in: directory)
            return filename
        } catch {
            NSApp.presentError(error)
            return nil
        }
    }

    func captureSelection(_ filename: String, in directory: URL) throws {
        selection = nil
        guard !filename.isEmpty, !filename.contains("/"), !filename.contains("\0"),
              filename != ".", filename != ".." else { throw ScreenRecordingPublication.Failure.unavailable }
        var url = directory.appendingPathComponent(filename, isDirectory: false)
        if url.pathExtension.lowercased() != format.rawValue {
            url.appendPathExtension(format.rawValue)
        }
        selection = try capture(url)
    }

    func approvedDestination(for url: URL) throws -> ScreenRecordingPublication.ApprovedDestination {
        guard let selection, try selection.matches(url) else { throw ScreenRecordingPublication.Failure.changed }
        return selection
    }
}
