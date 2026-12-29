import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
#if os(macOS)
import AppKit

extension NSImage { var pixels: CGImage? { cgImage(forProposedRect: nil, context: nil, hints: nil) } }
#else
import UIKit

extension UIImage { var pixels: CGImage? { cgImage } }

/// Para que los mismos tests sirvan en el Mac y en iOS.
typealias NSFont = UIFont
extension CGColor {
    static let black = CGColor(gray: 0, alpha: 1), white = CGColor(gray: 1, alpha: 1)
}
#endif

func encoded(_ image: CGImage, as type: UTType, orientation: Int = 1) -> Data? {
    let data = NSMutableData()
    guard let target = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(target, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
    return CGImageDestinationFinalize(target) ? data as Data : nil
}
