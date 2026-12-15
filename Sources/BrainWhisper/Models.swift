import BrainCore
import CryptoKit
import Foundation

/// A speech model the app can download and run. Everything runs on this Mac; the download is the only network use.
public struct SpeechModel: Identifiable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var summary: String
    public var sizeMB: Int
    public var recommended: Bool
    /// nil: fetched by FluidAudio from its own model repository.
    public var url: URL?
    /// SHA-256 of the file, as Hugging Face publishes it (`X-Linked-ETag`). A download that does not match is discarded.
    public var sha256: String? = nil
}

/// The models on offer, where they live, and how to fetch them.
public enum ModelLocator {
    public static var modelsDir: URL { BrainPaths.supportDir.appendingPathComponent("Models") }
    /// With a Core ML encoder (`<model>-encoder.mlmodelc`) beside a whisper model the encoder runs through Core ML;
    /// without one whisper.cpp falls back to Metal. BRAININPUT_COREML=0 forces Metal; the test suite does that.
    public static var useCoreML: Bool { ProcessInfo.processInfo.environment["BRAININPUT_COREML"] != "0" }
    public static let defaultModel = "ggml-large-v3-turbo-q5_0.bin"

    public static let catalog: [SpeechModel] = [
        SpeechModel(id: ParakeetTranscriber.modelName, name: "Parakeet v3",
                    summary: "Fastest. 25 European languages, including English, German, Spanish and French.",
                    sizeMB: 460, recommended: true, url: nil),
        SpeechModel(id: ParakeetTranscriber.ultraName, name: "Parakeet Ultra",
                    summary: "Parakeet v3 trained further by Moondream. Same languages and speed, a larger download.",
                    sizeMB: 640, recommended: false, url: nil),
        SpeechModel(id: defaultModel, name: "Whisper large-v3 turbo",
                    summary: "About 100 languages. Slower than Parakeet; pick it for languages Parakeet does not cover.",
                    sizeMB: 550, recommended: false,
                    url: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin"),
                    sha256: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"),
    ]

    public static func isInstalled(_ id: String) -> Bool {
        ParakeetTranscriber.names.contains(id) ? ParakeetTranscriber.isInstalled(id) : path(for: id) != nil
    }

    public static func path(for name: String = defaultModel) -> String? {
        let p = modelsDir.appendingPathComponent(name).path
        return FileManager.default.fileExists(atPath: p) ? p : nil
    }

    /// Installed models: Parakeet first, then every whisper file in the models folder (including ones put there by hand).
    public static func available() -> [String] {
        let whisper = ((try? FileManager.default.contentsOfDirectory(atPath: modelsDir.path)) ?? []).filter { $0.hasSuffix(".bin") }.sorted()
        return ParakeetTranscriber.names.filter { ParakeetTranscriber.isInstalled($0) } + whisper
    }

    public static func displayName(_ id: String) -> String { catalog.first { $0.id == id }?.name ?? id }

    /// Parakeet when installed (faster and as accurate for the languages it covers), else whisper.
    public static var preferredModel: String { ParakeetTranscriber.isInstalled ? ParakeetTranscriber.modelName : defaultModel }

    /// The engine for a model name from the settings.
    public static func makeTranscriber(for name: String) -> (any LocalSpeechModel)? {
        if ParakeetTranscriber.names.contains(name) { return ParakeetTranscriber.isInstalled(name) ? ParakeetTranscriber(name: name) : nil }
        return path(for: name).map { WhisperTranscriber(modelPath: $0) }
    }

    /// Downloads a catalog model. `progress` is 0...1 and may be called on any queue.
    /// Whisper files are written to `<id>.part` first: a download that stops (network, sleep, quit) picks up where it
    /// left off next time, and the finished file is checked against its SHA-256 before it is used. Same idea as
    /// VoiceInk's resumable, checksummed downloads (2.27); the code is new. Parakeet is fetched by FluidAudio.
    public static func download(_ model: SpeechModel, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let url = model.url else { try await ParakeetTranscriber.download(model.id, progress: progress); return }
        try FileManager.default.createDirectory(at: modelsDir, withIntermediateDirectories: true)
        let part = modelsDir.appendingPathComponent(model.id + ".part")
        try await ResumableDownload(url: url, to: part, progress: progress).run()
        if let want = model.sha256 {
            let got = try sha256(of: part)
            guard got == want else {
                try? FileManager.default.removeItem(at: part)
                throw NSError(domain: "BrainInput", code: 3, userInfo: [NSLocalizedDescriptionKey:
                    "The downloaded model is damaged (checksum mismatch) and was deleted. Please download it again."])
            }
        }
        let dst = modelsDir.appendingPathComponent(model.id)
        try? FileManager.default.removeItem(at: dst)
        try FileManager.default.moveItem(at: part, to: dst)
    }

    /// Bytes already on disk from an earlier, unfinished download of this model.
    public static func partialBytes(_ id: String) -> Int64 {
        let p = modelsDir.appendingPathComponent(id + ".part").path
        return ((try? FileManager.default.attributesOfItem(atPath: p))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    static func sha256(of url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url); defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try h.read(upToCount: 8 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func remove(_ id: String) {
        if ParakeetTranscriber.names.contains(id) { ParakeetTranscriber.remove(id); return }
        try? FileManager.default.removeItem(at: modelsDir.appendingPathComponent(id))
        try? FileManager.default.removeItem(at: modelsDir.appendingPathComponent(id + ".part"))
    }
}

/// One HTTP download appended to a `.part` file, continuing from its current size with a Range request.
/// A server that ignores the range (HTTP 200) restarts the file; 416 means the range is past the end, so it restarts too.
final class ResumableDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let url: URL, part: URL, progress: @Sendable (Double) -> Void
    private var handle: FileHandle?
    private var written: Int64 = 0, total: Int64 = 0
    private var continuation: CheckedContinuation<Void, Error>?
    private var failure: Error?
    private var restart = false

    init(url: URL, to part: URL, progress: @escaping @Sendable (Double) -> Void) { self.url = url; self.part = part; self.progress = progress }

    func run() async throws {
        for _ in 0..<2 {
            restart = false
            try await once()
            if !restart { return }
            try? FileManager.default.removeItem(at: part)
        }
    }

    private func once() async throws {
        if !FileManager.default.fileExists(atPath: part.path) { FileManager.default.createFile(atPath: part.path, contents: nil) }
        let h = try FileHandle(forWritingTo: part)
        written = Int64(try h.seekToEnd()); handle = h; failure = nil
        var req = URLRequest(url: url)
        if written > 0 { req.setValue("bytes=\(written)-", forHTTPHeaderField: "Range") }
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate(); try? h.close() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                continuation = c
                session.dataTask(with: req).resume()
            }
        } onCancel: { session.invalidateAndCancel() }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 206:
            total = written + max(0, response.expectedContentLength)
        case 200:
            if written > 0 { try? handle?.truncate(atOffset: 0); written = 0 }   // range ignored: start over
            total = max(0, response.expectedContentLength)
        case 416:
            restart = true; completionHandler(.cancel); return
        default:
            failure = NSError(domain: "BrainInput", code: 2, userInfo: [NSLocalizedDescriptionKey: "The model server answered with HTTP \(status)."])
            completionHandler(.cancel); return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do { try handle?.write(contentsOf: data) } catch { failure = error; dataTask.cancel(); return }
        written += Int64(data.count)
        if total > 0 { progress(Double(written) / Double(total)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let c = continuation; continuation = nil
        if restart { c?.resume(); return }
        if let e = failure ?? error { c?.resume(throwing: e) } else { c?.resume() }
    }
}
