import Foundation

/// The byte position of every non-blank line of a JSON Lines file.
///
/// One pass over the file (about 30 ms per GB on eight cores) is enough to page it: a page is
/// read by seeking straight to its lines, so opening and scrolling never parse the rest of the file.
struct LineIndex: Sendable {
    enum AppendResult: Equatable { case unchanged, appended(Int), truncated }
    let url: URL
    private(set) var starts: [UInt64] = []
    private(set) var lengths: [UInt32] = []
    /// The longest line in bytes, newline excluded.
    private(set) var maxLength = 0
    private(set) var indexedBytes = 0
    private var endedWithNewline = true
    var count: Int { starts.count }

    /// Indexes `url`. Blank lines are skipped, like DuckDB's newline-delimited reader does.
    /// Throws when the file cannot be read, or when a line is longer than 4 GB.
    ///
    /// The file is cut into ranges that are scanned on separate threads with `pread`, which keeps a
    /// file that shrinks while it is read an error rather than a crash. Each range records its
    /// newlines; a short serial pass then joins the ranges into lines. `isCancelled` is checked
    /// between those steps. `threads`, `minRangeBytes` and `blockBytes` exist so tests can exercise range borders.
    init(url: URL, isCancelled: () -> Bool = { false }, threads: Int = min(8, ProcessInfo.processInfo.activeProcessorCount), minRangeBytes: Int = 16 << 20, blockBytes: Int = 8 << 20) throws {
        self.url = url
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        let descriptor = handle.fileDescriptor
        var status = stat()
        guard fstat(descriptor, &status) == 0 else { throw EngineError("This file could not be read.") }
        let size = Int(status.st_size)
        guard size > 0 else { return }
        let count = max(1, min(threads, size / max(1, minRangeBytes)))
        let step = (size + count - 1) / count
        let ranges = (0..<count).map { (lo: $0 * step, hi: min(size, ($0 + 1) * step)) }.filter { $0.lo < $0.hi }
        if isCancelled() { throw CancellationError() }
        let results = UnsafeMutableBufferPointer<RangeScan?>.allocate(capacity: ranges.count)
        results.initialize(repeating: nil); defer { results.deallocate() }
        nonisolated(unsafe) let output = results
        DispatchQueue.concurrentPerform(iterations: ranges.count) { index in
            output[index] = RangeScan(descriptor: descriptor, lo: ranges[index].lo, hi: ranges[index].hi, blockSize: blockBytes)
        }
        if isCancelled() { throw CancellationError() }
        var lineStart = 0, carriesContent = false
        func finishLine(newline: Int, content: Bool, carriageReturn: Bool) throws {
            guard content else { return }
            // A CRLF line ends before its carriage return.
            let end = carriageReturn ? newline - 1 : newline
            let length = end - lineStart
            guard length <= Int(UInt32.max) else { throw EngineError("A line of this file is longer than 4 GB.") }
            starts.append(UInt64(lineStart)); lengths.append(UInt32(length))
            maxLength = max(maxLength, length)
        }
        let estimatedLines = results.reduce(1) { $0 + ($1?.newlines.count ?? 0) }
        starts.reserveCapacity(estimatedLines)
        lengths.reserveCapacity(estimatedLines)
        for slot in results {
            guard let scan = slot, scan.complete else { throw EngineError("The file changed while it was being read. Reopen it.") }
            for (offset, entry) in scan.newlines.enumerated() {
                let position = Int(entry >> 2), content = entry & 2 != 0 || (offset == 0 && carriesContent)
                try finishLine(newline: position, content: content, carriageReturn: entry & 1 != 0)
                lineStart = position + 1
            }
            carriesContent = scan.newlines.isEmpty ? (carriesContent || scan.tailHasContent) : scan.tailHasContent
        }
        // The last line may have no trailing newline.
        var lastByte: UInt8 = 0
        let hasLastByte = pread(descriptor, &lastByte, 1, off_t(size - 1)) == 1
        if carriesContent, size > lineStart {
            try finishLine(newline: size, content: true, carriageReturn: hasLastByte && lastByte == 0x0D)
        }
        indexedBytes = size
        endedWithNewline = hasLastByte && lastByte == 0x0A
    }
    /// Incrementally scans bytes appended to the file since the last index pass.
    mutating func append() throws -> AppendResult {
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        let descriptor = handle.fileDescriptor
        var status = stat()
        guard fstat(descriptor, &status) == 0 else { throw EngineError("This file could not be read.") }
        let newSize = Int(status.st_size)
        if newSize < indexedBytes { return .truncated }
        if newSize == indexedBytes { return .unchanged }
        let previousCount = starts.count
        var scanFrom = indexedBytes
        if !endedWithNewline, let lastStart = starts.last {
            scanFrom = Int(lastStart)
            starts.removeLast()
            lengths.removeLast()
        }
        guard let scan = RangeScan(descriptor: descriptor, lo: scanFrom, hi: newSize, blockSize: 8 << 20), scan.complete else {
            throw EngineError("The file changed while it was being read. Reopen it.")
        }
        var lineStart = scanFrom
        func finishLine(newline: Int, content: Bool, carriageReturn: Bool) throws {
            guard content else { return }
            let end = carriageReturn ? newline - 1 : newline
            let length = end - lineStart
            guard length <= Int(UInt32.max) else { throw EngineError("A line of this file is longer than 4 GB.") }
            starts.append(UInt64(lineStart)); lengths.append(UInt32(length))
            maxLength = max(maxLength, length)
        }
        for entry in scan.newlines {
            let position = Int(entry >> 2)
            try finishLine(newline: position, content: entry & 2 != 0, carriageReturn: entry & 1 != 0)
            lineStart = position + 1
        }
        var lastByte: UInt8 = 0
        let hasLastByte = pread(descriptor, &lastByte, 1, off_t(newSize - 1)) == 1
        let carriesContent = scan.newlines.isEmpty ? scan.tailHasContent : scan.tailHasContent
        if carriesContent, newSize > lineStart {
            try finishLine(newline: newSize, content: true, carriageReturn: hasLastByte && lastByte == 0x0D)
        }
        indexedBytes = newSize
        endedWithNewline = hasLastByte && lastByte == 0x0A
        let added = starts.count - previousCount
        return added > 0 ? .appended(added) : .unchanged
    }
    /// The newlines in one byte range of the file. Each entry is `position << 2`, with bit 1 set when
    /// the part of the line inside this range holds more than blanks, and bit 0 set when a carriage
    /// return comes right before the newline.
    private struct RangeScan: @unchecked Sendable {
        var newlines: [UInt64] = []
        var tailHasContent = false
        var complete = true
        init?(descriptor: Int32, lo: Int, hi: Int, blockSize: Int) {
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: blockSize + 1, alignment: 16); defer { buffer.deallocate() }
            var position = lo, hasContent = false
            newlines.reserveCapacity((hi - lo) / 1024 + 16)
            while position < hi {
                // One byte before each block tells whether a newline at its very start follows a carriage return.
                let lead = position > 0 ? 1 : 0
                let want = min(blockSize, hi - position)
                let got = pread(descriptor, buffer, want + lead, off_t(position - lead))
                guard got == want + lead else { complete = false; return }
                let bytes = (buffer + lead).assumingMemoryBound(to: UInt8.self), previous = buffer.assumingMemoryBound(to: UInt8.self)
                var cursor = 0
                while cursor < want {
                    let remaining = want - cursor
                    let newline = memchr(bytes + cursor, 0x0A, remaining)
                    let segmentEnd = newline.map { bytes.distance(to: $0.assumingMemoryBound(to: UInt8.self)) } ?? want
                    if !hasContent {
                        var probe = cursor
                        while probe < segmentEnd { let byte = bytes[probe]; if byte != 0x20 && byte != 0x09 && byte != 0x0D { hasContent = true; break }; probe += 1 }
                    }
                    guard newline != nil else { break }
                    let before: UInt8? = segmentEnd > 0 ? bytes[segmentEnd - 1] : (lead == 1 ? previous[0] : nil)
                    let carriageReturn: UInt64 = before == 0x0D && position + segmentEnd > 0 ? 1 : 0
                    newlines.append(UInt64(position + segmentEnd) << 2 | (hasContent ? 2 : 0) | carriageReturn)
                    hasContent = false
                    cursor = segmentEnd + 1
                }
                position += want
            }
            tailHasContent = hasContent
        }
    }
    /// The given rows, in the given order, as one newline-separated block.
    func read(rows: [Int]) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        var output = Data()
        for row in rows where starts.indices.contains(row) {
            try handle.seek(toOffset: starts[row])
            guard let line = try handle.read(upToCount: Int(lengths[row])), line.count == Int(lengths[row]) else {
                throw EngineError("The file changed while it was being read. Reopen it.")
            }
            output.append(line); output.append(0x0A)
        }
        return output
    }
    /// A sample of the file for schema inference: its first rows plus rows spread evenly through the
    /// rest, so a key that appears only late in the file is still seen. Rows over `maxRowBytes` are
    /// left out, and the sample stops growing at `maxBytes`. Returns the number of rows written.
    func writeSample(to destination: URL, spread: Int = 2048, head: Int = 512, maxRowBytes: Int = 4 << 20, maxBytes: Int = 16 << 20) throws -> Int {
        var rows = Set(0..<min(head, count))
        if count > head {
            let stride = max(1, (count - head) / max(1, spread))
            rows.formUnion(Swift.stride(from: head, to: count, by: stride))
        }
        let chosen = rows.sorted().filter { Int(lengths[$0]) <= maxRowBytes }
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        let fd = handle.fileDescriptor
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let output = try FileHandle(forWritingTo: destination); defer { try? output.close() }
        let flushThreshold = 1 << 20
        var buffer = Data(); buffer.reserveCapacity(flushThreshold)
        var scratchCapacity = 64 << 10
        var scratch = UnsafeMutableRawPointer.allocate(byteCount: scratchCapacity, alignment: 16)
        defer { scratch.deallocate() }
        var written = 0, bytes = 0
        for row in chosen {
            let length = Int(lengths[row])
            guard bytes + length <= maxBytes else { break }
            if length > scratchCapacity {
                scratch.deallocate()
                scratchCapacity = min(maxRowBytes, max(length, scratchCapacity * 2))
                scratch = UnsafeMutableRawPointer.allocate(byteCount: scratchCapacity, alignment: 16)
            }
            var got = 0
            while got < length {
                let n = pread(fd, scratch + got, length - got, off_t(starts[row]) + off_t(got))
                if n <= 0 { break }
                got += n
            }
            guard got == length else { continue }
            buffer.append(scratch.assumingMemoryBound(to: UInt8.self), count: length)
            buffer.append(0x0A)
            if buffer.count >= flushThreshold {
                try output.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
            }
            written += 1; bytes += length + 1
        }
        if !buffer.isEmpty { try output.write(contentsOf: buffer) }
        return written
    }
}
