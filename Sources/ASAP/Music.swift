import AppKit
import SwiftUI

/// Follow macOS Now Playing, retaining the native Spotify integration as a fallback.
@Observable final class Music {
    private(set) var reel = Reel()
    private(set) var playing = false
    private(set) var problem: String?
    private(set) var covers: [URL: NSImage] = [:]
    private(set) var open = false
    @ObservationIgnored private(set) var sounding = false        // Spotify last said it was playing
    @ObservationIgnored private let card = NotchPanel(size: CGSize(width: 460, height: 215), fitted: true)
    @ObservationIgnored private var pending: DispatchWorkItem?
    @ObservationIgnored private var allowed = false              // macOS lets us control Spotify
    @ObservationIgnored private var asking: Process?             // the permission question, one at a time
    @ObservationIgnored private var denied = false               // macOS said no: the media keys do the work
    @ObservationIgnored private var queued: String?              // a play or skip waiting for the permission
    @ObservationIgnored private var tries = 0                    // reads left while a just opened Spotify gets ready
    @ObservationIgnored private var seeded = false               // recently played was fetched since the cards opened
    @ObservationIgnored private var skip = (way: 0, guessed: false)
    @ObservationIgnored private var quiet = Date.distantPast     // our own skips are still landing
    @ObservationIgnored private var loading: Set<URL> = []

    private static let spotify = "com.spotify.client"

    private var system: NowPlaying?
    private var source: String?
    private var artwork: [String: NSImage] = [:]
    private var lastArtwork: Data?

    func image(at offset: Int) -> NSImage? {
        guard let t = reel[offset] else { return nil }
        return artwork[t.id] ?? t.art.flatMap { covers[$0] }
    }

