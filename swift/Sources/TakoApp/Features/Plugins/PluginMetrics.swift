// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import SwiftUI
import JavaScriptCore

private struct Metric: Decodable, Identifiable, Sendable {
    let id: String
    let label: String
    let tint: String
    let value: Double?
    let scale: Double
    let text: String

    var color: Color {
        switch tint {
        case "orange": .orange
        case "purple": .purple
        case "mint": .mint
        case "blue": .cyan
        default: .secondary
        }
    }
}

/// One isolated JS context per visible panel. Never pass AppKit objects to scripts.
private actor MetricReader {
    private var last: SystemSample?
    private var context: JSContext?

    func read(_ script: String) throws -> [Metric] {
        let failure = PanelSnapshot.Failure(message: "Invalid system plugin. Check main.js and reload.")
        if context == nil {
            guard let js = JSContext() else { throw failure }
            js.evaluateScript(script)
            guard js.exception == nil else { throw failure }
            context = js
        }
        let current = try SystemSample.read()
        let input = try JSONEncoder().encode(current.since(last))
        last = current
        guard let js = context else { throw failure }
        js.setObject(String(decoding: input, as: UTF8.self), forKeyedSubscript: "sampleJSON" as NSString)
        guard let data = js.evaluateScript("JSON.stringify(render(JSON.parse(sampleJSON)))")?.toString(),
              js.exception == nil,
              let cards = try? JSONDecoder().decode([Metric].self, from: Data(data.utf8)),
              (1...12).contains(cards.count), Set(cards.map(\.id)).count == cards.count,
              cards.allSatisfy({ $0.scale > 0 }) else { throw failure }
        return cards
    }
}

struct PluginMetrics: View {
    let plugin: PanelPlugin
    let visible: Bool
    @State private var paused = false
    @State private var history: [[Metric]] = []
    @State private var failure: String?
    private var running: Bool { visible && !paused }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Circle().fill(running && failure == nil ? Color.green : .secondary).frame(width: 6, height: 6)
                Text("Local Mac").font(.callout.weight(.medium))
                Spacer()
                Text("60s").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Button(paused ? "Resume" : "Pause", systemImage: paused ? "play.fill" : "pause.fill") {
                    paused.toggle()
                }.labelStyle(.iconOnly).buttonStyle(.plain)
            }.padding(12)
            if let failure {
                Text(failure).padding()
            } else if let cards = history.last {
                ScrollView {
                    VStack(spacing: 12) {
                        ForEach(cards) { card in
                            let samples = history.map { frame in frame.first { $0.id == card.id } }
                            MetricChart(card: card, samples: samples)
                        }
                        Text("Memory estimated · Traffic on en* interfaces")
                            .font(.caption2).foregroundStyle(.secondary)
                    }.padding(.horizontal, 12).padding(.bottom, 12)
                    .pluginScrollTrack()
                }
                .scrollIndicators(.never)
            } else { ProgressView().controlSize(.small) }
            Spacer(minLength: 0)
        }
        .task(id: running) {
            guard running else { return }
            failure = nil
            history = []
            let reader = MetricReader()
            do {
                while !Task.isCancelled {
                    let frame = try await reader.read(plugin.script)
                    try Task.checkCancellation()
                    history = Array(history.suffix(59)) + [frame]
                    try await Task.sleep(for: .seconds(1))
                }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}

private struct MetricChart: View {
    let card: Metric
    let samples: [Metric?]

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text(card.label).font(.callout)
                Spacer()
                Text(card.text).font(.system(.body, design: .monospaced, weight: .semibold))
                    .foregroundStyle(card.color)
            }
            Canvas { context, size in
                let ceiling = samples.compactMap { $0?.scale }.max() ?? 1
                for y in [0.0, 0.5, 1.0] {
                    var rule = Path()
                    rule.move(to: CGPoint(x: 0, y: size.height * y))
                    rule.addLine(to: CGPoint(x: size.width, y: size.height * y))
                    context.stroke(rule, with: .color(.secondary.opacity(0.22)), lineWidth: 0.6)
                }
                var line = Path()
                var start: CGPoint?
                var last: CGPoint?
                func finish() {
                    guard let first = start, let end = last else { return }
                    var fill = line
                    fill.addLine(to: CGPoint(x: end.x, y: size.height))
                    fill.addLine(to: CGPoint(x: first.x, y: size.height))
                    fill.closeSubpath()
                    context.fill(fill, with: .linearGradient(
                        Gradient(colors: [card.color.opacity(0.35), card.color.opacity(0.04)]),
                        startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                    context.stroke(line, with: .color(card.color), lineWidth: 1.6)
                    context.fill(Path(ellipseIn: CGRect(x: end.x - 2.5, y: end.y - 2.5, width: 5, height: 5)),
                                 with: .color(card.color))
                    start = nil
                    last = nil
                    line = Path()
                }
                for (index, sample) in samples.enumerated() {
                    guard let value = sample?.value else { finish(); continue }
                    let x = (size.width - 6) * Double(60 - samples.count + index) / 59 + 3
                    let point = CGPoint(x: x, y: 3 + (size.height - 6) * (1 - min(1, max(0, value / ceiling))))
                    if start == nil { start = point; line.move(to: point) } else { line.addLine(to: point) }
                    last = point
                }
                finish()
            }.frame(height: 54).accessibilityHidden(true)
        }
        .padding(11)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(0.08)))
    }
}
