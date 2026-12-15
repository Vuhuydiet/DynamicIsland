#import <AppKit/AppKit.h>
#import <AppCore/CAPI.h>
#import <Ultralight/CAPI.h>
#import <math.h>

#import "../IslandWebEngine.h"

@class IslandUltralightView;

static ULRenderer renderer;
static NSString *cacheRoot;
static NSURL *resources;
static NSHashTable<IslandUltralightView *> *views;
static NSMutableSet<NSString *> *openProfiles;
static NSTimer *renderTimer;
static const NSInteger frameRate = 15;

static NSString *StringFromUL(ULString value) {
    if (value == NULL || ulStringIsEmpty(value)) return @"";
    return [NSString stringWithUTF8String:ulStringGetData(value)] ?: @"";
}

static BOOL IsWebAddress(NSString *address) {
    if (address.length == 0) return NO;
    NSURLComponents *components = [NSURLComponents componentsWithString:address];
    NSString *scheme = components.scheme.lowercaseString;
    return components.host.length > 0 && ([scheme isEqualToString:@"https"] || [scheme isEqualToString:@"http"]);
}

// Web pages do not need access to local files. The renderer's virtual filesystem
// exposes only its bundled CA and ICU data, including during file: navigations.
static NSURL *ResourceURL(ULString path) {
    NSString *name = StringFromUL(path);
    if ([name isEqualToString:@"resources/cacert.pem"] || [name isEqualToString:@"/resources/cacert.pem"]) {
        return [resources URLByAppendingPathComponent:@"cacert.pem"];
    }
    if ([name isEqualToString:@"resources/icudt67l.dat"] || [name isEqualToString:@"/resources/icudt67l.dat"]) {
        return [resources URLByAppendingPathComponent:@"icudt67l.dat"];
    }
    return nil;
}

static bool ResourceExists(ULString path) {
    @autoreleasepool {
        NSURL *resource = ResourceURL(path);
        return resource && [resource checkResourceIsReachableAndReturnError:NULL];
    }
}

static ULString ResourceMIMEType(ULString path) { return ulCreateString("application/octet-stream"); }
static ULString ResourceCharset(ULString path) { return ulCreateString("utf-8"); }

static ULBuffer OpenResource(ULString path) {
    @autoreleasepool {
        NSURL *resource = ResourceURL(path);
        if (resource == nil) return NULL;
        NSData *data = [NSData dataWithContentsOfURL:resource options:NSDataReadingMappedIfSafe error:NULL];
        return data ? ulCreateBufferFromCopy(data.bytes, data.length) : NULL;
    }
}

static BOOL StartRenderer(NSString *root) {
    if (renderer != NULL) return [root isEqualToString:cacheRoot];
    resources = [NSBundle.mainBundle.resourceURL URLByAppendingPathComponent:@"Ultralight" isDirectory:YES];
    if (![[resources URLByAppendingPathComponent:@"icudt67l.dat"] checkResourceIsReachableAndReturnError:NULL] ||
        ![[resources URLByAppendingPathComponent:@"cacert.pem"] checkResourceIsReachableAndReturnError:NULL] ||
        ![NSFileManager.defaultManager createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:NULL]) {
        return NO;
    }

    ulEnablePlatformFontLoader();
    ulEnablePlatformClipboard();
    ulPlatformSetFileSystem((ULFileSystem){ResourceExists, ResourceMIMEType, ResourceCharset, OpenResource});
    ULConfig config = ulCreateConfig();
    ULString cache = ulCreateString(root.fileSystemRepresentation);
    ulConfigSetCachePath(config, cache);
    ulDestroyString(cache);
    renderer = ulCreateRenderer(config);
    ulDestroyConfig(config);
    if (renderer == NULL) return NO;

    ulRendererSetDisplayRefreshRate(renderer, 0, frameRate);
    cacheRoot = [root copy];
    views = [NSHashTable weakObjectsHashTable];
    openProfiles = [NSMutableSet set];
    return YES;
}

@interface IslandUltralightView : NSImageView
- (instancetype)initWithAddress:(NSString *)address profile:(NSString *)profile zoom:(double)zoom
                         context:(void *)context event:(DIWebEvent)event navigation:(DIWebNavigation)navigation;
- (BOOL)refreshVisibility;
- (void)presentFrame;
- (void)reportState;
- (void)reportLoadError;
- (void)openExternal:(NSString *)address;
- (void)handleNavigation:(NSString *)address;
- (void)close;
- (void)command:(int)command value:(double)value;
@end

