import SwiftUI

@Observable final class PadState {
    var zones: [Zone] = []
    var finger: CGPoint?
    var activeZone: Int?
    var clicked: ActionSpec?              // its tile answers for a moment
    var levels: [Dial: Double] = [:]
    var stroke: [CGPoint] = []
    var message: String?
    var locked = false
    var page = 0
    var pages = 1
    /// While teaching a gesture: strokes drawn so far, nil otherwise.
    var recording: [[CGPoint]]?
    var scale = 1.0
    var timerMenu = false
    var timerChoice: TimerChoice?     // under the finger
    var minutes = 30                  // the list's own length
    var game: Runner?         // the pad is showing Bolt Run
    var screen: PadScreen?    // or another feature has its place
    var shelfScroll = 0.0     // how far the shelf is scrolled, in `Layout.size` points
    var shown = false         // the pad is on screen, so the mascot may move
    var turning = false                  // the pad is mid-flip
    var busy: Bool { turning || game != nil || screen != nil }
    var formUp: Bool { switch screen { case .cardForm, .contactForm, .taskForm, .notesForm: true; default: false } }
    var flip = 0.0            // degrees the pad is turned, for going between the cards and the form on their back
    // What a click or drag with the pointer does. Set by the Controller.
    @ObservationIgnored var press: (ActionSpec) -> Void = { _ in }
    @ObservationIgnored var slide: (Dial, Double) -> Void = { _, _ in }
    @ObservationIgnored var turn: (Int) -> Void = { _ in }
    @ObservationIgnored var pick: (TimerChoice) -> Void = { _ in }
    @ObservationIgnored var jump: () -> Void = {}
    @ObservationIgnored var closeScreen: () -> Void = {}
    @ObservationIgnored var addFavorite: () -> Void = {}
    @ObservationIgnored var closeForm: () -> Void = {}
    @ObservationIgnored var addEntry: () -> Void = {}   // a task or a presenter note
    @ObservationIgnored var pointer: () -> CGPoint? = { nil }   // the mouse pointer in `Layout.size`'s points
    @ObservationIgnored var reached: () -> Void = {}             // a call or a message was started
    @ObservationIgnored var editCard: (PaymentCard?) -> Void = { _ in }   // nil adds one
}

enum PadScreen: Equatable { case breathing(since: Date), contacts, cards, cardForm(PaymentCard?), contactForm, notes, notesForm, tasks, taskForm }

