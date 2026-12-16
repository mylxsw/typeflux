import Darwin
import Foundation

/// A single explicit publication. The receipt is retained beside the generated output
/// on failure; it is not permission to retry the encoder or a possibly committed rename.
final class ScreenRecordingPublication: @unchecked Sendable {
    static let maximumBytes = 8 * 1024 * 1024 * 1024
    private static let slots = AskToolPixelBudget(limit: 2)
    private static let inspectionSlots = AskToolPixelBudget(limit: 2)
    struct Receipt: Codable, Equatable {
        enum Phase: String, Codable { case preparing, prepared, committing, published, unknown, cancelled }
        var id: UUID
        var source: String
        var destination: String
        var bytes: Int
        var phase: Phase
        var displacedName: String? = nil
    }
    enum Failure: Error, LocalizedError, Equatable {
        case unavailable, changed, unknown, duplicate
        var errorDescription: String? {
            switch self {
            case .unknown: L("recording.publicationUnknown")
            default: L("recording.publicationUnavailable")
            }
        }
    }
    typealias Rename = @Sendable (Int32, String, String) throws -> Void
    let destination: URL
    let receiptURL: URL
    private let parent: AskSecureDirectory
    private let journal: AskSecureDirectory
    private let source: ClipboardPlaybackSource
    private let stage: String
    private let target: String
    private let directory: URL
    private let expected: Identity?
    private let approvedDestination: ApprovedDestination?
    private var staged: Identity?
    private let slot: AskToolPixelBudget.Lease
    private let rename: Rename
    private let lock = NSLock()
    private var attempted = false
    private var preserveStage = false
    private var receipt: Receipt
    fileprivate struct Identity: Equatable, Sendable {
        let device: dev_t, inode: ino_t, size: off_t, modified: Int, changed: Int, modifiedNanos: Int, changedNanos: Int
        init(_ value: stat) {
            device = value.st_dev; inode = value.st_ino; size = value.st_size
            modified = value.st_mtimespec.tv_sec; changed = value.st_ctimespec.tv_sec
            modifiedNanos = value.st_mtimespec.tv_nsec; changedNanos = value.st_ctimespec.tv_nsec
        }

        func matchesAfterMove(_ other: Identity) -> Bool {
            device == other.device && inode == other.inode && size == other.size
                && modified == other.modified && modifiedNanos == other.modifiedNanos
        }
    }
    /// A single Save-panel choice, captured before confirmation and held across encoding.
    struct ApprovedDestination: @unchecked Sendable {
        let url: URL
        fileprivate let parent: AskSecureDirectory
        fileprivate let expected: Identity?

        func matches(_ selection: URL) throws -> Bool {
            guard selection.isFileURL, selection.lastPathComponent == url.lastPathComponent else { return false }
            let selectedParent = try AskSecureDirectory.openRoot(selection.deletingLastPathComponent(),
                                                                create: false, privateRoot: false)
            return try ScreenRecordingPublication.sameDirectory(parent, selectedParent) && isCurrent()
        }

        fileprivate func isCurrent() throws -> Bool {
            let reopened = try AskSecureDirectory.openRoot(url.deletingLastPathComponent(), create: false, privateRoot: false)
            return try ScreenRecordingPublication.sameDirectory(parent, reopened)
                && ScreenRecordingPublication.identity(parent, url.lastPathComponent) == expected
        }
    }

    static func captureDestination(_ url: URL, protectedRoot: URL) throws -> ApprovedDestination {
        let name = url.lastPathComponent
        guard url.isFileURL, AskSecureDirectory.validName(name), name.utf8.count <= 255 else { throw Failure.unavailable }
        let parent = try openDestination(url.deletingLastPathComponent(), protectedRoot: protectedRoot, create: false)
        return try ApprovedDestination(url: parent.url.appendingPathComponent(name), parent: parent,
                                       expected: identity(parent, name))
    }

    static func prepare(source: URL, directory: URL, format: ScreenRecordingFormat, name: String?,
                        destination: ApprovedDestination?, protectedRoot: URL,
                        rename: @escaping Rename = { try ScreenRecordingPublication.renameFile($0, $1, $2) },
                        beforeCopy: @escaping @Sendable () -> Void = {}) async throws -> ScreenRecordingPublication {
        try await prepare(source: source, directory: directory, fileExtension: format.rawValue, name: name,
                          destination: destination, protectedRoot: protectedRoot, rename: rename, beforeCopy: beforeCopy)
    }

