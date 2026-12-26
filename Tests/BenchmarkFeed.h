// Included only in disposable benchmark builds of both revisions. The assembled
// apps have no event tap. Pass synthetic event objects directly to the regular
// receiver, never to the OS. One new pair every 125 ms, 49 ms between timestamps.
#import <AppKit/AppKit.h>
#import <dispatch/dispatch.h>
#import <unistd.h>

static inline void startBenchmarkFeed(void (^ _Nonnull receive)(CGEventType, CGEventRef _Nonnull),
                                      void (^ _Nonnull flush)(void)) {
    static dispatch_source_t commands;
    static dispatch_source_t timer;
    static int index, releases;
    const int count = atoi(getenv("KS_FIXTURE_COUNT"));
    commands = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, STDIN_FILENO, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(commands, ^{
        char command;
        if (read(STDIN_FILENO, &command, 1) != 1 || command == 'Q') {
            [NSApp terminate:nil];
        } else if (command == 'F') {
            flush();
            (void)write(STDOUT_FILENO, "F", 1);
        } else if (command == 'A' && !timer) {
            timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
            dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 125 * NSEC_PER_MSEC, NSEC_PER_MSEC);
            dispatch_source_set_event_handler(timer, ^{
                // Exercise both ordinary keys and shortcuts without using text.
                CGKeyCode code = (CGKeyCode)((index * 17 + 3) % 48);
                CGEventRef event = CGEventCreateKeyboardEvent(NULL, code, true);
                CGEventSetFlags(event, index % 16 == 0 ? kCGEventFlagMaskCommand : 0);
                uint64_t stamp = NSEC_PER_SEC + index * 125ULL * NSEC_PER_MSEC;
                CGEventSetTimestamp(event, stamp);
                receive(kCGEventKeyDown, event);
                // A report may be published between down and up. Keep the
                // timestamps deterministic as well as scheduling the release
                // separately so both apps pay for both event-loop wakeups.
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 49 * NSEC_PER_MSEC),
                               dispatch_get_main_queue(), ^{
                    CGEventSetType(event, kCGEventKeyUp);
                    CGEventSetTimestamp(event, stamp + 49 * NSEC_PER_MSEC);
                    receive(kCGEventKeyUp, event);
                    CFRelease(event);
                    if (++releases == count) (void)write(STDOUT_FILENO, "D", 1);
                });
                if (++index == count) {
                    dispatch_source_cancel(timer);
                    timer = nil;
                }
            });
            dispatch_resume(timer);
        }
    });
    dispatch_resume(commands);
    (void)write(STDOUT_FILENO, "R", 1);
}
