import Foundation

/// A UTC instant with millisecond precision (CONTRACT §1).
///
/// Stored as integer milliseconds so a value that goes server -> disk -> server comes back
/// byte-identical (a `Date` round trip through floating point can drift by one millisecond, which
/// would make idempotent re-pushes look like edits).
public struct Timestamp: Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
    public var millis: Int64

    public init(millis: Int64) { self.millis = millis }

    public init(date: Date) {
        self.millis = Int64((date.timeIntervalSince1970 * 1000).rounded(.down))
    }

    public static var now: Timestamp { Timestamp(date: Date()) }

    public var date: Date { Date(timeIntervalSince1970: Double(millis) / 1000) }

    public static func < (a: Timestamp, b: Timestamp) -> Bool { a.millis < b.millis }

    /// `2026-12-01T16:20:00.123Z`
    public var iso: String {
        let ms = ((millis % 1000) + 1000) % 1000
        let secs = (millis - ms) / 1000
        let days = Self.floorDiv(secs, 86_400)
        let rem = secs - days * 86_400
        let (y, m, d) = Self.civil(fromDays: days)
        let hh = rem / 3600, mm = (rem % 3600) / 60, ss = rem % 60
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ", y, m, d, Int(hh), Int(mm), Int(ss), Int(ms))
    }

    public var description: String { iso }

    /// Accepts `…Z`, `…+00:00`, with or without fractional seconds.
    public static func parse(_ string: String) -> Timestamp? {
        let u = Array(string.utf8)
        var i = 0
        func digits(_ n: Int) -> Int? {
            guard i + n <= u.count else { return nil }
            var v = 0
            for k in 0..<n {
                let c = u[i + k]
                guard c >= 48 && c <= 57 else { return nil }
                v = v * 10 + Int(c - 48)
            }
            i += n
            return v
        }
        func expect(_ ch: UInt8) -> Bool {
            guard i < u.count, u[i] == ch else { return false }
            i += 1
            return true
        }
        guard let y = digits(4), expect(45), let mo = digits(2), expect(45), let d = digits(2) else { return nil }
        guard i < u.count, u[i] == 84 || u[i] == 116 || u[i] == 32 else { return nil }  // T t space
        i += 1
        guard let hh = digits(2), expect(58), let mm = digits(2) else { return nil }
        var ss = 0
        if expect(58) { guard let s = digits(2) else { return nil }; ss = s }
        var ms = 0
        if i < u.count, u[i] == 46 || u[i] == 44 {
            i += 1
            var scale = 100
            var any = false
            while i < u.count, u[i] >= 48, u[i] <= 57 {
                ms += Int(u[i] - 48) * scale
                scale /= 10
                if scale == 0 { scale = 0 }
                any = true
                i += 1
            }
            guard any else { return nil }
            // scale hits 0 after 3 digits; further digits add 0 (truncate).
        }
        var offsetSeconds = 0
        if i < u.count {
            if u[i] == 90 || u[i] == 122 {  // Z
                i += 1
            } else if u[i] == 43 || u[i] == 45 {  // + -
                let sign = u[i] == 45 ? -1 : 1
                i += 1
                guard let oh = digits(2) else { return nil }
                _ = expect(58)
                let om = digits(2) ?? 0
                offsetSeconds = sign * (oh * 3600 + om * 60)
            } else {
                return nil
            }
        }
        guard i == u.count, mo >= 1, mo <= 12, d >= 1, d <= 31, hh < 24, mm < 60, ss < 61 else { return nil }
        let days = daysFromCivil(y, mo, d)
        let secs = days * 86_400 + Int64(hh * 3600 + mm * 60 + ss) - Int64(offsetSeconds)
        return Timestamp(millis: secs * 1000 + Int64(ms))
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let s = try c.decode(String.self)
        guard let t = Timestamp.parse(s) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Bad timestamp \(s)")
        }
        self = t
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(iso)
    }

    // MARK: civil calendar (Howard Hinnant's algorithms)

    static func floorDiv(_ a: Int64, _ b: Int64) -> Int64 {
        let q = a / b
        return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q
    }

    static func daysFromCivil(_ y0: Int, _ m: Int, _ d: Int) -> Int64 {
        let y = Int64(m <= 2 ? y0 - 1 : y0)
        let era = floorDiv(y, 400)
        let yoe = y - era * 400
        let mp = Int64((m + 9) % 12)
        let doy = (153 * mp + 2) / 5 + Int64(d) - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    static func civil(fromDays z0: Int64) -> (Int, Int, Int) {
        let z = z0 + 719_468
        let era = floorDiv(z, 146_097)
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (Int(m <= 2 ? y + 1 : y), Int(m), Int(d))
    }
}
