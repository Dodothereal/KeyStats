#import "DaemonFixture.h"

static NSString *root;
static const int32_t H = 480023; // 23:00 UTC
static const int64_t S = (int64_t)H * 3600 + 3599;

static void sql(sqlite3 *db, const char *statement) {
    int result = sqlite3_exec(db, statement, NULL, NULL, NULL);
    if (result != SQLITE_OK) fprintf(stderr, "%s: %s\n", statement, sqlite3_errmsg(db));
    assert(result == SQLITE_OK);
}

static int64_t scalar(sqlite3 *db, const char *statement) {
    sqlite3_stmt *stmt;
    assert(sqlite3_prepare_v2(db, statement, -1, &stmt, NULL) == SQLITE_OK);
    assert(sqlite3_step(stmt) == SQLITE_ROW);
    int64_t value = sqlite3_column_int64(stmt, 0);
    assert(sqlite3_finalize(stmt) == SQLITE_OK);
    return value;
}

static MenuDaemon *fixture(NSString *file, BOOL viewing) {
    MenuDaemon *d = [[MenuDaemon alloc] initWithBackground:YES];
    NSString *path = [root stringByAppendingPathComponent:file];
    assert([d openDatabaseAtPath:path.fileSystemRepresentation]);
    sqlite3_busy_timeout(d.database, 1);
    [d useTime:S viewing:viewing];
    return d;
}

static sqlite3 *otherWriter(MenuDaemon *d) {
    sqlite3 *db;
    assert(sqlite3_open(sqlite3_db_filename(d.database, "main"), &db) == SQLITE_OK);
    return db;
}

static void until(BOOL (^condition)(void), double timeout) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while (!condition() && deadline.timeIntervalSinceNow > 0) {
        @autoreleasepool {
            [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
        }
    }
    assert(condition());
}

static void save(NSData *data, NSString *name) {
    assert([data writeToFile:[root stringByAppendingPathComponent:name] atomically:YES]);
}

static void press(MenuDaemon *d, uint16_t key, int64_t sec) {
    [d processKey:key down:YES repeating:NO mask:0 tick:1000000 nowSec:sec];
}

static void rollover(void) {
    MenuDaemon *d = fixture(@"rollover.sqlite", YES);
    NSMutableData *frames = [NSMutableData data];
    press(d, 0, S);
    [frames appendData:[d frameAt:S full:YES]];
    [d processKey:8 down:YES repeating:NO mask:8 tick:2000000 nowSec:S];
    [frames appendData:[d frameAt:S full:NO]];
    [d processKey:8 down:YES repeating:YES mask:8 tick:3000000 nowSec:S + 1];
    [d processKey:8 down:NO repeating:NO mask:0 tick:502000000 nowSec:S + 1];
    press(d, 9, S + 1);
    [frames appendData:[d frameAt:S + 1 full:NO]];
    assert(d.hour == H + 1);
    // Previous-hour release is still pending when decoded by the Swift tests.
    assert(scalar(d.database, "SELECT sum(ms) FROM sums") == 0);
    save(frames, @"rollover.kss");
    assert([d flush]);
    NSData *afterCommit = [d frameAt:S + 1 full:NO];
    assert(((const uint8_t *)afterCommit.bytes)[8] & kFlagTimeChanged);
    assert(scalar(d.database, "SELECT ms FROM sums WHERE h=480023 AND k=8") == 500);
    assert(scalar(d.database, "SELECT repeats FROM sums WHERE h=480023 AND k=8") == 1);
    assert(scalar(d.database, "SELECT sum(presses) FROM pace") == 3);
    assert(scalar(d.database, "SELECT sum(active) FROM pace") == 2);
    // The full minute peak continues across a flush.
    press(d, 9, S + 2);
    assert([d flush]);
    assert(scalar(d.database, "SELECT active FROM pace WHERE h=480024") == 1);
    assert(scalar(d.database, "SELECT peak FROM pace WHERE h=480024") == 2);
}

