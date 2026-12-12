import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var engine = SpeechEngine()
    @State private var text = "こんにちは、わたしはのあです。今日も会えてうれしいな。"
    @State private var importingVoice = false

    var body: some View {
        NavigationStack {
            Form {
                Section("モデル") {
                    if engine.modelReady {
                        Label("準備完了（Irodori-TTS v5 MF）", systemImage: "checkmark.circle")
                    } else if engine.downloading {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("ダウンロード中… \(Int(engine.downloadProgress * 100))%")
                            ProgressView(value: engine.downloadProgress)
                        }
                    } else {
                        Button("モデルをダウンロード（約1.65GB）") {
                            engine.downloadModel()
                        }
                    }
                }

                Section("声") {
                    if engine.voiceReady {
                        Label("声ファイル取り込み済み", systemImage: "checkmark.circle")
                        Button("声ファイルを選び直す") { importingVoice = true }
                    } else {
                        Button("声ファイル（.voice.gguf）を取り込む") { importingVoice = true }
                    }
                }

                Section("読み上げ") {
                    TextField("読み上げるテキスト", text: $text, axis: .vertical)
                        .lineLimit(3...6)
                    Button {
                        engine.speak(text: text)
                    } label: {
                        if engine.speaking {
                            HStack {
                                ProgressView()
                                Text("読み上げ中…")
                            }
                        } else {
                            Text("読み上げ")
                        }
                    }
                    .disabled(!engine.modelReady || !engine.voiceReady || engine.speaking || text.isEmpty)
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
            }
            .navigationTitle("のあTTS")
            .fileImporter(isPresented: $importingVoice,
                          allowedContentTypes: [.data],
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
        }
    }
}
