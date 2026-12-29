import SwiftUI

struct ScreenshotStitchMarkupInspector: View {
    @ObservedObject var model: ScreenshotStitchModel
    @ObservedObject var markup: ScreenshotStitchAnnotationSession
    let metrics: ScreenshotStitchMetrics

    var body: some View {
        VStack(spacing: 0) {
            TFSegmentedControl(options: [
                TFOption(false, L("screenshot.stitch.joinMode")),
                TFOption(true, L("screenshot.stitch.annotate"))
            ], selection: Binding(get: { markup.isAnnotating }, set: markup.setAnnotating),
            fillsWidth: true, identifier: { $0 ? "screenshot.stitch.mode.annotate" : "screenshot.stitch.mode.join" })
            .help("⌘E")
            .disabled(model.isEmpty || markup.isCropping)
            .padding(.horizontal, ScreenshotStitchMetrics.inspectorPadding)
            .padding(.vertical, 8)
            ScreenshotStitchSeparator()
            if markup.isCropping {
                cropOptions
            } else if markup.isAnnotating {
                ScrollView(.vertical) {
                    ScreenshotEditorToolbar(state: markup.state, perform: markup.perform, isStitch: true)
                        .inspectorOptions
                        .padding(.horizontal, ScreenshotStitchMetrics.inspectorPadding)
                        .padding(.vertical, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ScreenshotStitchInspector(model: model, metrics: metrics)
            }
        }
    }

    private var cropOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            TFFlowLayout(spacing: 4) {
                ForEach(ScreenshotCropAspect.allCases, id: \.self) { aspect in
                    ScreenshotControls.textOption(L("screenshot.crop.aspect.\(aspect.rawValue)"),
                                                  isOn: markup.cropAspect == aspect) {
                        markup.perform(.cropAspect(aspect))
                    }
                }
            }
            TFButton(title: L("screenshot.stitch.canvas.auto"), systemImage: "arrow.counterclockwise") {
                markup.perform(.resetCrop)
            }
        }
        .padding(ScreenshotStitchMetrics.inspectorPadding)
    }
}

struct ScreenshotStitchMarkupPreview: View {
    @ObservedObject var model: ScreenshotStitchModel
    @ObservedObject var markup: ScreenshotStitchAnnotationSession

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                let preview = model.preview
                let isReady = preview?.showsUncroppedCanvas == markup.isCropping
                if let preview {
                    // Keep the scroll view mounted while the matching crop preview renders.
                    ScreenshotStitchEditorHost(preview: preview, markup: markup)
                        .accessibilityIdentifier("screenshot.stitch.annotationCanvas")
                        .opacity(isReady ? 1 : 0)
                        .allowsHitTesting(isReady)
                        .accessibilityHidden(!isReady)
                }
                if !model.isEmpty, !isReady {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            info
                .padding(.horizontal, 16)
                .frame(height: ScreenshotStitchMetrics.infoHeight)
        }
    }

    private var info: some View {
        HStack(spacing: 8) {
            if markup.isCropping {
                Text(L("screenshot.crop.hint"))
                Spacer(minLength: 0)
                ScreenshotControls.promptButton(L("screenshot.edit.cancel")) { markup.perform(.crop) }
                ScreenshotControls.promptButton(L("screenshot.crop.apply"), primary: true) { markup.perform(.applyCrop) }
                    .disabled(markup.cropDraft == nil)
            } else {
                Text(markup.notice ?? model.historyNotice ?? L(hint))
                    .accessibilityIdentifier("screenshot.stitch.annotationHint")
                Spacer(minLength: 0)
                if markup.editor.selectedID != nil {
                    TFButton(title: L("screenshot.stitch.remove"), systemImage: "trash", kind: .plain, iconOnly: true) {
                        markup.deleteMark()
                    }
                }
                ScreenshotControls.optionButton("minus", help: L("screenshot.pin.zoomOut"), isOn: false) {
                    markup.viewport?.zoom(-1)
                }
                Button { markup.viewport?.zoom(0) } label: {
                    Text("\(Int((markup.zoom * 100).rounded()))%").monospacedDigit()
                }
                .buttonStyle(.borderless)
                .help("\(L("screenshot.stitch.fill"))  ⌘0")
                ScreenshotControls.optionButton("plus", help: L("screenshot.pin.zoomIn"), isOn: false) {
                    markup.viewport?.zoom(1)
                }
            }
        }
        .font(.system(size: 11.5))
        .foregroundStyle(TFColors.textTertiary)
        .lineLimit(1)
    }

    private var hint: String {
        if markup.isTyping { return "screenshot.stitch.finishText" }
        if let selection = markup.editor.selected {
            return selection.isResizable ? "screenshot.stitch.moveResizeMark" : "screenshot.stitch.moveMark"
        }
        switch markup.editor.tool {
        case .text: return "screenshot.stitch.typeMark"
        case .counter: return "screenshot.stitch.placeCounter"
        case .callout: return "screenshot.stitch.drawCallout"
        case .mosaic: return "screenshot.stitch.drawMosaic"
        default: return "screenshot.stitch.drawMark"
        }
    }
}
