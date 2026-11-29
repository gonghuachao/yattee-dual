//
//  YouTubeRecommendationShelf.swift
//  Yattee
//
//  The last recommendations the user imported from their YouTube Home page.
//

#if os(iOS)
import Foundation
import SwiftUI

struct YouTubeRecommendation: Codable, Identifiable, Equatable {
    let id: String
    let title: String

    static func decode(_ data: Data) -> [Self] {
        guard data.count <= 64_000, let rows = try? JSONDecoder().decode([Self].self, from: data) else { return [] }
        var seen = Set<String>()
        return rows.prefix(28).compactMap { item in
            guard item.id.utf8.count == 11, item.id.utf8.allSatisfy({
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
            }), !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  item.title.count <= 180, seen.insert(item.id).inserted else { return nil }
            return item
        }
    }
}

@Observable @MainActor
final class YouTubeRecommendationStore {
    private static let key = "personalYouTubeHomeRecommendations"
    private(set) var rows = YouTubeRecommendation.decode(UserDefaults.standard.data(forKey: key) ?? Data())

    func replace(with data: Data) -> Bool {
        let imported = YouTubeRecommendation.decode(data)
        guard !imported.isEmpty, let encoded = try? JSONEncoder().encode(imported) else { return false }
        rows = imported
        UserDefaults.standard.set(encoded, forKey: Self.key)
        return true
    }

    func clear() {
        rows = []
        UserDefaults.standard.removeObject(forKey: Self.key)
    }
}

struct YouTubeRecommendationShelf: View {
    @Environment(\.appEnvironment) private var environment

    var body: some View {
        if UIDevice.current.userInterfaceIdiom == .pad, let environment, !environment.settingsManager.incognitoModeEnabled {
            let navigation = environment.navigationCoordinator
            if !navigation.youtubeRecommendations.rows.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("home.youtube.recommendations").font(.headline)
                        Spacer()
                        Button { navigation.personalHomePresented = true } label: {
                            Label(String(localized: "home.youtube.refresh"), systemImage: "arrow.clockwise")
                        }
                        Menu {
                            Button(String(localized: "home.youtube.clear"), role: .destructive) { navigation.youtubeRecommendations.clear() }
                        } label: { Image(systemName: "ellipsis.circle") }
                    }
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(navigation.youtubeRecommendations.rows) { row in
                                Button {
                                    if let url = URL(string: "https://www.youtube.com/watch?v=" + row.id) {
                                        navigation.openYouTubeRecommendation(url, in: environment)
                                    }
                                } label: {
                                    VStack(alignment: .leading, spacing: 5) {
                                        AsyncImage(url: URL(string: "https://i.ytimg.com/vi/" + row.id + "/mqdefault.jpg")) { image in
                                            image.resizable().scaledToFill()
                                        } placeholder: { Rectangle().fill(.quaternary) }
                                        .frame(width: 200, height: 112).clipped().clipShape(RoundedRectangle(cornerRadius: 8))
                                        Text(verbatim: row.title).font(.subheadline).lineLimit(2).multilineTextAlignment(.leading)
                                    }.frame(width: 200, alignment: .leading)
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }.padding(.horizontal)
            }
        }
    }
}
#endif