static void UpdateRenderTimer(void) {
    BOOL hasVisibleView = NO;
    for (IslandUltralightView *view in views.allObjects) {
        hasVisibleView |= [view refreshVisibility];
    }
    if (hasVisibleView && renderTimer == nil) {
        renderTimer = [NSTimer timerWithTimeInterval:1.0 / frameRate repeats:YES block:^(NSTimer *timer) {
            ulUpdate(renderer);
            ulRefreshDisplay(renderer, 0);
            ulRender(renderer);
            for (IslandUltralightView *view in views.allObjects) [view presentFrame];
        }];
        renderTimer.tolerance = renderTimer.timeInterval * 0.1;
        [NSRunLoop.mainRunLoop addTimer:renderTimer forMode:NSRunLoopCommonModes];
    } else if (!hasVisibleView) {
        [renderTimer invalidate];
        renderTimer = nil;
    }
}

static void OnTextChanged(void *data, ULView view, ULString text) {
    [(__bridge IslandUltralightView *)data reportState];
}

static void OnHistoryChanged(void *data, ULView view) {
    [(__bridge IslandUltralightView *)data reportState];
}

static void OnBeginLoad(void *data, ULView view, unsigned long long frame, bool main, ULString url) {
    if (main) [(__bridge IslandUltralightView *)data handleNavigation:StringFromUL(url)];
}

static void OnFinishLoad(void *data, ULView view, unsigned long long frame, bool main, ULString url) {
    if (main) [(__bridge IslandUltralightView *)data reportState];
}

static void OnLoadFailed(void *data, ULView view, unsigned long long frame, bool main, ULString url,
                         ULString description, ULString domain, int code) {
    if (main) [(__bridge IslandUltralightView *)data reportLoadError];
}

static ULView OnNewWindow(void *data, ULView view, ULString opener, ULString target, bool popup, ULIntRect rect) {
    [(__bridge IslandUltralightView *)data openExternal:StringFromUL(target)];
    return NULL;
}

@implementation IslandUltralightView {
    ULView _browser;
    ULSession _session;
    NSString *_startAddress;
    NSString *_profilePath;
    NSString *_profileName;
    NSString *_lastState;
    NSTrackingArea *_tracking;
    DIWebEvent _event;
    DIWebNavigation _navigation;
    void *_context;
    double _zoom;
    BOOL _started;
    BOOL _visible;
    BOOL _statePending;
    BOOL _closed;
    NSUInteger _navigationGeneration;
}

- (instancetype)initWithAddress:(NSString *)address profile:(NSString *)profile zoom:(double)zoom
                         context:(void *)context event:(DIWebEvent)event navigation:(DIWebNavigation)navigation {
    self = [super initWithFrame:NSZeroRect];
    if (self) {
        _startAddress = [address copy];
        _profilePath = [profile copy];
        _profileName = _profilePath.lastPathComponent;
        _event = event;
        _navigation = navigation;
        _context = context;
        _zoom = zoom;
        self.imageScaling = NSImageScaleAxesIndependently;
        [self setAccessibilityLabel:@"Website"];
        [views addObject:self];
        [openProfiles addObject:_profilePath];
    }
    return self;
}

- (BOOL)startBrowser {
    ULString profile = ulCreateString(_profileName.UTF8String);
    _session = ulCreateSession(renderer, true, profile);
    ulDestroyString(profile);
    if (_session == NULL) return NO;

    ULViewConfig config = ulCreateViewConfig();
    ulViewConfigSetIsAccelerated(config, false);
    ulViewConfigSetInitialFocus(config, false);
    ulViewConfigSetAllowUniversalAccessFromFileURLs(config, false);
    ulViewConfigSetClipboardReadPolicy(config, kClipboardReadPolicy_Deny);
    ulViewConfigSetEnableHiddenTimerThrottling(config, true);
    _browser = ulCreateView(renderer, 1, 1, config, _session);
    ulDestroyViewConfig(config);
    if (_browser == NULL) {
        ulDestroySession(_session);
        _session = NULL;
        return NO;
    }

    void *context = (__bridge void *)self;
    ulViewSetBeginLoadingCallback(_browser, OnBeginLoad, context, NULL);
    ulViewSetFinishLoadingCallback(_browser, OnFinishLoad, context, NULL);
    ulViewSetFailLoadingCallback(_browser, OnLoadFailed, context, NULL);
    ulViewSetChangeTitleCallback(_browser, OnTextChanged, context, NULL);
    ulViewSetChangeURLCallback(_browser, OnTextChanged, context, NULL);
    ulViewSetUpdateHistoryCallback(_browser, OnHistoryChanged, context, NULL);
    ulViewSetCreateChildViewCallback(_browser, OnNewWindow, context, NULL);
    [self resizeBrowser];
    return YES;
}

