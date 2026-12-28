import Darwin
import Foundation
import wchar_h
import xlocale

private struct TerminalCells {
    let locale: locale_t

    func width(_ character: Character) -> Int {
        let scalars = character.unicodeScalars
        // A displayed emoji occupies one wide cell pair, including joined emoji and flags.
        if scalars.first?.properties.isEmoji == true &&
            (scalars.first?.properties.isEmojiPresentation == true || scalars.contains("\u{FE0F}") || scalars.contains("\u{20E3}")) {
            return 2
        }
        return scalars.reduce(0) { sum, scalar in
            let columns = wcwidth_l(wchar_t(scalar.value), locale)
            return sum + (columns < 0 ? 1 : Int(columns))
        }
    }

    func width(_ text: String) -> Int { text.reduce(0) { $0 + width($1) } }

    func pad(_ text: String, to columns: Int, rightAligned: Bool = false) -> String {
        let spaces = String(repeating: " ", count: max(0, columns - width(text)))
        return rightAligned ? spaces + text : text + spaces
    }

    func wrap(_ title: String, at columns: Int) -> [String] {
        var lines = [String]()
        var line = "", used = 0
        for character in title {
            let cells = width(character)
            if used + cells > columns && !line.isEmpty {
                lines.append(line)
                line = ""
                used = 0
            }
            line.append(character)
            used += cells
        }
        lines.append(line)
        return lines
    }
}

private func displayTitle(_ title: String) -> String {
    title.unicodeScalars.reduce(into: "") { result, scalar in
        switch scalar.properties.generalCategory {
        case .control, .lineSeparator, .paragraphSeparator: result.append(" ")
        default: result.unicodeScalars.append(scalar)
        }
    }
}

func printTrackTable(_ rows: [ProcessingRow], counts: [String: Int], total: Double?, recording: Double?) throws {
    guard let locale = newlocale(LC_CTYPE_MASK, "en_US.UTF-8", nil) else {
        throw Failure(message: "Cannot initialize UTF-8 terminal locale.")
    }
    defer { freelocale(locale) }
    let cells = TerminalCells(locale: locale)
    let header = ["No.", "title", "duration", "Rate", "Depth", "Sample type", "Action"]
    let lines = rows.map { row in
        let track = row.plan.track
        return [String(row.ordinal), displayTitle(track.title), clockTime(duration(track))]
            + row.source.textColumns + [row.action.label]
    }
    var widths = header.map(cells.width)
    for line in lines {
        for (column, value) in line.enumerated() {
            widths[column] = max(widths[column], cells.width(value))
        }
    }
    let titleColumn = 1
    let gap = "  "
    var window = winsize()
    let available = ioctl(STDOUT_FILENO, TIOCGWINSZ, &window) == 0 && window.ws_col > 0 ? Int(window.ws_col) : 80
    let fixed = widths.reduce(0, +) - widths[titleColumn] + gap.count * (widths.count - 1)
    widths[titleColumn] = min(widths[titleColumn], max(cells.width(header[titleColumn]), available - fixed))

    func printLine(_ line: [String]) {
        let fields = line.dropLast().enumerated().map { column, value in
            cells.pad(value, to: widths[column], rightAligned: column == 0 || (2...4).contains(column))
        }
        print((fields + [line[line.count - 1]]).joined(separator: gap))
    }
    printLine(header)
    let indent = String(repeating: " ", count: widths[0]) + gap
    for var line in lines {
        let parts = cells.wrap(line[titleColumn], at: widths[titleColumn])
        line[titleColumn] = parts[0]
        printLine(line)
        for part in parts.dropFirst() { print(indent + part) }
    }

    let breakdown = ProcessingAction.allCases.map { "\($0.label) \(counts[$0.rawValue, default: 0])" }
    print("\n\(rows.count) \(rows.count == 1 ? "track" : "tracks") (" + breakdown.joined(separator: ", ") + ")")
    let times = [("Total duration", clockTime(total)), ("Recording time", clockTime(recording))]
    let labelWidth = times.map { cells.width($0.0) }.max() ?? 0
    let timeWidth = times.map { cells.width($0.1) }.max() ?? 0
    for (label, time) in times {
        print(cells.pad(label, to: labelWidth) + gap + cells.pad(time, to: timeWidth, rightAligned: true))
    }
}
