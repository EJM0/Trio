import Foundation

/// A gradient-boosted tree ensemble (LightGBM, binary objective) as Boost exports it to JSON.
/// Every split sends a feature at or below its threshold left; the leaves of all trees add up,
/// and a sigmoid turns the sum into a probability.
///
/// Port of Boost's pure-Kotlin scorer (github.com/Diabettech/Boost, AGPL-3.0,
/// `plugins/aps/.../openAPSBoost/BoostRiskModel.kt`). The models in `Resources/BoostModels`
/// are Boost's own, taken unchanged from commit c1952b05f.
struct BoostTreeModel: Decodable {
    let featureNames: [String]
    let trees: [Node]

    private enum CodingKeys: String, CodingKey {
        case featureNames = "feature_names"
        case trees
    }

    indirect enum Node: Decodable {
        case leaf(Double)
        case split(feature: Int, threshold: Double, left: Node, right: Node)

        private enum CodingKeys: String, CodingKey {
            case leaf
            case feature
            case threshold
            case left
            case right
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if let value = try container.decodeIfPresent(Double.self, forKey: .leaf) {
                self = .leaf(value)
                return
            }
            self = try .split(
                feature: container.decode(Int.self, forKey: .feature),
                threshold: container.decode(Double.self, forKey: .threshold),
                left: container.decode(Node.self, forKey: .left),
                right: container.decode(Node.self, forKey: .right)
            )
        }

        func value(_ features: [Double]) -> Double {
            switch self {
            case let .leaf(value): value
            case let .split(feature, threshold, left, right):
                features[feature] <= threshold ? left.value(features) : right.value(features)
            }
        }
    }

    /// Nil when the vector doesn't match the model's features, as Boost does.
    func probability(_ features: [Double]) -> Double? {
        guard features.count == featureNames.count else { return nil }
        let raw = trees.reduce(0) { $0 + $1.value(features) }
        return 1 / (1 + exp(-raw))
    }

    /// One of the models in the app bundle (phone and watch), or nil (logged) when it is missing or unreadable.
    static func bundled(_ name: String) -> BoostTreeModel? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "json") else {
            warning(.algorithm, "Boost model \(name) is not in the app bundle")
            return nil
        }
        do {
            return try JSONDecoder().decode(BoostTreeModel.self, from: Data(contentsOf: url))
        } catch {
            warning(.algorithm, "Boost model \(name) could not be read", error: error)
            return nil
        }
    }
}
