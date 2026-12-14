// MusicImporter - YouTube audio for the pending track list (GPL-3.0).

import Foundation

// The standalone build packages YouTubeKit's resources with the app.
extension Bundle {
    static var module: Bundle { .main }
}

@objc(MIYouTubeDownload)
public final class MIYouTubeDownload: NSObject {
    private var task: Task<Void, Never>?

    static func videoID(from input: String) -> String? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard let url = URLComponents(string: text),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host?.lowercased(), url.user == nil, url.password == nil,
              url.port == nil else { return nil }

        let parts = url.path.split(separator: "/").map(String.init)
        let id: String?
        switch host {
        case "youtu.be", "www.youtu.be":
            id = parts.count == 1 ? parts.first : nil
        case "youtube.com", "www.youtube.com", "music.youtube.com", "m.youtube.com":
            if parts == ["watch"] {
                id = url.queryItems?.first(where: { $0.name == "v" })?.value
            } else if parts.count == 2, ["shorts", "embed", "live"].contains(parts[0]) {
                id = parts[1]
            } else {
                return nil
            }
        default:
            return nil
        }
        guard let id, id.utf8.count == 11,
              id.range(of: "^[a-zA-Z0-9_-]{11}$", options: .regularExpression) != nil else { return nil }
        return id
    }

    @MainActor @objc(startWithLink:directory:progress:completion:)
    public func start(link: String, directory: URL, progress: @escaping (String, Float) -> Void,
                      completion: @escaping (URL?, String?, Data?, String?) -> Void) {
        guard let id = Self.videoID(from: link) else {
            completion(nil, nil, nil, "YouTube の動画リンクを貼り付けてください。")
            return
        }
        task = Task {
            do {
                let audio = try await Self.fetch(id: id, directory: directory, progress: progress)
                if Task.isCancelled {
                    try? FileManager.default.removeItem(at: audio.url)
                    return
                }
                completion(audio.url, audio.title, audio.artwork, nil)
            } catch {
                guard !Task.isCancelled else { return }
                completion(nil, nil, nil, Self.message(for: error))
            }
        }
    }

    @MainActor @objc public func cancel() {
        task?.cancel()
    }

    private static func message(for error: Error) -> String {
        switch error {
        case is URLError:
            return "通信に失敗しました。接続を確認してもう一度お試しください。"
        case is CocoaError:
            return "音声を保存できませんでした。空き容量をご確認ください。"
        case YouTubeKitError.liveStreamError:
            return "配信中の動画には対応していません。"
        case YouTubeKitError.videoPrivate, YouTubeKitError.membersOnly, YouTubeKitError.videoAgeRestricted:
            return "視聴にログインが必要な動画は取得できません。"
        default:
            return "この動画の M4A 音声を取得できませんでした。公開中の動画かご確認ください。"
        }
    }

    static func fetch(id: String, directory: URL, progress: @escaping (String, Float) -> Void)
        async throws -> (url: URL, title: String, artwork: Data?) {
        let video = YouTube(videoID: id, methods: [.local])
        let streams = try await video.streams
        try Task.checkCancellation()
        // High-bitrate multichannel mixes are also labeled M4A. Prefer stereo AAC.
        let audio = streams.filterAudioOnly().filter { $0.fileExtension == .m4a && $0.isNativelyPlayable }
        guard let stream = audio.stream(withITag: 141) ?? audio.stream(withITag: 140) ?? audio.highestAudioBitrateStream(),
              stream.url.scheme == "https" else { throw YouTubeKitError.videoUnavailable }
        let metadata = try? await video.metadata
        let title = metadata?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let displayTitle = title.isEmpty ? id : title
        try Task.checkCancellation()
        await MainActor.run { progress(displayTitle, -1) }
        async let artwork = thumbnail(from: metadata?.thumbnail?.url)
        try await stream.waitUntilAvailable()

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(UUID().uuidString + ".m4a")
        do {
            try await AudioTransfer.download(stream.url, to: destination) { progress(displayTitle, $0) }
            let image = await artwork
            try Task.checkCancellation()
            return (destination, displayTitle, image)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    private static func thumbnail(from url: URL?) async -> Data? {
        guard let url, url.scheme == "https", url.host?.hasSuffix(".ytimg.com") == true,
              let (data, response) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 8)),
              (response as? HTTPURLResponse)?.statusCode == 200,
              response.mimeType?.hasPrefix("image/") == true else { return nil }
        return data
    }
}

enum AudioTransfer {
    private static let chunkSize = 512 * 1024
    private enum RangeError: Error { case unsupported }

