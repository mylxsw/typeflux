import Foundation
import ImageIO
import os
import UniformTypeIdentifiers

/// One screenshot on its way to, or back from, an image host.
struct ImageHostUploadJob: Identifiable, Equatable {
    enum State: Equatable {
        case uploading(progress: Double)
        case succeeded(url: String, expiresAt: Date?)
        case failed(ImageHostError)
        case cancelled
    }

    /// How long each step took, for the log and the evidence of a release.
    struct Timing: Equatable {
        var encode: TimeInterval = 0
        var upload: TimeInterval = 0
        var total: TimeInterval = 0
        var bytes = 0
    }

    let id: UUID
    var hostID: UUID
    var hostName: String
    var provider: ImageHostProvider
    var state: State
    var format: UploadLinkFormat
    var timing = Timing()
    /// Kept until the job is dismissed, so a failed upload can be retried or saved.
    let png: Data
    let pixelWidth: Int
    let pixelHeight: Int
    let createdAt: Date
    var savedLocally: URL?

    var link: String? {
        guard case let .succeeded(url, _) = state else { return nil }
        return format.text(for: url)
    }

    var isFinished: Bool {
        if case .uploading = state { return false }
        return true
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.hostID == rhs.hostID && lhs.hostName == rhs.hostName && lhs.state == rhs.state
            && lhs.format == rhs.format && lhs.timing == rhs.timing && lhs.savedLocally == rhs.savedLocally
    }
}

/// Encodes, uploads and hands out the link of screenshots: on success the link goes on the clipboard in the
/// chosen format and into clipboard history with the image; on failure the clipboard is left alone and the job
/// stays until the user retries, picks another host, saves the image or dismisses it.
@MainActor
final class ImageHostUploadService: ObservableObject {
    private static let logger = Logger(subsystem: "ai.gulu.app.typeflux", category: "ImageHostUpload")

    @Published private(set) var jobs: [ImageHostUploadJob] = []

    let settings: ImageHostSettingsStore
    private let client: ImageHostClient
    private let writeLink: (String) -> Void
    private let recordClipboard: (ImageHostUploadJob, ClipboardUpload) -> Void
    private let saveLocally: (Data, Date) throws -> URL
    private let now: () -> Date
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var completions: [UUID: (Bool) -> Void] = [:]

    /// Called when Settings needs to open, e.g. from a failure that settings can fix.
    var onOpenSettings: () -> Void = {}

    init(settings: ImageHostSettingsStore, client: ImageHostClient = .live,
         writeLink: @escaping (String) -> Void = UploadedLinkPasteboard.write,
         recordClipboard: @escaping (ImageHostUploadJob, ClipboardUpload) -> Void = { _, _ in },
         saveLocally: @escaping (Data, Date) throws -> URL,
         now: @escaping () -> Date = Date.init) {
        self.settings = settings
        self.client = client
        self.writeLink = writeLink
        self.recordClipboard = recordClipboard
        self.saveLocally = saveLocally
        self.now = now
    }

    /// No upload is running; the screenshot process may retire.
    var isIdle: Bool { tasks.isEmpty }

    /// The hosts the editor offers, the default first in its own field.
    var hostSettings: ImageHostSettings { settings.settings }

    /// Starts uploading the PNG to the host, or to the default host when `hostID` is nil.
    @discardableResult
    func upload(_ png: Data, pixelWidth: Int, pixelHeight: Int, to hostID: UUID?,
                completion: ((Bool) -> Void)? = nil) -> UUID {
        let current = settings.settings
        let host = current.host(hostID)
        let job = ImageHostUploadJob(
            id: UUID(), hostID: host?.id ?? UUID(), hostName: host?.displayName ?? "",
            provider: host?.provider ?? .custom, state: .uploading(progress: 0), format: current.copyFormat,
            png: png, pixelWidth: pixelWidth, pixelHeight: pixelHeight, createdAt: now()
        )
        jobs.append(job)
        completions[job.id] = completion
        start(job.id, host: host, settings: current)
        return job.id
    }

