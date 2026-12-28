import AppKit
import Testing
@testable import Typeflux

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct FeedbackAttachmentCellTests {

    @Test func `the cell reads the current attachment each time`() {
        var attachment = FeedbackAttachment(filename: "a.mp4", kind: .video, state: .uploading)
        let id = attachment.id
        let cell = FeedbackAttachmentCell(attachmentID: id) { $0 == id ? attachment : nil }
        #expect(cell.cellSize().width == FeedbackAttachmentCell.videoSize.width)
        attachment.kind = .file
        #expect(cell.cellSize().width == FeedbackAttachmentCell.fileSize.width)
        #expect(!cell.wantsToTrackMouse())
        #expect(cell.cellBaselineOffset() == .zero)
    }

    @Test func `durations are formatted as minutes and seconds`() {
        #expect(FeedbackAttachmentCell.formattedDuration(0) == "0:00")
        #expect(FeedbackAttachmentCell.formattedDuration(65.4) == "1:05")
        #expect(FeedbackAttachmentCell.formattedDuration(600) == "10:00")
        #expect(FeedbackAttachmentCell.formattedDuration(-3) == "0:00")
    }

    @Test func `only failed and refused states are errors`() {
        #expect(FeedbackAttachmentState.failed("x").isError && FeedbackAttachmentState.rejected("x").isError)
        for state in [FeedbackAttachmentState.preparing(progress: 0.5), .uploading, .uploaded("u")] {
            #expect(!state.isError)
        }
    }

    @Test func `state flags drive submit and progress`() {
        #expect(FeedbackAttachmentState.uploaded("u").isReady && !FeedbackAttachmentState.uploaded("u")
            .isBlockingSubmit)
        for state in [FeedbackAttachmentState.preparing(progress: nil), .uploading] {
            #expect(state.isInProgress && state.isBlockingSubmit && !state.isReady && state.uploadedURL == nil)
        }
        for state in [FeedbackAttachmentState.failed("x"), .rejected("y")] {
            #expect(!state.isInProgress && state.isBlockingSubmit)
        }
        #expect(FeedbackAttachmentState.uploaded("u").uploadedURL == "u")
    }
}