    static func validateOriginal(_ source: ClipboardPlaybackSource) async throws {
        let slot = try inspectionSlots.acquire(bytes: 1)
        let inspection = Task.detached(priority: .utility) {
            defer { withExtendedLifetime(slot) {} }
            try Task.checkCancellation()
            let input = open(source.url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard input >= 0 else { throw Failure.unavailable }
            defer { close(input) }
            _ = try checkedInput(input, source: source)
            var movie = OriginalMovie(descriptor: input)
            try movie.validate(length: UInt64(source.bytes))
            _ = try checkedInput(input, source: source)
            try source.check()
        }
        try await withTaskCancellationHandler {
            try await inspection.value
            try Task.checkCancellation()
        } onCancel: { inspection.cancel() }
    }

    static func prepareOriginal(source: ClipboardPlaybackSource, directory: URL, name: String,
                                protectedRoot: URL,
                                rename: @escaping Rename = { try ScreenRecordingPublication.renameFile($0, $1, $2) }) async throws -> ScreenRecordingPublication {
        try await prepare(source: source.url, directory: directory, fileExtension: "mov", name: name,
                          destination: nil, protectedRoot: protectedRoot, expectedSource: source, rename: rename)
    }

    private static func prepare(source: URL, directory: URL, fileExtension: String, name: String?,
                        destination: ApprovedDestination?, protectedRoot: URL, expectedSource: ClipboardPlaybackSource? = nil,
                        rename: @escaping Rename = { try ScreenRecordingPublication.renameFile($0, $1, $2) },
                        beforeCopy: @escaping @Sendable () -> Void = {}) async throws -> ScreenRecordingPublication {
        try Task.checkCancellation()
        let slot = try slots.acquire(bytes: 1), cancelled = AskSearchCancellation()
        return try await withTaskCancellationHandler {
            let result = try await Task.detached(priority: .utility) {
                beforeCopy()
                if cancelled.isCancelled { throw CancellationError() }
                return try Self(source: source, directory: directory, fileExtension: fileExtension, name: name,
                         destination: destination, protectedRoot: protectedRoot, expectedSource: expectedSource, slot: slot, rename: rename,
                         cancelled: { cancelled.isCancelled })
            }.value
            try Task.checkCancellation()
            return result
        } onCancel: { cancelled.cancel() }
    }
    private init(source url: URL, directory: URL, fileExtension: String, name: String?, destination chosen: ApprovedDestination?,
                 protectedRoot: URL, expectedSource: ClipboardPlaybackSource?,
                 slot: AskToolPixelBudget.Lease, rename: @escaping Rename,
                 cancelled: () -> Bool) throws {
        source = try ClipboardPlaybackSource(url, limit: Self.maximumBytes)
        guard expectedSource == nil || source == expectedSource else { throw Failure.changed }
        self.slot = slot
        self.rename = rename
        approvedDestination = chosen
        if let chosen {
            let selection = directory.appendingPathComponent(chosen.url.lastPathComponent)
            guard try chosen.matches(selection) else { throw Failure.changed }
            parent = chosen.parent
            self.directory = chosen.url.deletingLastPathComponent()
            target = chosen.url.lastPathComponent
            expected = chosen.expected
        } else {
            parent = try Self.openDestination(directory, protectedRoot: protectedRoot)
            self.directory = try parent.url
            target = try Self.availableTarget(in: parent, name: name, fileExtension: fileExtension)
            expected = nil
        }
        journal = try AskSecureDirectory.openRoot(url.deletingLastPathComponent(), create: false, privateRoot: false)
        destination = self.directory.appendingPathComponent(target)
        let id = UUID(); stage = ".typeflux-recording-" + id.uuidString
        receiptURL = url.deletingLastPathComponent().appendingPathComponent(".publication-" + id.uuidString + ".json")
        receipt = Receipt(id: id, source: url.lastPathComponent, destination: self.destination.path, bytes: Int(source.bytes), phase: .preparing)
        try Self.reserveReceipt(receipt, in: journal, name: receiptURL.lastPathComponent)
        let output = openat(parent.descriptor, stage, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw Failure.unavailable }
        var complete = false
        defer { close(output); if !complete { try? parent.remove(stage) } }
        try Self.copySource(source, to: output, cancelled: cancelled)
        guard let staged = try Self.identity(parent, stage) else { throw Failure.changed }; self.staged = staged
        receipt.phase = .prepared
        try Self.write(receipt, in: journal, name: receiptURL.lastPathComponent)
        complete = true
    }
    private static func openDestination(_ directory: URL, protectedRoot: URL, create: Bool = true) throws -> AskSecureDirectory {
        guard directory.isFileURL, directory.path.utf8.count <= 4096 else { throw Failure.unavailable }
        let root = try AskSecureDirectory.openRoot(protectedRoot, create: true, privateRoot: false).url.path
        let requestedPath = directory.resolvingSymlinksInPath().path
        let resolvedRoot = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
        guard requestedPath != resolvedRoot, !requestedPath.hasPrefix(resolvedRoot + "/") else { throw Failure.unavailable }
        let parent = try AskSecureDirectory.openRoot(directory, create: create, privateRoot: false)
        let actualPath = try parent.url.path
        guard actualPath != root, !actualPath.hasPrefix(root + "/") else { throw Failure.unavailable }
        return parent
    }

    private static func sameDirectory(_ first: AskSecureDirectory, _ second: AskSecureDirectory) throws -> Bool {
        var left = stat(), right = stat()
        guard fstat(first.descriptor, &left) == 0, fstat(second.descriptor, &right) == 0 else { throw Failure.unavailable }
        return left.st_dev == right.st_dev && left.st_ino == right.st_ino
    }

    private static func availableTarget(in parent: AskSecureDirectory, name: String?, fileExtension: String) throws -> String {
        let base = ScreenRecordingLayout.fileName(name ?? "Typeflux Recording")
        for suffix in 0..<10_000 {
            let candidate = base + (suffix == 0 ? "" : " (\(suffix + 1))") + "." + fileExtension
            if try identity(parent, candidate) == nil { return candidate }
        }
        throw Failure.unavailable
    }

    private static func reserveReceipt(_ receipt: Receipt, in journal: AskSecureDirectory, name: String) throws {
        // Hold the directory lock across quota inspection and reservation, including across feature processes.
        try journal.lock()
        defer { _ = flock(journal.descriptor, LOCK_UN) }
        let entries = journal.entries(limit: 1025)
        guard entries.count <= 1024, entries.filter({ $0.hasPrefix(".publication-") }).count < 16 else {
            throw Failure.unavailable
        }
        try journal.createFile(name, data: JSONEncoder().encode(receipt))
    }

    private static func copySource(_ source: ClipboardPlaybackSource, to output: Int32,
                                   cancelled: () -> Bool) throws {
        let input = open(source.url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard input >= 0 else { throw Failure.unavailable }; defer { close(input) }
        var info = try checkedInput(input, source: source)
        let before = Identity(info)
        var buffer = [UInt8](repeating: 0, count: 64 * 1024), total = 0
        while true {
            if cancelled() { throw CancellationError() }
            let count = read(input, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw Failure.unavailable }
            if count == 0 { break }
            guard count <= Self.maximumBytes - total else { throw Failure.unavailable }; total += count
            try buffer.withUnsafeBytes { bytes in
                var offset = 0
                while offset < count {
                    let written = Darwin.write(output, bytes.baseAddress!.advanced(by: offset), count - offset)
                    if written < 0, errno == EINTR { continue }
                    guard written > 0 else { throw Failure.unavailable }; offset += written
                }
            }
        }
        guard total == source.bytes, fstat(input, &info) == 0, Identity(info) == before else { throw Failure.changed }
        try source.check()
    }

    private static func checkedInput(_ input: Int32, source: ClipboardPlaybackSource) throws -> stat {
        var info = stat()
        guard fstat(input, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size == source.bytes, info.st_dev == source.device, info.st_ino == source.inode,
              info.st_mtimespec.tv_sec == source.modified, info.st_mtimespec.tv_nsec == source.modifiedNanos,
              info.st_ctimespec.tv_sec == source.changed, info.st_ctimespec.tv_nsec == source.changedNanos else { throw Failure.changed }
        return info
    }

    /// Small descriptor-relative commit, no IPC or suspension after authorization.
    @MainActor func commit(authorize: () -> Bool) throws -> URL {
        guard lock.withLock({ if attempted { return false }; attempted = true; return true }) else { throw Failure.duplicate }
        try Task.checkCancellation()
        try source.check()
        guard let staged, try parent.url == directory, try Self.identity(parent, stage) == staged,
              try Self.identity(parent, target) == expected else { throw Failure.changed }
        let displaced = expected.map { _ in stage + ".previous" }
        receipt.phase = .committing
        receipt.displacedName = displaced
        try Self.write(receipt, in: journal, name: receiptURL.lastPathComponent)
        guard authorize(), !Task.isCancelled else {
            cancelReceipt()
            throw CancellationError()
        }
        if let displaced, let expected {
            try publishReplacing(expected, displaced: displaced)
        } else {
            try publishExclusively()
        }
        guard (try? parent.url) == directory,
              let published = try? Self.identity(parent, target), published.matchesAfterMove(staged)
        else { throw markUnknown() }
        if let displaced, let expected,
           let claimed = try? Self.identity(parent, displaced), claimed.matchesAfterMove(expected),
           unlinkat(parent.descriptor, displaced, 0) == 0 {
            receipt.displacedName = nil
        }
        receipt.phase = .published
        // Acknowledgement persistence failure cannot undo a successful rename.
        try? Self.write(receipt, in: journal, name: receiptURL.lastPathComponent)
        return destination
    }
    private func publishExclusively() throws {
        preserveStage = true
        do { try rename(parent.descriptor, stage, target) }
        catch { throw markUnknown() }
    }

    private func publishReplacing(_ expected: Identity, displaced: String) throws {
        do {
            guard try approvedDestination?.isCurrent() == true else { throw Failure.changed }
        } catch {
            cancelReceipt()
            throw error
        }
        // Claim the observed file under a private name. Every move is exclusive, including rollback,
        // so a creator appearing after the identity check can never be overwritten.
        guard restoreOrClaim(from: target, to: displaced) else {
            cancelReceipt()
            throw Failure.changed
        }

        do {
            guard let claimed = try Self.identity(parent, displaced), claimed.matchesAfterMove(expected) else {
                throw Failure.changed
            }
            guard try parent.url == directory else { throw Failure.changed }
        } catch {
            guard restoreOrClaim(from: displaced, to: target) else { throw markUnknown() }
            cancelReceipt()
            throw error
        }

        preserveStage = true
        do { try rename(parent.descriptor, stage, target) }
        catch {
            // An empty name can safely be restored. A published or competing file stays in place.
            if restoreOrClaim(from: displaced, to: target) { receipt.displacedName = nil }
            throw markUnknown()
        }
    }

    private func markUnknown() -> Failure {
        preserveStage = true
        receipt.phase = .unknown
        try? Self.write(receipt, in: journal, name: receiptURL.lastPathComponent)
        return .unknown
    }

    private func cancelReceipt() {
        receipt.displacedName = nil
        receipt.phase = .cancelled
        try? Self.write(receipt, in: journal, name: receiptURL.lastPathComponent)
    }

    private func restoreOrClaim(from oldName: String, to newName: String) -> Bool {
        renameatx_np(parent.descriptor, oldName, parent.descriptor, newName, UInt32(RENAME_EXCL)) == 0
    }

    static func renameFile(_ descriptor: Int32, _ source: String, _ destination: String) throws {
        guard renameatx_np(descriptor, source, descriptor, destination, UInt32(RENAME_EXCL)) == 0
        else { throw Failure.unknown }
    }
    private static func identity(_ parent: AskSecureDirectory, _ name: String) throws -> Identity? {
        var value = stat()
        if fstatat(parent.descriptor, name, &value, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return nil }; throw Failure.unavailable
        }
        guard value.st_mode & S_IFMT == S_IFREG, value.st_nlink == 1 else { throw Failure.changed }
        return Identity(value)
    }
    private static func write(_ value: Receipt, in directory: AskSecureDirectory, name: String) throws {
        let data = try JSONEncoder().encode(value)
        guard data.count <= 8192 else { throw Failure.unavailable }
        let temporary = name + ".pending"
        try directory.createFile(temporary, data: data)
        defer { try? directory.remove(temporary) }
        guard renameat(directory.descriptor, temporary, directory.descriptor, name) == 0 else { throw Failure.unavailable }
    }
    deinit { if !preserveStage { try? parent.remove(stage) }; withExtendedLifetime(slot) {} }
}

/// Bounded QuickTime structure inspection for saving original bytes. No codec or sample payload is loaded.
private struct OriginalMovie {
    let descriptor: Int32
    private var remainingBoxes = 1024

    init(descriptor: Int32) { self.descriptor = descriptor }

    private struct Box {
        let kind: String
        let contents: Range<UInt64>
    }

    mutating func validate(length: UInt64) throws {
        let topLevel = try boxes(in: 0..<length)
        let payloads = topLevel.filter { $0.kind == "mdat" && !$0.contents.isEmpty }.map(\.contents)
        guard !payloads.isEmpty, let movie = topLevel.first(where: { $0.kind == "moov" }) else {
            throw ScreenRecordingPublication.Failure.unavailable
        }
        let movieBoxes = try boxes(in: movie.contents)
        guard movieBoxes.contains(where: { $0.kind == "mvhd" && $0.contents.count >= 20 }) else {
            throw ScreenRecordingPublication.Failure.unavailable
        }
        for track in movieBoxes where track.kind == "trak" {
            guard let media = try child("mdia", of: track),
                  let handler = try child("hdlr", of: media), handler.contents.count >= 12,
                  try read(handler.contents.lowerBound + 8, count: 4).elementsEqual("vide".utf8),
                  let info = try child("minf", of: media), let table = try child("stbl", of: info)
            else { continue }
            let offsets = try boxes(in: table.contents).first { $0.kind == "stco" || $0.kind == "co64" }
            guard let offsets, offsets.contents.count >= 8 else { continue }
            let start = offsets.contents.lowerBound
            let count = try integer(start + 4, width: 4)
            let stride: UInt64 = offsets.kind == "stco" ? 4 : 8
            guard count > 0, count * stride == UInt64(offsets.contents.count - 8) else { continue }
            let first = try integer(start + 8, width: Int(stride))
            let last = try integer(start + 8 + (count - 1) * stride, width: Int(stride))
            if payloads.contains(where: { $0.contains(first) }) && payloads.contains(where: { $0.contains(last) }) { return }
        }
        throw ScreenRecordingPublication.Failure.unavailable
    }

    private mutating func child(_ kind: String, of parent: Box) throws -> Box? {
        try boxes(in: parent.contents).first { $0.kind == kind }
    }

    private mutating func boxes(in bounds: Range<UInt64>) throws -> [Box] {
        var offset = bounds.lowerBound
        var result: [Box] = []
        while offset < bounds.upperBound {
            try Task.checkCancellation()
            let available = bounds.upperBound - offset
            guard remainingBoxes > 0, available >= 8 else { throw ScreenRecordingPublication.Failure.unavailable }
            remainingBoxes -= 1
            let size32 = try integer(offset, width: 4)
            let header: UInt64 = size32 == 1 ? 16 : 8
            guard available >= header else { throw ScreenRecordingPublication.Failure.unavailable }
            let size = size32 == 1 ? try integer(offset + 8, width: 8) : size32
            // An unspecified extent cannot prove that a recorder's media payload was fully written.
            guard size >= header, size <= available else { throw ScreenRecordingPublication.Failure.unavailable }
            let kind = String(decoding: try read(offset + 4, count: 4), as: UTF8.self)
            result.append(.init(kind: kind, contents: (offset + header)..<(offset + size)))
            offset += size
        }
        return result
    }

    private func integer(_ offset: UInt64, width: Int) throws -> UInt64 {
        try read(offset, count: width).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    }

    private func read(_ offset: UInt64, count: Int) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        guard pread(descriptor, &bytes, count, off_t(offset)) == count else {
            throw ScreenRecordingPublication.Failure.unavailable
        }
        return bytes
    }
}

/// Poll a single latest value; native callbacks cannot enqueue unbounded MainActor tasks.
final class ScreenRecordingProgressBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0.0
    func offer(_ next: Double) { lock.withLock { if next.isFinite { value = max(value, min(1, max(0, next))) } } }
    var latest: Double { lock.withLock { value } }
}