    private func update(_ item: PlaybackEvent.Item?) {
        if item == nil { system = nil }
        guard let item, let track = item.track else {
            sounding = false
            playing = false
            source = nil
            reel = Reel()
            artwork.removeAll()
            lastArtwork = nil
            skip = (0, false)
            problem = "Nothing playing"
            if system == nil && open && running { connect() }
            return
        }
        if item.bundleIdentifier != source {
            source = item.bundleIdentifier
            reel = Reel()
            seeded = false
            artwork.removeAll()
            lastArtwork = nil
            skip = (0, false)
        }
        problem = nil
        playing = item.playing ?? false
        sounding = playing
        let changed = reel.current?.id != track.id
        if changed || lastArtwork != item.artworkData {
            lastArtwork = item.artworkData
            if let data = item.artworkData, let image = NSImage(data: data) { artwork[track.id] = image }
        }
        guard changed else { return }
        withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .smooth(duration: 0.3)) {
            reel.move(to: track, skipped: skip.way)
        }
        skip = (0, false)
        let visible = Set((-3...3).compactMap { reel[$0]?.id })
        artwork = artwork.filter { visible.contains($0.key) }
        if open && source == Self.spotify { fetchQueue(track) }
    }

    init() {
        system = NowPlaying { [weak self] in self?.update($0) }
        // Songs changed from anywhere else, noted with the cards closed too, so the songs before are there on opening.
        DistributedNotificationCenter.default().addObserver(forName: .init("com.spotify.client.PlaybackStateChanged"), object: nil, queue: .main) { [weak self] note in
            // "Stopped" also comes as Spotify quits, and talking to it then would launch it again.
            guard let self, self.system == nil else { return }
            let player = note.userInfo?["Player State"] as? String
            sounding = player == "Playing"
            guard player != "Stopped", Date() > quiet else { return }
            if allowed { refresh(after: 0.2) } else if open { authorize() }
        }
    }

    func toggle() {
        if open { close(); return }
        open = true
        seeded = false
        show()
        tries = 0
        if system != nil {
            if source == Self.spotify, let track = reel.current { fetchQueue(track) }
        } else if running { connect() }
        else { problem = "Install media-control for song info" }
    }

    var running: Bool { system != nil ? reel.current != nil : !NSRunningApplication.runningApplications(withBundleIdentifier: Music.spotify).isEmpty }

    private func connect() {
        problem = allowed ? nil : "Connecting to Spotify…"
        asking?.terminate()   // opening again is a fresh try, not another wait on the old one
        asking = nil
        authorize()
    }

    func control(_ action: ActionSpec) -> Bool {
        if system != nil {
            if action == .playPause { playPause() } else { step(action == .next ? 1 : -1) }
            return true
        }
        guard running else { return false }
        let command = switch action {
        case .next: "next track"
        case .previous: "set player position to 0\nprevious track"   // "previous track" alone restarts the song
        default: "playpause"
        }
        guard allowed else {
            if !denied { queued = command }
            authorize()
            return !denied
        }
        if !open || problem != nil { tell(command) }
        else if action == .next { step(1) }
        else if action == .previous { step(-1) }
        else { playPause() }
        return true
    }

    /// macOS asks the first time and waits for the answer. Asked from a child process, which counts as ASAP:
    /// the call that only asks (AEDeterminePermissionToAutomateTarget) can stay unanswered for good.
    private func authorize() {
        guard asking == nil else { return }
        let child = Process(), errors = Pipe()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        child.arguments = ["-e", "tell application id \"\(Music.spotify)\" to get player state"]
        child.standardOutput = FileHandle.nullDevice
        child.standardError = errors
        child.terminationHandler = { [weak self] child in
            let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            DispatchQueue.main.async {
                guard let self, self.asking === child else { return }   // replaced by a newer try
                self.asking = nil
                self.problem = Music.verdict(status: child.terminationStatus, errors: text)
                self.allowed = self.problem == nil
                self.denied = self.problem == Music.allowHint
                if self.allowed, let command = self.queued { self.tell(command) }
                self.queued = nil
                if self.allowed { self.refresh(after: 0) } else { diag("spotify permission: \(child.terminationStatus) \(text)") }
            }
        }
        do { try child.run() } catch { problem = "Could not reach Spotify"; return }
        asking = child
        // Still waiting: say where the switch is, but leave time to answer the question macOS may be showing.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if self?.asking === child { self?.problem = Music.allowHint }
        }
        // Never answered: give up, so that opening the cards again asks again.
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { if child.isRunning { child.terminate() } }
    }

    private static let allowHint = "Allow ASAP to control Spotify under System Settings › Privacy & Security › Automation"

    /// What to show after asking Spotify for its state, or nil when it answered. -1743 is macOS saying no.
    static func verdict(status: Int32, errors: String) -> String? {
        if status == 0 { return nil }
        return errors.contains("-1743") ? allowHint : "Spotify did not answer. Close the cards and open them to try again."
    }

    func close() {
        guard open else { return }
        open = false
        pending?.cancel()
        card.hide()
    }

    func contains(_ p: NSPoint) -> Bool { card.contains(p) }

    /// Out of the way for a screenshot, and back.
    func setHidden(_ hidden: Bool) {
        guard open else { return }
        hidden ? card.hide() : show()
    }

    /// One song on (1) or back (-1).
    func finishScrub() {
        if let system { system.send("play") }
        else if allowed && running && !playing { tell("play") }
    }

    func step(_ d: Int) {
        if let system {
            skip = (d, false)
            system.send(d > 0 ? "next-track" : "previous-track")
            return
        }
        if !running { Actions.perform(d > 0 ? .next : .previous); return }
        guard open, problem == nil else { return }
        // "previous track" alone restarts a song that is under way.
        tell(d > 0 ? "next track" : "set player position to 0\nprevious track")
        // A song we know slides in at once and is confirmed after the last step of a run; an unknown one is read right away.
        let known = reel[d] != nil
        skip = (d, known)
        withAnimation(.snappy) { reel.step(d) }
        loadCovers()
        quiet = Date().addingTimeInterval(known ? 0.8 : 0)
        refresh(after: known ? 0.8 : 0.3)
    }

    func playPause() {
        if let system { system.send("toggle-play-pause"); return }
        if !running { Actions.perform(.playPause); return }
        guard open, problem == nil else { return }
        tell("playpause")
        playing.toggle()
        refresh(after: 0.8)
    }

    @discardableResult private func tell(_ command: String) -> NSAppleEventDescriptor? {
        // A bare "tell" would launch a Spotify that was quit.
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: Music.spotify).isEmpty else { problem = "Open Spotify first"; return nil }
        return NSAppleScript(source: "with timeout of 1 seconds\ntell application \"Spotify\"\n\(command)\nend tell\nend timeout")?.executeAndReturnError(nil)
    }

    private func refresh(after delay: Double) {
        guard allowed else { return }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.read() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func read() {
        guard let d = tell("set t to current track\nreturn {id of t, name of t, artist of t, artwork url of t, player state is playing}"),
              d.numberOfItems == 5, let id = d.atIndex(1)?.stringValue else {
            if tries > 0 { tries -= 1; refresh(after: 1) }
            else if problem == nil { problem = "Nothing is playing in Spotify" }
            return
        }
        problem = nil
        playing = d.atIndex(5)?.booleanValue ?? false
        let track = Track(id: id, title: d.atIndex(2)?.stringValue ?? "", artist: d.atIndex(3)?.stringValue ?? "",
                          art: d.atIndex(4)?.stringValue.flatMap(URL.init(string:)))
        withAnimation(.snappy) { reel.move(to: track, skipped: skip.way, guessed: skip.guessed) }
        skip = (0, false)
        guard open else { return }
        fetchQueue(track)
    }

    private func fetchQueue(_ track: Track) {
        loadCovers()
        Task { @MainActor in
            guard SpotifyWeb.shared.connected else { return }
            do {
                if !seeded {
                    seeded = true
                    let recent = try await SpotifyWeb.shared.recent()
                    guard reel.current?.id == track.id else { return }
                    reel.seed(recent)
                }
                let queue = try await SpotifyWeb.shared.queue(current: track)
                // Spotify moved on while we asked: the queue belongs to another song.
                if let queue, reel.current?.id == track.id { reel.next = queue }
                loadCovers()
            } catch { diag("spotify web: \(error)") }
        }
    }

    private func loadCovers() {
        for url in (-3...4).compactMap({ reel[$0]?.art }) where covers[url] == nil && !loading.contains(url) {
            loading.insert(url)
            Task { @MainActor in
                if let data = try? await URLSession.shared.data(from: url).0 { covers[url] = NSImage(data: data) }
                loading.remove(url)
            }
        }
    }

    private func show() { card.show { MusicView(music: self) } }
}