static void failedTransactions(void) {
    MenuDaemon *d = fixture(@"retry.sqlite", NO);
    sqlite3 *lock = otherWriter(d);
    sql(lock, "INSERT INTO pace VALUES(480023,5,13,30); BEGIN IMMEDIATE");
    press(d, 1, S);
    press(d, 2, S + 1);
    assert([d hasPendingData] && d.scheduled);
    // Revisit a pending hour under the same lock. No baseline is overwritten.
    press(d, 3, S);
    press(d, 4, S + 3601);
    assert(![d flush] && d.scheduled);
    sql(lock, "ROLLBACK; BEGIN; SELECT * FROM pace"); // reader blocks COMMIT
    assert(![d flush] && d.scheduled && [d hasPendingData]);
    sql(lock, "ROLLBACK");
    assert(scalar(lock, "SELECT count(*) FROM sums") == 0);
    assert(scalar(lock, "SELECT presses FROM pace") == 30);
    sql(lock, "CREATE TRIGGER failSave BEFORE INSERT ON sums BEGIN SELECT RAISE(ABORT,'test'); END");
    assert(![d flush] && d.scheduled);
    sql(lock, "DROP TRIGGER failSave");
    assert(scalar(lock, "SELECT sum(presses) FROM pace") == 30);
    assert([d flush] && !d.scheduled && ![d hasPendingData]);
    assert([d flush]);
    assert(scalar(lock, "SELECT sum(n) FROM sums") == 4);
    assert(scalar(lock, "SELECT count(DISTINCT h) FROM sums") == 3);
    assert(scalar(lock, "SELECT sum(presses) FROM pace") == 34);
    assert(scalar(lock, "SELECT peak FROM pace WHERE h=480023") == 13);
    assert(sqlite3_close(lock) == SQLITE_OK);
}

static void revisitPendingRelease(void) {
    MenuDaemon *d = fixture(@"revisit.sqlite", YES);
    press(d, 1, S);
    [d processKey:1 down:NO repeating:NO mask:0 tick:21000000 nowSec:S + 1];
    // The press committed at rollover. Only its 20ms release is pending.
    sqlite3 *lock = otherWriter(d);
    sql(lock, "BEGIN IMMEDIATE");
    press(d, 2, S);
    press(d, 3, S + 3601);
    NSData *frame = [d frameAt:S + 3601 full:YES];
    save(frame, @"revisit.kss");
    sql(lock, "ROLLBACK");
    assert([d flush]);
    assert(scalar(lock, "SELECT sum(n) FROM sums") == 3);
    assert(scalar(lock, "SELECT sum(ms) FROM sums") == 20);
    assert(sqlite3_close(lock) == SQLITE_OK);
}

static void failedBaseline(void) {
    MenuDaemon *d = fixture(@"baseline.sqlite", NO);
    sqlite3 *lock = otherWriter(d);
    sql(lock, "INSERT INTO sums VALUES(480023,1,6,400,4,0); INSERT INTO pace VALUES(480023,2,4,6); BEGIN EXCLUSIVE");
    [d useTime:S viewing:YES];
    assert(!d.validCache);
    press(d, 1, S);
    NSData *failure = [d frameAt:S full:YES];
    assert(!(((const uint8_t *)failure.bytes)[8] & kFlagFullLiveHours));
    save(failure, @"read-failed.kss");
    sql(lock, "ROLLBACK");
    NSData *recovered = [d frameAt:S full:NO];
    assert(d.validCache);
    save(recovered, @"read-recovered.kss");
    assert([d flush]);
    assert(scalar(lock, "SELECT n FROM sums") == 7);
    assert(scalar(lock, "SELECT presses FROM pace") == 7);
    assert(scalar(lock, "SELECT active FROM pace") == 3);
    assert(scalar(lock, "SELECT peak FROM pace") == 4);
    // An interrupted query must leave the caller's previous baseline untouched.
    HourBucket prior;
    bucket_init(&prior, H);
    bucket_get_plain(&prior, 7)->presses = 4;
    sql(lock, "BEGIN EXCLUSIVE");
    assert(![d readHour:H intoBucket:&prior]);
    assert(prior.plain[7].presses == 4 && prior.plainMask[0] == 128);
    sql(lock, "ROLLBACK");
    bucket_free(&prior);
    assert(sqlite3_close(lock) == SQLITE_OK);
}

