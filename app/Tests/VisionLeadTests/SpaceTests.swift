import XCTest
@testable import VisionLead

final class SpaceTests: XCTestCase {
    func testStartsWithTheFourSpaces() {
        XCTAssertEqual(SpaceList().ids, ["task", "review", "qa", "oncall"])
    }

    func testAddsSlugsAndRefusesDoubles() throws {
        var list = SpaceList()
        let added = try list.add(name: "  Search ")
        XCTAssertEqual(added.id, "search")
        XCTAssertEqual(added.name, "Search")
        XCTAssertEqual(added.symbol, "magnifyingglass")
        XCTAssertThrowsError(try list.add(name: "search")) { XCTAssertEqual($0 as? SpaceError, .taken("search")) }
        XCTAssertThrowsError(try list.add(name: " - ")) { XCTAssertEqual($0 as? SpaceError, .emptyName) }
        XCTAssertEqual(SpaceList.slug("On-call"), "oncall")
        XCTAssertEqual(list.nextSuggestion?.id, "analyze")
    }

    func testRenameKeepsTheId() throws {
        var list = SpaceList()
        try list.rename("qa", to: "Testing")
        XCTAssertEqual(list.space("qa")?.name, "Testing")
        XCTAssertThrowsError(try list.rename("nope", to: "x"))
    }

    func testMovesAndRemoves() throws {
        var list = SpaceList()
        list.move("oncall", by: -10)
        XCTAssertEqual(list.ids.first, "oncall")
        list.move("oncall", by: 1)
        XCTAssertEqual(list.ids, ["task", "oncall", "review", "qa"])
        try list.remove("review")
        XCTAssertEqual(list.ids, ["task", "oncall", "qa"])
        var one = SpaceList([Space.task])
        XCTAssertThrowsError(try one.remove("task")) { XCTAssertEqual($0 as? SpaceError, .lastOne) }
    }

    func testRoundTrips() throws {
        var list = SpaceList()
        try list.add(name: "Analyze")
        let data = try JSONEncoder().encode(list)
        XCTAssertEqual(try JSONDecoder().decode(SpaceList.self, from: data), list)
    }

    func testSessionNames() {
        let ids = SpaceList().ids
        XCTAssertEqual(SessionName.parse("PAY-1287", spaces: ids), .init(space: "task", ref: "PAY-1287"))
        XCTAssertEqual(SessionName.parse("review pay-1312", spaces: ids), .init(space: "review", ref: "PAY-1312"))
        XCTAssertEqual(SessionName.parse("oncall checkout errors", spaces: ids), .init(space: "oncall", ref: "checkout errors"))
        XCTAssertEqual(SessionName.parse("search PAY-1", spaces: ids), .init(space: nil, ref: nil))
        XCTAssertEqual(SessionName.parse("search PAY-1", spaces: ids + ["search"]), .init(space: "search", ref: "PAY-1"))
        XCTAssertEqual(SessionName.parse(nil, spaces: ids), .init(space: nil, ref: nil))
        XCTAssertEqual(SessionName.parse("tidy up", spaces: ids), .init(space: nil, ref: nil))
        XCTAssertEqual(SessionName.make(space: "qa", ref: " PAY-1298 "), "qa PAY-1298")
    }
}
