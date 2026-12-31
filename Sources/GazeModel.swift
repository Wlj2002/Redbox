import Foundation

/// Coordinates are normalized to the calibrated display with origin at top left.
struct XY: Equatable {
    let x, y: Double
    static let center = XY(x: 0.5, y: 0.5)
    var finite: Bool { x.isFinite && y.isFinite }
    func distance(_ other: XY) -> Double { hypot(x - other.x, y - other.y) }
    func blended(_ p: XY, by t: Double) -> XY {
        XY(x: x + t * (p.x - x), y: y + t * (p.y - y))
    }
    func limited() -> XY { XY(x: min(1, max(0, x)), y: min(1, max(0, y))) }
}
func median(_ values: [Double]) -> Double {
    if values.isEmpty { return .nan }
    let v = values.sorted()
    return (v[(v.count - 1) / 2] + v[v.count / 2]) * 0.5
}
func vectorMedian(_ xs: [[Double]]) -> [Double] {
    guard let first = xs.first, xs.allSatisfy({ $0.count == first.count }) else { return [] }
    return first.indices.map { i in median(xs.map { $0[i] }) }
}
func dot(_ a: [Double], _ b: [Double]) -> Double {
    precondition(a.count == b.count)
    return a.indices.reduce(0.0) { $0 + a[$1] * b[$1] }
}

struct Pose {
    var center: XY
    var span, yaw, pitch, roll: Double
    var vector: [Double] { [center.x, center.y, span, yaw, pitch, roll] }
    static func from(_ v: [Double]) -> Self {
        Self(center: XY(x: v[0], y: v[1]), span: v[2], yaw: v[3], pitch: v[4], roll: v[5])
    }
    func close(to ref: Self, fraction: Double = 1) -> Bool {
        guard ref.span > 0 else { return false }
        let ratio = span / ref.span
        return abs(center.x - ref.center.x) <= 0.070 * fraction &&
            abs(center.y - ref.center.y) <= 0.105 * fraction &&
            abs(ratio - 1) <= 0.20 * fraction &&
            abs(yaw - ref.yaw) <= 0.22 * fraction &&
            abs(pitch - ref.pitch) <= 0.22 * fraction &&
            abs(roll - ref.roll) <= 0.18 * fraction
    }
}

/// The 6 scalar signals are binocular pupil offsets, iris darkness centroid,
/// aperture and a luminance gradient. The appearance vector is a coarse,
/// contrast-normalized pair of eye patches. All three stay in process memory.
struct Features {
    let eyes: [Double]
    let texture: [Double]
    let pose: Pose
    var valid: Bool {
        eyes.count == 6 && texture.count == 96 && pose.span > 0 &&
            (eyes + texture + pose.vector).allSatisfy { $0.isFinite && abs($0) < 100 }
    }
    static func aggregate(_ frames: [Features]) -> Features? {
        guard !frames.isEmpty, frames.allSatisfy({ $0.valid }) else { return nil }
        return Features(eyes: vectorMedian(frames.map { $0.eyes }),
                        texture: vectorMedian(frames.map { $0.texture }),
                        pose: Pose.from(vectorMedian(frames.map { $0.pose.vector })))
    }
}
struct Fixation {
    let target: XY
    let sample: Features
}

struct GazeModel {
    // Fit in the dual space. Only a 9x9 matrix has to be solved even when
    // the per-eye appearance model is included. No large model or network.
    private let mean: [Double]
    private let scale: [Double]
    private let columns: [Int]
    private let xWeights: [Double]
    private let yWeights: [Double]
    private let origin: XY
    let reference: Pose
    let crossError: Double
    let family: String

    private static func solve(_ kernel: [[Double]], _ target: [Double]) -> [Double]? {
        // Cholesky of a strictly regularized positive definite Gram matrix.
        let n = kernel.count
        var l = Array(repeating: Array(repeating: 0.0, count: n), count: n)
        var v = target
        for i in 0..<n {
            for j in 0...i {
                var value = kernel[i][j]
                for k in 0..<j { value -= l[i][k] * l[j][k] }
                if i == j {
                    guard value > 1e-10 else { return nil }
                    l[i][i] = sqrt(value)
                } else { l[i][j] = value / l[j][j] }
            }
            for j in 0..<i { v[i] -= l[i][j] * v[j] }
            v[i] /= l[i][i]
        }
        for i in (0..<n).reversed() {
            for j in (i + 1)..<n { v[i] -= l[j][i] * v[j] }
            v[i] /= l[i][i]
        }
        return v.allSatisfy(\.isFinite) ? v : nil
    }

    private struct Variant {
        let name: String
        let weights: [Double]
        let cost: Double
    }

