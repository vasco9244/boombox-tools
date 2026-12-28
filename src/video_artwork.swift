import Foundation
import ImageIO

// All coordinates refer to the first decoded frame, before any scaling or JPEG encoding.
struct VideoArtwork {
    let file: URL
    let width: Int
    let height: Int
    let left: Int
    let right: Int
    let top: Int
    let bottom: Int
    let hasPlayButton: Bool

    var activeWidth: Int { width - left - right }
    var activeHeight: Int { height - top - bottom }
    var side: Int { min(activeWidth, activeHeight) }
    var x: Int { left + (activeWidth - side) / 2 }
    var y: Int { top + (activeHeight - side) / 2 }
    var squareFilter: String { "crop=\(side):\(side):\(x):\(y):exact=1,setsar=1" }

    // The downloaded file's short edge is an upper bound, even for a rotated
    // image. When ImageIO can't read the header, let FFmpeg try the file.
    static func upperBound(_ file: URL) -> Int? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              min(width, height) > 0 else { return nil }
        return min(width, height)
    }

    static func inspect(_ file: URL, ffmpeg: URL) throws -> VideoArtwork {
        // FFmpeg's binary PPM carries dimensions and RGB in one bounded pipe read.
        let frame = try ImportProcesses.output(ffmpeg, [
            "-nostdin", "-v", "error", "-xerror", "-i", file.path, "-frames:v", "1",
            "-pix_fmt", "rgb24", "-c:v", "ppm", "-f", "image2pipe", "pipe:1"
        ], timeout: 30)
        let header = frame.prefix(64).split(separator: 10, maxSplits: 3, omittingEmptySubsequences: false)
        guard header.count == 4, header[0].elementsEqual("P6".utf8), header[2].elementsEqual("255".utf8) else {
            throw MusicImportError("Cannot verify thumbnail pixel format.")
        }
        let size = String(decoding: header[1], as: UTF8.self).split(separator: " ")
        let offset = header[3].startIndex
        guard size.count == 2, let width = Int(size[0]), let height = Int(size[1]),
              width > 0, height > 0, width <= frame.count / 3, height <= frame.count / (3 * width),
              frame.count - offset == 3 * width * height else {
            throw MusicImportError("Cannot verify thumbnail dimensions.")
        }
        return frame.withUnsafeBytes { bytes in
            let pixels = UnsafeRawBufferPointer(rebasing: bytes[offset...])
            let horizontal = BlackBands(length: width, depth: height, step: 3, stride: width * 3)
            let vertical = BlackBands(length: height, depth: width, step: width * 3, stride: 3)
            let (top, bottom) = horizontal.detect(in: pixels)
            let (left, right) = vertical.detect(in: pixels)
            return VideoArtwork(file: file, width: width, height: height, left: left, right: right,
                                top: top, bottom: bottom,
                                hasPlayButton: PlayButton(width: width, height: height).detect(in: pixels))
        }
    }
}

// A centered white triangle alone can be artwork. Also require the edge of
// a darker, concentric disc, even on an image with a textured background.
private struct PlayButton {
    let width: Int
    let height: Int

