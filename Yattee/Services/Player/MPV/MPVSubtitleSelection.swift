//
//  MPVSubtitleSelection.swift
//  Yattee
//
//  Maps the two desired captions to the current file's mpv track IDs.
//

import Foundation

@MainActor
final class MPVSubtitleSelection {
    private var captionRequests: [String: UInt64] = [:]
    private var nextCaptionRequest: UInt64 = 1

    func reset() {
        captionRequests.removeAll()
    }

    func failedRequest(_ id: UInt64) -> URL? {
        guard let filename = captionRequests.first(where: { $0.value == id })?.key else { return nil }
        captionRequests.removeValue(forKey: filename)
        return filename.hasPrefix("/") ? URL(fileURLWithPath: filename) : URL(string: filename)
    }

    /// Resolve backend caption URLs to per-file mpv IDs as asynchronous sub-adds arrive.
    func apply(on mpvClient: MPVClient, primary: Caption?, secondary: Caption?, embeddedPrimary: Int?, tracks: [MPVTrack]) {
        func trackID(for caption: Caption?) -> Int? {
            guard let caption else { return nil }
            let filename = caption.url.isFileURL ? caption.url.path : caption.url.absoluteString
            if let track = tracks.first(where: { $0.type == .sub && ($0.externalFilename == filename || $0.externalFilename == caption.url.absoluteString) }) {
                captionRequests.removeValue(forKey: filename)
                return track.trackID
            }
            if captionRequests[filename] == nil {
                let request = nextCaptionRequest
                nextCaptionRequest += 1
                captionRequests[filename] = request
                mpvClient.commandAsync(["sub-add", filename, "auto", caption.label, caption.languageCode], requestID: request)
            }
            return nil
        }

        let bottom = embeddedPrimary ?? trackID(for: primary)
        let top = trackID(for: secondary)
        let selected = tracks.filter { $0.type == .sub && $0.isSelected }
        let currentBottom = selected.first { $0.selectionIndex != 1 }?.trackID
        let currentTop = selected.first { $0.selectionIndex == 1 }?.trackID
        // Release occupied slots before moving a track between them.
        if currentTop != top { mpvClient.disableSecondarySubtitles() }
        if currentBottom != bottom { mpvClient.setSubtitleTrack(bottom) }
        if let top, currentTop != top { mpvClient.setSecondarySubtitleTrack(top) }
    }
}