- (void)destroyBrowser {
    ++_navigationGeneration;
    if (_browser != NULL) ulDestroyView(_browser);
    _browser = NULL;
    if (_session != NULL) ulDestroySession(_session);
    _session = NULL;
    self.image = nil;
}

- (void)loadAddress:(NSString *)address {
    if (_browser == NULL || !IsWebAddress(address)) return;
    ULString url = ulCreateString(address.UTF8String);
    ulViewLoadURL(_browser, url);
    ulDestroyString(url);
    [self reportState];
}

- (NSString *)navigationReplacement:(NSString *)address {
    char *replacement = _navigation ? _navigation(_context, address.UTF8String) : NULL;
    if (replacement == NULL) return nil;
    NSString *target = [NSString stringWithUTF8String:replacement];
    free(replacement);
    return IsWebAddress(target) && ![target isEqualToString:address] ? target : nil;
}

- (void)handleNavigation:(NSString *)address {
    NSUInteger generation = ++_navigationGeneration;
    [self reportState];
    if ([address isEqualToString:@"about:blank"]) return;
    BOOL allowed = IsWebAddress(address);
    NSString *replacement = allowed ? [self navigationReplacement:address] : nil;
    if (allowed && replacement == nil) return;

    // The Free SDK has no before-navigation policy callback. Reissue a gateway
    // navigation after leaving the renderer callback and before its next update.
    __weak IslandUltralightView *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        IslandUltralightView *view = weakSelf;
        if (view == nil || view->_browser == NULL || generation != view->_navigationGeneration) return;
        ulViewStop(view->_browser);
        if (replacement != nil) [view loadAddress:replacement];
        else [view reportError:@"This address is unavailable in Ultralight."];
    });
}

- (void)reportError:(NSString *)message {
    [self sendEvent:DIWebError withPayload:message];
}

- (void)sendEvent:(int)kind withPayload:(NSString *)payload {
    __weak IslandUltralightView *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        IslandUltralightView *view = weakSelf;
        if (view != nil && view->_event != NULL) view->_event(view->_context, kind, payload.UTF8String);
    });
}

- (void)reportLoadError { [self reportError:@"Ultralight couldn’t load this page."]; }

- (void)openExternal:(NSString *)address {
    if (IsWebAddress(address)) [self sendEvent:DIWebOpenExternal withPayload:address];
}

- (void)reportState {
    if (_statePending || _closed) return;
    _statePending = YES;
    __weak IslandUltralightView *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        IslandUltralightView *view = weakSelf;
        if (view == nil) return;
        view->_statePending = NO;
        ULView browser = view->_browser;
        if (browser == NULL || view->_event == NULL) return;

        NSString *address = StringFromUL(ulViewGetURL(browser));
        BOOL loading = ulViewIsLoading(browser);
        NSDictionary *state = @{
            @"url": IsWebAddress(address) ? address : view->_startAddress,
            @"title": StringFromUL(ulViewGetTitle(browser)),
            @"loading": @(loading),
            @"canGoBack": @(ulViewCanGoBack(browser)),
            @"canGoForward": @(ulViewCanGoForward(browser)),
            @"progress": loading ? @0 : @1,
        };
        NSData *data = [NSJSONSerialization dataWithJSONObject:state options:NSJSONWritingSortedKeys error:NULL];
        if (data == nil) return;
        NSString *json = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        if ([json isEqualToString:view->_lastState]) return;
        view->_lastState = json;
        view->_event(view->_context, DIWebState, json.UTF8String);
    });
}

- (BOOL)refreshVisibility {
    BOOL visible = !_closed && self.window != nil && !self.isHiddenOrHasHiddenAncestor;
    if (visible == _visible) return visible && _browser != NULL;
    _visible = visible;
    if (visible && !_started) {
        _started = YES;
        if (![self startBrowser]) {
            [self reportError:@"Ultralight couldn’t start this web app."];
            return NO;
        }
        [self loadAddress:[self navigationReplacement:_startAddress] ?: _startAddress];
    }
    if (_browser) ulViewSetVisible(_browser, visible);
    return visible && _browser != NULL;
}