    func detect(in pixels: UnsafeRawBufferPointer) -> Bool {
        let cx = width / 2, cy = height / 2, side = min(width, height)
        func white(_ x: Int, _ y: Int) -> Bool {
            let i = (y * width + x) * 3
            let r = pixels[i], g = pixels[i + 1], b = pixels[i + 2]
            let low = min(r, g, b)
            return low >= 204 && max(r, g, b) - low <= 42
        }
        guard side >= 40, white(cx, cy) else { return false }

        // Infer the scale from the glyph, not an image kind or a fixed icon size.
        var left = cx, end = cx + 1
        while left > 0 && white(left - 1, cy) { left -= 1 }
        while end < width && white(end, cy) { end += 1 }
        let span = end - left
        guard span >= max(6, side / 32), span <= side / 3,
              min(cx - left, end - cx) * 4 >= span else { return false }

        // Across a right-pointing triangle the vertical runs taper from a
        // broad base to a narrow tip and stay symmetric about the center.
        func thickness(_ tenths: Int) -> Int {
            let x = left + span * tenths / 10
            var up = 0, down = 0
            while up < span && white(x, cy - up) { up += 1 }
            while down < span && white(x, cy + down) { down += 1 }
            return abs(up - down) <= max(2, span / 10) ? up + down - 1 : 0
        }
        let base = thickness(1), middle = thickness(5), tip = thickness(8)
        guard base * 10 >= 6 * span, base * 10 <= 17 * span,
              middle * 10 >= 4 * base, middle * 10 <= 8 * base,
              tip > 0, tip * 10 <= 7 * middle else { return false }

        // Look for a consistent outward brightness increase at the same radius
        // across independent arcs. A single edge or a plain arrow is insufficient.
        let gap = max(2, span / 28)
        let last = min(2 * span, side / 2 - gap - 1)
        let first = span * 4 / 5
        guard last >= first else { return false }
        let rays = (0..<48).map { n -> (Double, Double) in
            let angle = Double(n) * .pi / 24
            return (cos(angle), sin(angle))
        }
        for radius in stride(from: first, through: last, by: max(1, gap / 2)) {
            var hits = 0, strong = 0, reverse = 0, arcs = 0
            for (index, ray) in rays.enumerated() {
                func level(_ r: Int) -> Int {
                    let x = cx + Int((ray.0 * Double(r)).rounded())
                    let y = cy + Int((ray.1 * Double(r)).rounded())
                    let i = (y * width + x) * 3
                    return (Int(pixels[i]) + 2 * Int(pixels[i + 1]) + Int(pixels[i + 2])) / 4
                }
                let inside = level(radius - gap), outside = level(radius + gap)
                if outside - inside >= max(4, outside / 6) {
                    hits += 1
                    if outside - inside >= 8 { strong += 1 }
                    arcs |= 1 << (index / 6)
                } else if inside - outside >= max(4, inside / 6) { reverse += 1 }
            }
            // In shadows a translucent disc produces a small absolute change.
            // Accept weak edges only if the outward jumps clearly predominate.
            if hits >= 16 && arcs.nonzeroBitCount >= 5 && (strong >= 16 || hits >= 2 * reverse) { return true }
        }
        return false
    }
}

// Inspect a pair of opposing edges. 'step' moves along a line, 'stride' moves
// one pixel into the image. Keep native precision on the axis being cropped.
private struct BlackBands {
    let length: Int
    let depth: Int
    let step: Int
    let stride: Int

    private struct Line {
        let mean: Double
        let deviation: Double
        let neutralBlack: Double
        let visible: Double
        let chromatic: Double
        let chroma: Double
        let tinted: Double

        // A uniformly dark, saturated color (e.g. navy) is part of the picture.
        // Require coverage across the line to ignore isolated highlights.
        var isBand: Bool { mean <= 24 && deviation <= 9 && neutralBlack >= 0.97 }
        var isBright: Bool { visible >= 0.55 && mean >= 36 }
        var isDetailed: Bool { chromatic >= 0.40 || (neutralBlack <= 0.60 && deviation >= 20) }
    }

    private func scan(_ pixels: UnsafeRawBufferPointer, at index: Int) -> Line {
        let count = min(length, 512)
        var sum = 0, squares = 0, black = 0, visible = 0, chromatic = 0, saturation = 0, tinted = 0
        for i in 0..<count {
            let position = index * stride + ((2 * i + 1) * length / (2 * count)) * step
            let r = Int(pixels[position]), g = Int(pixels[position + 1]), b = Int(pixels[position + 2])
            let high = max(r, g, b), chroma = high - min(r, g, b)
            let value = (r + 2 * g + b) / 4
            sum += value
            squares += value * value
            if high <= 40 && chroma <= 16 { black += 1 }
            if high >= 52 { visible += 1 }
            saturation += chroma
            if chroma >= 10 { tinted += 1 }
            if chroma >= 24 { chromatic += 1 }
        }
        let n = Double(count), mean = Double(sum) / n
        return Line(mean: mean, deviation: sqrt(max(0, Double(squares) / n - mean * mean)),
                    neutralBlack: Double(black) / n, visible: Double(visible) / n,
                    chromatic: Double(chromatic) / n, chroma: Double(saturation) / n, tinted: Double(tinted) / n)
    }