    /// Uploads a finished or failed job again, to the same host or another one.
    func retry(_ id: UUID, on hostID: UUID? = nil) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), jobs[index].isFinished else { return }
        let current = settings.settings
        let host = current.host(hostID ?? jobs[index].hostID) ?? current.defaultHost
        jobs[index].hostID = host?.id ?? jobs[index].hostID
        jobs[index].hostName = host?.displayName ?? jobs[index].hostName
        jobs[index].provider = host?.provider ?? jobs[index].provider
        jobs[index].state = .uploading(progress: 0)
        jobs[index].timing = .init()
        start(id, host: host, settings: current)
    }

    func cancel(_ id: UUID) {
        tasks[id]?.cancel()
    }

    /// Removes a finished job; a running one is cancelled first.
    func dismiss(_ id: UUID) {
        cancel(id)
        tasks[id] = nil
        jobs.removeAll { $0.id == id }
        completions.removeValue(forKey: id)?(false)
    }

    /// Writes the link again in another format and remembers that format for the next upload.
    func copy(_ id: UUID, as format: UploadLinkFormat) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), case let .succeeded(url, _) = jobs[index].state
        else { return }
        jobs[index].format = format
        writeLink(format.text(for: url))
        settings.update { $0.copyFormat = format }
    }

    /// Saves a job's image to the screenshot folder, e.g. after an upload failed.
    @discardableResult
    func saveLocally(_ id: UUID) -> URL? {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return nil }
        if let saved = jobs[index].savedLocally { return saved }
        do {
            let url = try saveLocally(jobs[index].png, jobs[index].createdAt)
            jobs[index].savedLocally = url
            return url
        } catch {
            Self.logger.error("Saving the screenshot failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    func openSettings() { onOpenSettings() }

    // MARK: - Running

    private func start(_ id: UUID, host: ImageHost?, settings current: ImageHostSettings) {
        tasks[id]?.cancel()
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        guard let host else { return finish(id, .failure(.noHost), timing: .init()) }
        guard let secret = settings.secret(for: host.id), !secret.isEmpty else {
            return finish(id, .failure(.missingSecret), timing: .init())
        }
        let credentials = S3Credentials(accessKeyID: host.accessKeyID, secretAccessKey: secret)
        let client = client
        let imageFormat = current.imageFormat
        let date = job.createdAt
        let png = job.png
        tasks[id] = Task { [weak self] in
            let started = Date()
            var timing = ImageHostUploadJob.Timing()
            let result: Result<URL, ImageHostError>
            do {
                let encoded = try await Task.detached(priority: .userInitiated) {
                    try Self.encode(png, as: imageFormat)
                }.value
                timing.encode = Date().timeIntervalSince(started)
                timing.bytes = encoded.count
                let key = ImageHostPathTemplate.key(host.pathTemplate, date: date, ext: imageFormat.fileExtension,
                                                    filename: Self.filename(for: date))
                let uploadStarted = Date()
                let url = try await client.upload(encoded, key: key, contentType: imageFormat.contentType, to: host,
                                                  credentials: credentials) { progress in
                    Task { @MainActor [weak self] in self?.report(progress, for: id) }
                }
                timing.upload = Date().timeIntervalSince(uploadStarted)
                result = .success(url)
            } catch {
                result = .failure(ImageHostError.from(error))
            }
            timing.total = Date().timeIntervalSince(started)
            self?.finish(id, result, timing: timing, host: host)
        }
    }

    private func report(_ progress: Double, for id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }),
              case let .uploading(previous) = jobs[index].state,
              progress >= 1 || progress - previous >= 0.01 else { return }
        jobs[index].state = .uploading(progress: progress)
    }

    private func finish(_ id: UUID, _ result: Result<URL, ImageHostError>, timing: ImageHostUploadJob.Timing,
                        host: ImageHost? = nil) {
        tasks[id] = nil
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].timing = timing
        switch result {
        case let .success(url):
            let expiresAt = host?.linkKind == .presigned ? jobs[index].createdAt
                .addingTimeInterval(min(host?.presignExpiry ?? 0, 604_800)) : nil
            jobs[index].state = .succeeded(url: url.absoluteString, expiresAt: expiresAt)
            let job = jobs[index]
            writeLink(job.format.text(for: url.absoluteString))
            recordClipboard(job, ClipboardUpload(url: url.absoluteString, format: job.format, hostName: job.hostName,
                                                 provider: job.provider, expiresAt: expiresAt))
            if settings.settings.keepsLocalCopy { saveLocally(id) }
            Self.logger.info("""
            Uploaded \(timing.bytes, privacy: .public) bytes to \(host?.endpoint ?? "", privacy: .public) \
            encode=\(Int(timing.encode * 1000), privacy: .public)ms upload=\(Int(timing.upload * 1000), privacy: .public)ms \
            total=\(Int(timing.total * 1000), privacy: .public)ms
            """)
        case .failure(.cancelled):
            jobs[index].state = .cancelled
        case let .failure(error):
            jobs[index].state = .failed(error)
            Self.logger.error("Upload failed: \(String(describing: error), privacy: .public)")
        }
        if let host, result.isSuccessOrFailure {
            let succeeded = (try? result.get()) != nil
            settings.update { $0.record(.init(succeeded: succeeded, date: self.now()), for: host.id, used: true) }
        }
        completions.removeValue(forKey: id)?((try? result.get()) != nil)
    }

    // MARK: - Encoding

    /// The PNG as is, or re-encoded as an 85% JPEG.
    nonisolated static func encode(_ png: Data, as format: UploadImageFormat) throws -> Data {
        guard format == .jpeg else { return png }
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw ImageHostError.encodingFailed }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw ImageHostError.encodingFailed }
        let options = [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary
        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination) else { throw ImageHostError.encodingFailed }
        return output as Data
    }

    /// "screenshot-20261208-102103", for the {filename} variable: ASCII, so links stay readable.
    nonisolated static func filename(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "screenshot-" + formatter.string(from: date)
    }
}

private extension Result where Failure == ImageHostError {
    /// Cancelling says nothing about whether the host works.
    var isSuccessOrFailure: Bool {
        if case .failure(.cancelled) = self { return false }
        return true
    }
}
