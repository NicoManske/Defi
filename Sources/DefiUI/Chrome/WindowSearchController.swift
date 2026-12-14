import AppKit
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

/// What the window search shows and what a key does to it, without AppKit.
struct WindowSearchModel: Equatable {
  static let columns = 4

  /// Most recently focused first.
  private(set) var candidates: [WindowSearchCandidate]
  private(set) var query = ""
  /// Every match, best first; every window, most recent first, before anything is typed.
  private(set) var shown: [WindowID] = []
  private(set) var selection = 0

  init(candidates: [WindowSearchCandidate]) {
    self.candidates = candidates
    shown = candidates.map(\.windowID)
  }

  var selectedWindowID: WindowID? { shown.indices.contains(selection) ? shown[selection] : nil }
  /// Only a typed query counts down: browsing every window waits for Return.
  var countsDown: Bool { !query.isEmpty && selectedWindowID != nil }

  enum Outcome: Equatable { case changed, unchanged, choose(WindowID), close }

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
    case .up:
      guard selection >= Self.columns else { return .unchanged }
      selection -= Self.columns
    case .down:
      // From above a short last row, down lands on its last card.
      guard selection / Self.columns < (shown.count - 1) / Self.columns else { return .unchanged }
      selection = min(selection + Self.columns, shown.count - 1)
    case .confirm:
      return selectedWindowID.map(Outcome.choose) ?? .unchanged
    case .cancel:
      return .close
    }
    return .changed
  }

  /// Windows that closed leave the results; the selection stays on its window when it can.
  mutating func replaceCandidates(_ candidates: [WindowSearchCandidate]) {
    let selected = selectedWindowID
    self.candidates = candidates
    refresh()
    selection = selected.flatMap(shown.firstIndex(of:)) ?? 0
  }

  private mutating func setQuery(_ next: String) {
    query = next
    refresh()
    selection = 0
  }

  private mutating func refresh() {
    shown = query.isEmpty ? candidates.map(\.windowID) : windowSearchResults(query: query, candidates: candidates)
  }
}

/// Spotlight's search over Defi's windows: the best four matches as pictures, the first
/// selected, and a countdown that focuses the selection once typing stops.
/// It never takes focus: the event tap brings it the keys.
@MainActor
public final class WindowSearchController {
  static let panelTitle = "Defi window search"
  static let countdown: TimeInterval = 5

  private var panel: NSPanel?
  private var hosting: WindowSearchHostingView?
  private var model = WindowSearchModel(candidates: [])
  private var cards: [WindowID: WindowSearchCard] = [:]
  private let scroll = WindowSearchScroll()
  private var previews = false
  private var generation: UInt64 = 0
  /// When the countdown started, and its own number, so a newer key outlives an older timer.
  private var countdownStart: Date?
  private var countdownID: UInt64 = 0
  private var outsideClickMonitor: Any?
  private let schedule: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void
  /// The search ended, choosing that window or none.
  public var ended: @MainActor (_ generation: UInt64, _ choice: WindowID?) -> Void = { _, _ in }

  public init(
    schedule: @escaping @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, work in
      DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated(work) }
    }
  ) {
    self.schedule = schedule
  }

  public var isOpen: Bool { panel != nil }
  var query: String { model.query }
  var selectedWindowID: WindowID? { model.selectedWindowID }
  var countdownRunning: Bool { countdownStart != nil }

  public func open(_ entries: [WindowSearchEntry], on monitorID: MonitorID?, previews: Bool, generation: UInt64) {
    close()
    self.generation = generation
    self.previews = previews && CGPreflightScreenCaptureAccess()
    model = WindowSearchModel(candidates: [])
    setEntries(entries)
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
    case .choose(let windowID): end(choosing: windowID)
    case .close: end(choosing: nil)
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
    end(choosing: model.shown[index])
  }

  private func end(choosing windowID: WindowID?) {
    guard isOpen else { return }
    let generation = generation
    close()
    ended(generation, windowID)
  }

  private func setEntries(_ entries: [WindowSearchEntry]) {
    // Built once per window list, not per key.
    cards = Dictionary(entries.map { ($0.id, WindowSearchCard(entry: $0, previews: previews)) }) { first, _ in first }
    model.replaceCandidates(entries.compactMap { entry in
      cards[entry.id].map {
        WindowSearchCandidate(windowID: entry.id, title: entry.title, appName: $0.appName, appID: entry.appID)
      }
    })
  }

  /// Only a selection of a typed query counts down: browsing, or a query matching nothing, waits.
  private func restartCountdown() {
    countdownID &+= 1
    guard model.countsDown else {
      countdownStart = nil
      return
    }
    countdownStart = Date()
    let id = countdownID
    schedule(Self.countdown) { [weak self] in
      guard let self, self.countdownID == id, let windowID = self.model.selectedWindowID else { return }
      self.end(choosing: windowID)
    }
  }

  private var content: WindowSearchView {
    WindowSearchView(
      query: model.query,
      cards: model.shown.compactMap { cards[$0] },
      selection: model.selection,
      countdownStart: countdownStart, countdown: Self.countdown, scroll: scroll)
  }

  private func render() {
    hosting?.rootView = content
  }

  private func build(on monitorID: MonitorID?) {
    guard let screen = NSScreen.screens.first(where: {
      ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
        .uint64Value == monitorID?.rawValue
    }) ?? NSScreen.main else { return }
    let bounds = screen.visibleFrame
    let size = WindowSearchView.size
    // Where Spotlight sits: centered, a little above the middle.
    let frame = CGRect(x: bounds.midX - size.width / 2, y: bounds.minY + bounds.height * 0.68 - size.height,
      width: size.width, height: size.height)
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
    return windowSearchCardIndex(at: point, count: rootView.cards.count, scrollOffset: rootView.scroll.offset)
  }
}


