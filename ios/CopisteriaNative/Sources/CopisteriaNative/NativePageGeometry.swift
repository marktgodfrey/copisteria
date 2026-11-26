import Foundation

/// Image operations used by the gallery's front.clean_page and front.unframe.
/// The morphology and box filter use SciPy's half-sample symmetric borders.
enum NativePageGeometry {
    /// Apply a separable one-dimensional window along `axis` (0 = rows, 1 = columns).
    /// The asymmetric offsets deliberately match clean()'s original even-window behavior.
    static func windowPass(_ input: [Float], width: Int, height: Int, side: Int, axis: Int, mode: Int) -> [Float] {
        precondition(width >= 0 && height >= 0 && input.count == width * height)
        precondition(side > 0 && (axis == 0 || axis == 1) && (-1...1).contains(mode))
        guard width > 0, height > 0 else { return input }
        let lower = mode == 1 ? -(side - 1) / 2 : -side / 2
        let lineLength = axis == 0 ? height : width
        let lineCount = axis == 0 ? width : height
        let extendedCount = lineLength + side - 1
        var output = [Float](repeating: 0, count: input.count)

        func reflected(_ index: Int) -> Int {
            var x = index
            while x < 0 || x >= lineLength {
                if x < 0 { x = -x - 1 }
                if x >= lineLength { x = 2 * lineLength - 1 - x }
            }
            return x
        }

        for line in 0..<lineCount {
            var deque = [Int]()
            deque.reserveCapacity(extendedCount)
            var head = 0
            var sum = 0.0
            for j in 0..<extendedCount {
                let sourcePosition = reflected(lower + j)
                let sourceIndex = axis == 0 ? sourcePosition * width + line : line * width + sourcePosition
                let value = input[sourceIndex]
                if mode == 0 {
                    sum += Double(value)
                } else {
                    while deque.count > head {
                        let tail = deque[deque.count - 1]
                        let tailPosition = reflected(lower + tail)
                        let tailIndex = axis == 0 ? tailPosition * width + line : line * width + tailPosition
                        let tailValue = input[tailIndex]
                        if mode == 1 ? tailValue <= value : tailValue >= value { deque.removeLast() }
                        else { break }
                    }
                    deque.append(j)
                }

                if j >= side {
                    let oldJ = j - side
                    if mode == 0 {
                        let oldPosition = reflected(lower + oldJ)
                        let oldIndex = axis == 0 ? oldPosition * width + line : line * width + oldPosition
                        sum -= Double(input[oldIndex])
                    }
                    while head < deque.count && deque[head] <= oldJ { head += 1 }
                }

                if j >= side - 1 {
                    let target = j - (side - 1)
                    let destinationPosition = target
                    let destination = axis == 0 ? destinationPosition * width + line : line * width + destinationPosition
                    if mode == 0 {
                        output[destination] = Float(sum / Double(side))
                    } else {
                        let extreme = deque[head]
                        let extremePosition = reflected(lower + extreme)
                        let extremeIndex = axis == 0 ? extremePosition * width + line : line * width + extremePosition
                        output[destination] = input[extremeIndex]
                    }
                }
            }
        }
        return output
    }

