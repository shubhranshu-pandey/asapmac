import AppKit
import SwiftUI

/// Holds the chosen key down: the trackpad becomes the pad. Double-tap the key: the pad locks on until the next double-tap.
final class Controller {
    /// Apple renamed the Accessibility pane in macOS 27.
    static var permissionPane: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        if v.majorVersion < 27 { return "Accessibility" }
        return v.minorVersion >= 3 ? "System & App Protection Override" : "Device Control and Data Access"
    }

    let state = PadState()
    private let music = Music()
    private let mirror = Mirror()
    private let timer = TimerModel()
    let colors = ScreenColors()
    private let speed = SpeedTest()
    private let servers = ServerMonitor()
    private let limits = AILimits()
    private let widget = WidgetCard()
    var onRun: ((ActionSpec) -> Void)?
    var onTried: ((Onboarding.Try) -> Void)?
    private var flips = 0
    private var cardsOver: pid_t?   // the app that was in front when the cards came up
    private var menuTouched = false          // a finger is down on the open timer list
    private var capturing = false            // a screenshot is about to be taken: no card comes back
    private var gesture = MusicGesture()     // fingers on the middle pad while the cards are open
    private var holdTimer: Timer?
    private var pair = MusicSwipe()
    private lazy var backlight = KeyboardBacklight()
    private var lightSwipe = BacklightSwipe()
    private var lightFinger: Int32?
    private var repeated = false
    private lazy var overlay = Overlay(state: state)
    private lazy var screenDraw = ScreenDraw()
    private(set) var drawing = false
    private(set) var locked = false
    var onDrawing: ((Bool) -> Void)?
    var onStatus: ((String) -> Void)?

    private var keyHeld = false
    private var lastKeyDown = Date.distantPast
    private var fingersDown = false
    private var tap: CFMachPort?
    private var active: [Int32: Int] = [:]   // finger id -> zone it landed in
    private var at: [Int32: CGPoint] = [:]  // finger id -> where it is now
    private var pressed = false              // a tile was just clicked: its finger does nothing more until lifted
    private var stroke: [CGPoint] = []       // finger path in the middle pad
    private var showTimer: Timer?
    private var zones: [Zone] = []
    private var zonesStale = false           // layout changed while a finger was down

    private var swipeFrom: Double?           // two fingers on the button row: where they started
    private var swiped = false               // one page per swipe
    private var scrolling = false            // two fingers are scrolling the shelf
    private var scrollFrom: [Int32: Double] = [:]   // where each finger was when the second one joined
    private var scrollX = 0.0
    private var scrollIDs: Set<Int32> = []
    private var stretchBack: Timer?          // lets go of the shelf after it is pulled past an end
    private var scrollWay = 1.0              // the way the fingers last moved the row, for the coasting after them
    private var lastScroll = Date.distantPast
    private var gameTimer: Timer?
    private var gameTouched = false          // a finger is already down, so it has had its jump
    private var screenLocked = false         // the game or another screen locked the pad, so closing it unlocks
    private var pointerFingers: Set<Int32> = []   // fingers clicking the pad itself, not using it as a trackpad pad

    private var padActive: Bool { keyHeld || locked }
    var permitted: Bool { tap != nil }

    /// `prompt: false` leaves the permission question to the welcome window.
    func start(prompt: Bool = true) {
        state.levels = [.brightness: Actions.level(.brightness), .volume: Actions.level(.volume)]
        Multitouch.onFrame = { [weak self] in self?.frame($0) }
        Multitouch.start()
        // A locked pad stays up, so it has to follow app switches and Settings edits itself.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            // It takes the space and esc keys: never leave it running behind another app. The card form stays, so a number
            // can be looked up elsewhere, and so does a card waiting on Touch ID.
            // Nor is that app coming back a switch: it does when the Touch ID prompt closes.
            let back = self?.state.screen == .cards && (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier == self?.cardsOver
            // Presenter notes are read over other apps, so they stay too.
            if !back && self?.state.formUp != true && self?.state.screen != .notes && !CardStore.shared.authenticating { self?.closeScreen() }
            self?.refreshZones()
        }
        Store.shared.onChange = { [weak self] in
            guard let self else { return }
            refreshZones()
            if tap != nil { onStatus?("Hold \(Store.shared.config.holdKey.title) and touch the trackpad") }
        }
        state.playing = { [weak self] in self?.music.sounding == true }
        state.press = { [weak self] a in self?.onTried?(.click); self?.run(a) }
        mirror.onClick = { [weak self] in self?.mirror.close(); self?.cover() }
        servers.onClose = { [weak self] in self?.cover() }
        widget.onClose = { [weak self] in self?.cover() }
        timer.onRing = { [weak self] in self?.music.close(); self?.mirror.close(); self?.speed.close(); self?.servers.close(); self?.limits.close(); self?.widget.close(); self?.cover() }
        state.pick = { [weak self] choice in self?.pick(choice) }
        state.minutes = UserDefaults.standard.object(forKey: "timer.minutes") as? Int ?? 30
        state.jump = { [weak self] in self?.state.game?.jump() }
        state.closeScreen = { [weak self] in self?.turnBack() }
        state.addFavorite = { [weak self] in
            guard let self, state.screen == .contacts else { return }
            flip(to: .contactForm)
        }
        // The call or chat is what matters now: unlock and get out of its way.
        state.reached = { [weak self] in
            self?.closeScreen()
            self?.screenLocked = false
            self?.setLocked(false)
            self?.hidePad()
        }
        state.editCard = { [weak self] card in
            guard let self, state.screen == .cards else { return }
            CardStore.shared.hide()
            flip(to: .cardForm(card))
        }
        // The same card with a text field, so it is swapped in without the flip.
        state.addEntry = { [weak self] in
            guard let self, state.screen == .tasks || state.screen == .notes else { return }
            state.screen = state.screen == .tasks ? .taskForm : .notesForm(nil)
            overlay.show()
            overlay.setTyping(true)
        }
        state.editNote = { [weak self] note in
            guard let self, state.screen == .notes else { return }
            state.screen = .notesForm(note)
            overlay.show()
            overlay.setTyping(true)
        }
        state.closeForm = { [weak self] in
            guard let self, state.formUp else { return }
            overlay.setTyping(false)
            var notes = false
            if case .notesForm = state.screen { notes = true }
            if state.screen == .taskForm || notes {
                state.screen = notes ? .notes : .tasks
                overlay.show()
                return
            }
            cardsOver = NSWorkspace.shared.frontmostApplication?.processIdentifier
            flip(to: state.screen == .contactForm ? .contacts : .cards)
        }
        state.slide = { [weak self] s, v in self?.setLevel(s, v) }
        state.turn = { [weak self] page in self?.state.page = page; self?.refreshZones() }
        if prompt { Controller.askPermission() }
        installTap()
    }

    static func askPermission() {
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
    }

    private func installTap() {
        let types: [CGEventType] = [.flagsChanged, .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
                                    .rightMouseDown, .rightMouseUp, .rightMouseDragged, .scrollWheel, .keyDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        let me = Unmanaged.passUnretained(self).toOpaque()
        diag("AXIsProcessTrusted=\(AXIsProcessTrusted())")
        guard let tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: { _, type, event, ref in
            Unmanaged<Controller>.fromOpaque(ref!).takeUnretainedValue().handle(type, event)
        }, userInfo: me) else {
            // No permission yet: try again until the user grants it in System Settings.
            diag("full default tap failed")
            onStatus?("Needs permission: add ASAP under \(Controller.permissionPane) and turn it on")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.installTap() }
            return
        }
        self.tap = tap
        diag("event tap installed")
        onStatus?("Hold \(Store.shared.config.holdKey.title) and touch the trackpad")
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        if colors.picking { return Unmanaged.passUnretained(event) }
        if type == .flagsChanged {
            setHeld(Store.shared.config.holdKey.isHeld(event.flags))
            return Unmanaged.passUnretained(event)
        }
        if type == .leftMouseDown, keyHeld, pressTile() { return nil }   // before drawing, so a click on Draw turns it off again
        if drawing, let r = handleDrawing(type, event) { return r }
        if type == .scrollWheel, scroll(event) { return nil }
        // What coasts on after a swipe on the pad is not for the app underneath.
        if type == .scrollWheel, keyHeld, event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0 { return nil }
        if type == .keyDown, state.formUp { return Unmanaged.passUnretained(event) }   // typing: every key is the form's
        // With ⌘, ⌃ or ⌥ the key is a shortcut (Spotlight, switching Spaces), not the card screen's.
        let plain = event.flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty
        if type == .keyDown, state.busy, !CardStore.shared.authenticating {
            switch event.getIntegerValueField(.keyboardEventKeycode) {
            case 49 where state.game != nil:   // space: taken here, so it neither types nor opens Spotlight
                if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { state.game?.jump() }
                return nil
            case 46 where state.game != nil && (plain || keyHeld):   // M, as the mute pill says
                if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { state.muted.toggle() }
                return nil
            case 49 where state.screen == .cards && plain:   // space shows or hides the front card
                if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { CardStore.shared.toggleDetails() }
                return nil
            case 123 where state.screen == .cards && plain: CardStore.shared.step(-1); return nil
            case 124 where state.screen == .cards && plain: CardStore.shared.step(1); return nil
            case 53 where state.screen != .notes || plain || keyHeld: turnBack(); return nil   // esc, as the exit pill says
            default: break
            }
        }
        // Esc also shuts the mirror and the other cards under the notch. ⌘ is down when it is the held key.
        if type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == 53, plain || keyHeld,
           mirror.open || speed.open || servers.open || limits.open || music.open || widget.open {
            mirror.close(); speed.close(); servers.close(); limits.close(); music.close(); widget.close()
            cover()
            return nil
        }
        if type == .keyDown {
            // Global shortcuts: ⌃⌥D draw on screen, ⌃⌥L lock the pad.
            let mods: CGEventFlags = [.maskControl, .maskAlternate]
            if event.flags.intersection([.maskControl, .maskAlternate, .maskCommand, .maskShift]) == mods {
                switch event.getIntegerValueField(.keyboardEventKeycode) {
                case 2: setDrawing(!drawing); return nil
                case 37: setLocked(!locked); return nil
                default: break
                }
            }
            return Unmanaged.passUnretained(event)
        }
        // Only while the key is physically held: a locked pad lets clicks and scrolls through.
        // A page swipe, or one through the cards or favorites, must not scroll the app underneath either.
        return (keyHeld && fingersDown) || ((swipeFrom != nil || (keyHeld && music.open) || state.screen == .cards || state.screen == .contacts) && type == .scrollWheel) ? nil : Unmanaged.passUnretained(event)
    }

    /// The trackpad was clicked with one finger on a button: that opens it. Touching and lifting does not.
    private func pressTile() -> Bool {
        guard fingersDown, !state.busy, !state.timerMenu,
              let zone = Layout.clicked(in: zones, fingers: active.compactMap { id, landed in at[id].map { (landed, $0) } }),
              case .button(let a) = zones[zone].kind else { return false }
        dropTouches()
        pressed = true
        onTried?(.click)
        DispatchQueue.main.async { [weak self] in self?.run(a) }   // the event tap must not wait for it
        return true
    }

    /// True when the scroll was the shelf's: the pointer is on it, or it is the coasting after a finger scroll.
    private func scroll(_ event: CGEvent) -> Bool {
        if keyHeld, event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0, Date().timeIntervalSince(lastScroll) < 0.5 {
            scrollShelf(by: scrollWay * abs(event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2)) / state.scale)
            lastScroll = Date()
            return true
        }
        guard !(keyHeld && fingersDown), overlay.shelfContains(NSEvent.mouseLocation) else { return false }
        // A mouse wheel only turns one way: either direction moves the row.
        let x = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2), y = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
        scrollShelf(by: -(abs(x) > abs(y) ? x : y) / state.scale)
        return true
    }

    private func scrollShelf(by points: Double) {
        let wanted = state.shelfScroll + points
        let to = min(max(wanted, 0), Layout.maxShelfScroll)
        if to != wanted, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {   // past an end: it gives a little, then returns
            state.stretch = min(max(state.stretch + (to - wanted) * 0.25, -18), 18)
            stretchBack?.invalidate()
            stretchBack = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: false) { [weak self] _ in
                withAnimation(.spring(duration: 0.3, bounce: 0.3)) { self?.state.stretch = 0 }
            }
        }
        if to != state.shelfScroll { state.shelfScroll = to; refreshZones(); onTried?(.scroll) }
    }

    /// Two fingers moving sideways together scroll the shelf, wherever they are but the button row, which has its own pages.
    /// Only with the hold key down, so scrolling in an app under a locked pad leaves it alone. True while it has the touches.
    private func scrollGesture(_ down: [Touch]) -> Bool {
        if down.isEmpty {
            let was = scrolling
            scrolling = false
            scrollFrom = [:]
            if was && zonesStale { refreshZones() }
            return was
        }
        guard keyHeld, down.count >= 2 else { if down.count < 2 { scrollFrom = [:] }; return scrolling }
        let x = down.reduce(0) { $0 + Double($1.x) } / Double(down.count)
        if !scrolling {
            for t in down where scrollFrom[t.id] == nil { scrollFrom[t.id] = Double(t.x) }
            // Both have to move: a resting thumb beside a pointing finger is not a scroll.
            let moved = down.map { Double($0.x) - (scrollFrom[$0.id] ?? Double($0.x)) }
            guard moved.allSatisfy({ $0 > 0.02 }) || moved.allSatisfy({ $0 < -0.02 }) else { return false }
            scrolling = true
            scrollX = x
            scrollIDs = Set(down.map(\.id))
            dropTouches()
            return true
        }
        // A finger joining or leaving moves the average, not the hand.
        let ids = Set(down.map(\.id))
        if ids != scrollIDs { scrollIDs = ids; scrollX = x; return true }
        let points = (scrollX - x) * 900   // the row follows the fingers
        if points != 0 { scrollWay = points < 0 ? -1 : 1 }
        scrollShelf(by: points)
        scrollX = x
        lastScroll = Date()
        return true
    }

    private func setHeld(_ held: Bool) {
        guard held != keyHeld else { return }
        keyHeld = held
        if !held && pair.claimed { dropMusicGesture() }
        showTimer?.invalidate()
        if held {
            if Date().timeIntervalSince(lastKeyDown) < 0.4 && !state.formUp { setLocked(!locked); onTried?(.lock) }   // not on ⌘V pressed twice
            lastKeyDown = Date()
            if locked { return }
            loadWidgets()
            refreshZones()
            // Delay so shortcuts using the key do not flash the pad.
            showTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in self?.showPad() }
        } else if !locked {
            hidePad()
        }
    }

    /// The pad coming up brings the music cards with it while a song plays, unless another card has their place.
    private func showPad() {
        let was = state.shown
        overlay.show()
        if keyHeld { onTried?(.hold) }
        guard !was, music.sounding, music.running, !music.open, !state.busy, !screenLocked,   // not when a screen is opening
              !mirror.open, !speed.open, !servers.open, !limits.open, !widget.open else { return }
        music.toggle()
        cover()
    }

    func serverSettingsChanged() { servers.close(); cover() }

    func setLocked(_ on: Bool) {
        locked = on
        state.locked = on
        if on { loadWidgets(); refreshZones(); showPad() }
        else if !keyHeld { hidePad() }
    }

    /// The folder is read each time the pad comes up, so a new widget needs no restart.
    private func loadWidgets() {
        Layout.widgets = Widgets.list().map { .widget($0) }
        Layout.chatAvailable = Assistant.available
    }

    private func refreshZones() {
        // Fingers point at zones by index: swap the zones only once they are all lifted.
        zonesStale = !active.isEmpty
        if zonesStale { return }
        let buttons = Layout.row
        state.pages = Layout.pages(buttons.count)
        state.page = min(max(state.page, 0), state.pages - 1)
        zones = Layout.zones(buttons: buttons, page: state.page, shelfScroll: state.shelfScroll)
        state.zones = zones
    }

    /// Runs what a button or shape stands for, wherever it came from.
    private func run(_ action: ActionSpec) {
        onRun?(action)
        closeOthers(than: action)
        state.clicked = action
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in if self?.state.clicked == action { self?.state.clicked = nil } }
        switch action {
        case .playPause, .next, .previous: if !music.control(action) { Actions.perform(action) }
        case .screenDraw: setDrawing(!drawing)
        case .mirror: mirror.toggle(); cover()
        case .speed: speed.toggle(); cover()
        case .serverMonitor: servers.toggle(); cover()
        case .pickColor: sampleColor()
        case .aiLimits: limits.toggle(); cover()
        case .widget(let file): widget.toggle(file); cover()
        case .breathe: openScreen(); flip(to: .breathing(since: Date()))
        case .contacts: openScreen(); Favorites.shared.selected = Favorites.shared.people.count / 2; flip(to: .contacts)
        case .tasks: openScreen(); flip(to: .tasks)
        case .chat: openScreen(); flip(to: .chat)
        case .presenterNotes:
            if state.screen == .notes { turnBack(); break }
            openScreen()
            overlay.setPrivate(true)
            flip(to: .notes)
        case .cards:
            openScreen()
            CardStore.shared.selected = 0
            CardStore.shared.load()
            flip(to: .cards)
            cardsOver = NSWorkspace.shared.frontmostApplication?.processIdentifier
        case .timer:
            dropTouches()
            menuTouched = false
            state.timerMenu.toggle()
            state.timerChoice = nil
        case .miniGames: openGame()
        case .musicCards: music.toggle(); cover()
        case .screenshot:
            // Out of the way first, or the pad is in the picture.
            overlay.hide()
            capturing = true
            music.setHidden(true)
            mirror.setHidden(true)
            speed.setHidden(true)
            servers.setHidden(true)
            limits.setHidden(true)
            widget.setHidden(true)
            timer.setCovered(tucked: true, hidden: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { Actions.perform(action) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                if self?.padActive == true { self?.overlay.show() }
                self?.capturing = false
                self?.music.setHidden(false); self?.mirror.setHidden(false); self?.speed.setHidden(false); self?.servers.setHidden(false); self?.limits.setHidden(false); self?.widget.setHidden(false); self?.cover()
            }
        default: Actions.perform(action)
        }
    }

    /// Clears the way for something that takes the pad's place. It stays up after the hold key is let go.
    private func openScreen() {
        closeScreen(unlocking: false)
        dropTouches()
        dropMusicGesture()
        if !locked { screenLocked = true; setLocked(true) }
    }

    /// One built-in feature at a time: opening one closes the rest. A running timer keeps counting.
    private func closeOthers(than action: ActionSpec) {
        switch action {
        case .screenDraw, .presenterNotes, .miniGames, .mirror, .musicCards, .timer, .breathe, .speed, .contacts, .cards, .aiLimits, .tasks, .chat, .serverMonitor, .pickColor, .widget: break
        default: return
        }
        dropMusicGesture()
        if action != .timer { closeTimerMenu() }
        if action != .screenDraw { setDrawing(false) }
        if ![.miniGames, .breathe, .contacts, .cards, .presenterNotes, .tasks, .chat].contains(action) { closeScreen() }   // those replace it in `openScreen`
        if action != .mirror { mirror.close() }
        if action != .musicCards { music.close() }
        if action != .speed { speed.close() }
        if action != .serverMonitor { servers.close() }
        if action != .aiLimits { limits.close() }
        if !action.isWidget { widget.close() }
        cover()
    }

    func sampleColor() {
        guard !colors.picking, !capturing else { return }
        closeOthers(than: .pickColor)
        showTimer?.invalidate()
        hidePad()
        capturing = true
        cover()
        colors.pick { [weak self] in
            guard let self else { return }
            self.capturing = false
            self.keyHeld = Store.shared.config.holdKey.isHeld(CGEventSource.flagsState(.combinedSessionState))
            self.cover()
            if self.padActive { self.showPad() }
        }
    }

    private func openGame() {
        openScreen()
        gameTouched = true   // the finger that pressed the button does not also jump
        turn(settle: true) { [weak self] in self?.state.game = Runner(best: UserDefaults.standard.integer(forKey: "runner.best")) }
        var last = Date()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            let now = Date()
            let before = self?.state.game
            self?.state.game?.step(min(now.timeIntervalSince(last), 0.05))
            last = now
            if self?.state.muted == false, let before, let after = self?.state.game { Runner.sound(from: before, to: after)?.play() }
            if let best = self?.state.game?.best, best > UserDefaults.standard.integer(forKey: "runner.best") { UserDefaults.standard.set(best, forKey: "runner.best") }
        }
        RunLoop.main.add(timer, forMode: .common)
        gameTimer = timer
    }

    private func flip(to screen: PadScreen) {
        turn(settle: true) { [weak self] in self?.state.screen = screen }
    }

    /// Turns the pad over: half a turn out, the other face half a turn in. The pad counts as busy from the start,
    /// so letting go of the key or Esc half way through is handled like the screen it is turning to.
    private func turn(settle: Bool = false, _ swap: @escaping () -> Void, landed: @escaping () -> Void = {}) {
        flips += 1
        let turn = flips
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let halfTurn: TimeInterval = still ? 0 : 0.15
        state.turning = true
        if !still { withAnimation(.easeIn(duration: halfTurn)) { state.flip = 90 } }
        DispatchQueue.main.asyncAfter(deadline: .now() + halfTurn) { [weak self] in
            guard let self, turn == flips else { return }   // closed meanwhile
            swap()
            state.flip = still ? 0 : -90
            overlay.show()
            DispatchQueue.main.async {
                guard turn == self.flips else { return }
                // Turning back stays flat: the pad may be hidden as soon as it lands.
                withAnimation(settle ? .spring(duration: 0.3, bounce: 0.25) : .easeOut(duration: halfTurn)) { self.state.flip = 0 }
                self.state.turning = false
                self.overlay.setTyping(self.state.formUp)
                DispatchQueue.main.asyncAfter(deadline: .now() + halfTurn) { if turn == self.flips { landed() } }
            }
        }
    }

    /// Closed by hand: the pad turns back to its front, then goes the way it would.
    private func turnBack() {
        guard state.game != nil || state.screen != nil else { return closeScreen() }   // still on its way over
        overlay.setTyping(false)
        turn { [weak self] in self?.clearScreen() } landed: { [weak self] in
            guard let self, screenLocked else { return }
            screenLocked = false
            setLocked(false)
        }
    }

    private func clearScreen() {
        gameTimer?.invalidate()
        state.game = nil
        state.screen = nil
        CardStore.shared.hide()
        overlay.setPrivate(false)
    }

    private func closeScreen(unlocking: Bool = true) {
        if state.busy {
            flips += 1
            state.flip = 0
            state.turning = false
            overlay.setTyping(false)
            clearScreen()
        }
        // Also after a flip back that something else cut short.
        if unlocking, screenLocked { screenLocked = false; setLocked(false) }
    }

    /// The music cards, the mirror, the speed test, the AI limits and widgets sit where the timer opens out, so it stays small.
    private func cover() { timer.setCovered(tucked: music.open || mirror.open || speed.open || servers.open || limits.open || widget.open, hidden: capturing) }

    private func pick(_ choice: TimerChoice) {
        switch choice {
        case .less, .more:
            // shortcut: steps of five minutes; add a text field when someone needs 7:30.
            state.minutes = min(max(state.minutes + (choice == .more ? 5 : -5), 5), 180)
            UserDefaults.standard.set(state.minutes, forKey: "timer.minutes")
        case .start(let m):
            closeTimerMenu()
            timer.start(minutes: m)
            cover()
        }
    }

    private func closeTimerMenu() {
        state.timerMenu = false
        state.timerChoice = nil
        menuTouched = false
    }

    /// The timer's list is open: the finger moves along it and lifting picks. Nothing under the finger: lifting closes the list.
    private func menu(_ down: [Touch]) {
        if let t = down.first {
            menuTouched = true
            state.finger = CGPoint(x: Double(t.x), y: Double(t.y))
            state.timerChoice = Layout.timerChoice(at: state.finger!, custom: state.minutes)
        } else if menuTouched {
            menuTouched = false
            state.finger = nil
            if let choice = state.timerChoice { pick(choice); state.timerChoice = nil } else { closeTimerMenu() }
        }
    }

    private func hidePad() {
        closeScreen()
        screenLocked = false
        closeTimerMenu()
        mirror.close()
        dropMusicGesture()
        music.close()
        cover()
        overlay.hide()
        dropTouches()
        state.ending = nil
        stretchBack?.invalidate()
        state.stretch = 0
        pressed = false
        swipeFrom = nil
        state.page = 0
        state.shelfScroll = 0
        scrolling = false
        scrollFrom = [:]
    }

    /// Forgets the fingers on the pad without running anything.
    private func dropTouches() {
        lightSwipe = BacklightSwipe()
        lightFinger = nil
        active.removeAll()
        stroke.removeAll()
        state.stroke = []
        state.finger = nil
        state.activeZone = nil
    }

    /// Two fingers moving sideways over the button row turn the page. True while it has the touches.
    private func swipe(_ down: [Touch]) -> Bool {
        let row = down.filter { (Layout.rowY..<Layout.shelfY).contains(Double($0.y)) && (Layout.edge...(1 - Layout.edge)).contains(Double($0.x)) }
        let x = row.reduce(0) { $0 + Double($1.x) } / Double(max(row.count, 1))
        if swipeFrom == nil {
            guard row.count >= 2, state.pages > 1 else { return false }
            swipeFrom = x
            swiped = false
            dropTouches()
        } else if down.isEmpty {
            swipeFrom = nil
            if zonesStale { refreshZones() }
        } else if !swiped, row.count >= 2, abs(x - swipeFrom!) > 0.08 {
            swiped = true
            state.page += x < swipeFrom! ? 1 : -1   // fingers move left: next page
            refreshZones()
        }
        return true
    }

    /// Only claim two-finger music gestures on the middle pad.
    /// Only with the hold key down, so a resting finger on a locked pad never changes the song.
    private func scrub(_ down: [Touch]) -> Bool {
        guard keyHeld, music.open || pair.claimed || gesture.claimed || (down.count > 1 && music.running) else { dropMusicGesture(); return false }
        let pad = down.map { CGPoint(x: Double($0.x), y: Double($0.y)) }
            .filter { $0.y < Layout.rowY && (Layout.edge...(1 - Layout.edge)).contains($0.x) }
        if pair.claimed || (pad.count == 2 && down.count == 2) {
            if !pair.claimed {
                dropMusicGesture()
                dropTouches()
            }
            let points = down.sorted { $0.id < $1.id }.map { CGPoint(x: Double($0.x), y: Double($0.y)) }
            switch pair.feed(points, time: ProcessInfo.processInfo.systemUptime) {
            case .step(let d):
                run(d > 0 ? .next : .previous)
                if !music.open { flash(d > 0 ? "Next ⏭" : "Previous ⏮") }
                holdTimer = Timer.scheduledTimer(withTimeInterval: 0.65, repeats: true) { [weak self] timer in
                    guard let self, self.keyHeld, self.pair.direction == d, self.music.running else {
                        timer.invalidate()
                        return
                    }
                    self.repeated = true
                    self.run(d > 0 ? .next : .previous)
                }
            case .toggle: run(.playPause)
            case .end:
                stopRepeating()
            case nil: break
            }
            return true
        }
        let was = gesture.claimed
        // With the cards closed one finger is drawing a shape, not asking for anything here.
        if !music.open && !was && pad.count < 2 { return false }
        if let d = gesture.feed(pad) {
            run(d > 0 ? .next : .previous)
            if !music.open { flash(d > 0 ? "Next ⏭" : "Previous ⏮", from: d > 0 ? 40 : -40) }
        }
        if gesture.still == nil { holdTimer?.invalidate(); holdTimer = nil }   // moved, lifted or a second finger
        else if holdTimer == nil {
            holdTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in self?.holdFired() }
        }
        if gesture.claimed && !was { dropTouches() }
        // The frame that lifts the last finger is ours too, or it would count as a tap.
        return gesture.claimed || was
    }

    private func holdFired() {
        guard gesture.hold() else { return }
        dropTouches()
        music.step(1)
        holdTimer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in self?.music.step(1) }
    }

    private func stopRepeating() {
        holdTimer?.invalidate()
        holdTimer = nil
        if repeated { music.finishScrub() }
        repeated = false
    }

    private func dropMusicGesture() {
        stopRepeating()
        pair = MusicSwipe()
        gesture = MusicGesture()
    }

    private func frame(_ touches: [Touch]) {
        var down = touches.filter { $0.state == 3 || $0.state == 4 }   // makeTouch, touching
        fingersDown = !down.isEmpty
        guard !colors.picking, padActive, !zones.isEmpty else { return }
        // Once captured, crossing a slider or the pointer must not switch controls.
        if lightSwipe.claimed {
            if down.isEmpty {
                dropTouches()
                if zonesStale { refreshZones() }
            } else if down.count == 1, let t = down.first, t.id == lightFinger,
                      !state.busy, !state.timerMenu, !drawing, !capturing,
                      let level = lightSwipe.update(CGPoint(x: Double(t.x), y: Double(t.y))) {
                backlight?.set(level, starting: false)
            } else {
                lightFinger = nil   // wait for lift after interruption
            }
            return
        }
        // Locked pad: a finger that lands while the pointer is on the pad is there to click it.
        pointerFingers.formIntersection(down.map(\.id))
        if down.count > 1 { pointerFingers.removeAll() }   // two fingers: a page swipe
        else if let t = down.first, locked, !keyHeld, active[t.id] == nil {
            let m = NSEvent.mouseLocation   // on the pad or on one of the cards, which are windows of their own
            if overlay.contains(m) || music.contains(m) || mirror.contains(m) || timer.contains(m) || speed.contains(m) || servers.contains(m) || limits.contains(m) || widget.contains(m) { pointerFingers.insert(t.id) }
        }
        down.removeAll { pointerFingers.contains($0.id) }
        // Locked pad, pointer on the shelf: these fingers are scrolling it, not working the pad underneath.
        if !keyHeld, !down.isEmpty, overlay.shelfContains(NSEvent.mouseLocation) { dropTouches(); return }
        // A clicked Screenshot has its finger still down: the pad stays out of the picture.
        if !down.isEmpty && !capturing { showTimer?.invalidate(); showPad() }
        if pressed {
            // Otherwise lifting it would pick from the timer's list it just opened.
            if down.isEmpty { pressed = false; gameTouched = false; if zonesStale { refreshZones() } }
            return
        }

        if state.game != nil {
            // Holding the key, touching the trackpad jumps too.
            if keyHeld && !down.isEmpty && !gameTouched { state.game?.jump() }
            gameTouched = !down.isEmpty
            return
        }
        // These screens stay up after the hold key is let go, so their swipes work without it.
        // Favorites: a two-finger swipe moves along the people. Reaching one takes a click, so no stray touch places a call.
        if state.screen == .contacts {
            if let d = gesture.feed(down.map { CGPoint(x: Double($0.x), y: Double($0.y)) }) { Favorites.shared.step(d) }
        }
        if state.screen == .cards {
            if let d = gesture.feed(down.map { CGPoint(x: Double($0.x), y: Double($0.y)) }, vertical: true) { CardStore.shared.step(d) }
        }
        if state.screen != nil || state.turning { return }
        // Without the key, a locked pad's list is for the pointer.
        if state.timerMenu { if keyHeld { menu(down) }; return }
        if down.count == 1, let t = down.first, !pair.claimed, !gesture.claimed,
           !scrolling, swipeFrom == nil, !drawing, !capturing, state.recording == nil, !state.busy {
            let point = CGPoint(x: Double(t.x), y: Double(t.y))
            if active.isEmpty {
                lightSwipe.begin(at: point)
                lightFinger = t.id
            }
            if lightFinger == t.id, let level = lightSwipe.update(point) {
                if let backlight {
                    dropMusicGesture()
                    active.removeAll()
                    stroke.removeAll()
                    state.stroke = []
                    state.finger = nil
                    state.activeZone = nil
                    backlight.set(level, starting: true)
                    return
                }
                lightSwipe = BacklightSwipe()
            }
        } else {
            lightSwipe = BacklightSwipe()
            lightFinger = nil
        }
        if !pair.claimed, !scrolling, swipe(down) { return }
        if !scrolling, scrub(down) { return }
        if scrollGesture(down) { return }

        let ids = Set(down.map(\.id))
        for (id, zone) in active where !ids.contains(id) {
            active[id] = nil
            if zones[zone].kind == .pad { finishStroke() }
        }
        if state.timerMenu || state.busy { return }   // that button just opened the list or another screen
        if zonesStale && down.isEmpty { refreshZones() }
        var driven: Set<Dial> = []
        let lit = state.activeZone
        for t in down.sorted(by: { $0.id < $1.id }) {
            let p = CGPoint(x: Double(t.x), y: Double(t.y))
            let zone = active[t.id] ?? Layout.zone(in: zones, at: p)
            active[t.id] = zone
            at[t.id] = p
            state.finger = lightSwipe.pending ? nil : p
            // Off a slider, the lit tile is the one under the finger: the one a click opens.
            if case .slider = zones[zone].kind { state.activeZone = zone } else { state.activeZone = Layout.zone(in: zones, at: p) }
            if zones[zone].kind == .pad {
                stroke.append(p)
                if !lightSwipe.pending { state.stroke = stroke }
            }
            if case .slider(let s) = zones[zone].kind {
                // One finger per slider: a resting thumb or palm would pull the level back and forth.
                if driven.insert(s).inserted {
                    let v = Layout.sliderValue(in: zones, at: p, zone: zone), before = state.levels[s]
                    setLevel(s, v)
                    // Temporary: to see what touch sends while brightness flickers.
                    if s == .brightness, state.levels[s] != before { diag("brightness \(v) finger \(t.id) of \(down.count)") }
                }
            }
        }
        if down.isEmpty { state.finger = nil; state.activeZone = nil }
        // A tick as one finger crosses into another tile. Several take turns being the lit one.
        else if down.count == 1, let lit, state.activeZone != lit { tick(.alignment) }
    }

    private func tick(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }

    private func setLevel(_ s: Dial, _ v: Double) {
        onTried?(.slide)
        // A resting finger wavers: the screen shows that, the ear does not, so brightness takes a wider step.
        if abs(v - (state.levels[s] ?? -1)) >= (s == .brightness ? 0.012 : 0.005) || ((v == 0 || v == 1) && v != state.levels[s]) {
            if v == 0 || v == 1 { tick(.levelChange) }
            state.levels[s] = v
            Actions.setLevel(s, v)
        }
    }

    func setDrawing(_ on: Bool) {
        guard on != drawing else { return }
        drawing = on
        on ? screenDraw.show() : screenDraw.hide()
        onDrawing?(on)
    }

    /// Screen drawing: the trackpad press draws, so the app underneath never sees the click. nil lets the event through.
    private func handleDrawing(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>?? {
        switch type {
        case .leftMouseDown: screenDraw.begin(event.location); return .some(nil)
        case .leftMouseDragged: screenDraw.move(event.location); return .some(nil)
        case .leftMouseUp: screenDraw.end(); return .some(nil)
        case .keyDown:
            switch event.getIntegerValueField(.keyboardEventKeycode) {
            case 53: setDrawing(false); return .some(nil)          // esc
            case 51, 117: screenDraw.clear(); return .some(nil)    // delete, forward delete
            default: return nil
            }
        default: return nil
        }
    }

    /// Finger lifted in the middle pad: teach, or recognize the shape and run its action. A tap without movement does nothing.
    private func finishStroke() {
        defer { stroke.removeAll(); state.stroke = [] }
        guard Shapes.pathLength(stroke) > 0.15 else { return }
        if let samples = state.recording {
            guard samples.count < 3 else { return }
            // A stroke that the earlier ones would not recognise teaches nothing: ask for it again.
            let earlier = Shapes.templates([Gesture(name: "", action: .undo, samples: samples)])
            if !samples.isEmpty, (Shapes.recognize(stroke, templates: earlier)?.score ?? 0) < Shapes.minScore {
                leave(matched: false)
                state.messageFrom = 0
                state.message = "Different shape, draw it again \(samples.count + 1)/3"
                return
            }
            leave(matched: true)
            state.messageFrom = 0
            state.recording = samples + [stroke]
            state.message = samples.count == 2 ? "Now name it in Settings" : "Draw it \(samples.count + 2)/3"
            return
        }
        guard let r = Shapes.recognize(stroke, templates: Shapes.templates(Store.shared.config.gestures)) else { return }
        diag("shape \(r.template.name) \(r.score)")
        leave(matched: r.score >= Shapes.minScore)
        guard r.score >= Shapes.minScore else { flash("?"); return }
        flash(r.template.name)
        run(r.template.action)
    }

    /// The line stays a moment to show how it went.
    private func leave(matched: Bool) {
        let end = StrokeEnd(points: stroke, matched: matched)
        state.ending = end
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in if self?.state.ending == end { self?.state.ending = nil } }
    }

    private func flash(_ text: String, from side: Double = 0) {
        state.messageFrom = side
        state.message = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in if self?.state.message == text { self?.state.message = nil } }
    }
}

/// Appends a line to ~/Library/Logs/ASAP.log.
func diag(_ line: String) {
    let url = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/ASAP.log")
    let data = Data("\(Date()) \(line)\n".utf8)
    if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(data); try? h.close() } else { try? data.write(to: url) }
}
