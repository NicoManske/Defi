import AppKit
import DefiConfig
import DefiCore
import DefiMacOS
import DefiModel
import SwiftUI

public struct WindowSearchEntry: Equatable, Sendable {
  public let id: WindowID
  public let title: String
  public let appID: String
  public let processID: Int32?

  public init(id: WindowID, title: String, appID: String, processID: Int32?) {
    self.id = id
    self.title = title
    self.appID = appID
    self.processID = processID
  }
}

/// An app the window search can open.
public struct WindowSearchApp: Equatable, Sendable {
  public let bundleID: String
  public let name: String
  public let url: URL

  public init(bundleID: String, name: String, url: URL) {
    self.bundleID = bundleID
    self.name = name
    self.url = url
  }
}

/// What a card stands for.
public enum WindowSearchItem: Hashable, Sendable {
  case window(WindowID)
  case app(bundleID: String)
}

/// What the search chose.
public enum WindowSearchChoice: Equatable, Sendable {
  case window(WindowID)
  /// Launches the app, or brings it forward when it runs.
  case app(URL)
}

/// What the window search shows and what a key does to it, without AppKit.
struct WindowSearchModel: Equatable {
  /// Cards per row, which up and down step by.
  var columns = 4

  /// Most recently focused first.
  private(set) var candidates: [WindowSearchCandidate]
  private(set) var apps: [WindowSearchApp]
  private(set) var query = ""
  /// Matching windows best first, then matching apps; every window, most recent first,
  /// before anything is typed.
  private(set) var shown: [WindowSearchItem] = []
  /// How many of `shown` are windows: the apps start a row of their own after them.
  private(set) var windowCount = 0
  private(set) var selection = 0

  init(candidates: [WindowSearchCandidate], apps: [WindowSearchApp] = [], columns: Int = 4) {
    self.candidates = candidates
    self.apps = apps
    self.columns = columns
    refresh()
  }

  var selectedItem: WindowSearchItem? { shown.indices.contains(selection) ? shown[selection] : nil }
  var selectedWindowID: WindowID? {
    if case .window(let id)? = selectedItem { return id }
    return nil
  }
  /// How long the countdown to the selection lasts, or nil when none runs: only a typed query
  /// counts down, to a window or running app as `switch_countdown` says, to opening an app as
  /// `launch_countdown` says.
  func countdown(_ settings: WindowSearchConfig, isRunning: (String) -> Bool) -> TimeInterval? {
    guard !query.isEmpty, let item = selectedItem else { return nil }
    let (enabled, seconds) = switch item {
    case .app(let bundleID) where !isRunning(bundleID):
      (settings.launchCountdown, settings.launchCountdownSeconds)
    case .window, .app:
      (settings.switchCountdown, settings.switchCountdownSeconds)
    }
    return enabled ? TimeInterval(seconds) : nil
  }

  enum Outcome: Equatable { case changed, unchanged, choose(WindowSearchItem), close }

  mutating func apply(_ key: WindowSearchKey) -> Outcome {
    switch key {
    case .text(let text):
      // A leading space separates nothing.
      guard !query.isEmpty || !text.allSatisfy(\.isWhitespace) else { return .unchanged }
      setQuery(query + text)
    case .deleteBackward:
      guard !query.isEmpty else { return .unchanged }
      setQuery(String(query.dropLast()))
    case .deleteWord:
      guard !query.isEmpty else { return .unchanged }
      var next = query
      while next.last?.isWhitespace == true { next.removeLast() }
      while let last = next.last, !last.isWhitespace { next.removeLast() }
      setQuery(next)
    case .left, .right:
      guard shown.count > 1 else { return .unchanged }
      selection = (selection + (key == .right ? 1 : shown.count - 1)) % shown.count
    case .up, .down:
      guard shown.indices.contains(selection) else { return .unchanged }
      let (row, column) = position(of: selection)
      let target = row + (key == .down ? 1 : -1)
      // The card below or above, or the last of a shorter row.
      guard let next = shown.indices.filter({ position(of: $0).row == target })
        .last(where: { position(of: $0).column <= column }) else { return .unchanged }
      selection = next
    case .confirm:
      return selectedItem.map(Outcome.choose) ?? .unchanged
    case .cancel:
      return .close
    }
    return .changed
  }

