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

  @Test
  func `Every window shows until typing narrows them, and only a query counts down`() {
    var search = model()
    #expect(search.shown == ids && search.selectedWindowID == ids[0])
    #expect(!search.countsDown, "Browsing every window waits for Return")
    #expect(search.apply(.text(" ")) == .unchanged, "A leading space separates nothing")
    #expect(search.apply(.text("doc")) == .changed)
    #expect(search.shown == ids && search.countsDown)
    #expect(search.apply(.text(" 5")) == .changed)
    #expect(search.shown == [ids[4]] && search.selectedWindowID == ids[4])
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
    #expect(search.apply(.confirm) == .choose(ids[0]))
    _ = search.apply(.right)
    _ = search.apply(.text("d"))
    #expect(search.selectedWindowID == ids[0])
    #expect(search.apply(.cancel) == .close)
  }

  @Test
  func `A closed window leaves the results and the selection stays on its window`() {
    var search = model()
    _ = search.apply(.text("doc"))
    _ = search.apply(.right)
    search.replaceCandidates(search.candidates.filter { $0.windowID != ids[0] })
    #expect(search.selectedWindowID == ids[1])
    #expect(search.shown == Array(ids[1...]))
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
