import Observation
import SwiftUI

/// What a fitted sheet needs to know to pick its height. Kept between presentations, so that the sheet
/// opens at the right height instead of shrinking afterwards.
@MainActor @Observable final class FittedSheetModel {
    /// The height the content needs, navigation bar included
    var contentHeight: CGFloat?
    /// The tallest the sheet has been. It starts large, so that is the height of a large sheet.
    var largeHeight: CGFloat = 0

    var detent: PresentationDetent {
        guard let contentHeight, contentHeight < largeHeight else { return .large }
        return .height(contentHeight)
    }
}

/// Makes a sheet only as tall as its content. Content that needs more than the full height gets the normal
/// large sheet and scrolls. Goes outside the navigation view; the content reports with `reportsSheetHeight()`.
struct FittedSheetHeight<Background: ShapeStyle>: ViewModifier {
    /// Nil leaves the sheet as it is
    let model: FittedSheetModel?
    /// Drawn by the sheet itself. The content follows a change of height a moment later, and until then the
    /// system's light sheet background would show below it.
    let background: Background

    func body(content: Content) -> some View {
        if let model {
            content
                .environment(model)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { height in
                    guard height > model.largeHeight else { return }
                    model.largeHeight = height
                }
                .presentationDetents([model.detent])
                .presentationBackground(background)
        } else {
            content
        }
    }
}

private struct SheetHeightReporter: ViewModifier {
    @Environment(FittedSheetModel.self) private var model: FittedSheetModel?

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { geometry in
                // without the bottom inset: it holds the keyboard, which must not make the sheet taller
                (geometry.contentSize.height + geometry.contentInsets.top).rounded(.up)
            } action: { _, height in
                model?.contentHeight = height
            }
        } else {
            // no way to measure a list before iOS 18: the sheet stays large
            content
        }
    }
}

extension View {
    func reportsSheetHeight() -> some View { modifier(SheetHeightReporter()) }
}