/// The pad as drawn in Figma, at `Layout.size`: the shelf of features above the outlined trackpad area.
struct PadView: View {
    var state: PadState
    @AppStorage("padTheme") private var theme = PadTheme.classic
    @AppStorage("mascot") private var mascot = Mascot.cat
    private static let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)

    var body: some View {
        let size = Layout.size, box = Layout.box
        ZStack(alignment: .topLeading) {
            if let game = state.game {
                ScreenWindow(state: state, accessory: { ScorePill(game: game) }) {
                    RunnerView(game: game).onTapGesture { state.jump() }
                }
            } else if let screen = state.screen {
                switch screen {
                case .breathing(let since):
                    ScreenWindow(state: state, accessory: { EmptyView() }) { BreathingView(since: since) }
                case .contacts:
                    ScreenWindow(state: state, accessory: {
                        Button { state.addFavorite() } label: { Pill { Text("Add Favorites").font(.system(size: 13, weight: .bold)) } }.buttonStyle(.plain)
                    }) { FavoritesView(reached: { state.reached() }) }
                case .tasks:
                    ScreenWindow(state: state, accessory: {
                        Button { state.addEntry() } label: { Pill { Text("Add Tasks").font(.system(size: 13, weight: .bold)) } }.buttonStyle(.plain)
                    }) { TasksView() }
                case .notes:
                    // Esc is left to the slide show, so the exit does not offer it.
                    ScreenWindow(state: state, exit: "Close", accessory: {
                        Button { state.addEntry() } label: { Pill { Text("Add Notes").font(.system(size: 13, weight: .bold)) } }.buttonStyle(.plain)
                    }) { NotesView() }
                case .cards:
                    ScreenWindow(state: state, accessory: {
                        Button { state.editCard(nil) } label: { Pill { Text("Add Cards").font(.system(size: 13, weight: .bold)) } }.buttonStyle(.plain)
                    }) { CardsView { state.editCard($0) } }
                case .cardForm, .contactForm, .taskForm, .notesForm:
                    EmptyView()   // drawn by the window, unscaled
                }
            } else {
            Self.shape.fill(theme.surface.opacity(Store.shared.config.opacity))   // readable on light and dark screens
                // The outline is the lock state: dashed while the key holds the pad up, solid and lighter once locked.
                .overlay(Self.shape.strokeBorder(theme == .classic ? Color(white: state.locked ? 0.58 : 0.4) : theme.accent.opacity(state.locked ? 0.95 : 0.6), style: StrokeStyle(lineWidth: 1.5, dash: state.locked ? [] : [6, 5])))
                .accessibilityElement()
                .accessibilityLabel(state.locked ? "Trackpad, locked" : "Trackpad, unlocked")
                .frame(width: box.width, height: box.height)
                .offset(y: box.minY)
            // The pet walks along the top of the shelf.
            MascotView(mascot: mascot, moving: state.shown, pointer: state.pointer).offset(y: -Mascot.size.height)   // its feet on the shelf
            // The shelf is a window onto a longer row: what runs past its ends is cut off.
            ZStack(alignment: .topLeading) { tiles(shelf: true) }
                .frame(width: size.width, height: 89, alignment: .topLeading)
                .clipped()
            tiles(shelf: false)
            Path { path in
                let pts = state.stroke.map { CGPoint(x: $0.x * size.width, y: (1 - $0.y) * size.height) }
                if let first = pts.first { path.move(to: first); pts.dropFirst().forEach { path.addLine(to: $0) } }
            }
            .stroke(Color.yellow, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            if let m = state.message {
                Text(m).font(.title2.bold()).foregroundStyle(.white).position(x: size.width / 2, y: 341)
            }
            if state.pages > 1 { dots(state.pages, state.page) { state.turn($0) }.position(x: size.width / 2, y: 206) }
            if state.timerMenu { TimerList(state: state, theme: theme).offset(x: -135) }
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func tiles(shelf: Bool) -> some View {
        ForEach(Array(state.zones.enumerated()).filter { ($0.element.frame.minY < Layout.box.minY) == shelf }, id: \.offset) { i, z in
            ZoneView(zone: z, active: state.activeZone == i, levels: state.levels, shelf: shelf, clicked: !shelf && state.clicked.map { z.kind == .button($0) } == true, theme: theme)
                .frame(width: z.frame.width, height: z.frame.height)
                .opacity(shelf && state.timerMenu && z.kind != .button(.timer) ? 0.5 : 1)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if case .slider(let s) = z.kind { state.slide(s, min(1, max(0, 1 - Double(v.location.y / z.frame.height)))) }
                    }
                    .onEnded { v in
                        // The part of a tile cut off at the shelf's end takes no clicks.
                        if case .button(let a) = z.kind, CGRect(origin: .zero, size: z.frame.size).contains(v.location),
                           (0...Layout.size.width).contains(z.frame.minX + v.location.x) { state.press(a) }
                    })
                .position(x: z.frame.midX, y: z.frame.midY)
        }
    }

    private func dots(_ count: Int, _ current: Int, _ pick: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { i in
                Circle().fill(.white.opacity(i == current ? 1 : 0.35)).frame(width: 6, height: 6)
                    .padding(4).contentShape(Rectangle()).onTapGesture { pick(i) }
            }
        }
    }
}

