#import <AppKit/AppKit.h>
#import <CoreFoundation/CoreFoundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <dispatch/dispatch.h>
#import <errno.h>
#import <fcntl.h>
#import <malloc/malloc.h>
#import <math.h>
#import <signal.h>
#import <spawn.h>
#import <sqlite3.h>
#import <stdbool.h>
#import <stdint.h>
#import <stdlib.h>
#import <string.h>
#import <sys/stat.h>
#import <sys/wait.h>
#import <time.h>
#import <unistd.h>

extern char **environ;

// Compact binary wire protocol shared with Channel.swift (little-endian).
static const size_t kMaxPayload = 4 * 1024 * 1024;
static const uint32_t kSnapshotMagic = 0x3153534Bu; // "KSS1"
enum {
    kFlagListening           = 1u << 0,
    kFlagPaused              = 1u << 1,
    kFlagReset               = 1u << 2,
    kFlagFullLiveHours       = 1u << 3,
    kFlagTimeChanged         = 1u << 4,
    kFlagOpenUpdates         = 1u << 5,
    kFlagUpdateStatusChanged = 1u << 6,
};

typedef struct {
    uint32_t presses;
    uint64_t ms;
    uint32_t releases;
    uint32_t repeats;
} KeyCounts;

typedef struct {
    uint16_t key;
    KeyCounts counts;
} KeyEntry;

typedef struct {
    uint32_t active;
    uint32_t peak;
    uint32_t presses;
} PaceCounts;

typedef struct {
    int32_t hour;
    PaceCounts pace;
    KeyCounts plain[128];
    uint64_t plainMask[2];
    KeyEntry *chords;
    uint32_t chordCount;
    uint32_t chordCap;
} HourBucket;

// Index physical key codes directly when decoding modifier changes.
static uint64_t gFlagBit[128];
static uint8_t gModBit[128];

static void init_tables(void) {
    gFlagBit[59] = 1ULL;
    gFlagBit[62] = 0x2000ULL;
    gFlagBit[56] = 2ULL;
    gFlagBit[60] = 4ULL;
    gFlagBit[55] = 8ULL;
    gFlagBit[54] = 16ULL;
    gFlagBit[58] = 32ULL;
    gFlagBit[61] = 64ULL;
    gFlagBit[63] = 0x800000ULL;

    gModBit[59] = 1; gModBit[62] = 1;
    gModBit[58] = 2; gModBit[61] = 2;
    gModBit[56] = 4; gModBit[60] = 4;
    gModBit[55] = 8; gModBit[54] = 8;
}

static inline int ring_index(int64_t sec) {
    int r = (int)(sec % 60);
    return r < 0 ? r + 60 : r;
}

static inline int64_t floor_div60(int64_t sec) {
    int64_t q = sec / 60;
    int64_t r = sec % 60;
    if (r < 0) q -= 1;
    return q;
}

static inline uint32_t clamp_u32(int64_t v) {
    if (v <= 0) return 0;
    if (v > (int64_t)UINT32_MAX) return UINT32_MAX;
    return (uint32_t)v;
}

static inline uint64_t clamp_u64_pos(int64_t v) {
    return v > 0 ? (uint64_t)v : 0ULL;
}

static inline void bucket_init(HourBucket *b, int32_t hour) {
    memset(b, 0, sizeof(*b));
    b->hour = hour;
}

static inline void bucket_free(HourBucket *b) {
    free(b->chords);
    b->chords = NULL;
    b->chordCount = 0;
    b->chordCap = 0;
}

static inline void bucket_clear(HourBucket *b, int32_t hour) {
    b->hour = hour;
    b->pace = (PaceCounts){0};
    b->plainMask[0] = 0;
    b->plainMask[1] = 0;
    b->chordCount = 0;
}

static inline bool bucket_is_empty(const HourBucket *b) {
    return b->plainMask[0] == 0 && b->plainMask[1] == 0 && b->chordCount == 0;
}

static inline KeyCounts *bucket_get_plain(HourBucket *b, uint16_t k) {
    uint64_t bit = 1ULL << (k & 63);
    int word = k >> 6;
    if ((b->plainMask[word] & bit) == 0) {
        b->plainMask[word] |= bit;
        memset(&b->plain[k], 0, sizeof(KeyCounts));
    }
    return &b->plain[k];
}

static KeyCounts *bucket_get_chord(HourBucket *b, uint16_t k) {
    for (uint32_t i = 0; i < b->chordCount; i++) {
        if (b->chords[i].key == k) return &b->chords[i].counts;
    }
    if (b->chordCount == b->chordCap) {
        uint32_t nextCap = b->chordCap ? b->chordCap * 2 : 16;
        if (nextCap < b->chordCap) return NULL;
        KeyEntry *next = (KeyEntry *)realloc(b->chords, nextCap * sizeof(KeyEntry));
        if (!next) return NULL;
        b->chords = next;
        b->chordCap = nextCap;
    }
    KeyEntry *e = &b->chords[b->chordCount++];
    e->key = k;
    memset(&e->counts, 0, sizeof(KeyCounts));
    return &e->counts;
}

static inline KeyCounts *bucket_get(HourBucket *b, uint16_t k) {
    return (k < 128) ? bucket_get_plain(b, k) : bucket_get_chord(b, k);
}

static inline void counts_add(KeyCounts *dst, const KeyCounts *src) {
    dst->presses += src->presses;
    dst->ms += src->ms;
    dst->releases += src->releases;
    dst->repeats += src->repeats;
}

static inline void pace_add(PaceCounts *dst, const PaceCounts *increment) {
    dst->active = MIN(60, dst->active + increment->active);
    dst->peak = MAX(dst->peak, increment->peak);
    dst->presses += increment->presses;
}

// Only called on a temporary bucket. On error the caller discards the entire result.
static bool bucket_overlay(HourBucket *dst, const HourBucket *src) {
    if (bucket_is_empty(src)) return true;
    pace_add(&dst->pace, &src->pace);
    for (int w = 0; w < 2; w++) {
        uint64_t mask = src->plainMask[w];
        while (mask) {
            int bit = __builtin_ctzll(mask);
            mask &= (mask - 1);
            int k = (w << 6) + bit;
            counts_add(bucket_get_plain(dst, (uint16_t)k), &src->plain[k]);
        }
    }
    for (uint32_t i = 0; i < src->chordCount; i++) {
        KeyCounts *c = bucket_get_chord(dst, src->chords[i].key);
        if (!c) return false;
        counts_add(c, &src->chords[i].counts);
    }
    return true;
}

static int32_t wall_hour_for_sec(time_t sec, int64_t *start_sec, int64_t *end_sec) {
    struct tm lt;
    localtime_r(&sec, &lt);
    long gmtoff = lt.tm_gmtoff;
    double shifted = (double)sec + (double)gmtoff;
    int32_t h = (int32_t)floor(shifted / 3600.0);
    int64_t rem = (int64_t)sec + (int64_t)gmtoff - (int64_t)h * 3600LL;
    if (rem < 0) rem = 0;
    if (rem >= 3600) rem %= 3600;
    if (start_sec) *start_sec = (int64_t)sec - rem;
    if (end_sec) *end_sec = (int64_t)sec + (3600 - rem);
    return h;
}

// Growable byte buffer for binary framing with explicit OOM propagation.
typedef struct {
    uint8_t *data;
    size_t len;
    size_t cap;
    bool oom;
} ByteBuf;

static bool buf_reserve(ByteBuf *b, size_t extra) {
    if (b->oom) return false;
    if (extra > SIZE_MAX - b->len) { b->oom = true; return false; }
    if (b->len + extra <= b->cap) return true;
    size_t next = b->cap ? b->cap * 2 : 512;
    while (next < b->len + extra) {
        if (next > SIZE_MAX / 2) { next = b->len + extra; break; }
        next *= 2;
    }
    uint8_t *p = (uint8_t *)realloc(b->data, next);
    if (!p) { b->oom = true; return false; }
    b->data = p;
    b->cap = next;
    return true;
}

static inline void buf_put(ByteBuf *b, const void *src, size_t n) {
    if (n == 0) return;
    if (!buf_reserve(b, n)) return;
    memcpy(b->data + b->len, src, n);
    b->len += n;
}

static inline void buf_u8(ByteBuf *b, uint8_t v)   { buf_put(b, &v, 1); }
static inline void buf_u16(ByteBuf *b, uint16_t v) { buf_put(b, &v, 2); }
static inline void buf_u32(ByteBuf *b, uint32_t v) { buf_put(b, &v, 4); }
static inline void buf_i32(ByteBuf *b, int32_t v)  { buf_put(b, &v, 4); }
static inline void buf_u64(ByteBuf *b, uint64_t v) { buf_put(b, &v, 8); }
static inline void buf_i64(ByteBuf *b, int64_t v)  { buf_put(b, &v, 8); }

static void buf_key_entry(ByteBuf *b, uint16_t k, const KeyCounts *c) {
    buf_u16(b, k);
    buf_u32(b, c->presses);
    buf_u64(b, c->ms);
    buf_u32(b, c->releases);
    buf_u32(b, c->repeats);
}

// Render the 13x13pt @2x template menu bar icon directly via 1-channel alpha CGContext (676 bytes).
static NSImage *make_menu_icon(bool active) {
    CGContextRef ctx = CGBitmapContextCreate(NULL, 26, 26, 8, 26, NULL, (CGBitmapInfo)kCGImageAlphaOnly);
    if (!ctx) return [[NSImage alloc] initWithSize:NSMakeSize(13, 13)];

    CGContextScaleCTM(ctx, 2.0, 2.0);
    CGContextTranslateCTM(ctx, 0.0, 13.0);
    CGContextScaleCTM(ctx, 1.0, -1.0);

    CGFloat barAlpha = active ? 1.0 : 0.53;
    CGContextSetGrayFillColor(ctx, 0.0, barAlpha);
    for (int i = 0; i < 3; i++) {
        CGFloat top = (CGFloat)(5 - i * 2);
        CGRect rect = CGRectMake((CGFloat)(1 + i * 4), top, 3.0, 9.0 - top);
        CGPathRef p = CGPathCreateWithRoundedRect(rect, 0.85, 0.85, NULL);
        CGContextAddPath(ctx, p);
        CGContextFillPath(ctx);
        CGPathRelease(p);
    }
    CGContextSetGrayFillColor(ctx, 0.0, 1.0);
    CGPathRef base = CGPathCreateWithRoundedRect(CGRectMake(1.0, 10.5, 11.0, 1.75), 0.8, 0.8, NULL);
    CGContextAddPath(ctx, base);
    CGContextFillPath(ctx);
    CGPathRelease(base);

    CGImageRef cg = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    NSImage *img = [[NSImage alloc] initWithCGImage:cg size:NSMakeSize(13, 13)];
    CGImageRelease(cg);
    img.template = YES;
    return img;
}

