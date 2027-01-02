import SwiftUI
import Swinject

extension TreatmentLayoutConfig {
    /// The parts of the treatment screen as a list in edit mode. The system's reordering gives full-size rows
    /// and handles, scrolls along while dragging on a small iPhone, and works with VoiceOver.
    struct RootView: BaseView {
        let resolver: Resolver

        @StateObject var state = StateModel()

        @Environment(\.colorScheme) var colorScheme
        @Environment(AppState.self) var appState

        var body: some View {
            List {
                layoutSection
                if !state.removedItems.isEmpty { availableSection }
                if !state.combinablePairs.isEmpty { combineSection }
            }
            .environment(\.editMode, .constant(.active))
            .scrollContentBackground(.hidden)
            .background(appState.trioBackgroundColor(for: colorScheme))
            .onAppear(perform: configureView)
            .navigationTitle("Treatment Layout")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Reset") {
                        withAnimation { state.layout = .default }
                    }
                    .disabled(state.layout == .default)
                    .accessibilityLabel(Text("Reset to the default layout"))
                }
            }
        }

        // MARK: - Layout

        private var layoutSection: some View {
            Section {
                ForEach(state.rows) { row in
                    rowLabel(row)
                        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                        .deleteDisabled(!row.isRemovable)
                }
                .onMove(perform: state.moveRows)
                .onDelete(perform: state.removeRows)

                Label("Warnings and the treatment button always come last", systemImage: "lock.fill")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } footer: {
                Text(
                    "Drag the handle to move a part, tap the minus to remove it. A removed part still shows up when it holds a value, for example fat and protein from a meal preset."
                )
            }
            .listRowBackground(Color.chart)
        }

        /// Combined parts side by side, as on the treatment screen, or stacked where the names don't fit
        @ViewBuilder private func rowLabel(_ row: TreatmentLayoutRow) -> some View {
            if row.pair == nil {
                partLabel(row.items[0])
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        Text(row.items[0].displayName).lineLimit(1)
                        Divider().frame(height: 24)
                        Text(row.items[1].displayName).lineLimit(1)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        partLabel(row.items[0])
                        partLabel(row.items[1])
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }

        private func partLabel(_ item: TreatmentLayoutItem) -> some View {
            Label {
                Text(item.displayName)
            } icon: {
                Image(systemName: item.systemImage).foregroundStyle(Color.accentColor)
            }
        }

        // MARK: - Available parts

        private var availableSection: some View {
            Section {
                ForEach(state.removedItems) { item in
                    Button {
                        withAnimation { state.layout.placeLast(item) }
                    } label: {
                        HStack {
                            partLabel(item)
                            Spacer()
                            Image(systemName: "plus.circle.fill")
                                .font(.title2)
                                .foregroundStyle(.green)
                        }
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text("Adds this part to the layout"))
                }
            } header: {
                Text("Available Parts")
            }
            .listRowBackground(Color.chart)
        }

        // MARK: - Combining

        private var combineSection: some View {
            Section {
                ForEach(state.combinablePairs) { pair in
                    Toggle(isOn: Binding(
                        get: { state.layout.combined.contains(pair) },
                        set: { isOn in withAnimation { state.layout.setCombined(pair, isOn) } }
                    )) {
                        Text(pair.displayName)
                    }
                    .frame(minHeight: 36)
                }
            } header: {
                Text("Combine Rows")
            } footer: {
                Text("Combined parts share one row and move together. The upper part goes on the left.")
            }
            .listRowBackground(Color.chart)
        }
    }
}