/// A feature takes the pad's place: its window where the pad was, its exit above it.
private struct ScreenWindow<Accessory: View, Content: View>: View {
    var state: PadState
    var exit = "Esc to exit"
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    var body: some View {
        let box = Layout.box
        ZStack(alignment: .topLeading) {
            HStack {
                Button { state.closeScreen() } label: { Pill { Text(exit).font(.system(size: 13)) }.opacity(0.5) }
                    .buttonStyle(.plain).accessibilityLabel("Close")
                Spacer()
                accessory()
            }
            .frame(width: 520, height: 26)
            .offset(x: (box.width - 520) / 2, y: box.minY - 34)
            content()
                .frame(width: box.width, height: box.height)
                .clipShape(RoundedRectangle(cornerRadius: 40, style: .continuous))
                .offset(y: box.minY)
        }
        .frame(width: Layout.size.width, height: Layout.size.height, alignment: .topLeading)
    }
}

private struct Pill<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View { content().foregroundStyle(.white).padding(.horizontal, 10).frame(height: 26).background(.black, in: Capsule()) }
}

private struct ScorePill: View {
    let game: Runner
    var body: some View {
        // Every hundred the score blinks.
        let blink = game.score >= 100 && game.score % 100 < 15 && !game.over && game.score % 6 >= 3
        Pill {
            HStack(spacing: 10) {
                Text(String(format: "HI %05d", max(game.best, game.score))).foregroundStyle(.gray)
                Text(String(format: "%05d", game.score)).opacity(blink ? 0 : 1)
            }
            .font(.system(size: 14, weight: .bold, design: .monospaced))
        }
    }
}

/// The lengths to pick from, beside the Timer button.
struct TimerList: View {
    var state: PadState
    var theme = PadTheme.classic

