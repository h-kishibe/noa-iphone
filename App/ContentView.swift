import SwiftUI
import UniformTypeIdentifiers
import IrodoriTTSV5

/// ルート。SpeechEngine はここで1つだけ持ち、会話と読み上げで共有する
/// （モデル・声・再生の状態が二重にならないように）。既定は会話タブ。
@MainActor
struct ContentView: View {
    @StateObject private var engine = SpeechEngine()
    @State private var selectedTab = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            ConversationView(engine: engine, selectedTab: $selectedTab)
                .tag(0)
                .tabItem {
                    Label("会話", systemImage: "bubble.left.and.bubble.right")
                }
            ReadAloudView(engine: engine)
                .tag(1)
                .tabItem {
                    Label("読み上げ", systemImage: "speaker.wave.2")
                }
        }
    }
}

/// 第1段の画面（モデル取得・声取り込み・読み上げ）。中身は従来のまま。
@MainActor
struct ReadAloudView: View {
    @ObservedObject var engine: SpeechEngine
    @State private var text = "こんにちは、わたしはのあです。今日も会えてうれしいな。"
    @State private var importingVoice = false
    @State private var showingLicenses = false
    @FocusState private var textFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section("モデル") {
                    modelRow(kind: .mfInt8,
                             downloadTitle: "MF INT8 をダウンロード（約1.6GB、Wi-Fi推奨、画面を開いたまま）")
                    modelRow(kind: .pdd2,
                             downloadTitle: engine.mfInstalled
                                ? "PDD2（高速）をダウンロード（MF取得済みなら追加約0.9GB）"
                                : "PDD2（高速）をダウンロード（約1.5GB、Wi-Fi推奨、画面を開いたまま）")
                    if engine.activeKind != nil && !engine.loaded && !engine.busy {
                        Button("モデルを読み込む（初回は数十秒）") {
                            engine.preload()
                        }
                    }
                }

                Section("声") {
                    if engine.voiceReady {
                        Label("のあの声を取り込み済み", systemImage: "checkmark.circle")
                        Button("のあの声を選び直す") { importingVoice = true }
                            .disabled(engine.busy)
                    } else {
                        Button("のあの声（MP3などの音声ファイル）を取り込む") {
                            importingVoice = true
                        }
                        .disabled(engine.busy)
                        Text("一度取り込むと端末に保存され、次回からもその声を使います。取り込まない場合はモデルの既定の声で読み上げます。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("読み上げ") {
                    TextField("読み上げるテキスト", text: $text, axis: .vertical)
                        .lineLimit(3...6)
                        .focused($textFocused)
                    Button("読み上げ") {
                        textFocused = false
                        engine.speak(text: text)
                    }
                    .disabled(engine.activeKind == nil || engine.busy
                              || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if engine.hasClip {
                        Button("もう一度再生") { engine.replay() }
                            .disabled(engine.busy)
                    }
                    if let metrics = engine.metricsText {
                        Text(metrics)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                if let busy = engine.busyText {
                    Section {
                        HStack {
                            ProgressView()
                            Text(busy)
                        }
                        if let fraction = engine.downloadFraction {
                            ProgressView(value: fraction)
                            Text(engine.downloadDetail)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if !engine.statusMessage.isEmpty {
                    Section {
                        Text(engine.statusMessage)
                            .foregroundStyle(.secondary)
                    }
                }
                if let error = engine.lastError {
                    Section {
                        Text(error)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Button("利用条件とライセンス") { showingLicenses = true }
                }
            }
            // スクロールでも、キーボード上の「閉じる」でも抜けられる
            // （2026-12-19 実機でキーボードがタブを隠したまま閉じられなかった）。
            .scrollDismissesKeyboard(.immediately)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("閉じる") { textFocused = false }
                }
            }
            .navigationTitle("のあTTS")
            .fileImporter(isPresented: $importingVoice,
                          allowedContentTypes: [.audio, .mp3],
                          allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        engine.importVoice(from: url)
                    }
                case .failure(let error):
                    engine.lastError = "ファイルの選択に失敗しました: \(error.localizedDescription)"
                }
            }
            .sheet(isPresented: $showingLicenses) {
                LicenseView()
            }
        }
    }

    @ViewBuilder
    private func modelRow(kind: IrodoriV5ModelKind, downloadTitle: String) -> some View {
        if engine.downloadingKind == kind {
            HStack {
                Text("\(SpeechEngine.name(of: kind)) を取得中")
                Spacer()
                Button("中止") { engine.cancelDownload() }
            }
        } else if engine.isInstalled(kind) {
            HStack {
                Label(SpeechEngine.name(of: kind), systemImage: "checkmark.circle")
                Spacer()
                if engine.activeKind == kind {
                    Text(engine.loaded ? "使用中" : "選択中")
                        .foregroundStyle(.secondary)
                } else {
                    Button("使う") { engine.select(kind) }
                        .disabled(engine.busy)
                }
            }
        } else {
            Button(downloadTitle) { engine.download(kind) }
                .disabled(engine.busy)
        }
    }
}

private struct LicenseView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("音声の利用条件") {
                    Text("他の人の声を再現するには、本人の明示的な同意が必要です。本人に無断でなりすましたり、人を欺く目的で合成音声を作ったりしないでください。")
                    Link("元モデルの利用条件を開く",
                         destination: URL(string: "https://huggingface.co/Aratako/Irodori-TTS-v5-Small-MF#ethical-restrictions")!)
                }
                Section("ソフトウェア") {
                    Text("IrodoriTTSV5（Core ML 版 Swift パッケージ）: Apache License 2.0")
                    Link("github.com/Corvelis/irodori-tts-coreml",
                         destination: URL(string: "https://github.com/Corvelis/irodori-tts-coreml")!)
                }
                Section("モデル") {
                    Text("Irodori-TTS v5 Small MF、日本語版 Semantic-DACVAE、ModernBERT Japanese、Descript Audio Codec: MIT License")
                    Text("Meta DACVAE: Apache License 2.0")
                    Text("DeNA PDD 2ステップ／蒸留デコーダー: MIT License / Apache License 2.0")
                    Link("huggingface.co/Aratako/Irodori-TTS-v5-Small-MF",
                         destination: URL(string: "https://huggingface.co/Aratako/Irodori-TTS-v5-Small-MF")!)
                    Link("huggingface.co/dena-ai/Irodori-TTS-v5-Small-PDD-2step",
                         destination: URL(string: "https://huggingface.co/dena-ai/Irodori-TTS-v5-Small-PDD-2step")!)
                    Text("各ライセンスの全文と著作権表示は、上記パッケージのリポジトリ（LICENSE / NOTICE / Distribution）および各モデルの配布元にあります。モデルはアプリに同梱されず、利用者の操作で配布元からダウンロードされます。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("利用条件とライセンス")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
        }
    }
}
