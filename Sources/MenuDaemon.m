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
static const uint32_t kSnapshotMagic = 0x3153534Bu; // "KSS1"
enum {
    kFlagListening     = 1u << 0,
    kFlagPaused        = 1u << 1,
    kFlagReset         = 1u << 2,
    kFlagFullLiveHours = 1u << 3,
    kFlagTimeChanged   = 1u << 4,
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
    int32_t hour;
    uint32_t active;
    uint32_t peak;
    uint32_t presses;
} PaceEntry;

typedef struct {
    int32_t hour;
    KeyCounts plain[128];
    uint64_t plainMask[2];
    KeyEntry *chords;
    uint32_t chordCount;
    uint32_t chordCap;
} HourBucket;

// Static lookup tables for zero-overhead event tap decoding.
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

// Growable byte buffer for zero-JSON binary framing.
typedef struct {
    uint8_t *data;
    size_t len;
    size_t cap;
} ByteBuf;

static bool buf_reserve(ByteBuf *b, size_t extra) {
    if (b->len + extra <= b->cap) return true;
    size_t next = b->cap ? b->cap * 2 : 512;
    while (next < b->len + extra) next *= 2;
    uint8_t *p = (uint8_t *)realloc(b->data, next);
    if (!p) return false;
    b->data = p;
    b->cap = next;
    return true;
}

static inline void buf_put(ByteBuf *b, const void *src, size_t n) {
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

    // Pending unflushed counts: active wallHour + overflow hours (held across hour boundary)
    HourBucket _pendingMain;
    HourBucket *_pendingExtra;
    uint32_t _pendingExtraCount;
    uint32_t _pendingExtraCap;

    // Rolling 60-second speed ring buffer
    uint32_t _speedRing[60];
    int64_t _speedAnchorSec;

    // Hourly pace tracking
    PaceEntry _currentPace;
    BOOL _hasCurrentPace;
    PaceEntry *_pendingPace;
    uint32_t _pendingPaceCount;
    uint32_t _pendingPaceCap;
    int64_t _lastMinute;
    uint32_t _minuteCount;

    // Live cache ONLY allocated while Dashboard is connected (zero SQLite reads during typing!)
    HourBucket *_viewedBucket;
    uint64_t _dirtyPlainMask[2];
    uint16_t *_dirtyChords;
    uint32_t _dirtyChordCount;
    uint32_t _dirtyChordCap;
    BOOL _needFullPublish;

    // SQLite writer + persistent prepared statements
    sqlite3 *_db;
    sqlite3_stmt *_saveSumStmt;
    sqlite3_stmt *_savePaceStmt;
    sqlite3_stmt *_readHourStmt;
    sqlite3_stmt *_readPaceStmt;

    // GCD timers (nil when idle -> 0 wakeups/sec)
    dispatch_source_t _saveTimer;
    dispatch_source_t _refreshTimer;

    // Child Dashboard process & anonymous pipes
    pid_t _childPid;
    int _writeFd;
    int _readFd;
    dispatch_source_t _readSource;
    dispatch_source_t _procSource;
    dispatch_queue_t _writeQueue;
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
    _lastMinute = -1;
    _hourStartSec = 0;
    _hourEndSec = 0;
    _wallHour = wall_hour_for_sec(time(NULL), &_hourStartSec, &_hourEndSec);
    bucket_init(&_pendingMain, _wallHour);
    _writeQueue = dispatch_queue_create("app.devved.keystats.ipc", DISPATCH_QUEUE_SERIAL);
    signal(SIGPIPE, SIG_IGN);

    Boolean exists = false;
    Boolean val = CFPreferencesGetAppBooleanValue(CFSTR("paused"), kCFPreferencesCurrentApplication, &exists);
    _paused = (exists && val) ? YES : NO;
    return self;
}

- (void)dealloc {
    [self detachTap];
    [self closeDatabase];
    bucket_free(&_pendingMain);
    for (uint32_t i = 0; i < _pendingExtraCount; i++) bucket_free(&_pendingExtra[i]);
    free(_pendingExtra);
    free(_pendingPace);
    [self freeViewedCache];
}

#pragma mark - SQLite