static void release_allocator_memory(void) {
    malloc_zone_pressure_relief(NULL, 0);
}

@interface MenuDaemon : NSObject <NSApplicationDelegate, NSMenuDelegate>
@end

@implementation MenuDaemon {
    // UI
    NSStatusItem *_statusItem;
    NSMenu *_menu;
    NSImage *_activeIcon;
    NSImage *_inactiveIcon;
    BOOL _hasBackgroundArg;

    // Event tap & state
    CFMachPortRef _tap;
    CFRunLoopSourceRef _tapSource;
    BOOL _listening;
    BOOL _paused;
    BOOL _viewing;
    NSString *_problem;

    // Clock cache
    int32_t _wallHour;
    int64_t _hourStartSec;
    int64_t _hourEndSec;

    // Held physical keys (0..127)
    uint64_t _heldMask[2];
    int32_t _heldHour[128];
    uint64_t _heldTick[128];

    // Pending deltas stay with their original hour until a successful commit.
    HourBucket _pendingMain;
    HourBucket *_pendingExtra;
    uint32_t _pendingExtraCount;
    uint32_t _pendingExtraCap;

    // Rolling 60-second speed ring buffer
    uint32_t _speedRing[60];
    int64_t _speedAnchorSec;
    BOOL _hasSpeedAnchor;

    // Hourly pace tracking
    // Keep the current minute across successful 10-second commits.
    int64_t _lastMinute;
    BOOL _hasLastMinute;
    uint32_t _minuteCount;

    // Combined totals for the current hour, allocated only while a dashboard is connected.
    HourBucket *_viewedBucket;
    BOOL _viewedBucketValid;
    uint64_t _dirtyPlainMask[2];
    uint16_t *_dirtyChords;
    uint32_t _dirtyChordCount;
    uint32_t _dirtyChordCap;
    BOOL _needFullPublish;
    BOOL _reloadHistory;
    uint32_t _readRetryCount;

    // SQLite writer + persistent prepared statements
    sqlite3 *_db;
    sqlite3_stmt *_saveSumStmt;
    sqlite3_stmt *_savePaceStmt;
    sqlite3_stmt *_readHourStmt;
    sqlite3_stmt *_readPaceStmt;
    uint32_t _flushRetryCount;

    // One-shot timers, nil between batches and after a successful retry.
    dispatch_source_t _saveTimer;
    dispatch_source_t _refreshTimer;

    // Dashboard and nonblocking anonymous pipes, confined to the main queue.
    pid_t _childPid;
    BOOL _childClosing;
    BOOL _reopenAfterExit;
    int _writeFd;
    int _readFd;
    dispatch_source_t _readSource;
    dispatch_source_t _writeSource;
    dispatch_source_t _procSource;
    BOOL _writeSourceSuspended;
    uint8_t *_outBuf;
    size_t _outOff;
    size_t _outLen;
    BOOL _hasPendingPub;
    BOOL _pendingPubReset;
    BOOL _pendingPubFull;
    BOOL _pendingPubTimeChanged;

    // Auto-update scheduler (delegates network/apply to short-lived KeyStatsUpdater helper)
    dispatch_source_t _updateTimer;
    pid_t _updaterPid;
    dispatch_source_t _updaterProcSource;
    NSString *_availableUpdateVersion;
    BOOL _pendingOpenUpdates;
    BOOL _pendingUpdateStatusChanged;
}

static CGEventRef key_tap_callback(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *refcon) {
    (void)proxy;
    if (refcon) {
        MenuDaemon *daemon = (__bridge MenuDaemon *)refcon;
        [daemon receiveEvent:type event:event];
    }
    return event;
}

- (instancetype)initWithBackground:(BOOL)background {
    self = [super init];
    if (!self) return nil;
    init_tables();
    _hasBackgroundArg = background;
    _writeFd = -1;
    _readFd = -1;
    _childPid = -1;
    _updaterPid = -1;
    _hourStartSec = 0;
    _hourEndSec = 0;
    _wallHour = wall_hour_for_sec(time(NULL), &_hourStartSec, &_hourEndSec);
    bucket_init(&_pendingMain, _wallHour);
    signal(SIGPIPE, SIG_IGN);

#ifndef KEYSTATS_DAEMON_TESTING
    Boolean exists = false;
    Boolean val = CFPreferencesGetAppBooleanValue(CFSTR("paused"), kCFPreferencesCurrentApplication, &exists);
    _paused = (exists && val) ? YES : NO;
#endif
    return self;
}

- (void)dealloc {
    [self detachTap];
    [self cancelSaveTimer];
    [self cancelRefreshTimer];
    [self cancelUpdateScheduler];
    [self teardownPipeSources];
    [self closeDatabase];
    bucket_free(&_pendingMain);
    for (uint32_t i = 0; i < _pendingExtraCount; i++) bucket_free(&_pendingExtra[i]);
    free(_pendingExtra);
    [self freeViewedCache];
}

#pragma mark - SQLite

- (BOOL)openDatabaseAtPath:(const char *)path {
    [self closeDatabase];
    if (sqlite3_open_v2(path, &_db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, NULL) != SQLITE_OK) {
        _problem = _db ? [NSString stringWithUTF8String:sqlite3_errmsg(_db)] : @"Could not open Stats.sqlite";
        [self closeDatabase];
        return NO;
    }
    sqlite3_db_config(_db, SQLITE_DBCONFIG_LOOKASIDE, NULL, 0, 0);
    sqlite3_busy_timeout(_db, 500);
    const char *setup =
        "PRAGMA cache_size=-16;"
        "PRAGMA journal_mode=TRUNCATE;"
        "PRAGMA secure_delete=ON;"
        "CREATE TABLE IF NOT EXISTS sums("
        "  h INTEGER, k INTEGER, n INTEGER, ms INTEGER, releases INTEGER, repeats INTEGER,"
        "  PRIMARY KEY(h,k)) WITHOUT ROWID;"
        "CREATE TABLE IF NOT EXISTS pace(h INTEGER PRIMARY KEY, active INTEGER, peak INTEGER, presses INTEGER);"
        "CREATE TABLE IF NOT EXISTS runs(date REAL, seconds REAL, n INTEGER, peak INTEGER);";
    char *err = NULL;
    if (sqlite3_exec(_db, setup, NULL, NULL, &err) != SQLITE_OK) {
        _problem = err ? [NSString stringWithUTF8String:err] : @"SQLite setup failed";
        if (err) sqlite3_free(err);
        [self closeDatabase];
        return NO;
    }
    const char *sqlSaveSum =
        "INSERT INTO sums VALUES(?,?,?,?,?,?) ON CONFLICT(h,k) DO UPDATE SET "
        "n=n+excluded.n, ms=ms+excluded.ms, releases=releases+excluded.releases, repeats=repeats+excluded.repeats";
    // Pace lives in the same uncommitted hour as its key counts. The write never
    // depends on reading a baseline, including after a failed save or clock change.
    const char *sqlSavePace =
        "INSERT INTO pace VALUES(?,?,?,?) ON CONFLICT(h) DO UPDATE SET "
        "active=min(60,active+excluded.active), peak=max(peak,excluded.peak), "
        "presses=presses+excluded.presses";
    const char *sqlReadHour = "SELECT k, n, ms, releases, repeats FROM sums WHERE h=?";
    const char *sqlReadPace = "SELECT active, peak, presses FROM pace WHERE h=?";

    if (sqlite3_prepare_v2(_db, sqlSaveSum, -1, &_saveSumStmt, NULL) != SQLITE_OK ||
        sqlite3_prepare_v2(_db, sqlSavePace, -1, &_savePaceStmt, NULL) != SQLITE_OK ||
        sqlite3_prepare_v2(_db, sqlReadHour, -1, &_readHourStmt, NULL) != SQLITE_OK ||
        sqlite3_prepare_v2(_db, sqlReadPace, -1, &_readPaceStmt, NULL) != SQLITE_OK) {
        _problem = [NSString stringWithFormat:@"SQLite prepare failed: %s", sqlite3_errmsg(_db)];
        [self closeDatabase];
        return NO;
    }
    sqlite3_db_release_memory(_db);
    return YES;
}

// A lock during startup can prevent even the initial schema/statement
// preparation. No counter is started until storage is usable. Retry only
// after failure, without requiring the user to relaunch the menu process.
- (void)openStorageAtPath:(NSString *)path attempt:(unsigned)attempt {
    if (_db) return;
    if ([self openDatabaseAtPath:path.fileSystemRepresentation]) {
        if (attempt) {
            _problem = nil;
            _viewedBucketValid = NO;
            [self recheck];
            [self updateStatusButton];
            [self publishWithReset:NO full:YES timeChanged:YES];
        }
        return;
    }
    if (attempt == 0) {
        _problem = [NSString stringWithFormat:@"Couldn't open stats. Retrying automatically. %@", _problem ?: @""];
    } else {
        _problem = nil; // show the startup alert once
    }
    __weak typeof(self) weakSelf = self;
    int64_t delay = (1LL << MIN(attempt, 5u)) * NSEC_PER_SEC;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delay), dispatch_get_main_queue(), ^{
        [weakSelf openStorageAtPath:path attempt:MIN(attempt + 1, 5u)];
    });
}

- (void)openDatabase {
    NSArray<NSString *> *dirs = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES);
    NSString *base = dirs.firstObject ?: [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support"];
    NSString *dir = [base stringByAppendingPathComponent:@"Key Stats"];
    mkdir(dir.fileSystemRepresentation, 0700);
    chmod(dir.fileSystemRepresentation, 0700);
    NSString *path = [dir stringByAppendingPathComponent:@"Stats.sqlite"];
    [self openStorageAtPath:path attempt:0];
}

