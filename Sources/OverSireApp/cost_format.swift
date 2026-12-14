import Foundation
import OverSireCore

/// The text of money, rates and tokens on the price views. USD only.
enum CostFormat {
    private static func grouped(_ v: Double) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.numberStyle = .decimal
        f.usesGroupingSeparator = true
        f.groupingSeparator = ","
        f.maximumFractionDigits = 0
        return f.string(from: NSNumber(value: v.rounded())) ?? String(Int(v.rounded()))
    }

    /// "$6,610" from 1,000, "$200" for a whole value, else "$6.59". "<$0.01" for a value below one cent that is not 0.
    static func usd(_ v: Double) -> String {
        if v == 0 { return "$0" }
        if v > 0, v < 0.01 { return "<$0.01" }
        if abs(v) >= 1000 { return "$" + grouped(v) }
        if abs(v - v.rounded()) < 0.005 { return "$" + String(Int(v.rounded())) }
        return String(format: "$%.2f", v)
    }

    /// The estimated cost. A provisional value has "≈ " before it.
    static func cost(_ c: UsageCost) -> String { (c.provisional ? "≈ " : "") + usd(c.usd) }

    /// The factor of a subscription: "× 0.030".
    static func factor(_ f: Double) -> String { String(format: "× %.3f", f) }

    /// A share as a percent: 0.0302572 gives "3.0%".
    static func percent(_ f: Double) -> String { String(format: "%.1f%%", f * 100) }

    /// A rate in USD for each 1M tokens, with 2 to 6 decimals: "4.00", "0.025".
    static func rate(_ v: Double) -> String {
        var s = String(format: "%.6f", v)
        while s.hasSuffix("0"), s.split(separator: ".").last.map({ $0.count > 2 }) ?? false { s.removeLast() }
        return s
    }

    /// A rate with a dollar sign and no extra zeros: "$4", "$0.15".
    static func rateShort(_ v: Double) -> String {
        var s = String(format: "%.6f", v)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return "$" + s
    }

    /// "18.2B", "0.4B" from 100M, "12.5M", "3.2K".
    static func tokens(_ n: Int) -> String {
        let v = Double(n)
        if v >= 1e8 { return String(format: "%.1fB", v / 1e9) }
        if v >= 1e6 { return String(format: "%.1fM", v / 1e6) }
        if v >= 1e3 { return String(format: "%.1fK", v / 1e3) }
        return String(n)
    }

    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// "Nov 1, 2026" from "2026-11-01". The text comes back when it is not a day.
    static func day(_ s: String) -> String {
        let p = s.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3, (1...12).contains(p[1]) else { return s }
        return "\(months[p[1] - 1]) \(p[2]), \(p[0])"
    }

    /// "Jan 3" for a time in the zone of home.
    static func monthDay(_ d: Date, zone: String) -> String {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: zone) ?? .current
        let p = c.dateComponents([.month, .day], from: d)
        return "\(months[(p.month ?? 1) - 1]) \(p.day ?? 1)"
    }

    /// True for a real day, `YYYY-MM-DD`.
    static func validDay(_ s: String) -> Bool {
        let parts = s.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.map(\.count) == [4, 2, 2], parts.allSatisfy({ $0.allSatisfy(\.isASCII) }) else { return false }
        let p = parts.compactMap { Int($0) }
        guard p.count == 3, (1...12).contains(p[1]), p[2] >= 1 else { return false }
        let leap = (p[0] % 4 == 0 && p[0] % 100 != 0) || p[0] % 400 == 0
        return p[2] <= [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][p[1] - 1]
    }

    /// "3rd", "21st", "12th".
    static func ordinal(_ n: Int) -> String {
        let tail = n % 100 >= 11 && n % 100 <= 13 ? "th" : (["th", "st", "nd", "rd"][n % 10 < 4 ? n % 10 : 0])
        return "\(n)\(tail)"
    }

    /// The day of a time in the zone of home, `YYYY-MM-DD`.
    static func isoDay(_ d: Date, zone: String) -> String {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: zone) ?? .current
        let p = c.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", p.year ?? 1970, p.month ?? 1, p.day ?? 1)
    }
}
