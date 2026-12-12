# BUILDLOG

## 2026-12-13 07:23 JST — 第1段の初版を作成
- 計画: SwiftUI 最小アプリ + speech.cpp v0.18.0 の libspeech 静的リンク。
  CI（macos-15）で iOS arm64 / Metal 向けにビルドし、未署名 .ipa を artifact にする。
- speech.cpp / ggml（nyosegawa フォーク、ピンコミット 2e03212）をテキストとして精査済み:
  - C API は speech_model_load → speech_voice_add → speech_request_new →
    speech_request_set_text / set_string(voice) → speech_synthesize（コールバックで float サンプル）
  - ggml は GGML_METAL_EMBED_LIBRARY が既定有効で、iOS アプリに必要な
    「シェーダ埋め込み・実行時コンパイル」方式が使える
  - ファミリー削減のため CMakeLists の SPEECH_FAMILIES 強制代入を
    scripts/trim_families.py で書き換える（実物で置換成功を確認済み）
- モデルファイルの実在を確認: HF の Irodori-TTS-1.3B-MF-v5-Q8_0.gguf = 1,647,491,296 bytes
- 未確認リスク: speech.cpp の iOS クロスコンパイル可否（公式手順なし）、
  静的リンク時のバックエンド登録、XcodeGen + ブリッジングヘッダの組み合わせ

## 2026-12-13 07:31 JST — 初回 push が GitHub App の権限で失敗（要ひろしの操作）
- push-files（10ファイル）を実行し、承認は得たが GitHub が
  `403 Resource not accessible by integration`（git tree 作成時）で拒否。
- 先行する create_repository も同じ 403 だった。読み取り（検索・get_me）は通る。
- 推定原因: Muse GitHub App のインストール対象に noa-iphone が含まれていない、
  または Contents の書き込み権限が付いていない。
- 同期記録は未作成（失敗時は進めない）。ローカルのソース一式は完成済みで、
  権限が直れば同じ push を再実行するだけで CI が回り始める。

## 2026-12-13 07:4x JST — push 再開（後任）
- インストール設定を確認: 権限 = コード等の読み書き、対象 = All repositories
  （Save はグレー = 変更なし）。issue_write の書き込みテストも成功しており、
  前回の 403 はインストール完了前のタイミングが原因とみられる。
- リモートの実態: main に Initial commit（cf9b0c3）が 1 件だけあり、中身は
  空の README.md（0 バイト）のみ。実質的にプロバイダ初期化済みリポジトリへの
  初回アップロードとして扱い、ローカルの README.md で置き換える。
- 全 10 ファイルを push-files で一括 push し、CI の初回実行を見守る。

## 2026-12-13 07:5x JST — push-files 再び 403、Contents API に切替
- push-files を再実行したが、承認済みでも `POST /git/trees` が
  `403 Resource not accessible by integration` で再び拒否された。
  issue_write や create_repository の成否と合わせると、この統合の
  トークンでは Git Data API（tree/commit 作成）が使えないと判断。
- 代替として Contents API（create_or_update_file）で 1 ファイルずつ
  コミットする方式に切り替えた。README.md の置き換えで動作確認済み
  （commit 7888c31）。残り 9 ファイルも同方式で入れ、CI が不完全な
  ツリーで走らないよう `.github/workflows/ios.yml` は最後に入れる。
