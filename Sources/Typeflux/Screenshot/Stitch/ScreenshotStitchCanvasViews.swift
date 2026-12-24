import AppKit
import SwiftUI

/// The canvas's width and height, typed in pixels, and "Auto" to fit the images again.
struct ScreenshotStitchCanvasFields: View {
    enum Field: Hashable {
        case width, height
    }

    @ObservedObject var model: ScreenshotStitchModel
    var focus: FocusState<Field?>.Binding

    var body: some View {
        let size = model.isEmpty ? .zero : model.canvasRect.size
        HStack(spacing: 6) {
            field(.width, value: size.width, draft: \.width, label: L("screenshot.stitch.canvas.width"))
            Image(systemName: "xmark").font(.system(size: 9)).foregroundStyle(.secondary).accessibilityHidden(true)
            field(.height, value: size.height, draft: \.height, label: L("screenshot.stitch.canvas.height"))
            ScreenshotControls.textOption(L("screenshot.stitch.canvas.auto"), isOn: model.canvas == nil) {
                model.canvasDraft = .init()
                focus.wrappedValue = nil
                model.fitCanvas()
            }
            .accessibilityIdentifier("screenshot.stitch.canvas.auto")
        }
        .disabled(model.isEmpty)
        .background {
            if focus.wrappedValue != nil {
                Button("") {
                    model.canvasDraft = .init()
                    focus.wrappedValue = nil
                }
                .keyboardShortcut(.cancelAction)
                .screenshotHiddenShortcuts()
            }
        }
        .onChange(of: focus.wrappedValue) { _ in model.commitCanvasDraft() }
    }

    private func field(_ field: Field, value: CGFloat,
                       draft: WritableKeyPath<ScreenshotStitchModel.CanvasDraft, String?>,
                       label: String) -> some View {
        TextField("", text: Binding(
            get: { model.canvasDraft[keyPath: draft] ?? "\(Int(value))" },
            set: { text in
                let digits = String(text.filter { $0.isASCII && $0.isNumber }.prefix(6))
                if digits != model.canvasDraft[keyPath: draft] ?? "\(Int(value))" {
                    model.canvasDraft[keyPath: draft] = digits
                }
            }
        ))
        .textFieldStyle(.plain)
        .multilineTextAlignment(.center)
        .font(.system(size: 11, weight: .medium, design: .monospaced))
        .focused(focus, equals: field)
        .onSubmit {
            model.commitCanvasDraft()
            focus.wrappedValue = nil
        }
        .frame(width: 54, height: 24)
        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6)
            .strokeBorder(focus.wrappedValue == field ? AskTheme.accent : .clear, lineWidth: 1))
        .accessibilityLabel(label)
        .accessibilityIdentifier("screenshot.stitch.canvas.\(field)")
    }
}

/// The canvas's outline and its handles: drag an edge or a corner to resize it.
struct ScreenshotStitchCanvasFrame: View {
    /// A resize in progress, in the automatic canvas's pixels.
    struct Drag: Equatable {
        var handle: ScreenshotStitchCanvas.Handle
        var start: CGRect
        var maximum: CGFloat
        var pointsPerPixel: CGFloat

        func rect(after translation: CGSize) -> CGRect {
            let scale = max(pointsPerPixel, 0.0001)
            return handle.dragging(start, by: CGSize(width: translation.width / scale,
                                                     height: translation.height / scale), maximum: maximum)
        }
    }

    /// The canvas in view points.
    let frame: CGRect
    let isVisible: Bool
    let onDrag: (ScreenshotStitchCanvas.Handle, CGSize) -> Void
    let onEnd: () -> Void

    @State private var hovered: ScreenshotStitchCanvas.Handle?

    var body: some View {
        ZStack {
            Rectangle()
                .strokeBorder(AskTheme.accent, lineWidth: 1.5)
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY)
                .allowsHitTesting(false)
                .opacity(isVisible ? 1 : 0)
            ForEach(ScreenshotStitchCanvas.Handle.all) { handle in
                self.handle(handle)
            }
        }
        .animation(.easeOut(duration: 0.12), value: isVisible)
    }

    private func handle(_ handle: ScreenshotStitchCanvas.Handle) -> some View {
        let point = handle.point(on: frame)
        let hit = CGSize(width: handle.horizontal == 0 ? max(frame.width - 24, 16) : 16,
                         height: handle.vertical == 0 ? max(frame.height - 24, 16) : 16)
        return Circle()
            .fill(.white)
            .overlay(Circle().strokeBorder(AskTheme.accent, lineWidth: 1.5))
            .frame(width: 10, height: 10)
            .opacity(isVisible ? 1 : 0)
            .frame(width: hit.width, height: hit.height)
            .contentShape(Rectangle())
            // Measured on screen: the handle moves while it is dragged.
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { onDrag(handle, $0.translation) }
                .onEnded { _ in onEnd() })
            .onHover { inside in
                if inside {
                    if hovered == nil { Self.cursor(for: handle).push() } else { Self.cursor(for: handle).set() }
                    hovered = handle
                } else if hovered == handle {
                    hovered = nil
                    NSCursor.pop()
                }
            }
            .onDisappear {
                if hovered == handle { hovered = nil; NSCursor.pop() }
            }
            .position(point)
            .accessibilityLabel(L("screenshot.stitch.canvas.resize"))
            .accessibilityIdentifier("screenshot.stitch.canvas.handle.\(handle.id)")
    }

    /// The capture region's cursors: AppKit has no diagonal one.
    static func cursor(for handle: ScreenshotStitchCanvas.Handle) -> NSCursor {
        handle.isCorner ? .crosshair : handle.horizontal != 0 ? .resizeLeftRight : .resizeUpDown
    }
}
