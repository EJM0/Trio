import SwiftUI
import Swinject

extension Main {
    struct RootView: BaseView {
        let resolver: Resolver
        @StateObject var state = StateModel()
        @State private var treatmentsSheet = FittedSheetModel()

        @Environment(\.colorScheme) var colorScheme
        @Environment(AppState.self) var appState

        private var modalScheduler: TrioModalAlertScheduler {
            resolver.resolve(TrioAlertManager.self)!.modalScheduler
        }

        /// Opaque, unlike the app's light background, which would let Home show through the sheet
        private var treatmentsSheetBackground: AnyShapeStyle {
            colorScheme == .dark
                ? AnyShapeStyle(appState.trioBackgroundColor(for: colorScheme))
                : AnyShapeStyle(Color(.systemBackground))
        }

        var body: some View {
            router.view(for: .home)
                .sheet(item: $state.modal) { modal in
                    let isTreatments = [.treatmentView, .treatmentWithScanner].contains(modal.screen)
                    NavigationView { modal.view }
                        .navigationViewStyle(StackNavigationViewStyle())
                        // Treatments in the system colors; has to sit out here to reach its list buttons too
                        .tint(isTreatments ? nil : Color.tabBar)
                        .modifier(FittedSheetHeight(
                            model: isTreatments ? treatmentsSheet : nil,
                            background: treatmentsSheetBackground
                        ))
                }
                .sheet(item: $state.secondaryModal) { wrapper in
                    wrapper.view
                }
                .tint(Color.tabBar)
                .trioAlerts(modalScheduler)
                .onAppear(perform: configureView)
                .scrollContentBackground(.hidden).background(appState.trioBackgroundColor(for: colorScheme).ignoresSafeArea())
        }
    }
}
