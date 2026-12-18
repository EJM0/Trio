import ImageIO
import SwiftUI
import UIKit

/// A food's photo, or a fork-and-knife placeholder.
struct FoodThumbnail: View {
    let imageData: Data?
    var size: CGFloat = 44

    /// Decoded thumbnails by their JPEG, so a redraw or scroll does not decode again.
    private static let cache = NSCache<NSData, UIImage>()

    var body: some View {
        Group {
            if let imageData, let image = Self.thumbnail(for: imageData) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Color.secondary.opacity(0.2)
                    .overlay(
                        Image(systemName: "fork.knife")
                            .foregroundStyle(.secondary)
                    )
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size / 4.5, style: .continuous))
    }

    static func thumbnail(for data: Data) -> UIImage? {
        if let cached = cache.object(forKey: data as NSData) { return cached }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            // Sharp at the largest size shown, 70 pt at 3x, also for the short side of a 4:3 photo.
            kCGImageSourceThumbnailMaxPixelSize: 320
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        let image = UIImage(cgImage: cgImage)
        cache.setObject(image, forKey: data as NSData)
        return image
    }
}
