import AppKit

// CEF participates in the AppKit event loop when its bridge is loaded.
final class IslandApplication: NSApplication {
    private var handlingEvent = false

    @objc func isHandlingSendEvent() -> Bool { handlingEvent }

    @objc func setHandlingSendEvent(_ value: Bool) { handlingEvent = value }

    override func sendEvent(_ event: NSEvent) {
        let previous = handlingEvent
        handlingEvent = true
        defer { handlingEvent = previous }
        super.sendEvent(event)
    }
}

let app = IslandApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
