import AppKit
import DefiModel
import DefiMacOS
import DefiIPC
import DefiRuntime
import DefiUI
import Foundation

extension Daemon {
  func toggleWindowSearch() -> CommandResponse {
    if windowSearchOpen {
      closeWindowSearch()
      return .success()
    }
    guard !overviewState.isOpen else {
      return .failure("window search is unavailable while the Overview is open; type there instead")
    }
    let entries = windowSearchEntries()
    guard !entries.isEmpty else { return .failure("no managed window to search") }
    windowSearchOpen = true
    windowSearchGeneration &+= 1
    hotKeys?.setWindowSearchOpen(true)
    let (generation, monitorID, previews) =
      (windowSearchGeneration, activeMonitorID ?? state.monitors.first?.id, config.overview.windowPreviews)
    let (settings, borderColor) =
      (config.windowSearch, WindowBorderStyle(config: config.decorations.borders).activeColor)
    DispatchQueue.main.async { [self] in
      let controller = windowSearchController ?? makeWindowSearchController()
      windowSearchController = controller
      controller.open(entries, on: monitorID, previews: previews, generation: generation,
        settings: settings, borderColor: borderColor)
    }
    return .success()
  }

  func closeWindowSearch() {
    guard windowSearchOpen else { return }
    windowSearchOpen = false
    hotKeys?.setWindowSearchOpen(false)
    DispatchQueue.main.async { [self] in windowSearchController?.close() }
  }

  /// Windows that open or close meanwhile join or leave the results.
  func refreshWindowSearchIfOpen() {
    guard windowSearchOpen else { return }
    let (entries, generation) = (windowSearchEntries(), windowSearchGeneration)
    DispatchQueue.main.async { [self] in windowSearchController?.update(entries, generation: generation) }
  }

  /// The search closed itself; a window focuses as `focus-window-id` does, an app opens as the Dock opens it.
  func windowSearchEnded(generation: UInt64, choice: WindowSearchChoice?) {
    guard windowSearchOpen, generation == windowSearchGeneration else { return }
    closeWindowSearch()
    switch choice {
    case .window(let windowID): _ = handle("focus-window-id \(windowID.rawValue)")
    case .app(let url):
      DispatchQueue.main.async {
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
      }
    case nil: break
    }
  }

  /// Every managed window, most recently focused first, as recent windows lists them.
  private func windowSearchEntries() -> [WindowSearchEntry] {
    state.recentWindowCandidates.compactMap { id in
      state.windows[id].map {
        WindowSearchEntry(id: id, title: $0.title, appID: $0.appID, processID: $0.processID)
      }
    }
  }

  @MainActor private func makeWindowSearchController() -> WindowSearchController {
    let controller = WindowSearchController()
    controller.ended = { [weak self] generation, choice in
      NavigationActor.enqueue { self?.windowSearchEnded(generation: generation, choice: choice) }
    }
    return controller
  }
}
