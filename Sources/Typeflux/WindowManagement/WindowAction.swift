import CoreGraphics

enum WindowAction: String, CaseIterable, Sendable, Identifiable, Codable {
    case leftHalf, rightHalf, topHalf, bottomHalf
    case topLeft, topRight, bottomLeft, bottomRight
    case firstThird, centerThird, lastThird, firstTwoThirds, lastTwoThirds
    case maximize, almostMaximize, center, restore
    case nextDisplay, previousDisplay

    static let groups: [[Self]] = [
        [.leftHalf, .rightHalf, .topHalf, .bottomHalf],
        [.topLeft, .topRight, .bottomLeft, .bottomRight],
        [.firstThird, .centerThird, .lastThird, .firstTwoThirds, .lastTwoThirds],
        [.maximize, .almostMaximize, .center, .restore],
        [.nextDisplay, .previousDisplay]
    ]

    static let prefix = "window."
    var id: String { Self.prefix + rawValue }

    init?(commandID: String) {
        guard commandID.hasPrefix(Self.prefix) else { return nil }
        self.init(rawValue: String(commandID.dropFirst(Self.prefix.count)))
    }

    var title: String { L(id) }

    var presetKeyCode: Int? {
        switch self {
        case .leftHalf: 123
        case .rightHalf: 124
        case .topHalf: 126
        case .bottomHalf: 125
        case .topLeft: 32
        case .topRight: 34
        case .bottomLeft: 38
        case .bottomRight: 40
        case .maximize: 36
        case .center: 8
        case .restore: 51
        default: nil
        }
    }

    var cyclesSize: Bool { Self.groups[0].contains(self) || Self.groups[1].contains(self) }

    // swiftlint:disable:next cyclomatic_complexity
    func region(fraction: CGFloat = 0.5, portrait: Bool = false) -> CGRect {
        let third: CGFloat = 1 / 3
        let rect: CGRect = switch self {
        case .leftHalf: CGRect(x: 0, y: 0, width: fraction, height: 1)
        case .rightHalf: CGRect(x: 1 - fraction, y: 0, width: fraction, height: 1)
        case .topHalf: CGRect(x: 0, y: 0, width: 1, height: fraction)
        case .bottomHalf: CGRect(x: 0, y: 1 - fraction, width: 1, height: fraction)
        case .topLeft: CGRect(x: 0, y: 0, width: fraction, height: 0.5)
        case .topRight: CGRect(x: 1 - fraction, y: 0, width: fraction, height: 0.5)
        case .bottomLeft: CGRect(x: 0, y: 0.5, width: fraction, height: 0.5)
        case .bottomRight: CGRect(x: 1 - fraction, y: 0.5, width: fraction, height: 0.5)
        case .firstThird: CGRect(x: 0, y: 0, width: third, height: 1)
        case .centerThird: CGRect(x: third, y: 0, width: third, height: 1)
        case .lastThird: CGRect(x: 2 * third, y: 0, width: third, height: 1)
        case .firstTwoThirds: CGRect(x: 0, y: 0, width: 2 * third, height: 1)
        case .lastTwoThirds: CGRect(x: third, y: 0, width: 2 * third, height: 1)
        case .maximize: CGRect(x: 0, y: 0, width: 1, height: 1)
        case .almostMaximize: CGRect(x: 0.06, y: 0.08, width: 0.88, height: 0.84)
        case .center: CGRect(x: 0.22, y: 0.2, width: 0.56, height: 0.6)
        case .restore: CGRect(x: 0.1, y: 0.15, width: 0.5, height: 0.55)
        case .nextDisplay: CGRect(x: 0.55, y: 0.2, width: 0.38, height: 0.6)
        case .previousDisplay: CGRect(x: 0.07, y: 0.2, width: 0.38, height: 0.6)
        }
        if portrait, Self.groups[2].contains(self) {
            return CGRect(x: rect.minY, y: rect.minX, width: rect.height, height: rect.width)
        }
        return rect
    }
}
