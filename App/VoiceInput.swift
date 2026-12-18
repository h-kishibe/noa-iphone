import Foundation
import Combine
import AVFoundation
import Speech

/// iOS 標準の Speech フレームワークによる日本語の聞き取り。
///
/// 端末が対応していれば端末内認識を必須にする（声を外に出さない）。
/// 停止は「もう一度マイクを押す」「最後の言葉から約2.2秒の無音」
/// 「認識側の確定」のどれかで、聞き取れた文字を1回だけ呼び出し側へ渡す。
/// 録音のあいだだけ AVAudioSession を .record にし、止めたら非アクティブに
/// 戻す（再生側は SpeechEngine が .playback で改めて有効化する）。
@MainActor
final class VoiceInput: ObservableObject {
    @Published var isRecording = false
    /// 部分結果。録音中の表示に使う。
    @Published var transcript = ""
    @Published var errorMessage: String?

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "ja-JP"))
    private let audioEngine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var onFinish: (@MainActor (String) -> Void)?
    private var silenceTask: Task<Void, Never>?
    private var tapInstalled = false
    /// 許可ダイアログ待ちのあいだの二重開始を防ぐ。
    private var preparing = false

    /// 録音していなければ開始し、録音中なら止めて聞き取れた分を渡す。
    func toggle(onFinish: @escaping @MainActor (String) -> Void) {
        if isRecording {
            finish(deliver: true)
        } else {
            start(onFinish: onFinish)
        }
    }

    /// 画面を離れたときなど、送らずに止める。
    func cancel() {
        guard isRecording else { return }
        finish(deliver: false)
    }

    // MARK: - 許可

    private func start(onFinish: @escaping @MainActor (String) -> Void) {
        guard !preparing, !isRecording else { return }
        preparing = true
        errorMessage = nil
        transcript = ""
        self.onFinish = onFinish
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            Task { @MainActor in
                guard let self = self else { return }
                switch status {
                case .authorized:
                    self.requestMicrophone()
                case .denied:
                    self.preparing = false
                    self.errorMessage = "音声認識が許可されていません。設定アプリでこのアプリの「音声認識」をオンにしてください。"
                case .restricted:
                    self.preparing = false
                    self.errorMessage = "この端末では音声認識が制限されていて使えません。文字で送ってね。"
                case .notDetermined:
                    self.preparing = false
                    self.errorMessage = "音声認識の許可が確認できませんでした。もう一度マイクを押してみてね。"
                @unknown default:
                    self.preparing = false
                    self.errorMessage = "音声認識の許可が確認できませんでした。もう一度マイクを押してみてね。"
                }
            }
        }
    }

    private func requestMicrophone() {
        AVAudioApplication.requestRecordPermission { [weak self] granted in
            Task { @MainActor in
                guard let self = self else { return }
                if granted {
                    self.beginRecording()
                } else {
                    self.preparing = false
                    self.errorMessage = "マイクが許可されていません。設定アプリでこのアプリの「マイク」をオンにしてください。"
                }
            }
        }
    }

    // MARK: - 録音と認識

    private func beginRecording() {
        preparing = false
        guard let recognizer = recognizer, recognizer.isAvailable else {
            errorMessage = "いま日本語の音声認識が使えません。少し待つか、文字で送ってね。"
            return
        }
        if audioEngine.isRunning {
            stopHardware()
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.taskHint = .dictation
            if recognizer.supportsOnDeviceRecognition {
                request.requiresOnDeviceRecognition = true
            }
            self.request = request

            let inputNode = audioEngine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0 else {
                errorMessage = "マイクの準備ができませんでした。もう一度試してね。"
                self.request = nil
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
                return
            }
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                request.append(buffer)
            }
            tapInstalled = true
            audioEngine.prepare()
            try audioEngine.start()
            isRecording = true

            task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                Task { @MainActor in
                    self?.handle(result: result, error: error)
                }
            }
            // 何も聞こえないままなら10秒で諦める。言葉が入れば無音タイマーは
            // 部分結果のたびに約2.2秒へ張り替わる。
            scheduleSilence(seconds: 10)
        } catch {
            errorMessage = "マイクを開始できませんでした: \(error.localizedDescription)"
            isRecording = false
            stopHardware()
            request = nil
        }
    }

    private func handle(result: SFSpeechRecognitionResult?, error: Error?) {
        guard isRecording else { return }
        if let result = result {
            let text = result.bestTranscription.formattedString
            if text != transcript {
                transcript = text
                if !text.isEmpty {
                    scheduleSilence(seconds: 2.2)
                }
            }
            if result.isFinal {
                finish(deliver: true)
                return
            }
        }
        if error != nil {
            if transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                finish(deliver: false)
                errorMessage = "聞き取れませんでした。もう一度マイクを押して話してみてね。"
            } else {
                // 途中まで聞き取れていれば、それを送る。
                finish(deliver: true)
            }
        }
    }

    private func scheduleSilence(seconds: Double) {
        silenceTask?.cancel()
        silenceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self = self, self.isRecording else { return }
            if self.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self.finish(deliver: false)
                self.errorMessage = "声が聞こえなかったよ。マイクを押してもう一度どうぞ。"
            } else {
                self.finish(deliver: true)
            }
        }
    }

    private func finish(deliver: Bool) {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let callback = onFinish
        onFinish = nil
        silenceTask?.cancel()
        silenceTask = nil
        isRecording = false
        transcript = ""
        stopHardware()
        task?.cancel()
        task = nil
        request = nil
        guard deliver else { return }
        if text.isEmpty {
            errorMessage = "聞き取れませんでした。もう一度マイクを押して話してみてね。"
        } else {
            callback?(text)
        }
    }

    private func stopHardware() {
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        if tapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        request?.endAudio()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
