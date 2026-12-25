import Foundation
import Darwin
let arguments = CommandLine.arguments.dropFirst()
let files = arguments.filter { !$0.hasPrefix("-") }
if arguments.first == "upgrade" || arguments.first == "update" { upgrade(checkOnly: arguments.contains("--check")) }
if arguments.contains("--version") { print(installedVersion() ?? "unknown"); exit(0) }
let readingStdin = (files.isEmpty || files == ["-"]) && !arguments.contains("--help") && isatty(STDIN_FILENO) == 0
if readingStdin {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("scan-stdin", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    // Opportunistically clean up stdin temp files older than 24 hours.
    let cutoff = Date().addingTimeInterval(-86400)
    if let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) {
        for item in items {
            if let modified = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, modified < cutoff {
                try? FileManager.default.removeItem(at: item)
            }
        }
    }
    let temp = dir.appendingPathComponent("stdin-\(UUID().uuidString).tmp")
    FileManager.default.createFile(atPath: temp.path, contents: nil)
    guard let output = try? FileHandle(forWritingTo: temp) else { fail("could not create temporary file for stdin.") }
    var head = Data()
    var totalBytes = 0
    while true {
        let chunk = FileHandle.standardInput.availableData
        if chunk.isEmpty { break }
        if head.count < 65536 {
            head.append(chunk.prefix(65536 - head.count))
        }
        try? output.write(contentsOf: chunk)
        totalBytes += chunk.count
    }
    try? output.close()
    guard totalBytes > 0 else { try? FileManager.default.removeItem(at: temp); fail("no data received on standard input.") }
    let ext = sniffExtension(head)
    let formatter = DateFormatter(); formatter.dateFormat = "HHmmss"
    let destination = dir.appendingPathComponent("stdin-\(formatter.string(from: Date())).\(ext)")
    try? FileManager.default.removeItem(at: destination)
    do { try FileManager.default.moveItem(at: temp, to: destination) } catch { fail("could not write stdin data: \(error.localizedDescription)") }
    launchScan(paths: [destination.path])
} else if files.isEmpty || arguments.contains("--help") {
    print("Usage: scan <file|folder|https://…/file|s3://bucket/key|gs://…|r2://…> ...")
    print("       curl … | scan")
    print("")
    print("Files: CSV, TSV, PSV, TXT, JSON, JSONL/NDJSON and GeoJSON (each optionally .gz or .zst),")
    print("Parquet (.parquet, .parq, .pq), Excel (.xlsx), SQLite and DuckDB databases.")
    print("A folder opens as one table of its Parquet, CSV or JSON Lines files, including")
    print("Hive-partitioned layouts such as year=2024/month=01/part-0.parquet.")
    print("")
    print("Remote Parquet URLs, including Hugging Face dataset links, are previewed on demand")
    print("with HTTP range requests; other remote files are downloaded in full.")
    print("Set HF_TOKEN to open gated or private repositories.")
} else {
    let paths = files.map { argument -> String in
        if let url = URL(string: argument), let scheme = url.scheme?.lowercased(),
           ["http", "https", "s3", "s3a", "gs", "gcs", "r2"].contains(scheme) {
            return url.absoluteString
        }
        return URL(fileURLWithPath: argument).standardizedFileURL.path
    }
    launchScan(paths: paths)
}

func launchScan(paths: [String]) -> Never {
    let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    let own = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    let bundled = own.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Scan.app")
    process.arguments = ["-a", FileManager.default.fileExists(atPath: bundled.path) ? bundled.path : "Scan"] + paths
    do { try process.run(); process.waitUntilExit(); exit(process.terminationStatus) } catch { fputs("scan: \(error.localizedDescription)\n", stderr); exit(1) }
}
func sniffExtension(_ data: Data) -> String {
    if data.starts(with: Data("PAR1".utf8)) { return "parquet" }
    if data.starts(with: [0x1F, 0x8B]) { return "csv.gz" }
    if data.starts(with: [0x28, 0xB5, 0x2F, 0xFD]) { return "csv.zst" }
    let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    if text.hasPrefix("{") {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if lines.count >= 2 && lines.prefix(5).allSatisfy({ $0.hasPrefix("{") }) { return "jsonl" }
        return "json"
    }
    if text.hasPrefix("[") { return "json" }
    guard let first = text.split(whereSeparator: \.isNewline).first else { return "csv" }
    let tabs = first.filter { $0 == "\t" }.count
    let commas = first.filter { $0 == "," }.count
    let pipes = first.filter { $0 == "|" }.count
    if tabs > 0 && tabs >= commas { return "tsv" }
    if pipes > 0 && commas == 0 && tabs == 0 { return "psv" }
    return "csv"
}

