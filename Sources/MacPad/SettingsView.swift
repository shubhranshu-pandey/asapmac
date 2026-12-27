import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// The settings window: General, Gestures, Snippets, Widgets.
struct SettingsView: View {
    @Bindable var store = Store.shared
    let controller: Controller
    var usage: UsageSwitch?
    @AppStorage("settings.tab") private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            GeneralTab(store: store, usage: usage).tabItem { Text("General") }.tag(0)
            GesturesTab(store: store, controller: controller).tabItem { Text("Gestures") }.tag(2)
            SnippetsTab(store: store).tabItem { Text("Snippets") }.tag(3)
            WidgetsTab(controller: controller).tabItem { Text("Widgets") }.tag(5)
            ServerSettings(onChange: { controller.serverSettingsChanged() }).tabItem { Text("Servers") }.tag(6)
        }
        .frame(width: 560, height: 640)
        .padding()
        .onAppear { if tab == 1 || tab == 4 { tab = 0 } }   // tabs that are gone
    }
}

/// The "share usage" setting, handed in so this file needs no package. nil when there is nowhere to send to.
struct UsageSwitch {
    let isOn: () -> Bool   // read each time: the window is kept, so a copy would go stale
    let note: String
    let set: (Bool) -> Void
}

struct GeneralTab: View {
    @Bindable var store: Store
    let usage: UsageSwitch?
    @AppStorage("padTheme") private var theme = PadTheme.classic
    @AppStorage("mascot") private var mascot = Mascot.cat
    @State private var login = false
    @State private var sharing = false