- (void)closeDatabase {
    if (_saveSumStmt) { sqlite3_finalize(_saveSumStmt); _saveSumStmt = NULL; }
    if (_savePaceStmt) { sqlite3_finalize(_savePaceStmt); _savePaceStmt = NULL; }
    if (_readHourStmt) { sqlite3_finalize(_readHourStmt); _readHourStmt = NULL; }
    if (_readPaceStmt) { sqlite3_finalize(_readPaceStmt); _readPaceStmt = NULL; }
    if (_db) { sqlite3_close(_db); _db = NULL; }
}

- (BOOL)readHour:(int32_t)hour intoBucket:(HourBucket *)dst {
    if (!_db || !_readHourStmt || !dst) return NO;
    HourBucket tmp;
    bucket_init(&tmp, hour);

    sqlite3_reset(_readHourStmt);
    if (sqlite3_bind_int64(_readHourStmt, 1, hour) != SQLITE_OK) {
        sqlite3_reset(_readHourStmt);
        bucket_free(&tmp);
        return NO;
    }

    int rc = SQLITE_OK;
    while ((rc = sqlite3_step(_readHourStmt)) == SQLITE_ROW) {
        int64_t k = sqlite3_column_int64(_readHourStmt, 0);
        if (k < 0 || k > 2047) continue;
        KeyCounts *c = bucket_get(&tmp, (uint16_t)k);
        if (!c) {
            sqlite3_reset(_readHourStmt);
            sqlite3_db_release_memory(_db);
            bucket_free(&tmp);
            return NO;
        }
        c->presses = clamp_u32(sqlite3_column_int64(_readHourStmt, 1));
        c->ms = clamp_u64_pos(sqlite3_column_int64(_readHourStmt, 2));
        c->releases = clamp_u32(sqlite3_column_int64(_readHourStmt, 3));
        c->repeats = clamp_u32(sqlite3_column_int64(_readHourStmt, 4));
    }
    sqlite3_reset(_readHourStmt);
    sqlite3_db_release_memory(_db);

    if (rc != SQLITE_DONE || ![self readPaceForHour:hour outPace:&tmp.pace]) {
        bucket_free(&tmp);
        return NO;
    }
    bucket_free(dst);
    *dst = tmp;
    return YES;
}

- (BOOL)readPaceForHour:(int32_t)hour outPace:(PaceCounts *)outPace {
    sqlite3_stmt *stmt = _readPaceStmt;
    if (!stmt || sqlite3_bind_int64(stmt, 1, hour) != SQLITE_OK) return NO;
    PaceCounts p = {0};
    int rc = sqlite3_step(stmt);
    if (rc == SQLITE_ROW) {
        p.active = MIN(60, clamp_u32(sqlite3_column_int64(stmt, 0)));
        p.peak = clamp_u32(sqlite3_column_int64(stmt, 1));
        p.presses = clamp_u32(sqlite3_column_int64(stmt, 2));
        rc = sqlite3_step(stmt);
    }
    sqlite3_reset(stmt);
    if (rc != SQLITE_DONE) return NO;
    *outPace = p;
    return YES;
}

static BOOL save_counts(sqlite3_stmt *stmt, int32_t hour, uint16_t key, const KeyCounts *c) {
    BOOL ok = sqlite3_bind_int64(stmt, 1, hour) == SQLITE_OK &&
              sqlite3_bind_int64(stmt, 2, key) == SQLITE_OK &&
              sqlite3_bind_int64(stmt, 3, c->presses) == SQLITE_OK &&
              sqlite3_bind_int64(stmt, 4, (sqlite3_int64)c->ms) == SQLITE_OK &&
              sqlite3_bind_int64(stmt, 5, c->releases) == SQLITE_OK &&
              sqlite3_bind_int64(stmt, 6, c->repeats) == SQLITE_OK &&
              sqlite3_step(stmt) == SQLITE_DONE;
    sqlite3_reset(stmt);
    return ok;
}

- (BOOL)saveBucket:(const HourBucket *)b {
    if (b->pace.presses) {
        sqlite3_stmt *stmt = _savePaceStmt;
        BOOL ok = sqlite3_bind_int64(stmt, 1, b->hour) == SQLITE_OK &&
                  sqlite3_bind_int64(stmt, 2, b->pace.active) == SQLITE_OK &&
                  sqlite3_bind_int64(stmt, 3, b->pace.peak) == SQLITE_OK &&
                  sqlite3_bind_int64(stmt, 4, b->pace.presses) == SQLITE_OK &&
                  sqlite3_step(stmt) == SQLITE_DONE;
        sqlite3_reset(stmt);
        if (!ok) return NO;
    }
    for (int w = 0; w < 2; w++) {
        for (uint64_t mask = b->plainMask[w]; mask; mask &= mask - 1) {
            uint16_t k = (uint16_t)((w << 6) + __builtin_ctzll(mask));
            if (!save_counts(_saveSumStmt, b->hour, k, &b->plain[k])) return NO;
        }
    }
    for (uint32_t i = 0; i < b->chordCount; i++) {
        const KeyEntry *e = &b->chords[i];
        if (!save_counts(_saveSumStmt, b->hour, e->key, &e->counts)) return NO;
    }
    return YES;
}

- (BOOL)hasPendingData {
    if (!bucket_is_empty(&_pendingMain)) return YES;
    for (uint32_t i = 0; i < _pendingExtraCount; i++) {
        if (!bucket_is_empty(&_pendingExtra[i])) return YES;
    }
    return NO;
}

- (void)cancelSaveTimer {
    if (_saveTimer) {
        dispatch_source_cancel(_saveTimer);
        _saveTimer = nil;
    }
}

- (void)scheduleSaveTimerAfterSeconds:(int64_t)seconds {
    if (_saveTimer) return;
    __weak typeof(self) weakSelf = self;
    _saveTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(
        _saveTimer, dispatch_time(DISPATCH_TIME_NOW, seconds * NSEC_PER_SEC), DISPATCH_TIME_FOREVER, 1LL * NSEC_PER_SEC);
    dispatch_source_set_event_handler(_saveTimer, ^{
        MenuDaemon *s = weakSelf;
        if (!s) return;
        BOOL wasRetry = s->_flushRetryCount > 0;
        BOOL saved = [s flush];
        if (s->_viewing && (wasRetry || !saved || s->_reloadHistory)) {
            [s publishWithReset:NO full:wasRetry timeChanged:NO];
        }
    });
    dispatch_resume(_saveTimer);
}

- (void)cancelRefreshTimer {
    if (_refreshTimer) {
        dispatch_source_cancel(_refreshTimer);
        _refreshTimer = nil;
    }
}

- (void)discardPending {
    bucket_clear(&_pendingMain, _wallHour);
    for (uint32_t i = 0; i < _pendingExtraCount; i++) bucket_free(&_pendingExtra[i]);
    _pendingExtraCount = 0;
    _flushRetryCount = 0;
}

- (BOOL)flush {
    [self cancelSaveTimer];
    if (![self hasPendingData]) return YES;

    BOOL began = _db && _saveSumStmt && _savePaceStmt &&
        sqlite3_exec(_db, "BEGIN IMMEDIATE", NULL, NULL, NULL) == SQLITE_OK;
    BOOL ok = began && [self saveBucket:&_pendingMain];
    for (uint32_t i = 0; ok && i < _pendingExtraCount; i++) {
        ok = [self saveBucket:&_pendingExtra[i]];
    }

    if (ok && sqlite3_exec(_db, "COMMIT", NULL, NULL, NULL) == SQLITE_OK) {
        // A release from a previous hour might have committed before the next
        // live frame. Invalidate the historical report even if no more keys arrive.
        if (_viewing && (_pendingExtraCount || _pendingMain.hour != _wallHour)) {
            _reloadHistory = YES;
            _needFullPublish = YES;
        }
        [self discardPending];
        sqlite3_db_release_memory(_db);
        return YES;
    }

    if (_flushRetryCount == 0) {
        _problem = _db ? [NSString stringWithFormat:@"Couldn't save stats. %s", sqlite3_errmsg(_db)]
                       : @"Couldn't save stats. Database unavailable.";
    }
    if (began) sqlite3_exec(_db, "ROLLBACK", NULL, NULL, NULL);
    if (_db) sqlite3_db_release_memory(_db);
    // Retry even if typing stops. No pending state is mutated before COMMIT.
    int64_t delay = MIN(60LL, 10LL << MIN(_flushRetryCount, 3u));
    if (_flushRetryCount < 3) _flushRetryCount++;
    [self scheduleSaveTimerAfterSeconds:delay];
    return NO;
}

#pragma mark - Viewed Cache (only while Dashboard is open)

- (void)freeViewedCache {
    if (_viewedBucket) {
        bucket_free(_viewedBucket);
        free(_viewedBucket);
        _viewedBucket = NULL;
    }
    _viewedBucketValid = NO;
    free(_dirtyChords);
    _dirtyChords = NULL;
    _dirtyChordCount = 0;
    _dirtyChordCap = 0;
    _dirtyPlainMask[0] = 0;
    _dirtyPlainMask[1] = 0;
    _readRetryCount = 0;
    _reloadHistory = NO;
}

- (BOOL)buildCombinedBucketForHour:(int32_t)hour outBucket:(HourBucket *)dst {
    HourBucket loaded;
    bucket_init(&loaded, hour);
    if (![self readHour:hour intoBucket:&loaded]) {
        bucket_free(&loaded);
        return NO;
    }
    if (_pendingMain.hour == hour && !bucket_is_empty(&_pendingMain)) {
        if (!bucket_overlay(&loaded, &_pendingMain)) {
            bucket_free(&loaded);
            return NO;
        }
    }
    for (uint32_t e = 0; e < _pendingExtraCount; e++) {
        const HourBucket *eb = &_pendingExtra[e];
        if (eb->hour != hour || bucket_is_empty(eb)) continue;
        if (!bucket_overlay(&loaded, eb)) {
            bucket_free(&loaded);
            return NO;
        }
    }
    bucket_free(dst);
    *dst = loaded;
    return YES;
}

