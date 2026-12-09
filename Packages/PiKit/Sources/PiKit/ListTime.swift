import Foundation

/// Der Zeitpunkt einer Nachricht in der Sessionliste, kurz wie in
/// Nachrichten-Apps: heute die Uhrzeit, gestern „Gestern“, in der letzten
/// Woche der Wochentag, sonst das Datum.
public enum ListTime {
    public static func text(_ date: Date, now: Date = Date(),
                            calendar: Calendar = .current,
                            locale: Locale = Locale(identifier: "de_DE")) -> String {
        var cal = calendar
        cal.locale = locale
        let style = Date.FormatStyle(locale: locale, calendar: cal, timeZone: cal.timeZone)
        // Auch Zeitpunkte in der Zukunft (Uhren nicht ganz gleich).
        if cal.isDate(date, inSameDayAs: now) || date > now {
            return date.formatted(style.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        }
        if let yesterday = cal.date(byAdding: .day, value: -1, to: now), cal.isDate(date, inSameDayAs: yesterday) {
            return "Gestern"
        }
        let startToday = cal.startOfDay(for: now)
        if let weekAgo = cal.date(byAdding: .day, value: -6, to: startToday), date >= weekAgo {
            return date.formatted(style.weekday(.wide))
        }
        return date.formatted(style.day(.twoDigits).month(.twoDigits).year(.twoDigits))
    }
}
