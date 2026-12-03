import Foundation
import CryptoKit

/// Converts local values to Firestore-friendly fields and back, and fingerprints documents
/// so the sync engine can tell "already have this" from "changed".
///
/// Everything is stored losslessly: money as decimal strings, dates as integer milliseconds.
enum SyncCodec {
    // MARK: Values

    static func money(_ value: Decimal) -> String { "\(value)" }

    static func money(_ value: Any?) -> Decimal? {
        switch value {
        case let string as String: Decimal(string: string, locale: Locale(identifier: "en_US_POSIX"))
        case let number as NSNumber: number.decimalValue
        default: nil
        }
    }

    static func date(_ value: Date) -> Int64 { Int64((value.timeIntervalSince1970 * 1000).rounded()) }

    static func date(_ value: Any?) -> Date? {
        guard let number = value as? NSNumber else { return nil }
        return Date(timeIntervalSince1970: Double(number.int64Value) / 1000)
    }

    static func int(_ value: Any?) -> Int? { (value as? NSNumber)?.intValue }

    static func bool(_ value: Any?) -> Bool? { (value as? NSNumber)?.boolValue }

    static func string(_ value: Any?) -> String? { value as? String }

    // MARK: Document ids

    /// Firestore document ids can't contain "/" (Monobank ids are base64 and sometimes do).
    static func documentId(_ raw: String) -> String {
        let cleaned = raw.replacingOccurrences(of: "/", with: "_")
        return cleaned.isEmpty || cleaned == "." || cleaned == ".." ? "_\(cleaned)" : cleaned
    }

    // MARK: Fingerprints

    /// Stable fingerprint of a document's fields (key order and number boxing don't matter).
    static func hash(_ fields: [String: Any]) -> String {
        let digest = SHA256.hash(data: Data(canonical(fields).utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func canonical(_ value: Any) -> String {
        switch value {
        case let dict as [String: Any]:
            let body = dict.keys.sorted().map { "\(quote($0)):\(canonical(dict[$0]!))" }.joined(separator: ",")
            return "{\(body)}"
        case let array as [Any]:
            return "[" + array.map(canonical).joined(separator: ",") + "]"
        case let string as String:
            return "s" + quote(string)
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }
            return "n\(number.int64Value)"
        case is NSNull:
            return "null"
        default:
            return "?" + quote(String(describing: value))
        }
    }

    private static func quote(_ string: String) -> String {
        "\"" + string.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