- (BOOL)seedViewedCacheForHour:(int32_t)hour {
    if (!_viewedBucket) {
        _viewedBucket = (HourBucket *)calloc(1, sizeof(HourBucket));
        if (!_viewedBucket) {
            _viewedBucketValid = NO;
            _needFullPublish = YES;
            return NO;
        }
        bucket_init(_viewedBucket, hour);
    }
    if (![self buildCombinedBucketForHour:hour outBucket:_viewedBucket]) {
        _viewedBucketValid = NO;
        _needFullPublish = YES;
        return NO;
    }
    _viewedBucketValid = YES;
    _dirtyPlainMask[0] = 0;
    _dirtyPlainMask[1] = 0;
    _dirtyChordCount = 0;
    _needFullPublish = YES;
    return YES;
}

- (void)markViewedDirtyKey:(uint16_t)k {
    if (k < 128) {
        _dirtyPlainMask[k >> 6] |= (1ULL << (k & 63));
        return;
    }
    for (uint32_t i = 0; i < _dirtyChordCount; i++) {
        if (_dirtyChords[i] == k) return;
    }
    if (_dirtyChordCount == _dirtyChordCap) {
        uint32_t nextCap = _dirtyChordCap ? _dirtyChordCap * 2 : 16;
        uint16_t *next = (uint16_t *)realloc(_dirtyChords, nextCap * sizeof(uint16_t));
        if (!next) {
            _needFullPublish = YES;
            return;
        }
        _dirtyChords = next;
        _dirtyChordCap = nextCap;
    }
    _dirtyChords[_dirtyChordCount++] = k;
}

#pragma mark - Counter & Pace

- (void)rolloverToHour:(int32_t)newHour {
    if (newHour == _wallHour) return;
    if (!_flushRetryCount) [self flush];
    _wallHour = newHour;
    _hasLastMinute = NO;
    // On failure keep the original bucket intact. pendingBucketForHour:
    // handles any number of additional hours until a successful commit.
    if (!_pendingExtraCount && bucket_is_empty(&_pendingMain)) bucket_clear(&_pendingMain, newHour);
    if (_viewing) {
        _viewedBucketValid = NO;
        _needFullPublish = YES;
        _reloadHistory = YES;
    }
}

- (HourBucket *)pendingBucketForHour:(int32_t)hour {
    if (_pendingMain.hour == hour) return &_pendingMain;
    // A prior-hour release can be the only pending data. If a failed flush
    // and a clock reversal revisit it, reuse that bucket before the empty slot.
    for (uint32_t i = 0; i < _pendingExtraCount; i++) {
        if (_pendingExtra[i].hour == hour) return &_pendingExtra[i];
    }
    if (hour == _wallHour && bucket_is_empty(&_pendingMain)) {
        _pendingMain.hour = hour;
        return &_pendingMain;
    }
    if (_pendingExtraCount == _pendingExtraCap) {
        uint32_t nextCap = _pendingExtraCap ? _pendingExtraCap * 2 : 4;
        if (nextCap < _pendingExtraCap) return NULL;
        HourBucket *next = (HourBucket *)realloc(_pendingExtra, nextCap * sizeof(HourBucket));
        if (!next) return NULL;
        _pendingExtra = next;
        _pendingExtraCap = nextCap;
    }
    HourBucket *b = &_pendingExtra[_pendingExtraCount++];
    bucket_init(b, hour);
    return b;
}

// Update pending totals first. A failed view-cache allocation can be recovered
// from SQLite plus the pending bucket without lying to the dashboard.
- (HourBucket *)recordAtHour:(int32_t)hour key:(uint16_t)key delta:(KeyCounts)delta {
    HourBucket *b = [self pendingBucketForHour:hour];
    KeyCounts *c = b ? bucket_get(b, key) : NULL;
    if (!c) {
        _problem = @"Memory is low. Some activity could not be recorded.";
        return NULL;
    }
    counts_add(c, &delta);
    if (_viewing) {
        if (_viewedBucketValid && _viewedBucket->hour == hour) {
            KeyCounts *vc = bucket_get(_viewedBucket, key);
            if (vc) {
                counts_add(vc, &delta);
                [self markViewedDirtyKey:key];
            } else {
                _viewedBucketValid = NO;
                _needFullPublish = YES;
            }
        } else {
            _needFullPublish = YES;
        }
    }
    return b;
}

- (void)countPaceAtSecond:(int64_t)sec inBucket:(HourBucket *)bucket {
    if (!_hasSpeedAnchor || sec != _speedAnchorSec) {
        int64_t diff = _hasSpeedAnchor ? (sec - _speedAnchorSec) : 60;
        if (diff >= 60 || diff < 0) {
            memset(_speedRing, 0, sizeof(_speedRing));
        } else {
            for (int64_t s = _speedAnchorSec + 1; s <= sec; s++) {
                _speedRing[ring_index(s)] = 0;
            }
        }
        _speedAnchorSec = sec;
        _hasSpeedAnchor = YES;
    }
    _speedRing[ring_index(sec)] += 1;

    int64_t minute = floor_div60(sec);
    BOOL newMinute = !_hasLastMinute || minute != _lastMinute;
    if (newMinute) {
        _lastMinute = minute;
        _hasLastMinute = YES;
        _minuteCount = 0;
    }
    PaceCounts delta = { .active = newMinute, .peak = ++_minuteCount, .presses = 1 };
    pace_add(&bucket->pace, &delta);
    if (_viewing && _viewedBucketValid) pace_add(&_viewedBucket->pace, &delta);
}

- (void)processKey:(uint16_t)key down:(BOOL)down repeating:(BOOL)repeating mask:(int)mask tick:(uint64_t)tick nowSec:(int64_t)nowSec {
    if (key >= 128) return;
    if (nowSec >= _hourEndSec || nowSec < _hourStartSec) {
        int32_t newHour = wall_hour_for_sec((time_t)nowSec, &_hourStartSec, &_hourEndSec);
        if (newHour != _wallHour) {
            [self rolloverToHour:newHour];
        }
    }

    uint64_t bit = 1ULL << (key & 63);
    int word = key >> 6;

    if (repeating) {
        if (_heldMask[word] & bit) {
            [self recordAtHour:_heldHour[key] key:key delta:(KeyCounts){ .repeats = 1 }];
        }
    } else if (down) {
        if (key != 57) {
            _heldMask[word] |= bit;
            _heldHour[key] = _wallHour;
            _heldTick[key] = tick;
        }
        HourBucket *b = [self recordAtHour:_wallHour key:key delta:(KeyCounts){ .presses = 1 }];
        if (!b) {
            _heldMask[word] &= ~bit;
            return;
        }
        [self countPaceAtSecond:nowSec inBucket:b];
        if ((mask & 11) != 0 && gModBit[key] == 0 && key != 57 && key != 63) {
            [self recordAtHour:_wallHour key:(uint16_t)(key | ((mask & 15) << 7))
                         delta:(KeyCounts){ .presses = 1 }];
        }
    } else if (_heldMask[word] & bit) {
        _heldMask[word] &= ~bit;
        if (tick >= _heldTick[key]) {
            uint64_t ms = (tick - _heldTick[key] + 500000ULL) / 1000000ULL;
            if (ms <= 3600000ULL) {
                [self recordAtHour:_heldHour[key] key:key delta:(KeyCounts){ .ms = ms, .releases = 1 }];
            }
        }
    }
}

- (void)receiveEvent:(CGEventType)type event:(CGEventRef)event {
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        _heldMask[0] = 0;
        _heldMask[1] = 0;
        if (_tap && _listening) CGEventTapEnable(_tap, true);
        return;
    }
    if (!_listening || _paused) return;

    int64_t key64 = CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
    if ((uint64_t)key64 >= 128ULL) return;
    uint16_t key = (uint16_t)key64;

    CGEventFlags flags = CGEventGetFlags(event);
    bool down = (type == kCGEventKeyDown);
    if (type == kCGEventFlagsChanged) {
        if (key == 57) {
            down = true;
        } else if (gFlagBit[key] != 0) {
            down = (flags & gFlagBit[key]) != 0;
        } else {
            return;
        }
    }
    bool repeating = down && (CGEventGetIntegerValueField(event, kCGKeyboardEventAutorepeat) != 0);

    int mask = 0;
    if (flags & kCGEventFlagMaskControl)   mask |= 1;
    if (flags & kCGEventFlagMaskAlternate) mask |= 2;
    if (flags & kCGEventFlagMaskShift)     mask |= 4;
    if (flags & kCGEventFlagMaskCommand)   mask |= 8;

    // Fast commpage wall-clock read (no syscall on ARM64); localtime_r called at most once/hour.
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    int64_t nowSec = (int64_t)ts.tv_sec;
    uint64_t tick = CGEventGetTimestamp(event);

    [self processKey:key down:down repeating:repeating mask:mask tick:tick nowSec:nowSec];

    if (!_saveTimer && [self hasPendingData]) {
        [self scheduleSaveTimerAfterSeconds:10];
    }

    [self scheduleRefreshAfterMillis:250];
}

- (void)scheduleRefreshAfterMillis:(int64_t)millis {
    if (!_viewing || _refreshTimer || _writeFd < 0) return;
    __weak typeof(self) weakSelf = self;
    _refreshTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    // Match the dashboard's original one-shot deadline. Extra tolerance
    // here can fold a third press into a two-press update at 8 presses/sec.
    dispatch_source_set_timer(_refreshTimer, dispatch_time(DISPATCH_TIME_NOW, millis * NSEC_PER_MSEC),
                              DISPATCH_TIME_FOREVER, 0);
    dispatch_source_set_event_handler(_refreshTimer, ^{
        MenuDaemon *s = weakSelf;
        if (!s) return;
        [s cancelRefreshTimer];
        [s publishWithReset:NO full:NO timeChanged:NO];
    });
    dispatch_resume(_refreshTimer);
}

#pragma mark - Binary Snapshot IPC (Non-Blocking, Bounded, Coalescing)

