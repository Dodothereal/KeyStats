import Darwin
import Foundation

func counterTests() throws {
    let directory = path("singleton")
    let owner = try MenuInstance(in: directory)
    try withExtendedLifetime(owner) {
        do { _ = try MenuInstance(in: directory); fatalError("A duplicate recorder acquired the lock") }
        catch MenuInstance.Failure.busy { }
    }
    let keyboard = fixture("trace", viewing: true)
    var reference = ReferenceCounter()
    var expected = Hours()
    for i in 0..<4096 {
        let key = i & 127, mask = (i >> 7) & 15, second = testSecond - 80 + i / 40
        for step in 0..<3 {
            if step == 1 && i % 17 == 0 {
                keyboard.interrupt()
                reference.interrupt()
            }
            let tick = UInt64(i * 100_000_000 + step * 33_500_000)
            keyboard.processKey(key, down: step != 2, repeating: step == 1, mask: mask, tick: tick, now: second)
            reference.input(key, down: step != 2, repeating: step == 1, mask: mask, tick: tick,
                            hour: second / 3600, into: &expected)
        }
        if i % 233 == 0 { expect(keyboard.flush()) }
    }
    expect(keyboard.flush())
    let reader = try Store(path: path("trace.sqlite").path, readOnly: true)
    let actual = try reader.read()
    expect(actual == expected && actual.count == 2)
    let pace = try reader.readPace(from: testHour, through: testHour + 1)
    expect(pace.values.reduce(0) { $0 + $1.presses } == 4096)
    // The frozen fixture detached its tap at each interruption.
    let trace = keyboard.frame(.full, listening: false, paused: false, now: testSecond + 22) {
        _ in fatalError("Unexpected baseline retry")
    }!
    frozen(trace, "trace",
           "7b678ad07adef0383963a66045d5fa2f98380f600d97e57179a10b468b58bf57")
    expect(keyboard.live?.current?.counts == expected[testHour + 1])
    expect(keyboard.live?.current?.pace == pace[testHour + 1])

    let holds = fixture("holds")
    for (i, tick) in [0, 499_999, 500_000, 3_600_000_499_999, 3_600_000_500_000, UInt64.max].enumerated() {
        holds.press(i, tick: 0)
        holds.processKey(i, down: false, tick: tick, now: testSecond)
        holds.processKey(i, down: false, tick: tick, now: testSecond)
    }
    holds.press(6, tick: 7)
    holds.processKey(6, down: false, tick: 6, now: testSecond)
    holds.processKey(6, down: false, tick: 9, now: testSecond)
    holds.press(-1)
    holds.press(128)
    holds.processKey(42, down: true, repeating: true, tick: 0, now: testSecond)
    expect(holds.flush())
    let db = SQLFixture("holds")
    expect(db.value("SELECT sum(n) FROM sums") == 7)
    expect(db.value("SELECT sum(releases) FROM sums") == 4)
    expect(db.value("SELECT sum(ms) FROM sums") == 3_600_001)
    expect(db.value("SELECT sum(repeats) FROM sums") == 0)
    print("PASS  12,288 events against ReferenceCounter, release bounds and frozen KSS1 trace")
}

