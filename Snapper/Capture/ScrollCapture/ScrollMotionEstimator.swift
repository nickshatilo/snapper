import Accelerate
import AppKit

struct ScrollMotionEstimate {
    let verticalShift: Int
    let confidence: Double
}

/// Result of comparing a frame against the last accepted frame.
enum ScrollMotionAnalysis {
    /// Content moved up by `verticalShift` source pixels.
    case moved(ScrollMotionEstimate)
    /// The frames are effectively identical: nothing scrolled.
    case stationary
    /// Something changed, but no downward shift explains it clearly better
    /// than "no motion" (flat content, animation, overshoot past the window).
    case ambiguous
}

struct ScrollMotionEstimator {
    // Compress columns only. Keeping every row avoids rounding a 1px shift
    // away and aliasing regularly spaced lines of text on Retina displays.
    private let workingWidth = 64
    private let maxShiftRatio = 0.42

    func estimate(previous: CGImage, current: CGImage) -> ScrollMotionEstimate? {
        if case let .moved(estimate) = analyze(previous: previous, current: current) {
            return estimate
        }
        return nil
    }

    func analyze(previous: CGImage, current: CGImage) -> ScrollMotionAnalysis {
        let height = previous.height
        let width = min(workingWidth, previous.width)
        guard previous.width == current.width, height == current.height,
              width >= 8, height >= 8,
              let first = rows(previous, width: width),
              let second = rows(current, width: width) else { return .ambiguous }

        // Skip the edges (scrollbars, side chrome) and sticky top/bottom bars.
        let top = height * 14 / 100
        let bottom = height - height * 12 / 100
        return first.withUnsafeBufferPointer { a in
            second.withUnsafeBufferPointer { b in
                // Mean squared error over the overlap, in source row units.
                func score(_ shift: Int, from start: Int, to end: Int) -> Double {
                    let count = (end - start) * width
                    var distance: Float = 0
                    vDSP_distancesq(a.baseAddress! + (start + shift) * width, 1,
                                    b.baseAddress! + start * width, 1, &distance, vDSP_Length(count))
                    return Double(distance) / Double(count)
                }

                let stationary = score(0, from: top, to: bottom)
                if stationary < 0.25 {
                    return score(0, from: 0, to: height) < 0.25 ? .stationary : .ambiguous
                }

                var best = Double.infinity
                var runnerUp = Double.infinity
                var offset = 0
                for shift in 1...Int(Double(height) * maxShiftRatio) {
                    let error = score(shift, from: top, to: bottom - shift)
                    if error < best {
                        runnerUp = best
                        best = error
                        offset = shift
                    } else if error < runnerUp {
                        runnerUp = error
                    }
                }

                // Repeated rows can give multiple equally good answers. Also
                // reject apparent matches produced by clipping all the changes
                // out of the overlap, leaving only blank paper.
                let baseline = min(stationary, score(0, from: top, to: bottom - offset))
                guard baseline >= 0.25, best < baseline * 0.5,
                      runnerUp > best * 1.05 + 0.001 else { return .ambiguous }
                return .moved(ScrollMotionEstimate(verticalShift: offset, confidence: 1 - best / baseline))
            }
        }
    }

    private func rows(_ image: CGImage, width: Int) -> [Float]? {
        let count = width * image.height
        var bytes = [UInt8](repeating: 0, count: count)
        let rendered = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            let inset = CGFloat(width) * 0.08
            context.draw(image, in: CGRect(x: -inset, y: 0, width: CGFloat(width) + 2 * inset,
                                           height: CGFloat(image.height)))
            return true
        }
        guard rendered else { return nil }
        var values = [Float](repeating: 0, count: count)
        vDSP_vfltu8(bytes, 1, &values, 1, vDSP_Length(count))
        return values
    }
}
