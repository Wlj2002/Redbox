import Foundation

enum TrackingIssue: String, Error {
    case absent = "请正对摄像头，保持双眼可见"
    case many = "检测到多张人脸，请单独面对屏幕"
    case distant = "请稍微靠近屏幕"
    case direction = "请保持头部正对屏幕"
    case blink = "等待双眼睁开"
    case light = "请增加面部光线，避开镜片反光"
    case moved = "头部位置变化较大，请回到原位"
    case lost = "正在重新定位视线"
    case outside = "请看向内建显示器"
    case slow = "图像延迟过高，正在等待新画面"
}

struct EyeLandmarks {
    var outline: [XY]
    var pupil: XY?
}

struct EyePair {
    var left, right: EyeLandmarks
    var yaw, pitch: Double
}

struct EyeSampler {
    /// Coordinates in image pixels, top-left origin. The texture callback
    /// supplies only luminance. No camera buffer survives this call.
    static func measure(_ face: EyePair, width: Int, height: Int, luma: (Double,Double) -> Double) throws -> Features {
        guard width > 0, height > 0, abs(face.yaw) < 0.52, abs(face.pitch) < 0.50 else { throw TrackingIssue.direction }
        struct Eye {
            let center: XY
            let width, opening: Double
            let feature, patch: [Double]
        }
        func read(_ eye: EyeLandmarks) throws -> Eye {
            guard eye.outline.count >= 5,
                  eye.outline.allSatisfy({ $0.finite }),
                  let a = eye.outline.min(by: { $0.x < $1.x }),
                  let b = eye.outline.max(by: { $0.x < $1.x }) else { throw TrackingIssue.absent }
            let w = a.distance(b)
            guard w >= 15 else { throw TrackingIssue.distant }
            let cx = (a.x + b.x) / 2, cy = (a.y + b.y) / 2
            let dx = b.x - a.x, dy = b.y - a.y
            func local(_ p: XY) -> XY {
                XY(x: ((p.x-cx)*dx + (p.y-cy)*dy) / (w*w), y: ((p.y-cy)*dx - (p.x-cx)*dy) / (w*w))
            }
            let yValues = eye.outline.map { local($0).y }
            let top = yValues.min()!, bottom = yValues.max()!, aperture = bottom - top
            guard aperture > 0.107, aperture < 0.65 else { throw TrackingIssue.blink }
            let mid = (top+bottom)/2
            // A roll-normalized strip of the eye. Sample a few sub-pixels
            // per cell so the descriptor is insensitive to a one-pixel shift.
            var patch: [Double] = []
            var exposure = 0.0, sumSquares = 0.0
            for row in 0..<6 {
                for col in 0..<8 {
                    var value = 0.0
                    for oy in [0.25,0.75] {
                        for ox in [0.25,0.75] {
                            let u = ((Double(col)+ox)/8 - 0.5) * 0.9
                            let v = ((Double(row)+oy)/6 - 0.5) * 0.43 + mid
                            let x = cx + u*dx - v*dy, y = cy + u*dy + v*dx
                            guard x >= 0, x < Double(width-1), y >= 0, y < Double(height-1) else { throw TrackingIssue.absent }
                            value += luma(x,y) * 0.25
                        }
                    }
                    exposure += value; sumSquares += value*value
                    patch.append(value)
                }
            }
            exposure /= 48
            let contrast = sqrt(max(0, sumSquares/48 - exposure*exposure))
            guard contrast >= 4.0, exposure >= 14, exposure < 247 else { throw TrackingIssue.light }
            var mass = 0.0, sx = 0.0, sy = 0.0, gradient = 0.0
            for i in patch.indices {
                let u = ((Double(i%8)+0.5)/8 - 0.5) * 0.9
                let v = ((Double(i/8)+0.5)/6 - 0.5) * 0.43
                let z = max(-2.5,min(2.5,(patch[i]-exposure)/contrast))
                patch[i] = z
                // A downweighted rim suppresses eyelids, lashes and glasses.
                let weight = max(0, 0.55-z) * exp(-2*u*u - 34*v*v)
                sx += u*weight; sy += v*weight; mass += weight
                gradient += v*z
            }
            guard mass > 0 else { throw TrackingIssue.light }
            let dark = XY(x: sx/mass, y: sy/mass)
            let pupil = eye.pupil.map(local)
            let p: XY
            if let pupil, pupil.finite, abs(pupil.x) <= 0.45, abs(pupil.y-mid) <= aperture*0.75 {
                p = XY(x: pupil.x, y: pupil.y - mid)
            } else {
                // Vision may supply an outline without a pupil.
                p = dark
            }
            return Eye(center: XY(x:cx,y:cy), width:w, opening:aperture,
                       feature:[p.x,p.y,dark.x,dark.y,aperture,gradient/48], patch:patch)
        }
        let a = try read(face.left), b = try read(face.right)
        let span = a.center.distance(b.center)
        guard span >= Double(width)*0.062, span > 2*min(a.width,b.width)*0.78 else { throw TrackingIssue.distant }
        let roll = atan2((b.center.y-a.center.y)*(b.center.x < a.center.x ? -1:1), abs(b.center.x-a.center.x))
        guard abs(roll) < 0.40, min(a.width,b.width)/max(a.width,b.width) > 0.60 else { throw TrackingIssue.direction }
        guard min(a.opening,b.opening)/max(a.opening,b.opening) > 0.50,
              abs(a.feature[0]-b.feature[0]) < 0.28, abs(a.feature[1]-b.feature[1]) < 0.19 else { throw TrackingIssue.blink }
        let pose = Pose(center: XY(x:(a.center.x+b.center.x)/(2*Double(width)), y:(a.center.y+b.center.y)/(2*Double(height))),
                        span: span/Double(width), yaw:face.yaw, pitch:face.pitch, roll:roll)
        return Features(eyes: zip(a.feature,b.feature).map { ($0+$1)*0.5 }, texture:a.patch+b.patch, pose:pose)
    }
}
