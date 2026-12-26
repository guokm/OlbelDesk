// The notice shown on this computer's screens while privacy mode is on, and a screen capture that
// leaves it out, so that only people in front of the screen see it. CGDisplayStream, the usual
// capture, records every window whatever its sharingType; ScreenCaptureKit honours it.
// Built with ARC, unlike macos.mm.
#import <Cocoa/Cocoa.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <IOSurface/IOSurface.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#include <atomic>

#pragma mark - Notice

static void OnMain(void (^block)(void)) {
    if ([NSThread isMainThread]) {
        block();
    } else {
        dispatch_sync(dispatch_get_main_queue(), block);
    }
}

@interface OlbelNoticeView : NSView
@property(nonatomic, copy) NSString *text;
@end

@implementation OlbelNoticeView
- (BOOL)isFlipped {
    return YES;
}

// The olbel mark, same geometry as res/brand/gen_icons.py.
- (void)drawMarkAt:(NSPoint)c size:(CGFloat)size {
    CGFloat k = size / 400;
    NSBezierPath *p = [NSBezierPath bezierPath];
    p.lineWidth = 26 * k;
    p.lineCapStyle = NSLineCapStyleRound;
    for (NSNumber *x in @[ @146, @366 ]) {
        NSPoint eye = NSMakePoint(c.x + (x.doubleValue - 256) * k, c.y + (181 - 245) * k);
        [p moveToPoint:NSMakePoint(eye.x + 58 * k, eye.y)];
        [p appendBezierPathWithArcWithCenter:eye radius:58 * k startAngle:0 endAngle:360];
    }
    [p moveToPoint:NSMakePoint(c.x - 168 * k, c.y - 64 * k)];
    [p lineToPoint:NSMakePoint(c.x - 168 * k, c.y + 6 * k)];
    [p moveToPoint:NSMakePoint(c.x + 168 * k, c.y - 64 * k)];
    [p lineToPoint:NSMakePoint(c.x + 168 * k, c.y - 24 * k)];
    [p appendBezierPathWithArcWithCenter:NSMakePoint(c.x, c.y - 24 * k) radius:168 * k startAngle:0 endAngle:150];
    [[NSColor colorWithSRGBRed:0.910 green:0.714 blue:0.353 alpha:1] setStroke];
    [p stroke];
}

- (void)drawRect:(NSRect)dirtyRect {
    NSRect b = self.bounds;
    [[NSColor colorWithSRGBRed:0.043 green:0.051 blue:0.071 alpha:1] setFill];
    NSRectFill(b);
    CGFloat unit = MIN(NSWidth(b), NSHeight(b));
    CGFloat font = MAX(18, unit * 0.040);
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.alignment = NSTextAlignmentCenter;
    style.lineHeightMultiple = 1.35;
    NSDictionary *attrs = @{
        NSFontAttributeName : [NSFont systemFontOfSize:font weight:NSFontWeightMedium],
        NSForegroundColorAttributeName : [NSColor colorWithSRGBRed:0.929 green:0.937 blue:0.961 alpha:1],
        NSParagraphStyleAttributeName : style,
    };
    CGFloat width = NSWidth(b) * 0.76, mark = unit * 0.13, gap = unit * 0.06;
    NSStringDrawingOptions options = NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine;
    CGFloat height = ceil([self.text boundingRectWithSize:NSMakeSize(width, NSHeight(b) * 0.6)
                                                  options:options
                                               attributes:attrs].size.height);
    CGFloat top = (NSHeight(b) - mark - gap - height) / 2;
    [self drawMarkAt:NSMakePoint(NSMidX(b), top + mark / 2) size:mark];
    [self.text drawWithRect:NSMakeRect((NSWidth(b) - width) / 2, top + mark + gap, width, height)
                    options:options
                 attributes:attrs];
}
@end

static NSMutableArray<NSWindow *> *g_noticeWindows = nil;
static NSString *g_noticeText = nil;
static id g_noticeObserver = nil;

static void CloseNoticeWindows() {
    for (NSWindow *w in g_noticeWindows) {
        [w orderOut:nil];
    }
    g_noticeWindows = nil;
}

static void OpenNoticeWindows() {
    CloseNoticeWindows();
    g_noticeWindows = [NSMutableArray new];
    for (NSScreen *screen in NSScreen.screens) {
        NSWindow *w = [[NSWindow alloc] initWithContentRect:screen.frame
                                                  styleMask:NSWindowStyleMaskBorderless
                                                    backing:NSBackingStoreBuffered
                                                      defer:NO];
        w.releasedWhenClosed = NO;
        w.sharingType = NSWindowSharingNone;
        // Remote clicks go through to the windows below.
        w.ignoresMouseEvents = YES;
        w.level = CGShieldingWindowLevel() + 1;
        w.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorStationary |
                               NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorIgnoresCycle;
        w.animationBehavior = NSWindowAnimationBehaviorNone;
        w.hidesOnDeactivate = NO;
        w.canHide = NO;
        OlbelNoticeView *view = [[OlbelNoticeView alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(screen.frame), NSHeight(screen.frame))];
        view.text = g_noticeText;
        w.contentView = view;
        [w setFrame:screen.frame display:YES];
        [w orderFrontRegardless];
        [g_noticeWindows addObject:w];
    }
}

extern "C" bool MacShowNotice(const char *text) {
    NSString *s = text ? [NSString stringWithUTF8String:text] : nil;
    if (s.length == 0) {
        return false;
    }
    __block bool shown = false;
    OnMain(^{
        g_noticeText = s;
        OpenNoticeWindows();
        shown = g_noticeWindows.count > 0;
        if (!g_noticeObserver) {
            g_noticeObserver = [NSNotificationCenter.defaultCenter
                addObserverForName:NSApplicationDidChangeScreenParametersNotification
                            object:nil
                             queue:NSOperationQueue.mainQueue
                        usingBlock:^(NSNotification *) {
                            if (g_noticeWindows) {
                                OpenNoticeWindows();
                            }
                        }];
        }
    });
    return shown;
}

