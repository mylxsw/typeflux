import AppKit
import ApplicationServices
import Foundation
import Testing
@testable import Typeflux

@Suite("Delivery platform boundaries", .exclusiveUIState)
@MainActor
struct TextDeliveryPlatformTests {
    @Test(arguments: Array(AXTextInjector.opaqueContainerRoles).sorted(), [true, false])
    func authorizedOpaqueSelectionSurvivesWriteBackValidation(role: String, elementMatches: Bool) {
        let capability = AXTextInjector.targetCapability(
            role: role, hasSelectedRange: false, hasSettableTextAttributes: false
        )
        let safety = AXTextInjector.replacementSafety(
            source: "clipboard-copy", selectedRange: nil, isEditable: false, isFocusedTarget: true,
            selectedText: "selected text", intent: .explicitSelectionAction, capability: capability
        )
        #expect(safety == .verifiedPaste)
        #expect(AXTextInjector.capturedSelectionStillMatches(
            source: "clipboard-copy", elementMatches: elementMatches,
            capturedRange: nil, currentRange: nil,
            capturedText: "selected text", currentText: "selected text",
            capturedRole: role, currentRole: role,
            capturedPosition: CGPoint(x: 10, y: 10), currentPosition: CGPoint(x: 10, y: 10),
            capturedSize: CGSize(width: 400, height: 300), currentSize: CGSize(width: 400, height: 300),
            windowElementMatches: true, capturedWindowTitle: "Draft", currentWindowTitle: "Draft"
        ))
    }

    @Test(arguments: Array(AXTextInjector.nonEditableFalsePositiveRoles.subtracting(AXTextInjector.opaqueContainerRoles)).sorted())
    func knownNonEditableRolesRemainRejectedAtWriteBack(role: String) {
        #expect(!AXTextInjector.capturedSelectionStillMatches(
            source: "clipboard-copy", elementMatches: true,
            capturedRange: nil, currentRange: nil,
            capturedText: "selected text", currentText: "selected text",
            capturedRole: role, currentRole: role,
            windowElementMatches: true, capturedWindowTitle: "Draft", currentWindowTitle: "Draft"
        ))
    }

    @Test func opaqueSelectionStillRejectsChangedTextOrLostTarget() {
        #expect(!AXTextInjector.capturedSelectionStillMatches(
            source: "clipboard-copy", elementMatches: true,
            capturedRange: nil, currentRange: nil,
            capturedText: "original", currentText: "different",
            capturedRole: "AXWindow", currentRole: "AXWindow",
            windowElementMatches: true, capturedWindowTitle: "Draft", currentWindowTitle: "Draft"
        ))
        #expect(!AXTextInjector.capturedSelectionStillMatches(
            source: "clipboard-copy", elementMatches: false,
            capturedRange: nil, currentRange: nil,
            capturedText: "original", currentText: "original",
            capturedRole: "AXWindow", currentRole: "AXWindow",
            windowElementMatches: false, capturedWindowTitle: "Draft", currentWindowTitle: "Other"
        ))
    }

    @Test(arguments: [TextTargetCapability.opaque, .writable], ["clipboard-copy", "accessibility"])
    func explicitSelectionCanReplaceWithoutAXRange(capability: TextTargetCapability, source: String) {
        let safety = AXTextInjector.replacementSafety(
            source: source, selectedRange: nil, isEditable: false, isFocusedTarget: true,
            selectedText: " selected text ", intent: .explicitSelectionAction, capability: capability
        )
        #expect(safety == .verifiedPaste)
        let snapshot = TextSelectionSnapshot(
            selectedText: " selected text ", source: source, isEditable: false,
            isFocusedTarget: true, replacementSafety: safety
        )
        #expect(snapshot.canReplaceSelection)
        #expect(!WorkflowOverlayPresentationPolicy.shouldPresentResultDialog(for: snapshot))
    }

    @Test func explicitCopyDoesNotAuthorizeKnownReadOnlyOrMissingContext() {
        for capability: TextTargetCapability? in [.notWritable, nil] {
            #expect(AXTextInjector.replacementSafety(
                source: "clipboard-copy", selectedRange: nil, isEditable: false, isFocusedTarget: true,
                selectedText: "selected", intent: .explicitSelectionAction, capability: capability
            ) == .resultOnly)
        }
        #expect(AXTextInjector.replacementSafety(
            source: "clipboard-copy", selectedRange: nil, isEditable: false, isFocusedTarget: false,
            selectedText: "selected", intent: .explicitSelectionAction, capability: .opaque
        ) == .resultOnly)
        #expect(AXTextInjector.replacementSafety(
            source: "clipboard-copy", selectedRange: nil, isEditable: false, isFocusedTarget: true,
            selectedText: "", intent: .explicitSelectionAction, capability: .opaque
        ) == .resultOnly)
        #expect(AXTextInjector.replacementSafety(
            source: "clipboard-copy", selectedRange: nil, isEditable: false, isFocusedTarget: true,
            selectedText: "selected", intent: .automaticInsertion, capability: .opaque
        ) == .resultOnly)
    }

    @Test(arguments: ["generated", "\n\nWork with ChatGPT", "different", ""])
    func incompatibleOrStaleExternalEvidenceIsNotFailure(after: String) async {
        let observation = await TextDeliveryObserver.observe(
            text: "generated", before: "\n\nWork with ChatGPT",
            range: CFRange(location: 0, length: 0), read: { after }, pause: {}
        )
        #expect(observation == .unavailable)
        #expect(observation.result(method: .paste) == .unconfirmed(.paste))
    }

    @Test(arguments: [false, true])
    func externalEditorNeverUsesUnverifiedAXWrite(hasRange: Bool) async throws {
        let backend = AXTextDeliveryBackend(injector: AXTextInjector(), selection: nil)
        let target = AXTextDeliveryBackend.Target.external(.init(
            element: AXUIElementCreateApplication(getpid()), processID: getpid(),
            range: hasRange ? CFRange(location: 0, length: 0) : nil,
            before: "Work with ChatGPT"
        ))
        let result = try await backend.writeNative("generated", to: target)
        if case .unsupported = result {} else {
            Issue.record("External editors must use one verified paste, never an AX success acknowledgement")
        }
    }

    @Test(arguments: ["AXSheet", "AXWindow"])
    func containingWindowStopsAtTheRootBoundary(role: String) {
        var parentRead = false
        #expect(FocusedTextTargetResolver.containingWindow(
            of: 0, role: { _ in role },
            parent: { _ in parentRead = true; return Optional<Int>.none }, depthLimit: 20
        ) == 0)
        #expect(!parentRead)
    }

    @Test(arguments: ["AXSheet", "AXWindow"])
    func containingWindowFindsTheNearestBoundary(boundaryRole: String) {
        let roles = [0: "AXTextField", 1: "AXGroup", 2: boundaryRole, 3: "AXWindow"]
        #expect(FocusedTextTargetResolver.containingWindow(
            of: 0, role: { roles[$0] }, parent: { $0 < 3 ? $0 + 1 : nil }, depthLimit: 20
        ) == 2)
    }

    @Test func containingWindowKeepsTheInnermostSheet() {
        let roles = [0: "AXTextField", 1: "AXSheet", 2: "AXSheet", 3: "AXWindow"]
        #expect(FocusedTextTargetResolver.containingWindow(
            of: 0, role: { roles[$0] }, parent: { $0 < 3 ? $0 + 1 : nil }, depthLimit: 20
        ) == 1)
    }

    @Test(arguments: [false, true])
    func containingWindowDoesNotInventAMissingBoundary(missingRole: Bool) {
        #expect(FocusedTextTargetResolver.containingWindow(
            of: 0, role: { _ in missingRole ? nil : "AXTextField" },
            parent: { _ in Optional<Int>.none }, depthLimit: 20
        ) == nil)
    }

    @Test func containingWindowTraversesNodesWithMissingRoles() {
        #expect(FocusedTextTargetResolver.containingWindow(
            of: 0, role: { $0 == 1 ? "AXSheet" : nil },
            parent: { $0 == 0 ? 1 : nil }, depthLimit: 20
        ) == 1)
    }

    @Test(arguments: [19, 20])
    func containingWindowInspectsAtMostTwentyNodes(boundaryDepth: Int) {
        var reads: [Int] = []
        let window = FocusedTextTargetResolver.containingWindow(
            of: 0, role: { reads.append($0); return $0 == boundaryDepth ? "AXSheet" : "AXGroup" },
            parent: { $0 + 1 }, depthLimit: 20
        )
        #expect(window == (boundaryDepth == 19 ? 19 : nil))
        #expect(reads == Array(0 ..< 20))
    }

    @Test(arguments: [0, 1, 20])
    func containingWindowBoundsCyclicParentChains(depthLimit: Int) {
        var reads = 0
        #expect(FocusedTextTargetResolver.containingWindow(
            of: 0, role: { _ in reads += 1; return "AXGroup" },
            parent: { 1 - $0 }, depthLimit: depthLimit
        ) == nil)
        #expect(reads == depthLimit)
    }

    @Test(arguments: ["AXWindow", "AXSheet", "AXWebArea", "AXScrollArea"])
    func focusSearchFindsActualFocusedDescendant(rootRole: String) {
        let result = FocusedTextTargetResolver.resolve(
            root: 0, role: { $0 == 0 ? rootRole : "AXTextArea" },
            nestedFocus: { _ in nil }, focused: { $0 == 2 },
            children: { $0 == 0 ? [1, 2] : [] }, matches: { (left: Int, right: Int) in left == right }
        )
        #expect(result == 2)
    }

    @Test func applicationFocusFallsBackOnlyWhenTheFocusedControlIsMissing() {
        #expect(FocusedTextTargetResolver.applicationRoot(
            focusedElement: { Optional<Int>.none }, focusedWindow: { 7 }
        ) == 7)
        var readWindow = false
        #expect(FocusedTextTargetResolver.applicationRoot(
            focusedElement: { 3 }, focusedWindow: { readWindow = true; return 7 }
        ) == 3)
        #expect(!readWindow)
        #expect(FocusedTextTargetResolver.applicationRoot(
            focusedElement: { Optional<Int>.none }, focusedWindow: { Optional<Int>.none }
        ) == nil)
        #expect(FocusedTextTargetResolver.applicationRoot(
            focusedElement: { Optional<Int>.none }, focusedWindow: { Optional<Int>.none },
            focusedWindowInWindowList: { 9 }
        ) == 9)
    }

    @Test func windowListRecoveryRequiresExactlyOneFocusedWindow() {
        #expect(FocusedTextTargetResolver.uniquelyFocusedWindow([1, 2, 3], isFocused: { $0 == 2 }) == 2)
        #expect(FocusedTextTargetResolver.uniquelyFocusedWindow([1, 2, 3], isFocused: { _ in false }) == nil)
        #expect(FocusedTextTargetResolver.uniquelyFocusedWindow([1, 2, 3], isFocused: { $0 > 1 }) == nil)
    }

    @Test func slowFocusAttributesRetainTheExplicitTarget() {
        var time: TimeInterval = 0
        let result = FocusedTextTargetResolver.resolve(
            root: 0, role: { _ in time = 1; return "AXWindow" },
            nestedFocus: { _ in nil }, focused: { _ in false }, children: { _ in [] },
            matches: { (left: Int, right: Int) in left == right },
            budget: TextFocusSearchBudget(seconds: 0.5, now: { time })
        )
        #expect(result == 0)
    }

    @Test func zeroLengthCaretOnAnUnfocusedGroupDoesNotAuthorizePromotion() {
        // AXGroup may expose [0, 0] without AXValue or AXFocused. Its capability
        // must not make it the target instead of the explicit focused window.
        #expect(AXTextInjector.targetCapability(
            role: "AXGroup", hasSelectedRange: true, hasSettableTextAttributes: false
        ) == .writable)
        let result = FocusedTextTargetResolver.resolve(
            root: 0, role: { $0 == 0 ? "AXWindow" : "AXGroup" },
            nestedFocus: { _ in nil }, focused: { _ in false }, children: { $0 == 0 ? [1] : [] },
            matches: { (left: Int, right: Int) in left == right }
        )
        #expect(result == 0)
    }

    @Test(arguments: ["AXWindow", "AXSheet"])
    func focusSearchDoesNotChooseAnUnfocusedEditableSibling(rootRole: String) {
        let result = FocusedTextTargetResolver.resolve(
            root: 0, role: { $0 == 0 ? rootRole : "AXTextArea" },
            nestedFocus: { _ in nil }, focused: { _ in false },
            children: { $0 == 0 ? [1] : [] }, matches: { (left: Int, right: Int) in left == right }
        )
        #expect(result == 0)
    }

    @Test func sheetFocusSearchFindsTheFocusedFieldInsideGroups() {
        let roles = [0: "AXSheet", 1: "AXTextField", 2: "AXGroup", 3: "AXTextField"]
        let children = [0: [1, 2], 2: [3]]
        #expect(FocusedTextTargetResolver.resolve(
            root: 0, role: { roles[$0] }, nestedFocus: { _ in nil }, focused: { $0 == 3 },
            children: { children[$0] ?? [] }, matches: { (left: Int, right: Int) in left == right }
        ) == 3)
    }

    @Test func sheetFocusSearchRetainsAnEmptySheet() {
        #expect(FocusedTextTargetResolver.resolve(
            root: 0, role: { _ in "AXSheet" }, nestedFocus: { _ in nil }, focused: { _ in false },
            children: { _ in [] }, matches: { (left: Int, right: Int) in left == right }
        ) == 0)
    }

    @Test(arguments: [false, true], ["accessibility", "clipboard-copy"])
    func sheetContainerDoesNotAuthorizeReplacement(hasTextAttributes: Bool, source: String) {
        let capability = AXTextInjector.targetCapability(
            role: "AXSheet", hasSelectedRange: hasTextAttributes, hasSettableTextAttributes: hasTextAttributes
        )
        #expect(capability == .notWritable)
        #expect(AXTextInjector.replacementSafety(
            source: source, selectedRange: CFRange(location: 0, length: 5),
            isEditable: false, isFocusedTarget: true, selectedText: "Funny",
            intent: .explicitSelectionAction, capability: capability
        ) == .resultOnly)
    }

    @Test func windowOnlyEditorRetainsOpaquePasteCapability() {
        let resolved = FocusedTextTargetResolver.resolve(
            root: 0, role: { _ in "AXWindow" }, nestedFocus: { _ in nil },
            focused: { _ in true }, children: { _ in [] },
            matches: { (left: Int, right: Int) in left == right }
        )
        #expect(resolved == 0)
        #expect(AXTextInjector.targetCapability(
            role: "AXWindow", hasSelectedRange: false, hasSettableTextAttributes: false
        ) == .opaque)
        #expect(AXTextInjector.targetCapability(
            role: "AXButton", hasSelectedRange: false, hasSettableTextAttributes: false
        ) == .notWritable)
    }

    @Test func textCursorButtonCanReceiveCurrentInputWithoutAppName() {
        #expect(AXTextDeliveryBackend.allowsOpaqueTextButtonInsertion(
            role: "AXButton", domClasses: ["flex", "cursor-text", "rounded"]
        ))
        #expect(!AXTextDeliveryBackend.allowsOpaqueTextButtonInsertion(
            destination: .selection(TextSelectionSnapshot()),
            role: "AXButton", domClasses: ["cursor-text"]
        ))
    }

    @Test func ordinaryButtonsAndTextContainersDoNotUseButtonException() {
        #expect(!AXTextDeliveryBackend.allowsOpaqueTextButtonInsertion(
            role: "AXButton", domClasses: ["cursor-pointer"]
        ))
        #expect(!AXTextDeliveryBackend.allowsOpaqueTextButtonInsertion(
            role: "AXButton", domClasses: []
        ))
        #expect(!AXTextDeliveryBackend.allowsOpaqueTextButtonInsertion(
            role: "AXStaticText", domClasses: ["cursor-text"]
        ))
    }

    @Test(arguments: ["AXWindow", "AXSheet"])
    func focusSearchFollowsExplicitFocusChainAndRejectsCycles(rootRole: String) {
        let roles = [0: rootRole, 1: "AXGroup", 2: "AXTextArea"]
        #expect(FocusedTextTargetResolver.resolve(
            root: 0, role: { roles[$0] }, nestedFocus: { $0 + 1 },
            focused: { _ in false }, children: { _ in [] }, matches: { (left: Int, right: Int) in left == right }
        ) == 2)
        #expect(FocusedTextTargetResolver.resolve(
            root: 0, role: { _ in "AXGroup" }, nestedFocus: { 1 - $0 },
            focused: { _ in false }, children: { _ in [] }, matches: { (left: Int, right: Int) in left == right }
        ) == nil)
    }

    @Test(arguments: ["AXButton", "AXWebArea"])
    func focusSearchKeepsDirectTargetForCapabilityClassification(role: String) {
        #expect(FocusedTextTargetResolver.resolve(
            root: 0, role: { _ in role }, nestedFocus: { _ in nil },
            focused: { _ in false }, children: { _ in [] }, matches: { (left: Int, right: Int) in left == right }
        ) == 0)
    }

    @Test func focusSearchBoundsMalformedChildrenAndExpiredBudget() {
        var calls = 0
        let result = FocusedTextTargetResolver.resolve(
            root: 0, role: { _ in "AXWindow" }, nestedFocus: { _ in nil },
            focused: { _ in false }, children: { _ in calls += 1; return [0, 1, 2, 3] }, matches: { (left: Int, right: Int) in left == right },
            budget: TextFocusSearchBudget(nodes: 8, seconds: 10)
        )
        #expect(result == 0)
        #expect(calls <= 4)
        #expect(FocusedTextTargetResolver.resolve(
            root: 0, role: { _ in "AXTextArea" }, nestedFocus: { _ in nil },
            focused: { _ in true }, children: { _ in [] }, matches: { (left: Int, right: Int) in left == right },
            budget: TextFocusSearchBudget(nodes: 0)
        ) == nil)
    }

    @Test(arguments: [false, true])
    func clipboardRestoresOnlyItsOwnPayload(userCopiedAgain: Bool) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("original", forType: .string)
        let injector = AXTextInjector()
        let backend = AXTextDeliveryBackend(injector: injector, selection: nil, pasteboard: board)
        let clipboard = try await backend.prepareClipboard()
        #expect(board.string(forType: .string) == "original")
        #expect(injector.writeTransientPasteboardString("generated", to: board))
        clipboard.changeCount = board.changeCount
        clipboard.dispatchedAt = ProcessInfo.processInfo.systemUptime - 2
        if userCopiedAgain {
            board.clearContents()
            board.setString("new user copy", forType: .string)
        }
        await backend.finishClipboard(clipboard, confirmed: false)
        #expect(board.string(forType: .string) == (userCopiedAgain ? "new user copy" : "original"))
    }

    @Test func unusedClipboardSnapshotDoesNotOverwriteNewCopy() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let backend = AXTextDeliveryBackend(injector: AXTextInjector(), selection: nil, pasteboard: board)
        let clipboard = try await backend.prepareClipboard()
        board.clearContents()
        board.setString("new copy", forType: .string)
        await backend.finishClipboard(clipboard, confirmed: true)
        #expect(board.string(forType: .string) == "new copy")
    }

    @Test func cancellationDoesNotSkipClipboardCleanup() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("original", forType: .string)
        let injector = AXTextInjector()
        let backend = AXTextDeliveryBackend(injector: injector, selection: nil, pasteboard: board)
        let clipboard = try await backend.prepareClipboard()
        #expect(injector.writeTransientPasteboardString("result", to: board))
        clipboard.changeCount = board.changeCount
        clipboard.dispatchedAt = ProcessInfo.processInfo.systemUptime - 0.14
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await backend.finishClipboard(clipboard, confirmed: true)
        }
        await task.value
        #expect(board.string(forType: .string) == "original")
    }

    @Test func clipboardCaptureKeepsSelectionWhitespace() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let injector = AXTextInjector()
        let selected = injector.readSelectedTextViaCopy(milliseconds: 30, pasteboard: board) {
            board.clearContents()
            board.setString("  original\n", forType: .string)
        }
        #expect(selected == "  original\n")
    }

    @Test func focusSearchStopsAtBothLimits() {
        var clock: TimeInterval = 0
        var nodes = TextFocusSearchBudget(nodes: 2, seconds: 10, now: { clock })
        let taken1 = nodes.take()
        #expect(taken1)
        let taken2 = nodes.take()
        #expect(taken2)
        let taken3 = nodes.take()
        #expect(!taken3)
        var time = TextFocusSearchBudget(nodes: 100, seconds: 0.5, now: { clock })
        let taken4 = time.take()
        #expect(taken4)
        clock = 0.5
        let taken5 = time.take()
        #expect(!taken5)
        var zero = TextFocusSearchBudget(nodes: -1, seconds: 10)
        let taken6 = zero.take()
        #expect(!taken6)
    }

    @Test func textOperationLeasePreventsCopyDuringDeliveryAndSupportsCancellation() async throws {
        let injector = AXTextInjector()
        try await injector.acquireTextOperation()
        let waiting = Task { try await injector.acquireTextOperation() }
        waiting.cancel()
        do { try await waiting.value; Issue.record("Expected cancellation") }
        catch { #expect(error is CancellationError) }
        #expect(injector.deliveryInProgress)
        injector.deliveryInProgress = false
        try await injector.acquireTextOperation()
        #expect(injector.deliveryInProgress)
        injector.deliveryInProgress = false
    }

    @Test func unknownPersonaContextCannotWrite() async {
        let injector = AXTextInjector()
        await #expect(throws: TextDeliveryError.selectionChanged) {
            try await injector.deliver(text: "new", to: .selection(TextSelectionSnapshot()))
        }
        #expect(!injector.deliveryInProgress)
    }

    @Test func axSelectionCanAuthorizePasteWithoutRangeButCopyCannot() {
        #expect(AXTextInjector.replacementSafety(
            source: "accessibility", selectedRange: nil, isEditable: true,
            isFocusedTarget: true, selectedText: "raw selection"
        ) == .verifiedPaste)
        #expect(AXTextInjector.replacementSafety(
            source: "clipboard-copy", selectedRange: nil, isEditable: true,
            isFocusedTarget: true, selectedText: "copied whole line"
        ) == .resultOnly)
        #expect(AXTextInjector.capturedSelectionStillMatches(
            source: "accessibility", elementMatches: true, capturedRange: nil, currentRange: nil,
            capturedText: "raw selection", currentText: "raw selection",
            capturedRole: "AXTextArea", currentRole: "AXTextArea", capturedWindowTitle: nil, currentWindowTitle: nil
        ))
    }

    @Test(arguments: [1, 3, 5])
    func observationIsBoundedAndAcceptsDelayedEdits(visibleAt: Int) async {
        var reads = 0
        let result = await TextDeliveryObserver.confirm(text: "new", before: "old", range: CFRange(location: 0, length: 3)) {
            reads += 1
            return reads >= visibleAt ? "new" : "old"
        } pause: {}
        #expect(result == (visibleAt <= 4))
        #expect(reads == min(visibleAt, 4))
    }

    @Test func missingBaselineAndReadErrorsNeverConfirm() async {
        var reads = 0
        #expect(await !TextDeliveryObserver.confirm(text: "new", before: nil, range: nil) {
            reads += 1
            return "new"
        } pause: {})
        #expect(reads == 0)
        #expect(await !TextDeliveryObserver.confirm(text: "new", before: "old", range: CFRange(location: 0, length: 3)) {
            throw TextDeliveryError.noInput
        } pause: {})
    }
}