/// A reproducible mix of overlapping holds, out-of-order releases, clock
/// reversals and writer contention. Check the live overlay before each save
/// can hide a discrepancy and the persisted totals after the last commit.
func mixedCounterTests() throws {
    var seed: UInt64 = 0x92B21A16
    func sample(_ limit: Int) -> Int {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Int(seed >> 28) % limit
    }
    let k = fixture("mixed", viewing: true)
    let lock = SQLFixture("mixed")
    var reference = ReferenceCounter(), totals = Hours()
    var second = testSecond, tick: UInt64 = 1_000_000_000
    for i in 0..<100_000 {
        if i % 2000 == 0 { lock.exec("BEGIN IMMEDIATE") }
        if i % 2000 == 1999 { lock.exec("ROLLBACK") }
        if i % 317 == 0 { second += (sample(7) - 3) * 3600 }
        if sample(9) == 0 { second += sample(5) - 1 }
        if sample(53) == 0 { reference.interrupt(); k.interrupt() }
        let key = sample(133), down = sample(2) == 0, repeated = sample(6) == 0, mask = sample(32)
        tick += UInt64(sample(10_000_000))
        let stamp = sample(20) == 0 ? 1 : tick
        k.processKey(key, down: down, repeating: repeated, mask: mask, tick: stamp, now: second)
        reference.input(key, down: down, repeating: repeated, mask: mask, tick: stamp,
                        hour: second / 3600, into: &totals)
        if i % 173 == 0 && !k.pending.isEmpty { expect(k.flush() == (i % 2000 == 1999)) }
        if i % 409 == 0 {
            expect(k.packet(.full, at: second)[8] & 8 == 8)
            expect(k.live?.current?.counts == (totals[k.hour] ?? [:]))
        }
    }
    expect(k.flush())
    let reader = try Store(path: path("mixed.sqlite").path, readOnly: true)
    let actual = try reader.read()
    expect(actual == totals)
    print("PASS  100,000 mixed events across \(totals.count) hours under repeated write locks")
}

func rolloverTests() {
    let k = fixture("rollover", viewing: true)
    let db = SQLFixture("rollover")
    let s = testSecond
    k.press(0)
    var frames = k.packet(.full)
    k.press(8, mask: 8, tick: 2_000_000)
    frames.append(k.packet())
    k.processKey(8, down: true, repeating: true, mask: 8, tick: 3_000_000, now: s + 1)
    k.processKey(8, down: false, tick: 502_000_000, now: s + 1)
    k.press(9, s + 1)
    frames.append(k.packet(at: s + 1))
    frozen(frames, "rollover", "75856d43424a65ca049b7bb44e45843cb75499f926e7d9624382e89cf6040873")
    expect(k.hour == testHour + 1)
    expect(db.value("SELECT sum(ms) FROM sums") == 0)
    expect(k.flush() && !k.saveTimer.scheduled)
    expect(k.packet(at: s + 1)[8] & 16 != 0)
    expect(db.value("SELECT ms FROM sums WHERE h=480023 AND k=8") == 500)
    expect(db.value("SELECT repeats FROM sums WHERE h=480023 AND k=8") == 1)
    expect(db.value("SELECT sum(presses) FROM pace") == 3)
    expect(db.value("SELECT sum(active) FROM pace") == 2)
    k.press(9, s + 2)
    expect(k.flush())
    expect(db.value("SELECT active FROM pace WHERE h=480024") == 1)
    expect(db.value("SELECT peak FROM pace WHERE h=480024") == 2)

    let reversal = fixture("revisit", viewing: true)
    let lock = SQLFixture("revisit")
    reversal.press(1)
    reversal.processKey(1, down: false, tick: 21_000_000, now: s + 1)
    lock.exec("BEGIN IMMEDIATE")
    reversal.press(2)
    reversal.press(3, s + 3601)
    frozen(reversal.packet(.full, at: s + 3601), "revisit",
           "4e02e2a8dae11eee3e04779e0b5a60dd9094e4f2ebe1e497104626fbb67f7069")
    lock.exec("ROLLBACK")
    expect(reversal.flush())
    expect(lock.value("SELECT sum(n) FROM sums") == 3 && lock.value("SELECT sum(ms) FROM sums") == 20)
    print("PASS  Hour rollover, incremental updates, late releases and clock reversal")
}

