import Foundation

/// Wann Nachrichten automatisch abgeholt werden.
/// Standard: .onDemand (nur manuell/Refresh).
enum SyncSchedule: String, CaseIterable, Identifiable, Codable {
    case onDemand
    case every10Minutes
    case everyHour
    case every6Hours
    case fixedTimes

    var id: String { rawValue }

    var title: String {
        switch self {
        case .onDemand:       return "On Demand (nur beim Ziehen nach unten)"
        case .every10Minutes: return "Alle 10 Minuten"
        case .everyHour:      return "Jede Stunde"
        case .every6Hours:    return "Alle 6 Stunden"
        case .fixedTimes:     return "Feste Uhrzeiten"
        }
    }

    var intervalSeconds: TimeInterval? {
        switch self {
        case .onDemand:       return nil
        case .every10Minutes: return 10 * 60
        case .everyHour:      return 60 * 60
        case .every6Hours:    return 6 * 60 * 60
        case .fixedTimes:     return nil
        }
    }
}

enum SyncScheduleStore {
    static let defaults = UserDefaults.standard

    static var schedule: SyncSchedule {
        get {
            let raw = defaults.string(forKey: AppConstants.UserDefaultsKeys.syncSchedule) ?? ""
            return SyncSchedule(rawValue: raw) ?? .onDemand
        }
        set { defaults.set(newValue.rawValue, forKey: AppConstants.UserDefaultsKeys.syncSchedule) }
    }

    /// Stunden (0-23) für feste Uhrzeiten.
    static var fixedHours: [Int] {
        get {
            let arr = defaults.array(forKey: AppConstants.UserDefaultsKeys.syncFixedHours) as? [Int]
            return (arr ?? [8, 12, 18]).sorted()
        }
        set { defaults.set(Array(Set(newValue)).sorted(), forKey: AppConstants.UserDefaultsKeys.syncFixedHours) }
    }

    /// Nächster geplanter Zeitpunkt für feste Uhrzeiten (lokal).
    static func nextFixedDate(from now: Date = Date(), calendar: Calendar = .current) -> Date? {
        let hours = fixedHours
        guard !hours.isEmpty else { return nil }
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: now)
        for hour in hours {
            var next = comps
            next.hour = hour
            next.minute = 0
            next.second = 0
            if let date = calendar.date(from: next), date > now {
                return date
            }
        }
        // Morgen erste Uhrzeit
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) else { return nil }
        var next = calendar.dateComponents([.year, .month, .day], from: tomorrow)
        next.hour = hours[0]
        next.minute = 0
        next.second = 0
        return calendar.date(from: next)
    }
}