static void clearAndPressure(void) {
    MenuDaemon *d = fixture(@"clear.sqlite", YES);
    int fds[2];
    assert(pipe(fds) == 0);
    [d attachWriter:fds[1]];
    assert(fcntl(fds[0], F_SETFL, O_NONBLOCK) == 0);
    press(d, 5, S);
    assert([d flush]);
    sql(d.database, "INSERT INTO runs VALUES(1,30,31,2); "
                    "CREATE TRIGGER failClear BEFORE DELETE ON pace BEGIN SELECT RAISE(ABORT,'denied'); END");
    press(d, 5, S);
    [d handleCommandByte:'C'];
    assert(d.scheduled && [d hasPendingData]);
    assert(scalar(d.database, "SELECT count(*) FROM runs") == 1);
    assert(scalar(d.database, "SELECT n FROM sums") == 1);
    uint8_t chunk[8192];
    ssize_t n = read(fds[0], chunk, sizeof(chunk));
    assert(n >= 24 && !(chunk[8] & kFlagReset));
    save([NSData dataWithBytes:chunk length:(NSUInteger)n], @"clear-failed.kss");
    sql(d.database, "DROP TRIGGER failClear");

    // Fill an actual pipe until a nonblocking publication is in flight.
    for (int i = 0; i < 5000 && !d.inFlight; ++i) {
        [d publishWithReset:NO full:YES timeChanged:NO];
    }
    assert(d.inFlight);
    [d handleCommandByte:'C'];
    assert(![d hasPendingData] && !d.scheduled);
    assert(scalar(d.database, "SELECT count(*) FROM sums") == 0);
    assert(scalar(d.database, "SELECT count(*) FROM pace") == 0);
    assert(scalar(d.database, "SELECT count(*) FROM runs") == 0);
    press(d, 6, S);
    for (int i = 0; i < 10000; ++i) {
        [d publishWithReset:NO full:NO timeChanged:i == 0];
    }
    assert(d.inFlight && d.coalesced);
    int reader = fds[0];
    NSMutableData *stream = [NSMutableData data];
    until(^BOOL{
        ssize_t size;
        uint8_t bytes[8192];
        while ((size = read(reader, bytes, sizeof(bytes))) > 0)
            [stream appendBytes:bytes length:(NSUInteger)size];
        return !d.inFlight && !d.coalesced;
    }, 3);
    assert(stream.length < 1024 * 1024);
    save(stream, @"pressure.kss");

    // Exercise suspend/resume of the dispatch write source, then EPIPE.
    for (int i = 0; i < 5000 && !d.inFlight; ++i) [d publishWithReset:NO full:YES timeChanged:NO];
    assert(d.inFlight);
    close(fds[0]);
    until(^BOOL{ return !d.inFlight; }, 2);
    [d teardownPipeSources];
}

static void counterTrace(void) {
    MenuDaemon *d = fixture(@"trace.sqlite", YES);
    NSMutableData *trace = [NSMutableData data];
    // Synthetic physical IDs only. The Swift reference consumes these same events.
    for (int i = 0; i < 4096; ++i) {
        int key = i & 127;
        int mask = (i >> 7) & 15;
        int64_t sec = S - 80 + i / 40;
        uint64_t tick = (uint64_t)i * 100000000;
        for (int step = 0; step < 3; ++step) {
            BOOL down = step != 2, repeat = step == 1;
            BOOL interrupt = step == 1 && i % 17 == 0;
            if (interrupt) {
                [d detachTap];
            }
            uint64_t t = tick + step * 33500000;
            [d processKey:key down:down repeating:repeat mask:mask tick:t nowSec:sec];
            NSString *row = [NSString stringWithFormat:@"%d %d %d %d %llu %d %d\n",
                             key, down, repeat, mask, (unsigned long long)t, d.hour, interrupt];
            [trace appendData:[row dataUsingEncoding:NSUTF8StringEncoding]];
        }
        if (i % 233 == 0) assert([d flush]);
    }
    assert([d flush]);
    save(trace, @"synthetic.txt");
    save([d frameAt:S + 22 full:YES], @"trace.kss");
}