func clockTests() {
    let k = fixture("negative", viewing: true)
    k.press(1, -3)
    k.press(2, 1)
    frozen(k.packet(.full, at: 1), "negative",
           "b46b85eaa6e8dcfb3a637b9e7eb8c05961acb76668e85de336e9cf6d0afc1bf0")
    k.press(1, -4)
    frozen(k.packet(.full, at: -4), "backward",
           "b6e360b2dca6dd38942e64328577f728f1f8bc61f00c7d32b8215f50ce491254")
    expect(k.packet(.full, at: 56)[17] == 0)
    setenv("TZ", "Europe/Berlin", 1)
    tzset()
    defer {
        setenv("TZ", "UTC", 1)
        tzset()
    }
    let dst = fixture("dst", viewing: true)
    dst.press(0, 1711846799)
    let before = dst.hour
    dst.press(1, 1711846800)
    expect(dst.hour == before + 2)
    dst.press(2, 1729987200)
    let repeated = dst.hour
    dst.press(2, 1729990800)
    expect(dst.hour == repeated && dst.flush())
    let db = SQLFixture("dst")
    expect(db.value("SELECT count(*) FROM pace") == 3)
    expect(db.value("SELECT sum(active) FROM pace") == 4)
    expect(db.value("SELECT n FROM sums WHERE k=2") == 2)
    frozen(dst.packet(.full, at: 1729990800), "dst",
           "1ce8bfa09178f143a5485802a3c32865a58c5441b5400ec98dde9aeaf365b297")
    print("PASS  Negative time, rolling speed expiry, DST gap and repeated hour")
}

func transactionTests() {
    let k = fixture("retry")
    let lock = SQLFixture("retry")
    lock.exec("INSERT INTO pace VALUES(480023,5,13,30); BEGIN IMMEDIATE")
    k.press(1)
    k.press(2, testSecond + 1)
    expect(k.saveTimer.scheduled && k.flushRetries == 1)
    k.press(3)
    k.press(4, testSecond + 3601)
    expect(!k.flush() && k.pending.count == 3 && k.saveTimer.scheduled)
    lock.exec("ROLLBACK; BEGIN; SELECT * FROM pace")
    expect(!k.flush() && k.saveTimer.scheduled && k.flushRetries == 3)
    lock.exec("ROLLBACK")
    expect(lock.value("SELECT count(*) FROM sums") == 0 && lock.value("SELECT presses FROM pace") == 30)
    lock.exec("CREATE TRIGGER failSave BEFORE INSERT ON sums BEGIN SELECT RAISE(ABORT,'test'); END")
    expect(!k.flush() && k.saveTimer.scheduled && k.flushRetries == 3)
    lock.exec("DROP TRIGGER failSave")
    expect(lock.value("SELECT sum(presses) FROM pace") == 30)
    expect(k.flush() && !k.saveTimer.scheduled && k.pending.isEmpty && k.flushRetries == 0)
    expect(k.flush())
    expect(lock.value("SELECT sum(n) FROM sums") == 4)
    expect(lock.value("SELECT count(DISTINCT h) FROM sums") == 3)
    expect(lock.value("SELECT sum(presses) FROM pace") == 34)
    expect(lock.value("SELECT peak FROM pace WHERE h=480023") == 13)

    let clear = fixture("clear", viewing: true)
    let db = SQLFixture("clear")
    clear.press(5)
    expect(clear.flush())
    db.exec("""
        INSERT INTO runs VALUES(1,30,31,2);
        CREATE TABLE companion(n INTEGER);
        INSERT INTO companion VALUES(42);
        CREATE TRIGGER failClear BEFORE DELETE ON pace BEGIN SELECT RAISE(ABORT,'denied'); END;
        """)
    clear.press(5)
    expect(!clear.clear() && clear.saveTimer.scheduled && !clear.pending.isEmpty)
    expect(db.value("SELECT count(*) FROM runs") == 1 && db.value("SELECT n FROM sums") == 1)
    frozen(clear.packet(at: testSecond + 100), "clear failure",
           "df5f05763f3d0601b2603cda54153e19cbdcc917590b4fb77e16e065df3e6c28")
    db.exec("DROP TRIGGER failClear")
    expect(clear.clear() && clear.pending.isEmpty && !clear.saveTimer.scheduled)
    expect(clear.packet(.reset)[8] == 13)
    for table in ["sums", "pace", "runs"] { expect(db.value("SELECT count(*) FROM \(table)") == 0) }
    expect(db.value("SELECT n FROM companion") == 42)
    clear.processKey(5, down: false, tick: 9_000_000, now: testSecond)
    expect(clear.pending.isEmpty && clear.speed.anchor == nil)
    print("PASS  Write locks, blocked COMMIT, trigger rollback, idempotent retry and keyboard-only clear")
}

