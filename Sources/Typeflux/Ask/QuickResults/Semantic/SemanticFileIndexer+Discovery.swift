import Foundation

extension SemanticFileIndexer {
    // A directory is marked complete only after its final frame. Replaying an interrupted frame
    // inserts the same paths, so restart cannot lose descendants or create duplicate work.
    // swiftlint:disable:next function_parameter_count function_body_length cyclomatic_complexity
    static func discover(scope: AskFileScope, store: SemanticFileStore, reader: AskFileReading,
                         roots: [String]? = nil,
                         paused: () -> Bool, cancelled: () -> Bool, summary: inout Summary,
                         progress: (Summary) -> Void, preparing: Bool = true) throws {
        if cancelled() { throw CancellationError() }
        try store.setStage(roots == nil ? .scanning : .incremental)
        if roots != nil {
            try store.record(.subtreeScans)
        }
        if preparing { try store.beginDiscovery(scope: scope, roots: roots) }
        let previousStage = summary.stage
        summary.stage = .discovering
        let progressInterval: Duration = .milliseconds(500)
        let clock = ContinuousClock()
        // Brief subtree scans should not interrupt the processing status.
        var nextProgress = clock.now
        if previousStage == .processing { nextProgress += progressInterval }
        var reportedProgress = false
        while let path = try store.nextDirectory() {
            try waitWhilePaused(paused, cancelled: cancelled)
            var failed = false, writeFailure: Error?
            var next: AskDirectoryCursor?
            if scope.includes(path, isDirectory: true), !SemanticFilePolicy.isLegacyMediaArtifact(path),
               path != SemanticModel.directory.path {
                do {
                    let cursor = try store.directoryCursor(path)
                    try reader.stream(.init(operation: .directory, path: path, scope: scope, limit: nil,
                                            directoryCursor: cursor, paced: true),
                                      isCancelled: cancelled) { response in
                        if cancelled() {
                            return false
                        }
                        do {
                            try waitWhilePaused(paused, cancelled: cancelled)
                        } catch { writeFailure = error; return false }
                        if let code = response.error, code != ENOENT, code != ENOTDIR {
                            failed = true
                        }
                        do {
                            let scannedBeforeFrame = summary.scanned
                            if response.more != true {
                                next = response.directoryCursor
                            }
                            for mount in response.skippedMounts ?? [] {
                                try store.recordDirectories([mount]); try store.finishDirectory(mount, failed: true)
                            }
                            // Even an injected reader's large frame is committed in bounded transactions.
                            for start in stride(from: 0, to: response.entries.count, by: 128) {
                                try waitWhilePaused(paused, cancelled: cancelled)
                                let entries = response.entries[start ..< min(start + 128, response.entries.count)]
                                var directories: [String] = [], files: [(String, SemanticMediaPriority)] = []
                                for entry in entries {
                                    guard scope.includes(entry.path, isDirectory: entry.kind != .file) else { continue }
                                    if response.inspected == nil {
                                        summary.scanned += 1
                                    }
                                    if entry.kind == .folder {
                                        directories.append(entry.path)
                                    }
                                    if entry.kind == .file, SemanticFilePolicy.allows(entry.path) {
                                        files.append((entry.path, SemanticMediaPriority.of(entry.path)))
                                    }
                                }
                                try store.recordDirectories(directories)
                                summary.discovered += try store.discover(files)
                            }
                            summary.scanned += response.inspected ?? 0
                            try store.record(.scanned, count: response.inspected ?? response.entries.count)
                            if response.more != true {
                                try store.checkpointDirectory(path, cursor: next)
                            }
                            let now = clock.now
                            if summary.scanned > scannedBeforeFrame, now >= nextProgress {
                                nextProgress = now + progressInterval
                                reportedProgress = true
                                progress(summary)
                            }
                        } catch { writeFailure = error; return false }
                        return true
                    }
                } catch is SemanticWorkBudget.Interrupted {
                    try store.setStage(.waiting)
                    try SemanticWorkBudget.current?.checkpoint(cancelled: cancelled)
                    continue
                } catch {
                    if cancelled() {
                        throw CancellationError()
                    }
                    if let reader = reader as? SemanticScopedFileReader, reader.isUnavailable(after: error) {
                        throw Failure.serviceUnavailable
                    }
                    failed = true
                }
            }
            if cancelled() {
                throw CancellationError()
            }
            if let writeFailure {
                throw writeFailure
            }
            if next != nil, !failed {
                continue
            }
            try waitWhilePaused(paused, cancelled: cancelled)
            try store.finishDirectory(path, failed: failed)
            if failed {
                summary.skipped += 1
            }
        }
        // Includes entries committed by an earlier process during this scan.
        summary.discovered = try store.lock.withLock { try store.count("discovery") }
        summary.stage = previousStage
        if previousStage == .processing, reportedProgress {
            progress(summary)
        }
    }
}
