import CoreImage
import Foundation
import CoreVideo

/// Manual test of exactly the Vision path used by the camera. The input is
/// scikit-image's public-domain NASA astronaut sample, not a webcam recording.
@main enum VisionFixture {
    static func main() throws {
        let path = CommandLine.arguments[1]
        guard let picture = CIImage(contentsOf:URL(fileURLWithPath:path)) else { fatalError("missing fixture") }
        let context = CIContext(options:[.useSoftwareRenderer:true])
        let image = picture.transformed(by:CGAffineTransform(scaleX:2,y:2))
        let scenarios = ["single","blank","pair"]
        var problems: [String] = []
        for kind in scenarios {
            var buffer: CVPixelBuffer?
            let width = kind == "pair" ? 1850 : 1024, height = 1024
            guard CVPixelBufferCreate(nil,width,height,kCVPixelFormatType_32BGRA,[kCVPixelBufferIOSurfacePropertiesKey:[:] as [String:Any]] as CFDictionary,&buffer) == kCVReturnSuccess, let buffer else { fatalError("buffer") }
            let scene: CIImage
            switch kind {
            case "blank":scene=CIImage(color:.gray)
            case "pair":scene=image.composited(over:image.transformed(by:CGAffineTransform(translationX:835,y:0)))
            default:scene=image
            }
            context.render(scene,to:buffer,bounds:CGRect(x:0,y:0,width:width,height:height),colorSpace:CGColorSpaceCreateDeviceRGB())
            let result = VisionEyes.analyze(buffer)
            switch result {
            case .success(let data) where kind=="single" && data.valid: print("PASS one face, both eyes and appearance vector")
            case .failure(.absent) where kind=="blank": print("PASS blank frame rejected")
            case .failure(.many) where kind=="pair": print("PASS multiple faces rejected")
            case .failure(let issue): problems.append("\(kind) rejected: \(issue)")
            default: problems.append("unexpected detection: \(kind)")
            }
        }
        if !problems.isEmpty { print(problems); exit(1) }
    }
}