/// How far the grid scrolled, written by the view and read by the click.
@MainActor
final class WindowSearchScroll {
  var offset: CGFloat = 0
}

/// The card under a point measured from the panel's top left, or nil; the grid scrolled by `scrollOffset`.
@MainActor
func windowSearchCardIndex(at point: CGPoint, count: Int, scrollOffset: CGFloat = 0) -> Int? {
  let gridTop = WindowSearchView.fieldHeight + 1
  guard point.y >= gridTop, point.y <= WindowSearchView.size.height else { return nil }
  let (x, y) = (point.x - WindowSearchView.padding, point.y - gridTop - WindowSearchView.padding + scrollOffset)
  let (columnStride, rowStride) = (WindowSearchView.cardWidth + WindowSearchView.spacing,
    WindowSearchView.cardHeight + WindowSearchView.spacing)
  guard x >= 0, y >= 0 else { return nil }
  let (column, row) = (Int(x / columnStride), Int(y / rowStride))
  guard column < WindowSearchModel.columns, x - CGFloat(column) * columnStride <= WindowSearchView.cardWidth,
    y - CGFloat(row) * rowStride <= WindowSearchView.cardHeight
  else { return nil }
  let index = row * WindowSearchModel.columns + column
  return index < count ? index : nil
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
  static let preview = CGSize(width: 184, height: 115)

  let title: String
  let appName: String
  let icon: NSImage?
  let picture: (contents: AnyObject, size: CGSize)?

  init(entry: WindowSearchEntry?, previews: Bool) {
    let application = entry?.processID.flatMap { NSRunningApplication(processIdentifier: $0) }
    let name = application?.localizedName ?? ""
    appName = name
    title = entry.map { $0.title.isEmpty ? name : $0.title } ?? ""
    icon = application?.icon
    picture = (previews ? entry.flatMap { WindowCaptureStore.shared.picture($0.id) } : nil)
      .flatMap { $0.size.width > 0 && $0.size.height > 0 ? ($0.contents, $0.size) : nil }
  }

  /// The picture fitted inside the preview box, never scaled up.
  var pictureSize: CGSize? {
    picture.map {
      let scale = min(Self.preview.width / $0.size.width, Self.preview.height / $0.size.height, 1)
      return CGSize(width: $0.size.width * scale, height: $0.size.height * scale)
    }
  }
}

/// Spotlight's field: a glass capsule, and below a hairline the results, when there is a query.
/// Spotlight's field above a fixed grid of every window or every match, scrolled to the selection.
struct WindowSearchView: View {
  static let fieldHeight: CGFloat = 46
  static let padding: CGFloat = 14
  static let spacing: CGFloat = 10
  static let cardWidth = WindowSearchCard.preview.width + 16
  static let cardHeight = WindowSearchCard.preview.height + 50
  static let cardRadius: CGFloat = 14
  static let cornerRadius: CGFloat = 24
  /// Two rows and the top of a third, so the grid shows that it scrolls.
  static let visibleRows = 2.3

  /// Fixed, so nothing moves while typing.
  static let size = CGSize(
    width: 2 * padding + CGFloat(WindowSearchModel.columns) * (cardWidth + spacing) - spacing,
    height: fieldHeight + 1 + padding + visibleRows * (cardHeight + spacing))

  let query: String
  let cards: [WindowSearchCard]
  let selection: Int
  let countdownStart: Date?
  let countdown: TimeInterval
  let scroll: WindowSearchScroll
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  private var cornerRadius: CGFloat { Self.cornerRadius }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      field
      Divider().opacity(0.6)
      results
    }
    .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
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
      Color.clear.glassEffect(.regular, in: shape)
    } else {
      shape.fill(.regularMaterial)
    }
  }

  private var field: some View {
    let completion = cards.indices.contains(selection)
      ? windowSearchCompletion(query: query, title: cards[selection].title, appName: cards[selection].appName) : ""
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
    .frame(height: Self.fieldHeight)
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
          LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.cardWidth), spacing: Self.spacing),
            count: WindowSearchModel.columns), alignment: .leading, spacing: Self.spacing) {
            ForEach(cards.indices, id: \.self) { index in
              card(cards[index], selected: index == selection).id(index)
            }
          }
          .padding(Self.padding)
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

  private func card(_ card: WindowSearchCard, selected: Bool) -> some View {
    VStack(spacing: 8) {
      Group {
        if let picture = card.picture, let size = card.pictureSize {
          WindowPictureView(contents: picture.contents)
            .frame(width: size.width, height: size.height)
            .overlay(alignment: .bottomLeading) { appIcon(card, size: 32).offset(x: -6, y: 6) }
        } else {
          appIcon(card, size: 64)
        }
      }
      .frame(width: WindowSearchCard.preview.width, height: WindowSearchCard.preview.height)
      Text(card.title)
        .font(.system(size: 13, weight: .medium))
        .lineLimit(1)
        .truncationMode(.tail)
    }
    .padding(8)
    .frame(width: Self.cardWidth, height: Self.cardHeight, alignment: .top)
    .background(selected ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: Self.cardRadius))
    .overlay {
      if selected, let countdownStart {
        WindowSearchCountdown(start: countdownStart, duration: countdown, radius: Self.cardRadius)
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
          .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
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
