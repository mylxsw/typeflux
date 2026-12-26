import AppKit
import SwiftUI
import Testing
@testable import Typeflux

/// The stitch panel, the editor's crop and leave card, and picking images in the clipboard panel, drawn
/// as the user sees them; PNGs with `TYPEFLUX_SCREENSHOT_SNAPSHOTS`.
@Suite(.serialized, .exclusiveUIState)
@MainActor
struct ScreenshotStitchVisualTests {
    /// A chat on a phone, 390 × 844 points at 2×: a title bar, bubbles and the message field.
    private static func chatPage(height: Int = 2600) -> CGImage {
        let width = 390, scale = 2
        let context = CGContext(data: nil, width: width * scale, height: height * scale, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.setFillColor(CGColor(srgbRed: 0.95, green: 0.95, blue: 0.97, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        let lines = ["Morning! Did the stitch build land?", "Yes, it is on the PR now.",
                     "Can it drop the repeated rows between chat screenshots?",
                     "Seamless mode finds them and cuts the overlap.", "And the gaps mode?",
                     "Spacing, padding, corners and a shadow, like Beautify.", "Nice. What about cropping?",
                     "Opened images can be cropped, then saved as a copy.", "Or replace the original?",
                     "Yes, the original goes to the Trash first.", "Can I go back from Annotate?",
                     "There is a Back to Stitch button now.", "👍 Ship it", "Merging after review."]
        var y: CGFloat = 20
        var index = 0
        while y < CGFloat(height) - 80 {
            let text = "\(index + 1). " + lines[index % lines.count]
            let mine = index % 2 == 1
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 15),
                .foregroundColor: mine ? NSColor.white : NSColor(white: 0.1, alpha: 1)
            ]
            let bounds = (text as NSString).boundingRect(with: CGSize(width: 240, height: 200),
                                                         options: .usesLineFragmentOrigin, attributes: attributes)
            let bubble = CGRect(x: mine ? CGFloat(width) - bounds.width - 44 : 16, y: y,
                                width: bounds.width + 28, height: bounds.height + 20)
            context.setFillColor(mine ? CGColor(srgbRed: 0.2, green: 0.47, blue: 0.96, alpha: 1) : CGColor(gray: 1, alpha: 1))
            context.addPath(CGPath(roundedRect: bubble, cornerWidth: 16, cornerHeight: 16, transform: nil))
            context.fillPath()
            (text as NSString).draw(with: bubble.insetBy(dx: 14, dy: 10), options: .usesLineFragmentOrigin,
                                    attributes: attributes)
            y = bubble.maxY + 14
            index += 1
        }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()!
    }

    /// One screen of the chat at `offset` points, with the fixed title bar and message field.
    private static func chatScreen(_ page: CGImage, offset: Int) -> ScreenshotLoadedImage {
        let width = 390, height = 844, header = 96, footer = 84, scale = 2
        let context = CGContext(data: nil, width: width * scale, height: height * scale, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        let visible = height - header - footer
        let source = page.cropping(to: CGRect(x: 0, y: offset * scale, width: width * scale, height: visible * scale))!
        context.draw(source, in: CGRect(x: 0, y: footer, width: width, height: visible))
        context.setFillColor(CGColor(srgbRed: 0.98, green: 0.98, blue: 0.99, alpha: 1))
        context.fill(CGRect(x: 0, y: height - header, width: width, height: header))
        context.fill(CGRect(x: 0, y: 0, width: width, height: footer))
        context.setFillColor(CGColor(gray: 0.85, alpha: 1))
        context.fill(CGRect(x: 0, y: height - header, width: width, height: 1))
        context.fill(CGRect(x: 0, y: footer - 1, width: width, height: 1))
        context.setFillColor(CGColor(gray: 0.92, alpha: 1))
        context.addPath(CGPath(roundedRect: CGRect(x: 16, y: 22, width: width - 32, height: 40), cornerWidth: 20,
                               cornerHeight: 20, transform: nil))
        context.fillPath()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        ("Design review" as NSString).draw(at: CGPoint(x: 140, y: CGFloat(height - 70)), withAttributes: [
            .font: NSFont.systemFont(ofSize: 17, weight: .semibold), .foregroundColor: NSColor.black
        ])
        ("Message" as NSString).draw(at: CGPoint(x: 32, y: 32), withAttributes: [
            .font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.gray
        ])
        NSGraphicsContext.restoreGraphicsState()
        return ScreenshotLoadedImage(image: context.makeImage()!, scale: 2,
                                     url: URL(fileURLWithPath: "/tmp/chat-\(offset).png"), type: .png)
    }

    private func panel(_ configure: (inout ScreenshotStitchSettings) -> Void, offsets: [Int] = [0, 480, 960],
                       language: AppLanguage = .english, name: String) async throws -> ScreenshotStitchModel {
        let previous = AppLocalization.shared.language
        AppLocalization.shared.setLanguage(language)
        defer { AppLocalization.shared.setLanguage(previous) }
        let defaults = UserDefaults(suiteName: "ScreenshotStitchVisualTests-\(UUID().uuidString)")!
        let model = ScreenshotStitchModel(store: ScreenshotStitchSettingsStore(defaults: defaults))
        let page = Self.chatPage()
        model.insert(offsets.map { ScreenshotStitchModel.Item.make(Self.chatScreen(page, offset: $0)) })
        model.update(configure)
        await model.settle()
        let clock = ContinuousClock(), start = clock.now
        let view = ScreenshotStitchView(model: model, picker: ScreenshotStitchPicker(clipboardEntries: { [] })) { _ in }
            .environment(\.interfaceStyle, .classic)
        let bitmap = try await ScreenshotSnapshotSupport.bitmap(of: view)
        print("METRIC visual_\(name)_draw_ms=\(ScreenshotStitchTests.milliseconds(clock.now - start))")
        #expect(bitmap.pixelsWide > 0)
        try ScreenshotSnapshotSupport.write(#require(bitmap.cgImage), name: name)
        return model
    }

    @Test func `the stitch panel with gaps`() async throws {
        let model = try await panel({ $0.mode = .gap; $0.spacing = 16; $0.frame.padding = 40 },
                                    name: "stitch-1-gap-vertical")
        #expect(model.preview?.ids.count == 3)
    }

    @Test func `the stitch panel seamless with overlaps removed`() async throws {
        let model = try await panel({ $0.mode = .seamless; $0.removesOverlap = true },
                                    name: "stitch-2-seamless-overlap")
        guard case let .removed(seams, _) = model.overlapSummary else {
            Issue.record("No overlap was found: \(String(describing: model.overlapSummary))")
            return
        }
        #expect(seams == 2)
    }

    @Test func `the stitch panel as a grid`() async throws {
        _ = try await panel({ $0.mode = .gap; $0.arrangement = .grid; $0.columns = 2 },
                            offsets: [0, 300, 600, 900], name: "stitch-3-gap-grid")
    }

    @Test func `the stitch panel in Chinese`() async throws {
        _ = try await panel({ $0.mode = .seamless; $0.removesOverlap = true }, language: .simplifiedChinese,
                            name: "stitch-4-seamless-zh")
        _ = try await panel({ $0.mode = .gap; $0.arrangement = .grid; $0.columns = 3 },
                            offsets: [0, 300, 600], language: .simplifiedChinese, name: "stitch-5-grid-zh")
    }

    @Test func `the stitch panel when empty`() async throws {
        let defaults = UserDefaults(suiteName: "ScreenshotStitchVisualTests-\(UUID().uuidString)")!
        let model = ScreenshotStitchModel(store: ScreenshotStitchSettingsStore(defaults: defaults))
        let bitmap = try await ScreenshotSnapshotSupport.bitmap(
            of: ScreenshotStitchView(model: model, picker: ScreenshotStitchPicker(clipboardEntries: { [] })) { _ in }.environment(\.interfaceStyle, .classic))
        try ScreenshotSnapshotSupport.write(#require(bitmap.cgImage), name: "stitch-0-empty")
    }

    /// A selected image with its edge handles on a transparent background.
    @Test func `selecting an image`() async throws {
        let defaults = UserDefaults(suiteName: "ScreenshotStitchVisualTests-\(UUID().uuidString)")!
        let model = ScreenshotStitchModel(store: ScreenshotStitchSettingsStore(defaults: defaults))
        let page = Self.chatPage()
        model.insert([0, 480].map { ScreenshotStitchModel.Item.make(Self.chatScreen(page, offset: $0)) })
        model.update { $0.frame.background = .transparent }
        await model.settle()
        model.setTrim(model.items[1].id, top: 240, bottom: 0)
        await model.settle()
        model.selection = model.items[1].id
        try await window(model, ScreenshotStitchPicker(clipboardEntries: { [] }), name: "stitch-6-selected-trim")
    }

    /// The window drawn dark and light. `opaque` is what Reduce Transparency and Increase Contrast fall back to.
    private func window(_ model: ScreenshotStitchModel, _ picker: ScreenshotStitchPicker, name: String,
                        style: InterfaceStyle = .classic, opaque: Bool = false,
                        size: CGSize = ScreenshotStitchView.size) async throws {
        for dark in [true, false] {
            let view = ScreenshotStitchView(model: model, picker: picker, panelSize: size) { _ in }
                .environment(\.interfaceStyle, style)
                .environment(\.askGlassMaterialOverride, opaque ? .opaque : nil)
            let bitmap = try await ScreenshotSnapshotSupport.bitmap(of: view, dark: dark, wait: .milliseconds(500))
            #expect(bitmap.size == size, "The content never asks for more than the window")
            try ScreenshotSnapshotSupport.write(#require(bitmap.cgImage), name: "\(name)-\(dark ? "dark" : "light")")
        }
    }

    /// Screens and pieces of the chat, tall and wide.
    private static func mixedItems() -> [ScreenshotStitchModel.Item] {
        let page = chatPage()
        return [0, 200, 480, 700, 960].enumerated().map { index, offset in
            var screen = chatScreen(page, offset: offset)
            if index != 1 {
                screen = ScreenshotLoadedImage(image: screen.image.cropping(to: CGRect(x: 0, y: 200, width: 780,
                                                                                       height: 420 + index * 30))!,
                                               scale: 2, url: nil, type: .png)
            }
            return .make(screen)
        }
    }

    /// Every material and language, in the default and the smallest window: the options never scroll there.
    @Test func `the window in every material, language and size`() async throws {
        let previous = AppLocalization.shared.language
        defer { AppLocalization.shared.setLanguage(previous) }
        let defaults = UserDefaults(suiteName: "ScreenshotStitchVisualTests-\(UUID().uuidString)")!
        let model = ScreenshotStitchModel(store: ScreenshotStitchSettingsStore(defaults: defaults))
        model.insert(Self.mixedItems())
        model.update { $0.arrangement = .grid; $0.setBackgroundPreset(.lavender) }
        await model.settle()
        let picker = ScreenshotStitchPicker(clipboardEntries: { [] })
        AppLocalization.shared.setLanguage(.simplifiedChinese)
        for (name, style, opaque) in [("glass", InterfaceStyle.liquidGlass, false), ("frosted", .frosted, false),
                                      ("classic", .classic, false), ("opaque", .liquidGlass, true)] {
            try await window(model, picker, name: "stitch-material-\(name)", style: style, opaque: opaque)
        }
        let narrow = ScreenshotStitchMetrics(windowWidth: ScreenshotStitchView.minimumSize.width)
        let room = ScreenshotStitchView.minimumSize.height - ScreenshotStitchMetrics.headerHeight
            - ScreenshotStitchMetrics.footerHeight
        for language in AppLanguage.allCases {
            AppLocalization.shared.setLanguage(language)
            model.selection = nil
            for mode in [ScreenshotStitchSettings.Mode.seamless, .gap] {
                model.update { $0.mode = mode }
                await model.settle()
                let host = NSHostingView(rootView: ScreenshotStitchInspector(model: model, metrics: narrow).content
                    .frame(width: narrow.inspectorWidth).environment(\.interfaceStyle, .classic))
                #expect(host.fittingSize.height <= room, "\(language) \(mode) \(host.fittingSize.height)")
            }
            try await window(model, picker, name: "stitch-narrow-\(language.rawValue)",
                             size: ScreenshotStitchView.minimumSize)
            model.selection = model.items[1].id
            try await window(model, picker, name: "stitch-narrow-selected-\(language.rawValue)",
                             size: ScreenshotStitchView.minimumSize)
        }
    }

    /// Picking from copied images, looking at one, an empty clipboard, and a canvas larger and smaller than the
    /// images, in Chinese as in the design.
    @Test func `picking images and sizing the canvas`() async throws {
        let previous = AppLocalization.shared.language
        AppLocalization.shared.setLanguage(.simplifiedChinese)
        defer { AppLocalization.shared.setLanguage(previous) }
        let folder = ScreenshotStitchPickerTests.Folder()
        let page = Self.chatPage()
        let entries = try [0, 480, 960, 300].enumerated().map { index, offset -> ClipboardEntry in
            let url = folder.url.appendingPathComponent("\(index).png")
            var image = Self.chatScreen(page, offset: offset).image
            if index % 2 == 0 { image = image.cropping(to: CGRect(x: 0, y: 200, width: 780, height: 490))! }
            try ScreenshotImageExporter.png(image, scale: 2).write(to: url)
            return ScreenshotStitchPickerTests.entry(url, minutesAgo: index == 3 ? 60 * 24 : 0,
                                                     app: index == 1 ? "微信" : "Safari",
                                                     size: CGSize(width: image.width, height: image.height),
                                                     now: Date().addingTimeInterval(-Double(index)))
        }
        let defaults = UserDefaults(suiteName: "ScreenshotStitchVisualTests-\(UUID().uuidString)")!
        let model = ScreenshotStitchModel(store: ScreenshotStitchSettingsStore(defaults: defaults))
        let picker = ScreenshotStitchPicker(clipboardEntries: { entries })
        picker.begin(items: [])
        await picker.settle()
        let ids = picker.candidates.map(\.id)
        picker.toggle(ids[2])
        picker.toggle(ids[0])
        picker.highlight(ids[1])
        try await window(model, picker, name: "stitch-pick")
        try await window(model, picker, name: "stitch-pick-glass", style: .liquidGlass)
        try await window(model, picker, name: "stitch-pick-narrow", size: ScreenshotStitchView.minimumSize)
        picker.isQuickLooking = true
        try await window(model, picker, name: "stitch-quicklook")
        let none = ScreenshotStitchPicker(clipboardEntries: { [] })
        none.begin(items: [])
        await none.settle()
        try await window(model, none, name: "stitch-pick-empty")

        picker.isQuickLooking = false
        model.arrange(picker.slots())
        picker.end()
        await model.settle()
        let size = model.canvasRect.size
        model.setCanvasSize(width: size.width + 700)
        await model.settle()
        try await window(model, picker, name: "stitch-canvas-larger")
        model.setCanvasSize(width: size.width - 300, height: size.height - 300)
        await model.settle()
        #expect(model.preview?.cutsImages == true)
        try await window(model, picker, name: "stitch-canvas-smaller")
    }

    /// A stitch taller than the largest image scaled down, with the notice under the preview.
    @Test func `a reduced result says so`() async throws {
        let defaults = UserDefaults(suiteName: "ScreenshotStitchVisualTests-\(UUID().uuidString)")!
        let model = ScreenshotStitchModel(store: ScreenshotStitchSettingsStore(defaults: defaults))
        model.insert((0 ..< 8).map { _ in ScreenshotStitchModel.Item.make(ScreenshotLoadedImage(
            image: ScreenCaptureTestSupport.image(width: 400, height: 2600), scale: 1, url: nil, type: .png)) })
        await model.settle()
        #expect(model.preview?.isReduced == true)
        try await window(model, ScreenshotStitchPicker(clipboardEntries: { [] }), name: "stitch-7-reduced")
    }

    /// The editor on an opened file: a mark, the crop box being dragged, and its toolbar.
    @Test func `cropping an opened image`() async throws {
        let screen = Self.chatScreen(Self.chatPage(), offset: 0)
        let canvas = ScreenshotLongImageCanvas(image: screen.image, scale: 2)
        canvas.options = ScreenshotEditorOptions.file
        canvas.frame = canvas.bounds
        canvas.perform(.tool(.rect))
        canvas.mouseDown(at: CGPoint(x: 20, y: 120), clickCount: 1)
        canvas.mouseDragged(to: CGPoint(x: 300, y: 190))
        canvas.mouseUp(at: CGPoint(x: 300, y: 190))
        canvas.perform(.crop)
        canvas.mouseDown(at: CGPoint(x: 0, y: 0), clickCount: 1)
        canvas.mouseDragged(to: CGPoint(x: 0, y: 96))
        canvas.mouseUp(at: CGPoint(x: 0, y: 96))
        #expect(canvas.isCropping)
        let picture = try #require(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
        canvas.cacheDisplay(in: canvas.bounds, to: picture)
        let toolbar = try await ScreenshotSnapshotSupport.toolbar(canvas.toolbarState)
        try ScreenshotSnapshotSupport.write(Self.stack(picture, toolbar), name: "edit-1-crop")

        canvas.perform(.applyCrop)
        var leaving = canvas.toolbarState
        leaving.leavePrompt = .close(savesCopy: true)
        let prompt = try await ScreenshotSnapshotSupport.toolbar(leaving)
        try ScreenshotSnapshotSupport.write(try #require(prompt.cgImage), name: "edit-2-leave-file")

        canvas.options = ScreenshotEditSource.stitch(count: 3, mode: .gap).options()
        var back = canvas.toolbarState
        back.leavePrompt = .back
        let backPrompt = try await ScreenshotSnapshotSupport.toolbar(back)
        try ScreenshotSnapshotSupport.write(try #require(backPrompt.cgImage), name: "edit-3-leave-stitch")
    }

    /// Clipboard rows picked with ⌘-click, numbered, and the bar that stitches them.
    @Test func `picking clipboard images to stitch`() async throws {
        let directory = ClipboardTestSupport.temporaryDirectory("StitchVisual")
        defer { try? FileManager.default.removeItem(at: directory) }
        let page = Self.chatPage()
        let entries = try [0, 480, 960].map { offset in
            let url = directory.appendingPathComponent("chat-\(offset).png")
            let screen = Self.chatScreen(page, offset: offset)
            try ScreenshotImageExporter.png(screen.image, scale: 2).write(to: url)
            return ClipboardTestSupport.entry(.image, imagePath: url.path,
                                              imagePixelSize: CGSize(width: 780, height: 1688),
                                              sourceAppName: "Messages")
        } + [ClipboardTestSupport.entry(.text, text: "Stitch these into one image")]
        let view = VStack(spacing: 4) {
            ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                ClipboardPanelRow(entry: entry, index: index, isSelected: index == 0, isHovered: false,
                                  isMissing: false, stitchOrder: [0: 2, 2: 1][index])
            }
            ClipboardStitchBar(count: 2, onCancel: {}, onStitch: {})
        }
        .padding(8)
        .frame(width: ClipboardPanelView.width)
        .background(Color(white: 0.11))
        // Thumbnails load asynchronously into the rows on screen; draw once they are in.
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil); window.close() }
        try await Task.sleep(for: .milliseconds(800))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try ScreenshotSnapshotSupport.write(try #require(bitmap.cgImage), name: "clipboard-1-stitch-pick")
    }

    /// `top` above `bottom` on the dark backdrop the editor shows.
    private static func stack(_ top: NSBitmapImageRep, _ bottom: NSBitmapImageRep) -> CGImage {
        let width = max(top.size.width, bottom.size.width) + 40
        let height = top.size.height + bottom.size.height + 48
        let context = CGContext(data: nil, width: Int(width * 2), height: Int(height * 2), bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: 2, y: 2)
        context.setFillColor(CGColor(srgbRed: 0.06, green: 0.07, blue: 0.09, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if let image = top.cgImage {
            context.draw(image, in: CGRect(x: (width - top.size.width) / 2, y: bottom.size.height + 28,
                                           width: top.size.width, height: top.size.height))
        }
        if let image = bottom.cgImage {
            context.draw(image, in: CGRect(x: (width - bottom.size.width) / 2, y: 12,
                                           width: bottom.size.width, height: bottom.size.height))
        }
        return context.makeImage()!
    }
}

private enum ScreenshotEditorOptions {
    static var file: ScreenshotLongImageOptions {
        ScreenshotEditSource.file(URL(fileURLWithPath: "/Users/me/Desktop/chat.png"), .png).options()
    }
}

extension ScreenshotStitchVisualTests {
    /// Selected rows and "Auto" are filled with the design's soft accent; other windows keep the shared fill.
    @Test func `selection uses the soft accent`() async throws {
        for dark in [true, false] {
            func fill(_ view: some View, at point: CGPoint) async throws -> [CGFloat] {
                let bitmap = try await ScreenshotSnapshotSupport.bitmap(of: view.background(Color.black), dark: dark)
                let scale = CGFloat(bitmap.pixelsWide) / bitmap.size.width
                let color = try #require(bitmap.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?
                    .usingColorSpace(.sRGB))
                return [color.redComponent, color.greenComponent, color.blueComponent]
            }
            func matches(_ first: [CGFloat], _ second: [CGFloat]) -> Bool {
                zip(first, second).allSatisfy { abs($0 - $1) < 0.02 }
            }
            let soft = try await fill(AskTheme.accentSoft.frame(width: 40, height: 40), at: CGPoint(x: 20, y: 20))
            let shared = try await fill(TFColors.selection.frame(width: 40, height: 40), at: CGPoint(x: 20, y: 20))
            #expect(!matches(soft, shared))

            let row = ScreenshotStitchThumbnail(image: nil, size: CGSize(width: 80, height: 60), isSelected: true,
                                                isHovered: false) { EmptyView() }
            #expect(try await matches(fill(row, at: CGPoint(x: 2, y: 38)), soft))
            // Left of the title, inside the capsule.
            let button = TFButton(title: "Auto", size: .small, selected: true, selectedFill: AskTheme.accentSoft) {}
            #expect(try await matches(fill(button, at: CGPoint(x: 5, y: 12)), soft))
            let plain = TFButton(title: "Auto", size: .small, selected: true) {}
            #expect(try await matches(fill(plain, at: CGPoint(x: 5, y: 12)), shared))
        }
    }
}

extension ScreenshotStitchVisualTests {
    @Test func `inline arrow and stitch layout`() async throws {
        let previous = AppLocalization.shared.language
        AppLocalization.shared.setLanguage(.simplifiedChinese)
        defer { AppLocalization.shared.setLanguage(previous) }
        let defaults = UserDefaults(suiteName: "ScreenshotStitchMarkup-\(UUID().uuidString)")!
        let model = ScreenshotStitchModel(store: ScreenshotStitchSettingsStore(defaults: defaults),
                                          toolStyles: ScreenshotToolStyleStore(defaults: defaults))
        let page = Self.chatPage()
        model.insert([0, 480].map { ScreenshotStitchModel.Item.make(Self.chatScreen(page, offset: $0)) })
        model.update { $0.mode = .gap; $0.arrangement = .horizontal }
        await model.settle()
        let markup = model.markup
        let frame = try #require(model.preview?.annotationGeometry.images.first?.visible)
        markup.selectTool(.arrow)
        let start = CGPoint(x: frame.minX + 60, y: frame.minY + 224)
        let end = CGPoint(x: frame.minX + 190, y: frame.minY + 155)
        _ = markup.press(at: start, clickCount: 1, shift: false, reach: 10)
        markup.drag(to: end, shift: false)
        markup.release(at: end, shift: false)
        #expect(markup.editor.selected?.tool == .arrow)
        let picker = ScreenshotStitchPicker(clipboardEntries: { [] })
        let annotation = ScreenshotStitchView(model: model, picker: picker) { _ in }
            .environment(\.interfaceStyle, .classic)
        let dark = try await ScreenshotSnapshotSupport.bitmap(of: annotation)
        try ScreenshotSnapshotSupport.write(#require(dark.cgImage), name: "stitch-inline-arrow")
        let narrow = ScreenshotStitchView(model: model, picker: picker,
                                         panelSize: ScreenshotStitchView.minimumSize) { _ in }
            .environment(\.interfaceStyle, .classic)
        let light = try await ScreenshotSnapshotSupport.bitmap(of: narrow, dark: false)
        try ScreenshotSnapshotSupport.write(#require(light.cgImage), name: "stitch-inline-arrow-narrow")
        markup.setAnnotating(false)
        model.update { $0.arrangement = .vertical }
        await model.settle()
        let layout = try await ScreenshotSnapshotSupport.bitmap(of: annotation)
        try ScreenshotSnapshotSupport.write(#require(layout.cgImage), name: "stitch-inline-after-layout")
    }
}
