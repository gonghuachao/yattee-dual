//
//  YouTubeHomeVideo.swift
//  Yattee
//
//  Only hand a public video identity to the native player.
//

import Foundation

struct YouTubeHomeVideo: Equatable, Sendable {
    let url: URL

    init?(_ source: URL) {
        guard let parts = URLComponents(url: source, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.user == nil,
              parts.password == nil, parts.port == nil || parts.port == 443 else { return nil }

        let path = parts.path.split(separator: "/")
        let id: String?
        switch parts.host?.lowercased() {
        case "youtu.be" where path.count == 1:
            id = String(path[0])
        case "youtube.com", "www.youtube.com", "m.youtube.com":
            if parts.path == "/watch" {
                id = parts.queryItems?.first { $0.name == "v" }?.value
            } else if path.count == 2, ["shorts", "live", "embed"].contains(String(path[0])) {
                id = String(path[1])
            } else {
                return nil
            }
        default:
            return nil
        }
        guard let id, id.utf8.count == 11,
              id.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                      (48...57).contains($0) || $0 == 45 || $0 == 95 }),
              let canonical = URL(string: "https://www.youtube.com/watch?v=\(id)") else { return nil }
        url = canonical
    }
}
