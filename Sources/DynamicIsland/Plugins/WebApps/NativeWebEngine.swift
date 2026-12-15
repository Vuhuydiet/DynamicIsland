import AppKit
import Darwin

final class NativeWebEngine {
    enum Command: Int32 {
        case back = 1, forward, reload, zoom, clearCache, stop
    }

    enum Event: Int32 {
        case state = 1, notification, error, openExternal
    }

    enum StartError: LocalizedError {
        case missingEngine(WebAppEngine)
        case incompatibleEngine(WebAppEngine)
        case sessionFailed(WebAppEngine)

        var errorDescription: String? {
            switch self {
            case .missingEngine(let engine): return "\(engine.displayName) is unavailable in this installation."
            case .incompatibleEngine(let engine): return "\(engine.displayName) could not be initialized."
            case .sessionFailed(let engine): return "\(engine.displayName) could not open this web app."
            }
        }
    }

    typealias EventHandler = (Event, String) -> Void
    typealias NavigationHandler = (URL) -> URL?
    private typealias EventCallback = @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafePointer<CChar>?) -> Void
    private typealias NavigationCallback = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>?
    private typealias Create = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, Double, UnsafeMutableRawPointer, EventCallback, NavigationCallback) -> UnsafeMutableRawPointer?
    private typealias Close = @convention(c) (UnsafeMutableRawPointer) -> Void
    private typealias SendCommand = @convention(c) (UnsafeMutableRawPointer, Int32, Double) -> Void
    private typealias Shutdown = @convention(c) () -> Void

    private struct Library {
        let create: Create
        let close: Close
        let command: SendCommand
        let shutdown: Shutdown
    }

    private static var libraries: [WebAppEngine: Library] = [:]

    private let library: Library
    private let handle: UnsafeMutableRawPointer
    private let callbacks: Callbacks
    let view: NSView

    init(engine: WebAppEngine, url: URL, siteID: String, zoom: Double,
         onEvent: @escaping EventHandler, navigation: @escaping NavigationHandler) throws {
        let library = try Self.load(engine)
        let profile = try Self.profileURL(for: engine, siteID: siteID)
        let callbacks = Callbacks(onEvent: onEvent, navigation: navigation)
        let context = Unmanaged.passUnretained(callbacks).toOpaque()
        let handle = url.absoluteString.withCString { address in
            profile.path.withCString { path in
                library.create(address, path, zoom, context, Self.eventCallback, Self.navigationCallback)
            }
        }
        guard let handle else { throw StartError.sessionFailed(engine) }
        self.library = library
        self.handle = handle
        self.callbacks = callbacks
        self.view = Unmanaged<NSView>.fromOpaque(handle).takeRetainedValue()
    }

    deinit {
        // The bridge clears its callbacks before initiating an asynchronous close.
        withExtendedLifetime(callbacks) { library.close(handle) }
    }

    func send(_ command: Command, value: Double = 0) {
        library.command(handle, command.rawValue, value)
    }

    static func shutdown() {
        for library in libraries.values {
            library.shutdown()
        }
    }

    private static func profileURL(for engine: WebAppEngine, siteID: String) throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        let folder = engine == .chrome ? "Chrome" : "Ultralight"
        let parent = support.appendingPathComponent("Dynamic Island", isDirectory: true)
            .appendingPathComponent("Web Profiles", isDirectory: true)
            .appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        let key = Data(siteID.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
        return parent.appendingPathComponent("site-\(key)", isDirectory: true)
    }

    private static func load(_ engine: WebAppEngine) throws -> Library {
        if let library = libraries[engine] { return library }

        let name: String
        switch engine {
        case .chrome: name = "IslandChromium.dylib"
        case .ultralight: name = "IslandUltralight.dylib"
        case .webKit: throw StartError.incompatibleEngine(engine)
        }
        guard let directory = Bundle.main.privateFrameworksURL else { throw StartError.missingEngine(engine) }
        let path = directory.appendingPathComponent(name).path
        guard FileManager.default.fileExists(atPath: path) else { throw StartError.missingEngine(engine) }
        guard let handle = dlopen(path, RTLD_NOW | RTLD_LOCAL) else {
            if let error = dlerror() { NSLog("%@: %s", name, error) }
            throw StartError.incompatibleEngine(engine)
        }
        guard let create = dlsym(handle, "di_web_create"), let close = dlsym(handle, "di_web_close"),
              let command = dlsym(handle, "di_web_command"), let shutdown = dlsym(handle, "di_web_shutdown") else {
            dlclose(handle)
            throw StartError.incompatibleEngine(engine)
        }

        let library = Library(create: unsafeBitCast(create, to: Create.self),
                              close: unsafeBitCast(close, to: Close.self),
                              command: unsafeBitCast(command, to: SendCommand.self),
                              shutdown: unsafeBitCast(shutdown, to: Shutdown.self))
        libraries[engine] = library
        return library
    }

    private final class Callbacks {
        let onEvent: EventHandler
        let navigation: NavigationHandler

        init(onEvent: @escaping EventHandler, navigation: @escaping NavigationHandler) {
            self.onEvent = onEvent
            self.navigation = navigation
        }
    }

    private static let eventCallback: EventCallback = { context, kind, payload in
        guard let context, let event = Event(rawValue: kind), let payload else { return }
        Unmanaged<Callbacks>.fromOpaque(context).takeUnretainedValue().onEvent(event, String(cString: payload))
    }

    private static let navigationCallback: NavigationCallback = { context, address in
        guard let context, let address, let url = URL(string: String(cString: address)),
              let replacement = Unmanaged<Callbacks>.fromOpaque(context).takeUnretainedValue().navigation(url) else {
            return nil
        }
        return strdup(replacement.absoluteString)
    }
}
