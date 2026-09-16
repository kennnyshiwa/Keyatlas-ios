import Foundation

@MainActor
@Observable
final class CalendarViewModel {
    private(set) var events: [CalendarEvent] = []
    private(set) var deliveries: [DeliveryQuarter] = []
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var selectedMonth: Date
    var selectedDate: Date

    // The endpoint uses UTC Gregorian months. Use the same calendar for the
    // selection, grid, date labels and event membership, regardless of device zone.
    static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.firstWeekday = 2 // Monday, matching the grid's weekday headings.
        return calendar
    }()

    private let api: APIClient
    private var requestID = UUID()

    init(api: APIClient = .shared, now: Date = Date()) {
        self.api = api
        selectedMonth = Self.utcCalendar.dateInterval(of: .month, for: now)!.start
        selectedDate = Self.utcCalendar.startOfDay(for: now)
    }

    // Initial load, retry and pull-to-refresh always reach the endpoint; no month
    // cache. APIClient also bypasses URLCache for calendar requests.
    func loadCalendar() async {
        let id = UUID()
        requestID = id
        let calendar = Self.utcCalendar
        let query = [
            "month": String(calendar.component(.month, from: selectedMonth)),
            "year": String(calendar.component(.year, from: selectedMonth)),
        ]
        isLoading = true
        error = nil
        // Never enqueue a separate loading reset: it could run after a new load.
        defer { if requestID == id { isLoading = false } }

        do {
            let response: CalendarResponse = try await api.request(path: "/api/v1/calendar", query: query)
            guard requestID == id else { return }
            events = response.events ?? []
            deliveries = response.deliveries ?? []
        } catch {
            guard requestID == id else { return }
            self.error = error.localizedDescription
        }
    }

    var eventsForSelectedMonth: [CalendarEvent] {
        let calendar = Self.utcCalendar
        return events.filter { event in
            guard let date = parseDate(event.date) else { return false }
            return calendar.isDate(date, equalTo: selectedMonth, toGranularity: .month)
        }
    }

    var eventsForSelectedDate: [CalendarEvent] {
        let calendar = Self.utcCalendar
        return eventsForSelectedMonth.filter { event in
            guard let date = parseDate(event.date) else { return false }
            return calendar.isDate(date, inSameDayAs: selectedDate)
        }
        .sorted {
            (parseDate($0.date) ?? .distantPast) < (parseDate($1.date) ?? .distantPast)
        }
    }

    func hasEvents(on day: Date) -> Bool {
        let calendar = Self.utcCalendar
        return eventsForSelectedMonth.contains { event in
            guard let date = parseDate(event.date) else { return false }
            return calendar.isDate(date, inSameDayAs: day)
        }
    }

    func moveMonth(by offset: Int) async {
        if let moved = Self.utcCalendar.date(byAdding: .month, value: offset, to: selectedMonth) {
            selectedMonth = moved
            selectedDate = moved
            events = []
            // loadCalendar establishes a new generation before its first suspension.
            await loadCalendar()
        }
    }

    func monthTitle() -> String {
        let f = DateFormatter()
        f.calendar = Self.utcCalendar
        f.timeZone = Self.utcCalendar.timeZone
        f.dateFormat = "LLLL yyyy"
        return f.string(from: selectedMonth)
    }

    func selectedDateTitle() -> String {
        let f = DateFormatter()
        f.calendar = Self.utcCalendar
        f.timeZone = Self.utcCalendar.timeZone
        f.dateStyle = .medium
        return f.string(from: selectedDate)
    }

    func parseDate(_ string: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = Self.utcCalendar.timeZone
        formatter.formatOptions = [.withFullDate]
        if let date = formatter.date(from: string), string.count == 10 { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: string) ?? ISO8601DateFormatter().date(from: string)
    }
}
