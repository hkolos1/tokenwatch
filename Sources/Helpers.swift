import Foundation

// MARK: - Helpers

let home = FileManager.default.homeDirectoryForCurrentUser
let isoFrac: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
}()
let iso = ISO8601DateFormatter()

func parseDate(_ s: String?) -> Date? {
    guard let s else { return nil }
    return isoFrac.date(from: s) ?? iso.date(from: s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression))
}

func sh(_ args: [String]) -> String? {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: args[0])
    p.arguments = Array(args.dropFirst())
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
}

struct JFile {
    let url: URL
    let mtime: Date
    let size: UInt64
}

func jsonlFiles(_ root: URL) -> [JFile] {
    let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
    guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys)) else { return [] }
    return en.compactMap { $0 as? URL }.filter { $0.pathExtension == "jsonl" }.map {
        let v = try? $0.resourceValues(forKeys: keys)
        return JFile(url: $0, mtime: v?.contentModificationDate ?? .distantPast, size: UInt64(v?.fileSize ?? 0))
    }
}

func project(_ cwd: String?) -> String {
    guard let cwd, !cwd.isEmpty else { return "?" }
    return URL(fileURLWithPath: cwd).lastPathComponent
}