// The fixture compiles out the event tap. Build anonymous in-process objects
// to exercise the receiver's modifier translation as well as the counter.
static void syntheticEvent(MenuDaemon *d, uint16_t key, CGEventType type,
                           CGEventFlags flags, uint64_t ms) {
    CGEventRef event = CGEventCreateKeyboardEvent(NULL, key, type != kCGEventKeyUp);
    assert(event);
    CGEventSetTimestamp(event, ms * 1000000ULL);
    CGEventSetFlags(event, flags);
    [d receiveEvent:type event:event];
    CFRelease(event);
}

static void modifierEvents(void) {
    MenuDaemon *d = fixture(@"modifiers.sqlite", NO);
    [d useTime:time(NULL) viewing:NO];
    CGEventFlags ctrl = kCGEventFlagMaskControl;
    syntheticEvent(d, 59, kCGEventFlagsChanged, ctrl | 1, 100);
    syntheticEvent(d, 62, kCGEventFlagsChanged, ctrl | 0x2001, 120);
    syntheticEvent(d, 59, kCGEventFlagsChanged, ctrl | 0x2000, 130);
    syntheticEvent(d, 8, kCGEventKeyDown, ctrl | 0x2000, 134);
    syntheticEvent(d, 8, kCGEventKeyUp, ctrl | 0x2000, 145);
    syntheticEvent(d, 62, kCGEventFlagsChanged, 0, 160);
    syntheticEvent(d, 57, kCGEventFlagsChanged, kCGEventFlagMaskAlphaShift, 170);
    syntheticEvent(d, 57, kCGEventFlagsChanged, 0, 180);
    syntheticEvent(d, 63, kCGEventFlagsChanged, kCGEventFlagMaskSecondaryFn, 200);
    syntheticEvent(d, 63, kCGEventFlagsChanged, 0, 250);
    syntheticEvent(d, 11, kCGEventKeyDown, kCGEventFlagMaskShift, 310);
    [d receiveEvent:kCGEventTapDisabledByTimeout event:NULL];
    syntheticEvent(d, 11, kCGEventKeyUp, kCGEventFlagMaskShift, 400);
    assert(d.scheduled && [d flush]);
    assert(scalar(d.database, "SELECT sum(n) FROM sums WHERE k < 128") == 7);
    assert(scalar(d.database, "SELECT sum(n) FROM sums WHERE k >= 128") == 1);
    assert(scalar(d.database, "SELECT n FROM sums WHERE k=136") == 1);
    assert(scalar(d.database, "SELECT ms FROM sums WHERE k=59") == 30);
    assert(scalar(d.database, "SELECT ms FROM sums WHERE k=62") == 40);
    assert(scalar(d.database, "SELECT ms FROM sums WHERE k=63") == 50);
    assert(scalar(d.database, "SELECT sum(releases) FROM sums WHERE k IN (57,11)") == 0);
    assert(scalar(d.database, "SELECT sum(presses) FROM pace") == 7);
}

