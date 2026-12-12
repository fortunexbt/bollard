import BollardCore
import SwiftUI

struct Trace: View {
  let values: [Double]
  let color: Color
  var floor: Double = 1
  /// Points per sample. Set, a wider graph reaches further back instead of stretching the same
  /// samples; unset, the samples fill the width.
  var step: Double?

  var body: some View {
    Canvas { context, size in
      let right = size.width - 3
      let values = step.map { Array(self.values.suffix(Int((right - 1) / $0) + 1)) } ?? self.values
      guard let last = values.last else { return }
      let top = max(floor, values.max() ?? 0)
      let spacing = step ?? (right - 1) / Double(max(1, values.count - 1))
      func point(_ i: Int, _ value: Double) -> CGPoint {
        CGPoint(
          x: right - Double(values.count - 1 - i) * spacing,
          y: 3 + (size.height - 7) * (1 - min(1, max(value, 0) / top)))
      }
      var line = Path()
      let start = point(0, values[0])
      line.move(to: start)
      for (i, v) in values.enumerated().dropFirst() { line.addLine(to: point(i, v)) }
      let end = point(values.count - 1, last)
      var fill = line
      fill.addLine(to: CGPoint(x: end.x, y: size.height))
      fill.addLine(to: CGPoint(x: start.x, y: size.height))
      fill.closeSubpath()
      context.fill(
        fill,
        with: .linearGradient(
          Gradient(colors: [color.opacity(0.35), color.opacity(0)]),
          startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
      context.stroke(
        line, with: .color(color),
        style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
      context.fill(
        Path(ellipseIn: CGRect(x: end.x - 2.2, y: end.y - 2.2, width: 4.4, height: 4.4)),
        with: .color(color))
    }.accessibilityHidden(true)
  }
}

struct Vitals: View {
  let store: Store

  var body: some View {
    let rates = store.samples.filter(\.hasRates)
    HStack(spacing: 4) {
      meter(.cpu, symbol: "cpu", tint: .blue, values: rates.map(\.cpu), floor: 100) {
        value(rates.last.map { String(format: "%.0f", $0.cpu) }, unit: "%")
      }
      divider
      meter(
        .memory, symbol: "memorychip", tint: pressureColor ?? .purple,
        values: store.samples.map { Double($0.memoryUsed) },
        floor: Double(store.system?.memoryTotal ?? 1)
      ) {
        value(store.system.map { String(format: "%.1f", Double($0.memoryUsed) / 1e9) }, unit: "GB")
      }
      divider
      meter(
        .network, symbol: "arrow.up.arrow.down", tint: .teal,
        values: rates.map { $0.received + $0.sent }, floor: 1000
      ) {
        HStack(spacing: 6) {
          rate("arrow.down", value: rates.last?.received)
          rate("arrow.up", value: rates.last?.sent)
        }.frame(height: 23)
      }
    }.padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 6)
  }
  private var divider: some View { Divider().frame(height: 48).opacity(0.6) }
  private var pressureColor: Color? {
    switch store.system?.pressure {
    case .warning: .orange
    case .critical: .red
    default: nil
    }
  }
  private func rate(_ symbol: String, value: Double?) -> some View {
    HStack(spacing: 1) {
      Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(
        .secondary)
      Text(value.map(compactBytes) ?? "–").font(
        .system(size: 14, weight: .medium, design: .rounded)
      ).monospacedDigit()
    }
  }
  private func value(_ text: String?, unit: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 2) {
      Text(text ?? "–").font(.system(size: 20, weight: .semibold, design: .rounded))
        .monospacedDigit()
      Text(unit).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
    }.frame(height: 23)
  }
  private func meter(
    _ metric: Metric, symbol: String, tint: Color, values: [Double], floor: Double,
    @ViewBuilder display: () -> some View
  ) -> some View {
    let selected = store.metric == metric
    return Button {
      store.page = .activity
      store.metric = selected ? nil : metric
    } label: {
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 4) {
          Image(systemName: symbol).foregroundStyle(tint)
          Text(metric.rawValue).foregroundStyle(.primary.opacity(0.75))
          if metric == .memory, let pressureColor {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(pressureColor)
              .accessibilityLabel("Memory pressure \(store.system?.pressure?.label ?? "")")
          }
        }.font(.system(size: 11, weight: .medium))
        display().lineLimit(1).minimumScaleFactor(0.78)
        Trace(values: values, color: tint, floor: floor, step: 2.5).frame(height: 22)
      }
      .padding(.horizontal, 8).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
      .background(selected ? tint.opacity(0.14) : Color.clear, in: .rect(cornerRadius: 13))
      .contentShape(.rect(cornerRadius: 13))
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .help(help(metric))
  }
  private func help(_ metric: Metric) -> String {
    switch metric {
    case .cpu: "All cores combined. Show the busiest workloads."
    case .memory:
      "Used of \(memoryText(store.system?.memoryTotal ?? 0)). \(store.system?.pressure?.label ?? "Unknown") memory pressure. Show the largest workloads."
    case .network:
      "Download and upload in bytes per second. Graph shows their sum. Show listening ports."
    }
  }
}
