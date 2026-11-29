//  CDNDownloadRange.swift
//  Yattee
//
//  Fetch finite Google video streams in bounded ranges using the background session.

import Foundation

struct CDNDownloadRange: Sendable {
    static let block: Int64 = 3 * 1024 * 1024
    let total: Int64
    let partial: URL

    init?(url: URL, downloadID: UUID, phase: String, directory: URL = .cachesDirectory) {
        guard url.scheme == "https", url.host?.lowercased().hasSuffix(".googlevideo.com") == true,
              url.path == "/videoplayback", ["audio", "video"].contains(phase),
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        func number(_ name: String) -> Int64? {
            items.first { $0.name == name }?.value.flatMap(Int64.init)
        }
        guard let total = number("clen"), total > Self.block,
              let format = number("itag"), let revision = number("lmt") else { return nil }
        self.total = total
        partial = directory.appendingPathComponent("yt-range-\(downloadID)-\(phase)-\(format)-\(revision)-\(total).part")
    }

    func nextOffset() throws -> Int64 {
        guard FileManager.default.fileExists(atPath: partial.path) else { return 0 }
        let attrs = try FileManager.default.attributesOfItem(atPath: partial.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        if size == total { return size }
        // Discard an interrupted, uncommitted trailing block after a process exit.
        let confirmed = size <= total ? size - size % Self.block : 0
        if confirmed != size {
            let file = try FileHandle(forWritingTo: partial)
            defer { try? file.close() }
            try file.truncate(atOffset: UInt64(confirmed))
        }
        return confirmed
    }

    func end(_ start: Int64) -> Int64 { start + min(Self.block, total - start) - 1 }

    func append(_ location: URL, offset: Int64, contentRange: String?) throws {
        guard offset >= 0, offset < total, try nextOffset() == offset,
              contentRange == "bytes \(offset)-\(end(offset))/\(total)" else { throw URLError(.badServerResponse) }
        let bytes = try Data(contentsOf: location, options: .mappedIfSafe)
        guard Int64(bytes.count) == end(offset) - offset + 1 else { throw URLError(.dataLengthExceedsMaximum) }
        if offset == 0 {
            try bytes.write(to: partial, options: .atomic)
        } else {
            let file = try FileHandle(forWritingTo: partial)
            defer { try? file.close() }
            try file.seek(toOffset: UInt64(offset))
            try file.write(contentsOf: bytes)
        }
    }

    static func requestedOffset(_ request: URLRequest?) -> Int64? {
        guard let header = request?.value(forHTTPHeaderField: "Range"), header.hasPrefix("bytes="),
              let dash = header.firstIndex(of: "-") else { return nil }
        return Int64(header[header.index(header.startIndex, offsetBy: 6)..<dash])
    }
}