    var body: some View {
        Form {
            Section {
                HoldKeyRow(key: $store.config.holdKey)
            } header: {
                Text("Activation")
            } footer: {
                note("Hold to show the pad. Double-tap to lock it on, double-tap again to release. A locked pad can be clicked and dragged with the pointer.")
            }
            Section("Appearance") {
                Picker("Theme", selection: $theme) {
                    ForEach(PadTheme.allCases, id: \.self) { option in
                        Text(option.rawValue.capitalized).tag(option)
                    }
                }
                Picker("Mascot", selection: $mascot) { ForEach(Mascot.allCases, id: \.self) { Text($0.title) } }
                Picker("Placement", selection: $store.config.placement) { ForEach(Config.Placement.allCases, id: \.self) { Text($0.rawValue.capitalized) } }.pickerStyle(.segmented)
                percentSlider("Size", $store.config.scale, 0.6...1.6)
                percentSlider("Opacity", $store.config.opacity, 0.2...1)
            }
            Section("System") {
                Toggle("Launch at login", isOn: Binding(get: { login }, set: setLogin))
            }
            if let usage {
                Section {
                    Toggle("Share anonymous usage", isOn: Binding(get: { sharing }, set: { sharing = $0; usage.set($0) }))
                } header: {
                    Text("Privacy")
                } footer: {
                    note(usage.note)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { login = SMAppService.mainApp.status == .enabled; sharing = usage?.isOn() ?? false }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func percentSlider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        LabeledContent(title) {
            Slider(value: value, in: range).labelsHidden().frame(width: 200).accessibilityLabel(title)
            Text("\(Int((value.wrappedValue * 100).rounded()))%").monospacedDigit().frame(width: 44, alignment: .trailing)
        }
    }

    private func setLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { NSLog("MacPad: launch at login failed: \(error)") }
        login = SMAppService.mainApp.status == .enabled
    }
}

/// The + and − under a list, with room for the list's other controls after them.
struct ListBar<Extra: View>: View {
    var canAdd = true
    var canRemove: Bool
    let add: () -> Void
    let remove: () -> Void
    @ViewBuilder var extra: Extra

    var body: some View {
        HStack(spacing: 8) {
            ControlGroup {
                Button(action: add) { Image(systemName: "plus").frame(width: 14, height: 14) }
                    .disabled(!canAdd).accessibilityLabel("Add")
                Button(action: remove) { Image(systemName: "minus").frame(width: 14, height: 14) }
                    .disabled(!canRemove).accessibilityLabel("Remove")
            }
            .fixedSize()
            extra
        }
    }
}

/// Shows the hold keys; "Change" takes whatever modifiers are pressed together, saved when they are let go.
struct HoldKeyRow: View {
    @Binding var key: HoldCombo
    @State private var monitor: Any?
    @State private var pressed: [HoldKey] = []   // the most held at once so far
    @State private var hint = HoldKeyRow.prompt
    private static let prompt = "Press 1 to 3 of ⌘, ⌥, ⌃, ⇧ and fn together, then let go. Esc cancels."

    var body: some View {
        LabeledContent("Hold keys") {
            Text(monitor == nil ? key.title : pressed.isEmpty ? "Waiting…" : HoldCombo(keys: pressed).title)
                .font(.body.weight(.semibold)).padding(.horizontal, 10).padding(.vertical, 3)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            Button(monitor == nil ? "Change…" : "Cancel") { monitor == nil ? record() : stop() }
            if key != .standard { Button("Reset") { key = .standard; stop() }.help("Back to Right ⌘") }
        }
        .onDisappear { stop() }
        if monitor != nil { Text(hint).font(.caption).foregroundStyle(.secondary) }
    }

    private func record() {
        pressed = []
        hint = Self.prompt
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { event in
            if event.type == .keyDown {
                if event.keyCode == 53 { stop() } else { hint = "Only ⌘, ⌥, ⌃, ⇧ and fn can be held. Esc cancels." }
                return nil
            }
            let down = HoldKey.down(in: event.cgEvent?.flags ?? [])
            if !down.isEmpty {
                if down.count > pressed.count { pressed = down }
            } else if pressed.count > HoldCombo.limit {
                hint = "Three keys at most. Try again."
                pressed = []
            } else if !pressed.isEmpty {
                key = HoldCombo(keys: pressed)
                stop()
            }
            return event
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

/// Plain actions first, then Applications and Folders as submenus.
struct ActionPicker: View {
    @Binding var action: ActionSpec

    private var choices: [ActionSpec] {
        let all = ActionSpec.palette()
        // The current action stays listed even if its app is not running, so it keeps its tick.
        return all + (all.contains(action) ? [] : [action])
    }

    var body: some View {
        let choices = choices
        Menu {
            ForEach(choices.filter { if case .openApp = $0 { false } else if case .openFolder = $0 { false } else { true } }, id: \.self) { item($0) }
            Divider()
            Menu("Applications") {
                ForEach(choices.filter { if case .openApp = $0 { true } else { false } }.sorted { $0.title < $1.title }, id: \.self) { item($0) }
                Divider()
                Button("Choose app…") {
                    if let url = choosePath(folder: false), let id = Bundle(url: url)?.bundleIdentifier { action = .openApp(id) }
                }
            }
            Menu("Folders") {
                ForEach(choices.filter { if case .openFolder = $0 { true } else { false } }, id: \.self) { item($0) }
                Divider()
                Button("Choose folder…") {
                    if let url = choosePath(folder: true) { action = .openFolder(url.path(percentEncoded: false)) }
                }
            }
        } label: {
            Label(action.title, systemImage: action.symbol)
        }
        .fixedSize()
    }

    private func item(_ a: ActionSpec) -> some View {
        Toggle(isOn: Binding(get: { a == action }, set: { _ in action = a })) { Label(a.title, systemImage: a.symbol) }
    }
}

/// The system open panel, for one folder or one app. nil if cancelled.
private func choosePath(folder: Bool) -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = folder
    panel.canChooseFiles = !folder
    if !folder {
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
    }
    panel.prompt = "Choose"
    return panel.runModal() == .OK ? panel.url : nil
}

struct GesturesTab: View {
    @Bindable var store: Store
    let controller: Controller
    @State private var name = ""
    @State private var action: ActionSpec = .undo
    @State private var selected: Gesture.ID?

    private func removeSelected() {
        store.config.gestures.removeAll { $0.id == selected }
        selected = nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Shapes drawn in the middle of the pad, and what each one does.").font(.caption).foregroundStyle(.secondary)
            List(selection: $selected) {
                ForEach($store.config.gestures) { $g in
                    HStack {
                        ShapeThumbnail(points: g.samples.first ?? [])
                        Text(g.name)
                        Spacer()
                        ActionPicker(action: $g.action)
                    }
                    .padding(.vertical, 2)
                }
            }
            .onDeleteCommand { removeSelected() }
            .card()
            if let samples = controller.state.recording {
                if samples.count < 3 {
                    HStack {
                        Text("Hold the key and draw your shape in the middle of the pad. \(samples.count)/3 done.").font(.callout)
                        Spacer()
                        Button("Cancel") { stopTeaching() }
                    }
                } else {
                    HStack {
                        TextField("Name", text: $name).textFieldStyle(.roundedBorder).frame(width: 160)
                        ActionPicker(action: $action)
                        Spacer()
                        Button("Cancel") { stopTeaching() }
                        Button("Save") {
                            store.config.gestures.append(Gesture(name: name.isEmpty ? "Shape" : name, action: action, samples: samples))
                            stopTeaching()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            } else {
                ListBar(canRemove: store.config.gestures.contains { $0.id == selected },
                        add: { controller.state.recording = []; controller.state.message = "Draw it 1/3" },
                        remove: removeSelected) {}
            }
        }
    }

    private func stopTeaching() {
        controller.state.recording = nil
        controller.state.message = nil
        name = ""
    }
}

struct SnippetsTab: View {
    @Bindable var store: Store
    @State private var selected: Snippet.ID?
    @State private var editing: Snippet?     // the one in the sheet, saved or new

    private func removeSelected() {
        store.config.snippets.removeAll { $0.id == selected }
        selected = nil
    }

    private func edit(_ id: Snippet.ID?) { editing = store.config.snippets.first { $0.id == id } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Text MacPad types for you. Give a shape the snippet under Gestures.").font(.caption).foregroundStyle(.secondary)
            List(selection: $selected) {
                ForEach(store.config.snippets) { s in
                    VStack(alignment: .leading) {
                        Text(s.title).font(.headline)
                        Text(s.text).lineLimit(1).foregroundStyle(.secondary)
                    }
                }
            }
            .contextMenu(forSelectionType: Snippet.ID.self) { ids in
                if let id = ids.first { Button("Edit…") { edit(id) } }
            } primaryAction: { edit($0.first) }
            .onDeleteCommand { removeSelected() }
            .card()
            .overlay { if store.config.snippets.isEmpty { Text("No snippets yet").foregroundStyle(.secondary) } }
            ListBar(canRemove: store.config.snippets.contains { $0.id == selected },
                    add: { editing = Snippet(title: "", text: "") },
                    remove: removeSelected) {
                Button("Edit…") { edit(selected) }.disabled(!store.config.snippets.contains { $0.id == selected })
            }
        }
        .sheet(item: $editing) { snippet in
            SnippetSheet(snippet: snippet) { new in
                if let i = store.config.snippets.firstIndex(where: { $0.id == new.id }) { store.config.snippets[i] = new }
                else { store.config.snippets.append(new) }
            }
        }
    }
}

struct SnippetSheet: View {
    @State var snippet: Snippet
    let save: (Snippet) -> Void
    @Environment(\.dismiss) private var dismiss

    private var complete: Bool { [snippet.title, snippet.text].allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Name")
            TextField("Name", text: $snippet.title)
            Text("Text to type")
            TextField("Text to type", text: $snippet.text, axis: .vertical).lineLimit(4...8)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save(snippet); dismiss() }.keyboardShortcut(.defaultAction).disabled(!complete)
            }
            .padding(.top, 8)
        }
        .textFieldStyle(.roundedBorder)
        .labelsHidden()
        .padding(20)
        .frame(width: 380)
    }
}

extension View {
    /// The rounded, outlined box every list in Settings sits in.
    func card() -> some View {
        listStyle(.inset)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator))
    }
}

/// A taught shape drawn small. Points have y up, like the trackpad.
struct ShapeThumbnail: View {
    let points: [CGPoint]

    var body: some View {
        Canvas { context, size in
            let xs = points.map(\.x), ys = points.map(\.y)
            guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { return }
            let span = max(x1 - x0, y1 - y0, 0.001), side = min(size.width, size.height) - 6
            var path = Path()
            path.addLines(points.map { CGPoint(x: size.width / 2 + ($0.x - (x0 + x1) / 2) / span * side,
                                               y: size.height / 2 - ($0.y - (y0 + y1) / 2) / span * side) })
            context.stroke(path, with: .color(.accentColor), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 28, height: 28)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityHidden(true)
    }
}
