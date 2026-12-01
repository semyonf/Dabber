#if os(macOS)
import CoreAudio
import Foundation
import Synchronization

/// Uses the function-pointer listener API. With `AudioObjectAddPropertyListenerBlock` a Swift closure, and even a
/// stored `@convention(block)` value, kept being called after `AudioObjectRemovePropertyListenerBlock` returned
/// noErr (checked on macOS 26.7), so every restart of a source added one more call of its handlers.
public final class PropertyWatcher: @unchecked Sendable {
    public typealias Handler = @Sendable (AudioObjectID, AudioObjectPropertySelector) -> Void

    /// The client data the HAL passes to `listener`. The HAL calls `listener` on its own thread, and nothing in
    /// AudioHardware.h says that `AudioObjectRemovePropertyListener` waits for a call already under way. So the
    /// context is never released: a call that started before `remove()` may still read it. `remove()` only drops
    /// the handler, which releases what it captured, and calls queued after that find no handler. What stays is
    /// a few hundred bytes per watcher; a source creates one per restart.
    private final class Context: Sendable {
        let queue = DispatchQueue(label: "dabber.listeners")
        let handler: Mutex<Handler?>

        init(_ handler: @escaping Handler) { self.handler = Mutex(handler) }
    }

    private static let listener: AudioObjectPropertyListenerProc = { object, count, addresses, data in
        let context = Unmanaged<Context>.fromOpaque(data!).takeUnretainedValue()
        let selectors = (0..<Int(count)).map { addresses[$0].mSelector }
        context.queue.async {
            guard let handler = context.handler.withLock({ $0 }) else { return }
            for selector in selectors { handler(object, selector) }
        }
        return noErr
    }

    private let context: Context
    private let data: UnsafeMutableRawPointer
    private var registrations: [(AudioObjectID, AudioObjectPropertyAddress)] = []

    public init(objects: [(AudioObjectID, [AudioObjectPropertySelector])], handler: @escaping Handler) throws {
        context = Context(handler)
        data = Unmanaged.passRetained(context).toOpaque()
        for (object, selectors) in objects {
            for selector in selectors {
                var addr = address(selector)
                let status = AudioObjectAddPropertyListener(object, &addr, Self.listener, data)
                if status != noErr {
                    remove()
                    throw CAError(status: status, op: "add listener \(fourCC(selector)) on \(object)")
                }
                registrations.append((object, addr))
            }
        }
    }

    /// After it returns no new call of the handler starts; one already running on the listener queue may finish.
    public func remove() {
        for (object, addr) in registrations {
            var a = addr
            AudioObjectRemovePropertyListener(object, &a, Self.listener, data)
        }
        registrations.removeAll()
        context.handler.withLock { $0 = nil }
    }
}
#endif