- (void)openDatabase {
    NSArray<NSString *> *dirs = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES);
    NSString *base = dirs.firstObject ?: [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support"];
    NSString *dir = [base stringByAppendingPathComponent:@"Key Stats"];
    mkdir(dir.fileSystemRepresentation, 0700);
    chmod(dir.fileSystemRepresentation, 0700);
    NSString *path = [dir stringByAppendingPathComponent:@"Stats.sqlite"];

    if (sqlite3_open_v2(path.fileSystemRepresentation, &_db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, NULL) != SQLITE_OK) {
        _problem = _db ? [NSString stringWithUTF8String:sqlite3_errmsg(_db)] : @"Could not open Stats.sqlite";
        [self closeDatabase];
        return;
    }
    sqlite3_busy_timeout(_db, 500);
    const char *setup =
        "PRAGMA cache_size=-32;"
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
        return;
    }
    sqlite3_prepare_v2(
        _db,
        "INSERT INTO sums VALUES(?,?,?,?,?,?) ON CONFLICT(h,k) DO UPDATE SET "
        "n=n+excluded.n, ms=ms+excluded.ms, releases=releases+excluded.releases, repeats=repeats+excluded.repeats",
        -1, &_saveSumStmt, NULL);
    sqlite3_prepare_v2(_db, "INSERT OR REPLACE INTO pace VALUES(?,?,?,?)", -1, &_savePaceStmt, NULL);
    sqlite3_prepare_v2(_db, "SELECT k, n, ms, releases, repeats FROM sums WHERE h=?", -1, &_readHourStmt, NULL);
    sqlite3_prepare_v2(_db, "SELECT active, peak, presses FROM pace WHERE h=?", -1, &_readPaceStmt, NULL);
    sqlite3_db_release_memory(_db);
}

- (void)closeDatabase {
    if (_saveSumStmt) { sqlite3_finalize(_saveSumStmt); _saveSumStmt = NULL; }
    if (_savePaceStmt) { sqlite3_finalize(_savePaceStmt); _savePaceStmt = NULL; }
    if (_readHourStmt) { sqlite3_finalize(_readHourStmt); _readHourStmt = NULL; }
    if (_readPaceStmt) { sqlite3_finalize(_readPaceStmt); _readPaceStmt = NULL; }
    if (_db) { sqlite3_close(_db); _db = NULL; }
}

- (void)readHour:(int32_t)hour intoBucket:(HourBucket *)dst {
    bucket_clear(dst, hour);
    if (!_db || !_readHourStmt) return;
    sqlite3_reset(_readHourStmt);
    sqlite3_bind_int64(_readHourStmt, 1, hour);
    while (sqlite3_step(_readHourStmt) == SQLITE_ROW) {
        int64_t k = sqlite3_column_int64(_readHourStmt, 0);
        if (k < 0 || k > 65535) continue;
        KeyCounts *c = bucket_get(dst, (uint16_t)k);
        if (!c) continue;
        c->presses = (uint32_t)sqlite3_column_int64(_readHourStmt, 1);
        c->ms = (uint64_t)sqlite3_column_int64(_readHourStmt, 2);
        c->releases = (uint32_t)sqlite3_column_int64(_readHourStmt, 3);
        c->repeats = (uint32_t)sqlite3_column_int64(_readHourStmt, 4);
    }
    sqlite3_reset(_readHourStmt);
    sqlite3_db_release_memory(_db);
}

- (PaceEntry)readPaceForHour:(int32_t)hour {
    PaceEntry p = { .hour = hour, .active = 0, .peak = 0, .presses = 0 };
    if (!_db || !_readPaceStmt) return p;
    sqlite3_reset(_readPaceStmt);
    sqlite3_bind_int64(_readPaceStmt, 1, hour);
    if (sqlite3_step(_readPaceStmt) == SQLITE_ROW) {
        p.active = (uint32_t)sqlite3_column_int64(_readPaceStmt, 0);
        p.peak = (uint32_t)sqlite3_column_int64(_readPaceStmt, 1);
        p.presses = (uint32_t)sqlite3_column_int64(_readPaceStmt, 2);
    }
    sqlite3_reset(_readPaceStmt);
    return p;
}

