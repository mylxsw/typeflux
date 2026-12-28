import AppKit
import Testing
@testable import Typeflux

@Suite(.exclusiveUIState)
@MainActor
struct AskScreenshotModelSwitchTests {
    @Test func switchingModelsPreservesTheQuestionAndSendsBothImages() async throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        let model = fixture.model
        await fixture.api.setCloudModels([
            .init(id: "text", name: "文本模型", vision: false),
            .init(id: "vision", name: "图像模型", vision: true)
        ])
        await model.modelLibrary.refresh(api: fixture.api, token: "token")
        await model.prepareLauncher()
        model.selectModel("cloud:text", launcher: true)
        model.handle(.askAI, image: try readingLog())
        try await fixture.wait { model.launcherDraft.attachedImageCount == 2 }
        model.launcherDraft.storesLocally = false
        let attachments = try #require(model.launcherDraft.attachments)
        let question = "这张读书记录里，哪一天读得最久？"
        model.launcherDraft.text = question

        model.submitLauncher()
        try await fixture.wait { model.submissionIssues[true] != nil }
        #expect(await fixture.api.sends.isEmpty)

        model.selectModel("cloud:vision", launcher: true)
        #expect(model.displayedSubmissionIssue(launcher: true) == nil)
        #expect(model.launcherDraft.attachments == attachments)
        #expect(model.launcherDraft.text == question)

        model.submitLauncher()
        try await fixture.wait { model.selected?.run?.status == "completed" }
        let requests = await fixture.api.sends
        #expect(requests.count == 1)
        let sent = try #require(requests.first)
        #expect(sent.modelRef == "cloud:vision")
        #expect(sent.text == question)
        #expect(sent.attachments?.map(\.image) == attachments.map(\.image))
    }

    private func readingLog() throws -> ScreenshotFollowUpImage {
        let width = 600, height = 3_600
        let bitmap = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                           bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
        NSColor(calibratedRed: 0.92, green: 0.96, blue: 0.94, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        for (index, minutes) in [25, 45, 30, 55, 35, 20, 40].enumerated() {
            let rowOrigin = height - 400 - index * 460
            NSColor.white.setFill()
            NSRect(x: 26, y: rowOrigin, width: 548, height: 335).fill()
            NSColor(calibratedRed: 0.22, green: 0.50, blue: 0.37, alpha: 1).setFill()
            NSRect(x: 64, y: rowOrigin + 68, width: minutes * 8, height: 36).fill()
            ("第 \(index + 1) 天 · \(minutes) 分钟" as NSString).draw(at: NSPoint(x: 64, y: rowOrigin + 196), withAttributes: [
                .font: NSFont.systemFont(ofSize: 42, weight: .semibold), .foregroundColor: NSColor.black
            ])
        }
        return .init(image: try #require(bitmap.makeImage()), scale: 1, isLongImage: true)
    }
}