  /// A card's row and column; the apps begin on the row after the last window's.
  func position(of index: Int) -> (row: Int, column: Int) {
    guard index >= windowCount else { return (index / columns, index % columns) }
    let app = index - windowCount
    return ((windowCount + columns - 1) / columns + app / columns, app % columns)
  }

  /// Windows that closed leave the results; the selection stays on its card when it can.
  mutating func replaceCandidates(_ candidates: [WindowSearchCandidate]) {
    keepingSelection { $0.candidates = candidates }
  }

  mutating func replaceApps(_ apps: [WindowSearchApp]) {
    keepingSelection { $0.apps = apps }
  }

  private mutating func keepingSelection(_ change: (inout Self) -> Void) {
    let selected = selectedItem
    change(&self)
    refresh()
    selection = selected.flatMap(shown.firstIndex(of:)) ?? 0
  }

  private mutating func setQuery(_ next: String) {
    query = next
    refresh()
    selection = 0
  }

  private mutating func refresh() {
    guard !query.isEmpty else {
      shown = candidates.map { .window($0.windowID) }
      windowCount = shown.count
      return
    }
    let windows = windowSearchResults(query: query, candidates: candidates).map(WindowSearchItem.window)
    let matchingApps = windowSearchRanked(query: query, candidates: apps.map {
      (id: $0.bundleID, title: "", appName: $0.name, appID: "\($0.bundleID) \($0.url.lastPathComponent)")
    }).map { WindowSearchItem.app(bundleID: $0) }
    shown = windows + matchingApps
    windowCount = windows.count
  }
}

/// Spotlight's search over Defi's windows and apps: every window, or every match, as cards in a
/// grid, the first selected, and a countdown that focuses the selection once typing stops.
/// It never takes focus: the event tap brings it the keys.
@MainActor
public final class WindowSearchController {
  static let panelTitle = "Defi window search"

  private var settings = WindowSearchConfig()
  private var layout = WindowSearchLayout()
  private var accent = Color.accentColor
  private var countdownDuration: TimeInterval = 5
  private var panel: NSPanel?
  private var hosting: WindowSearchHostingView?
  private var model = WindowSearchModel(candidates: [])
  private var cards: [WindowSearchItem: WindowSearchCard] = [:]
  private var appURLs: [String: URL] = [:]
  private let catalog: ApplicationCatalog
  private let scroll = WindowSearchScroll()
  private var previews = false
  private var generation: UInt64 = 0
  /// When the countdown started, and its own number, so a newer key outlives an older timer.
  private var countdownStart: Date?
  private var countdownID: UInt64 = 0
  private var outsideClickMonitor: Any?
  private let schedule: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void
  /// The search ended, choosing that window or app, or nothing.
  public var ended: @MainActor (_ generation: UInt64, _ choice: WindowSearchChoice?) -> Void = { _, _ in }