func baselineTests() {
    let k = fixture("baseline", viewing: true)
    let db = SQLFixture("baseline")
    db.exec("INSERT INTO sums VALUES(480023,1,6,400,4,0); INSERT INTO pace VALUES(480023,2,4,6); BEGIN EXCLUSIVE")
    k.press(1)
    var delays = [Int]()
    let failed = k.packet(.full) { delays.append($0) }
    frozen(failed, "read failure", "3040c295d9fac7ca73c3bbc676d30016e70e319aff1fc47f545fab66e4523dfe")
    for _ in 0..<6 { _ = k.packet { delays.append($0) } }
    expect(k.live?.current == nil && delays == [1, 2, 4, 8, 16, 32, 32])
    db.exec("ROLLBACK")
    frozen(k.packet(), "read recovery", "1953a518b5f54688c35c6f033be6b789c219b8574059cd42c4c8dc37bdecf1bc")
    expect(k.live?.readRetries == 0 && k.flush())
    expect(db.value("SELECT n FROM sums") == 7 && db.value("SELECT presses FROM pace") == 7)
    expect(db.value("SELECT active FROM pace") == 3 && db.value("SELECT peak FROM pace") == 4)

    // Fail loading one historical hour after a good current baseline. A
    // partial overlay would make an entire hour disappear from the report.
    k.press(2)
    k.press(3, testSecond + 1)
    _ = k.packet(.full, at: testSecond + 1)
    k.processKey(2, down: false, tick: 23_000_000, now: testSecond + 1)
    db.exec("BEGIN EXCLUSIVE")
    let partial = k.packet(.timeChanged, at: testSecond + 1) { expect($0 == 1) }
    expect(partial[8] & 24 == 0)
    db.exec("ROLLBACK")
    expect(k.packet(at: testSecond + 1)[8] & 24 == 24)
    expect(k.flush())
    let updates = fixture("flags", viewing: true)
    frozen(updates.packet([.openUpdates, .updateStatusChanged]), "updates",
           "a2678cf3cf695fbd63195848ed09cc07bb78be90a7a3738639d86e6bdcc32651")
    expect(updates.packet()[8] == 1)

    // Bad legacy rows must not poison the stream or trap the accumulator.
    let damaged = fixture("damaged", viewing: true)
    let bad = SQLFixture("damaged")
    bad.exec("""
        INSERT INTO sums VALUES(480023,-1,1,1,1,1),(480023,2048,1,1,1,1),(480023,'invalid',1,1,1,1),
            (480023,3,9223372036854775807,9223372036854775807,4294967295,-42);
        INSERT INTO pace VALUES(480023,100,-1,9223372036854775807);
        """)
    _ = damaged.packet(.full)
    expect(damaged.live?.current?.counts.count == 1)
    expect(damaged.live?.current?.pace == Pace(active: 60, peak: 0, presses: Int(UInt32.max)))
    damaged.press(3, tick: 0)
    damaged.processKey(3, down: false, tick: 3_600_000_000_000, now: testSecond)
    let saturated = damaged.packet()
    let ms = saturated.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: $0.count - 18, as: UInt64.self) }
    expect(ms == UInt64(UInt32.max) * 3_600_000)
    print("PASS  Baseline failures, backoff, historical recovery and one-shot flags")
}