- (void)appendBucketFull:(const HourBucket *)b toBuf:(ByteBuf *)buf {
    uint16_t entryCount = (uint16_t)(__builtin_popcountll(b->plainMask[0]) + __builtin_popcountll(b->plainMask[1]) + b->chordCount);
    buf_i32(buf, b->hour);
    buf_u16(buf, entryCount);
    for (int w = 0; w < 2; w++) {
        uint64_t mask = b->plainMask[w];
        while (mask) {
            int bit = __builtin_ctzll(mask);
            mask &= (mask - 1);
            uint16_t k = (uint16_t)((w << 6) + bit);
            buf_key_entry(buf, k, &b->plain[k]);
        }
    }
    for (uint32_t i = 0; i < b->chordCount; i++) {
        buf_key_entry(buf, b->chords[i].key, &b->chords[i].counts);
    }
}

static void append_pace(ByteBuf *buf, const HourBucket *bucket) {
    buf_i32(buf, bucket->hour);
    buf_u16(buf, (uint16_t)bucket->pace.active);
    buf_u32(buf, bucket->pace.peak);
    buf_u32(buf, bucket->pace.presses);
}

// Complete frames carry every unsaved hour, not just the current wall hour.
// Only cold paths (opening, rollover and recovery) need SQLite reads.
- (void)encodeFrameWithReset:(BOOL)reset full:(BOOL)forceFull timeChanged:(BOOL)timeChanged
                     nowSec:(int64_t)nowSec outBuf:(ByteBuf *)outBuf {
    BOOL full = forceFull || _needFullPublish || reset || timeChanged || _reloadHistory;
    if (full && (!_viewedBucketValid || _viewedBucket->hour != _wallHour)) {
        [self seedViewedCacheForHour:_wallHour];
    }

    ByteBuf historical = {0}, historicalPace = {0};
    uint16_t extraCount = 0;
    BOOL ready = _viewedBucketValid;
    if (full && ready) {
        for (uint32_t i = 0; i <= _pendingExtraCount; ++i) {
            HourBucket *pending = i ? &_pendingExtra[i - 1] : &_pendingMain;
            if (pending->hour == _wallHour || bucket_is_empty(pending)) continue;
            HourBucket combined;
            bucket_init(&combined, pending->hour);
            if (extraCount >= UINT16_MAX - 1 ||
                ![self buildCombinedBucketForHour:pending->hour outBucket:&combined]) {
                ready = NO;
                break;
            }
            [self appendBucketFull:&combined toBuf:&historical];
            append_pace(&historicalPace, &combined);
            bucket_free(&combined);
            extraCount++;
            if (historical.oom || historicalPace.oom || historical.len > kMaxPayload) {
                ready = NO;
                break;
            }
        }
    }

    if (!ready) {
        // Never install a partial baseline. The retry must run even after the
        // last input event, and a delayed rollover must still invalidate history.
        _needFullPublish = YES;
        _reloadHistory |= timeChanged;
        if (!_readRetryCount && !_problem) _problem = @"Couldn't load live stats. Retrying…";
        [self scheduleRefreshAfterMillis:1000LL << MIN(_readRetryCount, 5u)];
        if (_readRetryCount < 5) _readRetryCount++;
    }

    ByteBuf buf = {0};
    buf_u32(&buf, kSnapshotMagic);
    buf_u32(&buf, 0);

    BOOL consumedOpenUpdates = _pendingOpenUpdates;
    BOOL consumedUpdateStatus = _pendingUpdateStatusChanged;
    uint8_t flags = 0;
    if (_listening) flags |= kFlagListening;
    if (_paused) flags |= kFlagPaused;
    if (reset) flags |= kFlagReset;
    if (full && ready) flags |= kFlagFullLiveHours;
    if (ready && (timeChanged || _reloadHistory)) flags |= kFlagTimeChanged;
    if (consumedOpenUpdates) flags |= kFlagOpenUpdates;
    if (consumedUpdateStatus) flags |= kFlagUpdateStatusChanged;
    buf_u8(&buf, flags);

    // Compact 60s speed window (only non-zero recent seconds).
    uint8_t speedOffsets[60];
    uint32_t speedVals[60];
    uint8_t speedCount = 0;
    if (_hasSpeedAnchor && nowSec >= _speedAnchorSec && nowSec - _speedAnchorSec < 60) {
        for (int off = 0; off < 60; off++) {
            int64_t s = _speedAnchorSec - off;
            if (s <= nowSec - 60 || s > nowSec) continue;
            uint32_t v = _speedRing[ring_index(s)];
            if (v > 0) {
                speedOffsets[speedCount] = (uint8_t)off;
                speedVals[speedCount] = v;
                speedCount++;
            }
        }
    }
    buf_i64(&buf, speedCount > 0 ? _speedAnchorSec : 0);
    buf_u8(&buf, speedCount);
    for (uint8_t i = 0; i < speedCount; i++) {
        buf_u8(&buf, speedOffsets[i]);
        buf_u32(&buf, speedVals[i]);
    }

    BOOL includePace = ready && _viewedBucket->pace.presses > 0;
    buf_u16(&buf, ready ? (uint16_t)(extraCount + includePace) : 0);
    if (includePace) append_pace(&buf, _viewedBucket);
    if (ready) buf_put(&buf, historicalPace.data, historicalPace.len);
    free(historicalPace.data);

    if (ready && full) {
        BOOL includeViewed = !bucket_is_empty(_viewedBucket);
        buf_u16(&buf, (uint16_t)(extraCount + includeViewed));
        if (includeViewed) [self appendBucketFull:_viewedBucket toBuf:&buf];
        buf_put(&buf, historical.data, historical.len);
    } else if (ready && (_dirtyPlainMask[0] || _dirtyPlainMask[1] || _dirtyChordCount)) {
        uint16_t dirtyCount = (uint16_t)(__builtin_popcountll(_dirtyPlainMask[0])
                                       + __builtin_popcountll(_dirtyPlainMask[1])
                                       + _dirtyChordCount);
        buf_u16(&buf, 1);
        buf_i32(&buf, _viewedBucket->hour);
        buf_u16(&buf, dirtyCount);
        for (int w = 0; w < 2; w++) {
            uint64_t mask = _dirtyPlainMask[w];
            while (mask) {
                int bit = __builtin_ctzll(mask);
                mask &= (mask - 1);
                uint16_t k = (uint16_t)((w << 6) + bit);
                buf_key_entry(&buf, k, &_viewedBucket->plain[k]);
            }
        }
        for (uint32_t i = 0; i < _dirtyChordCount; i++) {
            uint16_t k = _dirtyChords[i];
            KeyCounts *c = bucket_get_chord(_viewedBucket, k);
            if (c) buf_key_entry(&buf, k, c);
            else buf.oom = true;
        }
    } else {
        buf_u16(&buf, 0);
    }

    free(historical.data);

    // Optional error message.
    BOOL consumedProblem = NO;
    if (_problem.length > 0) {
        const char *utf8 = _problem.UTF8String;
        size_t slen = utf8 ? strlen(utf8) : 0;
        if (slen > 65535) slen = 65535;
        buf_u16(&buf, (uint16_t)slen);
        if (slen > 0) buf_put(&buf, utf8, slen);
        consumedProblem = YES;
    } else {
        buf_u16(&buf, 0);
    }

    if (buf.oom || !buf.data || buf.len < 8 || buf.len - 8 > kMaxPayload) {
        free(buf.data);
        memset(outBuf, 0, sizeof(*outBuf));
        outBuf->oom = true;
        _needFullPublish = YES;
        return;
    }

    uint32_t payloadLen = (uint32_t)(buf.len - 8);
    memcpy(buf.data + 4, &payloadLen, 4);

    // Commit state clears only after frame serialization succeeded cleanly.
    if (ready) {
        _needFullPublish = NO;
        _reloadHistory = NO;
        _readRetryCount = 0;
        _dirtyPlainMask[0] = 0;
        _dirtyPlainMask[1] = 0;
        _dirtyChordCount = 0;
    }
    if (consumedProblem) _problem = nil;
    if (consumedOpenUpdates) _pendingOpenUpdates = NO;
    if (consumedUpdateStatus) _pendingUpdateStatusChanged = NO;
    *outBuf = buf;
}

- (void)teardownWriteSource {
    free(_outBuf);
    _outBuf = NULL;
    _outOff = 0;
    _outLen = 0;
    _hasPendingPub = NO;
    _pendingPubReset = NO;
    _pendingPubFull = NO;
    _pendingPubTimeChanged = NO;
    if (_writeSource) {
        if (_writeSourceSuspended) {
            dispatch_resume(_writeSource);
            _writeSourceSuspended = NO;
        }
        dispatch_source_cancel(_writeSource);
        _writeSource = nil;
        _writeFd = -1; // closed by cancel handler
    } else if (_writeFd >= 0) {
        close(_writeFd);
        _writeFd = -1;
    }
}

- (void)teardownPipeSources {
    if (_readSource) {
        dispatch_source_cancel(_readSource);
        _readSource = nil;
        _readFd = -1; // closed by cancel handler
    } else if (_readFd >= 0) {
        close(_readFd);
        _readFd = -1;
    }
    [self teardownWriteSource];
    if (_procSource) {
        dispatch_source_cancel(_procSource);
        _procSource = nil;
    }
}

- (void)drainOutgoingPipe {
    while (_outBuf && _outOff < _outLen && _writeFd >= 0) {
        ssize_t n = write(_writeFd, _outBuf + _outOff, _outLen - _outOff);
        if (n > 0) {
            _outOff += (size_t)n;
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            if (_writeSourceSuspended) {
                _writeSourceSuspended = NO;
                dispatch_resume(_writeSource);
            } else if (!_writeSource) {
                int fd = _writeFd;
                __weak typeof(self) weakSelf = self;
                _writeSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_WRITE, (uintptr_t)fd, 0, dispatch_get_main_queue());
                dispatch_source_set_event_handler(_writeSource, ^{
                    [weakSelf drainOutgoingPipe];
                });
                dispatch_source_set_cancel_handler(_writeSource, ^{
                    close(fd);
                });
                dispatch_resume(_writeSource);
            }
            return;
        } else {
            // EPIPE or fatal write error: child stopped reading.
            [self teardownWriteSource];
            return;
        }
    }

    if (_outBuf && _outOff >= _outLen) {
        free(_outBuf);
        _outBuf = NULL;
        _outOff = 0;
        _outLen = 0;
    }

    if (_hasPendingPub && _writeFd >= 0) {
        [self publishWithReset:NO full:NO timeChanged:NO];
    } else if (_writeSource && !_writeSourceSuspended) {
        _writeSourceSuspended = YES;
        dispatch_suspend(_writeSource);
    }
}