- (void)viewDidMoveToWindow { [super viewDidMoveToWindow]; UpdateRenderTimer(); }
- (void)viewDidHide { [super viewDidHide]; UpdateRenderTimer(); }
- (void)viewDidUnhide { [super viewDidUnhide]; UpdateRenderTimer(); }
- (void)viewDidChangeBackingProperties { [super viewDidChangeBackingProperties]; [self resizeBrowser]; }
- (void)layout { [super layout]; [self resizeBrowser]; }

- (void)resizeBrowser {
    if (_browser == NULL) return;
    NSSize size = self.bounds.size;
    double scale = self.window ? self.window.backingScaleFactor : 1.0;
    unsigned int width = (unsigned int)MAX(1.0, ceil(size.width * scale));
    unsigned int height = (unsigned int)MAX(1.0, ceil(size.height * scale));
    scale *= _zoom;
    if (ulViewGetWidth(_browser) != width || ulViewGetHeight(_browser) != height || ulViewGetDeviceScale(_browser) != scale) {
        ulViewResizeWithScale(_browser, width, height, scale);
    }
}

- (void)presentFrame {
    if (!_visible || _browser == NULL) return;
    ULSurface surface = ulViewGetSurface(_browser);
    if (ulIntRectIsEmpty(ulSurfaceGetDirtyBounds(surface))) return;

    ULBitmap bitmap = ulBitmapSurfaceGetBitmap(surface);
    CFDataRef pixels = CFDataCreate(kCFAllocatorDefault, ulBitmapLockPixels(bitmap), ulBitmapGetSize(bitmap));
    ulBitmapUnlockPixels(bitmap);
    if (pixels == NULL) return;
    CGDataProviderRef provider = CGDataProviderCreateWithCFData(pixels);
    CGColorSpaceRef colorSpace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGImageRef frame = CGImageCreate(ulBitmapGetWidth(bitmap), ulBitmapGetHeight(bitmap), 8, 32,
        ulBitmapGetRowBytes(bitmap), colorSpace, kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst,
        provider, NULL, true, kCGRenderingIntentDefault);
    if (frame != NULL) {
        self.image = [[NSImage alloc] initWithCGImage:frame size:self.bounds.size];
        CGImageRelease(frame);
        ulSurfaceClearDirtyBounds(surface);
    }
    CGColorSpaceRelease(colorSpace);
    CGDataProviderRelease(provider);
    CFRelease(pixels);
}

- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)becomeFirstResponder { if (_browser) ulViewFocus(_browser); return YES; }
- (BOOL)resignFirstResponder { if (_browser) ulViewUnfocus(_browser); return YES; }

- (NSPoint)viewPoint:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    if (!self.isFlipped) point.y = NSHeight(self.bounds) - point.y;
    return NSMakePoint(point.x / _zoom, point.y / _zoom);
}

- (void)sendMouse:(NSEvent *)event type:(ULMouseEventType)type button:(ULMouseButton)button {
    if (_browser == NULL) return;
    NSPoint point = [self viewPoint:event];
    ULMouseEvent mouse = ulCreateMouseEvent(type, (int)point.x, (int)point.y, button);
    ulViewFireMouseEvent(_browser, mouse);
    ulDestroyMouseEvent(mouse);
}

- (void)mouseDown:(NSEvent *)event {
    [self.window makeFirstResponder:self];
    [self sendMouse:event type:kMouseEventType_MouseDown button:kMouseButton_Left];
}
- (void)mouseUp:(NSEvent *)event { [self sendMouse:event type:kMouseEventType_MouseUp button:kMouseButton_Left]; }
- (void)mouseDragged:(NSEvent *)event { [self sendMouse:event type:kMouseEventType_MouseMoved button:kMouseButton_Left]; }
- (void)mouseMoved:(NSEvent *)event { [self sendMouse:event type:kMouseEventType_MouseMoved button:kMouseButton_None]; }

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking != nil) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved |
        NSTrackingActiveInActiveApp | NSTrackingInVisibleRect owner:self userInfo:nil];
    [self addTrackingArea:_tracking];
}

- (void)scrollWheel:(NSEvent *)event {
    if (_browser == NULL) return;
    NSPoint point = [self viewPoint:event];
    CGFloat multiplier = event.hasPreciseScrollingDeltas ? 1.0 : 20.0;
    ULScrollEvent scroll = ulCreateScrollEvent(kScrollEventType_ScrollByPixel,
        (int)round(event.scrollingDeltaX * multiplier / _zoom), (int)round(event.scrollingDeltaY * multiplier / _zoom),
        (int)point.x, (int)point.y);
    ulViewFireScrollEvent(_browser, scroll);
    ulDestroyScrollEvent(scroll);
}

