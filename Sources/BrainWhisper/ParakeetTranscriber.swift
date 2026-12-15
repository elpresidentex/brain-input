import BrainCore
import FluidAudio
import CoreML
import Foundation

/// A speech model that is loaded once and then transcribes 16 kHz mono samples.
public protocol LocalSpeechModel: Transcriber {
    func load() async throws
    func unload() async
}

extension WhisperTranscriber: LocalSpeechModel {}

public enum ParakeetError: Error { case modelMissing(String) }

/// NVIDIA Parakeet TDT 0.6B v3 (25 European languages, German and English included) on the Neural Engine
/// through FluidAudio. Several times faster than whisper large-v3-turbo. The model files live in FluidAudio's own
/// cache folder; `download` fetches them on first run.
public actor ParakeetTranscriber: LocalSpeechModel {
    public static let modelName = "parakeet-tdt-0.6b-v3"
    /// Parakeet v3 post-trained by Moondream (FluidAudio `.ultra`, 640 MB). Same languages and contract as v3.
    public static let ultraName = "parakeet-ultra"
    public static let names = [modelName, ultraName]
    private var manager: AsrManager?
    private let version: AsrModelVersion

    public init(name: String = modelName) { version = Self.version(for: name) }

    static func version(for name: String) -> AsrModelVersion { name == ultraName ? .ultra : .v3 }

    /// Where the conformer encoder runs. The Neural Engine is 2.5x faster than the GPU on long audio (a 142 s clip:
    /// 2.2 s vs 5.6 s with v3, 2.5 s vs 35.1 s with Ultra, M1), but Core ML must first compile the encoder for it, which
    /// takes 40-50 s or more at full CPU and happens again after every new app binary. So by default (`auto`) the model
    /// loads on the GPU and is usable at once, the Neural Engine build compiles in the background, and the engine
    /// switches over between two calls once it is ready. `defaults write <bundle id> parakeetEncoder gpu` (or `ane`)
    /// pins one; BRAININPUT_ENCODER does the same for the CLI and tests.
    public enum EncoderMode: String, Sendable { case auto, gpu, ane }
    public static var encoderMode: EncoderMode {
        let raw = ProcessInfo.processInfo.environment["BRAININPUT_ENCODER"] ?? UserDefaults.standard.string(forKey: "parakeetEncoder")
        return raw.flatMap(EncoderMode.init(rawValue:)) ?? .auto
    }
    /// Called when the background Neural Engine build is in use, with how long it took. For the app's log.
    public var onSwitchedToNeuralEngine: (@Sendable (Int) -> Void)?
    public func setOnSwitchedToNeuralEngine(_ f: @escaping @Sendable (Int) -> Void) { onSwitchedToNeuralEngine = f }
    private var onNeuralEngine = false
    private var upgrade: Task<Void, Never>?

    public static var cacheDirectory: URL { cacheDirectory(for: modelName) }
    public static func cacheDirectory(for name: String) -> URL {
        let std = AsrModels.defaultCacheDirectory(for: version(for: name))
        guard ProcessInfo.processInfo.environment["BRAININPUT_SUPPORT"] != nil else { return std }
        return ModelLocator.modelsDir.appendingPathComponent(std.lastPathComponent)
    }
    public static var isInstalled: Bool { isInstalled(modelName) }
    public static func isInstalled(_ name: String) -> Bool { AsrModels.modelsExist(at: cacheDirectory(for: name), version: version(for: name)) }

    /// Fetches the model files (about 460 MB) unless they are already there. `progress` is 0...1, called on any queue.
    /// FluidAudio follows the download with a Neural Engine compile that can run for many minutes and that this app
    /// does not need before first use (see `encoderMode`), so this returns as soon as the files are complete and leaves that step behind.
    public static func download(_ name: String = modelName, progress: @escaping @Sendable (Double) -> Void) async throws {
        final class Flags: @unchecked Sendable { let lock = NSLock(); var filesDone = false; var result: Result<Void, Error>? }
        let flags = Flags()
        let dir = cacheDirectory(for: name), version = version(for: name)
        let task = Task.detached {
            do {
                try await AsrModels.download(to: dir, version: version, encoderPrecision: .int8) { p in
                    if case .compiling = p.phase { flags.lock.withLock { flags.filesDone = true }; progress(1) }
                    else { progress(min(p.fractionCompleted, 0.99)) }
                }
                flags.lock.withLock { flags.result = .success(()) }
            } catch { flags.lock.withLock { flags.result = .failure(error) } }
        }
        while true {
            let (filesDone, result) = flags.lock.withLock { (flags.filesDone, flags.result) }
            if let result { try result.get(); return }
            if filesDone, isInstalled(name) { task.cancel(); return }
            try await Task.sleep(for: .milliseconds(400))
        }
    }

    public static func remove(_ name: String = modelName) { try? FileManager.default.removeItem(at: cacheDirectory(for: name)) }

    private var name: String { version == .ultra ? Self.ultraName : Self.modelName }

    private func makeManager(_ units: MLComputeUnits) async throws -> AsrManager {
        let models = try await AsrModels.load(from: Self.cacheDirectory(for: name), configuration: nil, version: version, encoderPrecision: .int8,
                                              encoderComputeUnits: units)
        let m = AsrManager(config: .default)
        try await m.loadModels(models)
        return m
    }

    public func load() async throws {
        guard manager == nil else { return }
        guard Self.isInstalled(name) else { throw ParakeetError.modelMissing(Self.cacheDirectory(for: name).path) }
        let mode = Self.encoderMode
        // Compiled for this binary, model and macOS before: Core ML's cache makes the Neural Engine load take
        // about 0.2 s (the GPU version takes about 9 s and 900 MB), so skip the GPU step.
        if mode == .ane || (mode == .auto && UserDefaults.standard.string(forKey: Self.compiledKey) == compileStamp) {
            manager = try await makeManager(.cpuAndNeuralEngine); onNeuralEngine = true; return
        }
        manager = try await makeManager(.cpuAndGPU)
        onNeuralEngine = false
        if mode == .auto { startUpgrade() }
    }

    static let compiledKey = "parakeetCompiledFor"
    /// What a Neural Engine compile is valid for: this model, this app binary, this macOS.
    private var compileStamp: String {
        let exe = Bundle.main.executableURL.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date }
        return "\(name)|\(exe?.timeIntervalSince1970 ?? 0)|\(ProcessInfo.processInfo.operatingSystemVersionString)"
    }

    /// Builds the Neural Engine version next to the running GPU one, then swaps it in between two calls.
    /// A failure leaves the GPU version in place.
    private func startUpgrade() {
        guard upgrade == nil else { return }
        upgrade = Task(priority: .utility) {
            let t0 = Date()
            guard let ane = try? await makeManager(.cpuAndNeuralEngine), !Task.isCancelled else { return }
            await acquire()
            let old = manager
            if old != nil { manager = ane; onNeuralEngine = true }
            release()
            UserDefaults.standard.set(compileStamp, forKey: Self.compiledKey)
            if old != nil { await old?.cleanup(); onSwitchedToNeuralEngine?(msSince(t0)) } else { await ane.cleanup() }
        }
    }

    public func unload() async {
        upgrade?.cancel(); upgrade = nil
        await manager?.cleanup(); manager = nil; onNeuralEngine = false; vad = nil
    }

    // MARK: Silence trimming
    // Adapted from VoiceInk (GPL-3.0), FluidAudioTranscriptionService (2.27): Silero voice activity detection through
    // FluidAudio finds the speech, and only that goes to Parakeet. Long pauses can make the model write phrases nobody
    // said ("Thank you. Thank you."); trimming them also saves time on long files. Threshold 0.7 as in VoiceInk.
    // Off unless `defaults write <bundle id> trimSilence -bool true` or BRAININPUT_VAD=1; if detection fails,
    // the full audio is used. Unlike VoiceInk, word timings are mapped back to the original audio.
    public static var trimSilence: Bool {
        if let v = ProcessInfo.processInfo.environment["BRAININPUT_VAD"] { return v == "1" }
        return UserDefaults.standard.bool(forKey: "trimSilence")
    }
    private var vad: VadManager?

    private func speechSpans(_ samples: [Float]) async -> SpeechSpans? {
        guard Self.trimSilence, samples.count > 16_000 else { return nil }
        do {
            if vad == nil { vad = try await VadManager(config: VadConfig(defaultThreshold: 0.7)) }
            let segs = try await vad!.segmentSpeech(samples)
            return SpeechSpans(segs.map { $0.startSample(sampleRate: 16_000)..<$0.endSample(sampleRate: 16_000) })
        } catch {
            return nil
        }
    }

    // The actor is reentrant: at every `await` on FluidAudio's own actor another call may start. Without this gate a
    // second call (live preview, meeting chunk) stamped `startedAt` at once and its wait for the engine was booked as
    // inference, so the queue wait always read about 0. The gate also keeps calls in arrival order and stops two
    // concurrent first calls from loading the model twice.
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }
    private func release() { if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() } }

    public func transcribe(samples: [Float], prompt: String?) async throws -> Transcript {
        await acquire()
        defer { release() }
        var stats = TranscribeStats(); stats.engine = (version == .ultra ? "parakeet-ultra" : "parakeet") + (onNeuralEngine ? "/ane" : "/gpu"); stats.startedAt = Date()
        let wasLoaded = manager != nil
        let tLoad = Date()
        try await load()
        if !wasLoaded { stats.loadMs = msSince(tLoad) }
        guard let manager else { return Transcript(text: "", stats: stats) }
        guard AudioMath.rms(samples) > 0.0015 else { stats.silenceGated = true; return Transcript(text: "", stats: stats) }
        var audio = samples
        let spans = await speechSpans(samples)
        if let spans {
            if spans.ranges.isEmpty { stats.silenceGated = true; return Transcript(text: "", stats: stats) }
            audio = spans.join(samples)
        }
        if audio.count < 16_000 { audio += [Float](repeating: 0, count: 16_000 - audio.count) }   // the model wants at least 1 s
        stats.samples = audio.count
        let tRun = Date()
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let result = try await manager.transcribe(audio, decoderState: &state, language: nil)
        stats.inferenceMs = msSince(tRun)
        let tokens = result.tokenTimings?.map { t in
            spans.map { TimedToken(text: t.token, start: $0.originalTime(t.startTime), end: $0.originalTime(t.endTime)) }
                ?? TimedToken(text: t.token, start: t.startTime, end: t.endTime)
        }
        return Transcript(text: result.text.trimmingCharacters(in: .whitespacesAndNewlines), language: nil, stats: stats, tokens: tokens)
    }
}
