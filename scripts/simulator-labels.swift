// Mobile Safari does not always expose WebKit and extension labels to AXe.
// Locate those visible controls on the simulator screenshot using on-device OCR.
import Foundation
import Vision

let image = URL(fileURLWithPath: CommandLine.arguments[1])
let request = VNRecognizeTextRequest()
request.recognitionLevel = .accurate
request.recognitionLanguages = ["en-US"]
try VNImageRequestHandler(url: image).perform([request])
let rows: [[String: Any]] = (request.results ?? []).compactMap { observation in
    guard let label = observation.topCandidates(1).first?.string else { return nil }
    let rect = observation.boundingBox
    return ["label": label, "x": rect.minX, "y": 1 - rect.maxY, "w": rect.width, "h": rect.height]
}
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: rows))
