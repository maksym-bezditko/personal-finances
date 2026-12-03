import Foundation
import Testing
@testable import PersonalFinances

struct SyncCodecTests {
    /// What the app writes and what Firestore hands back (NSNumbers, any key order) must fingerprint the same,
    /// otherwise devices would re-upload the same data forever.
    @Test func hashIgnoresKeyOrderAndNumberBoxing() {
        let local: [String: Any] = ["amount": "-845.2", "date": Int64(1_764_000_000_123), "flowLocked": false, "mcc": 5411]
        let remote: [String: Any] = [
            "mcc": NSNumber(value: Int64(5411)), "flowLocked": NSNumber(value: false),
            "date": NSNumber(value: Int64(1_764_000_000_123)), "amount": "-845.2",
        ]
        #expect(SyncCodec.hash(local) == SyncCodec.hash(remote))
    }

    @Test func boolAndNumberAreDifferent() {
        #expect(SyncCodec.hash(["x": true]) != SyncCodec.hash(["x": 1]))
    }

    @Test func nestedArraysAreOrdered() {
        let a: [String: Any] = ["entries": [["note": "a"], ["note": "b"]]]
        let b: [String: Any] = ["entries": [["note": "b"], ["note": "a"]]]
        #expect(SyncCodec.hash(a) != SyncCodec.hash(b))
    }

    @Test func moneyAndDatesRoundTripExactly() {
        let amount = Decimal(string: "4990.01")!
        #expect(SyncCodec.money(SyncCodec.money(amount)) == amount)
        let date = Date(timeIntervalSince1970: 1_764_000_000.123)
        let back = SyncCodec.date(NSNumber(value: SyncCodec.date(date)))!
        #expect(SyncCodec.date(back) == SyncCodec.date(date))
    }

    @Test func monobankIdsBecomeValidDocumentIds() {
        #expect(SyncCodec.documentId("mono-ab/c+d=") == "mono-ab_c+d=")
        #expect(!SyncCodec.documentId("").isEmpty)
    }
}
