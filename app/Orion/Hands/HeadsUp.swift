import Foundation

/// Tells the owner, unasked, that something on the calendar is about to start. It never asks for calendar
/// access itself, and says each event once.
final class HeadsUp {
    static let offKey = "headsUpOff"
    static let lead: TimeInterval = 10 * 60

    struct Alert: Equatable { let line: String; let aloud: Bool }

    private let store: any EventStoring
    private let isOn: () -> Bool
    private let isBusy: () -> Bool
    private let now: () -> Date
    private let calendar: Calendar
    private let alert: (Alert) -> Void
    private var said: [String: Date] = [:]
    private var loop: Task<Void, Never>?

    init(store: any EventStoring, isOn: @escaping () -> Bool = { !UserDefaults.standard.bool(forKey: HeadsUp.offKey) },
         isBusy: @escaping () -> Bool = { false }, now: @escaping () -> Date = Date.init, calendar: Calendar = .current,
         alert: @escaping (Alert) -> Void) {
        self.store = store
        self.isOn = isOn
        self.isBusy = isBusy
        self.now = now
        self.calendar = calendar
        self.alert = alert
    }

    func start() {
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.check()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    func check() async {
        // Busy: the owner is talking with Orion, so the next look, half a minute on, says it.
        guard isOn(), !isBusy(), await store.access(.events) == .granted else { return }
        let t = now()
        said = said.filter { $0.value > t.addingTimeInterval(-3600) }
        guard let events = try? store.events(from: t, to: t.addingTimeInterval(Self.lead)) else { return }
        let next = events.filter { !$0.allDay && $0.start > t && said[Self.key($0)] == nil }
        guard !next.isEmpty else { return }
        for e in next { said[Self.key(e)] = e.start }
        // Not out loud at night or in the middle of something else on the calendar.
        let hour = calendar.component(.hour, from: t)
        let inSomething = events.contains { !$0.allDay && $0.start <= t }
        alert(Alert(line: Self.line(next, at: t), aloud: (8..<23).contains(hour) && !inSomething))
    }

    private static func key(_ e: EventInfo) -> String { "\(e.start.timeIntervalSince1970)|\(e.title)" }

    static func line(_ events: [EventInfo], at t: Date) -> String {
        let first = events[0]
        let minutes = max(1, Int((first.start.timeIntervalSince(t) / 60).rounded()))
        let title = first.title.isEmpty ? "Something on your calendar" : String(CardRows.escape(first.title).prefix(80))
        var line = "Heads up: \(title) starts in \(minutes) minute\(minutes == 1 ? "" : "s")"
        // A place, not a meeting link.
        if let place = first.location, !place.isEmpty, !place.contains("://") {
            line += ", at \(CardRows.escape(String(place.prefix { $0 != "\n" }.prefix(60))))"
        }
        line += "."
        if events.count > 1 { line += " \(events.count - 1) more right after." }
        return line
    }
}
