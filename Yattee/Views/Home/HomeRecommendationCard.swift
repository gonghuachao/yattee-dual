#if os(iOS)
import SwiftUI

/// Both sources use the same thumbnail size and typography in the Home feed.
struct HomeRecommendationCard: View {
    static let columns = [GridItem(.adaptive(minimum: 300), spacing: 16, alignment: .top)]

    let video: Video
    var reservesActionSpace = false
    var isSelecting = false
    var selectionIndex: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.clear.aspectRatio(16.0 / 9, contentMode: .fit)
                .overlay {
                    AsyncImage(url: video.reliableThumbnailURL ?? URL(string: "https://i.ytimg.com/vi/" + video.id.videoID + "/hqdefault.jpg")) { image in
                        image.resizable().scaledToFill()
                    } placeholder: { Rectangle().fill(.quaternary) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(alignment: .topTrailing) {
                    if isSelecting {
                        Group {
                            if let selectionIndex {
                                Text(verbatim: String(selectionIndex + 1)).font(.callout.bold())
                            } else {
                                Image(systemName: "circle")
                            }
                        }
                        .frame(minWidth: 30, minHeight: 30)
                        .background(.regularMaterial, in: Circle())
                        .padding(8)
                    }
                }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: video.title)
                    .font(.headline)
                    .lineLimit(2)
                VideoMetadataLine(video: video)
            }
            .padding(.trailing, reservesActionSpace ? 44 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .multilineTextAlignment(.leading)
        .contentShape(Rectangle())
    }
}
#endif
