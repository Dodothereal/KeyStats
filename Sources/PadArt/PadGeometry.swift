import CoreGraphics

extension PadDevice {
    var artRatio: CGFloat { self == .macBook ? 1.6 : 160 / 114.9 }
    var artInset: CGFloat { self == .macBook ? 0.002 : 0.004 }
    var artCorner: CGFloat { self == .macBook ? 0.032 : 0.063 }
    var artDepth: CGFloat { self == .macBook ? 0 : 0.021 }
    var sensorRows: Int { self == .macBook ? 70 : 80 }
}

/// One projection for the housing, moving surface and position overlay. All
/// rectangles use canvas points. Only the outer case can extend past the crop.
struct PadGeometry {
    let size: CGSize
    let device: PadDevice
    let combined: Bool
    var keyboard: CGRect {
        guard combined else { return .zero }
        let s = pad.width / Self.bookPadWidth
        return CGRect(x: pad.midX - 417 * s, y: pad.minY - 370 * s, width: 834 * s, height: 354 * s)
    }
    let pad: CGRect
    let glass: CGRect
    let radius: CGFloat

    static let bookWidth: CGFloat = 1000
    static let bookHeight: CGFloat = 422
    static let bookPadWidth: CGFloat = 462
    static let bookPadTop: CGFloat = 102

    init(size: CGSize, device: PadDevice, expanded: Bool, combined: Bool = false) {
        self.combined = combined && device == .macBook
        self.size = size
        self.device = device
        let w = size.width, h = size.height
        guard w > 0, h > 0 else {
            pad = .zero
            glass = .zero
            radius = 0
            return
        }
        let width, top: CGFloat
        switch device {
        case .macBook where self.combined:
            let s = min(w / Self.bookWidth, h / 722)
            width = s * Self.bookPadWidth
            top = (h - s * 722) / 2 + s * (300 + Self.bookPadTop)
        case .macBook:
            // On narrow screens the crop falls in the gutters between keys.
            let zoom = expanded ? min(2.03, max(1, 1420 / w))
                : (w <= 655 ? Self.bookWidth / (10.5 * 55.2) : 1)
            let s = min(w * zoom / Self.bookWidth, h / Self.bookHeight)
            width = s * Self.bookPadWidth
            top = (h - s * Self.bookHeight) / 2 + s * Self.bookPadTop
        case .magic:
            let aspect = 1 / device.artRatio + device.artDepth
            width = min(w, h / aspect)
            top = (h - width * aspect) / 2
        }
        pad = CGRect(x: (w - width) / 2, y: top, width: width, height: width / device.artRatio)
        let inset = width * device.artInset
        glass = pad.insetBy(dx: inset, dy: inset)
        radius = width * (device.artCorner - device.artInset)
    }
}

enum PadArtwork {
    static func cornerRadius(width: CGFloat, device: PadDevice) -> CGFloat {
        width * device.artCorner
    }
}
