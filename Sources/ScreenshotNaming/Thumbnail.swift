import CoreGraphics
import Foundation
import ImageIO

public struct ThumbnailError: Error, CustomStringConvertible {
    public let description: String
}

/// 只读地把图片缩小到 maxWidth × maxHeight 以内（像素），保持比例，不放大，按 EXIF 方向摆正。只限宽度时 maxHeight 传 Int.max。
public func thumbnail(of image: URL, maxWidth: Int, maxHeight: Int) throws -> CGImage {
    guard let source = CGImageSourceCreateWithURL(image as CFURL, nil),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int,
          let height = properties[kCGImagePropertyPixelHeight] as? Int
    else { throw ThumbnailError(description: "无法读取图片") }

    // ImageIO 只能限制最长边，所以先找出起限制作用的那条边，把它的上限按比例换算成最长边上限。
    // 宽度起限制作用时的算式与原先报告里只限宽度的算式逐字相同，报告的缩略图因此不变。
    let maxPixelSize: Int
    if Double(maxWidth) / Double(width) <= Double(maxHeight) / Double(height) {
        let targetWidth = min(maxWidth, width)
        maxPixelSize = max(targetWidth, Int((Double(targetWidth) * Double(height) / Double(width)).rounded()))
    } else {
        let targetHeight = min(maxHeight, height)
        maxPixelSize = max(targetHeight, Int((Double(targetHeight) * Double(width) / Double(height)).rounded()))
    }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
    ]
    guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else { throw ThumbnailError(description: "无法生成缩略图") }
    return thumbnail
}