- (void)sendKey:(NSEvent *)event {
    if (_browser == NULL) return;
    ULKeyEvent key = ulCreateKeyEventMacOS(event);
    if (key == NULL) return;
    ulViewFireKeyEvent(_browser, key);
    if (event.type == NSEventTypeKeyDown && ulKeyEventGetType(key) == kKeyEventType_RawKeyDown &&
        !(event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl))) {
        NSString *text = event.characters;
        if (text.length != 0 && ![NSCharacterSet.controlCharacterSet characterIsMember:[text characterAtIndex:0]] &&
            !((([text characterAtIndex:0]) & 0xFF00) == 0xF700)) {
            ULString characters = ulCreateString(text.UTF8String);
            ULKeyEvent typed = ulCreateKeyEvent(kKeyEventType_Char, ulKeyEventGetModifiers(key), 0, 0,
                characters, characters, false, event.isARepeat, false);
            ulViewFireKeyEvent(_browser, typed);
            ulDestroyKeyEvent(typed);
            ulDestroyString(characters);
        }
    }
    ulDestroyKeyEvent(key);
}

- (void)keyDown:(NSEvent *)event { [self sendKey:event]; }
- (void)keyUp:(NSEvent *)event { [self sendKey:event]; }

- (void)clearProfile {
    NSString *address = StringFromUL(ulViewGetURL(_browser));
    if (!IsWebAddress(address)) address = _startAddress;
    [self destroyBrowser];
    NSError *error = nil;
    if ([NSFileManager.defaultManager fileExistsAtPath:_profilePath]) {
        [NSFileManager.defaultManager removeItemAtPath:_profilePath error:&error];
    }
    if ([self startBrowser]) [self loadAddress:[self navigationReplacement:address] ?: address];
    else [self reportError:@"Ultralight couldn’t restart this web app."];
    if (error != nil) [self reportError:@"Ultralight couldn’t clear this site’s data."];
}

- (void)command:(int)command value:(double)value {
    if (command == DIWebSetZoom && isfinite(value) && value > 0.0) {
        _zoom = value;
        [self resizeBrowser];
        return;
    }
    if (_browser == NULL) return;
    switch (command) {
        case DIWebBack: ulViewGoBack(_browser); break;
        case DIWebForward: ulViewGoForward(_browser); break;
        case DIWebReload: ulViewReload(_browser); break;
        case DIWebClearCache: [self clearProfile]; break;
        case DIWebStop: ulViewStop(_browser); break;
        default: break;
    }
    [self reportState];
}

- (void)close {
    if (_closed) return;
    _event = NULL;
    _navigation = NULL;
    _context = NULL;
    _closed = YES;
    _visible = NO;
    [self destroyBrowser];
    [views removeObject:self];
    [openProfiles removeObject:_profilePath];
    UpdateRenderTimer();
}
@end

void *di_web_create(const char *url, const char *profile, double zoom,
                    void *context, DIWebEvent event, DIWebNavigation navigation) {
    if (url == NULL || profile == NULL) return NULL;
    NSString *address = [NSString stringWithUTF8String:url];
    NSString *path = [[NSString stringWithUTF8String:profile] stringByStandardizingPath];
    NSString *name = path.lastPathComponent;
    NSCharacterSet *safe = [NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_="];
    if (!IsWebAddress(address) || !path.isAbsolutePath || name.length == 0 ||
        [name rangeOfCharacterFromSet:safe.invertedSet].location != NSNotFound ||
        [openProfiles containsObject:path] || !StartRenderer(path.stringByDeletingLastPathComponent)) {
        return NULL;
    }
    IslandUltralightView *view = [[IslandUltralightView alloc] initWithAddress:address profile:path
        zoom:isfinite(zoom) && zoom > 0.0 ? zoom : 1.0 context:context event:event navigation:navigation];
    return (__bridge_retained void *)view;
}

void di_web_close(void *view) { [(__bridge IslandUltralightView *)view close]; }

void di_web_command(void *view, int command, double value) {
    [(__bridge IslandUltralightView *)view command:command value:value];
}

void di_web_shutdown(void) {
    for (IslandUltralightView *view in views.allObjects) [view close];
    [renderTimer invalidate];
    renderTimer = nil;
    if (renderer != NULL) ulDestroyRenderer(renderer);
    renderer = NULL;
}
