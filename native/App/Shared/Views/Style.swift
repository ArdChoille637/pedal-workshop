// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import SwiftUI
import WorkshopCore

// Shared look: one badge, one stock label, one quantity field, one sheet layout.
// Text stays in primary/secondary colours so it is readable in light and dark;
// colour only ever repeats what an icon or word already says.

/// Small capsule for a status, category or file type.
struct Badge: View {
    let text: String
    var systemImage: String?
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage).foregroundStyle(tint)
            }
            Text(text)
        }
        .font(.caption)
        .lineLimit(1)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(tint.opacity(0.15), in: .capsule)
        .accessibilityElement(children: .combine)
    }
}

/// Icon + words for a stock level. Never colour alone.
struct StockLabel: View {
    enum Level { case enough, short, none }
    let text: String
    let level: Level

    private var symbol: String {
        switch level {
        case .enough: "checkmark.circle.fill"
        case .short:  "exclamationmark.triangle.fill"
        case .none:   "circle.dashed"
        }
    }
    private var tint: Color {
        switch level {
        case .enough: .green
        case .short:  .orange
        case .none:   .secondary
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text).monospacedDigit()
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

/// Inline error for sheets, where the main window's alert can't appear.
struct InlineError: View {
    let message: String
    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.callout)
            .foregroundStyle(.red)
            .textSelection(.enabled)
    }
}

extension View {
    /// Standard layout for every form sheet: grouped, scrolling, fixed width.
    func formSheet(width: CGFloat = 480, height: CGFloat = 520) -> some View {
        formStyle(.grouped).frame(width: width, height: height)
    }
}

/// A number that can be typed or stepped. Use it inside `LabeledContent`.
struct QuantityField: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>

    /// A larger number already in the user's file is kept until it is edited down.
    private var limited: Binding<Int> {
        Binding(
            get: { value },
            set: { value = min(max($0, range.lowerBound), max(value, range.upperBound)) })
    }

    var body: some View {
        HStack(spacing: 6) {
            TextField(title, value: limited, format: .number)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 72)
            Stepper(title, value: limited, in: range.lowerBound...max(value, range.upperBound))
                .labelsHidden()
        }
    }
}

/// Categories offered for inventory parts and parts-list rows.
enum PartCategory {
    private static let all = [
        "resistor", "capacitor", "inductor", "ic", "transistor", "diode",
        "potentiometer", "switch", "jack", "connector",
        "enclosure", "hardware", "consumable", "other",
    ]

    /// The list, plus `current` if a data file uses a category of its own.
    static func options(including current: String) -> [String] {
        current.isEmpty || all.contains(current) ? all : all + [current]
    }
}

/// A stored keyword as a title: "ic" is "IC", "parts_sourcing" is "Parts Sourcing".
func displayName(_ keyword: String) -> String {
    keyword.split { $0 == "_" || $0 == " " }
        .map { word in
            ["ic", "eq", "led", "lfo"].contains(word.lowercased())
                ? word.uppercased()
                : word.prefix(1).uppercased() + word.dropFirst()
        }
        .joined(separator: " ")
}
