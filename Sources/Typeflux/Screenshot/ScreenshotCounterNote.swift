import AppKit

struct ScreenshotCounterNote: Equatable {
    let id: UUID
    let label: String
    let color: ScreenshotAnnotationStyle.Color
    let text: String
    let isPlaceholder: Bool

    static func normalized(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func entries(in annotations: [ScreenshotAnnotation], crop: CGRect? = nil, editingID: UUID? = nil,
                        draft: String? = nil, placeholder: String = "") -> [Self] {
        let numbers = ScreenshotAnnotationDocument.counterNumbers(in: annotations)
        return annotations.compactMap { annotation in
            guard let number = numbers[annotation.id], crop?.intersects(annotation.frame) != false else { return nil }
            let isEditing = annotation.id == editingID
            let text = normalized((isEditing ? draft : annotation.counterNote) ?? "")
            guard text != nil || isEditing else { return nil }
            let label = ScreenshotAnnotation.counterLabel(number, as: annotation.style.counterLabel)
            return Self(id: annotation.id, label: label,
                        color: annotation.style.color, text: text ?? placeholder, isPlaceholder: text == nil)
        }
    }

    static func neighbor(of id: UUID, backward: Bool, in annotations: [ScreenshotAnnotation]) -> UUID? {
        let counters = annotations.filter { $0.tool == .counter }
        guard let index = counters.firstIndex(where: { $0.id == id }) else { return nil }
        let next = index + (backward ? -1 : 1)
        return counters.indices.contains(next) ? counters[next].id : nil
    }
}

/// Point-based layout shared by the preview and the native-resolution footer.
struct ScreenshotCounterNoteLayout: Equatable {
    struct Row: Equatable {
        let note: ScreenshotCounterNote
        let frame: CGRect
        let badge: CGRect
        let textFrame: CGRect
    }

    let size: CGSize
    let fontSize: CGFloat
    let rows: [Row]

    init(notes: [ScreenshotCounterNote], width: CGFloat) {
        let fontSize = min(22, max(13, 10 + width / 160))
        self.fontSize = fontSize
        let font = NSFont.systemFont(ofSize: fontSize)
        let badge = min((fontSize * 1.55).rounded(), width)
        let padding = min(width < 400 ? 16 : 24, max(0, (width - 45) / 2))
        let gap: CGFloat = 10
        let columnGap: CGFloat = 24
        let half = (width - padding * 2 - columnGap) / 2
        let maximumTextWidth = fontSize * 46
        let twoColumnTextWidth = min(half - badge - gap, maximumTextWidth)
        let twoColumns = width >= 560 && notes.count > 1 && notes.allSatisfy {
            $0.text.rangeOfCharacter(from: .newlines) == nil
                && ($0.text as NSString).size(withAttributes: [.font: font]).width <= twoColumnTextWidth
        }
        let columnWidth = twoColumns ? half : width - padding * 2
        let stacked = columnWidth < badge + gap + fontSize
        let textInset = stacked ? 0 : badge + gap
        let textWidth = twoColumns ? twoColumnTextWidth : max(1, min(columnWidth - textInset, maximumTextWidth))
        let lineHeight = (fontSize * 1.5).rounded()
        let paragraph = Self.paragraph(lineHeight: lineHeight)
        var rowTop: CGFloat = 20
        var rows: [Row] = []
        for (index, note) in notes.enumerated() {
            let second = twoColumns && !index.isMultiple(of: 2)
            let columnLeft = padding + (second ? columnWidth + columnGap : 0)
            let height = ceil((note.text as NSString).boundingRect(
                with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font, .paragraphStyle: paragraph]
            ).height)
            let textOffset = stacked ? badge + 4 : max(0, (badge - lineHeight) / 2)
            let rowHeight = max(badge, textOffset + max(lineHeight, height))
            let textFrame = CGRect(x: columnLeft + textInset, y: rowTop + textOffset,
                                   width: textWidth, height: rowHeight - textOffset)
            rows.append(Row(note: note, frame: CGRect(x: columnLeft, y: rowTop, width: columnWidth, height: rowHeight),
                            badge: CGRect(x: columnLeft, y: rowTop, width: badge, height: badge), textFrame: textFrame))
            if second {
                rowTop += max(rowHeight, rows[index - 1].frame.height) + 12
            } else if !twoColumns || index == notes.count - 1 {
                rowTop += rowHeight + 12
            }
        }
        self.rows = rows
        size = CGSize(width: width, height: notes.isEmpty ? 0 : ceil(rowTop - 12 + 20))
    }

    /// Fit the scrollable preview in a free band without taking the toolbar’s hit area.
    static func expandedPreviewFrame(crop: CGRect, bounds: CGRect, toggle: CGRect,
                                     toolbar: CGRect, contentHeight: CGFloat) -> CGRect? {
        let top = bounds.minY + 8
        let bottom = toggle.minY - 5
        guard bottom > top else { return nil }
        let available = CGRect(x: crop.minX, y: top, width: crop.width, height: bottom - top)
        let obstruction = available.intersection(toolbar.insetBy(dx: 0, dy: -6))
        var bandTop = top
        var bandBottom = bottom
        if !obstruction.isEmpty {
            let belowToolbar = bottom - obstruction.maxY
            let aboveToolbar = obstruction.minY - top
            if belowToolbar >= min(60, contentHeight) || belowToolbar >= aboveToolbar {
                bandTop = obstruction.maxY
            } else {
                bandBottom = obstruction.minY
            }
        }
        let height = min(contentHeight, bandBottom - bandTop)
        guard height > 0 else { return nil }
        return CGRect(x: crop.minX, y: bandBottom - height, width: crop.width, height: height)
    }

