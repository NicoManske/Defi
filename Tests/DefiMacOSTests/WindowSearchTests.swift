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
  func `Typing shows the best four, counts the rest, and selects the first`() {
    var search = model()
    #expect(search.shown.isEmpty && search.selectedWindowID == nil)
    #expect(search.apply(.text(" ")) == .unchanged, "A leading space separates nothing")
    #expect(search.apply(.confirm) == .unchanged, "Nothing to choose before typing")
    #expect(search.apply(.text("doc")) == .changed)
    #expect(search.shown == Array(ids.prefix(4)))
    #expect(search.hiddenCount == 2)
    #expect(search.selectedWindowID == ids[0])
    #expect(search.apply(.text(" 5")) == .changed)
    #expect(search.shown == [ids[4]] && search.hiddenCount == 0)
    #expect(search.apply(.deleteWord) == .changed)
    #expect(search.query == "doc ")
  }

  @Test
  func `Arrows move the selection among the shown cards, wrapping, and Return chooses it`() {
    var search = model()
    _ = search.apply(.text("doc"))
    _ = search.apply(.right)
    _ = search.apply(.right)
    #expect(search.selectedWindowID == ids[2])
    _ = search.apply(.left)
    _ = search.apply(.left)
    _ = search.apply(.left)
    #expect(search.selectedWindowID == ids[3], "Left from the first wraps to the last shown")
    #expect(search.apply(.confirm) == .choose(ids[3]))
    // A new query starts again on its best match.
    _ = search.apply(.deleteBackward)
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
    #expect(search.shown == Array(ids[1...4]) && search.hiddenCount == 1)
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
  func `A click hits the card under it, never the gaps or the plus tile`() {
    let top = WindowSearchView.padding + WindowSearchView.fieldHeight + WindowSearchView.spacing + 10
    let stride = WindowSearchView.cardWidth + WindowSearchView.spacing
    #expect(windowSearchCardIndex(at: CGPoint(x: WindowSearchView.padding + 5, y: top), count: 4) == 0)
    #expect(windowSearchCardIndex(at: CGPoint(x: WindowSearchView.padding + stride * 2 + 5, y: top), count: 4) == 2)
    #expect(windowSearchCardIndex(at: CGPoint(x: WindowSearchView.padding + stride - 4, y: top), count: 4) == nil)
    #expect(windowSearchCardIndex(at: CGPoint(x: WindowSearchView.padding + stride * 4 + 5, y: top), count: 4) == nil)
    #expect(windowSearchCardIndex(at: CGPoint(x: WindowSearchView.padding + stride + 5, y: top), count: 1) == nil)
    #expect(windowSearchCardIndex(at: CGPoint(x: WindowSearchView.padding + 5, y: 10), count: 4) == nil, "the field")
  }
}
