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

    private static func lines(_ text: String, font: CTFont, canvasWidth: Int) -> [(String, Int)] {
        let attr = NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font])
        let setter = CTTypesetterCreateWithAttributedString(attr)
        var result: [(String, Int)] = []
        var start = 0
        while start < attr.length {
            let count = max(1, CTTypesetterSuggestLineBreak(setter, start, Double(canvasWidth) * 0.8875))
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

    static func render(primary: String, secondary: String, background: BilingualSubtitleBackground = .perLine) throws -> String {
        try render(primary: cues(primary), secondary: cues(secondary), background: background)
    }

    // Square script pixels keep the glyph outlines and backing in the same coordinate space.
    static let defaultWidth = 1280
    static func canvasWidth(videoWidth: Int, videoHeight: Int) -> Int {
        guard videoWidth > 0, videoHeight > 0 else { return defaultWidth }
        return max(1, Int((720 * Double(videoWidth) / Double(videoHeight)).rounded()))
    }

    private static func header(_ background: BilingualSubtitleBackground, canvasWidth: Int) -> String {
        """
        [Script Info]
        ; Yattee bilingual background: \(background.rawValue)\(background == .perLine ? "\n; Centered row backdrop v2" : "")
        ScriptType: v4.00+
        PlayResX: \(canvasWidth)
        PlayResY: 720
        LayoutResX: \(canvasWidth)
        LayoutResY: 720
        WrapStyle: 2
        ScaledBorderAndShadow: yes
        [V4+ Styles]
        Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
        Style: Base,Helvetica Neue,33,&H00FFFFFF,&H00FFFFFF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,0,0,8,0,0,0,1
        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text

        """
    }

    private struct Row {
        let text: String
        let width: Int
        let english: Bool
    }

    private static let linePadding = 8 // 0.25em of the 33-unit base font.
    private static func joinedBackdrop(_ rows: [Row], x: Int, y: Int, columns: String) -> String {
        // One filled outline eliminates both transparent seams and double-alpha overlaps.
        let widths = rows.map { $0.width + 2 * linePadding }
        let fullWidth = widths.max() ?? 0
        let left = widths.map { (fullWidth - $0) / 2 }
        let right = zip(left, widths).map { $0.0 + $0.1 }
        var path = "m \(left[0]) 0 l \(right[0]) 0"
        for i in widths.indices.dropFirst() where widths[i] != widths[i - 1] {
            let boundary = i * 44
            path += " l \(right[i - 1]) \(boundary) \(right[i]) \(boundary)"
        }
        let last = rows.count - 1
        let bottom = rows.count * 44
        path += " l \(right[last]) \(bottom) \(left[last]) \(bottom)"
        for i in widths.indices.dropFirst().reversed() where widths[i] != widths[i - 1] {
            let boundary = i * 44
            path += " l \(left[i]) \(boundary) \(left[i - 1]) \(boundary)"
        }
        return "Dialogue: 0,\(columns){\\an7\\pos(\(x),\(y))\\p1\\c&H080808&\\alpha&H40&}\(path)\n"
    }

    private static func events(_ rows: [Row], columns: String, background: BilingualSubtitleBackground, canvasWidth: Int) -> String {
        guard let maxWidth = rows.map(\.width).max() else { return "" }
        let height = rows.count * 44 + 22
        // Keep the lowest row above the landscape transport bar, including when paused.
        let top = 654 - height
        func panel(width w: Int, height h: Int, y: Int, radius r: Int) -> String {
            let k = r / 2
            let path = "m \(r) 0 l \(w-r) 0 b \(w-k) 0 \(w) \(k) \(w) \(r) l \(w) \(h-r) b \(w) \(h-k) \(w-k) \(h) \(w-r) \(h) l \(r) \(h) b \(k) \(h) 0 \(h-k) 0 \(h-r) l 0 \(r) b 0 \(k) \(k) 0 \(r) 0"
            return "Dialogue: 0,\(columns){\\an7\\pos(\(canvasWidth / 2 - w / 2),\(y))\\p1\\c&H101010&\\alpha&H40&}\(path)\n"
        }
        let groupX = canvasWidth / 2 - (maxWidth + 2 * linePadding) / 2
        var output: String
        switch background {
        case .sharedPanel: output = panel(width: maxWidth + 48, height: height, y: top, radius: 15)
        case .perLine: output = joinedBackdrop(rows, x: groupX, y: top + 8, columns: columns)
        case .outline: output = ""
        }
        for (index, row) in rows.enumerated() {
            let textY = top + index * 44 + (row.english ? 14 : 10)
            let font = row.english ? "\\fnHelvetica Neue\\c&H00FFFF&" : "\\fn\(chineseFamily)\\fs39\\c&HFFFFFF&"
            let outline = background == .outline ? "\\bord1.6\\3c&H101010&" : ""
            let position = "\\an8\\pos(\(canvasWidth / 2),\(textY))"
            output += "Dialogue: 1,\(columns){\(position)\(font)\(outline)}\(row.text)\n"
        }
        return output
    }

    static func render(primary a: [Cue], secondary b: [Cue], pairedOnly: Bool = false,
                       background: BilingualSubtitleBackground = .perLine, canvasWidth: Int = defaultWidth) throws -> String {
        guard !a.isEmpty, !b.isEmpty else { throw YouTubeTranslatedCaptions.Failure.invalidCaption }
        var output = header(background, canvasWidth: canvasWidth)
        let boundaries = Set((a + b).flatMap { [$0.start, $0.end] }).sorted()
        let latin = measurementFont(CTFontCreateWithName("Helvetica Neue" as CFString, 33, nil))
        let chineseFont = measurementFont(makeChineseFont())
        func time(_ n: Int) -> String { String(format: "%d:%02d:%02d.%02d", n / 360000, n / 6000 % 60, n / 100 % 60, n % 100) }
        var i = 0, j = 0
        for (start, end) in zip(boundaries, boundaries.dropFirst()) {
            while i + 1 < a.count && a[i + 1].start <= start { i += 1 }
            while j + 1 < b.count && b[j + 1].start <= start { j += 1 }
            let upper = a[i].start <= start && start < a[i].end ? lines(a[i].text, font: latin, canvasWidth: canvasWidth) : []
            let lower = b[j].start <= start && start < b[j].end ? lines(b[j].text, font: chineseFont, canvasWidth: canvasWidth) : []
            if pairedOnly && (upper.isEmpty || lower.isEmpty) { continue }
            let rows = upper.map { Row(text: $0.0, width: $0.1, english: true) } +
                lower.map { Row(text: $0.0, width: $0.1, english: false) }
            output += events(rows, columns: "\(time(start)),\(time(end)),Base,,0,0,0,,", background: background, canvasWidth: canvasWidth)
        }
        guard !pairedOnly || output.contains("Dialogue: 1,") else { throw YouTubeTranslatedCaptions.Failure.invalidCaption }
        return output
    }

    /// Rebuild only our downloaded ASS events, including files saved before styles were selectable.
    static func restyled(_ ass: String, background: BilingualSubtitleBackground, canvasWidth: Int = defaultWidth) -> String? {
        guard ass.hasPrefix("[Script Info]"), ass.contains("Style: Base,Helvetica Neue,33,") else { return nil }
        if ass.contains("; Yattee bilingual background: \(background.rawValue)\n"),
           ass.contains("\nLayoutResX: \(canvasWidth)\nLayoutResY: 720\n"),
           background != .perLine || ass.contains("; Centered row backdrop v2\n") { return nil }
        let latin = measurementFont(CTFontCreateWithName("Helvetica Neue" as CFString, 33, nil))
        let chineseFont = measurementFont(makeChineseFont())
        var columns = "", upper = "", lower = "", output = header(background, canvasWidth: canvasWidth)
        func reflow() -> String {
            let rows = lines(upper, font: latin, canvasWidth: canvasWidth).map { Row(text: $0.0, width: $0.1, english: true) } +
                lines(lower, font: chineseFont, canvasWidth: canvasWidth).map { Row(text: $0.0, width: $0.1, english: false) }
            return events(rows, columns: columns, background: background, canvasWidth: canvasWidth)
        }
        for line in ass.split(separator: "\n") where line.hasPrefix("Dialogue: 1,") {
            guard let begin = line.firstIndex(of: "{"), let end = line.firstIndex(of: "}"), begin < end else { return nil }
            let styling = line[begin...end]
            let english = styling.contains(#"\c&H00FFFF&"#)
            guard english || styling.contains(#"\c&HFFFFFF&"#) else { return nil }
            let next = String(line.dropFirst("Dialogue: 1,".count).prefix { $0 != "{" })
            if next != columns {
                output += reflow()
                columns = next
                upper = ""
                lower = ""
            }
            let text = String(line[line.index(after: end)...])
            if english { upper += text } else { lower += text }
        }
        guard !columns.isEmpty else { return nil }
        return output + reflow()
    }
}
