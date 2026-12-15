#import <AppKit/AppKit.h>
#import <objc/runtime.h>

#include "../IslandWebEngine.h"
#include "include/cef_application_mac.h"
#include "include/capi/cef_app_capi.h"
#include "include/capi/cef_request_capi.h"
#include <atomic>
#include <cmath>
#include <memory>
#include <set>
#include <string>
#include <utility>

namespace {

// CEF transfers one reference to each C interface returned by a function or
// passed to a callback. Retain an extra reference only if it crosses a call.
template <typename T> struct ReleaseCEF {
    void operator()(T *value) const {
        auto *base = reinterpret_cast<cef_base_ref_counted_t *>(value);
        base->release(base);
    }
};
template <typename T> using CEFRef = std::unique_ptr<T, ReleaseCEF<T>>;

struct CEFString {
    cef_string_t value{};
    explicit CEFString(const char *str) {
        if (str) cef_string_utf8_to_utf16(str, strlen(str), &value);
    }
    ~CEFString() { cef_string_utf16_clear(&value); }
};

NSString *text(const cef_string_t *str) {
    if (!str || !str->str || !str->length) return @"";
    return [[NSString alloc] initWithCharacters:reinterpret_cast<const unichar *>(str->str)
                                         length:str->length] ?: @"";
}

NSString *takeText(cef_string_userfree_t str) {
    NSString *result = text(str);
    if (str) cef_string_userfree_utf16_free(str);
    return result;
}

bool isWebURL(NSString *address) {
    NSString *scheme = [NSURL URLWithString:address].scheme.lowercaseString;
    return [scheme isEqualToString:@"https"] || [scheme isEqualToString:@"http"];
}

struct Session;

template <typename T> struct Handler {
    T api{};
    std::atomic_uint refs{1};
    std::shared_ptr<Session> owner;

    explicit Handler(std::shared_ptr<Session> session = {}) : owner(std::move(session)) {
        api.base.size = sizeof(T);
        api.base.add_ref = [](cef_base_ref_counted_t *base) {
            ++reinterpret_cast<Handler *>(base)->refs;
        };
        api.base.release = [](cef_base_ref_counted_t *base) {
            auto *handler = reinterpret_cast<Handler *>(base);
            if (--handler->refs != 0) return 0;
            delete handler;
            return 1;
        };
        api.base.has_one_ref = [](cef_base_ref_counted_t *base) {
            return static_cast<int>(reinterpret_cast<Handler *>(base)->refs == 1);
        };
        api.base.has_at_least_one_ref = [](cef_base_ref_counted_t *base) {
            return static_cast<int>(reinterpret_cast<Handler *>(base)->refs != 0);
        };
    }

    static Session& session(T *handler) {
        return *reinterpret_cast<Handler *>(handler)->owner;
    }

    static std::shared_ptr<Session> sharedSession(T *handler) {
        return reinterpret_cast<Handler *>(handler)->owner;
    }
};

dispatch_source_t messagePump;
bool didStart;
bool didAttemptStart;
bool isShuttingDown;
std::set<Session *> activeSessions;

void armMessagePump(int64_t delay) {
    if (!messagePump) return;
    // The CEF external pump requires a bounded interval while a browser is
    // running so it can service native and IPC events as well as queued tasks.
    constexpr uint64_t activeInterval = 33 * NSEC_PER_MSEC;
    const bool hasBrowser = !activeSessions.empty();
    uint64_t nanoseconds = delay > 0 ? uint64_t(delay) * NSEC_PER_MSEC : 0;
    if (hasBrowser) nanoseconds = std::min(nanoseconds, activeInterval);
    dispatch_source_set_timer(messagePump, dispatch_time(DISPATCH_TIME_NOW, nanoseconds),
                              hasBrowser ? activeInterval : DISPATCH_TIME_FOREVER, 0);
}

void scheduleWork(int64_t delay) {
    dispatch_async(dispatch_get_main_queue(), ^{
        armMessagePump(delay);
    });
}

bool installApplicationProtocol() {
    if ([NSApp conformsToProtocol:@protocol(CefAppProtocol)]) return true;
    return [NSApp respondsToSelector:@selector(isHandlingSendEvent)] &&
           [NSApp respondsToSelector:@selector(setHandlingSendEvent:)] &&
           class_addProtocol(object_getClass(NSApp), @protocol(CefAppProtocol));
}

bool startChromium(NSString *rootPath) {
    if (didAttemptStart) return didStart && !isShuttingDown;
    didAttemptStart = true;

    const char *hash = cef_api_hash(CEF_API_VERSION, 0);
    if (!hash || strcmp(hash, CEF_API_HASH_PLATFORM) != 0 || !installApplicationProtocol())
        return false;

    if (![[NSFileManager defaultManager] createDirectoryAtPath:rootPath
                                   withIntermediateDirectories:YES attributes:nil error:nullptr])
        return false;

    cef_settings_t settings{};
    settings.size = sizeof(settings);
    settings.external_message_pump = 1;
    settings.command_line_args_disabled = 1;
    settings.log_severity = LOGSEVERITY_ERROR;
    CEFString root(rootPath.fileSystemRepresentation);
    CEFString log([[rootPath stringByAppendingPathComponent:@"Chromium.log"] fileSystemRepresentation]);
    settings.root_cache_path = root.value;
    settings.log_file = log.value;

    messagePump = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(messagePump, ^{
        if (didStart) cef_do_message_loop_work();
    });
    dispatch_resume(messagePump);

    auto *app = new Handler<cef_app_t>;
    app->api.get_browser_process_handler = [](cef_app_t *) -> cef_browser_process_handler_t * {
        auto *handler = new Handler<cef_browser_process_handler_t>;
        handler->api.on_schedule_message_pump_work = [](cef_browser_process_handler_t *, int64_t delay) {
            scheduleWork(delay);
        };
        handler->api.on_already_running_app_relaunch =
            [](cef_browser_process_handler_t *, cef_command_line_t *command, const cef_string_t *) {
                CEFRef<cef_command_line_t> owned(command);
                return 1;
            };
        return &handler->api;
    };

    char *argv[2] = { const_cast<char *>(NSBundle.mainBundle.executablePath.fileSystemRepresentation), nullptr };
    cef_main_args_t arguments{1, argv};
    didStart = cef_initialize(&arguments, &settings, &app->api, nullptr);
    if (!didStart) {
        dispatch_source_cancel(messagePump);
        messagePump = nil;
    }
    return didStart;
}

struct Session {
    __weak NSView *parent;
    void *context;
    DIWebEvent event;
    DIWebNavigation navigation;
    NSString *address;
    NSString *name = @"";
    NSString *profile;
    CEFRef<cef_browser_t> browser;
    bool loading = true;
    bool goingBack = false;
    bool goingForward = false;
    bool started = false;
    bool closed = false;
    double progress = 0;
    double zoom;