- (BOOL)saveBucket:(const HourBucket *)b {
    int64_t h64 = b->hour;
    for (int w = 0; w < 2; w++) {
        uint64_t mask = b->plainMask[w];
        while (mask) {
            int bit = __builtin_ctzll(mask);
            mask &= (mask - 1);
            int k = (w << 6) + bit;
            const KeyCounts *c = &b->plain[k];
            sqlite3_bind_int64(_saveSumStmt, 1, h64);
            sqlite3_bind_int64(_saveSumStmt, 2, k);
            sqlite3_bind_int64(_saveSumStmt, 3, c->presses);
            sqlite3_bind_int64(_saveSumStmt, 4, (sqlite3_int64)c->ms);
            sqlite3_bind_int64(_saveSumStmt, 5, c->releases);
            sqlite3_bind_int64(_saveSumStmt, 6, c->repeats);
            if (sqlite3_step(_saveSumStmt) != SQLITE_DONE) return NO;
            sqlite3_reset(_saveSumStmt);
        }
    }
    for (uint32_t i = 0; i < b->chordCount; i++) {
        const KeyEntry *e = &b->chords[i];
        sqlite3_bind_int64(_saveSumStmt, 1, h64);
        sqlite3_bind_int64(_saveSumStmt, 2, e->key);
        sqlite3_bind_int64(_saveSumStmt, 3, e->counts.presses);
        sqlite3_bind_int64(_saveSumStmt, 4, (sqlite3_int64)e->counts.ms);
        sqlite3_bind_int64(_saveSumStmt, 5, e->counts.releases);
        sqlite3_bind_int64(_saveSumStmt, 6, e->counts.repeats);
        if (sqlite3_step(_saveSumStmt) != SQLITE_DONE) return NO;
        sqlite3_reset(_saveSumStmt);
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

- (void)cancelRefreshTimer {
    if (_refreshTimer) {
        dispatch_source_cancel(_refreshTimer);
        _refreshTimer = nil;
    }
}

- (void)flush {
    [self cancelSaveTimer];
    if (!_db || ![self hasPendingData]) return;

    if (sqlite3_exec(_db, "BEGIN IMMEDIATE", NULL, NULL, NULL) != SQLITE_OK) {
        _problem = [NSString stringWithFormat:@"Couldn't save stats. %s", sqlite3_errmsg(_db)];
        return;
    }
    BOOL ok = YES;
    for (uint32_t i = 0; ok && i < _pendingPaceCount; i++) {
        const PaceEntry *p = &_pendingPace[i];
        sqlite3_bind_int64(_savePaceStmt, 1, p->hour);
        sqlite3_bind_int64(_savePaceStmt, 2, p->active);
        sqlite3_bind_int64(_savePaceStmt, 3, p->peak);
        sqlite3_bind_int64(_savePaceStmt, 4, p->presses);
        ok = (sqlite3_step(_savePaceStmt) == SQLITE_DONE);
        sqlite3_reset(_savePaceStmt);
    }
    if (ok && _hasCurrentPace) {
        sqlite3_bind_int64(_savePaceStmt, 1, _currentPace.hour);
        sqlite3_bind_int64(_savePaceStmt, 2, _currentPace.active);
        sqlite3_bind_int64(_savePaceStmt, 3, _currentPace.peak);
        sqlite3_bind_int64(_savePaceStmt, 4, _currentPace.presses);
        ok = (sqlite3_step(_savePaceStmt) == SQLITE_DONE);
        sqlite3_reset(_savePaceStmt);
    }
    if (ok && !bucket_is_empty(&_pendingMain)) {
        ok = [self saveBucket:&_pendingMain];
    }
    for (uint32_t i = 0; ok && i < _pendingExtraCount; i++) {
        if (!bucket_is_empty(&_pendingExtra[i])) {
            ok = [self saveBucket:&_pendingExtra[i]];
        }
    }
    if (ok && sqlite3_exec(_db, "COMMIT", NULL, NULL, NULL) == SQLITE_OK) {
        bucket_clear(&_pendingMain, _wallHour);
        for (uint32_t i = 0; i < _pendingExtraCount; i++) bucket_free(&_pendingExtra[i]);
        _pendingExtraCount = 0;
        _pendingPaceCount = 0;
        if (_hasCurrentPace && _currentPace.hour != _wallHour) _hasCurrentPace = NO;
    } else {
        _problem = [NSString stringWithFormat:@"Couldn't save stats. %s", sqlite3_errmsg(_db)];
        sqlite3_exec(_db, "ROLLBACK", NULL, NULL, NULL);
    }
    sqlite3_reset(_saveSumStmt);
    sqlite3_reset(_savePaceStmt);
    sqlite3_db_release_memory(_db);
}

#pragma mark - Viewed Cache (only while Dashboard is open)

- (void)freeViewedCache {
    if (_viewedBucket) {
        bucket_free(_viewedBucket);
        free(_viewedBucket);
        _viewedBucket = NULL;
    }
    free(_dirtyChords);
    _dirtyChords = NULL;
    _dirtyChordCount = 0;
    _dirtyChordCap = 0;
    _dirtyPlainMask[0] = 0;
    _dirtyPlainMask[1] = 0;
}

- (void)seedViewedCacheForHour:(int32_t)hour {
    if (!_viewedBucket) {
        _viewedBucket = (HourBucket *)calloc(1, sizeof(HourBucket));
        bucket_init(_viewedBucket, hour);
    }
    [self readHour:hour intoBucket:_viewedBucket];
    // Overlay any unflushed pending counts for this hour.
    if (_pendingMain.hour == hour && !bucket_is_empty(&_pendingMain)) {
        for (int w = 0; w < 2; w++) {
            uint64_t mask = _pendingMain.plainMask[w];
            while (mask) {
                int bit = __builtin_ctzll(mask);
                mask &= (mask - 1);
                int k = (w << 6) + bit;
                counts_add(bucket_get_plain(_viewedBucket, (uint16_t)k), &_pendingMain.plain[k]);
            }
        }
        for (uint32_t i = 0; i < _pendingMain.chordCount; i++) {
            KeyCounts *dst = bucket_get_chord(_viewedBucket, _pendingMain.chords[i].key);
            if (dst) counts_add(dst, &_pendingMain.chords[i].counts);
        }
    }
    for (uint32_t e = 0; e < _pendingExtraCount; e++) {
        HourBucket *eb = &_pendingExtra[e];
        if (eb->hour != hour || bucket_is_empty(eb)) continue;
        for (int w = 0; w < 2; w++) {
            uint64_t mask = eb->plainMask[w];
            while (mask) {
                int bit = __builtin_ctzll(mask);
                mask &= (mask - 1);
                int k = (w << 6) + bit;
                counts_add(bucket_get_plain(_viewedBucket, (uint16_t)k), &eb->plain[k]);
            }
        }
        for (uint32_t i = 0; i < eb->chordCount; i++) {
            KeyCounts *dst = bucket_get_chord(_viewedBucket, eb->chords[i].key);
            if (dst) counts_add(dst, &eb->chords[i].counts);
        }
    }
    _dirtyPlainMask[0] = 0;
    _dirtyPlainMask[1] = 0;
    _dirtyChordCount = 0;
    _needFullPublish = YES;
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
        if (!next) return;
        _dirtyChords = next;
        _dirtyChordCap = nextCap;
    }
    _dirtyChords[_dirtyChordCount++] = k;
}

#pragma mark - Counter & Pace Hot Path

- (HourBucket *)pendingBucketForHour:(int32_t)hour {
    if (_pendingMain.hour == hour) return &_pendingMain;
    if (bucket_is_empty(&_pendingMain)) {
        _pendingMain.hour = hour;
        return &_pendingMain;
    }
    for (uint32_t i = 0; i < _pendingExtraCount; i++) {
        if (_pendingExtra[i].hour == hour) return &_pendingExtra[i];
    }
    if (_pendingExtraCount == _pendingExtraCap) {
        uint32_t nextCap = _pendingExtraCap ? _pendingExtraCap * 2 : 4;
        HourBucket *next = (HourBucket *)realloc(_pendingExtra, nextCap * sizeof(HourBucket));
        if (!next) return &_pendingMain;
        _pendingExtra = next;
        _pendingExtraCap = nextCap;
    }
    HourBucket *b = &_pendingExtra[_pendingExtraCount++];
    bucket_init(b, hour);
    return b;
}

- (void)recordPressAtHour:(int32_t)hour key:(uint16_t)key {
    HourBucket *b = [self pendingBucketForHour:hour];
    KeyCounts *c = bucket_get(b, key);
    if (c) c->presses += 1;
    if (_viewing && _viewedBucket) {
        if (hour == _viewedBucket->hour) {
            KeyCounts *vc = bucket_get(_viewedBucket, key);
            if (vc) vc->presses += 1;
            [self markViewedDirtyKey:key];
        } else {
            _needFullPublish = YES;
        }
    }
}

- (void)recordRepeatAtHour:(int32_t)hour key:(uint16_t)key {
    HourBucket *b = [self pendingBucketForHour:hour];
    KeyCounts *c = bucket_get(b, key);
    if (c) c->repeats += 1;
    if (_viewing && _viewedBucket) {
        if (hour == _viewedBucket->hour) {
            KeyCounts *vc = bucket_get(_viewedBucket, key);
            if (vc) vc->repeats += 1;
            [self markViewedDirtyKey:key];
        } else {
            _needFullPublish = YES;
        }
    }
}

- (void)recordReleaseAtHour:(int32_t)hour key:(uint16_t)key ms:(uint64_t)ms {
    HourBucket *b = [self pendingBucketForHour:hour];
    KeyCounts *c = bucket_get(b, key);
    if (c) {
        c->ms += ms;
        c->releases += 1;
    }
    if (_viewing && _viewedBucket) {
        if (hour == _viewedBucket->hour) {
            KeyCounts *vc = bucket_get(_viewedBucket, key);
            if (vc) {
                vc->ms += ms;
                vc->releases += 1;
            }
            [self markViewedDirtyKey:key];
        } else {
            _needFullPublish = YES;
        }
    }
}

- (void)countPaceAtSecond:(int64_t)sec {
    if (sec != _speedAnchorSec) {
        int64_t diff = sec - _speedAnchorSec;
        if (diff >= 60 || diff < 0) {
            memset(_speedRing, 0, sizeof(_speedRing));
        } else {
            for (int64_t s = _speedAnchorSec + 1; s <= sec; s++) {
                _speedRing[s % 60] = 0;
            }
        }
        _speedAnchorSec = sec;
    }
    _speedRing[sec % 60] += 1;

    if (!_hasCurrentPace || _currentPace.hour != _wallHour) {
        if (_hasCurrentPace && _currentPace.hour != _wallHour) {
            if (_pendingPaceCount == _pendingPaceCap) {
                uint32_t nextCap = _pendingPaceCap ? _pendingPaceCap * 2 : 4;
                PaceEntry *next = (PaceEntry *)realloc(_pendingPace, nextCap * sizeof(PaceEntry));
                if (next) {
                    _pendingPace = next;
                    _pendingPaceCap = nextCap;
                }
            }
            if (_pendingPaceCount < _pendingPaceCap) {
                _pendingPace[_pendingPaceCount++] = _currentPace;
            }
        }
        _currentPace = [self readPaceForHour:_wallHour];
        _hasCurrentPace = YES;
        _lastMinute = -1;
        _minuteCount = 0;
    }
    int64_t curMinute = sec / 60;
    if (curMinute != _lastMinute) {
        _lastMinute = curMinute;
        _minuteCount = 0;
        if (_currentPace.active < 60) _currentPace.active += 1;
    }
    _minuteCount += 1;
    if (_minuteCount > _currentPace.peak) _currentPace.peak = _minuteCount;
    _currentPace.presses += 1;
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
    if (nowSec >= _hourEndSec || nowSec < _hourStartSec) {
        int32_t newHour = wall_hour_for_sec((time_t)nowSec, &_hourStartSec, &_hourEndSec);
        if (newHour != _wallHour) {
            [self flush];
            _wallHour = newHour;
            bucket_clear(&_pendingMain, _wallHour);
            if (_viewing) {
                [self seedViewedCacheForHour:_wallHour];
                [self publishWithReset:NO full:YES timeChanged:YES];
            }
        }
    }

    uint64_t tick = CGEventGetTimestamp(event);
    uint64_t bit = 1ULL << (key & 63);
    int word = key >> 6;

    if (repeating) {
        if (_heldMask[word] & bit) {
            [self recordRepeatAtHour:_heldHour[key] key:key];
        }
    } else if (down) {
        if (key != 57) {
            _heldMask[word] |= bit;
            _heldHour[key] = _wallHour;
            _heldTick[key] = tick;
        }
        [self recordPressAtHour:_wallHour key:key];
        if ((mask & 11) != 0 && gModBit[key] == 0 && key != 57 && key != 63) {
            [self recordPressAtHour:_wallHour key:(uint16_t)(key | ((mask & 15) << 7))];
        }
        [self countPaceAtSecond:nowSec];
    } else if (_heldMask[word] & bit) {
        _heldMask[word] &= ~bit;
        if (tick >= _heldTick[key]) {
            uint64_t ms = (tick - _heldTick[key] + 500000ULL) / 1000000ULL;
            if (ms <= 3600000ULL) {
                [self recordReleaseAtHour:_heldHour[key] key:key ms:ms];
            }
        }
    }

    if (!_saveTimer && [self hasPendingData]) {
        __weak typeof(self) weakSelf = self;
        _saveTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_timer(
            _saveTimer, dispatch_time(DISPATCH_TIME_NOW, 10LL * NSEC_PER_SEC), DISPATCH_TIME_FOREVER, 1LL * NSEC_PER_SEC);
        dispatch_source_set_event_handler(_saveTimer, ^{
            [weakSelf flush];
        });
        dispatch_resume(_saveTimer);
    }

    if (_viewing && !_refreshTimer) {
        __weak typeof(self) weakSelf = self;
        _refreshTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_timer(
            _refreshTimer, dispatch_time(DISPATCH_TIME_NOW, 250LL * NSEC_PER_MSEC), DISPATCH_TIME_FOREVER,
            20LL * NSEC_PER_MSEC);
        dispatch_source_set_event_handler(_refreshTimer, ^{
            MenuDaemon *s = weakSelf;
            if (!s) return;
            [s cancelRefreshTimer];
            [s publishWithReset:NO full:NO timeChanged:NO];
        });
        dispatch_resume(_refreshTimer);
    }
}

#pragma mark - Binary Snapshot IPC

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

- (void)publishWithReset:(BOOL)reset full:(BOOL)forceFull timeChanged:(BOOL)timeChanged {
    if (_writeFd < 0) return;

    BOOL sendFull = forceFull || _needFullPublish || reset;
    if (sendFull && _viewing && (!_viewedBucket || _viewedBucket->hour != _wallHour)) {
        [self seedViewedCacheForHour:_wallHour];
    }

    // If there are unflushed pending hours other than _wallHour and we're sending a full update,
    // flush first so the DB has all past hours and only _wallHour needs to travel over IPC.
    if (sendFull && _pendingExtraCount > 0) {
        [self flush];
    }

    ByteBuf buf = {0};
    buf_u32(&buf, kSnapshotMagic);
    buf_u32(&buf, 0); // payload length placeholder

    uint8_t flags = 0;
    if (_listening)   flags |= kFlagListening;
    if (_paused)      flags |= kFlagPaused;
    if (reset)        flags |= kFlagReset;
    if (sendFull)     flags |= kFlagFullLiveHours;
    if (timeChanged)  flags |= kFlagTimeChanged;
    buf_u8(&buf, flags);

    // Compact 60s speed window (only non-zero recent seconds).
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    int64_t nowSec = (int64_t)ts.tv_sec;
    uint8_t speedOffsets[60];
    uint32_t speedVals[60];
    uint8_t speedCount = 0;
    if (_speedAnchorSec > 0 && nowSec - _speedAnchorSec < 60) {
        for (int off = 0; off < 60; off++) {
            int64_t s = _speedAnchorSec - off;
            if (s <= nowSec - 60 || s > nowSec) continue;
            uint32_t v = _speedRing[s % 60];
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

    // Pace entries.
    uint16_t paceCount = (uint16_t)(_pendingPaceCount + (_hasCurrentPace ? 1 : 0));
    buf_u16(&buf, paceCount);
    for (uint32_t i = 0; i < _pendingPaceCount; i++) {
        const PaceEntry *p = &_pendingPace[i];
        buf_i32(&buf, p->hour);
        buf_u16(&buf, (uint16_t)p->active);
        buf_u32(&buf, p->peak);
        buf_u32(&buf, p->presses);
    }
    if (_hasCurrentPace) {
        buf_i32(&buf, _currentPace.hour);
        buf_u16(&buf, (uint16_t)_currentPace.active);
        buf_u32(&buf, _currentPace.peak);
        buf_u32(&buf, _currentPace.presses);
    }

    // Live hours payload: full bucket or ONLY dirty keys since last snapshot!
    if (sendFull) {
        if (_viewedBucket && !bucket_is_empty(_viewedBucket)) {
            buf_u16(&buf, 1);
            [self appendBucketFull:_viewedBucket toBuf:&buf];
        } else {
            buf_u16(&buf, 0);
        }
        _needFullPublish = NO;
        _dirtyPlainMask[0] = 0;
        _dirtyPlainMask[1] = 0;
        _dirtyChordCount = 0;
    } else if (_viewedBucket && (_dirtyPlainMask[0] || _dirtyPlainMask[1] || _dirtyChordCount > 0)) {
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
        }
        _dirtyPlainMask[0] = 0;
        _dirtyPlainMask[1] = 0;
        _dirtyChordCount = 0;
    } else {
        buf_u16(&buf, 0);
    }

    // Optional error message.
    if (_problem.length > 0) {
        const char *utf8 = _problem.UTF8String;
        size_t slen = utf8 ? strlen(utf8) : 0;
        if (slen > 65535) slen = 65535;
        buf_u16(&buf, (uint16_t)slen);
        if (slen > 0) buf_put(&buf, utf8, slen);
        _problem = nil;
    } else {
        buf_u16(&buf, 0);
    }

    if (buf.data && buf.len >= 8) {
        uint32_t payloadLen = (uint32_t)(buf.len - 8);
        memcpy(buf.data + 4, &payloadLen, 4);
        int fd = _writeFd;
        uint8_t *bytes = buf.data;
        size_t total = buf.len;
        dispatch_async(_writeQueue, ^{
            size_t sent = 0;
            while (sent < total) {
                ssize_t n = write(fd, bytes + sent, total - sent);
                if (n > 0) {
                    sent += (size_t)n;
                } else if (n < 0 && errno == EINTR) {
                    continue;
                } else {
                    break;
                }
            }
            free(bytes);
        });
    } else {
        free(buf.data);
    }
}

#pragma mark - Tracking & Permissions

- (NSString *)statusText {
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
    CFRunLoopAddSource(CFRunLoopGetMain(), _tapSource, kCFRunLoopCommonModes);
    CGEventTapEnable(port, true);
    _listening = YES;
    [self updateStatusButton];
}

- (void)enableTracking {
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
    CFPreferencesSetAppValue(CFSTR("paused"), _paused ? kCFBooleanTrue : kCFBooleanFalse, kCFPreferencesCurrentApplication);
    CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication);
    if (_paused) {
        [self detachTap];
        [self flush];
    } else {
        [self recheck];
    }
    [self updateStatusButton];
}

- (void)clearStats {
    if (!_db) return;
    [self cancelSaveTimer];
    if (sqlite3_exec(_db, "BEGIN IMMEDIATE; DELETE FROM sums; DELETE FROM runs; DELETE FROM pace; COMMIT;", NULL, NULL, NULL) != SQLITE_OK) {
        _problem = [NSString stringWithUTF8String:sqlite3_errmsg(_db)];
        sqlite3_exec(_db, "ROLLBACK", NULL, NULL, NULL);
        return;
    }
    sqlite3_db_release_memory(_db);
    bucket_clear(&_pendingMain, _wallHour);
    for (uint32_t i = 0; i < _pendingExtraCount; i++) bucket_free(&_pendingExtra[i]);
    _pendingExtraCount = 0;
    _pendingPaceCount = 0;
    _hasCurrentPace = NO;
    memset(_speedRing, 0, sizeof(_speedRing));
    _speedAnchorSec = 0;
    _heldMask[0] = 0;
    _heldMask[1] = 0;
    _lastMinute = -1;
    _minuteCount = 0;
    if (_viewedBucket) bucket_clear(_viewedBucket, _wallHour);
    _dirtyPlainMask[0] = 0;
    _dirtyPlainMask[1] = 0;
    _dirtyChordCount = 0;
    _needFullPublish = YES;
}

#pragma mark - Dashboard Helper Lifecycle

- (void)cleanupChild {
    if (_readSource) {
        dispatch_source_cancel(_readSource);
        _readSource = nil;
    }
    if (_procSource) {
        dispatch_source_cancel(_procSource);
        _procSource = nil;
    }
    if (_writeFd >= 0) {
        int fd = _writeFd;
        _writeFd = -1;
        dispatch_async(_writeQueue, ^{ close(fd); });
    }
    if (_readFd >= 0) {
        close(_readFd);
        _readFd = -1;
    }
    _childPid = -1;
    _viewing = NO;
    [self cancelRefreshTimer];
    [self freeViewedCache];
    [self flush];
    release_allocator_memory();
}

- (void)handleCommandByte:(uint8_t)cmd {
    switch (cmd) {
        case 'T':
            [self toggleTracking];
            [self publishWithReset:NO full:NO timeChanged:NO];
            break;
        case 'C':
            [self clearStats];
            [self publishWithReset:YES full:YES timeChanged:NO];
            break;
        case 'E':
            [self enableTracking];
            [self publishWithReset:NO full:NO timeChanged:NO];
            break;
        case 'K':
            [self recheck];
            [self publishWithReset:NO full:YES timeChanged:NO];
            break;
        case 'Q':
            [NSApp terminate:nil];
            break;
        default:
            break;
    }
}

- (void)openDashboard {
    if (_childPid > 0) {
        NSRunningApplication *running = [NSRunningApplication runningApplicationWithProcessIdentifier:_childPid];
        if (running && !running.terminated) {
            [running activateWithOptions:NSApplicationActivateAllWindows];
            return;
        }
        [self cleanupChild];
    }

    NSString *helperPath = [[NSBundle mainBundle].bundleURL
        URLByAppendingPathComponent:@"Contents/Helpers/Key Stats Dashboard.app/Contents/MacOS/KeyStatsDashboard"].path;
    const char *execPath = helperPath.fileSystemRepresentation;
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
    fcntl(statePipe[1], F_SETFD, FD_CLOEXEC);
    fcntl(cmdPipe[0], F_SETFD, FD_CLOEXEC);
    fcntl(cmdPipe[0], F_SETFL, O_NONBLOCK);

    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_adddup2(&actions, statePipe[0], STDIN_FILENO);
    posix_spawn_file_actions_adddup2(&actions, cmdPipe[1], STDOUT_FILENO);
    posix_spawn_file_actions_addclose(&actions, statePipe[0]);
    posix_spawn_file_actions_addclose(&actions, statePipe[1]);
    posix_spawn_file_actions_addclose(&actions, cmdPipe[0]);
    posix_spawn_file_actions_addclose(&actions, cmdPipe[1]);

    char *argv[] = { (char *)execPath, (char *)"--dashboard", NULL };
    pid_t pid = -1;
    int rc = posix_spawn(&pid, execPath, &actions, NULL, argv, environ);
    posix_spawn_file_actions_destroy(&actions);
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

    __weak typeof(self) weakSelf = self;
    _readSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)_readFd, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(_readSource, ^{
        MenuDaemon *s = weakSelf;
        if (!s || s->_readFd < 0) return;
        uint8_t buf[64];
        ssize_t n = read(s->_readFd, buf, sizeof(buf));
        if (n <= 0) {
            if (n == 0 || (errno != EAGAIN && errno != EINTR)) {
                if (s->_readSource) {
                    dispatch_source_cancel(s->_readSource);
                    s->_readSource = nil;
                }
            }
            return;
        }
        for (ssize_t i = 0; i < n; i++) {
            [s handleCommandByte:buf[i]];
        }
    });
    dispatch_resume(_readSource);

    _procSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, (uintptr_t)pid, DISPATCH_PROC_EXIT, dispatch_get_main_queue());
    dispatch_source_set_event_handler(_procSource, ^{
        MenuDaemon *s = weakSelf;
        if (!s || s->_childPid != pid) return;
        int status = 0;
        waitpid(pid, &status, WNOHANG);
        [s cleanupChild];
    });
    dispatch_resume(_procSource);

    [self recheck];
    [self seedViewedCacheForHour:_wallHour];
    [self publishWithReset:NO full:YES timeChanged:NO];
}