- (void)publishWithReset:(BOOL)reset full:(BOOL)forceFull timeChanged:(BOOL)timeChanged {
    if (_writeFd < 0) return;
    // Keep at most one serialized frame, plus flags for a fresh snapshot after
    // it drains. Pending keys stay dirty until serialization succeeds.
    _pendingPubReset |= reset;
    _pendingPubFull |= forceFull || reset;
    _pendingPubTimeChanged |= timeChanged;
    _hasPendingPub = YES;
    if (_outBuf) return;

    ByteBuf buf = {0};
    [self encodeFrameWithReset:_pendingPubReset full:_pendingPubFull timeChanged:_pendingPubTimeChanged
                        nowSec:(int64_t)time(NULL) outBuf:&buf];
    if (buf.oom || !buf.data) {
        if (_writeSource && !_writeSourceSuspended) {
            _writeSourceSuspended = YES;
            dispatch_suspend(_writeSource);
        }
        [self scheduleRefreshAfterMillis:1000];
        return;
    }
    _pendingPubReset = _pendingPubFull = _pendingPubTimeChanged = _hasPendingPub = NO;
    _outBuf = buf.data;
    _outOff = 0;
    _outLen = buf.len;
    [self drainOutgoingPipe];
}

#pragma mark - Tracking & Permissions

- (NSString *)statusText {
    if (!_db) return @"Storage unavailable, retrying";
    if (_paused) return @"Paused";
    if (_listening) return @"Tracking";
    return @"Input Monitoring needed";
}

- (void)updateStatusButton {
    NSStatusBarButton *btn = _statusItem.button;
    if (!btn) return;
    btn.image = _listening ? _activeIcon : _inactiveIcon;
    btn.accessibilityLabel = [NSString stringWithFormat:@"Key Stats, %@", [self statusText]];
}

- (void)detachTap {
    if (_tapSource) {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), _tapSource, kCFRunLoopCommonModes);
        CFRelease(_tapSource);
        _tapSource = NULL;
    }
    if (_tap) {
        CFMachPortInvalidate(_tap);
        CFRelease(_tap);
        _tap = NULL;
    }
    if (_listening) {
        _listening = NO;
        [self updateStatusButton];
    }
    _heldMask[0] = 0;
    _heldMask[1] = 0;
}

- (void)recheck {
#ifdef KEYSTATS_DAEMON_TESTING
    return; // Synthetic tests never install a system event tap.
#endif
    if (!_db || _paused || !CGPreflightListenEventAccess()) {
        if (_tap) [self detachTap];
        return;
    }
    if (_tap && CFMachPortIsValid(_tap)) {
        CGEventTapEnable(_tap, true);
        if (!_listening) {
            _listening = YES;
            [self updateStatusButton];
        }
        return;
    }
    [self detachTap];
    CGEventMask mask = (1ULL << kCGEventKeyDown) | (1ULL << kCGEventKeyUp) | (1ULL << kCGEventFlagsChanged);
    CFMachPortRef port = CGEventTapCreate(
        kCGSessionEventTap, kCGTailAppendEventTap, kCGEventTapOptionListenOnly,
        mask, key_tap_callback, (__bridge void *)self);
    if (!port) return;
    _tap = port;
    _tapSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0);
    if (!_tapSource) {
        [self detachTap];
        return;
    }
    CFRunLoopAddSource(CFRunLoopGetMain(), _tapSource, kCFRunLoopCommonModes);
    CGEventTapEnable(port, true);
    _listening = YES;
    [self updateStatusButton];
}

- (void)enableTracking {
#ifdef KEYSTATS_DAEMON_TESTING
    return;
#endif
    if (_paused) [self toggleTracking];
    if (!CGPreflightListenEventAccess()) (void)CGRequestListenEventAccess();
    [self recheck];
    if (!_listening) {
        NSURL *url = [NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"];
        [[NSWorkspace sharedWorkspace] openURL:url];
    }
}

- (void)toggleTracking {
    _paused = !_paused;
#ifndef KEYSTATS_DAEMON_TESTING
    CFPreferencesSetAppValue(CFSTR("paused"), _paused ? kCFBooleanTrue : kCFBooleanFalse, kCFPreferencesCurrentApplication);
    CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication);
#endif
    if (_paused) {
        [self detachTap];
        [self flush];
    } else {
        [self recheck];
    }
    [self updateStatusButton];
}

- (BOOL)clearStats {
    if (!_db) {
        _problem = @"Stats storage unavailable.";
        return NO;
    }
    if (sqlite3_exec(_db, "BEGIN IMMEDIATE; DELETE FROM sums; DELETE FROM runs; DELETE FROM pace; COMMIT;", NULL, NULL, NULL) != SQLITE_OK) {
        _problem = [NSString stringWithUTF8String:sqlite3_errmsg(_db)];
        sqlite3_exec(_db, "ROLLBACK", NULL, NULL, NULL);
        if (!_saveTimer && [self hasPendingData]) {
            [self scheduleSaveTimerAfterSeconds:10];
        }
        return NO;
    }
    [self cancelSaveTimer];
    _problem = nil;
    [self discardPending];
    sqlite3_db_release_memory(_db);
    memset(_speedRing, 0, sizeof(_speedRing));
    _speedAnchorSec = 0;
    _hasSpeedAnchor = NO;
    _heldMask[0] = 0;
    _heldMask[1] = 0;
    _hasLastMinute = NO;
    _minuteCount = 0;
    if (_viewedBucket) {
        bucket_clear(_viewedBucket, _wallHour);
        _viewedBucketValid = YES;
    }
    _dirtyPlainMask[0] = 0;
    _dirtyPlainMask[1] = 0;
    _dirtyChordCount = 0;
    _reloadHistory = NO;
    _needFullPublish = YES;

#ifndef KEYSTATS_DAEMON_TESTING
    // Also clear PracticeScore.history in the dashboard helper's preferences domain so clear survives immediate close.
    CFPreferencesSetValue(
        CFSTR("typingTests"), NULL, CFSTR("app.devved.keystats.dashboard"),
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    CFPreferencesSynchronize(
        CFSTR("app.devved.keystats.dashboard"), kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
#endif
    return YES;
}

#pragma mark - Dashboard Helper Lifecycle

// Called only after waitpid confirms exit. A process-exit event can run
// before the read source, so consume any final command before closing it.
- (void)cleanupChild {
    _childPid = -1;
    _viewing = NO;
    [self drainCommands];
    [self teardownPipeSources];
    [self cancelRefreshTimer];
    [self freeViewedCache];
    _childClosing = NO;
    _reopenAfterExit = NO;
    [self flush];
    release_allocator_memory();
}

- (void)handleCommandByte:(uint8_t)cmd {
    switch (cmd) {
        case 'T':
            [self toggleTracking];
            [self publishWithReset:NO full:NO timeChanged:NO];
            break;
        case 'C': {
            BOOL cleared = [self clearStats];
            [self publishWithReset:cleared full:cleared timeChanged:NO];
            break;
        }
        case 'E':
            [self enableTracking];
            [self publishWithReset:NO full:NO timeChanged:NO];
            break;
        case 'K':
            [self recheck];
            [self publishWithReset:NO full:YES timeChanged:NO];
            break;
        case 'R':
            [self publishWithReset:NO full:YES timeChanged:YES];
            break;
        case 'W':
            _childClosing = YES;
            break;
        case 'Q':
            // A final command can be read from cleanupChild. Complete teardown
            // before a failed quit tries to present the save error in a new helper.
            if (_childPid < 0) dispatch_async(dispatch_get_main_queue(), ^{ [NSApp terminate:nil]; });
            else [NSApp terminate:nil];
            break;
        default:
            break;
    }
}

- (void)drainCommands {
    uint8_t bytes[128];
    while (_readFd >= 0) {
        ssize_t n = read(_readFd, bytes, sizeof(bytes));
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return;
        if (n <= 0) {
            _childClosing = YES;
            dispatch_source_cancel(_readSource);
            _readSource = nil;
            _readFd = -1;
            return;
        }
        for (ssize_t i = 0; i < n; i++) [self handleCommandByte:bytes[i]];
    }
}

static BOOL reap_child(pid_t pid, int options) {
    pid_t result;
    do { result = waitpid(pid, NULL, options); } while (result == -1 && errno == EINTR);
    return result == pid || (result == -1 && errno == ECHILD);
}

- (void)openDashboard {
    if (_childPid > 0) {
        if (!reap_child(_childPid, WNOHANG)) {
            [self drainCommands];
            if (_childClosing || _writeFd < 0) {
                _reopenAfterExit = YES;
                return;
            }
            // LaunchServices may not know a newly launched child yet. It
            // activates itself at startup. Keep its process watcher regardless.
            NSRunningApplication *running = [NSRunningApplication runningApplicationWithProcessIdentifier:_childPid];
            [running activateWithOptions:NSApplicationActivateAllWindows];
            return;
        }
        [self cleanupChild];
    }

    NSString *helperPath = [[NSBundle mainBundle].bundleURL
        URLByAppendingPathComponent:@"Contents/Helpers/Key Stats Dashboard.app/Contents/MacOS/KeyStatsDashboard"].path;
    [self launchDashboardAtPath:helperPath.fileSystemRepresentation];
}

- (void)launchDashboardAtPath:(const char *)execPath {
    if (!execPath || access(execPath, X_OK) != 0) {
        _problem = @"Dashboard helper missing.";
        return;
    }

    int statePipe[2] = {-1, -1};
    int cmdPipe[2] = {-1, -1};
    if (pipe(statePipe) != 0 || pipe(cmdPipe) != 0) {
        if (statePipe[0] >= 0) { close(statePipe[0]); close(statePipe[1]); }
        if (cmdPipe[0] >= 0) { close(cmdPipe[0]); close(cmdPipe[1]); }
        return;
    }
    if (fcntl(statePipe[1], F_SETFL, O_NONBLOCK) < 0 ||
        fcntl(cmdPipe[0], F_SETFL, O_NONBLOCK) < 0) {
        close(statePipe[0]); close(statePipe[1]); close(cmdPipe[0]); close(cmdPipe[1]);
        _problem = @"Could not configure dashboard pipes.";
        return;
    }

    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attr;
    if (posix_spawn_file_actions_init(&actions) != 0) {
        close(statePipe[0]); close(statePipe[1]); close(cmdPipe[0]); close(cmdPipe[1]);
        return;
    }
    if (posix_spawnattr_init(&attr) != 0) {
        posix_spawn_file_actions_destroy(&actions);
        close(statePipe[0]); close(statePipe[1]); close(cmdPipe[0]); close(cmdPipe[1]);
        return;
    }

    int setupRC = 0;
#ifdef POSIX_SPAWN_CLOEXEC_DEFAULT
    setupRC |= posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT);
    if (fcntl(STDERR_FILENO, F_GETFD) >= 0)
        setupRC |= posix_spawn_file_actions_addinherit_np(&actions, STDERR_FILENO);
#endif
    setupRC |= posix_spawn_file_actions_adddup2(&actions, statePipe[0], STDIN_FILENO);
    setupRC |= posix_spawn_file_actions_adddup2(&actions, cmdPipe[1], STDOUT_FILENO);
    int endpoints[] = {statePipe[0], statePipe[1], cmdPipe[0], cmdPipe[1]};
    for (size_t i = 0; i < sizeof(endpoints)/sizeof(endpoints[0]); i++) {
        if (endpoints[i] > STDOUT_FILENO)
            setupRC |= posix_spawn_file_actions_addclose(&actions, endpoints[i]);
    }

    char *argv[] = { (char *)execPath, (char *)"--dashboard", NULL };
    pid_t pid = -1;
    int rc = (setupRC == 0) ? posix_spawn(&pid, execPath, &actions, &attr, argv, environ) : setupRC;
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attr);
    close(statePipe[0]);
    close(cmdPipe[1]);

    if (rc != 0 || pid <= 0) {
        close(statePipe[1]);
        close(cmdPipe[0]);
        _problem = [NSString stringWithFormat:@"Could not open dashboard (%d).", rc];
        return;
    }

    _childPid = pid;
    _writeFd = statePipe[1];
    _readFd = cmdPipe[0];
    _viewing = YES;

    int rfd = _readFd;
    __weak typeof(self) weakSelf = self;
    _readSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)rfd, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(_readSource, ^{
        MenuDaemon *s = weakSelf;
        if (s && s->_readFd == rfd) [s drainCommands];
    });
    dispatch_source_set_cancel_handler(_readSource, ^{
        close(rfd);
    });
    dispatch_resume(_readSource);

    _procSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, (uintptr_t)pid, DISPATCH_PROC_EXIT, dispatch_get_main_queue());
    dispatch_source_set_event_handler(_procSource, ^{
        MenuDaemon *s = weakSelf;
        if (!s || s->_childPid != pid) return;
        if (!reap_child(pid, 0)) return; // DISPATCH_PROC_EXIT, already exited
        BOOL reopen = s->_reopenAfterExit;
        [s cleanupChild];
        if (reopen) [s openDashboard];
    });
    dispatch_resume(_procSource);

    [self recheck];
    [self publishWithReset:NO full:YES timeChanged:NO];
}

