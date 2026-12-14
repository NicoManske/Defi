import DefiConfig
import SwiftUI

/// `[window_search]`: the panel's size and background, and the two countdowns.
@MainActor
struct WindowSearchSettingsView: View {
  let model: DefiSettingsModel
  let request: SettingsRevealRequest

  var body: some View {
    let search = model.config.windowSearch
    Form {
      Section("Size", symbol: "square.grid.2x2", color: .pink,
        info: "The search shows every window in this grid and scrolls past its rows.") {
        WindowSearchSizePreview(search: search)
        integerRow(.windowSearchColumns, key: "columns", value: search.columns,
          range: WindowSearchConfig.columnRange, unit: "")
        integerRow(.windowSearchRows, key: "rows", value: search.rows, range: WindowSearchConfig.rowRange, unit: "")
        SettingsNumberRow(
          title: SettingsOption.windowSearchCardScale.title, value: search.cardScale * 100,
          range: WindowSearchConfig.cardScaleRange.lowerBound * 100...WindowSearchConfig.cardScaleRange.upperBound * 100,
          step: 10, unit: "%",
          onChange: { set("card_scale", clamped($0 / 100, to: WindowSearchConfig.cardScaleRange)) }
        )
          .settingsSearchTarget(.windowSearchCardScale)
      }
      Section("Look", symbol: "circle.lefthalf.filled", color: .purple) {
        HStack {
          SettingsInfoLabel(SettingsOption.windowSearchPosition.title,
            "How far down the display the field sits. 20% is about where Spotlight opens.")
          Slider(value: Binding(get: { search.verticalPosition }, set: {
            set("vertical_position", clamped(($0 * 20).rounded() / 20, to: WindowSearchConfig.verticalPositionRange))
          }), in: WindowSearchConfig.verticalPositionRange)
          Text(percent(search.verticalPosition)).monospacedDigit().frame(width: 44, alignment: .trailing)
        }
          .settingsSearchTarget(.windowSearchPosition)
        HStack {
          SettingsInfoLabel(SettingsOption.windowSearchOpacity.title,
            "The cards stay opaque. Reduce Transparency keeps the background solid.")
          Slider(value: Binding(get: { search.opacity }, set: {
            set("opacity", clamped(($0 * 20).rounded() / 20, to: WindowSearchConfig.opacityRange))
          }), in: WindowSearchConfig.opacityRange)
          Text(percent(search.opacity)).monospacedDigit().frame(width: 44, alignment: .trailing)
        }
          .settingsSearchTarget(.windowSearchOpacity)
        Text("The countdown border takes the focused border color from Appearance.")
          .settingsNote()
      }
      Section("Countdown", symbol: "timer", color: .orange,
        info: "Once you type, the selected card's border runs out and its choice is made. Each key starts it again.") {
        Toggle(isOn: boolBinding("switch_countdown", search.switchCountdown)) {
          SettingsInfoLabel(SettingsOption.windowSearchSwitchCountdown.title,
            "Focuses the selected window, or brings the selected running app forward.")
        }
          .settingsSearchTarget(.windowSearchSwitchCountdown)
        if search.switchCountdown || request.reveals(.windowSearchSwitchSeconds) {
          integerRow(.windowSearchSwitchSeconds, key: "switch_countdown_seconds",
            value: search.switchCountdownSeconds, range: WindowSearchConfig.secondsRange, unit: "s")
        }
        Toggle(isOn: boolBinding("launch_countdown", search.launchCountdown)) {
          SettingsInfoLabel(SettingsOption.windowSearchLaunchCountdown.title,
            "Opens the selected app that is not running yet. Off, an app opens only with Return or a click.")
        }
          .settingsSearchTarget(.windowSearchLaunchCountdown)
        if search.launchCountdown || request.reveals(.windowSearchLaunchSeconds) {
          integerRow(.windowSearchLaunchSeconds, key: "launch_countdown_seconds",
            value: search.launchCountdownSeconds, range: WindowSearchConfig.secondsRange, unit: "s")
        }
      }
    }
    .formStyle(.settingsCards)
    .animation(.smooth(duration: 0.3), value: search.switchCountdown)
    .animation(.smooth(duration: 0.3), value: search.launchCountdown)
    .modifier(SettingsRevealModifier(request: request))
  }

  private func integerRow(
    _ option: SettingsOption, key: String, value: Int, range: ClosedRange<Int>, unit: String
  ) -> some View {
    SettingsNumberRow(
      title: option.title, value: Double(value), range: Double(range.lowerBound)...Double(range.upperBound),
      step: 1, unit: unit,
      onChange: { set(key, String(min(max(Int($0.rounded()), range.lowerBound), range.upperBound))) }
    )
      .settingsSearchTarget(option)
  }

  private func clamped(_ value: Double, to range: ClosedRange<Double>) -> String {
    String(min(max(value, range.lowerBound), range.upperBound))
  }

  private func set(_ key: String, _ value: String) {
    model.set(table: "window_search", key: key, value: value)
  }

  private func boolBinding(_ key: String, _ value: Bool) -> Binding<Bool> {
    Binding(get: { value }, set: { set(key, $0 ? "true" : "false") })
  }
}

/// The grid the settings make, at the panel's proportions, so a change shows before the next search.
private struct WindowSearchSizePreview: View {
  let search: WindowSearchConfig

  var body: some View {
    let layout = WindowSearchLayout(config: search)
    let scale = min(420 / layout.size.width, 200 / layout.size.height)
    VStack(spacing: 0) {
      HStack(spacing: 6) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        Capsule().fill(.quaternary).frame(width: 90, height: 6)
        Spacer()
      }
      .padding(.horizontal, 12)
      .frame(height: WindowSearchLayout.fieldHeight * scale)
      Divider()
      // The rows in view, and the peek of the next.
      VStack(alignment: .leading, spacing: WindowSearchLayout.spacing * scale) {
        ForEach(0...search.rows, id: \.self) { _ in
          HStack(spacing: WindowSearchLayout.spacing * scale) {
            ForEach(0..<search.columns, id: \.self) { _ in
              RoundedRectangle(cornerRadius: 4).fill(.tertiary)
                .frame(width: layout.cardWidth * scale, height: layout.cardHeight * scale)
            }
          }
        }
      }
      .padding(WindowSearchLayout.padding * scale)
      .frame(height: layout.size.height * scale - WindowSearchLayout.fieldHeight * scale - 1, alignment: .top)
      .clipped()
    }
    .frame(width: layout.size.width * scale, height: layout.size.height * scale)
    .background(.background.secondary, in: .rect(cornerRadius: WindowSearchLayout.cornerRadius * scale))
    .overlay { RoundedRectangle(cornerRadius: WindowSearchLayout.cornerRadius * scale).strokeBorder(.separator) }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 8)
    .accessibilityElement()
    .accessibilityLabel("Preview: \(search.columns) columns, \(search.rows) rows")
    .animation(.smooth(duration: 0.25), value: search)
  }
}
