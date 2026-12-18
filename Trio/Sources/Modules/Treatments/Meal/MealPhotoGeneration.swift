import SwiftUI
import UIKit

#if canImport(ImagePlayground)
    import ImagePlayground
#endif

/// Image Playground needs iOS 18.1 and Apple Intelligence; elsewhere the menu entry is absent.
enum MealPhotoGeneration {
    static var isAvailable: Bool {
        #if canImport(ImagePlayground)
            if #available(iOS 18.1, *) {
                return ImagePlaygroundViewController.isAvailable
            }
        #endif
        return false
    }
}

/// A modifier because `.imagePlaygroundSheet` is iOS 18.1+ and the deployment target is lower.
struct MealPhotoGenerationSheet: ViewModifier {
    @Binding var isPresented: Bool
    let concept: String
    let onImage: (UIImage) -> Void

    func body(content: Content) -> some View {
        #if canImport(ImagePlayground)
            if #available(iOS 18.1, *) {
                content.imagePlaygroundSheet(isPresented: $isPresented, concept: concept) { url in
                    if let data = try? Data(contentsOf: url), let image = UIImage(data: data) {
                        onImage(image)
                    }
                }
            } else {
                content
            }
        #else
            content
        #endif
    }
}
