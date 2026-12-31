extension BolusCalculatorConfig {
    final class Provider: BaseProvider, BolusCalculatorConfigProvider {
        @Injected() private var injectedScaleManager: ScaleManager!
        @Injected() private var injectedOpenFoodFacts: OpenFoodFactsClient!

        var scaleManager: ScaleManager { injectedScaleManager }
        var openFoodFacts: OpenFoodFactsClient { injectedOpenFoodFacts }
    }
}