#pragma mark - Auto-Update Scheduling (Out-of-Process Helper)

static BOOL parse_semver_parts(NSString *raw, int parts[4], BOOL *hasPre) {
    if (![raw isKindOfClass:[NSString class]]) return NO;
    NSString *s = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (s.length == 0) return NO;
    if ([s hasPrefix:@"v"] || [s hasPrefix:@"V"]) s = [s substringFromIndex:1];
    NSRange plus = [s rangeOfString:@"+"];
    if (plus.location != NSNotFound) s = [s substringToIndex:plus.location];
    NSRange dash = [s rangeOfString:@"-"];
    *hasPre = (dash.location != NSNotFound);
    if (dash.location != NSNotFound) s = [s substringToIndex:dash.location];
    NSArray<NSString *> *items = [s componentsSeparatedByString:@"."];
    if (items.count < 1 || items.count > 4) return NO;
    for (int i = 0; i < 4; i++) parts[i] = 0;
    for (NSUInteger i = 0; i < items.count; i++) {
        NSString *piece = items[i];
        if (piece.length == 0) return NO;
        const char *c = piece.UTF8String;
        if (!c || !*c) return NO;
        int val = 0;
        for (const char *p = c; *p; p++) {
            if (*p < '0' || *p > '9') return NO;
            if (val > 100000000) return NO;
            val = val * 10 + (*p - '0');
        }
        parts[i] = val;
    }
    return YES;
}

static int compare_semver_strings(NSString *a, NSString *b) {
    int pa[4], pb[4];
    BOOL preA = NO, preB = NO;
    if (!parse_semver_parts(a, pa, &preA) || !parse_semver_parts(b, pb, &preB)) return 0;
    for (int i = 0; i < 4; i++) {
        if (pa[i] != pb[i]) return pa[i] < pb[i] ? -1 : 1;
    }
    if (preA != preB) return preA ? -1 : 1;
    return 0;
}

- (NSString *)updatesDirectoryPath {
    const char *override = getenv("KEYSTATS_UPDATE_DIR");
    if (override && override[0] != '\0') {
        return [NSString stringWithUTF8String:override];
    }
    NSArray<NSString *> *dirs = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES);
    NSString *base = dirs.firstObject ?: [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support"];
    return [[base stringByAppendingPathComponent:@"Key Stats"] stringByAppendingPathComponent:@"Updates"];
}

- (NSDictionary *)readUpdateJSONFile:(NSString *)filename {
    NSString *path = [[self updatesDirectoryPath] stringByAppendingPathComponent:filename];
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) return nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [obj isKindOfClass:[NSDictionary class]] ? (NSDictionary *)obj : nil;
}

- (NSString *)readAvailableUpdateVersion {
    NSDictionary *state = [self readUpdateJSONFile:@"state.json"];
    NSDictionary *release = [state[@"latestRelease"] isKindOfClass:[NSDictionary class]] ? state[@"latestRelease"] : nil;
    NSString *latest = [release[@"version"] isKindOfClass:[NSString class]] ? release[@"version"] : nil;
    if (latest.length == 0) return nil;

    NSString *installed = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    if (![installed isKindOfClass:[NSString class]] || installed.length == 0) return nil;
    if (compare_semver_strings(latest, installed) <= 0) return nil;

    NSDictionary *config = [self readUpdateJSONFile:@"config.json"];
    NSString *skipped = [config[@"skippedVersion"] isKindOfClass:[NSString class]] ? config[@"skippedVersion"] : nil;
    if (skipped.length > 0 && compare_semver_strings(latest, skipped) == 0) return nil;
    return latest;
}

- (BOOL)shouldRunAutoUpdateScheduler {
#ifdef KEYSTATS_DAEMON_TESTING
    return NO;
#else
    if (getenv("KS_FIXTURE_DIR") != NULL) return NO;
    if (getenv("KEYSTATS_UPDATE_ALLOW_NONPROD") != NULL) return YES;
    NSString *bid = [NSBundle mainBundle].bundleIdentifier;
    return [bid isEqualToString:@"app.devved.keystats"];
#endif
}

- (void)cancelUpdateScheduler {
    if (_updateTimer) {
        dispatch_source_cancel(_updateTimer);
        _updateTimer = nil;
    }
    if (_updaterProcSource) {
        dispatch_source_cancel(_updaterProcSource);
        _updaterProcSource = nil;
    }
}

- (void)startUpdateScheduler {
    if (![self shouldRunAutoUpdateScheduler]) return;
    if (_updateTimer) return;

    int64_t initialDelay = 60;
    const char *delayEnv = getenv("KEYSTATS_UPDATE_INITIAL_DELAY");
    if (delayEnv && delayEnv[0] != '\0') {
        long parsed = strtol(delayEnv, NULL, 10);
        if (parsed >= 0 && parsed <= 86400) initialDelay = (int64_t)parsed;
    }
    int64_t pollInterval = 6 * 3600;
    const char *pollEnv = getenv("KEYSTATS_UPDATE_POLL_INTERVAL");
    if (pollEnv && pollEnv[0] != '\0') {
        long parsed = strtol(pollEnv, NULL, 10);
        if (parsed >= 1 && parsed <= 86400 * 7) pollInterval = (int64_t)parsed;
    }
    uint64_t initialLeeway = (initialDelay <= 10) ? (100ULL * NSEC_PER_MSEC) : (10ULL * NSEC_PER_SEC);
    uint64_t pollLeeway = (pollInterval >= 600) ? (300ULL * NSEC_PER_SEC) : (1ULL * NSEC_PER_SEC);

    __weak typeof(self) weakSelf = self;
    _updateTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(
        _updateTimer,
        dispatch_time(DISPATCH_TIME_NOW, initialDelay * NSEC_PER_SEC),
        DISPATCH_TIME_FOREVER,
        initialLeeway);
    dispatch_source_set_event_handler(_updateTimer, ^{
        MenuDaemon *s = weakSelf;
        if (!s) return;
        if (s->_updateTimer) {
            dispatch_source_set_timer(
                s->_updateTimer,
                dispatch_time(DISPATCH_TIME_NOW, pollInterval * NSEC_PER_SEC),
                (uint64_t)pollInterval * NSEC_PER_SEC,
                pollLeeway);
        }
        [s runBackgroundUpdateCheck];
    });
    dispatch_resume(_updateTimer);
}

- (void)runBackgroundUpdateCheck {
    if (_updaterPid > 0) return;

    NSDictionary *config = [self readUpdateJSONFile:@"config.json"];
    if ([config[@"autoCheck"] isKindOfClass:[NSNumber class]] && ![config[@"autoCheck"] boolValue]) {
        return;
    }

    NSString *updaterPath = [[NSBundle mainBundle].bundleURL
        URLByAppendingPathComponent:@"Contents/Helpers/KeyStatsUpdater"].path;
    const char *execPath = updaterPath.fileSystemRepresentation;
    if (!execPath || access(execPath, X_OK) != 0) return;

    NSString *bundlePath = [NSBundle mainBundle].bundleURL.path;
    NSString *pidStr = [NSString stringWithFormat:@"%d", (int)getpid()];

    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attr;
    if (posix_spawn_file_actions_init(&actions) != 0) return;
    if (posix_spawnattr_init(&attr) != 0) {
        posix_spawn_file_actions_destroy(&actions);
        return;
    }

    int setupRC = 0;
#ifdef POSIX_SPAWN_CLOEXEC_DEFAULT
    setupRC |= posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT);
