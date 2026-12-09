import AppKit
import DefiConfig
import DefiModel
import SwiftUI
import DefiMacOS

@MainActor
struct WorkspaceSettingsView: View {
  let model: DefiSettingsModel
  let request: SettingsRevealRequest
  @State private var newName = ""
  @State private var isAddingWorkspace = false
  @State private var workspaceToDelete: String?
  @State private var temporaryToDelete: (id: String, label: String, isFirst: Bool, hasWindows: Bool)?
  private let runtime = DefiSettingsRuntimeStatus.shared

  var body: some View {
    Form {
      if runtime.workspaceMonitors.isEmpty {
        // Before the daemon reports its workspaces: the configured names alone.
        Section {
          if model.config.workspaces.names.isEmpty {
            Text("No named workspaces are configured.")
              .foregroundStyle(.secondary)
          }
          ForEach(model.config.workspaces.names, id: \.self) { name in
            let index = model.config.workspaces.names.firstIndex(of: name) ?? 0
            workspaceRow(name, index: index)
          }
          .settingsReorderable()
        } header: {
          workspacesHeader(SettingsOption.namedWorkspaces.title, addsWorkspace: true)
        }
        .settingsSearchTarget(.namedWorkspaces)
      } else {
        ForEach(Array(runtime.workspaceMonitors.enumerated()), id: \.element.id) { offset, monitor in
          Section {
            ForEach(monitor.workspaces) { workspace in
              liveRow(workspace, in: monitor)
            }
            .settingsReorderable()
            if let trailing = monitor.trailing {
              trailingRow(trailing, position: monitor.workspaces.count + 1)
            }
            if offset == runtime.workspaceMonitors.count - 1 {
              Text("Named workspaces stay, and their order sets their number shortcuts. Temporary ones end once empty and left, or when you delete them; their windows then join the workspace before. The last one is always empty: a window there makes it temporary and adds a new empty one.")
                .settingsNote()
            }
          } header: {
            workspacesHeader(runtime.workspaceMonitors.count > 1 ? "Workspaces on \(monitor.name)"
              : SettingsOption.namedWorkspaces.title, addsWorkspace: offset == 0)
          }
          .id(offset == 0 ? AnyHashable(SettingsSearchAnchor.option(.namedWorkspaces)) : AnyHashable(monitor.id))
        }
      }
      Section("Startup workspace", symbol: "power", color: .green) {
        Picker(
          SettingsOption.defaultWorkspace.title,
          selection: Binding(
            get: { model.config.workspaces.defaultName ?? "" },
            set: {
              model.set(
                table: "workspaces", key: "default", value: $0.isEmpty ? nil : tomlString($0))
            }
          )
        ) {
          Text("First declared workspace").tag("")
          ForEach(model.config.workspaces.names, id: \.self) { name in Text(name).tag(name) }
        }
        .settingsSearchTarget(.defaultWorkspace)
      }
      Section("Switching", symbol: "arrow.up.arrow.down", color: .orange) {
        settingsToggle(
          model, title: SettingsOption.workspaceNameOnSwitch.title, table: "workspaces",
          key: "show_name_on_switch", value: model.config.workspaces.showNameOnSwitch
        )
          .settingsSearchTarget(.workspaceNameOnSwitch)
      }
      if model.displays.isEmpty {
        Section("Displays", symbol: "display", color: .cyan) {
          Text("No display identity is available. Display affinity remains unchanged.")
            .foregroundStyle(.secondary)
        }
      }
    }
    .formStyle(.settingsCards)
    .modifier(SettingsRevealModifier(
      request: request,
      ready: SettingsSearchCatalog.contains(request.destination, config: model.config, shortcuts: [])
    ))
    // One container per page: the live list when the daemon reports it, else the configured names.
    .modifier(LiveOrConfiguredReorder(live: !runtime.workspaceMonitors.isEmpty,
      configured: model.reorderWorkspaces, liveMove: reorderLive))
    .alert("Add Workspace", isPresented: $isAddingWorkspace) {
      TextField("Workspace name", text: $newName, prompt: Text("e.g. design"))
      Button("Cancel", role: .cancel) {}
      Button("Add") { addWorkspace() }
        .keyboardShortcut(.defaultAction)
        .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    .confirmationDialog(
      "Delete \(temporaryToDelete?.label ?? "workspace")?",
      isPresented: Binding(
        get: { temporaryToDelete != nil },
        set: { if !$0 { temporaryToDelete = nil } }
      ),
      titleVisibility: .visible
    ) {
      Button("Delete Workspace", role: .destructive) {
        if let temporaryToDelete { runtime.commandHandler("remove-workspace \(temporaryToDelete.id)") }
        temporaryToDelete = nil
      }
      Button("Cancel", role: .cancel) { temporaryToDelete = nil }
    } message: {
      if let temporaryToDelete, temporaryToDelete.hasWindows {
        Text(temporaryToDelete.isFirst ? "Its windows move to the workspace after it." : "Its windows move to the workspace before it.")
      }
    }
    .confirmationDialog(
      "Delete workspace ‘\(workspaceToDelete ?? "")’?",
      isPresented: Binding(
        get: { workspaceToDelete != nil },
        set: { if !$0 { workspaceToDelete = nil } }
      ),
      titleVisibility: .visible
    ) {
      Button("Delete Workspace", role: .destructive) {
        if let workspaceToDelete { model.removeWorkspace(workspaceToDelete, clearingRuleAssignments: true) }
        workspaceToDelete = nil
      }
      Button("Cancel", role: .cancel) { workspaceToDelete = nil }
    } message: {
      if let workspaceToDelete {
        let references = model.rulesReferencingWorkspace(workspaceToDelete)
        if !references.isEmpty {
          Text("Workspace assignments will be removed from these rules. Their other actions will be kept: \(references.joined(separator: ", ")).")
        }
      }
    }
  }

  private func workspaceRow(_ name: String, index: Int) -> some View {
    HStack {
      if #available(macOS 27, *) {
        Image(systemName: "line.3.horizontal")
          .foregroundStyle(.tertiary)
          .help("Drag to reorder")
          .accessibilityHidden(true)
      }
      WorkspaceIconPicker(name: name, model: model)
      WorkspaceNameEditor(name: name, model: model)
        .frame(maxWidth: .infinity, alignment: .leading)
      displayControls(name)
      if #available(macOS 27, *) {
        EmptyView()
      } else {
        Button { model.moveWorkspace(from: index, to: max(index - 1, 0)) } label: {
          Image(systemName: "chevron.up")
        }
        .buttonStyle(.borderless)
        .disabled(index == 0)
        .help("Move workspace earlier")
        Button { model.moveWorkspace(from: index, to: min(index + 1, model.config.workspaces.names.count - 1)) } label: {
          Image(systemName: "chevron.down")
        }
        .buttonStyle(.borderless)
        .disabled(index == model.config.workspaces.names.count - 1)
        .help("Move workspace later")
      }
      Button(role: .destructive) { workspaceToDelete = name } label: {
        Image(systemName: "trash")
      }
      .buttonStyle(.borderless)
      .help("Delete named workspace")
    }
    .id(SettingsSearchAnchor.workspace(name))
    .accessibilityAction(named: Text("Move workspace earlier")) {
      model.moveWorkspace(from: index, to: max(index - 1, 0))
    }
    .accessibilityAction(named: Text("Move workspace later")) {
      model.moveWorkspace(from: index, to: min(index + 1, model.config.workspaces.names.count - 1))
    }
  }

  private func displayControls(_ name: String) -> some View {
    HStack {
      Picker(
        "Display",
        selection: Binding(
          get: { model.workspaceMonitorSelection(name) },
          set: { model.setWorkspaceMonitor(name, identifier: $0) }
        )
      ) {
        Text("Automatic").tag("")
        ForEach(model.displays) { display in Text(display.label).tag(display.id) }
        ForEach(1...max(8, model.displays.count), id: \.self) { position in
          Text("Display position \(position)").tag("legacy-position:\(position)")
        }
        if let offline = model.disconnectedMonitorOption(for: name) {
          Text(offline.label).tag(offline.id)
        }
        let legacy = model.workspaceMonitorSelection(name)
        if let position = model.workspaceMonitorPosition(name), position > max(8, model.displays.count) {
          Text("Display position \(position)").tag(legacy)
        }
      }
      .labelsHidden()
      if model.workspaceMonitorPosition(name) != nil {
        WorkspacePositionField(name: name, model: model)
      }
    }
  }

  private func workspacesHeader(_ title: String, addsWorkspace: Bool) -> some View {
    HStack {
      SettingsSectionTitle(title, symbol: "rectangle.stack", color: .indigo)
      Spacer()
      if addsWorkspace {
        Button {
          newName = ""
          isAddingWorkspace = true
        } label: {
          Image(systemName: "plus")
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Add named workspace")
        .help("Add named workspace")
      }
    }
  }

  /// Moves live workspaces; named ones carry their order into `names`, which sets their shortcuts.
  private func reorderLive(_ sources: [String], before destination: String?) {
    guard let order = runtime.reorderLiveWorkspaces(sources, before: destination) else { return }
    model.orderWorkspaceNames(like: order)
  }

  private func moveLive(_ workspace: SettingsWorkspaceItem, in monitor: SettingsWorkspaceMonitor, by offset: Int) {
    let ids = monitor.workspaces.map(\.id)
    guard let index = ids.firstIndex(of: workspace.id), ids.indices.contains(index + offset) else { return }
    let destination = offset < 0 ? ids[index + offset] : ids.indices.contains(index + offset + 1) ? ids[index + offset + 1] : nil
    reorderLive([workspace.id], before: destination)
  }

  /// The empty workspace at the end: shown so the list matches the desktop, but it neither moves nor goes.
  private func trailingRow(_ workspace: SettingsWorkspaceItem, position: Int) -> some View {
    HStack {
      if #available(macOS 27, *) {
        Image(systemName: "line.3.horizontal").hidden().accessibilityHidden(true)
      }
      Image(systemName: "plus.square.dashed")
        .foregroundStyle(.tertiary)
        .frame(width: 20, height: 20)
        .accessibilityHidden(true)
      Text("Workspace \(position)")
        .foregroundStyle(.tertiary)
      Text("Empty").font(.caption).foregroundStyle(.tertiary)
      if workspace.isActive {
        Text("Shown").font(.caption).foregroundStyle(.secondary)
      }
      Spacer()
      WorkspaceApplicationIcons(bundleIDs: workspace.applications)
    }
    .help("Defi keeps one empty workspace at the end of every display")
    .accessibilityElement(children: .combine)
  }

  /// A workspace as it is now: a named one with its settings, a temporary one by position and apps.
  private func liveRow(_ workspace: SettingsWorkspaceItem, in monitor: SettingsWorkspaceMonitor) -> some View {
    let index = monitor.workspaces.firstIndex(of: workspace) ?? 0
    let named = workspace.name.flatMap { model.config.workspaces.names.contains($0) ? $0 : nil }
    let label = named ?? "Workspace \(index + 1)"
    return HStack {
      if #available(macOS 27, *) {
        Image(systemName: "line.3.horizontal")
          .foregroundStyle(.tertiary)
          .help("Drag to reorder")
          .accessibilityHidden(true)
      }
      if let named {
        WorkspaceIconPicker(name: named, model: model)
        WorkspaceNameEditor(name: named, model: model)
      } else {
        Image(systemName: "square.dashed")
          .foregroundStyle(.secondary)
          .frame(width: 20, height: 20)
          .help("Temporary workspace")
          .accessibilityHidden(true)
        Text(label)
          .foregroundStyle(.secondary)
          .help("Temporary: it ends once empty and left")
      }
      if workspace.isActive {
        Text("Shown").font(.caption).foregroundStyle(.secondary)
      }
      Spacer()
      WorkspaceApplicationIcons(bundleIDs: workspace.applications)
      if let named { displayControls(named) }
      if #available(macOS 27, *) {
        EmptyView()
      } else {
        Button { moveLive(workspace, in: monitor, by: -1) } label: { Image(systemName: "chevron.up") }
          .buttonStyle(.borderless)
          .disabled(index == 0)
          .help("Move workspace earlier")
        Button { moveLive(workspace, in: monitor, by: 1) } label: { Image(systemName: "chevron.down") }
          .buttonStyle(.borderless)
          .disabled(index == monitor.workspaces.count - 1)
          .help("Move workspace later")
      }
      Button(role: .destructive) {
        if let named {
          workspaceToDelete = named
        } else {
          temporaryToDelete = (workspace.id, label, index == 0, !workspace.applications.isEmpty)
        }
      } label: {
        Image(systemName: "trash")
      }
      .buttonStyle(.borderless)
      .help(named == nil ? "Delete workspace" : "Delete named workspace")
    }
    .id(named.map { AnyHashable(SettingsSearchAnchor.workspace($0)) } ?? AnyHashable(workspace.id))
    .accessibilityAction(named: Text("Move workspace earlier")) { moveLive(workspace, in: monitor, by: -1) }
    .accessibilityAction(named: Text("Move workspace later")) { moveLive(workspace, in: monitor, by: 1) }
  }

  private func addWorkspace() {
    model.addWorkspace(newName)
    if model.config.workspaces.names.contains(
      newName.trimmingCharacters(in: .whitespacesAndNewlines))
    {
      newName = ""
    }
  }
}

