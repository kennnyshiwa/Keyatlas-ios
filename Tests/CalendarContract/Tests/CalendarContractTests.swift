import Foundation
import Testing
@testable import CalendarContract

// Every request is intercepted and held until a test explicitly chooses its
// completion order. No live network, real credentials or timing-based replies.
private final class CalendarWire: URLProtocol, @unchecked Sendable {
    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var requests: [URLRequest] = []
        var pending: [Int: CalendarWire] = [:]
    }
    private static let storage = Storage()
    static var requests: [URLRequest] { storage.lock.withLock { storage.requests } }
    static func reset() {
        storage.lock.withLock {
            precondition(storage.pending.isEmpty)
            storage.requests = []
        }
    }
    static func finish(_ index: Int, status: Int = 200, body: String) throws {
        let wire = try #require(storage.lock.withLock { storage.pending.removeValue(forKey: index) })
        let response = HTTPURLResponse(url: wire.request.url!, statusCode: status, httpVersion: nil,
            headerFields: ["Content-Type": "application/json", "Cache-Control": "public, max-age=3600"])!
        wire.client?.urlProtocol(wire, didReceive: response, cacheStoragePolicy: .allowed)
        wire.client?.urlProtocol(wire, didLoad: Data(body.utf8))
        wire.client?.urlProtocolDidFinishLoading(wire)
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.storage.lock.withLock {
            let index = Self.storage.requests.count
            Self.storage.requests.append(request)
            Self.storage.pending[index] = self
        }
    }
    override func stopLoading() {}
}

