import XCTest
import Foundation
@testable import ScanEngine

final class LineIndexTests: XCTestCase {
    /// The obvious one-pass reading of the rules: skip lines of only blanks, and end a line before its carriage return.
    private func reference(_ data: [UInt8]) -> (starts: [UInt64], lengths: [UInt32], maxLength: Int) {
        var starts: [UInt64] = [], lengths: [UInt32] = [], maxLength = 0, lineStart = 0
        func finish(_ end: Int) {
            guard data[lineStart..<end].contains(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D }) else { return }
            var stop = end; if stop > lineStart, data[stop - 1] == 0x0D { stop -= 1 }
            starts.append(UInt64(lineStart)); lengths.append(UInt32(stop - lineStart)); maxLength = max(maxLength, stop - lineStart)
        }
        for (i, byte) in data.enumerated() where byte == 0x0A { finish(i); lineStart = i + 1 }
        if lineStart < data.count { finish(data.count) }
        return (starts, lengths, maxLength)
    }
    private func write(_ bytes: [UInt8]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lineindex-\(UUID().uuidString).jsonl")
        try Data(bytes).write(to: url); return url
    }
    private func check(_ bytes: [UInt8], threads: Int, block: Int, file: StaticString = #filePath, line: UInt = #line) throws {
        let url = try write(bytes); defer { try? FileManager.default.removeItem(at: url) }
        let index = try LineIndex(url: url, threads: threads, minRangeBytes: 1, blockBytes: block)
        let expected = reference(bytes)
        XCTAssertEqual(index.starts, expected.starts, "starts, \(threads) threads, block \(block): \(bytes)", file: file, line: line)
        XCTAssertEqual(index.lengths, expected.lengths, "lengths, \(threads) threads, block \(block)", file: file, line: line)
        XCTAssertEqual(index.maxLength, expected.maxLength, file: file, line: line)
    }
    func testEmptyFile() throws {
        let url = try write([]); defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(try LineIndex(url: url).count, 0)
    }
    func testBlankLinesCRLFAndNoTrailingNewline() throws {
        for text in ["{\"a\":1}\n{\"a\":2}\n", "{\"a\":1}\r\n\r\n  \t\n{\"a\":2}", "\n\n\n", "x", "x\r", "x\r\n", "\r\n\r\n", " \n x \n", "a\n\nb\r\n"] {
            for threads in [1, 2, 3, 5, 8] { try check(Array(text.utf8), threads: threads, block: 4) }
        }
    }
    func testRandomFilesMatchTheReferenceAtEveryBorder() throws {
        var generator = SystemRandomNumberGenerator()
        let alphabet: [UInt8] = [0x0A, 0x0A, 0x0D, 0x20, 0x09, 0x61, 0x62, 0x7B]
        for _ in 0..<400 {
            let bytes = (0..<Int.random(in: 0...90, using: &generator)).map { _ in alphabet.randomElement(using: &generator)! }
            try check(bytes, threads: Int.random(in: 1...9, using: &generator), block: Int.random(in: 1...16, using: &generator))
        }
    }
    func testWriteSampleBufferedOutput() throws {
        let lines = (0..<20).map { "{\"i\":\($0),\"s\":\"value-\($0)\"}" }
        let url = try write(Array((lines.joined(separator: "\n") + "\n").utf8))
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("lineindex-sample-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: out) }
        let index = try LineIndex(url: url)
        let written = try index.writeSample(to: out, spread: 4, head: 3, maxRowBytes: 1024, maxBytes: 1024 * 1024)
        let sampledLines = try String(contentsOf: out, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(written, sampledLines.count)
        XCTAssertEqual(Array(sampledLines.prefix(3)), Array(lines.prefix(3)))
        XCTAssertTrue(sampledLines.allSatisfy { lines.contains($0) })
    }
    func testAppendIncrementalAndTruncation() throws {
        let url = try write(Array("{\"a\":1}\n{\"a\":2}".utf8))
        defer { try? FileManager.default.removeItem(at: url) }
        var index = try LineIndex(url: url)
        XCTAssertEqual(index.count, 2)
        XCTAssertEqual(try index.append(), .unchanged)
        // Complete the unterminated line 2 and append line 3.
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("0\n{\"a\":3}\n".utf8))
        try handle.close()
        XCTAssertEqual(try index.append(), .appended(1))
        XCTAssertEqual(index.count, 3)
        let data = try index.read(rows: [0, 1, 2])
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "{\"a\":1}\n{\"a\":2}0\n{\"a\":3}\n")
        // Truncate the file and verify detection.
        try Data("{\"a\":9}\n".utf8).write(to: url)
        XCTAssertEqual(try index.append(), .truncated)
    }
}
