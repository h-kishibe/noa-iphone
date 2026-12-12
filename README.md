# のあTTS（noa-iphone）

iPhone の中だけで動く、最小の読み上げアプリ。第1段（関門つぶし）の目的は
「テキストを打つと のあ の声で読み上げる」未署名 .ipa を CI で作ること。

## 構成

- アプリ: SwiftUI の最小アプリ（`App/`）。XcodeGen（`project.yml`）でプロジェクトを生成する
- 音声合成: [speech.cpp](https://github.com/nyosegawa/speech.cpp) **v0.18.0** の
  libspeech（C API）を静的リンク。ggml の Metal バックエンド有効、
  Metal シェーダはバイナリ埋め込み（GGML_METAL_EMBED_LIBRARY）
- モデル: Irodori-TTS v5 MF の GGUF Q8_0（1.65GB）
  `sakasegawa/Irodori-TTS-v5-Small-MF-GGUF` の
  `Irodori-TTS-1.3B-MF-v5-Q8_0.gguf` を、アプリの初回操作で
  Hugging Face から端末へ直接ダウンロードする
- 声: 個人の声ファイル（`.voice.gguf`）はリポジトリに入れない。
  アプリのファイル取り込み UI から端末へ取り込む

speech.cpp は全ファミリーをビルドするのが既定だが、このアプリに要るのは
irodori-tts だけなので、`scripts/trim_families.py` で CMakeLists を
書き換えて `-DSPEECH_FAMILIES=irodori-tts` を効くようにしている。

## ビルド

push すると GitHub Actions（macos-15）が走り、未署名 `.ipa` が
artifact `NoaIrodori-unsigned-ipa` として得られる。

流れ: speech.cpp を固定タグで取得 → iOS arm64 向けに libspeech を
ビルド → XcodeGen でプロジェクト生成 → xcodebuild（署名なし）→
Payload を zip して .ipa 化。

## 端末への入れ方

未署名 .ipa は SideStore 等で自分の Apple ID で署名して入れる想定
（このリポジトリの範囲外）。