#endif
    int devNull = open("/dev/null", O_RDWR);
    if (devNull >= 0) {
        setupRC |= posix_spawn_file_actions_adddup2(&actions, devNull, STDIN_FILENO);
        setupRC |= posix_spawn_file_actions_adddup2(&actions, devNull, STDOUT_FILENO);
        setupRC |= posix_spawn_file_actions_adddup2(&actions, devNull, STDERR_FILENO);
        if (devNull > STDERR_FILENO) setupRC |= posix_spawn_file_actions_addclose(&actions, devNull);
    }

    char *argv[9];
    int argc = 0;
    argv[argc++] = (char *)execPath;
    argv[argc++] = (char *)"--background-check";
    argv[argc++] = (char *)"--app";
    argv[argc++] = (char *)bundlePath.fileSystemRepresentation;
    argv[argc++] = (char *)"--daemon-pid";
    argv[argc++] = (char *)pidStr.UTF8String;
    if (_viewing) argv[argc++] = (char *)"--dashboard-open";
    argv[argc] = NULL;

    pid_t pid = -1;
    int rc = (setupRC == 0) ? posix_spawn(&pid, execPath, &actions, &attr, argv, environ) : setupRC;
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attr);
    if (devNull >= 0) close(devNull);
    if (rc != 0 || pid <= 0) return;

    _updaterPid = pid;
    __weak typeof(self) weakSelf = self;
    _updaterProcSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, (uintptr_t)pid, DISPATCH_PROC_EXIT, dispatch_get_main_queue());
    dispatch_source_set_event_handler(_updaterProcSource, ^{
        MenuDaemon *s = weakSelf;
        if (!s || s->_updaterPid != pid) return;
        int status = 0;
        pid_t w;
        do { w = waitpid(pid, &status, 0); } while (w == -1 && errno == EINTR);
        s->_updaterPid = -1;
        if (s->_updaterProcSource) {
            dispatch_source_cancel(s->_updaterProcSource);
            s->_updaterProcSource = nil;
        }
        s->_availableUpdateVersion = [s readAvailableUpdateVersion];
        if (WIFEXITED(status) && WEXITSTATUS(status) == 42 && !s->_viewing) {
            // Detached updater has staged a compatible release and is waiting for a clean quit.
            [NSApp terminate:nil];
            return;
        }
        if (s->_viewing) {
            s->_pendingUpdateStatusChanged = YES;
            [s publishWithReset:NO full:NO timeChanged:NO];
        }
        release_allocator_memory();
    });
    dispatch_resume(_updaterProcSource);
}

#pragma mark - AppKit Menu & Notifications

- (void)menuNeedsUpdate:(NSMenu *)menu {
    [menu removeAllItems];
    _availableUpdateVersion = [self readAvailableUpdateVersion];
    NSMenuItem *status = [[NSMenuItem alloc] initWithTitle:[NSString stringWithFormat:@"Key Stats · %@", [self statusText]]
                                                    action:nil
                                             keyEquivalent:@""];
    status.enabled = NO;
    [menu addItem:status];

    NSMenuItem *openItem = [[NSMenuItem alloc] initWithTitle:@"Open Key Stats"
                                                      action:@selector(menuOpen:)
                                               keyEquivalent:@"o"];
    openItem.target = self;
    [menu addItem:openItem];
    [menu addItem:[NSMenuItem separatorItem]];

    if (_listening || _paused) {
        NSMenuItem *toggle = [[NSMenuItem alloc] initWithTitle:_paused ? @"Resume tracking" : @"Pause tracking"
                                                        action:@selector(menuToggle:)
                                                 keyEquivalent:@""];
        toggle.target = self;
        [menu addItem:toggle];
    } else {
        NSMenuItem *enable = [[NSMenuItem alloc] initWithTitle:@"Enable tracking…"
                                                        action:@selector(menuEnable:)
                                                 keyEquivalent:@""];
        enable.target = self;
        [menu addItem:enable];
    }

    [menu addItem:[NSMenuItem separatorItem]];
    NSString *updateTitle = _availableUpdateVersion.length > 0
        ? [NSString stringWithFormat:@"Update Available (v%@)…", _availableUpdateVersion]
        : @"Check for Updates…";
    NSMenuItem *updateItem = [[NSMenuItem alloc] initWithTitle:updateTitle
                                                        action:@selector(menuCheckUpdates:)
                                                 keyEquivalent:@""];
    updateItem.target = self;
    [menu addItem:updateItem];

    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *quit = [[NSMenuItem alloc] initWithTitle:@"Quit Key Stats"
                                                  action:@selector(menuQuit:)
                                           keyEquivalent:@"q"];
    quit.target = self;
    [menu addItem:quit];
}

- (void)menuOpen:(id)sender { (void)sender; [self openDashboard]; }
- (void)menuCheckUpdates:(id)sender {
    (void)sender;
    _pendingOpenUpdates = YES;
    if (_viewing && !_childClosing && _writeFd >= 0) {
        [self openDashboard];
        [self publishWithReset:NO full:NO timeChanged:NO];
    } else {
        [self openDashboard];
    }
}
- (void)menuToggle:(id)sender {
    (void)sender;
    [self toggleTracking];
    [self publishWithReset:NO full:NO timeChanged:NO];
}
- (void)menuEnable:(id)sender {
    (void)sender;
    [self openDashboard];
    [self enableTracking];
    [self publishWithReset:NO full:NO timeChanged:NO];
}
- (void)menuQuit:(id)sender { (void)sender; [NSApp terminate:nil]; }

- (void)onSuspend:(NSNotification *)n {
    (void)n;
    [self detachTap];
    [self flush];
    [self publishWithReset:NO full:NO timeChanged:NO];
}

- (void)onWake:(NSNotification *)n {
    (void)n;
    _hourStartSec = 0;
    _hourEndSec = 0;
    int32_t newHour = wall_hour_for_sec(time(NULL), &_hourStartSec, &_hourEndSec);
    if (newHour != _wallHour) {
        [self rolloverToHour:newHour];
    }
    [self recheck];
    _viewedBucketValid = NO;
    [self publishWithReset:NO full:YES timeChanged:YES];
}

- (void)onTimeChanged:(NSNotification *)n {
    (void)n;
    _hourStartSec = 0;
    _hourEndSec = 0;
    int32_t newHour = wall_hour_for_sec(time(NULL), &_hourStartSec, &_hourEndSec);
    if (newHour != _wallHour) {
        [self rolloverToHour:newHour];
    } else {
        [self flush];
    }
    _viewedBucketValid = NO;
    [self publishWithReset:NO full:YES timeChanged:YES];
}

- (void)onActive:(NSNotification *)n { (void)n; [self recheck]; }

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    (void)sender;
    if ([self flush]) return NSTerminateNow;
    // Do not discard a failed batch on an ordinary quit or during update.
    _problem = @"Couldn't save stats. Key Stats will stay open and retry. Please quit again after saving.";
    if (!_viewing) [self openDashboard];
    else if (_childClosing || _writeFd < 0) _reopenAfterExit = YES;
    else [self publishWithReset:NO full:NO timeChanged:NO];
    return NSTerminateCancel;
}

- (void)onWillTerminate:(NSNotification *)n {
    (void)n;
    [self detachTap];
    [self cancelSaveTimer];
    [self cancelRefreshTimer];
    [self cancelUpdateScheduler];
    [self flush];
    [self cancelSaveTimer];
    [self teardownPipeSources];
    [self closeDatabase];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    [self openDatabase];

    _activeIcon = make_menu_icon(true);
    _inactiveIcon = make_menu_icon(false);
    _statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    _menu = [[NSMenu alloc] init];
    _menu.delegate = self;
    _menu.autoenablesItems = NO;
    _statusItem.menu = _menu;
    [self updateStatusButton];

    NSNotificationCenter *ws = [NSWorkspace sharedWorkspace].notificationCenter;
    [ws addObserver:self selector:@selector(onSuspend:) name:NSWorkspaceWillSleepNotification object:nil];
    [ws addObserver:self selector:@selector(onSuspend:) name:NSWorkspaceSessionDidResignActiveNotification object:nil];
    [ws addObserver:self selector:@selector(onSuspend:) name:NSWorkspaceWillPowerOffNotification object:nil];
    [ws addObserver:self selector:@selector(onWake:) name:NSWorkspaceDidWakeNotification object:nil];
    [ws addObserver:self selector:@selector(onWake:) name:NSWorkspaceSessionDidBecomeActiveNotification object:nil];

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(onWillTerminate:) name:NSApplicationWillTerminateNotification object:nil];
    [nc addObserver:self selector:@selector(onActive:) name:NSApplicationDidBecomeActiveNotification object:nil];
    [nc addObserver:self selector:@selector(onTimeChanged:) name:NSSystemTimeZoneDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(onTimeChanged:) name:NSSystemClockDidChangeNotification object:nil];

    [self recheck];
    if (!_hasBackgroundArg) [self openDashboard];
    [self startUpdateScheduler];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1000LL * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        release_allocator_memory();
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3000LL * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        release_allocator_memory();
    });
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag {
    (void)sender;
    (void)flag;
    [self openDashboard];
    return NO;
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    (void)sender;
    return NO;
}

@end

#ifndef KEYSTATS_DAEMON_TESTING
int main(int argc, const char *argv[]) {
    @autoreleasepool {
        BOOL background = NO;
        for (int i = 1; i < argc; i++) {
            if (strcmp(argv[i], "--background") == 0) background = YES;
        }
        NSApplication *app = [NSApplication sharedApplication];
        MenuDaemon *daemon = [[MenuDaemon alloc] initWithBackground:background];
        app.delegate = daemon;
        [app run];
    }
    return 0;
}
#endif