    Session(NSView *view, const char *url, const char *profilePath, double zoomFactor,
            void *callbackContext, DIWebEvent onEvent, DIWebNavigation onNavigation)
        : parent(view), context(callbackContext), event(onEvent), navigation(onNavigation),
          address([NSString stringWithUTF8String:url]), profile([NSString stringWithUTF8String:profilePath]),
          zoom(zoomFactor) {}

    void emit(int kind, NSString *payload) {
        if (event && payload) event(context, kind, payload.UTF8String);
    }

    void report() {
        if (!event) return;
        NSDictionary *state = @{@"url": address ?: @"", @"title": name ?: @"", @"loading": @(loading),
                                @"canGoBack": @(goingBack), @"canGoForward": @(goingForward),
                                @"progress": @(progress)};
        NSData *json = [NSJSONSerialization dataWithJSONObject:state options:0 error:nullptr];
        if (json) emit(DIWebState, [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding]);
    }

    CEFRef<cef_browser_host_t> host() {
        return CEFRef<cef_browser_host_t>(browser ? browser->get_host(browser.get()) : nullptr);
    }

    void applyZoom() {
        if (auto nativeHost = host()) {
            nativeHost->set_zoom_level(nativeHost.get(), std::log(zoom) / std::log(1.2));
        }
    }