    private struct Edge {
        let width: Int
        let level: Double
        let nextBand: Double?
    }

    private func edge(_ pixels: UnsafeRawBufferPointer, reversed: Bool, from offset: Int) -> Edge? {
        func line(_ distance: Int) -> Line {
            scan(pixels, at: reversed ? depth - 1 - distance : distance)
        }
        // Start just inside a second layer to avoid the blurred black-to-black transition.
        let start = offset == 0 ? 0 : offset + 2
        let limit = depth / 3, minimum = max(3, depth / 100)
        guard start < limit else { return nil }
        let first = line(start)
        guard first.isBand else { return nil }
        var distance = start + 1
        var drift = 0.0
        while distance < limit {
            let sample = line(distance)
            guard sample.isBand && abs(sample.mean - first.mean) <= 6 else { break }
            drift += abs(sample.mean - first.mean)
            distance += 1
        }
        guard distance - offset >= minimum, distance < limit else { return nil }

        // Confirm a distinct, stable black level before peeling a second pair.
        // A gradient, a few ringing pixels or a caption must not count as a layer.
        let inner = line(distance + 2)
        if inner.isBand, drift <= 2 * Double(distance - start), abs(inner.mean - first.mean) >= 9,
           (distance..<(distance + 2 + minimum)).allSatisfy({ index in
               let sample = line(index)
               return sample.isBand && (index < distance + 2 || abs(sample.mean - inner.mean) <= 4)
           }) {
            return Edge(width: distance, level: first.mean, nextBand: inner.mean)
        }

        // Chroma can bleed several pixels into neutral rows. Prefer a nearby
        // strong luminance transition, otherwise keep a dark colored boundary.
        var detail: Int?
        var sawStroke = false
        for boundary in distance..<min(distance + 7, limit) {
            let inside = line(boundary)
            // A separate bright stroke surrounded by black may be a subtitle
            // just outside the picture. Do not step over it as JPEG ringing.
            if sawStroke && inside.isBand { return nil }
            if inside.deviation >= 30 && inside.visible > 0 { sawStroke = true }
            let next = line(boundary + 1), interior = line(boundary + 2)
            if inside.isDetailed && next.isDetailed && interior.isDetailed && detail == nil {
                detail = boundary + (inside.chroma < max(next.chroma, interior.chroma) * 0.60 ? 1 : 0)
            }
            if let detail, boundary > detail + 3 { break }
            guard inside.isBright, inside.mean - first.mean >= 28, next.isBright, interior.isBright else { continue }
            let threshold = first.mean + (max(next.mean, interior.mean) - first.mean) * 0.75
            // At most two mixed pixels separate a resampled edge from the picture.
            var extra = 0
            if inside.mean < threshold && inside.mean < next.mean {
                extra = next.mean >= threshold ? 1 : 2
            }
            return Edge(width: boundary + extra, level: first.mean, nextBand: nil)
        }
        // On a very dark picture the transition can be almost entirely in
        // color. Require a stable neutral strip and a sustained rise in chroma
        // over a broad area, not a small saturated object on black.
        if detail == nil, first.chroma <= 3, drift <= 2 * Double(distance - start),
           (2...5).allSatisfy({ offset in
               let sample = line(distance + offset)
               return sample.chroma >= first.chroma + 9 && sample.tinted >= 0.45
           }) {
            detail = distance + (line(distance).chroma < inner.chroma * 0.75 ? 1 : 0)
        }
        return detail.map { Edge(width: $0, level: first.mean, nextBand: nil) }
    }

