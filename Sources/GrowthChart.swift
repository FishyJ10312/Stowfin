import Charts
import SwiftUI

/// Timeline for Tools → Growth. Two separate charts, each with one axis: used space on the
/// startup disk from the periodic free-space readings, and the apps that grew most across
/// storage analyses of the same scope. The list below the charts is the table view.
struct GrowthChartView: View {
  @EnvironmentObject var model: AppModel
  @ObservedObject var tools: WorkbenchModel
  @SweepViewState private var hoveredUsed: Date?
  @SweepViewState private var hoveredOwner: Date?
  /// Fixed order, never cycled: at most four apps are drawn.
  static let palette: [Color] = [
    Color.sweep(light: (0.145, 0.490, 0.878), dark: (0.200, 0.549, 0.929)),
    Color.sweep(light: (0.957, 0.447, 0.188), dark: (0.906, 0.400, 0.141)),
    Color.sweep(light: (0.000, 0.722, 0.580), dark: (0.000, 0.659, 0.533)),
    Color.sweep(light: (0.949, 0.651, 0.000), dark: (0.824, 0.557, 0.020)),
  ]
  private var used: [GrowthSeriesPoint] { GrowthSeries.usedSpace(model.freeSpace.samples) }
  private var owners: [GrowthSeriesPoint] { GrowthSeries.topOwners(tools.growth, limit: Self.palette.count) }
  private var ownerNames: [String] {
    var seen = Set<String>()
    return owners.map(\.series).filter { seen.insert($0).inserted }
  }
  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      panel(title: "磁盘已用空间", caption: caption(used, hoveredUsed, fallback: "轻扫运行时每隔几小时记录一次")) {
        if used.count < 2 { waiting("读数积累中，保持轻扫或菜单栏监控运行即可") } else { usedChart }
      }
      panel(title: "增长最多的应用", caption: caption(owners, hoveredOwner, fallback: "同一扫描范围的各次空间分析")) {
        if owners.isEmpty { waiting("同一范围完成两次空间分析，且有应用变大后显示") } else { ownersChart }
      }
    }
  }
  private var usedChart: some View {
    Chart {
      ForEach(used) { point in
        LineMark(x: .value(L("日期"), point.date), y: .value(L("占用"), Double(point.bytes)))
          .foregroundStyle(Self.palette[0]).lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        if used.count <= 31 {
          PointMark(x: .value(L("日期"), point.date), y: .value(L("占用"), Double(point.bytes)))
            .foregroundStyle(Self.palette[0]).symbolSize(36)
        }
      }
      if let hovered = nearest(used, hoveredUsed) {
        RuleMark(x: .value(L("日期"), hovered.date)).foregroundStyle(SweepStyle.secondary.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1))
      }
    }
    .chartYScale(domain: .automatic(includesZero: false))
    .chartYAxis { byteAxis }
    .chartXAxis { dateAxis }
    .chartOverlay { proxy in hoverLayer(proxy) { hoveredUsed = $0 } }
    .accessibilityLabel(L("磁盘已用空间趋势"))
  }
  private var ownersChart: some View {
    Chart {
      ForEach(owners) { point in
        LineMark(x: .value(L("日期"), point.date), y: .value(L("占用"), Double(point.bytes)))
          .foregroundStyle(by: .value(L("应用"), L(point.series)))
          .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        PointMark(x: .value(L("日期"), point.date), y: .value(L("占用"), Double(point.bytes)))
          .foregroundStyle(by: .value(L("应用"), L(point.series))).symbolSize(36)
      }
      if let hovered = nearest(owners, hoveredOwner) {
        RuleMark(x: .value(L("日期"), hovered.date)).foregroundStyle(SweepStyle.secondary.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1))
      }
    }
    .chartForegroundStyleScale(domain: ownerNames.map { L($0) }, range: Array(Self.palette.prefix(ownerNames.count)))
    .chartLegend(position: .bottom, alignment: .leading)
    .chartYAxis { byteAxis }
    .chartXAxis { dateAxis }
    .chartOverlay { proxy in hoverLayer(proxy) { hoveredOwner = $0 } }
    .accessibilityLabel(L("增长最多的应用趋势"))
  }
  private var byteAxis: some AxisContent {
    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
      AxisGridLine().foregroundStyle(SweepStyle.line)
      AxisValueLabel {
        if let bytes = value.as(Double.self) { Text(verbatim: formatBytes(Int64(max(0, bytes)))).foregroundStyle(SweepStyle.secondary) }
      }
    }
  }
  private var dateAxis: some AxisContent {
    AxisMarks(values: .automatic(desiredCount: 4)) { _ in
      AxisGridLine().foregroundStyle(SweepStyle.line)
      AxisValueLabel(format: Date.FormatStyle.dateTime.month().day().locale(InterfaceLanguage.current.locale))
    }
  }
  /// Pointer tracking over the whole plot, so the target is larger than the line.
  private func hoverLayer(_ proxy: ChartProxy, update: @escaping (Date?) -> Void) -> some View {
    GeometryReader { geometry in
      Rectangle().fill(Color.clear).contentShape(Rectangle())
        .onContinuousHover { phase in
          switch phase {
          case .active(let location):
            let origin = geometry[proxy.plotAreaFrame].origin
            update(proxy.value(atX: location.x - origin.x, as: Date.self))
          case .ended: update(nil)
          }
        }
    }
  }
  private func nearest(_ points: [GrowthSeriesPoint], _ date: Date?) -> GrowthSeriesPoint? {
    guard let date else { return nil }
    return points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
  }
  /// The hovered reading, or what the chart shows when nothing is hovered.
  private func caption(_ points: [GrowthSeriesPoint], _ date: Date?, fallback: String) -> String {
    guard let hovered = nearest(points, date) else { return L(fallback) }
    let day = hovered.date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(InterfaceLanguage.current.locale))
    let same = points.filter { $0.date == hovered.date }
    if same.count > 1 { return day + " · " + same.map { L($0.series) + " " + formatBytes($0.bytes) }.joined(separator: " · ") }
    return day + " · " + formatBytes(hovered.bytes)
  }
  private func waiting(_ text: String) -> some View {
    Text(L(text)).font(.system(size: 12)).foregroundStyle(SweepStyle.secondary)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center).multilineTextAlignment(.center)
  }
  private func panel<Content: View>(title: String, caption: String, @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(L(title)).font(.system(size: 14, weight: .semibold))
      Text(verbatim: caption).font(.system(size: 11)).foregroundStyle(SweepStyle.secondary).lineLimit(2)
        .frame(height: 28, alignment: .topLeading)
      content().frame(height: 170)
    }.padding(14).frame(maxWidth: .infinity, alignment: .leading).sweepCard()
  }
}