    static func download(_ url: URL, to destination: URL, progress: @escaping (Float) -> Void) async throws {
        let observer = AudioProgress(update: progress)
        let session = URLSession(configuration: .ephemeral, delegate: observer, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            try await downloadParts(url, to: destination, using: session, observer: observer)
        } catch RangeError.unsupported {
            try Task.checkCancellation()
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            let (file, response) = try await session.download(from: url)
            defer { try? FileManager.default.removeItem(at: file) }
            try acceptFullFile(file, response: response, to: destination)
        }
    }

    private static func acceptFullFile(_ file: URL, response: URLResponse, to destination: URL) throws {
        guard (response as? HTTPURLResponse)?.statusCode == 200, isAudio(response),
              let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0,
              response.expectedContentLength < 0 || size == response.expectedContentLength else {
            throw YouTubeKitError.videoUnavailable
        }
        try FileManager.default.moveItem(at: file, to: destination)
    }

    private static func isAudio(_ response: URLResponse) -> Bool {
        ["audio/mp4", "audio/x-m4a", "application/octet-stream"].contains(response.mimeType ?? "")
    }

    private static func request(_ url: URL, offset: Int, count: Int) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("bytes=\(offset)-\(offset + count - 1)", forHTTPHeaderField: "Range")
        return request
    }

    private static func validate(_ response: URLResponse, offset: Int, count: Int, total: Int) throws {
        let expected = "bytes \(offset)-\(offset + count - 1)/\(total)"
        guard let http = response as? HTTPURLResponse, http.statusCode == 206, isAudio(http),
              http.value(forHTTPHeaderField: "Content-Range") == expected else {
            throw RangeError.unsupported
        }
    }

    private static func downloadParts(_ url: URL, to destination: URL, using session: URLSession,
                                      observer: AudioProgress) async throws {
        // Probe with useful audio bytes. A server that ignores Range already sent the whole file.
        let (first, response) = try await session.download(for: request(url, offset: 0, count: chunkSize))
        defer { try? FileManager.default.removeItem(at: first) }
        guard let http = response as? HTTPURLResponse else { throw YouTubeKitError.videoUnavailable }
        if http.statusCode == 200 {
            try acceptFullFile(first, response: response, to: destination)
            return
        }
        guard let header = http.value(forHTTPHeaderField: "Content-Range"),
              let length = header.split(separator: "/").last, let total = Int(length), total > 0 else {
            throw RangeError.unsupported
        }
        let firstSize = min(chunkSize, total)
        try validate(http, offset: 0, count: firstSize, total: total)
        guard try first.resourceValues(forKeys: [.fileSizeKey]).fileSize == firstSize else { throw RangeError.unsupported }
        try FileManager.default.moveItem(at: first, to: destination)
        await observer.report(Float(firstSize) / Float(total))
        guard total > firstSize else { return }

        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            var next = firstSize
            var completed = firstSize
            while completed < total {
                try Task.checkCancellation()
                // Schedule at most four chunks ahead. Only the parent writes to the file.
                while next < total && next - completed < 4 * chunkSize {
                    let offset = next
                    let count = min(chunkSize, total - offset)
                    next += count
                    group.addTask {
                        let (file, response) = try await session.download(for: request(url, offset: offset, count: count))
                        defer { try? FileManager.default.removeItem(at: file) }
                        try validate(response, offset: offset, count: count, total: total)
                        guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == count else { throw RangeError.unsupported }
                        return (offset, try Data(contentsOf: file))
                    }
                }
                guard let (offset, data) = try await group.next() else { throw RangeError.unsupported }
                try output.seek(toOffset: UInt64(offset))
                try output.write(contentsOf: data)
                completed += data.count
                let fraction = Float(completed) / Float(total)
                await observer.report(fraction)
            }
        }
    }
}

private final class AudioProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let update: (Float) -> Void
    private var observation: NSKeyValueObservation?
    private var lastPercent = -1

    init(update: @escaping (Float) -> Void) {
        self.update = update
    }

    @MainActor func report(_ fraction: Float) {
        let percent = Int(fraction * 100)
        guard percent > lastPercent else { return }
        lastPercent = percent
        update(fraction)
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        // Async downloads use a completion handler, which suppresses didWriteData.
        // A partial response contributes to the aggregate reported by AudioTransfer.
        if let range = task.originalRequest?.value(forHTTPHeaderField: "Range"), !range.hasPrefix("bytes=0-") { return }
        observation = task.progress.observe(\.fractionCompleted, options: [.new]) { [weak self, weak task] progress, _ in
            guard !progress.isIndeterminate, (task?.response as? HTTPURLResponse)?.statusCode == 200 else { return }
            let fraction = Float(progress.fractionCompleted)
            DispatchQueue.main.async { self?.report(fraction) }
        }
    }
}
