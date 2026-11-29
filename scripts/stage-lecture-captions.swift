// Produce the complete translated track in the CI runner's temporary staging directory.
import Foundation

@main
struct StageLectureCaptions {
    static func main() async throws {
        let input = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
        let cues = GoogleSubtitleTranslation.phrases(input)
        guard let duration = Double(CommandLine.arguments[3]),
              let firstCue = cues.first, firstCue.start < 6_000, let last = cues.last,
              Double(last.end) / 100 >= duration * 0.9 else { throw URLError(.cannotDecodeContentData) }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var segments: [TranscriptSegment] = []
        var first = 0
        while first < cues.count {
            var end = first + 1
            var bytes = cues[first].text.utf8.count
            while end < cues.count, end - first < 30, bytes + cues[end].text.utf8.count <= 4500 {
                bytes += cues[end].text.utf8.count
                end += 1
            }
            var translated: [BilingualSubtitleDocument.Cue] = []
            for attempt in 0..<3 {
                do {
                    translated = try await GoogleSubtitleTranslation.translate(cues[first..<end], session: session)
                    break
                } catch {
                    if attempt == 2 { throw error }
                    try await Task.sleep(for: .seconds(attempt + 1))
                }
            }
            segments += translated.map {
                TranscriptSegment(text: $0.text, start: Double($0.start) / 100,
                                  duration: Double($0.end - $0.start) / 100, language: "zh-Hans")
            }
            first = end
        }
        let vtt = YouTubeTimedTranscript(segments: segments).vtt()
        guard YouTubeTranslatedCaptions.verified(vtt, target: "zh-Hans") else { throw URLError(.cannotDecodeContentData) }
        try vtt.write(toFile: CommandLine.arguments[2], atomically: true, encoding: .utf8)
        print("Staged \(segments.count) translated cues")
    }
}