@Suite(.serialized)
@MainActor
struct CalendarContractTests {
    let api: APIClient
    let cache: URLCache
    init() {
        CalendarWire.reset()
        KeychainService.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CalendarWire.self]
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        cache = URLCache(memoryCapacity: 1024 * 1024, diskCapacity: 0)
        config.urlCache = cache
        api = APIClient(session: URLSession(configuration: config))
    }
    func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
    func model(_ now: String = "2026-09-15T12:00:00Z") -> CalendarViewModel {
        CalendarViewModel(api: api, now: date(now))
    }
    func waitForRequest(_ count: Int) async throws {
        // A bounded timeout is only a failure guard; ordering is explicitly held.
        for _ in 0..<400 {
            if CalendarWire.requests.count >= count { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw RequestTimeout()
    }
    struct RequestTimeout: Error {}
    func checkRequest(_ index: Int, month: Int, year: Int) throws {
        let request = try #require(CalendarWire.requests.indices.contains(index) ? CalendarWire.requests[index] : nil)
        let url = try #require(request.url)
        #expect(url.scheme == "https")
        #expect(url.host == "keyatlas.io")
        #expect(url.path == "/api/v1/calendar")
        #expect(request.httpMethod == "GET")
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        #expect(query.count == 2)
        #expect(Set(query) == Set([URLQueryItem(name: "month", value: String(month)), URLQueryItem(name: "year", value: String(year))]))
        #expect(request.httpBody == nil)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request.httpShouldHandleCookies == false)
        #expect(request.cachePolicy == .reloadIgnoringLocalAndRemoteCacheData)
        #expect(request.value(forHTTPHeaderField: "Cache-Control") == "no-store")
    }
    func response(_ id: String = "fixture", date: String = "2026-09-01", empty: Bool = false) -> String {
        let event = """
        {"id":"\(id)","title":"Fixture","slug":"fixture","type":"gb_start","date":"\(date)","status":"GROUP_BUY","hero_image_url":"https://example.invalid/event.png","category":"KEYCAPS"}
        """
        let quarters = (1...6).map { index in
            """
            {"quarter":"Q\((index - 1) % 4 + 1) \(2026 + (index - 1) / 4)","projects":[{"id":"\(id)-\(index)","slug":"fixture-\(index)","title":"Delivery","status":"PRODUCTION","hero_image_url":"https://example.invalid/delivery.png"}]}
            """
        }.joined(separator: ",")
        return "{\"events\":[\(empty ? "" : event)],\"deliveries\":[\(quarters)]}"
    }
    func load(_ model: CalendarViewModel, body: String, status: Int = 200) async throws {
        let index = CalendarWire.requests.count
        let task = Task { await model.loadCalendar() }
        try await waitForRequest(index + 1)
        try CalendarWire.finish(index, status: status, body: body)
        await task.value
    }

    @Test(arguments: ["2026-12-31T23:30:00-08:00", "2027-01-01T13:30:00+14:00"])
    func initialLoadUsesUTCAtYearBoundary(now: String) async throws {
        let model = model(now)
        try await load(model, body: response(empty: true))
        let january = now.hasSuffix("-08:00")
        try checkRequest(0, month: january ? 1 : 12, year: january ? 2027 : 2026)
        #expect(model.selectedMonth == date(january ? "2027-01-01T00:00:00Z" : "2026-12-01T00:00:00Z"))
        #expect(!model.isLoading)
        #expect(model.error == nil)
    }

    @Test func everyArrowFetchesAndDecemberJanuaryRolloverIsReversible() async throws {
        let model = model("2026-12-31T12:00:00Z")
        try await load(model, body: response("december", date: "2026-12-31"))
        try checkRequest(0, month: 12, year: 2026)
        for (index, offset, month, year) in [(1, 1, 1, 2027), (2, -1, 12, 2026), (3, -1, 11, 2026)] {
            let task = Task { await model.moveMonth(by: offset) }
            try await waitForRequest(index + 1)
            try checkRequest(index, month: month, year: year)
            #expect(model.isLoading)
            #expect(model.events.isEmpty)
            #expect(model.selectedDate == model.selectedMonth)
            try CalendarWire.finish(index, body: response(empty: true))
            await task.value
            #expect(!model.isLoading)
        }
        #expect(CalendarWire.requests.count == 4)
    }

    @Test func emptyJanuaryKeepsSixDeliveryQuartersAndCanNavigateOut() async throws {
        let model = model("2027-01-01T00:00:00Z")
        try await load(model, body: response("january", empty: true))
        #expect(model.events.isEmpty)
        #expect(model.eventsForSelectedMonth.isEmpty)
        #expect(model.deliveries.count == 6)
        #expect(model.deliveries.first?.projects.first?.id == "january-1")
        #expect(model.deliveries.first?.projects.first?.heroImageUrl == "https://example.invalid/delivery.png")
        let task = Task { await model.moveMonth(by: -1) }
        try await waitForRequest(2)
        try checkRequest(1, month: 12, year: 2026)
        try CalendarWire.finish(1, body: response("december", date: "2026-12-01"))
        await task.value
        #expect(model.eventsForSelectedMonth.map(\.id) == ["december"])
        #expect(model.eventsForSelectedDate.map(\.id) == ["december"])
        #expect(model.deliveries.first?.projects.first?.id == "december-1")
        #expect(model.error == nil)
    }

    @Test(arguments: [false, true], [false, true])
    func staleSuccessOrFailureCannotReplaceNewerSuccess(sameMonth: Bool, oldFails: Bool) async throws {
        let model = model()
        let old = Task { await model.loadCalendar() }
        try await waitForRequest(1)
        let latest = Task {
            if sameMonth { await model.loadCalendar() } else { await model.moveMonth(by: 1) }
        }
        try await waitForRequest(2)
        try checkRequest(1, month: sameMonth ? 9 : 10, year: 2026)
        try CalendarWire.finish(1, body: response("latest"))
        await latest.value
        #expect(!model.isLoading)
        try CalendarWire.finish(0, status: oldFails ? 500 : 200, body: oldFails ? "{\"message\":\"stale error\"}" : response("old"))
        await old.value
        #expect(model.events.map(\.id) == ["latest"])
        #expect(model.deliveries.first?.projects.first?.id == "latest-1")
        #expect(model.error == nil)
        #expect(!model.isLoading)
    }

    @Test(arguments: [false, true], [false, true])
    func staleCompletionCannotStopLatestLoading(sameMonth: Bool, oldFails: Bool) async throws {
        let model = model()
        let old = Task { await model.loadCalendar() }
        try await waitForRequest(1)
        let latest = Task {
            if sameMonth { await model.loadCalendar() } else { await model.moveMonth(by: 1) }
        }
        try await waitForRequest(2)
        try CalendarWire.finish(0, status: oldFails ? 500 : 200, body: oldFails ? "{\"message\":\"stale\"}" : response("old"))
        await old.value
        #expect(model.isLoading)
        #expect(model.error == nil)
        #expect(model.events.isEmpty)
        #expect(model.deliveries.isEmpty)
        try CalendarWire.finish(1, body: response("latest"))
        await latest.value
        #expect(!model.isLoading)
        #expect(model.events.first?.id == "latest")
    }

    @Test(arguments: [false, true])
    func latestErrorSurvivesAnOlderCompletion(oldFails: Bool) async throws {
        let model = model()
        let old = Task { await model.loadCalendar() }
        try await waitForRequest(1)
        let latest = Task { await model.loadCalendar() }
        try await waitForRequest(2)
        try CalendarWire.finish(1, status: 500, body: "{\"message\":\"latest error\"}")
        await latest.value
        try CalendarWire.finish(0, status: oldFails ? 500 : 200, body: oldFails ? "{\"message\":\"old error\"}" : response("old"))
        await old.value
        #expect(model.error == "latest error")
        #expect(model.events.isEmpty)
        #expect(model.deliveries.isEmpty)
        #expect(!model.isLoading)
    }

    @Test func returningToSameMonthStillFencesFirstVisit() async throws {
        let model = model()
        let september = Task { await model.loadCalendar() }
        try await waitForRequest(1)
        let october = Task { await model.moveMonth(by: 1) }
        try await waitForRequest(2)
        let septemberAgain = Task { await model.moveMonth(by: -1) }
        try await waitForRequest(3)
        try checkRequest(0, month: 9, year: 2026)
        try checkRequest(1, month: 10, year: 2026)
        try checkRequest(2, month: 9, year: 2026)
        try CalendarWire.finish(2, body: response("return"))
        await septemberAgain.value
        try CalendarWire.finish(0, body: response("first"))
        await september.value
        try CalendarWire.finish(1, status: 500, body: "{\"message\":\"old October\"}")
        await october.value
        #expect(model.events.map(\.id) == ["return"])
        #expect(model.deliveries.first?.projects.first?.id == "return-1")
        #expect(model.error == nil)
        #expect(!model.isLoading)
    }

    @Test func retryAndPullRefreshReissueSelectedMonthAndBypassCache() async throws {
        let model = model("2026-11-01T00:00:00Z")
        try await load(model, body: "{\"message\":\"Try again\"}", status: 503)
        #expect(model.error == "Try again")
        #expect(!model.isLoading)
        let retry = Task { await model.loadCalendar() } // ErrorView retry closure
        try await waitForRequest(2)
        #expect(model.error == nil)
        #expect(model.isLoading)
        try CalendarWire.finish(1, body: response("retry", date: "2026-11-01"))
        await retry.value
        let request = CalendarWire.requests[1]
        let cached = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
            headerFields: ["Cache-Control": "public, max-age=3600"])!
        cache.storeCachedResponse(CachedURLResponse(response: cached, data: Data(response("cached").utf8)), for: request)
        // Same production entry point wired by .refreshable, with deliberately
        // cacheable HTTP data available. A real new request must still be captured.
        try await load(model, body: response("refresh", date: "2026-11-01"))
        for index in 0..<3 { try checkRequest(index, month: 11, year: 2026) }
        #expect(CalendarWire.requests.count == 3)
        #expect(model.eventsForSelectedDate.map(\.id) == ["refresh"])
        #expect(model.deliveries.first?.projects.first?.id == "refresh-1")
        #expect(model.error == nil)
        #expect(!model.isLoading)
    }

    @Test func UTCFilteringDateOnlyFractionalAndOffsetBoundaries() async throws {
        let model = model("2027-01-01T00:30:00Z")
        let body = """
        {"events":[
          {"id":"day","title":"Day","date":"2027-01-01","hero_image_url":"https://example.invalid/day.png"},
          {"id":"fraction","title":"Fraction","date":"2027-01-01T00:00:00.123Z"},
          {"id":"offset","title":"Offset","date":"2026-12-31T20:00:00-05:00"},
          {"id":"prior","title":"Prior","date":"2026-12-31T23:59:59Z"},
          {"id":"next","title":"Next","date":"2027-02-01T00:00:00Z"},
          {"id":"invalid","title":"Invalid","date":"not a date"}
        ],"deliveries":[]}
        """
        try await load(model, body: body)
        #expect(model.eventsForSelectedMonth.map(\.id) == ["day", "fraction", "offset"])
        #expect(model.eventsForSelectedDate.map(\.id) == ["day", "fraction", "offset"])
        #expect(model.events.first?.heroImageUrl == "https://example.invalid/day.png")
        #expect(model.hasEvents(on: date("2027-01-01T23:59:59Z")))
        #expect(!model.hasEvents(on: date("2026-12-31T23:59:59Z")))
        #expect(!model.hasEvents(on: date("2027-01-02T00:00:00Z")))
        #expect(model.monthTitle().contains("2027"))
        #expect(model.selectedDateTitle().contains("2027"))
        #expect(CalendarViewModel.utcCalendar.timeZone.secondsFromGMT() == 0)
        #expect(CalendarViewModel.utcCalendar.firstWeekday == 2)
    }

    @Test func missingArraysClearPreviousDataAndMalformedResponseUsesExistingError() async throws {
        let model = model()
        try await load(model, body: response())
        #expect(!model.events.isEmpty)
        #expect(!model.deliveries.isEmpty)
        try await load(model, body: "{}")
        #expect(model.events.isEmpty)
        #expect(model.deliveries.isEmpty)
        try await load(model, body: "{\"events\":42}")
        #expect(model.error != nil)
        #expect(!model.isLoading)
        try await load(model, body: response(empty: true))
        #expect(model.error == nil)
        #expect(model.deliveries.count == 6)
    }
}