    static func percentile(_ values: [Float], _ fraction: Double) -> Float {
        guard !values.isEmpty else { return 0 }
        let position = Double(values.count - 1) * fraction, low = Int(position), high = min(values.count - 1, low + 1)
        var a = values
        func select(_ k: Int) -> Float {
            var left = 0, right = a.count - 1
            while left < right {
                let pivot = a[(left + right) / 2]
                var i = left, j = right
                while i <= j {
                    while a[i] < pivot { i += 1 }
                    while a[j] > pivot { j -= 1 }
                    if i <= j { a.swapAt(i, j); i += 1; j -= 1 }
                }
                if k <= j { right = j } else if k >= i { left = i } else { return a[k] }
            }
            return a[k]
        }
        let lo = select(low), hi = select(high)
        return lo + (hi - lo) * Float(position - Double(low))
    }
    static func inkMask(_ page: PreparedPage) -> [Bool] {
        let p = unframe(page)
        let paper = percentile(p.pixels, 0.5), ink = percentile(p.pixels, 0.01)
        let threshold = paper - 0.35 * max(1 / 255, paper - ink)
        return p.pixels.map { $0 < threshold }
    }
    static func unframe(_ page: PreparedPage) -> PreparedPage {
        let w = page.width, h = page.height
        guard w >= 4, h >= 4 else { return page }
        let paper = percentile(page.pixels, 0.5), ink = percentile(page.pixels, 0.01)
        let threshold = paper - 0.35 * max(1 / 255, paper - ink)
        let dark = page.pixels.map { $0 < threshold }
        func edges(_ profile: [Float]) -> (Int, Int) {
            let n = profile.count, middle = Array(profile[(n / 4)..<(3 * n / 4)])
            let cutoff = 0.5 * percentile(middle, 0.5), sliver = max(2, Int(0.01 * Double(n))), margin = max(2, Int((0.005 * Double(n)).rounded(.toNearestOrEven)))
            func inward(_ xs: [Float]) -> Int {
                var k = 0
                while k < sliver && k < n && xs[k] >= cutoff { k += 1 }
                if k == n || xs[k] >= cutoff { return 0 }
                while k < n && xs[k] < cutoff { k += 1 }
                return Double(k) <= 0.35 * Double(n) ? k + margin : 0
            }
            let a = inward(profile), b = n - inward(Array(profile.reversed()))
            return b > a ? (a,b) : (0,n)
        }
        var x0 = 0, x1 = w, y0 = 0, y1 = h
        for _ in 0..<2 {
            var cols = [Float](repeating: 0, count: w), rows = [Float](repeating: 0, count: h)
            for x in 0..<w { var sum = 0; for y in y0..<y1 { if dark[y * w + x] { sum += 1 } }; cols[x] = 1 - Float(sum) / Float(y1 - y0) }
            for y in 0..<h { var sum = 0; for x in x0..<x1 { if dark[y * w + x] { sum += 1 } }; rows[y] = 1 - Float(sum) / Float(x1 - x0) }
            (x0, x1) = edges(cols); (y0, y1) = edges(rows)
        }
        guard x0 > 0 || y0 > 0 || x1 < w || y1 < h else { return page }
        var sheet: [Float] = []
        for y in y0..<y1 { sheet.append(contentsOf: page.pixels[(y * w + x0)..<(y * w + x1)]) }
        let tone = percentile(sheet, 0.5)
        var output = [Float](repeating: tone, count: w * h)
        for y in y0..<y1 { for x in x0..<x1 { output[y * w + x] = page.pixels[y * w + x] } }
        return PreparedPage(pixels: output, width: w, height: h, sourceWidth: page.sourceWidth, sourceHeight: page.sourceHeight)
    }
    static func clean(_ page: PreparedPage) -> PreparedPage {
        let w = page.width, h = page.height
        guard w > 0, h > 0 else { return page }
        let k = max(15, min(w, h) / 30) | 1, side = max(3, k / 4), sw = (w + 3) / 4, sh = (h + 3) / 4
        var small = [Float](repeating: 0, count: sw * sh)
        for y in 0..<sh { for x in 0..<sw { small[y * sw + x] = page.pixels[(y * 4) * w + x * 4] * 255 } }
        var background = windowPass(small, width: sw, height: sh, side: side, axis: 0, mode: 1)
        background = windowPass(background, width: sw, height: sh, side: side, axis: 1, mode: 1)
        background = windowPass(background, width: sw, height: sh, side: side, axis: 0, mode: -1)
        background = windowPass(background, width: sw, height: sh, side: side, axis: 1, mode: -1)
        background = windowPass(background, width: sw, height: sh, side: side, axis: 0, mode: 0)
        background = windowPass(background, width: sw, height: sh, side: side, axis: 1, mode: 0)
        var flat = [Float](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w { flat[y * w + x] = min(1, max(0, page.pixels[y * w + x] * 255 / max(1, background[(y / 4) * sw + x / 4]))) } }
        let temporary = PreparedPage(pixels: flat, width: w, height: h, sourceWidth: page.sourceWidth, sourceHeight: page.sourceHeight)
        let mask = inkMask(temporary)
        return PreparedPage(pixels: mask.map { $0 ? 0 : 1 }, width: w, height: h, sourceWidth: page.sourceWidth, sourceHeight: page.sourceHeight)
    }
}