static void sleepAndTravel(void) {
    MenuDaemon *d = fixture(@"travel.sqlite", YES);
    int fds[2];
    assert(pipe(fds) == 0);
    [d attachWriter:fds[1]];
    assert(fcntl(fds[0], F_SETFL, O_NONBLOCK) == 0);
    press(d, 1, S);
    [d onSuspend:nil];
    assert(![d hasPendingData] && !d.scheduled);
    [d onWake:nil];
    [d processKey:1 down:NO repeating:NO mask:0 tick:3000000 nowSec:time(NULL)];
    assert(scalar(d.database, "SELECT sum(releases) FROM sums") == 0);
    int32_t before = d.hour;
    press(d, 2, time(NULL));
    setenv("TZ", "Asia/Kathmandu", 1);
    tzset();
    [d onTimeChanged:nil];
    assert(d.hour != before && d.hour == wall_hour_for_sec(time(NULL), NULL, NULL));
    press(d, 3, time(NULL));
    assert([d flush]);
    assert(scalar(d.database, "SELECT count(DISTINCT h) FROM sums") == 3);
    setenv("TZ", "UTC", 1);
    tzset();
    [d onTimeChanged:nil];
    [d teardownPipeSources];
    uint8_t bytes[8192];
    ssize_t n = read(fds[0], bytes, sizeof(bytes));
    assert(n > 0);
    close(fds[0]);
    save([NSData dataWithBytes:bytes length:(NSUInteger)n], @"travel.kss");
}

static void clocks(void) {
    assert(ring_index(-1) == 59 && ring_index(-60) == 0 && floor_div60(-1) == -1);
    MenuDaemon *d = fixture(@"negative.sqlite", YES);
    press(d, 1, -3);
    press(d, 2, 1);
    save([d frameAt:1 full:YES], @"negative.kss");
    press(d, 1, -4);
    save([d frameAt:-4 full:YES], @"backward.kss");
    setenv("TZ", "Europe/Berlin", 1);
    tzset();
    assert(wall_hour_for_sec(1729990800, NULL, NULL) == wall_hour_for_sec(1729987200, NULL, NULL));
    assert(wall_hour_for_sec(1711846800, NULL, NULL) == wall_hour_for_sec(1711846799, NULL, NULL) + 2);
    MenuDaemon *dst = fixture(@"dst.sqlite", YES);
    press(dst, 0, 1711846799);
    press(dst, 1, 1711846800);
    press(dst, 2, 1729987200);
    press(dst, 2, 1729990800);
    assert([dst flush]);
    assert(scalar(dst.database, "SELECT count(*) FROM pace") == 3);
    assert(scalar(dst.database, "SELECT sum(active) FROM pace") == 4);
    assert(scalar(dst.database, "SELECT n FROM sums WHERE k=2") == 2);
    save([dst frameAt:1729990800 full:YES], @"dst.kss");
    setenv("TZ", "UTC", 1);
    tzset();
}

static void updateFlagsAndSemver(void) {
    assert(compare_semver_strings(@"v1.2.0", @"1.1.1") > 0);
    assert(compare_semver_strings(@"1.10.0", @"1.2.0") > 0);
    assert(compare_semver_strings(@"1.2", @"1.2.0") == 0);
    assert(compare_semver_strings(@"1.2.0", @"1.2.0-rc.1") > 0);
    assert(compare_semver_strings(@"1.1.1", @"1.1.1") == 0);
    assert(compare_semver_strings(@"1.1.0", @"1.1.1") < 0);

    MenuDaemon *d = fixture(@"updates.sqlite", YES);
    [d markPendingOpenUpdates:YES statusChanged:YES];
    NSData *first = [d frameAt:S full:NO];
    const uint8_t *bytes = (const uint8_t *)first.bytes;
    assert((bytes[8] & kFlagOpenUpdates) && (bytes[8] & kFlagUpdateStatusChanged));
    save(first, @"update-flags.kss");

    // Both update flags are one-shot and clear once encoded.
    NSData *second = [d frameAt:S full:NO];
    const uint8_t *bytes2 = (const uint8_t *)second.bytes;
    assert(!(bytes2[8] & kFlagOpenUpdates) && !(bytes2[8] & kFlagUpdateStatusChanged));
}

