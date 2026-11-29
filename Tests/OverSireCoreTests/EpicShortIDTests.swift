import XCTest
@testable import OverSireCore

final class EpicShortIDTests: XCTestCase {
    let eng = ProjectRef(account: AccountID(provider: "plane", id: "acme"), id: "4", key: "ENG")
    let ops = ProjectRef(account: AccountID(provider: "plane", id: "acme"), id: "5", key: "OPS")

    func epic(_ id: String, _ title: String = "Epic", key: String? = nil, project: ProjectRef? = nil) -> Epic {
        Epic(id: EpicID(rawValue: id), key: key, title: title, state: .active, url: "https://plane/\(id)", project: project ?? eng)
    }

    func testTailOfUUID() {
        let e = epic("4dc93800-c1e5-4c38-9cb2-49b367bec97f")
        XCTAssertEqual(EpicShortIDs([e])[e], "bec97f")
    }

    func testVendorKeyWins() {
        let e = epic("4dc93800-c1e5-4c38-9cb2-49b367bec97f", key: "ACME-142")
        XCTAssertEqual(EpicShortIDs([e])[e], "ACME-142")
    }

    func testCollisionGrowsOnlyThePair() {
        let a = epic("00000000-0000-4000-8000-00000abec97f")
        let b = epic("00000000-0000-4000-8000-00000bbec97f")
        let c = epic("11111111-1111-4111-8111-111111111111")
        let ids = EpicShortIDs([a, b, c])
        XCTAssertEqual(ids[a], "abec97f")
        XCTAssertEqual(ids[b], "bbec97f")
        XCTAssertEqual(ids[c], "111111")
    }

    func testShortOrNonHexIDStaysWhole() {
        let a = epic("e1"), b = epic("uishots-epic")
        let ids = EpicShortIDs([a, b])
        XCTAssertEqual(ids[a], "e1")
        XCTAssertEqual(ids[b], "uishots-epic")
    }

    func testSameRawIDInTwoProjects() {
        let a = epic("e1", project: eng), b = epic("e1", project: ops)
        let ids = EpicShortIDs([a, b])
        XCTAssertEqual(ids[a], "e1")
        XCTAssertEqual(ids[b], "e1")
    }

    let review = "4dc93800-c1e5-4c38-9cb2-49b367bec97f"

    func testFindOrder() {
        let target = epic(review, "Review desk")
        let decoy = epic("22222222-2222-4222-8222-222222222222", review)
        XCTAssertEqual(EpicShortIDs([]).find(review, in: [decoy, target]), .one(target))
    }

    func testFindTailNeedsFourHex() {
        let e = epic(review, "Review desk")
        let ids = EpicShortIDs([e])
        XCTAssertEqual(ids.find("c97f", in: [e]), .one(e))
        XCTAssertEqual(ids.find("97f", in: [e]), .none)
        XCTAssertEqual(ids.find("bec9x", in: [e]), .none)
    }

    func testFindAmbiguousTail() {
        let a = epic("00000000-0000-4000-8000-00000ac61bea"), b = epic("00000000-0000-4000-8000-00000bc61bea")
        XCTAssertEqual(EpicShortIDs([a, b]).find("c61bea", in: [a, b]), .many([a, b]))
    }

    func testFindByKeyAndTitleNoCase() {
        let a = epic(review, "Review desk", key: "ACME-142")
        let ids = EpicShortIDs([a])
        XCTAssertEqual(ids.find("acme-142", in: [a]), .one(a))
        XCTAssertEqual(ids.find("review DESK", in: [a]), .one(a))
    }
}
