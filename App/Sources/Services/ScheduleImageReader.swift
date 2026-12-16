import Foundation
import AppKit
import Vision
import OSLog
import ABBOCore

/// Reads a weekly timetable (like Loyola's "Spring 2027 Schedule") from a picture, entirely on the Mac:
/// Vision finds the day headers, hour labels and course codes; the class boxes' top and bottom edges
/// are measured from the pixels to get start and end times. No AI and no internet needed.
enum ScheduleImageReader {
    static let log = Logger(subsystem: "com.lucabati.abbo", category: "timetable")
    struct Word {
        var text: String
        var rect: CGRect   // pixels, origin at the top left
    }

    nonisolated static func read(imageAt path: String) async -> [ScheduleGridEntry] {
        guard let image = NSImage(contentsOfFile: path),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }
        let words = await recognizeWords(cgImage)
        guard let pixels = PixelBuffer(cgImage) else { return [] }
        let found = entries(from: words, pixels: pixels)
        log.notice("Timetable reader: \(cgImage.width)x\(cgImage.height), \(words.count) words, \(found.count) entries. Words: \(words.prefix(80).map(\.text).joined(separator: " | "), privacy: .public)")
        return found
    }

    // MARK: Text recognition

    nonisolated static func recognizeWords(_ image: CGImage) async -> [Word] {
        let width = CGFloat(image.width), height = CGFloat(image.height)
        return await withCheckedContinuation { continuation in
            let request = VNRecognizeTextRequest { @Sendable request, _ in
                var words: [Word] = []
                for observation in (request.results as? [VNRecognizedTextObservation]) ?? [] {
                    guard let candidate = observation.topCandidates(1).first else { continue }
                    let string = candidate.string
                    var pieces: [(String, CGRect)] = []
                    string.enumerateSubstrings(in: string.startIndex..., options: .byWords) { _, range, _, _ in
                        // Keep codes like "BA-B101-002" whole: expand to the surrounding non-space run.
                        var lower = range.lowerBound, upper = range.upperBound
                        while lower > string.startIndex, !string[string.index(before: lower)].isWhitespace { lower = string.index(before: lower) }
                        while upper < string.endIndex, !string[upper].isWhitespace { upper = string.index(after: upper) }
                        let full = lower..<upper
                        if pieces.last.map({ $0.0 == String(string[full]) }) == true { return }
                        guard let box = try? candidate.boundingBox(for: full)?.boundingBox else { return }
                        let rect = CGRect(x: box.minX * width, y: (1 - box.maxY) * height, width: box.width * width, height: box.height * height)
                        pieces.append((String(string[full]), rect))
                    }
                    if pieces.isEmpty {
                        let box = observation.boundingBox
                        pieces = [(string, CGRect(x: box.minX * width, y: (1 - box.maxY) * height, width: box.width * width, height: box.height * height))]
                    }
                    // Join "7" + "am" into one hour label.
                    var merged: [(String, CGRect)] = []
                    for piece in pieces {
                        let lower = piece.0.lowercased()
                        if (lower == "am" || lower == "pm"), let last = merged.last, Int(last.0) != nil {
                            merged[merged.count - 1] = (last.0 + lower, last.1.union(piece.1))
                        } else {
                            merged.append(piece)
                        }
                    }
                    words += merged.map { Word(text: $0.0.trimmingCharacters(in: .punctuationCharacters.subtracting(CharacterSet(charactersIn: "-"))), rect: $0.1) }
                }
                continuation.resume(returning: words)
            }
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.minimumTextHeight = 0.004   // course codes in a full-screen screenshot are tiny
            let handler = VNImageRequestHandler(cgImage: image)
            do { try handler.perform([request]) } catch { continuation.resume(returning: []) }
        }
    }

    // MARK: Grid analysis

    static let dayNames: [String: Int] = [
        "sun": 1, "mon": 2, "tue": 3, "wed": 4, "thu": 5, "fri": 6, "sat": 7,
        "sunday": 1, "monday": 2, "tuesday": 3, "wednesday": 4, "thursday": 5, "friday": 6, "saturday": 7,
        "dom": 1, "lun": 2, "mar": 3, "mer": 4, "gio": 5, "ven": 6, "sab": 7,
        "domenica": 1, "lunedì": 2, "martedì": 3, "mercoledì": 4, "giovedì": 5, "venerdì": 6, "sabato": 7,
        "mié": 4, "jue": 5, "vie": 6, "lunes": 2, "martes": 3, "miércoles": 4, "jueves": 5, "viernes": 6, "domingo": 1,
    ]

    nonisolated static func hourValue(_ text: String) -> Double? {
        let lower = text.lowercased().replacingOccurrences(of: " ", with: "")
        var body = lower
        var meridiem = ""
        for suffix in ["am", "pm"] where body.hasSuffix(suffix) { meridiem = suffix; body = String(body.dropLast(2)) }
        let parts = body.split(separator: ":")
        guard let first = parts.first, var hour = Int(first), (0...24).contains(hour), parts.count <= 2 else { return nil }
        if parts.count == 2 { guard parts[1] == "00" else { return nil } }
        if meridiem.isEmpty && parts.count == 1 { return nil }   // a bare number is not an hour label
        if meridiem == "pm", hour < 12 { hour += 12 }
        if meridiem == "am", hour == 12 { hour = 0 }
        return Double(hour)
    }

    nonisolated static func entries(from words: [Word], pixels: PixelBuffer) -> [ScheduleGridEntry] {
        // 1. Day header row: the row with the most distinct day names.
        let dayWords = words.compactMap { word -> (Word, Int)? in
            dayNames[word.text.lowercased()].map { (word, $0) }
        }
        var bestRow: [(Word, Int)] = []
        for (word, _) in dayWords {
            let row = dayWords.filter { abs($0.0.rect.midY - word.rect.midY) < max(8, word.rect.height) }
            if Set(row.map(\.1)).count > Set(bestRow.map(\.1)).count { bestRow = row }
        }
        guard Set(bestRow.map(\.1)).count >= 3 else { return [] }
        var columns: [Int: CGFloat] = [:]
        for (word, day) in bestRow { columns[day] = word.rect.midX }
        let headerBottom = bestRow.map(\.0.rect.maxY).max() ?? 0
        let sortedX = columns.values.sorted()
        let spacing = zip(sortedX.dropFirst(), sortedX).map { $0 - $1 }.min() ?? 100

        // 2. Hour labels on the left, fitted to a straight line: y = a + b * hour.
        let firstColumn = sortedX.first ?? 0
        let hours = words.compactMap { word -> (Double, CGFloat)? in
            guard word.rect.minY > headerBottom, word.rect.maxX < firstColumn - spacing * 0.3, let h = hourValue(word.text) else { return nil }
            return (h, word.rect.minY)
        }
        guard hours.count >= 2 else { return [] }
        let n = Double(hours.count)
        let meanH = hours.map(\.0).reduce(0, +) / n
        let meanY = hours.map { Double($0.1) }.reduce(0, +) / n
        let cov = hours.map { ($0.0 - meanH) * (Double($0.1) - meanY) }.reduce(0, +)
        let varH = hours.map { ($0.0 - meanH) * ($0.0 - meanH) }.reduce(0, +)
        guard varH > 0 else { return [] }
        let b = cov / varH
        guard b > 5 else { return [] }
        let lineA = meanY - b * meanH - 0.095 * b     // the hour line sits a little above its label (measured on Ellucian grids)
        let gridLeft = hours.map { _ in firstColumn - spacing * 0.6 }.first ?? 0
        let lastHour = hours.map(\.0).max() ?? 0
        let gridBottom = CGFloat(lineA + b * (lastHour + 1))

        func time(atY y: Double) -> LocalCommand.TimeOfDay {
            let minutes = Int((((y - lineA) / b) * 60 / 5).rounded()) * 5
            let clamped = max(0, min(24 * 60 - 5, minutes))
            return .init(hour: clamped / 60, minute: clamped % 60)
        }

        // 3. Course labels inside the grid, and the box around each one.
        var result: [ScheduleGridEntry] = []
        var usedBoxes: [(Int, Double, Double)] = []
        for word in words.sorted(by: { $0.rect.minY < $1.rect.minY }) {
            let text = word.text
            guard word.rect.minY > headerBottom, word.rect.maxY < gridBottom, word.rect.minX > gridLeft,
                  text.count >= 4, text.rangeOfCharacter(from: .letters) != nil, text.rangeOfCharacter(from: .decimalDigits) != nil,
                  hourValue(text) == nil, dayNames[text.lowercased()] == nil else { continue }
            guard let (day, center) = columns.min(by: { abs($0.value - word.rect.midX) < abs($1.value - word.rect.midX) }),
                  abs(center - word.rect.midX) < spacing * 0.6 else { continue }
            guard let box = pixels.boxEdges(aroundX: max(0, Int(word.rect.minX) - 5), labelTop: Int(word.rect.minY),
                                            labelBottom: Int(word.rect.maxY), limit: Int(b * 6)) else { continue }
            let startY = Double(box.top)
            let endY = Double(box.bottom) + 0.12 * b
            // A second text line inside the same box (room, title) is not a new class.
            if usedBoxes.contains(where: { $0.0 == day && startY >= $0.1 - 2 && startY <= $0.2 }) { continue }
            usedBoxes.append((day, startY, endY))
            let start = time(atY: startY)
            var end = time(atY: endY)
            if end.hour * 60 + end.minute <= start.hour * 60 + start.minute { end = .init(hour: min(23, start.hour + 1), minute: start.minute) }
            result.append(ScheduleGridEntry(title: text, weekday: day, start: start, end: end))
        }
        return result
    }
}

