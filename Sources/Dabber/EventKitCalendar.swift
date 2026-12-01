import DabberCore
import EventKit

struct EventKitCalendar: CalendarSource {
    func events(from start: Date, to end: Date) async -> [CalendarEvent] {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            break
        case .notDetermined:
            guard (try? await EKEventStore().requestFullAccessToEvents()) == true else { return [] }
        default:
            return []
        }
        let store = EKEventStore()
        let off = Self.disabledInCalendarApp()
        let calendars = store.calendars(for: .event).filter { !off.contains($0.calendarIdentifier) }
        guard !calendars.isEmpty else { return [] }
        return store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: calendars)).map { e in
            CalendarEvent(
                title: e.title ?? "", calendar: e.calendar?.title ?? "", start: e.startDate, end: e.endDate, isAllDay: e.isAllDay,
                isDeclined: e.attendees?.first { $0.isCurrentUser }?.participantStatus == .declined)
        }
    }

    /// Calendars unchecked in the Calendar app's sidebar. EventKit has no API for that checkbox; Calendar keeps it
    /// in its own preferences, `DisabledCalendars` → `MainWindow`, as calendar identifiers.
    private static func disabledInCalendarApp() -> Set<String> {
        let prefs = UserDefaults(suiteName: "com.apple.iCal")?.dictionary(forKey: "DisabledCalendars")
        return Set(prefs?["MainWindow"] as? [String] ?? [])
    }
}