  public init(
    catalog: ApplicationCatalog = .shared,
    schedule: @escaping @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, work in
      DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated(work) }
    }
  ) {
    self.catalog = catalog
    self.schedule = schedule
  }

  public var isOpen: Bool { panel != nil }
  var query: String { model.query }
  var selectedWindowID: WindowID? { model.selectedWindowID }
  var countdownRunning: Bool { countdownStart != nil }

  public func open(
    _ entries: [WindowSearchEntry], on monitorID: MonitorID?, previews: Bool, generation: UInt64,
    settings: WindowSearchConfig = WindowSearchConfig(), borderColor: UInt32? = nil
  ) {
    close()
    self.generation = generation
    self.previews = previews && CGPreflightScreenCaptureAccess()
    self.settings = settings
    layout = WindowSearchLayout(config: settings)
    accent = borderColor.map(windowSearchColor) ?? .accentColor
    model = WindowSearchModel(candidates: [], columns: layout.columns)
    setEntries(entries)
    setApps(catalog.apps)
    // Apps installed or removed since the last search show up as the scan ends.
    catalog.refresh { [weak self] apps in
      guard let self, self.isOpen, self.generation == generation else { return }
      self.setApps(apps)
      self.render()
    }
    build(on: monitorID)
    outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
      [weak self] _ in
      MainActor.assumeIsolated { self?.end(choosing: nil) }
    }
  }

  /// The windows as they are now: one that closed leaves the search.
  public func update(_ entries: [WindowSearchEntry], generation: UInt64) {
    guard isOpen, generation == self.generation else { return }
    let selected = model.selectedWindowID
    setEntries(entries)
    if model.selectedWindowID != selected { restartCountdown() }
    render()
  }

  public func handleKey(_ key: WindowSearchKey) {
    guard isOpen else { return }
    switch model.apply(key) {
    case .unchanged: return
    case .changed:
      restartCountdown()
      render()
    case .choose(let item): end(choosing: choice(for: item))
    case .close: end(choosing: nil)
    }
  }

  private func choice(for item: WindowSearchItem) -> WindowSearchChoice? {
    switch item {
    case .window(let id): .window(id)
    case .app(let bundleID): appURLs[bundleID].map(WindowSearchChoice.app)
    }
  }

  /// Closes without telling the daemon, which asked for it.
  public func close() {
    if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
    outsideClickMonitor = nil
    countdownStart = nil
    countdownID &+= 1
    panel?.close()
    panel = nil
    hosting = nil
  }

  func click(cardAt index: Int) {
    guard model.shown.indices.contains(index) else { return }
    end(choosing: choice(for: model.shown[index]))
  }

  private func end(choosing choice: WindowSearchChoice?) {
    guard isOpen else { return }
    let generation = generation
    close()
    ended(generation, choice)
  }

  private func setEntries(_ entries: [WindowSearchEntry]) {
    // Built once per window list, not per key.
    cards = cards.filter { if case .app = $0.key { true } else { false } }
    for entry in entries where cards[.window(entry.id)] == nil {
      cards[.window(entry.id)] = WindowSearchCard(entry: entry, previews: previews)
    }
    model.replaceCandidates(entries.compactMap { entry in
      cards[.window(entry.id)].map {
        WindowSearchCandidate(windowID: entry.id, title: entry.title, appName: $0.appName, appID: entry.appID)
      }
    })
  }

  private func setApps(_ apps: [WindowSearchApp]) {
    appURLs = Dictionary(apps.map { ($0.bundleID, $0.url) }) { first, _ in first }
    for app in apps where cards[.app(bundleID: app.bundleID)] == nil {
      cards[.app(bundleID: app.bundleID)] = WindowSearchCard(app: app)
    }
    model.replaceApps(apps)
  }

  /// Each key starts the countdown again, for as long as the selection's kind asks.
  private func restartCountdown() {
    countdownID &+= 1
    guard let duration = model.countdown(settings, isRunning: {
      !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
    }) else {
      countdownStart = nil
      return
    }
    countdownStart = Date()
    countdownDuration = duration
    let id = countdownID
    schedule(duration) { [weak self] in
      guard let self, self.countdownID == id, let item = self.model.selectedItem else { return }
      self.end(choosing: self.choice(for: item))
    }
  }

  private var content: WindowSearchView {
    WindowSearchView(
      layout: layout, opacity: settings.opacity, accent: accent,
      query: model.query,
      cards: model.shown.compactMap { cards[$0] },
      windowCount: model.windowCount,
      selection: model.selection,
      countdownStart: countdownStart, countdown: countdownDuration, scroll: scroll)
  }

  private func render() {
    hosting?.rootView = content
  }

  private func build(on monitorID: MonitorID?) {
    guard let screen = NSScreen.screens.first(where: {
      ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
        .uint64Value == monitorID?.rawValue
    }) ?? NSScreen.main else { return }
    let frame = windowSearchPanelFrame(size: layout.size, in: screen.visibleFrame, position: settings.verticalPosition)
    let panel = WindowSearchPanel(
      contentRect: frame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false, screen: screen)
    panel.title = Self.panelTitle
    panel.setAccessibilityLabel("Search windows")
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.isExcludedFromWindowsMenu = true
    panel.animationBehavior = .none
    panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    let hosting = WindowSearchHostingView(rootView: content)
    hosting.sizingOptions = []
    hosting.clicked = { [weak self] index in self?.click(cardAt: index) }
    panel.contentView = hosting
    self.panel = panel
    self.hosting = hosting
    panel.orderFrontRegardless()
  }
}

