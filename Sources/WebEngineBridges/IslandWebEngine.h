#ifndef ISLAND_WEB_ENGINE_H
#define ISLAND_WEB_ENGINE_H

#ifdef __cplusplus
extern "C" {
#endif

enum DIWebEventKind {
    DIWebState = 1,
    DIWebNotification = 2,
    DIWebError = 3,
    DIWebOpenExternal = 4,
};

enum DIWebCommand {
    DIWebBack = 1,
    DIWebForward = 2,
    DIWebReload = 3,
    DIWebSetZoom = 4,
    DIWebClearCache = 5,
    DIWebStop = 6,
};

// All calls and callbacks run on the main thread. Payload strings are borrowed
// for the duration of the call. State and notification payloads are JSON.
typedef void (*DIWebEvent)(void *context, int kind, const char *payload);

// Return NULL to allow the navigation or a malloc-allocated replacement URL.
// The bridge frees the replacement when it has copied it.
typedef char *(*DIWebNavigation)(void *context, const char *url);

// Returns an owned NSView. The caller releases it after di_web_close detaches
// its callbacks and starts closing the browser. A NULL result starts no session.
void *di_web_create(const char *url, const char *profile, double zoom,
                    void *context, DIWebEvent event, DIWebNavigation navigation);
void di_web_close(void *view);
void di_web_command(void *view, int command, double value);
void di_web_shutdown(void);

#ifdef __cplusplus
}
#endif

#endif
