import AppKit
import DefiCore
import DefiModel
import Testing

@testable import DefiMacOS
@testable import DefiUI

struct WindowSearchTests {
  private let ids = (1...6).map { WindowID(rawValue: UInt64($0)) }

  private func model() -> WindowSearchModel {
    WindowSearchModel(candidates: ids.map {
      WindowSearchCandidate(windowID: $0, title: "Doc \($0.rawValue)", appName: "Editor", appID: "app")
    })
  }

  private func windows(_ range: ClosedRange<Int>) -> [WindowSearchItem] {
    range.map { .window(ids[$0 - 1]) }
  }

  @Test
  func `Every window shows until typing narrows them, and only a query counts down`() {
    var search = model()
    #expect(search.shown == windows(1...6) && search.selectedWindowID == ids[0])
    #expect(!search.countsDown, "Browsing every window waits for Return")
    #expect(search.apply(.text(" ")) == .unchanged, "A leading space separates nothing")
    #expect(search.apply(.text("doc")) == .changed)
    #expect(search.shown == windows(1...6) && search.countsDown)
    #expect(search.apply(.text(" 5")) == .changed)
    #expect(search.shown == windows(5...5) && search.selectedWindowID == ids[4])
    #expect(search.apply(.text("9")) == .changed)
    #expect(search.shown.isEmpty && !search.countsDown)
    #expect(search.apply(.deleteWord) == .changed)
    #expect(search.query == "doc ")
  }

  @Test
  func `Arrows walk the grid, Return chooses, and a new query starts on its best match`() {
    var search = model()
    // Four columns: windows 1 to 4, then 5 and 6.
    #expect(search.apply(.up) == .unchanged)
    _ = search.apply(.right)
    _ = search.apply(.right)
    _ = search.apply(.right)
    #expect(search.apply(.down) == .changed)
    #expect(search.selectedWindowID == ids[5], "Down from above a short row lands on its last card")
    #expect(search.apply(.down) == .unchanged)
    _ = search.apply(.up)
    #expect(search.selectedWindowID == ids[1])
    _ = search.apply(.left)
    _ = search.apply(.left)
    #expect(search.selectedWindowID == ids[5], "Left from the first wraps to the last")
    _ = search.apply(.right)
    #expect(search.apply(.confirm) == .choose(.window(ids[0])))
    _ = search.apply(.right)
    _ = search.apply(.text("d"))
    #expect(search.selectedWindowID == ids[0])
    #expect(search.apply(.cancel) == .close)
  }

  @Test
  func `Matching apps follow the windows on rows of their own, and lead when no window matches`() {
    let apps = ["Safari", "Notes", "Terminal"].map {
      WindowSearchApp(bundleID: "com.apple.\($0)", name: $0, url: URL(filePath: "/Applications/\($0).app"))
    }
    var search = WindowSearchModel(candidates: ids.prefix(5).map {
      WindowSearchCandidate(windowID: $0, title: "Notes \($0.rawValue)", appName: "Editor", appID: "app")
    }, apps: apps)
    #expect(search.shown.count == 5, "Apps wait for typing")
    _ = search.apply(.text("notes"))
    #expect(search.shown == windows(1...5) + [.app(bundleID: "com.apple.Notes")])
    #expect(search.windowCount == 5)
    // Five windows fill a row and start another; the app opens a third.
    #expect(search.position(of: 4) == (1, 0) && search.position(of: 5) == (2, 0))
    _ = search.apply(.right)
    _ = search.apply(.right)
    _ = search.apply(.right)
    _ = search.apply(.down)
    _ = search.apply(.down)
    #expect(search.selectedItem == .app(bundleID: "com.apple.Notes"), "Down lands on the shorter row's last card")
    #expect(!search.countsDown, "An app never opens by itself")
    #expect(search.apply(.confirm) == .choose(.app(bundleID: "com.apple.Notes")))
    _ = search.apply(.up)
    #expect(search.selectedWindowID == ids[4])
    _ = search.apply(.deleteWord)
    _ = search.apply(.text("term"))
    #expect(search.shown == [.app(bundleID: "com.apple.Terminal")] && search.windowCount == 0)
    #expect(search.selection == 0)
  }