private final class WindowSearchPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

/// SwiftUI drops a click while Defi is inactive, which it always is here: AppKit finds the card.
private final class WindowSearchHostingView: NSHostingView<WindowSearchView> {
  var clicked: (Int) -> Void = { _ in }
  private var pressed: Int?

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func mouseDown(with event: NSEvent) { pressed = card(at: event) }

  override func mouseUp(with event: NSEvent) {
    defer { pressed = nil }
    guard let index = card(at: event), index == pressed else { return }
    clicked(index)
  }

  private func card(at event: NSEvent) -> Int? {
    var point = convert(event.locationInWindow, from: nil)
    if !isFlipped { point.y = bounds.height - point.y }
    return rootView.layout.cardIndex(at: point, count: rootView.cards.count, windowCount: rootView.windowCount,
      scrollOffset: rootView.scroll.offset)
  }
}


/// How far the grid scrolled, written by the view and read by the click.
@MainActor
final class WindowSearchScroll {
  var offset: CGFloat = 0
}

/// Centered sideways, the field's top `position` of the way down `visible`, in AppKit's
/// bottom-up coordinates; a panel too tall for that place moves up until it fits.
func windowSearchPanelFrame(size: CGSize, in visible: CGRect, position: Double) -> CGRect {
  let top = visible.maxY - visible.height * position
  let y = min(max(top - size.height, visible.minY), visible.maxY - size.height)
  return CGRect(x: visible.midX - size.width / 2, y: y, width: size.width, height: size.height)
}

/// A window border color, `0xAARRGGBB` as `WindowBorderStyle` keeps it.
func windowSearchColor(_ value: UInt32) -> Color {
  Color(.sRGB, red: Double((value >> 16) & 0xff) / 255, green: Double((value >> 8) & 0xff) / 255,
    blue: Double(value & 0xff) / 255, opacity: Double(windowBorderAlpha(of: value)) / 255)
}

/// The panel's geometry, from `[window_search]`. The view draws with it and a click finds
/// its card with it, so the two never disagree.
struct WindowSearchLayout: Equatable, Sendable {
  static let fieldHeight: CGFloat = 46
  static let headingHeight: CGFloat = 18
  static let padding: CGFloat = 14
  static let spacing: CGFloat = 10
  static let cardRadius: CGFloat = 14
  static let cornerRadius: CGFloat = 24
  /// The top of the next row peeks out, so the grid shows that it scrolls.
  static let peek = 0.3

  var columns = 4
  var rows = 2
  var scale = 1.0

  init(columns: Int = 4, rows: Int = 2, scale: Double = 1) {
    (self.columns, self.rows, self.scale) = (columns, rows, scale)
  }

  init(config: WindowSearchConfig) {
    self.init(columns: config.columns, rows: config.rows, scale: config.cardScale)
  }

  var preview: CGSize { CGSize(width: (184 * scale).rounded(), height: (115 * scale).rounded()) }
  var cardWidth: CGFloat { preview.width + 16 }
  var cardHeight: CGFloat { preview.height + 50 }

