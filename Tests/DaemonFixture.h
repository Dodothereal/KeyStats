// Compile the frozen 1.1.1 compatibility fixture in this translation unit. These binaries
// cannot attach a global event tap, change user preferences, or run the app.
#define KEYSTATS_DAEMON_TESTING 1
#import "Legacy/MenuDaemon.m"
#import <assert.h>

@implementation MenuDaemon (Fixture)
- (void)useTime:(int64_t)sec viewing:(BOOL)viewing {
    _wallHour = wall_hour_for_sec(sec, &_hourStartSec, &_hourEndSec);
    assert(![self hasPendingData]);
    bucket_clear(&_pendingMain, _wallHour);
    _listening = YES;
    _viewing = viewing;
    if (viewing) [self seedViewedCacheForHour:_wallHour];
}
- (NSData *)frameAt:(int64_t)sec full:(BOOL)full {
    ByteBuf buf = {0};
    [self encodeFrameWithReset:NO full:full timeChanged:NO nowSec:sec outBuf:&buf];
    assert(!buf.oom && buf.data && buf.len >= 24);
    return [NSData dataWithBytesNoCopy:buf.data length:buf.len freeWhenDone:YES];
}
- (void)attachWriter:(int)fd {
    assert(_writeFd == -1 && fcntl(fd, F_SETFL, O_NONBLOCK) == 0);
    _writeFd = fd;
}
- (int32_t)hour { return _wallHour; }
- (BOOL)scheduled { return _saveTimer != nil; }
- (BOOL)validCache { return _viewedBucketValid; }
- (BOOL)inFlight { return _outBuf != NULL; }
- (BOOL)coalesced { return _hasPendingPub; }
- (BOOL)dashboardIdle {
    return _childPid == -1 && !_viewing && !_refreshTimer && !_viewedBucketValid &&
        !_viewedBucket && !_dirtyChords && _readFd == -1 && _writeFd == -1 &&
        !_readSource && !_writeSource && !_outBuf && !_hasPendingPub;
}
- (pid_t)child { return _childPid; }
- (BOOL)closing { return _childClosing; }
- (sqlite3 *)database { return _db; }
- (void)markPendingOpenUpdates:(BOOL)open statusChanged:(BOOL)changed {
    _pendingOpenUpdates = open;
    _pendingUpdateStatusChanged = changed;
}
@end
