import AppKit
import CryptoKit
import Darwin
import Foundation
import SQLite3

let testHour = 480023
let testSecond = testHour * 3600 + 3599
let fixtureRoot: URL = {
    let path = ProcessInfo.processInfo.environment["KS_FIXTURE_DIR"]!
    let url = URL(fileURLWithPath: path, isDirectory: true)
    precondition(url.lastPathComponent.hasPrefix("menu-test-") && url.deletingLastPathComponent().lastPathComponent == ".build")
    precondition(getenv("CFFIXED_USER_HOME").map { String(cString: $0) } == url.appendingPathComponent("home").path)
    return url
}()

func expect(_ condition: @autoclosure () -> Bool, _ why: String = "Unexpected result",
            file: StaticString = #fileID, line: UInt = #line) {
    if !condition() { fatalError(why, file: file, line: line) }
}

func until(_ timeout: TimeInterval = 5, file: StaticString = #fileID, line: UInt = #line,
           _ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        if deadline.timeIntervalSinceNow < 0 { fatalError("Timed out", file: file, line: line) }
        autoreleasepool { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
    }
}

func path(_ name: String) -> URL { fixtureRoot.appendingPathComponent(name) }

func fixture(_ name: String, viewing: Bool = false, now: Int = testSecond) -> MenuKeyboard {
    let keyboard = MenuKeyboard(now: now)
    keyboard.open(at: path("\(name).sqlite"), busyMilliseconds: 1)
    expect(keyboard.storage != nil, keyboard.problem ?? "Missing storage")
    if viewing { keyboard.live = MenuLive() }
    return keyboard
}

extension MenuKeyboard {
    func press(_ key: Int, _ second: Int = testSecond, mask: Int = 0, tick: UInt64 = 1_000_000) {
        processKey(key, down: true, mask: mask, tick: tick, now: second)
    }

    func packet(_ request: MenuPublication = .keyboard, at now: Int = testSecond,
                retry: (Int) -> Void = { _ in fatalError("Unexpected baseline retry") }) -> Data {
        frame(request, listening: true, paused: false, now: now, retryAfter: retry)!
    }
}

final class SQLFixture {
    private var db: OpaquePointer?

    init(_ name: String) {
        expect(sqlite3_open(path("\(name).sqlite").path, &db) == SQLITE_OK)
    }

    func exec(_ sql: String) {
        let rc = sqlite3_exec(db, sql, nil, nil, nil)
        expect(rc == SQLITE_OK, "\(sql) \(String(cString: sqlite3_errmsg(db)))")
    }

    func value(_ sql: String) -> Int {
        var statement: OpaquePointer?
        expect(sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, sql)
        defer { sqlite3_finalize(statement) }
        expect(sqlite3_step(statement) == SQLITE_ROW, sql)
        return Int(sqlite3_column_int64(statement, 0))
    }

    deinit { sqlite3_close(db) }
}

// These digests were captured from the Objective-C daemon's synthetic
// fixtures. They lock down every KSS1 byte, including entry order and flags.
func frozen(_ data: Data, _ name: String, _ digest: String,
            file: StaticString = #fileID, line: UInt = #line) {
    let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    expect(hash == digest, "Different \(name) frame, got \(hash)", file: file, line: line)
}

struct TestFrame {
    let magic: UInt32
    let payload: Data
    var flags: UInt8 { payload.first! }

    static func parse(_ stream: Data) -> [TestFrame] {
        var offset = 0
        var frames: [TestFrame] = []
        while offset < stream.count {
            expect(offset + 8 <= stream.count)
            let (magic, length) = stream.withUnsafeBytes {
                ($0.loadUnaligned(fromByteOffset: offset, as: UInt32.self),
                 Int($0.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self)))
            }
            expect(magic == 0x3150534B || magic == 0x3153534B)
            expect(length <= 4_194_304 && offset + 8 + length <= stream.count)
            let payload = stream.subdata(in: offset + 8..<offset + 8 + length)
            if magic == 0x3153534B { expect(payload.count >= 16) }
            frames.append(TestFrame(magic: magic, payload: payload))
            offset += 8 + length
        }
        return frames
    }
}