  /// Fixed while the search is open, so nothing moves while typing.
  var size: CGSize {
    CGSize(width: 2 * Self.padding + CGFloat(columns) * (cardWidth + Self.spacing) - Self.spacing,
      height: Self.fieldHeight + 1 + Self.padding + (Double(rows) + Self.peek) * (cardHeight + Self.spacing))
  }

  /// Where the apps' grid starts below the windows': after their rows, a gap and the "Apps" heading.
  func appsTop(windowCount: Int) -> CGFloat {
    let rows = CGFloat((windowCount + columns - 1) / columns)
    let windows = rows > 0 ? rows * cardHeight + (rows - 1) * Self.spacing + Self.spacing : 0
    return windows + Self.headingHeight + Self.spacing
  }

  /// The card under a point measured from the panel's top left, or nil; the grid scrolled by `scrollOffset`.
  func cardIndex(at point: CGPoint, count: Int, windowCount: Int? = nil, scrollOffset: CGFloat = 0) -> Int? {
    let windowCount = windowCount ?? count
    let gridTop = Self.fieldHeight + 1
    guard point.y >= gridTop, point.y <= size.height else { return nil }
    let (x, y) = (point.x - Self.padding, point.y - gridTop - Self.padding + scrollOffset)
    let appsTop = appsTop(windowCount: windowCount)
    // Inside the windows' grid, or the apps', each counted from its own top.
    let inApps = count > windowCount && y >= appsTop
    let (offset, top) = inApps ? (windowCount, appsTop) : (0, 0)
    let (columnStride, rowStride) = (cardWidth + Self.spacing, cardHeight + Self.spacing)
    guard x >= 0, y - top >= 0 else { return nil }
    let (column, row) = (Int(x / columnStride), Int((y - top) / rowStride))
    guard column < columns, x - CGFloat(column) * columnStride <= cardWidth,
      y - top - CGFloat(row) * rowStride <= cardHeight
    else { return nil }
    let index = offset + row * columns + column
    return index < (inApps ? count : windowCount) ? index : nil
  }
}

/// What Spotlight writes after the typed text for its top hit: the rest of the name the query
/// starts, then the other name, or only the window's name when the query starts neither.
func windowSearchCompletion(query: String, title: String, appName: String) -> String {
  guard !query.isEmpty else { return "" }
  let options: String.CompareOptions = [.anchored, .caseInsensitive, .diacriticInsensitive, .widthInsensitive]
  for (name, other) in [(appName, title), (title, appName)] where !name.isEmpty {
    if let range = name.range(of: query, options: options) {
      let rest = String(name[range.upperBound...])
      return other.isEmpty || other == name ? rest : "\(rest) — \(other)"
    }
  }
  let name = title.isEmpty ? appName : title
  return name.isEmpty ? "" : " — \(name)"
}

struct WindowSearchCard {
  let title: String
  let appName: String
  let icon: NSImage?
  let picture: (contents: AnyObject, size: CGSize)?
  /// Opens an app rather than focusing a window.
  let isApp: Bool

  init(app: WindowSearchApp) {
    appName = app.name
    title = "Open \(app.name)"
    icon = NSWorkspace.shared.icon(forFile: app.url.path)
    picture = nil
    isApp = true
  }

  init(entry: WindowSearchEntry?, previews: Bool) {
    isApp = false
    let application = entry?.processID.flatMap { NSRunningApplication(processIdentifier: $0) }
    let name = application?.localizedName ?? ""
    appName = name
    title = entry.map { $0.title.isEmpty ? name : $0.title } ?? ""
    icon = application?.icon
    picture = (previews ? entry.flatMap { WindowCaptureStore.shared.picture($0.id) } : nil)
      .flatMap { $0.size.width > 0 && $0.size.height > 0 ? ($0.contents, $0.size) : nil }
  }

  /// The picture fitted inside the preview box, never scaled up.
  func pictureSize(in box: CGSize) -> CGSize? {
    picture.map {
      let scale = min(box.width / $0.size.width, box.height / $0.size.height, 1)
      return CGSize(width: $0.size.width * scale, height: $0.size.height * scale)
    }
  }
}

