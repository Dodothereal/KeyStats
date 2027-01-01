import Foundation

/// While the pipe is busy these bits describe the *next* publication. Every
/// bit except companion requests a KSS1 frame, even a status-only change.
struct MenuPublication: OptionSet {
    let rawValue: UInt8
    static let keyboard = Self(rawValue: 1 << 0)
    static let full = Self(rawValue: 1 << 1)
    static let reset = Self(rawValue: 1 << 2)
    static let timeChanged = Self(rawValue: 1 << 3)
    static let openUpdates = Self(rawValue: 1 << 4)
    static let updateStatusChanged = Self(rawValue: 1 << 5)
    static let companion = Self(rawValue: 1 << 6)
}

private extension Data {
    mutating func put<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}

enum MenuWire {
    static let maxPayload = 4 * 1024 * 1024
    static let keyboardMagic: UInt32 = 0x3153534B  // KSS1
    static let companionMagic: UInt32 = 0x3150534B // KSP1

    static func companion(_ payload: Data?) -> Data? {
        guard let payload, payload.count <= maxPayload else { return nil }
        var result = Data(capacity: 8 + payload.count)
        result.put(companionMagic)
        result.put(UInt32(payload.count))
        result.append(payload)
        return result
    }
}

/// Encode additional pending hours one at a time. Never accumulate an
/// unbounded collection of SQLite baselines during an extended write outage.
private struct MenuRows {
    private(set) var paces = Data()
    private(set) var hours = Data()
    private(set) var paceCount: UInt16 = 0
    private(set) var hourCount: UInt16 = 0
    private var remainingHold = Int.max

    mutating func append(_ bucket: MenuHour, keys: MenuKeys, historical: Bool, limit: Int) throws {
        let pace = bucket.pace
        let includePace = historical || pace.presses > 0
        let count = keys.count
        let additional = (includePace ? 14 : 0) + (count > 0 ? 6 + 22 * count : 0)
        guard paceCount < UInt16.max, hourCount < UInt16.max,
              hours.count + paces.count + additional <= limit else {
            throw StatsError("Live stats exceed the dashboard frame limit.")
        }
        let hour = Int32(clamping: bucket.number)
        if includePace {
            paceCount += 1
            paces.put(hour)
            paces.put(UInt16(pace.active))
            paces.put(UInt32(clamping: pace.peak))
            paces.put(UInt32(clamping: pace.presses))
        }
        guard count > 0 else { return }
        hourCount += 1
        hours.put(hour)
        hours.put(UInt16(count))
        keys.forEach { key in
            let value = bucket.counts[key]!
            // A corrupted or saturated row must not invalidate an otherwise
            // complete snapshot. The receiver enforces both duration bounds.
            let releases = UInt32(clamping: value.releases)
            let ms = min(value.ms, remainingHold, Int(releases) * 3_600_000)
            remainingHold -= ms
            hours.put(UInt16(key))
            hours.put(UInt32(clamping: value.presses))
            hours.put(UInt64(ms))
            hours.put(releases)
            hours.put(UInt32(clamping: value.repeats))
        }
    }
}

extension MenuKeyboard {
    private func rows(_ live: MenuLive, full: Bool, limit: Int) throws -> MenuRows {
        guard let storage else { throw StatsError("Stats storage unavailable.") }
        if live.current?.number != hour {
            let current = try storage.read(hour: hour)
            if let delta = pending.first(where: { $0.number == hour }) { current.overlay(delta) }
            live.current = current
        }
        let current = live.current!
        var result = MenuRows()
        try result.append(current, keys: full ? current.keys : live.dirty, historical: false, limit: limit)
        if full {
            for delta in pending where delta.number != hour {
                let prior = try storage.read(hour: delta.number)
                prior.overlay(delta)
                try result.append(prior, keys: prior.keys, historical: true, limit: limit)
            }
        }
        return result
    }

    /// The dashboard replaces a whole hour from a full frame. If *any*
    /// baseline fails, send status only and retry without clearing dirty keys.
    func frame(_ request: MenuPublication, listening: Bool, paused: Bool, now: Int = time(nil),
               retryAfter: (Int) -> Void) -> Data? {
        guard let live else { return nil }
        var flags: UInt8 = 0
        if listening { flags |= 1 }
        if paused { flags |= 2 }
        if request.contains(.reset) { flags |= 4 }
        if request.contains(.openUpdates) { flags |= 32 }
        if request.contains(.updateStatusChanged) { flags |= 64 }

        var speedData = Data()
        speed.recent(at: now) { offset, count in
            speedData.put(offset)
            speedData.put(count)
        }
        live.reloadHistory = live.reloadHistory || request.contains(.timeChanged)
        let full = live.needsFull || live.current == nil || live.reloadHistory ||
            !request.isDisjoint(with: [.reset, .full])
        let rows: MenuRows
        do {
            let reserved = 16 + speedData.count + min(problem?.utf8.count ?? 0, Int(UInt16.max))
            rows = try self.rows(live, full: full, limit: MenuWire.maxPayload - reserved)
            if full { flags |= 8 }
            if live.reloadHistory { flags |= 16 }
            live.needsFull = false
            live.reloadHistory = false
            live.readRetries = 0
            live.dirty = MenuKeys()
        } catch {
            rows = MenuRows()
            live.needsFull = true
            if live.readRetries == 0 && problem == nil { problem = "Couldn't load live stats. Retrying…" }
            retryAfter(1 << live.readRetries)
            live.readRetries = min(5, live.readRetries + 1)
        }

        let message = (problem ?? "").utf8.prefix(Int(UInt16.max))
        let size = 16 + speedData.count + rows.paces.count + rows.hours.count + message.count
        var data = Data(capacity: size + 8)
        data.put(MenuWire.keyboardMagic)
        data.put(UInt32(size))
        data.put(flags)
        data.put(Int64(speedData.isEmpty ? 0 : (speed.anchor ?? 0)))
        data.put(UInt8(speedData.count / 5))
        data.append(speedData)
        data.put(rows.paceCount)
        data.append(rows.paces)
        data.put(rows.hourCount)
        data.append(rows.hours)
        data.put(UInt16(message.count))
        data.append(contentsOf: message)
        problem = nil
        return data
    }
}
