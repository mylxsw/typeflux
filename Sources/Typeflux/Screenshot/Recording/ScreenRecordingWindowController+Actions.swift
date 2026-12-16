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
        panel.directoryURL = model.destinationDirectory
        panel.nameFieldStringValue = ScreenRecordingLayout.fileName(model.fileName) + "." + model.options.format
            .rawValue
        panel.allowedContentTypes = model.options.format == .gif ? [.gif] : [.mpeg4Movie]
        if panel.runModal() == .OK, let url = panel.url {
            model.export(
                directory: url.deletingLastPathComponent(),
                destinationURL: url
            )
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
