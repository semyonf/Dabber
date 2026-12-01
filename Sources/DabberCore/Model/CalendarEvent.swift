import Foundation

public struct CalendarEvent: Equatable, Sendable {
    public static let lookahead: TimeInterval = 15 * 60

    public let title: String
    /// Name of the calendar the event belongs to; it goes before the title in the recording's name.
    public let calendar: String
    public let start: Date
    public let end: Date
    public let isAllDay: Bool
    /// You declined the invitation: you will not be there, so there is nothing to record.
    public let isDeclined: Bool

    public init(
        title: String, calendar: String = "", start: Date, end: Date, isAllDay: Bool = false, isDeclined: Bool = false
    ) {
        self.title = title
        self.calendar = calendar
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.isDeclined = isDeclined
    }

    /// The event going on right now, the one that started last if they overlap. Any timed event counts, even one
    /// without other people: a false alarm costs a glance, a missed call is lost. All-day events would keep the
    /// alarm on all day, and declined ones are not attended.
    public static func ongoingMeeting(_ events: [CalendarEvent], at now: Date) -> CalendarEvent? {
        events.filter { !$0.isAllDay && !$0.isDeclined && $0.start <= now && now < $0.end }.max { $0.start < $1.start }
    }

    public static func pickTitle(_ events: [CalendarEvent], at now: Date) -> String {
        let candidates = events.filter {
            !$0.isAllDay && $0.end > now && $0.start <= now.addingTimeInterval(lookahead) && !$0.trimmedTitle.isEmpty
        }
        let closest = candidates.min { abs($0.start.timeIntervalSince(now)) < abs($1.start.timeIntervalSince(now)) }
        guard let closest else { return "" }
        let cal = closest.calendar.trimmingCharacters(in: .whitespacesAndNewlines)
        return cal.isEmpty ? closest.trimmedTitle : cal + " - " + closest.trimmedTitle
    }

    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
}

public protocol CalendarSource: Sendable {
    func events(from start: Date, to end: Date) async -> [CalendarEvent]
}

public struct NoCalendar: CalendarSource {
    public init() {}
    public func events(from start: Date, to end: Date) async -> [CalendarEvent] { [] }
}
