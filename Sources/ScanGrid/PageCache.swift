import Foundation
import ScanQuery
@MainActor public final class PageCache {
    private var pages: [Int: RowPage] = [:]
    private var clock: UInt64 = 0
    private var stamps: [Int: UInt64] = [:]
    public private(set) var bytes = 0
    public var limit = 32 * 1024 * 1024
    public init() {}
    public func contains(_ index: Int) -> Bool { pages[index] != nil }
    public func isComplete(_ index: Int) -> Bool { pages[index]?.isComplete == true }
    public func page(_ index: Int) -> RowPage? {
        guard let page = pages[index] else { return nil }
        clock &+= 1; stamps[index] = clock
        return page
    }
    public func insert(_ page: RowPage, index: Int) {
        if let old = pages[index] { bytes -= old.byteCount }
        pages[index] = page; bytes += page.byteCount
        clock &+= 1; stamps[index] = clock
        while bytes > limit, let key = stamps.min(by: { $0.value < $1.value })?.key {
            stamps.removeValue(forKey: key)
            bytes -= pages.removeValue(forKey: key)?.byteCount ?? 0
        }
    }
    public func remove(_ index: Int) {
        stamps.removeValue(forKey: index)
        bytes -= pages.removeValue(forKey: index)?.byteCount ?? 0
    }
    public func removeAll() { pages.removeAll(); stamps.removeAll(); clock = 0; bytes = 0 }
}
