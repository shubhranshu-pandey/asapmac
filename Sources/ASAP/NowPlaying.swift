import AppKit

/// Local, newline-delimited Now Playing updates from the Homebrew media-control tool.
struct PlaybackEvent: Decodable {
    struct Item: Decodable {
        let title, artist, album, bundleIdentifier, mediaType: String?
        let playing: Bool?
        let artworkData: Data?

        var track: Track? {
            guard let title, !title.isEmpty, mediaType?.lowercased().contains("video") != true else { return nil }
            let id = [bundleIdentifier ?? "", title, artist ?? "", album ?? ""].joined(separator: "\u{1f}")
            return Track(id: id, title: title, artist: artist ?? "", art: nil)
        }
    }
    let payload: Item
}

final class NowPlaying {
    private let path: String
    private let stream = Process()
    private let commands = DispatchQueue(label: "ASAP.music.transport")

    init?(receive: @escaping (PlaybackEvent.Item?) -> Void) {
        guard let executable = ["/opt/homebrew/bin/media-control", "/usr/local/bin/media-control"]
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil }
        path = executable
        let pipe = Pipe()
        stream.executableURL = URL(fileURLWithPath: path)
        stream.arguments = ["stream", "--no-diff"]
        stream.standardOutput = pipe
        stream.standardError = FileHandle.nullDevice
        do { try stream.run() } catch { return nil }
        DispatchQueue.global(qos: .utility).async {
            var buffer = Data()
            let decoder = JSONDecoder()
            while true {
                let chunk = pipe.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let end = buffer.firstIndex(of: 10) {
                    let line = buffer[..<end]
                    if let event = try? decoder.decode(PlaybackEvent.self, from: line) {
                        DispatchQueue.main.async { receive(event.payload) }
                    }
                    buffer.removeSubrange(...end)
                }
            }
            DispatchQueue.main.async { receive(nil) }
        }
    }

    deinit { if stream.isRunning { stream.terminate() } }

    func send(_ command: String) {
        commands.async { [path] in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = [command]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if p.isRunning { p.terminate() } }
            p.waitUntilExit()
        }
    }
}