    void close() {
        closed = true;
        event = nullptr;
        navigation = nullptr;
        context = nullptr;
        if (auto nativeHost = host()) nativeHost->close_browser(nativeHost.get(), 1);
    }

    void start(const std::shared_ptr<Session>& self);
};

using Browser = CEFRef<cef_browser_t>;
using Frame = CEFRef<cef_frame_t>;

cef_life_span_handler_t *lifeSpanHandler(std::shared_ptr<Session> session) {
    auto *handler = new Handler<cef_life_span_handler_t>(std::move(session));
    using Life = Handler<cef_life_span_handler_t>;

    handler->api.on_before_popup =
        [](cef_life_span_handler_t *self, cef_browser_t *browser, cef_frame_t *frame,
           int, const cef_string_t *target, const cef_string_t *, cef_window_open_disposition_t,
           int userGesture, const cef_popup_features_t *, cef_window_info_t *, cef_client_t **,
           cef_browser_settings_t *, cef_dictionary_value_t **, int *) {
            Browser ownedBrowser(browser);
            Frame ownedFrame(frame);
            NSString *url = text(target);
            if (userGesture && isWebURL(url)) Life::session(self).emit(DIWebOpenExternal, url);
            return 1;
        };

    handler->api.on_after_created = [](cef_life_span_handler_t *self, cef_browser_t *browser) {
        auto& session = Life::session(self);
        session.browser.reset(browser);
        if (session.closed) {
            session.close();
            return;
        }
        if (auto host = session.host()) {
            NSView *child = (__bridge NSView *)host->get_window_handle(host.get());
            child.frame = session.parent.bounds;
            child.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        }
        session.applyZoom();
        session.report();
    };

    handler->api.do_close = [](cef_life_span_handler_t *, cef_browser_t *browser) {
        Browser ownedBrowser(browser);
        CEFRef<cef_browser_host_t> host(browser->get_host(browser));
        if (host) {
            NSView *child = (__bridge NSView *)host->get_window_handle(host.get());
            [child removeFromSuperview];
        }
        return 1; // Only the Chromium child closes. The Island panel remains open.
    };

    handler->api.on_before_close = [](cef_life_span_handler_t *self, cef_browser_t *browser) {
        Browser ownedBrowser(browser);
        auto& session = Life::session(self);
        session.browser.reset();
        activeSessions.erase(&session);
        if (activeSessions.empty()) armMessagePump(0);
        if (!session.closed) session.emit(DIWebError, @"Chromium closed this page.");
    };
    return &handler->api;
}

cef_display_handler_t *displayHandler(std::shared_ptr<Session> session) {
    auto *handler = new Handler<cef_display_handler_t>(std::move(session));
    using Display = Handler<cef_display_handler_t>;
    handler->api.on_address_change = [](cef_display_handler_t *self, cef_browser_t *browser,
                                       cef_frame_t *frame, const cef_string_t *target) {
        Browser ownedBrowser(browser);
        Frame ownedFrame(frame);
        if (!frame->is_main(frame)) return;
        auto& session = Display::session(self);
        session.address = text(target);
        session.report();
    };
    handler->api.on_title_change = [](cef_display_handler_t *self, cef_browser_t *browser,
                                     const cef_string_t *title) {
        Browser ownedBrowser(browser);
        auto& session = Display::session(self);
        session.name = text(title);
        session.report();
    };
    handler->api.on_loading_progress_change = [](cef_display_handler_t *self, cef_browser_t *browser,
                                                 double progress) {
        Browser ownedBrowser(browser);
        auto& session = Display::session(self);
        session.progress = progress;
        session.report();
    };
    return &handler->api;
}

cef_load_handler_t *loadHandler(std::shared_ptr<Session> session) {
    auto *handler = new Handler<cef_load_handler_t>(std::move(session));
    using Load = Handler<cef_load_handler_t>;
    handler->api.on_loading_state_change = [](cef_load_handler_t *self, cef_browser_t *browser,
                                             int loading, int back, int forward) {
        Browser ownedBrowser(browser);
        auto& session = Load::session(self);
        session.loading = loading;
        session.goingBack = back;
        session.goingForward = forward;
        session.report();
    };
    handler->api.on_load_error = [](cef_load_handler_t *self, cef_browser_t *browser, cef_frame_t *frame,
                                   cef_errorcode_t error, const cef_string_t *, const cef_string_t *) {
        Browser ownedBrowser(browser);
        Frame ownedFrame(frame);
        if (frame->is_main(frame) && error != ERR_ABORTED)
            Load::session(self).emit(DIWebError, @"Chromium could not load this page.");
    };
    return &handler->api;
}

cef_request_handler_t *requestHandler(std::shared_ptr<Session> session) {
    auto *handler = new Handler<cef_request_handler_t>(std::move(session));
    using Request = Handler<cef_request_handler_t>;
    handler->api.on_before_browse = [](cef_request_handler_t *self, cef_browser_t *browser, cef_frame_t *frame,
                                      cef_request_t *request, int, int) {
        Browser ownedBrowser(browser);
        Frame ownedFrame(frame);
        CEFRef<cef_request_t> ownedRequest(request);
        auto state = Request::sharedSession(self);
        if (state->closed) return 1;
        if (!frame->is_main(frame)) return 0;

        NSString *url = takeText(request->get_url(request));
        if ([url isEqualToString:@"about:blank"]) return 0;
        if (!isWebURL(url)) return 1;
        if (!state->navigation) return 0;

        std::unique_ptr<char, decltype(&free)> replacement(state->navigation(state->context, url.UTF8String), &free);
        if (!replacement) return 0;

        std::string target(replacement.get());
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!state->closed && state->browser) {
                Frame mainFrame(state->browser->get_main_frame(state->browser.get()));
                CEFString redirect(target.c_str());
                if (mainFrame) mainFrame->load_url(mainFrame.get(), &redirect.value);
            }
        });
        return 1;
    };

    handler->api.on_render_process_terminated = [](cef_request_handler_t *self, cef_browser_t *browser,
                                                    cef_termination_status_t, int, const cef_string_t *) {
        Browser ownedBrowser(browser);
        Request::session(self).emit(DIWebError, @"Chromium stopped rendering this page. Reload to try again.");
    };
    return &handler->api;
}

