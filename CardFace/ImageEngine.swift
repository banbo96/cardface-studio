import UIKit
import ImageIO

enum ImageEngine {
    /// Downsample with ImageIO so 48MP photos never fully decode into memory.
    static func safeImageFromData(_ data: Data, maxDimension: CGFloat) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cg)
    }

    private static func aspectFillRect(image: UIImage, size: CGSize) -> CGRect {
        let imageAspect = image.size.width / max(image.size.height, 1)
        let targetAspect = size.width / max(size.height, 1)
        if imageAspect > targetAspect {
            let w = size.height * imageAspect
            return CGRect(x: (size.width - w) / 2, y: 0, width: w, height: size.height)
        } else {
            let h = size.width / max(imageAspect, 0.001)
            return CGRect(x: 0, y: (size.height - h) / 2, width: size.width, height: h)
        }
    }

    static func resizedImage(_ image: UIImage, size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { ctx in
            ctx.cgContext.interpolationQuality = .high
            image.draw(in: aspectFillRect(image: image, size: size))
        }
    }

    static func resizedPNG(_ image: UIImage, size: CGSize) -> Data? {
        resizedImage(image, size: size).pngData()
    }

    static func thumbnail(_ image: UIImage, size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { ctx in
            ctx.cgContext.interpolationQuality = .high
            let imageAspect = image.size.width / max(image.size.height, 1)
            let targetAspect = size.width / max(size.height, 1)
            var rect = CGRect(origin: .zero, size: size)
            if imageAspect > targetAspect {
                let w = size.height * imageAspect
                rect = CGRect(x: (size.width - w) / 2, y: 0, width: w, height: size.height)
            } else {
                let h = size.width / max(imageAspect, 0.001)
                rect = CGRect(x: 0, y: (size.height - h) / 2, width: size.width, height: h)
            }
            image.draw(in: rect)
        }
    }

    static func pdf(_ image: UIImage, size: CGSize) -> Data? {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size))
        return renderer.pdfData { ctx in
            ctx.beginPage()
            image.draw(in: aspectFillRect(image: image, size: size))
        }
    }
}
