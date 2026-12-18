# のあTTS（noa-iphone）

iPhone の中だけで音声合成する最小アプリ（Core ML 版）。タブが2つある。

- **会話**（第2段、既定）: iOS 標準の音声認識（日本語、対応端末では端末内認識）
  か文字で送ると、利用者が接続設定ファイル（1行目 URL、2行目トークン）で
  指定した中継サーバー経由で返事の文字を受け取り、読み上げは端末内の
  Irodori で行う。中継の URL・トークンはリポジトリにもアプリにも含めず、
  取り込み後に Application Support へ保存する。返事が約100秒来なければ
  代役で埋めずタイムアウトを表示する
- **読み上げ**（第1段）: テキストを打つと、取り込んだ参照音声の声で
  端末内合成して読み上げる。モデル取得と声の取り込みもここ

## 構成

- アプリ: SwiftUI の最小アプリ（`App/`）、iOS 18.0 以降。
  XcodeGen（`project.yml`）でプロジェクトを生成する
- 音声合成: [Corvelis/irodori-tts-coreml](https://github.com/Corvelis/irodori-tts-coreml)
  **v0.4.1** の Swift Package 製品 `IrodoriTTSV5`（Core ML、外部依存なし）
- モデル: アプリには同梱しない。初回にアプリ内から端末へ直接ダウンロードする
  （SHA 検証つき、Application Support に保存）
  - 既定: Irodori-TTS v5 Small MF INT8（約1.6GB、Wi-Fi 推奨）
  - 任意: DeNA PDD2 高速版（単体約1.5GB、MF 取得済みなら共有分を再利用して
    追加約0.9GB）。アプリ内で切り替えでき、切り替え時はエンジンを
    作り直して再ロードする（初回ロードは数十秒かかることがある）
  - ダウンロードは前面前提なので、画面を開いたまま待つ
- 声: 個人の参照音声はリポジトリにもアプリにも含めない。初回にアプリの
  ファイル取り込み UI から音声ファイル（MP3 等、0.5〜30秒）を取り込むと
  Application Support に永続保存され、以後はそれが既定の声になる。
  選び直しもできる。未取り込みの場合はモデルの既定の声で読む
- 読み上げ結果には合成時間・RTF 等の計測値を小さく表示する
- 演技タグはパッケージ側の英語タグ（`<whisper>` 等）のみ有効。
  日本語タグは本文として扱われる

旧 speech.cpp / GGUF 経路のヘッダ（`App/speech.h`、`App/BridgingHeader.h`）と
`scripts/trim_families.py` は履歴として残してあるが、現在のアプリは
リンクも参照もしない（`project.yml` の excludes で除外）。

## ライセンス

- IrodoriTTSV5 パッケージ: Apache License 2.0
- モデル: Irodori-TTS v5 Small MF 等は MIT、Meta DACVAE は Apache-2.0、
  DeNA PDD2 / 蒸留デコーダーは MIT / Apache-2.0
- 全文・著作権表示はパッケージのリポジトリと各モデルの配布元を参照。
  アプリ内にも「利用条件とライセンス」画面がある
- 他の人の声を再現するには本人の明示的な同意が必要

## ビルド

push すると GitHub Actions（macos-15）が走り、未署名 `.ipa` が
artifact `NoaIrodori-unsigned-ipa` として得られる。

流れ: XcodeGen でプロジェクト生成（Swift Package は xcodebuild が解決）→
xcodebuild（署名なし、iOS arm64）→ Payload を zip して .ipa 化。
ワークフロー前段の speech.cpp ビルドは旧経路の名残で、現在のアプリには
不要だが結果には影響しない。

## 端末への入れ方

未署名 .ipa は SideStore 等で自分の Apple ID で署名して入れる想定
（このリポジトリの範囲外）。iOS 18.0 以降が必要。
