@preconcurrency import EventKit
import Foundation
import NemoCore

/// Read-only `calendar.upcoming_events` for remote requests. Reads only when Calendar access is ALREADY fully
/// granted: a remote request never triggers the macOS permission prompt and never works around TCC.
final class CalendarRemoteExecutor: RemoteCapabilityExecutor {
    static let name = "calendar.upcoming_events"
    let capabilities = [RemoteCapability(
        name: CalendarRemoteExecutor.name,
        description: "Upcoming events from the user's Mac calendars (title, start, end, all-day, location, calendar).",
        inputSchema: Data(#"{"type":"object","properties":{"days":{"type":"integer","minimum":1,"maximum":14},"limit":{"type":"integer","minimum":1,"maximum":50}},"additionalProperties":false}"#.utf8))]

    func execute(_ invocation: RemoteInvocation) async -> RemoteResult {
        guard invocation.capability == Self.name else { return .failure(.unknownCapability) }
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return .failure(.permissionDenied("Calendar")) }
        let args = (try? JSONSerialization.jsonObject(with: invocation.arguments)) as? [String: Any] ?? [:]
        let days = min(max(args["days"] as? Int ?? 1, 1), 14)
        let limit = min(max(args["limit"] as? Int ?? 20, 1), 50)
        let store = await MainActor.run { AgendaStore.shared.store }
        if Task.isCancelled { return .failure(.cancelled) }
        let start = Date(), end = start.addingTimeInterval(Double(days) * 86_400)
        let events = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
            .sorted { $0.startDate < $1.startDate }.prefix(limit)
        let iso = ISO8601DateFormatter()
        let rows: [[String: Any]] = events.map { event in
            var row: [String: Any] = ["title": event.title ?? "", "start": iso.string(from: event.startDate),
                                      "end": iso.string(from: event.endDate), "all_day": event.isAllDay,
                                      "calendar": event.calendar?.title ?? ""]
            if let location = event.location, !location.isEmpty { row["location"] = location }
            return row
        }
        guard let data = try? JSONSerialization.data(withJSONObject: ["events": rows, "days": days]) else {
            return .failure(RemoteFailure("internal", "Could not encode events"))
        }
        return .success(data)
    }
}
