import Foundation

/// Deterministic daily fixtures from Ply Trackpad. Sample and personal data
/// have separate origins, even if a recording was exported from this screen.
enum PadDemo {
    static func rows(from startDay: Int, through endDay: Int) -> [PadRow] {
        guard startDay <= endDay else { return [] }
        var result = [PadRow]()
        for day in max(startDay, endDay - 59)...endDay { result += sample(day) }
        return result
    }

    private static func sample(_ day: Int) -> [PadRow] {
        var seed = UInt32(truncatingIfNeeded: day)
        func random() -> Double {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Double(seed) / 4_294_967_296
        }
        func normal() -> Double { (random() + random() + random() + random() - 2) * 1.72 }
        func crop(_ n: Double) -> Double { (max(0.018, min(0.982, n)) * 10_000).rounded() / 10_000 }
        func limit(_ center: Double, _ delta: Double) -> Double {
            min(0.93 - abs(delta) / 2, max(0.07 + abs(delta) / 2, center))
        }
        let shift = normal() * 0.028, hourOffset = normal() * 0.55
        let count = Int(((510 + 465 * random()) * ((day + 3) % 7 >= 5 ? 0.5 : 1)).rounded())
        let sessions = [9.4, 10.7, 11.6, 14.2, 15.6, 16, 18.5, 21.3]
        var rows = [(Double, PadRow)]()
        rows.reserveCapacity(count)
        for _ in 0..<count {
            let time = max(0, min(23.99, sessions[Int(random() * 8)] + hourOffset + normal() * 0.78))
            let hour = day * 24 + Int(time)
            let hand = random()
            if random() >= (time < 13 ? 0.38 : 0.47) {
                let secondary = random() < 0.123
                let profile: (Double, Double, Double, Double)
                if secondary { profile = (0.78, 0.765, 0.043, 0.045) }
                else if hand < 0.48 { profile = (0.284, 0.734, 0.039, 0.045) }
                else if hand < 0.74 { profile = (0.461, 0.536, 0.046, 0.057) }
                else if hand < 0.89 { profile = (0.218, 0.779, 0.04, 0.048) }
                else { profile = (0.48, 0.46, 0.188, 0.184) }
                let v = normal(), duration = Int((68 + random() * 117).rounded())
                let p = CGPoint(x: crop(profile.0 + shift + normal() * profile.2 - v * 0.025),
                                y: crop(profile.1 + v * profile.3))
                rows.append((time, PadRow(hour: hour, kind: secondary ? .secondary : .click,
                                          path: PadPath([p]), durationMS: duration)))
            } else {
                let vertical = hand < 0.62, sign = random() < 0.56 ? -1.0 : 1.0
                let reach = 0.09 + random() * 0.306
                let dx = vertical ? normal() * 0.05 + 0.128 : reach
                let dy = vertical ? -reach * 1.3 : normal() * 0.049 - 0.11
                let ox = limit((vertical ? 0.64 : 0.336) + shift + normal() * (vertical ? 0.046 : 0.05), dx)
                let oy = limit((vertical ? 0.483 : 0.39) + normal() * (vertical ? 0.069 : 0.046), dy)
                let curve = (0.068 + random() * 0.125) * (vertical || random() < 0.26 ? -1 : 1)
                let path = (0...10).map { j -> CGPoint in
                    let u = (Double(j) / 10 - 0.5) * sign
                    let bend = curve * (1 - 4 * u * u)
                    return CGPoint(x: crop(ox + dx * u + dy * bend), y: crop(oy + dy * u - dx * bend))
                }
                let duration = Int((115 + reach * 385 + random() * 166).rounded())
                rows.append((time, PadRow(hour: hour, kind: .swipe, path: PadPath(path), durationMS: duration)))
            }
        }
        rows.sort { $0.0 < $1.0 }
        return rows.map(\.1)
    }
}
