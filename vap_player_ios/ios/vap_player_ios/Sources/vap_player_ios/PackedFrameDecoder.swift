import AVFoundation
import UIKit

enum PackedFrameDecoder {
  private static let maxFramePixels = 8_388_608.0

  static func decode(path: String) throws -> Data {
    let asset = AVURLAsset(url: URL(fileURLWithPath: path))
    guard let videoTrack = asset.tracks(withMediaType: .video).first else {
      throw DecodeError.missingVideoTrack
    }
    let size = videoTrack.naturalSize
    guard fitsPixelLimit(width: size.width, height: size.height) else {
      throw DecodeError.invalidDimensions
    }

    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = false
    generator.apertureMode = .encodedPixels
    let frame = try generator.copyCGImage(at: .zero, actualTime: nil)
    guard CGFloat(frame.width) == size.width, CGFloat(frame.height) == size.height else {
      throw DecodeError.invalidDimensions
    }
    guard let png = UIImage(cgImage: frame).pngData() else {
      throw DecodeError.pngEncodingFailed
    }
    return png
  }

  private static func fitsPixelLimit(width: CGFloat, height: CGFloat) -> Bool {
    width > 0 && height > 0 && width * height <= maxFramePixels
  }

  private enum DecodeError: Error {
    case missingVideoTrack
    case invalidDimensions
    case pngEncodingFailed
  }
}
