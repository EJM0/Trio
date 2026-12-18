import Foundation
import UIKit

/// One food in the meal being entered, or the draft a meal preset is edited as.
///
/// Macros are per `basis`; `amount` is in g, ml or portions to match.
struct FoodItem: Identifiable, Equatable {
    /// What the macros refer to.
    enum Basis: CaseIterable {
        // ponytail: g and ml are treated 1:1, add a density per item if anyone logs oil by weight
        case grams
        case milliliters
        case portion

        /// The `amount` the macros are given for.
        var amount: Decimal { self == .portion ? 1 : 100 }

        var unit: String {
            switch self {
            case .grams: String(localized: "g")
            case .milliliters: String(localized: "ml")
            case .portion: "×"
            }
        }
    }

    let id: UUID
    var name: String
    /// JPEG, already downscaled by `FoodItem.imageData(from:)`.
    var imageData: Data?
    /// Change it with `changeBasis(to:)`, which keeps the total.
    private(set) var basis: Basis
    var carbsPerBasis: Decimal
    var fatPerBasis: Decimal
    var proteinPerBasis: Decimal
    var amount: Decimal
    /// The `amount` one portion is, for the row's portion stepper.
    private(set) var servingSize: Decimal

    /// `amount` defaults to what the macros are given for, so it adds exactly those.
    init(
        id: UUID = UUID(),
        name: String = "",
        imageData: Data? = nil,
        basis: Basis = .grams,
        carbsPerBasis: Decimal = 0,
        fatPerBasis: Decimal = 0,
        proteinPerBasis: Decimal = 0,
        amount: Decimal? = nil
    ) {
        self.id = id
        self.name = name
        self.imageData = imageData
        self.basis = basis
        self.carbsPerBasis = carbsPerBasis
        self.fatPerBasis = fatPerBasis
        self.proteinPerBasis = proteinPerBasis
        self.amount = amount ?? basis.amount
        servingSize = self.amount
    }

    var carbs: Decimal { carbsPerBasis * amount / basis.amount }
    var fat: Decimal { fatPerBasis * amount / basis.amount }
    var protein: Decimal { proteinPerBasis * amount / basis.amount }

    /// How many portions `amount` is: 130 g of a 100 g portion is 1.3.
    var portions: Decimal { servingSize > 0 ? amount / servingSize : 0 }

    /// Switching to or from portions turns the current total into the new macros, so the item
    /// never adds a different number of carbs because of the switch.
    mutating func changeBasis(to newBasis: Basis) {
        guard newBasis != basis else { return }
        if newBasis == .portion || basis == .portion {
            if amount > 0 {
                (carbsPerBasis, fatPerBasis, proteinPerBasis) = (carbs, fat, protein)
            }
            amount = newBasis.amount
            servingSize = newBasis.amount
        }
        basis = newBasis
    }

    /// Downscales to at most 512 px and encodes once, so saving a preset again does not
    /// recompress an image that did not change.
    static func imageData(from image: UIImage) -> Data? {
        let maxDimension: CGFloat = 512
        let scale = min(1, maxDimension / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return resized.jpegData(compressionQuality: 0.5)
    }
}

extension MealPresetStored {
    /// Presets from before `isPerPortion` existed hold the totals of one portion. They have no
    /// portion size (nil, or the model's default of 100), so reading them per portion adds what they always did.
    private var basis: FoodItem.Basis {
        let isPerPortion = isPerPortion?.boolValue ?? (!isMl && (amount?.decimalValue ?? 100) == 100)
        return isPerPortion ? .portion : isMl ? .milliliters : .grams
    }

    /// A new item each time (fresh id), so the same preset can be in the meal twice.
    var foodItem: FoodItem {
        FoodItem(
            name: dish ?? "",
            imageData: imageData,
            basis: basis,
            carbsPerBasis: carbs?.decimalValue ?? 0,
            fatPerBasis: fat?.decimalValue ?? 0,
            proteinPerBasis: protein?.decimalValue ?? 0,
            amount: basis == .portion ? nil : amount?.decimalValue
        )
    }

    func update(from item: FoodItem) {
        dish = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
        imageData = item.imageData
        isMl = item.basis == .milliliters
        isPerPortion = NSNumber(value: item.basis == .portion)
        carbs = item.carbsPerBasis as NSDecimalNumber
        fat = item.fatPerBasis as NSDecimalNumber
        protein = item.proteinPerBasis as NSDecimalNumber
        amount = item.amount as NSDecimalNumber
    }
}