extern "C" void MacHideNotice() {
    OnMain(^{
        if (g_noticeObserver) {
            [NSNotificationCenter.defaultCenter removeObserver:g_noticeObserver];
            g_noticeObserver = nil;
        }
        CloseNoticeWindows();
        g_noticeText = nil;
    });
}

#pragma mark - Capture

typedef void (*OlbelFrameCallback)(void *ctx, IOSurfaceRef surface);

API_AVAILABLE(macos(12.3))
@interface OlbelCapture : NSObject <SCStreamOutput, SCStreamDelegate> {
  @public
    std::atomic<bool> failed;
}
@property(nonatomic, strong) SCStream *stream;
@property(nonatomic, strong) dispatch_queue_t queue;
@property(nonatomic) OlbelFrameCallback callback;
@property(nonatomic) void *ctx;
@end

@implementation OlbelCapture
- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)buffer ofType:(SCStreamOutputType)type {
    if (type != SCStreamOutputTypeScreen || !self.callback) {
        return;
    }
    NSArray *attachments = (__bridge NSArray *)CMSampleBufferGetSampleAttachmentsArray(buffer, false);
    NSNumber *status = attachments.firstObject[SCStreamFrameInfoStatus];
    if (status.integerValue != SCFrameStatusComplete) {
        return;
    }
    CVImageBufferRef image = CMSampleBufferGetImageBuffer(buffer);
    IOSurfaceRef surface = image ? CVPixelBufferGetIOSurface(image) : NULL;
    if (surface) {
        self.callback(self.ctx, surface);
    }
}

- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
    NSLog(@"Screen capture without the notice stopped: %@", error);
    failed = true;
}
@end

static const int64_t CAPTURE_TIMEOUT_NS = 5 * NSEC_PER_SEC;

/// Captures a display without the notice, as BGRA. Must not be called on the main thread.
extern "C" void *OlbelCaptureStart(uint32_t display, size_t width, size_t height, OlbelFrameCallback callback, void *ctx) {
    if (@available(macOS 12.3, *)) {
        @autoreleasepool {
            __block SCShareableContent *content = nil;
            dispatch_semaphore_t done = dispatch_semaphore_create(0);
            [SCShareableContent getShareableContentExcludingDesktopWindows:NO
                                                       onScreenWindowsOnly:YES
                                                         completionHandler:^(SCShareableContent *c, NSError *e) {
                                                             if (e) {
                                                                 NSLog(@"SCShareableContent: %@", e);
                                                             }
                                                             content = c;
                                                             dispatch_semaphore_signal(done);
                                                         }];
            if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, CAPTURE_TIMEOUT_NS)) != 0) {
                return NULL;
            }
            SCDisplay *target = nil;
            for (SCDisplay *d in content.displays) {
                if (d.displayID == display) {
                    target = d;
                }
            }
            if (!target) {
                return NULL;
            }
            SCStreamConfiguration *config = [SCStreamConfiguration new];
            config.width = width;
            config.height = height;
            config.pixelFormat = kCVPixelFormatType_32BGRA;
            config.showsCursor = NO;
            config.minimumFrameInterval = CMTimeMake(1, 60);
            config.queueDepth = 5;
            SCContentFilter *filter = [[SCContentFilter alloc] initWithDisplay:target excludingWindows:@[]];
            OlbelCapture *capture = [OlbelCapture new];
            capture->failed = false;
            capture.callback = callback;
            capture.ctx = ctx;
            capture.queue = dispatch_queue_create("com.olbel.desk.capture", DISPATCH_QUEUE_SERIAL);
            capture.stream = [[SCStream alloc] initWithFilter:filter configuration:config delegate:capture];
            NSError *error = nil;
            if (![capture.stream addStreamOutput:capture type:SCStreamOutputTypeScreen sampleHandlerQueue:capture.queue error:&error]) {
                NSLog(@"addStreamOutput: %@", error);
                return NULL;
            }
            __block bool started = false;
            done = dispatch_semaphore_create(0);
            [capture.stream startCaptureWithCompletionHandler:^(NSError *e) {
                if (e) {
                    NSLog(@"startCapture: %@", e);
                }
                started = e == nil;
                dispatch_semaphore_signal(done);
            }];
            bool answered = dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, CAPTURE_TIMEOUT_NS)) == 0;
            if (!answered || !started) {
                // `ctx` is gone once this returns.
                dispatch_sync(capture.queue, ^{
                    capture.callback = NULL;
                });
                [capture.stream stopCaptureWithCompletionHandler:nil];
                return NULL;
            }
            return (void *)CFBridgingRetain(capture);
        }
    }
    return NULL;
}

extern "C" bool OlbelCaptureFailed(void *handle) {
    if (@available(macOS 12.3, *)) {
        return ((__bridge OlbelCapture *)handle)->failed;
    }
    return true;
}

/// No callback runs after this returns.
extern "C" void OlbelCaptureStop(void *handle) {
    if (@available(macOS 12.3, *)) {
        OlbelCapture *capture = CFBridgingRelease(handle);
        dispatch_sync(capture.queue, ^{
            capture.callback = NULL;
        });
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [capture.stream stopCaptureWithCompletionHandler:^(NSError *) {
            dispatch_semaphore_signal(done);
        }];
        dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, CAPTURE_TIMEOUT_NS));
    }
}