void Session::start(const std::shared_ptr<Session>& self) {
    NSView *container = parent;
    if (started || closed || !container.window || isShuttingDown) return;
    started = true;

    using Client = Handler<cef_client_t>;
    auto *client = new Client(self);
    client->api.get_life_span_handler = [](cef_client_t *handler) { return lifeSpanHandler(Client::sharedSession(handler)); };
    client->api.get_display_handler = [](cef_client_t *handler) { return displayHandler(Client::sharedSession(handler)); };
    client->api.get_load_handler = [](cef_client_t *handler) { return loadHandler(Client::sharedSession(handler)); };
    client->api.get_request_handler = [](cef_client_t *handler) { return requestHandler(Client::sharedSession(handler)); };

    cef_request_context_settings_t disk{};
    disk.size = sizeof(disk);
    CEFString cache(profile.fileSystemRepresentation);
    disk.cache_path = cache.value;
    disk.persist_session_cookies = 1;
    auto *requestContext = cef_request_context_create_context(&disk, nullptr);

    cef_window_info_t embedded{};
    embedded.size = sizeof(embedded);
    embedded.parent_view = (__bridge void *)container;
    embedded.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
    embedded.bounds = {0, 0, int(MAX(1, NSWidth(container.bounds))), int(MAX(1, NSHeight(container.bounds)))};
    cef_browser_settings_t browserSettings{};
    browserSettings.size = sizeof(browserSettings);

    CEFString initial(address.UTF8String);
    activeSessions.insert(this);
    armMessagePump(0);
    if (!cef_browser_host_create_browser(&embedded, &client->api, &initial.value,
                                         &browserSettings, nullptr, requestContext)) {
        activeSessions.erase(this);
        if (activeSessions.empty()) armMessagePump(0);
        emit(DIWebError, @"Chromium could not start this web app.");
    }
}