/// Spotlight's field above a fixed grid of every window or every match, then the matching
/// apps under their own heading, scrolled to the selection.
struct WindowSearchView: View {
  private typealias Metrics = WindowSearchLayout

  let layout: WindowSearchLayout
  /// Of the background only: the cards stay opaque.
  let opacity: Double
  let accent: Color
  let query: String
  let cards: [WindowSearchCard]
  /// The first cards are windows; the rest are apps.
  let windowCount: Int
  let selection: Int
  let countdownStart: Date?
  let countdown: TimeInterval
  let scroll: WindowSearchScroll
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  private var cornerRadius: CGFloat { Metrics.cornerRadius }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      field
      Divider().opacity(0.6)
      results
    }
    .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
    .background { surface }
    .clipShape(.rect(cornerRadius: cornerRadius))
    .overlay {
      RoundedRectangle(cornerRadius: cornerRadius)
        .strokeBorder(.white.opacity(0.16), lineWidth: 1)
    }
  }

  @ViewBuilder private var surface: some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius)
    if reduceTransparency {
      shape.fill(Color(nsColor: .windowBackgroundColor))
    } else if #available(macOS 26, *) {
      Color.clear.glassEffect(.regular, in: shape).opacity(opacity)
    } else {
      shape.fill(.regularMaterial).opacity(opacity)
    }
  }

  private var field: some View {
    let selected = cards.indices.contains(selection) ? cards[selection] : nil
    let completion = selected.map {
      windowSearchCompletion(query: query, title: $0.isApp ? "Open" : $0.title, appName: $0.appName)
    } ?? ""
    return HStack(spacing: 10) {
      Image(systemName: "magnifyingglass")
        .font(.system(size: 18, weight: .regular))
        .foregroundStyle(.secondary)
      HStack(spacing: 0) {
        Text(query).layoutPriority(1)
        // One caret for the whole session, so its pulse never restarts while typing.
        WindowSearchCaret()
        if query.isEmpty {
          Text("Search Windows").foregroundStyle(.tertiary)
        } else if !completion.isEmpty {
          // Spotlight's top hit, written on as if selected.
          Text(completion)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 3)
            .background(.white.opacity(0.14), in: .rect(cornerRadius: 5))
        }
      }
      .lineLimit(1)
      .truncationMode(.tail)
      Spacer(minLength: 0)
    }
    .font(.system(size: 20))
    .padding(.horizontal, 18)
    .frame(height: Metrics.fieldHeight)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(query.isEmpty ? "Search windows" : "Search windows: \(query)")
  }

  @ViewBuilder private var results: some View {
    if cards.isEmpty {
      Text(query.isEmpty ? "No windows" : "No windows match")
        .font(.system(size: 15))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      ScrollViewReader { proxy in
        ScrollView(.vertical) {
          // Fixed gaps, so a click finds its card by geometry: see WindowSearchLayout.cardIndex.
          VStack(alignment: .leading, spacing: 0) {
            if windowCount > 0 {
              grid(0..<windowCount)
            }
            if cards.count > windowCount {
              if windowCount > 0 { Color.clear.frame(height: Metrics.spacing) }
              HStack(spacing: 8) {
                Text("Apps").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                VStack { Divider().opacity(0.6) }
              }
              .frame(height: Metrics.headingHeight)
              .padding(.bottom, Metrics.spacing)
              grid(windowCount..<cards.count)
            }
          }
          .padding(Metrics.padding)
        }
        .scrollIndicators(.automatic)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, offset in
          scroll.offset = offset
        }
        .onAppear { proxy.scrollTo(selection) }
        // Only as far as it takes to show the selection.
        .onChange(of: selection) { proxy.scrollTo(selection) }
        .onChange(of: query) { proxy.scrollTo(0, anchor: .top) }
      }
    }
  }

  private func grid(_ indices: Range<Int>) -> some View {
    LazyVGrid(columns: Array(repeating: GridItem(.fixed(layout.cardWidth), spacing: Metrics.spacing),
      count: layout.columns), alignment: .leading, spacing: Metrics.spacing) {
      ForEach(indices, id: \.self) { index in
        card(cards[index], selected: index == selection).id(index)
      }
    }
  }

  private func card(_ card: WindowSearchCard, selected: Bool) -> some View {
    VStack(spacing: 8) {
      Group {
        if card.isApp {
          // Unlike a window card without its picture: a lighter tile, and a launch glyph.
          appIcon(card, size: 72)
            .frame(width: layout.preview.width, height: layout.preview.height)
            .background(.white.opacity(0.08), in: .rect(cornerRadius: 10))
            .overlay(alignment: .topTrailing) {
              Image(systemName: "arrow.up.forward.app")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(8)
            }
        } else if let picture = card.picture, let size = card.pictureSize(in: layout.preview) {
          WindowPictureView(contents: picture.contents)
            .frame(width: size.width, height: size.height)
            .overlay(alignment: .bottomLeading) { appIcon(card, size: 32).offset(x: -6, y: 6) }
        } else {
          appIcon(card, size: 64)
        }
      }
      .frame(width: layout.preview.width, height: layout.preview.height)
      Text(card.title)
        .font(.system(size: 13, weight: .medium))
        .lineLimit(1)
        .truncationMode(.tail)
    }
    .padding(8)
    .frame(width: layout.cardWidth, height: layout.cardHeight, alignment: .top)
    .background(selected ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: Metrics.cardRadius))
    .overlay {
      if selected, let countdownStart {
        WindowSearchCountdown(start: countdownStart, duration: countdown, radius: Metrics.cardRadius, color: accent)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(card.appName.isEmpty || card.appName == card.title
      ? card.title : "\(card.title), \(card.appName)")
    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
  }

  @ViewBuilder private func appIcon(_ card: WindowSearchCard, size: CGFloat) -> some View {
    if let icon = card.icon {
      Image(nsImage: icon).resizable().frame(width: size, height: size)
    }
  }
}

