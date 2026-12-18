import SwiftUI

/// One item in the meal: photo, name, carbs, the amount, and a stepper that adds or removes portions.
struct MealItemRow: View {
    @Binding var item: FoodItem
    @State private var showsStepper = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                FoodThumbnail(imageData: item.imageData)

                // Only the name toggles the stepper, so taps on the amount field stay with it.
                Button {
                    withAnimation(.snappy(duration: 0.2)) { showsStepper.toggle() }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            Text(item.name)
                                .font(.subheadline.weight(.semibold))
                                .multilineTextAlignment(.leading)
                                .lineLimit(2)
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .rotationEffect(.degrees(showsStepper ? 180 : 0))
                                .accessibilityHidden(true)
                        }
                        Text("\(item.carbs.formatted(.macro)) g carbs")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(
                    showsStepper ? String(localized: "Hides the portion buttons") :
                        String(localized: "Shows the portion buttons")
                )

                Spacer()

                TextFieldWithToolBar(
                    text: $item.amount,
                    placeholder: "0",
                    numberFormatter: Formatter.macroInput,
                    unitsText: item.basis.unit
                )
                .frame(width: 100)
            }

            if showsStepper {
                stepper
                    .transition(.opacity)
            }
        }
        .padding(.vertical, 4)
    }

    /// Adds or removes one portion from the amount, whatever was typed: 130 g becomes 230 g, not 200 g.
    private var stepper: some View {
        HStack(spacing: 12) {
            Button { item.amount -= item.servingSize } label: {
                Image(systemName: "minus")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .disabled(item.amount <= item.servingSize)
            .accessibilityLabel(String(localized: "One portion fewer"))

            VStack(spacing: 2) {
                Text("\(item.portions.formatted(.macro))x").font(.headline)
                if item.basis != .portion {
                    Text("\(item.servingSize.formatted(.macro)) \(item.basis.unit) each")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 110)
            .accessibilityElement(children: .combine)

            Button { item.amount += item.servingSize } label: {
                Image(systemName: "plus")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .accessibilityLabel(String(localized: "One portion more"))
        }
        .font(.title3.weight(.bold))
        .buttonStyle(.bordered)
    }
}