    var body: some View {
        VStack(spacing: 9) {
            ForEach(Layout.presets, id: \.self) { m in row(.start(m)) { Text(Countdown.text(Double(m) * 60)) } }
            HStack(spacing: 0) {
                part(.less, "Five minutes less") { Image(systemName: "minus") }
                part(.start(state.minutes), "Start \(state.minutes) minutes") { Text(Countdown.text(Double(state.minutes) * 60)) }
                part(.more, "Five minutes more") { Image(systemName: "plus") }
            }
            .background(.black.opacity(0.4), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .font(.system(size: 16))
        .foregroundStyle(.white)
        .frame(width: 123)
    }

    private func row(_ choice: TimerChoice, @ViewBuilder label: () -> some View) -> some View {
        Button { state.pick(choice) } label: {
            label().frame(width: 123, height: 32)
                .background(state.timerChoice == choice ? theme.accent.opacity(0.8) : Color.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .background(.black.opacity(0.4), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    /// One third of the last row. A preset of the same length must not light up with it.
    private func part(_ choice: TimerChoice, _ name: String, @ViewBuilder label: () -> some View) -> some View {
        let lit = state.timerChoice == choice && !(choice == .start(state.minutes) && Layout.presets.contains(state.minutes))
        return Button { state.pick(choice) } label: {
            label().frame(maxWidth: .infinity).frame(height: 32)
                .background(lit ? theme.accent.opacity(0.8) : Color.white.opacity(0.15))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: choice == .less || choice == .more ? 30 : 63)
        .clipShape(RoundedRectangle(cornerRadius: choice == .less || choice == .more ? 12 : 4))
        .accessibilityLabel(name)
    }
}

struct ZoneView: View {
    let zone: Zone
    let active: Bool
    let levels: [Dial: Double]
    var shelf = false
    var clicked = false
    var theme = PadTheme.classic
    @Environment(\.accessibilityReduceMotion) private var still
    // Figma rounds the upper row's tiles more than those inside the pad.
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: shelf ? 28 : 16, style: .continuous) }
    private static let blue = Color(red: 0.133, green: 0.482, blue: 1)

    var body: some View {
        ZStack(alignment: .bottom) {
            shape.fill(clicked ? theme.accent.opacity(0.9) : active ? theme.accent.opacity(0.45) : Color.white.opacity(shelf ? 0 : 0.15))
            if case .slider(let s) = zone.kind {
                let level = levels[s] ?? 0
                (theme == .classic ? Self.blue : theme.accent).opacity(0.5).frame(height: zone.frame.height * level).clipShape(shape)
                    .animation(still ? nil : .linear(duration: 0.08), value: level)   // evens out the touch frames
                VStack(spacing: 6) {
                    Image(systemName: zone.symbol).font(.system(size: 26)).frame(width: 32, height: 32)
                    Text("\(Int(level * 100))%").font(.system(size: 16))
                }
                .frame(maxHeight: .infinity)
            } else if case .button(let a) = zone.kind {
                VStack(spacing: 4) {
                    if let icon = a.appIcon { Image(nsImage: icon).resizable().frame(width: 44, height: 44) }
                    else { Image(systemName: zone.symbol).font(.system(size: 26)).frame(height: 32) }
                    Text(zone.title).font(.system(size: 13)).lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 4)
                }
                .frame(maxHeight: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(a.title)
                .accessibilityAddTraits(.isButton)
            }
        }
        // The shelf has no pad behind it: its tiles take the pad's own dark fill, as in Figma.
        .background(shelf ? theme.surface.opacity(Store.shared.config.opacity) : .clear, in: shape)
        .foregroundStyle(.white)
        .scaleEffect(clicked && !still ? 0.96 : 1)
        .animation(still ? nil : .smooth(duration: clicked ? 0.09 : 0.16), value: clicked)
    }
}

/// The window's content: the pad at the user's size, with room on both sides so the timer's list can hang off the left.
private struct PadWindowView: View {
    var state: PadState

    var body: some View {
        let s = state.scale, width = (Layout.size.width + 2 * Overlay.margin) * s, height = (Layout.size.height + Overlay.headroom) * s
        ZStack(alignment: .bottom) {
            PadView(state: state)
                .padding(.horizontal, Overlay.margin)
                .padding(.top, Overlay.headroom)
                .scaleEffect(s)
                .frame(width: width, height: height)
            if state.screen == .taskForm {
                TasksView(k: s, adding: true) { state.closeForm() }   // the same size as the list it came from
            } else if state.screen == .notesForm {
                NotesView(k: s, adding: true) { state.closeForm() }
            } else if state.formUp {
                back.frame(width: max(Layout.box.width * s, 440), height: max(Layout.box.height * s, 300))
            }
        }
        .frame(width: width, height: height)
        .rotation3DEffect(.degrees(state.flip), axis: (x: 0, y: 1, z: 0), perspective: 0.4)
    }

    @ViewBuilder private var back: some View {
        switch state.screen {
        case .cardForm(let card): CardForm(editing: card) { state.closeForm() }
        case .contactForm: ContactForm { state.closeForm() }
        default: EmptyView()
        }
    }
}

/// The pad's panel: it only takes the keyboard while there is something to type into.
private final class PadWindow: NSPanel {
    var typing = false
    override var canBecomeKey: Bool { typing }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // ⌘C, ⌘V and ⌘A come from the (unseen) Edit menu, which must be asked while another app is in front.
        super.performKeyEquivalent(with: event) || (typing && NSApp.mainMenu?.performKeyEquivalent(with: event) == true)
    }
}

/// The panel never becomes key except for typing, so the first click has to count.
final class Overlay {
    static let margin = 135.0
    static let headroom = 75.0   // for the mascot, which sits above the shelf
    private let panel: PadWindow
    private let state: PadState

    init(state: PadState) {
        self.state = state
        panel = PadWindow(contentRect: NSRect(origin: .zero, size: Layout.size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false      // it would outline the loose tiles
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // Made once: replacing it on every touch frame would cancel a drag in progress.
        panel.contentView = FirstClickHostingView(rootView: PadWindowView(state: state))
        state.pointer = { [weak panel, weak state] in
            guard let panel, let state, state.scale > 0 else { return nil }
            let m = NSEvent.mouseLocation, f = panel.frame
            return CGPoint(x: (m.x - f.minX) / state.scale - Overlay.margin, y: (f.maxY - m.y) / state.scale - Overlay.headroom)
        }
    }

    /// Is this screen point on the visible pad or the timer's list? The room beside them does not count.
    func contains(_ p: NSPoint) -> Bool {
        let f = panel.frame, s = state.scale
        let list = NSRect(x: f.minX, y: f.maxY - (Self.headroom + 155) * s, width: 123 * s, height: 155 * s)
        let pad = NSRect(x: f.minX + Self.margin * s, y: f.minY, width: Layout.size.width * s, height: Layout.size.height * s)
        let perch = NSRect(x: pad.minX, y: pad.maxY, width: pad.width, height: Mascot.size.height * s)   // the mascot, above the shelf
        return panel.isVisible && (pad.contains(p) || perch.contains(p) || (state.timerMenu && list.contains(p)))
    }

    /// Is this screen point over the shelf, where a scroll moves it?
    func shelfContains(_ p: NSPoint) -> Bool {
        let f = panel.frame, s = state.scale
        let row = NSRect(x: f.minX + Self.margin * s, y: f.minY + (Layout.size.height - 89) * s, width: Layout.size.width * s, height: 89 * s)
        return panel.isVisible && !state.busy && row.contains(p)
    }

    /// Keeps the pad out of screenshots and shares while it shows cards. Newer capture APIs may ignore this.
    func setPrivate(_ on: Bool) { panel.sharingType = on ? .none : .readOnly }

    /// Lets the pad take the keyboard while the card form is up, without bringing MacPad in front of the app being used.
    func setTyping(_ on: Bool) {
        guard panel.typing != on else { return }
        panel.typing = on
        // Menus and the colour picker open below the screen-saver level, so the pad comes down while there is a form.
        panel.level = on ? NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1) : .screenSaver
        if !on, NSColorPanel.sharedColorPanelExists { NSColorPanel.shared.close() }
        if on { NSColorPanel.shared.hidesOnDeactivate = false }   // MacPad is never the app in front
        if on { panel.makeKey() }
        else if panel.isVisible { panel.orderOut(nil); panel.orderFrontRegardless() }   // hands the keyboard back
    }

    func show() {
        let c = Store.shared.config
        let screen = NSScreen.main?.visibleFrame
        let wide = Layout.size.width + 2 * Self.margin
        var s: Double = c.scale * Layout.zoom
        if let f = screen { s = min(s, Double(f.width) / wide, (Double(f.height) - 16) / (Double(Layout.size.height) + Self.headroom)) }
        if state.formUp { s = max(s, 0.6) }   // the back has a smallest size
        state.scale = s
        panel.setContentSize(NSSize(width: wide * s, height: (Layout.size.height + Self.headroom) * s))
        if let f = screen {
            var x: CGFloat = f.midX - wide * s / 2
            if c.placement == .left { x = f.minX }
            if c.placement == .right { x = f.maxX - (wide - Self.margin) * s - 40 }
            panel.setFrameOrigin(NSPoint(x: x, y: f.minY + 16))
        }
        panel.presentMacPadPanel()
        if !state.shown { state.shown = true }
    }

    func hide() { panel.orderOut(nil); state.shown = false }
}

enum PadTheme: String, CaseIterable {
    case classic, ocean, forest, plum, ember

    var surface: Color {
        switch self {
        case .classic: .black
        case .ocean: Color(red: 0.02, green: 0.12, blue: 0.25)
        case .forest: Color(red: 0.02, green: 0.18, blue: 0.14)
        case .plum: Color(red: 0.19, green: 0.07, blue: 0.26)
        case .ember: Color(red: 0.25, green: 0.09, blue: 0.05)
        }
    }

    var accent: Color {
        switch self {
        case .classic: .accentColor
        case .ocean: Color(red: 0.12, green: 0.63, blue: 0.94)
        case .forest: Color(red: 0.12, green: 0.72, blue: 0.51)
        case .plum: Color(red: 0.72, green: 0.44, blue: 0.96)
        case .ember: Color(red: 0.97, green: 0.45, blue: 0.18)
        }
    }
}
