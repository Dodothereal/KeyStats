import Foundation

enum Legend: String, CaseIterable {
    case us = "US QWERTY"
    case de = "DE QWERTZ"
    case fr = "FR AZERTY"
    case uk = "UK QWERTY"
    static var system: Legend {
        let id =
            (UserDefaults.standard.persistentDomain(forName: "com.apple.HIToolbox")?[
                "AppleCurrentKeyboardLayoutInputSourceID"] as? String ?? "").lowercased()
        if id.contains("german") { return .de }
        if id.contains("french") { return .fr }
        if id.contains("british") { return .uk }
        return .us
    }
}
struct Cap {
    var id: Int
    var x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat
    var row: Int, finger: Int
    var iso = false
}
struct Board {
    static let fKeys = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90,
    ]
    static let digits = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29]
    static let letters = [
        12, 13, 14, 15, 17, 16, 32, 34, 31, 35, 0, 1, 2, 3, 5, 4, 38, 40, 37, 6, 7, 8, 9, 11, 45, 46,
    ]
    static let groups = [
        "Letters", "Numbers", "Symbols", "Modifiers", "Editing", "Navigation", "Function", "Numpad",
    ]
    static let rows = ["Function", "Number", "Top", "Home", "Bottom", "Space", "Navigation", "Numpad"]
    static let pad = [71, 81, 75, 67, 89, 91, 92, 78, 86, 87, 88, 69, 83, 84, 85, 76, 82, 65, 95]
    static let special = [
        53: "Escape", 51: "Delete", 48: "Tab", 57: "Caps Lock", 36: "Return", 56: "Left Shift", 60: "Right Shift",
        63: "Fn", 59: "Left Control", 62: "Right Control", 58: "Left Option", 61: "Right Option", 55: "Left Cmd",
        54: "Right Cmd", 49: "Space", 123: "Left", 124: "Right", 125: "Down", 126: "Up", 117: "Fwd Del",
        114: "Help", 115: "Home", 119: "End", 116: "Page Up", 121: "Page Down", 71: "Clear", 76: "Enter",
        72: "Volume Up", 73: "Volume Down", 74: "Mute",
    ]
    static let glyphs = [
        53: "⎋", 51: "⌫", 48: "⇥", 57: "⇪", 36: "↩", 56: "⇧", 60: "⇧", 63: "fn", 59: "⌃", 62: "⌃", 58: "⌥",
        61: "⌥", 55: "⌘", 54: "⌘", 49: "␣", 123: "◀", 124: "▶", 125: "▼", 126: "▲", 117: "⌦", 115: "↖", 119: "↘",
        116: "⇞", 121: "⇟", 76: "⌤",
    ]
    static let ids: [Int: String] = {
        var ids = [
            53: "Escape", 51: "Backspace", 48: "Tab", 57: "CapsLock", 36: "Enter", 56: "ShiftLeft",
            60: "ShiftRight", 63: "Fn", 59: "ControlLeft", 62: "ControlRight", 58: "AltLeft", 61: "AltRight",
            55: "MetaLeft", 54: "MetaRight", 49: "Space", 123: "ArrowLeft", 124: "ArrowRight", 125: "ArrowDown",
            126: "ArrowUp", 117: "Delete", 114: "Insert", 115: "Home", 119: "End", 116: "PageUp", 121: "PageDown",
            71: "NumLock", 76: "NumpadEnter", 72: "AudioVolumeUp", 73: "AudioVolumeDown", 74: "AudioVolumeMute",
            50: "Backquote", 10: "IntlBackslash", 27: "Minus", 24: "Equal", 33: "BracketLeft", 30: "BracketRight",
            42: "Backslash", 41: "Semicolon", 39: "Quote", 43: "Comma", 47: "Period", 44: "Slash",
            81: "NumpadEqual", 75: "NumpadDivide", 67: "NumpadMultiply", 78: "NumpadSubtract", 69: "NumpadAdd",
            65: "NumpadDecimal",
        ]
        for (i, key) in fKeys.enumerated() { ids[key] = "F\(i+1)" }
        for (i, key) in digits.enumerated() { ids[key] = "Digit\((i+1)%10)" }
        for (k, c) in zip(letters, "QWERTYUIOPASDFGHJKLZXCVBNM") { ids[k] = "Key\(c)" }
        for (i, k) in [82, 83, 84, 85, 86, 87, 88, 89, 91, 92].enumerated() { ids[k] = "Numpad\(i)" }
        return ids
    }()

    // O(1) static 128-entry tables for hot-path lookups.
    static let isPadTable: [Bool] = {
        var t = [Bool](repeating: false, count: 128)
        for k in pad where k >= 0 && k < 128 { t[k] = true }
        return t
    }()
    static let groupTable: [String] = {
        let padSet = Set(pad)
        let letterSet = Set(letters)
        let digitSet = Set(digits)
        let fSet = Set(fKeys)
        let editSet: Set<Int> = [53, 48, 36, 49, 51, 117]
        return (0..<128).map { k in
            if padSet.contains(k) { return "Numpad" }
            if letterSet.contains(k) { return "Letters" }
            if digitSet.contains(k) { return "Numbers" }
            if modifierBit(k) != 0 || k == 57 || k == 63 { return "Modifiers" }
            if fSet.contains(k) || (72...74).contains(k) { return "Function" }
            if editSet.contains(k) { return "Editing" }
            if k >= 114 { return "Navigation" }
            return "Symbols"
        }
    }()
    static let idTable: [String?] = (0..<128).map { ids[$0] }

    private static var cache = [Int: Board]()
    static func cached(_ layout: Legend, pc: Bool = false) -> Board {
        let key: Int
        switch layout {
        case .us: key = pc ? 1 : 0
        case .de: key = pc ? 3 : 2
        case .fr: key = pc ? 5 : 4
        case .uk: key = pc ? 7 : 6
        }
        if let existing = cache[key] { return existing }
        let created = Board(layout, pc: pc)
        cache[key] = created
        return created
    }

    let layout: Legend, pc: Bool
    var caps = [Cap]()
    var byID = [Int: Cap]()
    var names = [Int: String]()
    var shifted = [Int: String]()
    private var capsByKey = [Cap?](repeating: nil, count: 128)
    private var nameTable = [String](repeating: "", count: 128)
    private var glyphTable = [String](repeating: "", count: 128)
    var width: CGFloat { pc ? 15 : 14.5 }
    init(_ layout: Legend, pc: Bool = false) {
        self.layout = layout
        self.pc = pc
        let iso = layout != .us
        names = Self.special
        for (i, k) in Self.fKeys.enumerated() { names[k] = "F\(i+1)" }
        let alphabet =
            layout == .de
            ? "QWERTZUIOPASDFGHJKLYXCVBNM"
            : layout == .fr ? "AZERTYUIOPQSDFGHJKLWXCVBN," : "QWERTYUIOPASDFGHJKLZXCVBNM"
        for (k, c) in zip(Self.letters, alphabet) { names[k] = String(c) }
        let digitFaces = layout == .fr ? "&é\"'(§è!çà" : "1234567890"
        let shiftFaces = [Legend.de: "!\"§$%&/()=", .fr: "1234567890", .uk: "!@£$%^&*()", .us: "!@#$%^&*()"][
            layout]!
        for (k, c) in zip(Self.digits, digitFaces) { names[k] = String(c) }
        for (k, c) in zip(Self.digits, shiftFaces) { shifted[k] = String(c) }
        var marks = [
            50: "\u{60}~", 10: "§±", 27: "-_", 24: "=+", 33: "[{", 30: "]}", 42: "\\|", 41: ";:", 39: "'\"",
            43: ",<", 47: ".>", 44: "/?",
        ]
        if layout == .de {
            marks = [
                10: "^°", 50: "<>", 27: "ß?", 24: "´\u{60}", 33: "Ü", 30: "+*", 42: "#'", 41: "Ö", 39: "Ä",
                43: ",;", 47: ".:", 44: "-_",
            ]
        }
        if layout == .fr {
            marks = [
                10: "@#", 50: "<>", 27: ")°", 24: "-_", 33: "^¨", 30: "$*", 42: "\u{60}£", 41: "M", 39: "ù%",
                46: ",?", 43: ";.", 47: ":/", 44: "=+",
            ]
        }
        for (k, pair) in marks {
            names[k] = String(pair.prefix(1))
            if pair.count > 1 { shifted[k] = String(pair.suffix(1)) }
        }
        for (k, s) in zip(
            Self.pad,
            [
                "Clear", "=", "/", "×", "7", "8", "9", "−", "4", "5", "6", "+", "1", "2", "3", "Enter", "0",
                layout == .de || layout == .fr ? "," : ".", ",",
            ])
        { names[k] = s }
        if pc {
            names.merge([
                55: "Left Win", 54: "Right Win", 58: "Left Alt", 61: "Right Alt", 51: "Backspace", 36: "Enter",
            ]) { _, new in new }
        }
        let fingers = [
            "0001233667899999", "001233667899999", "00123366789999", "0012336678999",
            iso ? "0001233667899" : "001233667899", "",
        ]
        func row(
            _ r: Int, _ ids: [Int], _ widths: [Int: CGFloat] = [:], x start: CGFloat = 0, y: CGFloat? = nil,
            h: CGFloat = 1
        ) {
            var x = start
            for (i, id) in ids.enumerated() {
                let w = widths[id] ?? 1
                let finger: Int
                if r == 7 {
                    finger = min(9, 6 + Int(x - start))
                } else if r == 5 {
                    finger = id == 49 ? -1 : id == 55 || id == 58 ? 4 : id == 54 || id == 61 ? 5 : x < 5 ? 0 : 9
                } else {
                    finger = Int(String(Array(fingers[r])[i]))!
                }
                let enter = iso && id == 36
                let cap = Cap(
                    id: id, x: x, y: y ?? CGFloat(r), w: w, h: enter || id == 76 ? 2 : h, row: enter ? 3 : r,
                    finger: finger, iso: enter)
                caps.append(cap)
                byID[id] = cap
                if id >= 0 && id < 128 { capsByKey[id] = cap }
                x += w
            }
        }
        row(0, [53] + Array(Self.fKeys.prefix(12)) + [pc ? 117 : -1], [53: 1.5, 117: 1.5])
        row(1, [iso ? 10 : 50] + Self.digits + [27, 24, 51], [51: pc ? 2 : 1.5])
        row(
            2, [48, 12, 13, 14, 15, 17, 16, 32, 34, 31, 35, 33, 30, iso ? 36 : 42],
            [48: 1.5, 36: pc ? 1.5 : 1, 42: pc ? 1.5 : 1])
        row(3, [57, 0, 1, 2, 3, 5, 4, 38, 40, 37, 41, 39, iso ? 42 : 36], [57: 1.75, 36: pc ? 2.25 : 1.75])
        row(
            4, (iso ? [56, 50] : [56]) + [6, 7, 8, 9, 11, 45, 46, 43, 47, 44, 60],
            [56: iso ? 1.25 : 2.25, 60: pc ? 2.75 : 2.25])
        if pc {
            row(5, [59, 55, 58, 49, 61, 54, 62], [59: 1.25, 55: 1.25, 58: 1.25, 49: 5.25])
        } else {
            row(5, [63, 59, 58, 55, 49, 54, 61], [55: 1.25, 49: 5, 54: 1.25])
        }
        let end: CGFloat = pc ? 15 : 14.5
        row(5, [126], x: end - 2, y: 5, h: 0.5)
        row(5, [123, 125, 124], x: end - 3, y: 5.5, h: 0.5)
        for (r, keys) in [
            [106, 64, 79, 80], [71, 81, 75, 67], [89, 91, 92, 78], [86, 87, 88, 69], [83, 84, 85, 76], [82, 65],
        ].enumerated() {
            row(7, keys, [82: 2], x: end + 0.36, y: CGFloat(r))
        }
        for k in 0..<128 {
            let n = names[k] ?? "Key \(k)"
            nameTable[k] = n
            glyphTable[k] = (pc && (k == 54 || k == 55)) ? "Win" : (Self.glyphs[k] ?? n)
        }
    }
    @inline(__always)
    func cap(_ k: Int) -> Cap? {
        if (k & ~127) == 0 { return capsByKey[k] }
        return byID[k]
    }
    @inline(__always)
    func name(_ k: Int) -> String {
        if (k & ~127) == 0 { return nameTable[k] }
        if k >= 128 { return chordKeys(k).map { glyph($0) }.joined(separator: " ") }
        return names[k] ?? "Key \(k)"
    }
    @inline(__always)
    func glyph(_ k: Int) -> String {
        if (k & ~127) == 0 { return glyphTable[k] }
        if pc && (k == 54 || k == 55) { return "Win" }
        return Self.glyphs[k] ?? name(k)
    }
    @inline(__always)
    func group(_ k: Int) -> String {
        if (k & ~127) == 0 { return Self.groupTable[k] }
        return "Symbols"
    }
}