private struct LiveOrConfiguredReorder: ViewModifier {
  let live: Bool
  let configured: ([String], String?) -> Void
  let liveMove: ([String], String?) -> Void

  @ViewBuilder
  func body(content: Content) -> some View {
    if live {
      content.modifier(SettingsReorderContainer(itemID: \SettingsWorkspaceItem.id, move: liveMove))
    } else {
      content.modifier(SettingsReorderContainer(itemID: \String.self, move: configured))
    }
  }
}

/// The apps on a workspace, so a temporary one is recognizable.
struct WorkspaceApplicationIcons: View {
  let bundleIDs: [String]

  var body: some View {
    let apps = bundleIDs.compactMap { id in
      NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { (id, $0) }
    }
    HStack(spacing: 2) {
      ForEach(apps.prefix(5), id: \.0) { _, url in
        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
          .resizable()
          .frame(width: 18, height: 18)
          .help(FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
      }
      if apps.count > 5 {
        Text("+\(apps.count - 5)").font(.caption).foregroundStyle(.secondary)
      }
    }
    .accessibilityElement()
    .accessibilityLabel(apps.isEmpty ? "No windows" : apps.map {
      FileManager.default.displayName(atPath: $0.1.path).replacingOccurrences(of: ".app", with: "")
    }.joined(separator: ", "))
  }
}

@MainActor
struct WorkspaceIconPicker: View {
  let name: String
  let model: DefiSettingsModel
  @State private var isPresented = false
  @State private var customSymbol = ""
  private let symbols = [
    "square.grid.2x2", "house", "desktopcomputer", "laptopcomputer", "terminal", "curlybraces",
    "globe", "safari", "hammer", "wrench.and.screwdriver", "folder", "doc", "book", "pencil",
    "paintbrush", "photo", "camera", "film", "music.note", "headphones", "gamecontroller",
    "message", "envelope", "calendar", "checklist", "chart.bar", "briefcase", "cup.and.saucer",
    "star", "heart", "bolt", "moon",
  ]