func appBundle() -> URL? {
    let own = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    let beside = own.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Scan.app")
    for candidate in [beside, URL(fileURLWithPath: "/Applications/Scan.app")] where FileManager.default.fileExists(atPath: candidate.path) { return candidate }
    return nil
}
func installedVersion() -> String? {
    guard let app = appBundle(), let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) else { return nil }
    return info["CFBundleShortVersionString"] as? String
}
func isNewer(_ a: String, than b: String) -> Bool {
    let x = a.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }, y = b.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
    for i in 0..<max(x.count, y.count) { let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0; if l != r { return l > r } }
    return false
}
@discardableResult func run(_ tool: String, _ args: [String]) -> Int32 {
    let process = Process(); process.executableURL = URL(fileURLWithPath: tool); process.arguments = args
    do { try process.run(); process.waitUntilExit(); return process.terminationStatus } catch { return 127 }
}
func fail(_ message: String) -> Never { fputs("scan: \(message)\n", stderr); exit(1) }
/// `scan upgrade`: installs the newest GitHub release over this Scan.app and scan command.
func upgrade(checkOnly: Bool) -> Never {
    let api = URL(string: "https://api.github.com/repos/anudit/scan/releases/latest")!
    var request = URLRequest(url: api, timeoutInterval: 20); request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    var payload: Data?
    let done = DispatchSemaphore(value: 0)
    URLSession.shared.dataTask(with: request) { data, response, _ in
        if (response as? HTTPURLResponse)?.statusCode == 200 { payload = data }
        done.signal()
    }.resume(); done.wait()
    guard let payload, let json = try? JSONSerialization.jsonObject(with: payload) as? [String: Any], let tag = json["tag_name"] as? String else { fail("could not reach GitHub releases.") }
    let latest = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
    let current = installedVersion() ?? "0"
    guard isNewer(latest, than: current) else { print("Scan \(current) is up to date."); exit(0) }
    print("Scan \(latest) is available (installed: \(current)).")
    if checkOnly { print("Run `scan upgrade` to install it."); exit(0) }
    let assets = json["assets"] as? [[String: Any]] ?? []
    guard let asset = assets.first(where: { ($0["name"] as? String)?.hasSuffix(".zip") == true }), let link = asset["browser_download_url"] as? String else {
        fail("release \(tag) has no zip to install. See \(json["html_url"] as? String ?? "GitHub").")
    }
    guard let target = appBundle() else { fail("could not find Scan.app next to this command or in /Applications.") }
    let work = FileManager.default.temporaryDirectory.appendingPathComponent("scan-upgrade-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: work) }
    print("Downloading \(asset["name"] as? String ?? link)…")
    let zip = work.appendingPathComponent("release.zip")
    guard run("/usr/bin/curl", ["-L", "--fail", "--silent", "--show-error", "-o", zip.path, link]) == 0 else { fail("download failed.") }
    let unpacked = work.appendingPathComponent("unpacked")
    guard run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path]) == 0 else { fail("could not unpack the download.") }
    guard let found = FileManager.default.enumerator(at: unpacked, includingPropertiesForKeys: nil)?.compactMap({ $0 as? URL }).first(where: { $0.lastPathComponent == "Scan.app" }) else { fail("the download has no Scan.app.") }
    // Replace the app, then the command line tool that shipped beside it.
    let staged = target.deletingLastPathComponent().appendingPathComponent(".Scan.app.upgrade")
    try? FileManager.default.removeItem(at: staged)
    guard run("/usr/bin/ditto", [found.path, staged.path]) == 0 else { fail("could not write to \(target.deletingLastPathComponent().path). Try with sudo.") }
    do { _ = try FileManager.default.replaceItemAt(target, withItemAt: staged) } catch { try? FileManager.default.removeItem(at: staged); fail("could not replace \(target.path): \(error.localizedDescription)") }
    // The zip holds Scan-vX/Scan.app and Scan-vX/bin/scan side by side.
    let newTool = found.deletingLastPathComponent().appendingPathComponent("bin/scan")
    let own = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    if FileManager.default.fileExists(atPath: newTool.path), own.lastPathComponent == "scan" {
        let temp = own.deletingLastPathComponent().appendingPathComponent(".scan.upgrade")
        try? FileManager.default.removeItem(at: temp)
        if (try? FileManager.default.copyItem(at: newTool, to: temp)) != nil { _ = try? FileManager.default.replaceItemAt(own, withItemAt: temp) }
    }
    print("Upgraded Scan to \(latest). Relaunch the app to use it.")
    exit(0)
}
