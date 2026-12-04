import Foundation

package enum PulseInvitation {
    package static func modes(hour: Int, recent: [Mode]) -> [Mode] {
        let contextual: [Mode]
        switch hour {
        case 9..<12: contextual = [.forYou, .favorites, .discover, .rediscover]
        case 12..<18: contextual = [.discover, .forYou, .rediscover, .favorites]
        default: contextual = [.rediscover, .favorites, .forYou, .discover]
        }
        return contextual.filter { !recent.contains($0) } + contextual.filter { recent.contains($0) }
    }

    package static func nextDate(after now: Date, lastScheduled: Date?, listeningHours: [Int],
                         calendar: Calendar = .autoupdatingCurrent) -> Date {
        let hours = (9...20).map { hour in (hour, listeningHours.filter { $0 == hour }.count) }
        let hour = hours.max { a, b in a.1 == b.1 ? abs(a.0 - 17) > abs(b.0 - 17) : a.1 < b.1 }?.0 ?? 17
        var earliest = now.addingTimeInterval(30 * 60)
        if let lastScheduled, let nextDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: lastScheduled)) {
            earliest = max(earliest, nextDay)
        }
        return calendar.nextDate(after: earliest, matching: DateComponents(hour: hour, minute: 30),
            matchingPolicy: .nextTime) ?? earliest.addingTimeInterval(3600)
    }
}
