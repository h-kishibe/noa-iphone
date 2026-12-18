import Foundation
import AVFoundation
import UIKit
import IrodoriTTSV5

/// Core ML 版の読み上げエンジン。
///
/// モデル（Irodori-TTS v5 Small MF INT8 が既定、DeNA PDD2 が任意の高速版）は
/// IrodoriTTSV5 パッケージの IrodoriV5ModelStore で端末へダウンロードし、
/// Application Support に置く。声の参照音声はリポジトリにもアプリにも
/// 含めず、初回にファイル取り込み UI から取り込んで同じ場所へ永続保存し、
/// 以後はそれを既定の声として使う。
@MainActor
final class SpeechEngine: ObservableObject {
    @Published var mfInstalled = false
    @Published var pdd2Installed = false
    @Published var activeKind: IrodoriV5ModelKind?
    @Published var loaded = false
    @Published var voiceReady = false
    /// 実行中の作業の表示。nil なら何も動いていない。
    @Published var busyText: String?
    @Published var downloadFraction: Double?
    @Published var downloadDetail = ""
    @Published var downloadingKind: IrodoriV5ModelKind?
    @Published var statusMessage = ""
    @Published var metricsText: String?
    @Published var hasClip = false
    @Published var lastError: String?
    /// 音声合成そのものが動いているか。ダウンロードやモデル読み込み中の
    /// `busy` とは別で、会話画面が「合成中は二重送信しない」判定に使う
    /// （読み込み中でも送信は受け付け、返事の読み上げだけ待たせるため）。
    @Published var isSynthesizing = false

    private let store: IrodoriV5ModelStore
    private let voiceDirectory: URL
    private var engine: IrodoriV5Engine?
    private var engineKind: IrodoriV5ModelKind?
    private var player: AVAudioPlayer?
    private var downloadTask: Task<Void, Never>?
    private var lastClipURL: URL?

    init() {
        let files = FileManager.default
        let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let root = support.appendingPathComponent("NoaTTS", isDirectory: true)
        voiceDirectory = root.appendingPathComponent("Voice", isDirectory: true)
        try? files.createDirectory(at: voiceDirectory, withIntermediateDirectories: true)
        store = IrodoriV5ModelStore(directory: root.appendingPathComponent("Downloads", isDirectory: true))
        refresh()
    }

    var busy: Bool { busyText != nil }

    static func name(of kind: IrodoriV5ModelKind) -> String {
        switch kind {
        case .mfInt8: return "MF INT8（標準）"
        case .pdd2: return "PDD2（高速）"
        case .mfFP16: return "MF FP16"
        }
    }

    func isInstalled(_ kind: IrodoriV5ModelKind) -> Bool {
        switch kind {
        case .mfInt8: return mfInstalled
        case .pdd2: return pdd2Installed
        case .mfFP16: return false
        }
    }

    func refresh() {
        mfInstalled = store.installed(.mfInt8) != nil
        pdd2Installed = store.installed(.pdd2) != nil
        voiceReady = voiceURL() != nil
        if let active = activeKind, isInstalled(active) {
            return
        }
        let saved = UserDefaults.standard.string(forKey: "activeModelKind")
        if let saved = saved, let kind = IrodoriV5ModelKind(rawValue: saved), isInstalled(kind) {
            activeKind = kind
        } else if mfInstalled {
            activeKind = .mfInt8
        } else if pdd2Installed {
            activeKind = .pdd2
        } else {
            activeKind = nil
        }
    }

    // MARK: - 声（参照音声）

    func voiceURL() -> URL? {
        let files = FileManager.default
        let items = (try? files.contentsOfDirectory(at: voiceDirectory,
                                                    includingPropertiesForKeys: nil)) ?? []
        return items.first { $0.lastPathComponent.hasPrefix("noa-voice") }
    }