    // A dark pattern can have the same mean and chroma as the bars.
    // Compare aligned samples with the outer line: perpendicular black
    // margins then cancel out instead of looking like picture detail.
    private func textureEdge(_ pixels: UnsafeRawBufferPointer, reversed: Bool, from offset: Int) -> Edge? {
        let start = offset == 0 ? 0 : offset + 2
        let limit = depth / 3, minimum = max(3, depth / 100)
        guard start < limit else { return nil }
        func index(_ d: Int) -> Int { reversed ? depth - 1 - d : d }
        let first = scan(pixels, at: index(start))
        guard first.isBand, first.chroma <= 3 else { return nil }
        let count = min(length, 512)
        func level(_ d: Int, _ i: Int) -> Int {
            let p = index(d) * stride + ((2 * i + 1) * length / (2 * count)) * step
            return (Int(pixels[p]) + 2 * Int(pixels[p + 1]) + Int(pixels[p + 2])) / 4
        }
        let reference = (0..<count).map { level(start, $0) }
        var boundary: Int?
        var drift = 0
        var transition = false
        for d in (start + 1)..<min(depth, limit + 5) {
            var changed = 0, absolute = 0, textured = 0
            var occupied = [Int]()
            for sector in 0..<8 {
                let range = (sector * count / 8)..<((sector + 1) * count / 8)
                var hits = 0, sum = 0, squares = 0
                for i in range {
                    let delta = level(d, i) - reference[i]
                    absolute += abs(delta)
                    sum += delta
                    squares += delta * delta
                    if abs(delta) >= 7 { hits += 1 }
                }
                changed += hits
                let n = range.count
                if hits * 16 >= n {
                    occupied.append(sector)
                    // Local standard deviation >= 4. A flat panel on black
                    // can have a large global deviation but only two edges.
                    if squares * n - sum * sum >= 16 * n * n { textured += 1 }
                }
            }
            // Never search past a stroke or a gradual fade to find a better
            // edge. Only the first sustained change after a flat strip counts.
            // An onset needs |ΔY| >= 7 over at least 1/12 of the line.
            if boundary == nil && changed * 12 < count {
                drift += absolute
                guard !transition, d < limit, absolute <= 3 * count, drift <= count * (d - start) else { return nil }
                let strip = scan(pixels, at: index(d))
                guard strip.visible == 0 else { return nil }
                // Allow one line of JPEG bleed immediately before the onset.
                // A faint or colored stroke followed by black vetoes the crop.
                transition = !strip.isBand || changed * 32 >= count
                continue
            }
            guard d - offset >= minimum, changed * 12 >= count else { return nil }
            if boundary == nil { boundary = d }
            // A few lights on black or a localized caption are insufficient.
            // Allow two transition lines, then require four broad lines.
            if let boundary, d >= boundary + 2 {
                guard occupied.count >= 4, textured >= 3,
                      let low = occupied.first, let high = occupied.last, high - low >= 4 else { return nil }
                if d == boundary + 5 {
                    return Edge(width: boundary, level: first.mean, nextBand: nil)
                }
            }
        }
        return nil
    }

    func detect(in pixels: UnsafeRawBufferPointer) -> (Int, Int) {
        guard depth >= 12, length >= 12 else { return (0, 0) }
        var start = 0, end = 0
        // Match each pair independently. If subtitles interrupt the inner
        // strip, keep that entire region, while still removing the outer pair.
        for _ in 0..<2 {
            var leading = edge(pixels, reversed: false, from: start)
            var trailing = edge(pixels, reversed: true, from: end)
            // Keep an established pair intact. For an incomplete pair, use
            // the same onset on both sides when the texture supports it.
            if leading == nil || trailing == nil {
                leading = textureEdge(pixels, reversed: false, from: start) ?? leading
                trailing = textureEdge(pixels, reversed: true, from: end) ?? trailing
            }
            guard let a = leading, let b = trailing,
                  abs(a.width - b.width) <= max(3, min(a.width, b.width) / 12),
                  abs(a.level - b.level) <= 6 else { break }
            if a.nextBand == nil && b.nextBand == nil { return (a.width, b.width) }
            guard let innerA = a.nextBand, let innerB = b.nextBand, abs(innerA - innerB) <= 6 else { break }
            start = a.width
            end = b.width
        }
        return (start, end)
    }
}
