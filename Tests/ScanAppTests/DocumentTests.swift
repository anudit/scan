import Foundation
import XCTest
import ScanQuery
@testable import ScanApp

@MainActor final class DocumentTests: XCTestCase {
    private func waitUntilIdle(_ model: DocumentModel) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while model.busy && ContinuousClock.now < deadline { try await Task.sleep(for:.milliseconds(10)) }
        XCTAssertFalse(model.busy)
    }
    func testFailedSortRestoresPreviousViewAndStillLoadsPagesAfter768() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("scan-view-\(UUID().uuidString).csv")
        try ("id,name\n"+(0..<1200).map { "\($0),row\($0)\n" }.joined()).write(to:url,atomically:true,encoding:.utf8)
        defer { try? FileManager.default.removeItem(at:url) }
        let model = DocumentModel(url:url); defer { model.close() }
        model.open(); try await waitUntilIdle(model)
        XCTAssertNil(model.error); XCTAssertEqual(model.rowCount,1200)
        model.state.sorts = [SortKey("missing_column")]
        model.reload(); try await waitUntilIdle(model)
        XCTAssertNotNil(model.error); XCTAssertTrue(model.state.sorts.isEmpty)
        XCTAssertEqual(model.rowCount,1200)
        model.request(3)
        let deadline = ContinuousClock.now + .seconds(10)
        while model.cache.page(3) == nil && ContinuousClock.now < deadline { try await Task.sleep(for:.milliseconds(10)) }
        let page = try XCTUnwrap(model.cache.page(3))
        XCTAssertEqual(page.offset,768); XCTAssertEqual(page.count,256)
        XCTAssertEqual(page.columns[0].first,"768")
    }
    func testJSONValueKeepsKeyOrderAndNumbers() throws {
        let json = try XCTUnwrap(JSONValue(parsing:#" {"z":1.50,"a":[true,null,"\u00e9\ud83d\ude00"],"b c":{}} "#))
        XCTAssertEqual(json.children?.map(\.label),["z","a","b c"])
        XCTAssertEqual(json.pretty(),"{\n  \"z\": 1.50,\n  \"a\": [\n    true,\n    null,\n    \"é😀\"\n  ],\n  \"b c\": {}\n}")
        XCTAssertEqual(JSONTreeView.pathComponent("b c"),#"."b c""#); XCTAssertEqual(JSONTreeView.pathComponent("id"),".id")
        XCTAssertNil(JSONValue(parsing:"42")); XCTAssertNil(JSONValue(parsing:"{'city': Paris}")); XCTAssertNil(JSONValue(parsing:"[1,]"))
    }
    func testSavedViewComputedColumnsRoundTripAndBackwardCompat() throws {
        var state = ViewState()
        state.columns = [Column("a", "BIGINT")]
        state.computed = [ComputedColumn(name: "double_a", expression: "a * 2")]
        let saved = SavedView(state: state, schema: state.columns, widths: [:], heat: [])
        let data = try JSONEncoder().encode(saved)
        let decoded = try JSONDecoder().decode(SavedView.self, from: data)
        XCTAssertEqual(decoded.computed, state.computed)
        let legacyJSON = Data(#"{"filter":"a > 0","sorts":[],"columns":[],"hidden":[],"widths":{},"heat":[]}"#.utf8)
        let legacy = try JSONDecoder().decode(SavedView.self, from: legacyJSON)
        XCTAssertEqual(legacy.filter, "a > 0")
        XCTAssertTrue(legacy.computed.isEmpty)
    }
}