struct MusicView: View {
    var music: Music

    var body: some View {
        VStack(spacing: 15) {
            pill
            ZStack {
                // Keyed by place in the run of songs, so cards slide across instead of swapping pictures.
                ForEach((-2...2).map { music.reel.position + $0 }, id: \.self) { key in
                    card(key - music.reel.position)
                }
            }
            .frame(width: 416, height: 154)
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var pill: some View {
        HStack(spacing: 8) {
            if let t = music.reel.current, music.problem == nil {
                SongTicker(track: t, playing: music.playing).id(t.id)
            } else {
                Text(music.problem ?? "Nothing playing").font(.system(size: 13)).lineLimit(2)
                    .frame(width: 242, alignment: .leading)
            }
            Divider().frame(height: 16).overlay(.white.opacity(0.25))
            transport("backward.fill", "Previous") { music.step(-1) }
            transport(music.playing ? "pause.fill" : "play.fill", music.playing ? "Pause" : "Play") { music.playPause() }
            transport("forward.fill", "Next") { music.step(1) }
        }
        .font(.system(size: 15, weight: .medium))
        .foregroundStyle(.white)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.black, in: Capsule())
        .frame(maxWidth: 416)
    }

    private func transport(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func card(_ offset: Int) -> some View {
        let side = Double(offset.signum()), far = Double(abs(offset))
        return ZStack {
            if let image = music.image(at: offset) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                LinearGradient(colors: [Color(white: 0.21), Color(white: 0.055)], startPoint: .topLeading, endPoint: .bottomTrailing)
                if let t = music.reel[offset] {
                    VStack(spacing: 10) {
                        Image(systemName: "music.note").font(.title)
                        Text(t.title).font(.headline).multilineTextAlignment(.center).lineLimit(3)
                        Text(t.artist).font(.caption).opacity(0.72).lineLimit(1)
                    }.foregroundStyle(.white).padding(10)
                } else {
                    Image(systemName: offset == 0 ? "music.note" : offset < 0 ? "backward.fill" : "forward.fill")
                        .font(.title).foregroundStyle(.white.opacity(0.45))
                }
            }
        }
        .frame(width: 154, height: 154)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.14)))
        .onTapGesture { if offset == 0 { music.playPause() } else { music.step(offset.signum()) } }
        .brightness(-0.08 * far)
        .rotation3DEffect(.degrees(-62 * side), axis: (x: 0, y: 1, z: 0), perspective: 0.35)
        .scaleEffect(offset == 0 ? 1 : 0.92 - 0.05 * far)
        .offset(x: offset == 0 ? 0 : side * (68 + 37 * far))
        .zIndex(-far)
    }
}

private struct SongTicker: View {
    let track: Track
    let playing: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var accumulated: TimeInterval = 0
    @State private var start = Date()
    @State private var width: CGFloat = 0

    private var label: Text {
        Text(track.title) + Text(track.artist.isEmpty ? "" : "  ·  " + track.artist).foregroundColor(.white.opacity(0.68))
    }

    var body: some View {
        let moving = playing && !still
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !moving)) { tick in
            let elapsed = accumulated + (moving ? max(0, tick.date.timeIntervalSince(start)) : 0)
            let period = max(width + 36, 242)
            let shift = (CGFloat(elapsed) * 28).truncatingRemainder(dividingBy: period)
            if still {
                label.lineLimit(1)
            } else {
                HStack(spacing: 0) {
                    label.fixedSize().background(GeometryReader { proxy in
                        Color.clear.onAppear { width = proxy.size.width }
                    }).frame(width: period, alignment: .leading)
                    label.fixedSize()
                }
                .fixedSize()
                .offset(x: -shift)
            }
        }
        .frame(width: 242, height: 24, alignment: .leading)
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .onChange(of: moving) { _, value in
            if value { start = Date() }
            else { accumulated += max(0, Date().timeIntervalSince(start)) }
        }
    }
}