/// RGBA pixels of an image, for measuring where a coloured class box starts and ends.
struct PixelBuffer: @unchecked Sendable {
    let width: Int
    let height: Int
    private let data: [UInt8]

    init?(_ image: CGImage) {
        let width = image.width
        let height = image.height
        self.width = width
        self.height = height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let ok = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { return nil }
        data = bytes
    }

    /// Row 0 is the top of the image.
    func color(_ x: Int, _ y: Int) -> (Int, Int, Int) {
        let i = (y * width + x) * 4
        return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
    }

    private func distance(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> Int {
        abs(a.0 - b.0) + abs(a.1 - b.1) + abs(a.2 - b.2)
    }

    /// Scans up and down from a label, left of its text, until the box fill colour ends.
    func boxEdges(aroundX x: Int, labelTop: Int, labelBottom: Int, limit: Int) -> (top: Int, bottom: Int)? {
        guard x < width, labelTop >= 0, labelBottom < height else { return nil }
        let middle = (labelTop + labelBottom) / 2
        let fill = color(x, middle)
        var top = middle
        while top > 0, middle - top < limit, distance(color(x, top - 1), fill) < 60 { top -= 1 }
        var bottom = middle
        while bottom < height - 1, bottom - middle < limit, distance(color(x, bottom + 1), fill) < 60 { bottom += 1 }
        guard bottom - top > (labelBottom - labelTop) else { return nil }
        return (top, bottom)
    }
}
