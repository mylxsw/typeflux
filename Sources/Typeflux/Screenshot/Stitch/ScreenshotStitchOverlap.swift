import CoreGraphics
import Foundation

/// Finds what two images of the same content, captured one after the other, repeat: the header both
/// start with (a title or navigation bar), the bottom bar both end with, and the rows the upper one's
/// end shares with the lower one's start. Seamless stitching cuts those, so a chat or a page captured
/// in parts reads as one.
///
/// It reuses the scrolling capture's row signatures. Being wrong costs content, so it only answers
/// when the rows line up well and over a real stretch; otherwise the pair is joined as it is.
enum ScreenshotStitchOverlap {
    struct Match: Equatable {
        /// Rows cut from the bottom of the upper image: its bottom bar, which the lower one shows again.
        var upperTrimBottom: Int
        /// Rows cut from the top of the lower image: its header and the overlapping rows.
        var lowerTrimTop: Int
        var header: Int
        var overlap: Int
    }

    /// Fewer shared rows than this is not trusted as an overlap.
    static let minimumOverlap = 24
    /// Share of detailed overlapping rows that must match.
    static let requiredMatchRatio = 0.92
    /// At least this many detailed rows must take part, so blank areas prove nothing.
    static let minimumDetailedRows = 12
    /// Candidate offsets checked in full after the vote.
    static let checkedCandidates = 6

    static func signature(of image: CGImage) -> ScrollFrameSignature? {
        ScrollFrameSignature(image: image)
    }

    // swiftlint:disable cyclomatic_complexity
    /// - Returns: nil when the images are not the same width or nothing lines up with confidence.
    static func match(upper: ScrollFrameSignature, lower: ScrollFrameSignature) -> Match? {
    // swiftlint:enable cyclomatic_complexity
        guard upper.width == lower.width, upper.height > minimumOverlap, lower.height > minimumOverlap else {
            return nil
        }
        // The same image twice repeats everything; there is nothing to cut.
        if upper.height == lower.height, (0 ..< upper.height).allSatisfy({ upper.row($0, matches: $0, of: lower) }) {
            return nil
        }
        let limit = min(upper.height, lower.height) / ScrollStitcher.maxFixedShare
        var header = 0
        while header < limit, upper.row(header, matches: header, of: lower) { header += 1 }
        var footer = 0
        while footer < limit,
              upper.row(upper.height - 1 - footer, matches: lower.height - 1 - footer, of: lower) { footer += 1 }
        // Identical images, or a header and footer that meet: nothing to tell apart.
        guard header + footer < min(upper.height, lower.height) - minimumOverlap else { return nil }
        let upperEnd = upper.height - footer
        let lowerStart = header, lowerEnd = lower.height - footer
        guard lowerEnd - lowerStart > minimumOverlap, upperEnd - header > minimumOverlap else { return nil }

        // Vote: a detailed row of the lower content found in the upper content proposes where the lower
        // content starts in the upper image.
        var positions: [UInt64: [Int]] = [:]
        for row in header ..< upperEnd where upper.isDetailed[row] {
            positions[upper.hashes[row], default: []].append(row)
        }
        var votes: [Int: Int] = [:]
        let probe = min(lowerEnd, lowerStart + max(minimumOverlap * 8, (lowerEnd - lowerStart) / 2))
        for row in lowerStart ..< probe where lower.isDetailed[row] {
            guard let found = positions[lower.hashes[row]], found.count <= ScrollStitcher.maxVotesPerHash else {
                continue
            }
            for position in found {
                let start = position - (row - lowerStart)
                if start >= header, upperEnd - start >= minimumOverlap { votes[start, default: 0] += 1 }
            }
        }
        let candidates = votes.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(checkedCandidates).map(\.key)
        var best: (start: Int, ratio: Double)?
        for start in candidates {
            guard let ratio = matchRatio(upper: upper, lower: lower, upperStart: start, upperEnd: upperEnd,
                                         lowerStart: lowerStart, lowerEnd: lowerEnd) else { continue }
            // The longest overlap that checks out wins a tie, so a repeated row inside it is not taken.
            if ratio >= requiredMatchRatio, best.map({ ratio > $0.ratio || (ratio == $0.ratio && start < $0.start) })
                ?? true {
                best = (start, ratio)
            }
        }
        guard let best else { return nil }
        let overlap = upperEnd - best.start
        return Match(upperTrimBottom: footer, lowerTrimTop: header + overlap, header: header, overlap: overlap)
    }

    // swiftlint:disable function_parameter_count
    /// The share of detailed rows that match when the lower content starts at `upperStart`; nil when
    /// too few rows take part.
    static func matchRatio(upper: ScrollFrameSignature, lower: ScrollFrameSignature, upperStart: Int,
                           upperEnd: Int, lowerStart: Int, lowerEnd: Int) -> Double? {
    // swiftlint:enable function_parameter_count
        let overlap = upperEnd - upperStart
        guard overlap >= minimumOverlap, lowerStart + overlap <= lowerEnd else { return nil }
        var detailed = 0, matched = 0
        for offset in 0 ..< overlap {
            let upperRow = upperStart + offset, lowerRow = lowerStart + offset
            let matches = upper.row(upperRow, matches: lowerRow, of: lower)
            if upper.isDetailed[upperRow] || lower.isDetailed[lowerRow] {
                detailed += 1
                if matches { matched += 1 }
            } else if !matches {
                // A plain row that differs still breaks the overlap.
                detailed += 1
            }
        }
        guard detailed >= minimumDetailedRows else { return nil }
        return Double(matched) / Double(detailed)
    }
}