void clearCache(const std::shared_ptr<Session>& session) {
    auto host = session->host();
    if (!host) return;
    CEFRef<cef_request_context_t> request(host->get_request_context(host.get()));
    if (!request) return;
    auto *callback = new Handler<cef_completion_callback_t>(session);
    callback->api.on_complete = [](cef_completion_callback_t *self) {
        auto& session = Handler<cef_completion_callback_t>::session(self);
        if (!session.closed && session.browser) session.browser->reload_ignore_cache(session.browser.get());
    };
    request->clear_http_cache(request.get(), &callback->api);
}

} // namespace

@interface IslandChromiumView : NSView {
@public
    std::shared_ptr<Session> session;
}
@end

@implementation IslandChromiumView
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (self.window && session) session->start(session);
}

- (void)dealloc {
    if (session && !session->closed) session->close();
}
@end

extern "C" void *di_web_create(const char *url, const char *profile, double zoom, void *context,
                               DIWebEvent event, DIWebNavigation navigation) {
    if (!url || !profile) return nullptr;
    NSString *location = [NSString stringWithUTF8String:profile];
    if (!location.isAbsolutePath ||
        ![[NSFileManager defaultManager] createDirectoryAtPath:location
                                   withIntermediateDirectories:YES attributes:nil error:nullptr]) return nullptr;
    std::unique_ptr<char, decltype(&free)> canonical(realpath(location.fileSystemRepresentation, nullptr), &free);
    if (!canonical) return nullptr;
    NSString *resolved = [[NSFileManager defaultManager] stringWithFileSystemRepresentation:canonical.get()
                                                                                   length:strlen(canonical.get())];
    if (!startChromium(resolved.stringByDeletingLastPathComponent)) return nullptr;

    IslandChromiumView *view = [[IslandChromiumView alloc] initWithFrame:NSZeroRect];
    view->session = std::make_shared<Session>(view, url, canonical.get(), zoom, context, event, navigation);
    return (__bridge_retained void *)view;
}

extern "C" void di_web_close(void *view) {
    if (view) ((__bridge IslandChromiumView *)view)->session->close();
}

extern "C" void di_web_command(void *view, int command, double value) {
    if (!view) return;
    auto session = ((__bridge IslandChromiumView *)view)->session;
    if (session->closed) return;
    if (command == DIWebSetZoom && value > 0 && std::isfinite(value)) {
        session->zoom = value;
        session->applyZoom();
        return;
    }
    auto *browser = session->browser.get();
    if (!browser) return;
    switch (command) {
    case DIWebBack: browser->go_back(browser); break;
    case DIWebForward: browser->go_forward(browser); break;
    case DIWebReload: browser->reload(browser); break;
    case DIWebClearCache: clearCache(session); break;
    case DIWebStop: browser->stop_load(browser); break;
    }
}

extern "C" void di_web_shutdown(void) {
    if (!didStart || isShuttingDown) return;
    isShuttingDown = true;
    const auto closing = activeSessions;
    for (auto *session : closing)
        if (activeSessions.count(session) && !session->closed) session->close();

    // Let native browser children finish closing before the framework shuts down.
    // If AppKit is already terminating with a child stuck closing, leave the
    // framework to process teardown instead of calling CEF with live browsers.
    const CFAbsoluteTime deadline = CFAbsoluteTimeGetCurrent() + 2;
    while (!activeSessions.empty() && CFAbsoluteTimeGetCurrent() < deadline) {
        cef_do_message_loop_work();
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, true);
    }
    if (activeSessions.empty()) {
        dispatch_source_cancel(messagePump);
        messagePump = nil;
        didStart = false;
        cef_shutdown();
    }
}