#pragma mark - AppKit Menu & Notifications

- (void)menuNeedsUpdate:(NSMenu *)menu {
    [menu removeAllItems];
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
    NSMenuItem *quit = [[NSMenuItem alloc] initWithTitle:@"Quit Key Stats"
                                                  action:@selector(menuQuit:)
                                           keyEquivalent:@"q"];
    quit.target = self;
    [menu addItem:quit];
}

- (void)menuOpen:(id)sender { (void)sender; [self openDashboard]; }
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
    _wallHour = wall_hour_for_sec(time(NULL), &_hourStartSec, &_hourEndSec);
    [self recheck];
    if (_viewing) [self seedViewedCacheForHour:_wallHour];
    [self publishWithReset:NO full:YES timeChanged:YES];
}

- (void)onTimeChanged:(NSNotification *)n {
    (void)n;
    [self flush];
    _hourStartSec = 0;
    _hourEndSec = 0;
    _wallHour = wall_hour_for_sec(time(NULL), &_hourStartSec, &_hourEndSec);
    if (_viewing) [self seedViewedCacheForHour:_wallHour];
    [self publishWithReset:NO full:YES timeChanged:YES];
}

- (void)onActive:(NSNotification *)n { (void)n; [self recheck]; }

- (void)onWillTerminate:(NSNotification *)n {
    (void)n;
    [self detachTap];
    [self flush];
    if (_readSource) {
        dispatch_source_cancel(_readSource);
        _readSource = nil;
    }
    if (_procSource) {
        dispatch_source_cancel(_procSource);
        _procSource = nil;
    }
    if (_writeFd >= 0) {
        int fd = _writeFd;
        _writeFd = -1;
        dispatch_sync(_writeQueue, ^{ close(fd); });
    }
    if (_readFd >= 0) {
        close(_readFd);
        _readFd = -1;
    }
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

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1000LL * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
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
