import Foundation
import CoreImage
import ImageIO

// The source is untagged RGB. Filter premultiplied pixels in linear sRGB,
// then encode a tagged sRGB PNG. A CPU context avoids GPU-dependent output.
func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data((message + "\n").utf8))
  exit(1)
}
let args = CommandLine.arguments
guard args.count == 3 else { fail("Expected source and output paths") }
let input = URL(fileURLWithPath: args[1])
let output = URL(fileURLWithPath: args[2])
let side = 160
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
guard let source = CGImageSourceCreateWithURL(input as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { fail("Cannot decode portrait") }
guard image.width == image.height, image.width >= side, image.colorSpace?.model == .rgb,
      [CGImageAlphaInfo.first, .last, .premultipliedFirst, .premultipliedLast].contains(image.alphaInfo)
else { fail("Expected a square RGB portrait with alpha") }
let ci = CIImage(cgImage: image, options: [.colorSpace: rgb])
let scaled = ci.applyingFilter("CILanczosScaleTransform", parameters: [
  kCIInputScaleKey: CGFloat(side) / ci.extent.width, kCIInputAspectRatioKey: 1.0])
let context = CIContext(options: [.useSoftwareRenderer: true, .workingColorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!])
guard let result = context.createCGImage(scaled, from: CGRect(x: 0, y: 0, width: side, height: side),
                                         format: .RGBA8, colorSpace: rgb) else {
  fail("Core Image could not render the resized portrait")
}
// Measure alpha independently of RGB transfer functions. Compare absolute
// differences of whole-image means in 8-bit units, not sums at different sizes.
func meanAlpha(_ image: CGImage) -> Double {
  let w = image.width, h = image.height
  var bytes = [UInt8](repeating: 0, count: w * h)
  bytes.withUnsafeMutableBytes { buffer in
    let mask = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                         bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                         bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)!
    mask.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
  }
  guard bytes.contains(0), bytes.contains(where: { $0 > 0 && $0 < 255 }) else {
    fail("Missing transparent background or translucent edges")
  }
  return Double(bytes.reduce(0) { $0 + Int($1) }) / Double(bytes.count)
}
let delta = abs(meanAlpha(image) - meanAlpha(result))
guard delta < 1 else { fail("Portrait alpha changed by \(delta) levels") }
let dest = CGImageDestinationCreateWithURL(output as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(dest, result, nil)
guard CGImageDestinationFinalize(dest) else { fail("Cannot save portrait") }
