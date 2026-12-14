import AppKit

/// The apps the window search can open, read from the app folders. The Spotlight index
/// misses third-party apps on some macOS 26 installs; the folders never do.
@MainActor
public final class ApplicationCatalog {
  public static let shared = ApplicationCatalog()

  /// As of the latest scan; empty until the first one ends.
  public private(set) var apps: [WindowSearchApp] = []
  private var scanning: Task<Void, Never>?
  private var waiting: [([WindowSearchApp]) -> Void] = []
  private let folders: [URL]

  public init(folders: [URL] = ApplicationCatalog.standardFolders) {
    self.folders = folders
  }

  public nonisolated static var standardFolders: [URL] {
    let fileManager = FileManager.default
    return [URL(filePath: "/Applications"), fileManager.homeDirectoryForCurrentUser.appending(path: "Applications"),
      URL(filePath: "/System/Applications"), URL(filePath: "/System/Library/CoreServices/Finder.app")]
  }

  /// Scans again off the main thread and calls back with the apps once it ends.
  public func refresh(_ completion: @escaping ([WindowSearchApp]) -> Void = { _ in }) {
    waiting.append(completion)
    guard scanning == nil else { return }
    let folders = folders
    scanning = Task { [weak self] in
      let apps = await Task.detached(priority: .utility) { scanApplications(in: folders) }.value
      guard let self else { return }
      self.apps = apps
      self.scanning = nil
      let waiting = self.waiting
      self.waiting = []
      for completion in waiting { completion(apps) }
    }
  }
}

/// The app bundles in `folders` and their subfolders one level down, such as Utilities, in that
/// order, each bundle ID once. A folder that is itself an app counts as one.
func scanApplications(in folders: [URL], fileManager: FileManager = .default) -> [WindowSearchApp] {
  var seen = Set<String>()
  var apps: [WindowSearchApp] = []
  func add(_ url: URL) {
    guard let bundleID = Bundle(url: url)?.bundleIdentifier, seen.insert(bundleID).inserted else { return }
    var name = fileManager.displayName(atPath: url.path)
    if name.hasSuffix(".app") { name.removeLast(4) }
    apps.append(WindowSearchApp(bundleID: bundleID, name: name, url: url))
  }
  func contents(_ url: URL) -> [URL] {
    ((try? fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey],
      options: [.skipsHiddenFiles])) ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
  }
  for folder in folders {
    if folder.pathExtension == "app" {
      add(folder)
      continue
    }
    for entry in contents(folder) {
      if entry.pathExtension == "app" {
        add(entry)
      } else if (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
        for nested in contents(entry) where nested.pathExtension == "app" { add(nested) }
      }
    }
  }
  return apps
}