  var body: some View {
    Button {
      customSymbol = model.config.workspaces.icons[name] ?? ""
      isPresented = true
    } label: {
      Image(systemName: model.config.workspaces.icons[name].flatMap {
        NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil ? nil : $0
      } ?? "square.grid.2x2")
      .frame(width: 20, height: 20)
    }
    .buttonStyle(.borderless)
    .accessibilityLabel("Choose icon for \(name)")
    .popover(isPresented: $isPresented) {
      VStack(alignment: .leading, spacing: 16) {
        Text("Workspace icon").font(.headline)
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(32)), count: 8), spacing: 8) {
          ForEach(symbols, id: \.self) { symbol in
            Button {
              model.setWorkspaceIcon(name, symbol: symbol)
              isPresented = false
            } label: {
              Image(systemName: symbol).frame(width: 28, height: 28)
            }
            .buttonStyle(.borderless)
            .help(symbol)
            .accessibilityLabel(symbol)
          }
        }
        TextField("SF Symbol name", text: $customSymbol, prompt: Text("e.g. airplane"))
          .textFieldStyle(.roundedBorder)
          .onSubmit(saveCustomSymbol)
        HStack {
          Button("No custom icon") {
            model.setWorkspaceIcon(name, symbol: nil)
            isPresented = false
          }
          Spacer()
          Button("Use Symbol", action: saveCustomSymbol)
            .disabled(NSImage(systemSymbolName: customSymbol, accessibilityDescription: nil) == nil)
        }
      }
      .padding()
    }
  }

  private func saveCustomSymbol() {
    guard NSImage(systemSymbolName: customSymbol, accessibilityDescription: nil) != nil else { return }
    model.setWorkspaceIcon(name, symbol: customSymbol)
    isPresented = false
  }
}

