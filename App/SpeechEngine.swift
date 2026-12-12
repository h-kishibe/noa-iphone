import Foundation
import AVFoundation

/// Collects the float samples a synthesis passes to its audio callback.
final class SampleBox {
    var samples: [Float] = []
    func append(_ pointer: UnsafePointer<Float>, count: Int) {
        samples.append(contentsOf: UnsafeBufferPointer(start: pointer, count: count))
    }
}

/// The speech_audio_callback: appends each piece of audio to the SampleBox
/// handed over as user_data. Must stay a free function so Swift can pass it
/// where the C API takes a function pointer.
func noaAudioCallback(_ samples: UnsafePointer<Float>?, _ count: Int,
                      _ userData: UnsafeMutableRawPointer?) -> Int32 {
    guard let samples = samples, let userData = userData else { return 0 }
    let box = Unmanaged<SampleBox>.fromOpaque(userData).takeUnretainedValue()
    box.append(samples, count: count)
    return 0
}

/// Owns the model file, the imported voice file, the loaded speech_model
/// and playback. All libspeech calls run on a background queue; the model
/// stays loaded for the life of the app (on Metal a process must not exit
/// with a model loaded, and an app does not exit by itself).
final class SpeechEngine: NSObject, ObservableObject {
    @Published var modelReady = false
    @Published var voiceReady = false
    @Published var downloading = false
    @Published var downloadProgress = 0.0
    @Published var speaking = false
    @Published var statusMessage = ""
    @Published var lastError: String?

    static let modelFileName = "irodori-mf-q8_0.gguf"
    static let voiceFileName = "noa.voice.gguf"
    static let modelURL = URL(string:
        "https://huggingface.co/sakasegawa/Irodori-TTS-v5-Small-MF-GGUF/resolve/main/Irodori-TTS-1.3B-MF-v5-Q8_0.gguf")!

    private var model: OpaquePointer?
    private var player: AVAudioPlayer?
    private var downloadSession: URLSession?

    private var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    var modelPath: URL { documents.appendingPathComponent(Self.modelFileName) }
    var voicePath: URL { documents.appendingPathComponent(Self.voiceFileName) }

    override init() {
        super.init()
        refresh()
    }

    func refresh() {
        let fm = FileManager.default
        if let size = try? fm.attributesOfItem(atPath: modelPath.path)[.size] as? Int,
           size > 1_000_000_000 {
            modelReady = true
        } else {
            modelReady = false
        }
        voiceReady = fm.fileExists(atPath: voicePath.path)
    }

    // MARK: - Model download

    func downloadModel() {
        guard !downloading else { return }
        downloading = true
        lastError = nil
        statusMessage = "モデルをダウンロードしています"
        let config = URLSessionConfiguration.default
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        downloadSession = session
        session.downloadTask(with: Self.modelURL).resume()
    }

    // MARK: - Voice import

