import SwiftUI
import UniformTypeIdentifiers
import IrodoriTTSV5

/// 第2段の会話画面。
///
/// 声（iOS 標準の音声認識）か文字で送ると、中継サーバー経由で本物ののあを
/// 起こし、返事の文字だけを受け取って、読み上げは端末内の Irodori で行う。
/// 中継の URL とトークンは公開リポジトリに入れず、利用者がファイル取り込みで
/// 渡す（1行目 URL、2行目トークン）。保存先は Application Support で、
/// ファイル共有（Documents）の対象外。
/// 返事が来なければ代役で埋めず、約100秒で正直にタイムアウトを表示する。
@MainActor
struct ConversationView: View {
    @ObservedObject var engine: SpeechEngine
    @Binding var selectedTab: Int

    @StateObject private var voiceInput = VoiceInput()
    @State private var connection: NoaConnection? = ConversationStore.loadConnection()
    @State private var messages: [ChatMessage] = ConversationStore.loadMessages()
    @State private var input = ""
    @State private var isSending = false
    @State private var statusText: String?
    @State private var noticeText: String?
    @State private var errorText: String?
    @State private var importingConnection = false
    @State private var didPrepareModel = false
    @FocusState private var inputFocused: Bool
    @State private var turnTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if connection == nil {
                    setupView
                } else {
                    historyView
                    Divider()
                    inputArea
                }
            }
            .navigationTitle("のあと会話")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("接続設定ファイルを取り込み直す") {
                            importingConnection = true
                        }
                        if !messages.isEmpty {
                            Button("会話の履歴を消す", role: .destructive) {
                                messages = []
                                ConversationStore.saveMessages(messages)
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .fileImporter(isPresented: $importingConnection,
                          allowedContentTypes: [.text, .plainText],
                          allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        importConnection(from: url)
                    }
                case .failure(let error):
                    errorText = "ファイルの選択に失敗しました: \(error.localizedDescription)"
                }
            }
            .onAppear {
                prepareModelOnce()
            }
            .onDisappear {
                voiceInput.cancel()
            }
        }
    }

    // MARK: - 画面の部品

    private var setupView: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("のあと会話するには、接続設定ファイルを取り込んでね。\n1行目が中継のURL、2行目がトークンのテキストファイルです。一度取り込むと端末に保存されます。")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("接続設定ファイルを取り込む") {
                importingConnection = true
            }
            .buttonStyle(.borderedProminent)
            if let errorText = errorText {
                Text(errorText)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
            Spacer()
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var historyView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    if messages.isEmpty {
                        Text("マイクを押して話しかけるか、下に文字を打って送ってね。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.top, 24)
                    }
                    ForEach(messages) { message in
                        bubble(message)
                            .id(message.id)
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 10)
            }
            // 履歴をスクロールしても、タップしてもキーボードが閉じる。
            .scrollDismissesKeyboard(.immediately)
            .simultaneousGesture(TapGesture().onEnded { inputFocused = false })
            .onAppear {
                scrollToBottom(proxy)
            }
            .onChange(of: messages.count) { _, _ in
                scrollToBottom(proxy)
            }
        }
    }

    @ViewBuilder
    private func bubble(_ message: ChatMessage) -> some View {
        let mine = message.role == "hiroshi"
        HStack(alignment: .bottom, spacing: 6) {
            if mine {
                Spacer(minLength: 40)
            }
            VStack(alignment: mine ? .trailing : .leading, spacing: 2) {
                Text(mine ? "ひろし" : "のあ")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(message.text)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(mine ? Color.accentColor : Color.gray.opacity(0.18))
                    .foregroundStyle(mine ? Color.white : Color.primary)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .textSelection(.enabled)
            }
            if !mine {
                Spacer(minLength: 40)
            }
        }
    }

    private var inputArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            if engine.activeKind == nil {
                VStack(alignment: .leading, spacing: 4) {
                    Text("音声モデルがまだ入っていません。返事は文字では読めますが、のあの声で聞くには読み上げタブでモデルを取得してください。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("読み上げタブへ") { selectedTab = 1 }
                        .font(.footnote)
                }
            }
            if let status = statusText {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(status)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if isSending {
                        Button("やめる") {
                            turnTask?.cancel()
                            turnTask = nil
                            statusText = nil
                            isSending = false
                            noticeText = "待つのをやめたよ。もう一度送れるよ。"
                        }
                        .font(.footnote)
                    }
                }
            }
            if let busyText = engine.busyText {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(busyText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if voiceInput.isRecording {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "mic.fill")
                        .foregroundStyle(.red)
                    Text(voiceInput.transcript.isEmpty ? "聞いてるよ…" : voiceInput.transcript)
                        .font(.footnote)
                }
            }
            if let noticeText = noticeText {
                Text(noticeText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let message = voiceInput.errorMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            if let errorText = errorText {
                Text(errorText)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            if let engineError = engine.lastError {
                Text(engineError)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }

            HStack(alignment: .bottom, spacing: 10) {
                Button {
                    inputFocused = false
                    if !voiceInput.isRecording {
                        // のあが喋っている途中でも、押せば止めて聞く側に回る。
                        engine.stopPlayback()
                        noticeText = nil
                    }
                    voiceInput.toggle { text in
                        send(text)
                    }
                } label: {
                    Image(systemName: voiceInput.isRecording ? "stop.fill" : "mic.fill")
                        .font(.title2)
                        .foregroundStyle(Color.white)
                        .frame(width: 48, height: 48)
                        .background(Circle().fill(voiceInput.isRecording ? Color.red : Color.accentColor))
                }
                .disabled(isSending || (engine.isSynthesizing && !voiceInput.isRecording))
                .accessibilityLabel(voiceInput.isRecording ? "録音を止めて送る" : "マイクで話す")

                TextField("のあへのメッセージ", text: $input, axis: .vertical)
                    .lineLimit(1...3)
                    .textFieldStyle(.roundedBorder)
                    .focused($inputFocused)

                Button {
                    if send(input) {
                        input = ""
                    }
                } label: {
                    Image(systemName: "paperplane.fill")
                        .font(.title3)
                        .frame(width: 40, height: 48)
                }
                .disabled(isSending || engine.isSynthesizing || voiceInput.isRecording
                          || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("送る")
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        guard let last = messages.last else { return }
        DispatchQueue.main.async {
            proxy.scrollTo(last.id, anchor: .bottom)
        }
    }

    // MARK: - モデルの下ごしらえ

    /// 会話の既定は高速な PDD2。アプリ起動後のはじめの1回だけ、PDD2 が
    /// 入っていて未選択ならそちらへ切り替え（読み込みも始まる）、そうで
    /// なければ選択中モデルを温めておく。あとから読み上げタブで MF に
    /// 変えた選択を、会話へ戻るたびに上書きはしない。
    /// 読み込み中でも送信はできる（返事の読み上げだけ待たせる）。
    private func prepareModelOnce() {
        guard !didPrepareModel else { return }
        didPrepareModel = true
        guard !engine.busy else { return }
        if engine.pdd2Installed && engine.activeKind != .pdd2 {
            engine.select(.pdd2)
        } else if engine.activeKind != nil && !engine.loaded {
            engine.preload()
        }
    }

    // MARK: - 接続設定

    private func importConnection(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let data = try Data(contentsOf: url)
            guard let text = String(data: data, encoding: .utf8),
                  let parsed = ConversationStore.parseConnection(text) else {
                errorText = "接続設定として読めませんでした。1行目が中継のURL、2行目がトークンのテキストファイルか確認してね。"
                return
            }
            ConversationStore.saveConnection(parsed)
            connection = parsed
            errorText = nil
            noticeText = "接続設定を取り込みました。話しかけてみてね。"
        } catch {
            errorText = "接続設定の取り込みに失敗しました: \(error.localizedDescription)"
        }
    }

    // MARK: - 送受信

    @discardableResult
    private func send(_ rawText: String) -> Bool {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSending, !engine.isSynthesizing,
              let connection = connection else { return false }
        engine.stopPlayback()
        errorText = nil
        noticeText = nil
        voiceInput.errorMessage = nil
        isSending = true
        statusText = "送ってる…"
        appendMessage(role: "hiroshi", text: text)
        turnTask = Task { @MainActor in
            await runTurn(text: text, connection: connection)
        }
        return true
    }

    private func runTurn(text: String, connection: NoaConnection) async {
        let deadline = Date().addingTimeInterval(100)
        let jobID: String
        do {
            jobID = try await RelayClient.createTurn(connection: connection, text: text)
        } catch let relay as RelayError {
            finish(error: relay.message)
            return
        } catch {
            finish(error: "送信に失敗しました: \(error.localizedDescription)")
            return
        }

        statusText = "のあを起こしてる…"
        var unknownCount = 0
        var lastNetworkError: String?
        while Date() < deadline {
            if Task.isCancelled { return }
            do {
                let remaining = deadline.timeIntervalSinceNow
                let result = try await RelayClient.fetchTurn(
                    connection: connection, id: jobID,
                    timeout: min(25, max(1, remaining)))
                switch result.status {
                case "done":
                    let reply = (result.reply ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if reply.isEmpty {
                        finish(error: "返事が空だったよ。もう一度送ってみてね。")
                        return
                    }
                    // mood は受け取るだけで読み上げない。吹き出しには
                    // [吐息] 等の演技タグを出さず、読み上げにだけ渡す。
                    appendMessage(role: "noa", text: Self.displayText(reply))
                    await speakReply(reply)
                    return
                case "error":
                    let message = (result.message ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    finish(error: message.isEmpty
                           ? "中継側でエラーになりました。もう一度送ってみてね。"
                           : message)
                    return
                case "working":
                    unknownCount = 0
                    statusText = "のあが考えてる…"
                case "unknown":
                    unknownCount += 1
                    if unknownCount >= 5 {
                        finish(error: "中継側でこの依頼が見つかりませんでした。もう一度送ってみてね。")
                        return
                    }
                    statusText = "のあを起こしてる…"
                default:
                    // queued と、知らない状態はそのまま待つ。
                    unknownCount = 0
                    statusText = "のあを起こしてる…"
                }
                lastNetworkError = nil
            } catch let relay as RelayError {
                switch relay {
                case .fatal(let message):
                    finish(error: message)
                    return
                case .transient(let message):
                    lastNetworkError = message
                    statusText = "つながりにくいけど、もう少し待ってる…"
                }
            } catch {
                if Task.isCancelled { return }
                lastNetworkError = error.localizedDescription
                statusText = "つながりにくいけど、もう少し待ってる…"
            }
            if Date() >= deadline || Task.isCancelled { break }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        if Task.isCancelled { return }
        var message = "100秒待っても返事が来なかったよ。代役では埋めないので、少し置いてもう一度送ってみてね。"
        if let lastNetworkError = lastNetworkError {
            message += "（最後の通信エラー: \(lastNetworkError)）"
        }
        finish(error: message)
    }

    private func speakReply(_ reply: String) async {
        guard engine.activeKind != nil else {
            finish(error: "返事は来たけど、音声モデルがまだ入っていないので声にはできなかったよ。読み上げタブでモデルを取得してね。")
            return
        }
        if engine.busy {
            statusText = "モデルの準備が終わったら読み上げるね…"
            var waited = 0.0
            while engine.busy && waited < 300 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                waited += 0.5
            }
        }
        statusText = nil
        isSending = false
        if engine.busy || !engine.speak(text: reply) {
            errorText = "読み上げを始められなかったよ。返事は上にあります。読み上げタブの状態を確認してね。"
        }
    }

    private func finish(error: String?) {
        statusText = nil
        isSending = false
        if let error = error {
            errorText = error
        }
    }

    /// 表示用: [...] / ［...］ / <...> の演技タグを外す（読み上げ文は別）。
    private static func displayText(_ text: String) -> String {
        var result = text
        for pattern in ["\\[[^\\[\\]]*\\]", "［[^［］]*］", "</?[A-Za-z][^>]*>"] {
            result = result.replacingOccurrences(of: pattern, with: "",
                                                 options: .regularExpression)
        }
        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? text : trimmed
    }

    private func appendMessage(role: String, text: String) {
        messages.append(ChatMessage(id: UUID(), role: role, text: text, date: Date()))
        if messages.count > 100 {
            messages.removeFirst(messages.count - 100)
        }
        ConversationStore.saveMessages(messages)
    }
}

// MARK: - データと保存

private struct NoaConnection {
    let baseURL: String
    let token: String
}

private struct ChatMessage: Identifiable, Codable {
    let id: UUID
    let role: String
    let text: String
    let date: Date
}

private enum ConversationStore {
    static func directory() -> URL {
        let files = FileManager.default
        let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let root = support.appendingPathComponent("NoaTTS", isDirectory: true)
        try? files.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    static func parseConnection(_ text: String) -> NoaConnection? {
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard lines.count >= 2 else { return nil }
        var base = lines[0]
        while base.hasSuffix("/") {
            base.removeLast()
        }
        guard let url = URL(string: base), let scheme = url.scheme,
              scheme == "https" || scheme == "http", url.host != nil else { return nil }
        return NoaConnection(baseURL: base, token: lines[1])
    }

    static func loadConnection() -> NoaConnection? {
        let url = directory().appendingPathComponent("connection.txt")
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return parseConnection(text)
    }

    static func saveConnection(_ connection: NoaConnection) {
        let url = directory().appendingPathComponent("connection.txt")
        let text = "\(connection.baseURL)\n\(connection.token)\n"
        try? Data(text.utf8).write(to: url, options: .atomic)
    }

    static func loadMessages() -> [ChatMessage] {
        let url = directory().appendingPathComponent("conversation.json")
        guard let data = try? Data(contentsOf: url),
              let messages = try? JSONDecoder().decode([ChatMessage].self, from: data)
        else { return [] }
        return messages
    }

    static func saveMessages(_ messages: [ChatMessage]) {
        let url = directory().appendingPathComponent("conversation.json")
        if let data = try? JSONEncoder().encode(messages) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

// MARK: - 中継クライアント
//
// 契約:
//   POST {base}/app/turn        {"text":"...","session":"iphone"} -> {"id":"..."}
//   GET  {base}/app/turn/{id}   -> {"status":"done","reply":"...","mood":"...","message":""}
//                                  {"status":"error","message":"..."}
//                                  {"status":"queued"|"working"|"unknown"}
// どちらもヘッダ X-Noa-Token。GET はサーバー側ロングポーリング（最大20秒程度）。

private enum RelayError: Error {
    /// 認証失敗など、待っても直らないもの。
    case fatal(String)
    /// 一時的な通信・サーバー側の失敗。ポーリング中は待って再試行する。
    case transient(String)

    var message: String {
        switch self {
        case .fatal(let message): return message
        case .transient(let message): return message
        }
    }
}

private struct TurnRequest: Encodable {
    let text: String
    let session: String
}

private struct TurnCreated: Decodable {
    let id: String?
    let message: String?
}

private struct TurnStatus: Decodable {
    let status: String
    let reply: String?
    let mood: String?
    let message: String?
}

private enum RelayClient {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 35
        configuration.timeoutIntervalForResource = 60
        return URLSession(configuration: configuration)
    }()

    private static func makeRequest(url: URL, connection: NoaConnection) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(connection.token, forHTTPHeaderField: "X-Noa-Token")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        return request
    }

    private static func check(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw RelayError.transient("中継からの応答が読めませんでした。")
        }
        if http.statusCode == 401 {
            throw RelayError.fatal("認証に失敗しました。接続設定ファイルのトークンが合っているか確認して、取り込み直してね。")
        }
        guard (200..<300).contains(http.statusCode) else {
            let detail = (try? JSONDecoder().decode(TurnCreated.self, from: data))?.message
            if let detail = detail, !detail.isEmpty {
                throw RelayError.transient(detail)
            }
            throw RelayError.transient("中継がエラーを返しました（HTTP \(http.statusCode)）。")
        }
    }

    static func createTurn(connection: NoaConnection, text: String) async throws -> String {
        guard let url = URL(string: connection.baseURL + "/app/turn") else {
            throw RelayError.fatal("接続設定のURLが正しくありません。取り込み直してね。")
        }
        var request = makeRequest(url: url, connection: connection)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(TurnRequest(text: text, session: "iphone"))
        let (data, response) = try await session.data(for: request)
        try check(response, data: data)
        let created = try JSONDecoder().decode(TurnCreated.self, from: data)
        guard let id = created.id, !id.isEmpty else {
            throw RelayError.fatal("中継から依頼IDが返ってきませんでした。")
        }
        return id
    }

    static func fetchTurn(connection: NoaConnection, id: String,
                          timeout: TimeInterval) async throws -> TurnStatus {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_~.")
        let escaped = id.addingPercentEncoding(withAllowedCharacters: allowed) ?? id
        guard let url = URL(string: connection.baseURL + "/app/turn/" + escaped) else {
            throw RelayError.fatal("接続設定のURLが正しくありません。取り込み直してね。")
        }
        var request = makeRequest(url: url, connection: connection)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        let (data, response) = try await session.data(for: request)
        try check(response, data: data)
        return try JSONDecoder().decode(TurnStatus.self, from: data)
    }
}
