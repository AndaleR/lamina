import SwiftUI

/// Zahlenfeld mit Einheit und −/+-Knöpfen
struct NumberRow: View {
    let title: String
    @Binding var value: Double
    var unit: String = ""
    var step: Double = 1
    var range: ClosedRange<Double> = -10_000...10_000
    var digits: Int = 2

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.subheadline)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 4)
            HStack(spacing: 4) {
                TextField(title, value: clamped, format: .number.precision(.fractionLength(0...digits)))
                    .multilineTextAlignment(.trailing)
                    .keyboardType(.decimalPad)
                    .font(.system(.subheadline, design: .rounded).weight(.medium))
                    .monospacedDigit()
                    .frame(width: 58)
                if !unit.isEmpty {
                    Text(unit).font(.caption).foregroundStyle(Theme.textTertiary)
                        .frame(minWidth: 24, alignment: .leading)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            StepButtons(onMinus: { clamped.wrappedValue = value - step },
                        onPlus: { clamped.wrappedValue = value + step })
        }
    }

    private var clamped: Binding<Double> {
        Binding(get: { value }, set: { value = min(max($0, range.lowerBound), range.upperBound) })
    }
}

/// Ganzzahl mit −/+-Knöpfen
struct IntRow: View {
    let title: String
    @Binding var value: Int
    var range: ClosedRange<Int> = 0...100
    var unit: String = ""

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.subheadline)
            Spacer(minLength: 4)
            Text("\(value)\(unit.isEmpty ? "" : " " + unit)")
                .font(.system(.subheadline, design: .rounded).weight(.medium))
                .monospacedDigit()
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(minWidth: 44)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            StepButtons(onMinus: { value = max(range.lowerBound, value - 1) },
                        onPlus: { value = min(range.upperBound, value + 1) })
        }
    }
}

/// Eigene −/+-Knöpfe statt UIStepper (der unter iPadOS 27 in Formularen abstürzen kann)
struct StepButtons: View {
    let onMinus: () -> Void
    let onPlus: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onMinus) {
                Image(systemName: "minus").frame(width: 30, height: 30).contentShape(Rectangle())
            }
            Rectangle().fill(Theme.hairline).frame(width: 1, height: 16)
            Button(action: onPlus) {
                Image(systemName: "plus").frame(width: 30, height: 30).contentShape(Rectangle())
            }
        }
        .font(.footnote.weight(.bold))
        .foregroundStyle(.white.opacity(0.85))
        .buttonStyle(.borderless)
        .background(Color.white.opacity(0.06), in: Capsule())
    }
}

/// Prozentwert (0…1) als Schieberegler
struct PercentRow: View {
    let title: String
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text("\(Int((value * 100).rounded())) %")
                    .font(.system(.subheadline, design: .rounded).weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(Theme.accent)
            }
            Slider(value: $value, in: range, step: 0.01)
                .tint(Theme.accent)
        }
    }
}

/// Schalter mit Beschriftung
struct ToggleRow: View {
    let title: String
    var subtitle: String?
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline)
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(Theme.textTertiary)
                }
            }
        }
        .tint(Theme.accent)
    }
}

/// Zeile mit Titel und Wert
struct ValueRow: View {
    let title: String
    let value: String
    var symbol: String?

    var body: some View {
        HStack(spacing: 8) {
            if let symbol {
                Image(systemName: symbol).foregroundStyle(Theme.textTertiary).frame(width: 20)
            }
            Text(title).font(.subheadline).foregroundStyle(Theme.textSecondary)
            Spacer()
            Text(value)
                .font(.system(.subheadline, design: .rounded).weight(.medium))
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
        }
    }
}

/// Auswahlmenü mit Titel links
struct MenuRow<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [Value]
    let label: (Value) -> String

    var body: some View {
        HStack {
            Text(title).font(.subheadline)
            Spacer()
            Menu {
                Picker(title, selection: $selection) {
                    ForEach(options, id: \.self) { Text(label($0)).tag($0) }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(label(selection))
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }
}

/// Eingabefeld mit Beschriftung darüber
struct InputField: View {
    let title: String
    @Binding var text: String
    var prompt = ""
    var secure = false
    var keyboard: UIKeyboardType = .default
    var capitalization: TextInputAutocapitalization = .never
    var monospaced = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(Theme.textSecondary)
            Group {
                if secure {
                    SecureField(prompt, text: $text)
                } else {
                    TextField(prompt, text: $text)
                        .keyboardType(keyboard)
                        .textInputAutocapitalization(capitalization)
                }
            }
            .autocorrectionDisabled()
            .font(monospaced ? .body.monospaced() : .body)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.hairline))
        }
    }
}