/// A text caret that fades in and out, as a pulse rather than a hard blink.
private struct WindowSearchCaret: View {
  @State private var dimmed = false

  var body: some View {
    Rectangle()
      .fill(Color.accentColor)
      .frame(width: 2, height: 22)
      .padding(.horizontal, 1)
      .opacity(dimmed ? 0.1 : 1)
      .onAppear {
        withAnimation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true)) { dimmed = true }
      }
      .accessibilityHidden(true)
  }
}

/// The selection's border runs out clockwise from the top, like a clock, as the countdown does.
private struct WindowSearchCountdown: View {
  let start: Date
  let duration: TimeInterval
  let radius: CGFloat
  /// `[decorations.borders].color`, as the focused window's border.
  let color: Color
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    // Reduce Motion steps it once a second.
    TimelineView(.animation(minimumInterval: reduceMotion ? 1 : nil)) { context in
      let elapsed = min(max(context.date.timeIntervalSince(start) / duration, 0), 1)
      ZStack {
        WindowSearchBorder(radius: radius)
          .stroke(.white.opacity(0.12), lineWidth: 3)
        WindowSearchBorder(radius: radius)
          .trim(from: elapsed, to: 1)
          .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
      }
      .padding(1.5)
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

/// A rounded rectangle that starts at the middle of its top edge and runs clockwise.
private struct WindowSearchBorder: Shape {
  let radius: CGFloat

  func path(in rect: CGRect) -> Path {
    let r = min(radius, rect.width / 2, rect.height / 2)
    var path = Path()
    path.move(to: CGPoint(x: rect.midX, y: rect.minY))
    path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.maxY), radius: r)
    path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.maxY), radius: r)
    path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.minY), radius: r)
    path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.midX, y: rect.minY), radius: r)
    path.closeSubpath()
    return path
  }
}