    private static func paragraph(lineHeight: CGFloat) -> NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.minimumLineHeight = lineHeight
        return paragraph
    }

    func draw(in context: CGContext, dark: Bool, dirtyRect: CGRect, editingID: UUID? = nil) {
        context.setFillColor((dark ? ScreenshotAnnotationStyle.Color.black : .white).cgColor())
        context.fill(dirtyRect)
        context.setFillColor(CGColor(gray: dark ? 1 : 0, alpha: dark ? 0.14 : 0.1))
        context.fill(CGRect(x: 0, y: 0, width: size.width, height: 1))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        let ink = NSColor(white: dark ? 0.95 : 0.12, alpha: 1)
        let font = NSFont.systemFont(ofSize: fontSize)
        let paragraph = Self.paragraph(lineHeight: (fontSize * 1.5).rounded())
        for row in rows where row.frame.intersects(dirtyRect) {
            if editingID == row.note.id {
                context.setFillColor(ScreenshotAnnotationStyle.Color.blue.cgColor(alpha: 0.12))
                context.addPath(CGPath(roundedRect: row.frame.insetBy(dx: -5, dy: -4),
                                       cornerWidth: 5, cornerHeight: 5, transform: nil))
                context.fillPath()
            }
            Self.drawBadge(row.note.label, color: row.note.color, in: row.badge, dark: dark, context: context)
            let color = ink.withAlphaComponent(row.note.isPlaceholder ? 0.65 : 1)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font, .paragraphStyle: paragraph, .foregroundColor: color
            ]
            (row.note.text as NSString).draw(with: row.textFrame, options: [.usesLineFragmentOrigin, .usesFontLeading],
                                             attributes: attributes)
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    static func drawBadge(_ label: String, color: ScreenshotAnnotationStyle.Color, in rect: CGRect,
                          dark: Bool, context: CGContext) {
        context.setFillColor(color.cgColor())
        context.fillEllipse(in: rect)
        let background = dark ? ScreenshotAnnotationStyle.Color.black : .white
        if abs(color.luminance - background.luminance) < 0.12 {
            context.setStrokeColor(CGColor(gray: 0.54, alpha: 0.65))
            context.setLineWidth(1)
            context.strokeEllipse(in: rect.insetBy(dx: 0.5, dy: 0.5))
        }
        let shrink: CGFloat = label.count > 2 ? 0.38 : label.count > 1 ? 0.45 : 0.55
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: rect.height * shrink),
            .foregroundColor: NSColor(cgColor: color.contrastingTextColor) ?? .white
        ]
        let text = label as NSString
        let size = text.size(withAttributes: attributes)
        let origin = CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2)
        text.draw(at: origin, withAttributes: attributes)
    }

    /// Sample only the original image's bottom edge, regardless of the current app appearance.
    static func prefersDarkBackground(_ croppedImage: CGImage, scale: CGFloat) -> Bool {
        let height = min(croppedImage.height, Int(ceil(24 * scale)))
        guard height > 0, let sample = croppedImage.cropping(to: CGRect(x: 0, y: croppedImage.height - height,
                                                                       width: croppedImage.width, height: height)),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 16, height: 1, bitsPerComponent: 8, bytesPerRow: 64,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 1))
        context.interpolationQuality = .medium
        context.draw(sample, in: CGRect(x: 0, y: 0, width: 16, height: 1))
        let brightness = (0..<16).reduce(0.0) { sum, index in
            let offset = index * 4
            let red = Double(pixels[offset])
            let green = Double(pixels[offset + 1])
            let blue = Double(pixels[offset + 2])
            return sum + red * 0.299 + green * 0.587 + blue * 0.114
        }
        return brightness / 16 < 110
    }

    func appending(to image: CGImage, scale: CGFloat, dark: Bool) throws -> CGImage {
        guard !rows.isEmpty else { return image }
        let height = image.height + Int(ceil(size.height * scale))
        let space = ScreenshotMosaicEffects.colorSpace(of: image)
        guard let context = CGContext(data: nil, width: image.width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw ScreenshotExportError.encodingFailed }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .none
        ScreenshotRenderer.drawImage(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height),
                                     context: context)
        context.translateBy(x: 0, y: CGFloat(image.height))
        context.scaleBy(x: scale, y: scale)
        let footer = CGRect(x: 0, y: 0, width: size.width, height: CGFloat(height - image.height) / scale)
        draw(in: context, dark: dark, dirtyRect: footer)
        guard let final = context.makeImage() else { throw ScreenshotExportError.encodingFailed }
        return final
    }

    static func append(to image: CGImage, source: ScreenSnapshot.Display, crop: CGRect,
                       notes: [ScreenshotCounterNote]) throws -> CGImage {
        guard !notes.isEmpty else { return image }
        let original = try ScreenshotImageExporter.crop(source, to: crop)
        let layout = Self(notes: notes, width: CGFloat(image.width) / source.scale)
        return try layout.appending(to: image, scale: source.scale,
                                    dark: prefersDarkBackground(original, scale: source.scale))
    }
}