    func importVoice(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let data = try Data(contentsOf: url)
            let files = FileManager.default
            // 古い声は消し、ファイル名は毎回変える（エンジン側の参照キャッシュに
            // 前の声が残らないように）。
            let old = (try? files.contentsOfDirectory(at: voiceDirectory,
                                                      includingPropertiesForKeys: nil)) ?? []
            for item in old { try? files.removeItem(at: item) }
            let ext = url.pathExtension.isEmpty ? "mp3" : url.pathExtension
            let stamp = Int(Date().timeIntervalSince1970)
            let destination = voiceDirectory.appendingPathComponent("noa-voice-\(stamp).\(ext)")
            try data.write(to: destination, options: .atomic)
            voiceReady = true
            lastError = nil
            statusMessage = "のあの声を取り込みました。次回からもこの声を使います。"
        } catch {
            lastError = "声の取り込みに失敗しました: \(error.localizedDescription)"
        }
    }

    // MARK: - モデルのダウンロード

    func download(_ kind: IrodoriV5ModelKind) {
        guard !busy, !isInstalled(kind) else { return }
        downloadingKind = kind
        downloadFraction = nil
        downloadDetail = ""
        lastError = nil
        busyText = "\(Self.name(of: kind)) をダウンロード中…（画面を開いたままにしてください）"
        UIApplication.shared.isIdleTimerDisabled = true
        downloadTask = Task { [self] in
            do {
                // MF INT8 が先に入っていれば、PDD2 は共有ファイルを再利用する。
                let base = kind == .pdd2 ? store.installed(.mfInt8)?.directory : nil
                _ = try await store.install(kind, reusing: base) { [weak self] progress in
                    Task { @MainActor in
                        self?.updateDownload(progress)
                    }
                }
                downloadingKind = nil
                downloadFraction = nil
                busyText = nil
                refresh()
                statusMessage = "\(Self.name(of: kind)) を取得しました。"
                select(kind)
            } catch is CancellationError {
                finishDownload(message: "ダウンロードを中止しました。完了済みのファイルは再開時に再利用できます。")
            } catch let error as URLError where error.code == .cancelled {
                finishDownload(message: "ダウンロードを中止しました。")
            } catch {
                downloadingKind = nil
                downloadFraction = nil
                busyText = nil
                UIApplication.shared.isIdleTimerDisabled = false
                lastError = "ダウンロードに失敗しました: \(error.localizedDescription)"
                refresh()
            }
        }
    }

    private func finishDownload(message: String) {
        downloadingKind = nil
        downloadFraction = nil
        busyText = nil
        UIApplication.shared.isIdleTimerDisabled = false
        statusMessage = message
        refresh()
    }

    private func updateDownload(_ progress: IrodoriV5DownloadProgress) {
        downloadFraction = progress.fraction
        let received = Double(progress.receivedBytes) / 1_000_000_000
        let total = Double(progress.totalBytes) / 1_000_000_000
        downloadDetail = String(format: "%.0f%%（%.2f / %.2f GB）",
                                progress.fraction * 100, received, total)
    }

    func cancelDownload() {
        downloadTask?.cancel()
    }

    // MARK: - モデルの切り替えと事前ロード

    func select(_ kind: IrodoriV5ModelKind) {
        guard !busy, isInstalled(kind) else { return }
        activeKind = kind
        UserDefaults.standard.set(kind.rawValue, forKey: "activeModelKind")
        if engineKind != kind {
            engine = nil
            engineKind = nil
            loaded = false
        }
        preload()
    }

    private func currentEngine() -> IrodoriV5Engine? {
        guard let kind = activeKind else { return nil }
        if let engine = engine, engineKind == kind { return engine }
        guard let pack = store.installed(kind) else { return nil }
        let made: IrodoriV5Engine
        if kind == .pdd2 {
            made = IrodoriV5Engine(modelDirectory: pack.directory,
                                   distillation: .standalonePDD2(at: pack.directory,
                                                                 compactMemory: true))
        } else {
            made = IrodoriV5Engine(modelDirectory: pack.directory)
        }
        engine = made
        engineKind = kind
        return made
    }

    func preload() {
        guard !busy, let engine = currentEngine(), let kind = activeKind else { return }
        lastError = nil
        busyText = "モデルを読み込み中…（初回は数十秒かかることがあります）"
        UIApplication.shared.isIdleTimerDisabled = true
        let request = IrodoriV5Request(text: "こんにちは。", referenceURL: voiceURL())
        Task { [self] in
            do {
                let metrics = try await engine.preloadFirstSegment(request) { [weak self] stage in
                    Task { @MainActor in
                        self?.showStage(stage)
                    }
                }
                loaded = true
                statusMessage = String(format: "%@ の読み込み完了（%.1f秒）。読み上げできます。",
                                       Self.name(of: kind), metrics.elapsedMS / 1000)
            } catch {
                lastError = "モデルの読み込みに失敗しました: \(error.localizedDescription)"
            }
            busyText = nil
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private func showStage(_ stage: IrodoriV5PreloadStage) {
        guard busy else { return }
        switch stage {
        case .preparing: busyText = "モデルを確認中…"
        case .reference: busyText = "のあの声を解析中…"
        case .style: busyText = "話し方を解析中…"
        case .text: busyText = "本文を解析中…"
        case .generation: busyText = "音声生成モデルを準備中…（初回は数十秒）"
        case .decoder: busyText = "波形復元を準備中…（初回は数十秒）"
        }
    }

    // MARK: - 読み上げ

    /// 合成を開始できたら true。busy 中・モデル無し・空文字では何もせず false
    /// （従来どおり無視するが、会話画面が結果を知れるようにした）。
    @discardableResult
    func speak(text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !trimmed.isEmpty, let engine = currentEngine() else { return false }
        stopPlayback()
        lastError = nil
        isSynthesizing = true
        busyText = loaded ? "合成中…" : "合成中…（初回はモデル読み込みで数十秒かかることがあります）"
        UIApplication.shared.isIdleTimerDisabled = true
        let request = IrodoriV5Request(text: trimmed, referenceURL: voiceURL())
        Task { [self] in
            do {
                let result = try await engine.synthesize(request)
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("noa-last.wav")
                try? FileManager.default.removeItem(at: url)
                try result.writeWAV(to: url)
                loaded = true
                lastClipURL = url
                hasClip = true
                let m = result.metrics
                metricsText = String(
                    format: "音声 %.1f秒 / 合成 %.2f秒 / 読み込み %.2f秒 / RTF %.3f（込み %.3f）/ %d文",
                    m.audioSeconds, m.synthesisMS / 1000, m.loadMS / 1000,
                    m.rtf, m.totalRTF, m.segments)
                busyText = nil
                isSynthesizing = false
                UIApplication.shared.isIdleTimerDisabled = false
                play(url)
            } catch {
                busyText = nil
                isSynthesizing = false
                UIApplication.shared.isIdleTimerDisabled = false
                lastError = "合成に失敗しました: \(error.localizedDescription)"
            }
        }
        return true
    }

    func replay() {
        guard let url = lastClipURL else { return }
        play(url)
    }

    func stopPlayback() {
        player?.stop()
        player = nil
    }

    private func play(_ url: URL) {
        stopPlayback()
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            let audio = try AVAudioPlayer(contentsOf: url)
            audio.play()
            player = audio
        } catch {
            lastError = "再生に失敗しました: \(error.localizedDescription)"
        }
    }
}