    /// Copies the picked .voice.gguf into the app's documents.
    func importVoice(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            if FileManager.default.fileExists(atPath: voicePath.path) {
                try FileManager.default.removeItem(at: voicePath)
            }
            try FileManager.default.copyItem(at: url, to: voicePath)
            // A new voice must not ride on a model that added the old one.
            if let loaded = model {
                speech_model_free(loaded)
                model = nil
            }
            refresh()
            statusMessage = "声ファイルを取り込みました"
            lastError = nil
        } catch {
            lastError = "声ファイルの取り込みに失敗しました: \(error.localizedDescription)"
        }
    }

    // MARK: - Synthesis

    func speak(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, modelReady, voiceReady, !speaking else { return }
        speaking = true
        lastError = nil
        statusMessage = "読み上げの準備をしています"
        let modelFile = modelPath
        let voiceFile = voicePath
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            do {
                let wav = try self.synthesize(text: trimmed, modelFile: modelFile, voiceFile: voiceFile)
                DispatchQueue.main.async {
                    self.play(wav: wav)
                    self.speaking = false
                    self.statusMessage = "再生中"
                }
            } catch {
                DispatchQueue.main.async {
                    self.speaking = false
                    self.lastError = "\(error)"
                    self.statusMessage = ""
                }
            }
        }
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    private func lastSpeechError(_ what: String) -> Failure {
        if let message = speech_last_error() {
            return Failure(description: "\(what): \(String(cString: message))")
        }
        return Failure(description: what)
    }

    /// Loads the model on first use, adds the voice, speaks the text and
    /// returns a WAV file holding the speech.
    private func synthesize(text: String, modelFile: URL, voiceFile: URL) throws -> URL {
        if model == nil {
            var loaded: OpaquePointer?
            let status = modelFile.path.withCString { path in
                speech_model_load(path, nil, &loaded)
            }
            guard status.rawValue == 0, let loaded = loaded else {
                throw lastSpeechError("モデルの読み込みに失敗しました")
            }
            let added = voiceFile.path.withCString { path in
                speech_voice_add(loaded, "noa", path)
            }
            guard added.rawValue == 0 else {
                speech_model_free(loaded)
                throw lastSpeechError("声ファイルの読み込みに失敗しました")
            }
            model = loaded
        }
        guard let model = model else {
            throw Failure(description: "モデルが読み込まれていません")
        }

        var sampleRate: Int32 = 48000
        var info: OpaquePointer?
        if speech_model_get_info(model, &info).rawValue == 0, let info = info {
            sampleRate = speech_model_info_sample_rate(info)
            speech_model_info_free(info)
        }

        var request: OpaquePointer?
        guard speech_request_new(model, &request).rawValue == 0, let request = request else {
            throw lastSpeechError("リクエストの作成に失敗しました")
        }
        defer { speech_request_free(request) }

        let setText = text.withCString { speech_request_set_text(request, $0) }
        guard setText.rawValue == 0 else { throw lastSpeechError("テキストの設定に失敗しました") }

        var voiceOption = speech_option(rawValue: 0)
        let found = "voice".withCString { speech_option_from_name($0, &voiceOption) }
        guard found.rawValue == 0 else { throw Failure(description: "voice オプションが見つかりません") }
        let setVoice = "noa".withCString { speech_request_set_string(request, voiceOption, $0) }
        guard setVoice.rawValue == 0 else { throw lastSpeechError("声の設定に失敗しました") }

        let box = SampleBox()
        let boxPointer = Unmanaged.passUnretained(box).toOpaque()
        let status = speech_synthesize(request, noaAudioCallback, boxPointer)
        guard status.rawValue == 0 else { throw lastSpeechError("読み上げに失敗しました") }
        guard !box.samples.isEmpty else {
            throw Failure(description: "音声が生成されませんでした")
        }

        let out = documents.appendingPathComponent("last-utterance.wav")
        try writeWAV(samples: box.samples, sampleRate: Int(sampleRate), to: out)
        return out
    }

    private func writeWAV(samples: [Float], sampleRate: Int, to url: URL) throws {
        var data = Data()
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = UInt32(sampleRate) * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let dataSize = UInt32(samples.count) * UInt32(blockAlign)
        func append<T: FixedWidthInteger>(_ value: T) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: [UInt8]("RIFF".utf8))
        append(UInt32(36) + dataSize)
        data.append(contentsOf: [UInt8]("WAVE".utf8))
        data.append(contentsOf: [UInt8]("fmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(channels)
        append(UInt32(sampleRate))
        append(byteRate)
        append(blockAlign)
        append(bitsPerSample)
        data.append(contentsOf: [UInt8]("data".utf8))
        append(dataSize)
        for sample in samples {
            let clamped = max(-1.0, min(1.0, sample))
            append(Int16(clamped * 32767.0))
        }
        try data.write(to: url, options: .atomic)
    }

    private func play(wav: URL) {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback)
            try AVAudioSession.sharedInstance().setActive(true)
            player = try AVAudioPlayer(contentsOf: wav)
            player?.play()
        } catch {
            lastError = "再生に失敗しました: \(error.localizedDescription)"
        }
    }
}

// MARK: - URLSessionDownloadDelegate

extension SpeechEngine: URLSessionDownloadDelegate {
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        let progress = totalBytesExpectedToWrite > 0
            ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : 0
        DispatchQueue.main.async { self.downloadProgress = progress }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        do {
            if FileManager.default.fileExists(atPath: modelPath.path) {
                try FileManager.default.removeItem(at: modelPath)
            }
            try FileManager.default.moveItem(at: location, to: modelPath)
            DispatchQueue.main.async {
                self.downloading = false
                self.statusMessage = "モデルの準備ができました"
                self.refresh()
            }
        } catch {
            DispatchQueue.main.async {
                self.downloading = false
                self.lastError = "モデルの保存に失敗しました: \(error.localizedDescription)"
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        guard let error = error else { return }
        DispatchQueue.main.async {
            self.downloading = false
            self.lastError = "ダウンロードに失敗しました: \(error.localizedDescription)"
        }
    }
}
