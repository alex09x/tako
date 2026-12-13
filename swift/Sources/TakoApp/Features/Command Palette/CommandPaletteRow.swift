// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT
import SwiftUI

/// A single row in the command palette.
struct CommandRow: View {
    let option: CommandOption
    var query: String
    var isSelected: Bool
    @Binding var hoveredID: UUID?
    var action: () -> Void

    private var highlightedTitle: Text {
        guard !query.isEmpty,
              let indices = option.title.matchedIndices(for: query) else {
            return Text(option.title)
                .font(.system(size: 13, weight: isSelected || option.emphasis ? .semibold : .medium))
        }

        var attributed = AttributedString(option.title)
        attributed[attributed.startIndex...].font = .system(size: 13, weight: isSelected || option.emphasis ? .semibold : .medium)

        // Accent only the matching characters, leaving the rest readable.
        for idx in indices {
            let offset = option.title.distance(from: option.title.startIndex, to: idx)
            let attrStart = attributed.index(attributed.startIndex, offsetByCharacters: offset)
            let attrEnd = attributed.index(attrStart, offsetByCharacters: 1)
            attributed[attrStart..<attrEnd].font = .system(size: 13, weight: .bold)
            attributed[attrStart..<attrEnd].foregroundColor = Color(nsColor: Tako.LivingTokens.ember)
        }

        return Text(attributed)
    }

    private func highlightedSubtitle(_ subtitle: String) -> Text {
        guard !query.isEmpty,
              option.title.matchedIndices(for: query) == nil,
              let indices = subtitle.matchedIndices(for: query) else {
            return Text(subtitle)
        }

        var attributed = AttributedString(subtitle)

        for idx in indices {
            let offset = subtitle.distance(from: subtitle.startIndex, to: idx)
            let attrStart = attributed.index(attributed.startIndex, offsetByCharacters: offset)
            let attrEnd = attributed.index(attrStart, offsetByCharacters: 1)
            attributed[attrStart..<attrEnd].font = .caption.monospaced().bold()
            attributed[attrStart..<attrEnd].foregroundColor = Color(nsColor: Tako.LivingTokens.ember)
        }

        return Text(attributed)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let color = option.leadingColor {
                    Circle()
                        .fill(color)
                        .frame(width: 8, height: 8)
                }

                Image(systemName: option.leadingIcon ?? "command")
                    .foregroundStyle(Color(nsColor: isSelected || option.emphasis ? Tako.LivingTokens.ember : Tako.LivingTokens.textInactive))
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 26, height: 26)
                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))

                VStack(alignment: .leading, spacing: 0) {
                    highlightedTitle
                        .lineLimit(1)

                    if let subtitle = option.subtitle {
                        highlightedSubtitle(subtitle)
                            .font(.caption.monospaced())
                            .lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if let badge = option.badge, !badge.isEmpty {
                    Text(badge)
                        .font(.caption2.monospaced().weight(.medium))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                        .foregroundStyle(.secondary)
                }

                if let symbols = option.symbols {
                    PaletteKeycap(text: symbols.joined())
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
            .background(isSelected ? Color(nsColor: Tako.LivingTokens.ember).opacity(0.15) :
                        Color.primary.opacity(hoveredID == option.id ? 0.065 : 0),
                        in: RoundedRectangle(cornerRadius: 9))
            .overlay(alignment: .leading) {
                if isSelected { Capsule().fill(Color(nsColor: Tako.LivingTokens.ember)).frame(width: 3, height: 18) }
            }
        }
        .help(option.description ?? "")
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredID = hovering ? option.id : nil
        }
    }
}

/// A row of Text representing a shortcut.
struct ShortcutSymbolsView: View {
    let symbols: [String]

    var body: some View {
        HStack(spacing: 1) {
            ForEach(symbols, id: \.self) { symbol in
                Text(symbol)
                    .frame(minWidth: 13)
            }
        }
    }
}