    private static func fit(_ rows: [Fixation], variant: Variant, score: Double) -> Self? {
        let n = rows.count
        let data = rows.map { $0.sample.eyes + $0.sample.texture }
        let active = variant.weights.indices.filter { variant.weights[$0] > 0 }
        var mean: [Double] = []
        var scale: [Double] = []
        let floors = [0.013, 0.009, 0.008, 0.005, 0.012, 0.04]
        for i in active {
            let avg = data.reduce(0.0) { $0 + $1[i] } / Double(n)
            var variance = 0.0
            for d in data { variance += (d[i] - avg) * (d[i] - avg) }
            let floor = i < floors.count ? floors[i] : 0.15
            mean.append(avg)
            scale.append(variant.weights[i] / max(floor, sqrt(variance / Double(n))))
        }
        let design = data.map { d in active.indices.map { (d[active[$0]] - mean[$0]) * scale[$0] } }
        var kernel = design.map { a in design.map { dot(a, $0) } }
        for i in 0..<n { kernel[i][i] += variant.cost }
        let ox = rows.reduce(0.0) { $0 + $1.target.x } / Double(n)
        let oy = rows.reduce(0.0) { $0 + $1.target.y } / Double(n)
        guard let wx = solve(kernel, rows.map { $0.target.x - ox }),
              let wy = solve(kernel, rows.map { $0.target.y - oy }) else { return nil }
        let cx = active.indices.map { j in dot(design.map { $0[j] }, wx) }
        let cy = active.indices.map { j in dot(design.map { $0[j] }, wy) }
        let ref = Pose.from(vectorMedian(rows.map { $0.sample.pose.vector }))
        return GazeModel(mean: mean, scale: scale, columns: active, xWeights: cx, yWeights: cy,
                         origin: XY(x: ox, y: oy), reference: ref, crossError: score, family: variant.name)
    }

    static func train(_ rows: [Fixation]) -> Self? {
        guard rows.count == 9, rows.allSatisfy({ $0.sample.valid && $0.target.finite }) else { return nil }
        let ref = Pose.from(vectorMedian(rows.map { $0.sample.pose.vector }))
        guard rows.allSatisfy({ $0.sample.pose.close(to: ref) }) else { return nil }
        let variants = [
            Variant(name: "pupil", weights: [1,1,0,0,0,0] + [Double](repeating: 0, count: 96), cost: 0.22),
            Variant(name: "geometry", weights: [1,1,0.72,0.72,0.32,0.42] + [Double](repeating: 0, count: 96), cost: 0.60),
            Variant(name: "hybrid", weights: [1,1,0.66,0.66,0.28,0.36] + [Double](repeating: 0.22, count: 96), cost: 0.72),
            Variant(name: "appearance", weights: [0.20,0.20,0.50,0.50,0.18,0.32] + [Double](repeating: 0.35, count: 96), cost: 0.5)
        ]
        var best: Self?
        for variant in variants {
            // Select by leave-one-target-out errors, never by the training residual.
            var errors: [Double] = []
            for i in rows.indices {
                var others = rows
                let held = others.remove(at: i)
                guard let sub = fit(others, variant: variant, score: 0) else { break }
                let point = sub.raw(held.sample)
                errors.append(point.distance(held.target))
            }
            guard errors.count == rows.count, errors.allSatisfy(\.isFinite) else { continue }
            let error = 0.45 * median(errors) + 0.55 * sqrt(dot(errors, errors) / Double(errors.count))
            if error < (best?.crossError ?? .infinity) {
                best = fit(rows, variant: variant, score: error)
            }
        }
        guard let model = best, model.crossError < 0.31 else { return nil }
        // Avoid a model that only follows one axis or collapses to the midpoint.
        let fitted = rows.map { model.raw($0.sample) }
        guard let minX = fitted.map(\.x).min(), let maxX = fitted.map(\.x).max(),
              let minY = fitted.map(\.y).min(), let maxY = fitted.map(\.y).max(),
              maxX - minX > 0.46, maxY - minY > 0.46 else { return nil }
        return model
    }

    func raw(_ sample: Features) -> XY {
        let data = sample.eyes + sample.texture
        guard sample.valid else { return XY(x: .nan, y: .nan) }
        let v = columns.indices.map { (data[columns[$0]] - mean[$0]) * scale[$0] }
        return XY(x: origin.x + dot(v, xWeights), y: origin.y + dot(v, yWeights))
    }
}

struct Validation {
    let medianPoints: Double
    let worstPoints: Double
    let diagonal: Double
    var usable: Bool { medianPoints / diagonal <= 0.14 && worstPoints / diagonal <= 0.25 }
    var coarse: Bool { medianPoints / diagonal > 0.065 }
    init?(_ model: GazeModel, validation: [Fixation], size: XY) {
        guard validation.count == 4, size.finite, size.x > 0, size.y > 0 else { return nil }
        var errors: [Double] = []
        for row in validation {
            guard model.reference.close(to: row.sample.pose) else { return nil }
            let p = model.raw(row.sample)
            guard p.finite else { return nil }
            errors.append(hypot(size.x * (p.x - row.target.x), size.y * (p.y - row.target.y)))
        }
        diagonal = hypot(size.x, size.y)
        medianPoints = median(errors)
        worstPoints = errors.max() ?? .infinity
    }
}
