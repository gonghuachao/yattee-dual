//
//  VideoMetadataLine.swift
//  Yattee
//
//  Upload time and view count shown beneath a video title.
//

import SwiftUI

struct VideoMetadataLine: View {
    let video: Video

    var body: some View {
        if let facts = video.cardMetadata {
            Text(verbatim: facts)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}