  @Test @MainActor
  func `A click finds an app card below the heading`() {
    let gridTop = WindowSearchView.fieldHeight + 1 + WindowSearchView.padding
    let left = WindowSearchView.padding + 5
    let appsTop = gridTop + windowSearchAppsTop(windowCount: 5)
    #expect(windowSearchCardIndex(at: CGPoint(x: left, y: appsTop + 5), count: 6, windowCount: 5) == 5)
    #expect(windowSearchCardIndex(at: CGPoint(x: left, y: appsTop - 8), count: 6, windowCount: 5) == nil,
      "the heading")
    #expect(windowSearchCardIndex(at: CGPoint(x: left + 300, y: appsTop + 5), count: 6, windowCount: 5) == nil)
    let onlyApps = gridTop + windowSearchAppsTop(windowCount: 0)
    #expect(windowSearchCardIndex(at: CGPoint(x: left, y: onlyApps + 5), count: 2, windowCount: 0) == 0)
  }

  @Test
  func `App folders give each bundle once, one folder level down`() throws {
    let root = URL(filePath: NSTemporaryDirectory()).appending(path: "defi-apps-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    func app(_ path: String, _ bundleID: String) throws {
      let contents = root.appending(path: "\(path)/Contents")
      try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
      try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": bundleID, "CFBundlePackageType": "APPL"],
        format: .xml, options: 0).write(to: contents.appending(path: "Info.plist"))
    }
    try app("first/Safari.app", "com.apple.Safari")
    try app("first/Utilities/Terminal.app", "com.apple.Terminal")
    try app("first/Deep/Folder/Hidden.app", "com.example.hidden")
    try app("second/Safari.app", "com.apple.Safari")
    let apps = scanApplications(in: [root.appending(path: "first"), root.appending(path: "second")])
    #expect(apps.map(\.bundleID) == ["com.apple.Safari", "com.apple.Terminal"])
    #expect(apps.first?.url.path.contains("/first/") == true, "the first folder wins")
    #expect(apps.first?.name == "Safari")
  }

  @Test
  func `A closed window leaves the results and the selection stays on its window`() {
    var search = model()
    _ = search.apply(.text("doc"))
    _ = search.apply(.right)
    search.replaceCandidates(search.candidates.filter { $0.windowID != ids[0] })
    #expect(search.selectedWindowID == ids[1])
    #expect(search.shown == windows(2...6))
  }

  @Test(arguments: [
    ("saf", "GitHub", "Safari", "ari — GitHub"),
    ("GIT", "GitHub", "Safari", "Hub — Safari"),
    ("hub", "GitHub", "Safari", " — GitHub"),
    ("term", "", "Terminal", "inal"),
    ("cafe", "Café", "Café", ""),
    ("", "GitHub", "Safari", ""),
  ])
  func `The field writes on the selected window's name as Spotlight does`(
    query: String, title: String, appName: String, completion: String
  ) {
    #expect(windowSearchCompletion(query: query, title: title, appName: appName) == completion)
  }

  @Test @MainActor
  func `A click hits the card under it in the scrolled grid, never a gap or the field`() {
    let top = WindowSearchView.fieldHeight + 1 + WindowSearchView.padding + 10
    let left = WindowSearchView.padding + 5
    let (column, row) = (WindowSearchView.cardWidth + WindowSearchView.spacing,
      WindowSearchView.cardHeight + WindowSearchView.spacing)
    func hit(_ x: CGFloat, _ y: CGFloat, count: Int = 10, scrolled: CGFloat = 0) -> Int? {
      windowSearchCardIndex(at: CGPoint(x: x, y: y), count: count, scrollOffset: scrolled)
    }
    #expect(hit(left, top) == 0)
    #expect(hit(left + column * 2, top) == 2)
    #expect(hit(left + column * 3, top + row) == 7)
    #expect(hit(left + column - 9, top) == nil, "the gap between columns")
    #expect(hit(left + column, top + row, count: 5) == nil, "past the last card")
    #expect(hit(left, top, scrolled: row) == 4, "scrolled by a row, the second row sits on top")
    #expect(hit(left, 10) == nil, "the field")
  }
}
