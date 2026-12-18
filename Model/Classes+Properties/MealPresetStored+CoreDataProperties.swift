import CoreData
import Foundation

public extension MealPresetStored {
    @nonobjc class func fetchRequest() -> NSFetchRequest<MealPresetStored> {
        NSFetchRequest<MealPresetStored>(entityName: "MealPresetStored")
    }

    /// The portion the preset adds, in g or ml (`isMl`); 1 when `isPerPortion`.
    @NSManaged var amount: NSDecimalNumber?
    /// Per 100 g/ml, or per portion when `isPerPortion`. The same goes for `fat` and `protein`.
    @NSManaged var carbs: NSDecimalNumber?
    @NSManaged var dish: String?
    @NSManaged var fat: NSDecimalNumber?
    @NSManaged var imageData: Data?
    @NSManaged var isMl: Bool
    /// Nil for presets saved before this existed; `MealPresetStored.foodItem` says how those are read.
    @NSManaged var isPerPortion: NSNumber?
    @NSManaged var protein: NSDecimalNumber?
}

extension MealPresetStored: Identifiable {}
