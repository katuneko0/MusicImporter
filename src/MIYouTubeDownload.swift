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
        try await stream.waitUntilAvailable()

        let observer = AudioProgress { fraction in progress(displayTitle, fraction) }
        let session = URLSession(configuration: .ephemeral, delegate: observer, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (temporary, response) = try await session.download(from: stream.url)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              ["audio/mp4", "audio/x-m4a", "application/octet-stream"].contains(response.mimeType ?? "") else {
            throw YouTubeKitError.videoUnavailable
        }
        try Task.checkCancellation()
        let artwork = await thumbnail(from: metadata?.thumbnail?.url)
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(UUID().uuidString + ".m4a")
        try FileManager.default.moveItem(at: temporary, to: destination)
        return (destination, displayTitle, artwork)
    }

    private static func thumbnail(from url: URL?) async -> Data? {
        guard let url, url.scheme == "https", url.host?.hasSuffix(".ytimg.com") == true,
              let (data, response) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 8)),
              (response as? HTTPURLResponse)?.statusCode == 200,
              response.mimeType?.hasPrefix("image/") == true else { return nil }
        return data
    }
}

private final class AudioProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let update: (Float) -> Void
    private var observation: NSKeyValueObservation?
    private var lastPercent = -1

    init(update: @escaping (Float) -> Void) {
        self.update = update
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        // Async downloads use a completion handler, which suppresses didWriteData.
        observation = task.progress.observe(\.fractionCompleted, options: [.new]) { [weak self] progress, _ in
            guard !progress.isIndeterminate else { return }
            let fraction = Float(progress.fractionCompleted)
            DispatchQueue.main.async {
                guard let self else { return }
                let percent = Int(fraction * 100)
                guard percent > self.lastPercent else { return }
                self.lastPercent = percent
                self.update(fraction)
            }
        }
    }
}