@MainActor
struct WorkspaceNameEditor: View {
  let name: String
  let model: DefiSettingsModel
  @State private var isEditing = false
  @State private var draft: String
  @FocusState private var focused: Bool

  init(name: String, model: DefiSettingsModel) {
    self.name = name
    self.model = model
    _draft = State(initialValue: name)
  }

  var body: some View {
    HStack {
      if isEditing {
        TextField("Workspace name", text: $draft)
          .labelsHidden()
          .textFieldStyle(.roundedBorder)
          .focused($focused)
          .task {
            await Task.yield()
            focused = true
          }
          .onSubmit(commit)
          .onExitCommand { draft = name; isEditing = false }
      } else {
        Text(name)
          .onTapGesture(count: 2) { draft = name; isEditing = true }
          .accessibilityAction(named: Text("Rename workspace")) {
            draft = name
            isEditing = true
          }
          .contextMenu {
            Button("Rename…") { draft = name; isEditing = true }
          }
          .help("Double-click to rename")
      }
    }
    .onChange(of: name) { _, value in draft = value }
  }

  private func commit() {
    model.dismissMessage()
    model.renameWorkspace(name, to: draft)
    if model.message == nil { isEditing = false }
  }
}

@MainActor
struct WorkspacePositionField: View {
  let name: String
  let model: DefiSettingsModel
  @State private var draft: String
  @FocusState private var focused: Bool

  init(name: String, model: DefiSettingsModel) {
    self.name = name
    self.model = model
    _draft = State(initialValue: model.workspaceMonitorPosition(name).map { String($0) } ?? "")
  }

  var body: some View {
    LabeledContent("Display number") {
      TextField("Display number", text: $draft)
        .labelsHidden()
        .textFieldStyle(.roundedBorder)
        .frame(width: 56)
        .focused($focused)
        .onSubmit(commit)
    }
    .help("One-based display position; this can change when displays are rearranged.")
    .onChange(of: model.config.workspaces.monitors[name]) { _, position in
      guard !focused else { return }
      draft = position.map { String($0) } ?? ""
    }
  }

  private func commit() {
    guard let value = Int(draft.trimmingCharacters(in: .whitespacesAndNewlines)), value > 0 else {
      model.presentMessage("Display position must be a positive whole number.")
      draft = model.workspaceMonitorPosition(name).map { String($0) } ?? ""
      return
    }
    model.setWorkspaceMonitorPosition(name, position: value)
    focused = false
  }
}
