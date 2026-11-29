//
//  BilingualSubtitleDocument.swift
//  Yattee
//
//  A timed, self-contained libass track, also rendered in native video output.
//

import Foundation
import CoreText

enum BilingualSubtitleDocument {
    static let chineseFamily = "Noto Sans CJK SC"
    static let fontURL = Bundle.main.url(forResource: "NotoSansCJKsc-Regular", withExtension: "otf", subdirectory: "SubtitleFonts")
    private static func makeChineseFont() -> CTFont {
        if let fontURL,
           let descriptors = CTFontManagerCreateFontDescriptorsFromURL(fontURL as CFURL) as? [CTFontDescriptor],
           let first = descriptors.first {
            return CTFontCreateWithFontDescriptor(first, 39, nil)
        }
        return CTFontCreateWithName("PingFangSC-Regular" as CFString, 39, nil)
    }

    struct Cue: Codable, Equatable, Sendable { let start: Int; let end: Int; let text: String }

    static func cues(_ input: String, wordTiming: Bool = false) -> [Cue] {
        func timestamp(_ text: Substring) -> Int? {
            let pieces = text.replacingOccurrences(of: ",", with: ".").split(separator: ":")
            guard (2...3).contains(pieces.count) else { return nil }
            var seconds = 0.0
            for piece in pieces {
                guard let n = Double(piece), n.isFinite, n >= 0, n < 100_000 else { return nil }
                seconds = seconds * 60 + n
            }
            guard seconds < 2_000_000 else { return nil }
            return Int((seconds * 100).rounded())
        }
        func plain(_ text: String) -> String {
            text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let marks = #/<(\d{2}:\d{2}:\d{2}\.\d{3})>/#
        let lines = input.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var result: [Cue] = []
        var previousLine = ""
        for block in lines.components(separatedBy: "\n\n") {
            let rows = block.components(separatedBy: "\n")
            guard let i = rows.firstIndex(where: { $0.contains("-->") }) else { continue }
            let times = rows[i].split(whereSeparator: \.isWhitespace)
            guard times.count >= 3, times[1] == "-->", let start = timestamp(times[0]), let end = timestamp(times[2]), end > start else { continue }
            let content = rows.dropFirst(i + 1)
            if wordTiming, let fresh = content.last(where: { $0.firstMatch(of: marks) != nil }) {
                // The other line repeats the previous ASR cue. Keep only the newly spoken words.
                var from = fresh.startIndex, at = start
                for mark in fresh.matches(of: marks) {
                    guard let next = timestamp(mark.1), next >= at, next <= end else { continue }
                    let text = plain(String(fresh[from..<mark.range.lowerBound]))
                    if !text.isEmpty { result.append(Cue(start: at, end: max(at + 1, next), text: text)) }
                    from = mark.range.upperBound
                    at = next
                }
                let last = plain(String(fresh[from...]))
                if !last.isEmpty { result.append(Cue(start: at, end: max(at + 1, end), text: last)) }
                previousLine = plain(fresh)
            } else {
                let text = plain(content.joined(separator: " "))
                guard !text.isEmpty else { continue }
                if wordTiming && text == previousLine, let last = result.last, abs(start - last.end) <= 12 {
                    result[result.count - 1] = Cue(start: last.start, end: max(last.end, end), text: last.text)
                } else {
                    result.append(Cue(start: start, end: end, text: text))
                }
                previousLine = text
            }
        }
        return result.sorted { $0.start < $1.start }
    }

    private static func measurementFont(_ font: CTFont) -> CTFont {
        // libass normalizes the font's ascender-to-descender height to the ASS
        // size. Core Text takes an em size; measuring at the unadjusted size
        // makes the backing panel too wide, especially for Noto CJK.
        let size = CTFontGetSize(font)
        let height = CTFontGetAscent(font) + CTFontGetDescent(font)
        return CTFontCreateCopyWithAttributes(font, size * size / max(1, height), nil, nil)
    }

    private static func lines(_ text: String, font: CTFont) -> [(String, Int)] {
        let attr = NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font])
        let setter = CTTypesetterCreateWithAttributedString(attr)
        var result: [(String, Int)] = []
        var start = 0
        while start < attr.length {
            let count = max(1, CTTypesetterSuggestLineBreak(setter, start, 1136))
            let range = CFRange(location: start, length: count)
            let width = CTLineGetTypographicBounds(CTTypesetterCreateLine(setter, range), nil, nil, nil)
            let line = (text as NSString).substring(with: NSRange(location: start, length: count))
            // Prevent caption content from supplying ASS commands or line breaks.
            let safe = line.replacingOccurrences(of: "\\", with: "＼")
                .replacingOccurrences(of: "{", with: "｛").replacingOccurrences(of: "}", with: "｝")
            result.append((safe, Int(ceil(width))))
            start += count
        }
        return result
    }

    static func render(primary: String, secondary: String) throws -> String {
        try render(primary: cues(primary), secondary: cues(secondary))
    }

    static func render(primary a: [Cue], secondary b: [Cue], pairedOnly: Bool = false) throws -> String {
        guard !a.isEmpty, !b.isEmpty else { throw YouTubeTranslatedCaptions.Failure.invalidCaption }
        var output = """
        [Script Info]
        ScriptType: v4.00+
        PlayResX: 1280
        PlayResY: 720
        WrapStyle: 2
        ScaledBorderAndShadow: yes
        [V4+ Styles]
        Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
        Style: Base,Helvetica Neue,33,&H00FFFFFF,&H00FFFFFF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,0,0,8,0,0,0,1
        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text

        """
        let boundaries = Set((a + b).flatMap { [$0.start, $0.end] }).sorted()
        let latin = measurementFont(CTFontCreateWithName("Helvetica Neue" as CFString, 33, nil))
        let chineseFont = measurementFont(makeChineseFont())
        func time(_ n: Int) -> String { String(format: "%d:%02d:%02d.%02d", n / 360000, n / 6000 % 60, n / 100 % 60, n % 100) }
        var i = 0, j = 0
        for (start, end) in zip(boundaries, boundaries.dropFirst()) {
            while i + 1 < a.count && a[i + 1].start <= start { i += 1 }
            while j + 1 < b.count && b[j + 1].start <= start { j += 1 }
            let upper = a[i].start <= start && start < a[i].end ? lines(a[i].text, font: latin) : []
            let lower = b[j].start <= start && start < b[j].end ? lines(b[j].text, font: chineseFont) : []
            if pairedOnly && (upper.isEmpty || lower.isEmpty) { continue }
            let rows = upper + lower
            guard let width = rows.map(\.1).max() else { continue }
            let w = width + 48, h = rows.count * 44 + 22, r = 15, k = 7
            let x = 640 - w / 2, y = 706 - h
            let path = "m \(r) 0 l \(w-r) 0 b \(w-k) 0 \(w) \(k) \(w) \(r) l \(w) \(h-r) b \(w) \(h-k) \(w-k) \(h) \(w-r) \(h) l \(r) \(h) b \(k) \(h) 0 \(h-k) 0 \(h-r) l 0 \(r) b 0 \(k) \(k) 0 \(r) 0"
            let columns = "\(time(start)),\(time(end)),Base,,0,0,0,,"
            output += "Dialogue: 0,\(columns){\\an7\\pos(\(x),\(y))\\p1\\c&H101010&\\alpha&H40&}\(path)\n"
            for (index, row) in rows.enumerated() {
                let inset = index < upper.count ? 14 : 10
                let style = index < upper.count ? "\\fnHelvetica Neue\\c&H00FFFF&" : "\\fn\(chineseFamily)\\fs39\\c&HFFFFFF&"
                output += "Dialogue: 1,\(columns){\\an8\\pos(640,\(y + inset + index * 44))\(style)}\(row.0)\n"
            }
        }
        guard !pairedOnly || output.contains("Dialogue: 1,") else { throw YouTubeTranslatedCaptions.Failure.invalidCaption }
        return output
    }
}