static void childLifecycle(const char *executable) {
    MenuDaemon *d = fixture(@"lifecycle.sqlite", NO);
    assert(d.dashboardIdle);
    for (int i = 0; i < 5; i++) {
        press(d, 0, S);
        assert(d.dashboardIdle); // menu-only counting never queues a dashboard refresh
        assert([d flush]);
        [d launchDashboardAtPath:executable];
        pid_t pid = d.child;
        assert(pid > 0);
        [d openDashboard]; // before LaunchServices has a record
        assert(d.child == pid);
        [d publishWithReset:NO full:YES timeChanged:NO];
        until(^BOOL{ return d.child == -1; }, 3);
        assert(waitpid(pid, NULL, WNOHANG) == -1 && errno == ECHILD);
        assert(d.dashboardIdle); // no pipes, timers, or dashboard cache between launches
        assert(scalar(d.database, "SELECT count(*) FROM sums") == 0);
    }
}

static void lockedStartup(void) {
    NSString *path = [root stringByAppendingPathComponent:@"startup.sqlite"];
    sqlite3 *lock;
    assert(sqlite3_open(path.fileSystemRepresentation, &lock) == SQLITE_OK);
    sql(lock, "CREATE TABLE sums(h INTEGER,k INTEGER,n INTEGER,ms INTEGER,releases INTEGER,"
              "repeats INTEGER,PRIMARY KEY(h,k)) WITHOUT ROWID;"
              "INSERT INTO sums VALUES(480023,4,123,1000,123,0); BEGIN EXCLUSIVE");
    MenuDaemon *d = [[MenuDaemon alloc] initWithBackground:YES];
    [d openStorageAtPath:path attempt:0];
    assert(d.database == NULL);
    sql(lock, "ROLLBACK");
    assert(sqlite3_close(lock) == SQLITE_OK);
    until(^BOOL{ return d.database != NULL; }, 4);
    [d useTime:S viewing:YES];
    assert(d.validCache);
    press(d, 4, S);
    assert([d flush]);
    assert(scalar(d.database, "SELECT n FROM sums WHERE k=4") == 124);
}

static void idleRetry(void) {
    MenuDaemon *d = fixture(@"idle-retry.sqlite", YES);
    sqlite3 *lock = otherWriter(d);
    press(d, 5, S);
    sql(lock, "BEGIN IMMEDIATE");
    assert([d applicationShouldTerminate:NSApp] == NSTerminateCancel);
    assert(d.scheduled);
    sql(lock, "ROLLBACK");
    until(^BOOL{ return ![d hasPendingData]; }, 14); // real 10s one-shot timer, no more input
    assert(scalar(lock, "SELECT n FROM sums") == 1);
    assert([d applicationShouldTerminate:NSApp] == NSTerminateNow);
    assert(sqlite3_close(lock) == SQLITE_OK);
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        assert(argc == 2);
        if (!strcmp(argv[1], "--dashboard")) {
            // Do not race the parent's rapid reopen check. Stay alive until
            // the second publication instead of sleeping for a fixed time.
            for (int i = 0; i < 2; i++) {
                uint32_t header[2];
                assert(read(STDIN_FILENO, header, sizeof(header)) == sizeof(header));
                assert(header[0] == kSnapshotMagic && header[1] <= 4096);
                uint8_t bytes[4096];
                assert(read(STDIN_FILENO, bytes, header[1]) == (ssize_t)header[1]);
            }
            assert(write(STDOUT_FILENO, "CW", 2) == 2);
            return 0;
        }
        root = [NSString stringWithUTF8String:argv[1]];
        setenv("TZ", "UTC", 1);
        tzset();
        rollover();
        failedTransactions();
        revisitPendingRelease();
        failedBaseline();
        clearAndPressure();
        counterTrace();
        modifierEvents();
        sleepAndTravel();
        clocks();
        updateFlagsAndSemver();
        childLifecycle(argv[0]);
        lockedStartup();
        idleRetry();
        puts("PASS. Daemon persistence, clock, lifecycle, pipe backpressure and idle retry.");
    }
    return 0;
}
