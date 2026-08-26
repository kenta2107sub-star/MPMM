---
title: 録音＋文字起こしアプリ（iOS・個人利用）実現可能性調査レポート
date: 2026-06-26
generated_by: service-feasibility-research skill
caution: 本レポートのコスト・精度値はweb検索で取得した公開データ（取得時点）に基づく。料金・API仕様は変動するため、採用前に各公式情報を確認すること。精度値はベンチマーク上の数値であり、実音声では条件により変動する。対象端末はiPhone 12 Pro Max（A14・iOS 26.5）。A14はApple Intelligence非対応のため、要約・一部の文字起こし機能に端末固有の制約がある（§11・§12参照）。
---

# 録音＋文字起こしアプリ（iOS・個人利用）実現可能性調査レポート

## 1. 調査対象

- 何を：iOS上で音声を録音し、録音後にバッチ（まとめて）で日本語テキストに変換するアプリ
- 誰が：開発者本人（自分専用）
- 制約：費用を抑える／文字起こし精度を担保する
- 対象言語：日本語のみ
- 方式：バッチ（リアルタイム変換は要件外）

---

## 2. 結論（先出し）

| 項目 | 評価 | 根拠 |
|------|------|------|
| 技術的実現可能性 | ◎（実現容易） | 録音（iOS標準フレームワーク）と、オンデバイス音声認識（Apple純正API／OSS）がいずれも実用段階 |
| 文字起こしランニングコスト | 0円（オンデバイス処理選択時） | 音声→テキストのAPI利用料が発生しない。自分専用のためサーバー・バックエンド不要 |
| 日本語精度 | 高精度を無料で達成可能（要実測検証） | オンデバイスのWhisper large-v3、およびAppleの新音声APIが日本語に対応 |
| 最終判断 | ✅ Go | 下記参照 |

費用面の唯一の固定費は、実機への長期インストール・配布を行う場合の Apple Developer Program（有料・年額）。自分の端末へXcodeから直接インストールするだけなら、無料のApple ID（Personal Team）でも可能（署名に有効期限などの制約あり）。最新の料金・条件はApple公式で確認すること。

### ⚠️ 端末前提（重要）

対象端末は **iPhone 12 Pro Max（A14チップ・iOS 26.5）**。A14は **Apple Intelligence非対応** のため、上記の結論には以下の端末固有の制約がかかる（詳細は§11・§12）。

- 要約：Apple純正の無料オンデバイス要約（Foundation Models）は **非対応**。要約はクラウドLLM（少額課金）が現実解。
- 文字起こし：Appleの高精度モデル（SpeechTranscriber）は全端末対応ではなく、本端末での可否は **不確実（要実機確認）**。確実に無料で動くのは WhisperKit/whisper.cpp だが、A14世代では小型モデル（base/small等）が現実的で、精度はlarge-v3より低下する。
- 「文字起こし0円」は本端末でも成立するが、「無料かつ最高精度」「無料の要約」までは本端末単体では満たせない。

---

## 3. 技術的実現可能性

| 評価軸 | 内容 |
|--------|------|
| 総合評価 | ◎ 実現容易 |
| 技術成熟度 | 実用段階。録音・オンデバイス文字起こしとも公開された実装例が多数存在 |
| 主要技術 | 録音：iOS標準オーディオフレームワーク（AVFoundation）／文字起こし：Apple SpeechAnalyzer または オンデバイスWhisper（WhisperKit・whisper.cpp） |
| 技術的ボトルネック | ①長尺音声の処理時間・メモリ消費 ②日本語精度の実測検証。いずれも対処可能（後述） |

処理の流れ：マイクから録音 → 音声ファイル（m4a/wav等）として保存 → 録音ファイルをオンデバイス音声認識に渡す → テキストを取得・表示・保存。自分専用のため、通信・サーバー・認証・課金の実装は不要。

---

## 4. 文字起こし方式の選択肢（中核）

| 方式 | 音声→テキスト費用 | 日本語精度 | iOS要件 | アプリ容量への影響 | オフライン動作 |
|------|------------------|-----------|---------|------------------|--------------|
| Apple SpeechAnalyzer（オンデバイス） | 0円 | 実測要（英語の非公式比較ではWhisper同等との報告。日本語の公開ベンチマークは未確認） | iOS 26以上（高精度のSpeechTranscriberは端末依存。A14での可否は不確実、要実機確認） | なし（言語モデルはOSが管理、アプリ本体に同梱不要） | 可 |
| Whisper large-v3（WhisperKit／whisper.cpp、オンデバイス） | 0円 | ベンチマークWER約4.9%（日本語） | iOS 15以上（WhisperKit）／iOS 13以上（whisper.cpp + CoreML） | あり（モデルを同梱。large-v3は約600MB級、小型モデルはより小さい） | 可 |
| クラウドAPI（OpenAI等、参考） | $0.18〜$0.36／時間 | 高（Whisper系） | 制約少 | なし | 不可（通信必要） |

### 各方式の補足

**Apple SpeechAnalyzer（iOS 26で追加された純正API）**
- 完全オンデバイスで動作。SFSpeechRecognizer（旧API）の後継。
- 日本語（ja_JP）に対応。録音済みファイルのバッチ文字起こしに対応。
- 旧APIにあった「1セッション最大1分」の制限がなく、長尺音声を扱える。
- 言語モデルはOS全体の共有カタログで管理されるため、アプリ本体の容量を増やさない。
- 利用にはマイク権限と音声認識権限（Info.plistにNSSpeechRecognitionUsageDescription）が必要。

**オンデバイスWhisper（WhisperKit／whisper.cpp）**
- OpenAIのWhisper（MITライセンス）を端末上でCoreML/Apple Neural Engineを使って実行。API料金は不要。
- WhisperKitはSwiftパッケージ。large-v3を含む各モデルに対応し、音声ファイル（wav/mp3/m4a/flac）を文字起こし。
- 日本語特化派生として kotoba-whisper（large-v3を蒸留、高速化しつつ精度を維持、ReazonSpeechで訓練）も存在。
- モデルをアプリに同梱するためアプリ容量が増える。モデルサイズと端末性能で処理時間・発熱が変わる。

**クラウドAPI（採用は非推奨だが比較用に記載）**
- 料金例：OpenAI gpt-4o-mini-transcribe $0.003/分（$0.18/時間）、Whisper / gpt-4o-transcribe $0.006/分（$0.36/時間）。Google Cloud Speech-to-Text V2 標準 $0.016/分（データログ利用モデル $0.006/分、月60分無料）。AWS Transcribe $0.024/分。Deepgram Nova $0.0043/分。
- 自分専用・コスト最小化の要件下では、オンデバイスが優位（料金0円・通信不要）。クラウドは「自分の端末性能で処理が重い」「常に最新の精度を使いたい」場合の選択肢。
- 制約：OpenAI Whisper APIはバッチ専用・ファイルサイズ上限あり・話者分離は非対応（上限値は変動するため公式確認）。

---

## 5. 日本語精度の評価

| 観点 | 内容 |
|------|------|
| Whisper large-v3（日本語） | ベンチマーク上のWER 約4.9%（large-v2は約5.3%）。2025年時点の日本語複数検証で、Whisper系が高精度の有力選択肢とされている |
| 日本語特化モデル | kotoba-whisper（large-v3蒸留）。日本語特化リソースで訓練、高速かつ精度を維持 |
| Apple SpeechAnalyzer | 英語の非公式比較ではWhisper large-v3 turbo同等の品質かつ高速との報告。日本語の独立した公開ベンチマークは未確認 |
| 共通の弱点 | 固有名詞・専門用語・人名は誤認識が起きやすい（音声認識共通の課題）。必要に応じて後処理（用語辞書・LLMによる補正）で改善 |

⚠️ 上記WERは特定の評価データセット上の数値。録音環境・話者・専門用語の有無で実音声の精度は変動する。**自分の用途の録音サンプルで実測比較してから方式を確定すること**を推奨する。

---

## 6. コスト概算

### 6-1. 開発コスト（自分で実装する場合）

| 項目 | 費用 |
|------|------|
| 開発ツール（Xcode等） | 0円 |
| 文字起こし（Apple純正API／OSS） | 0円 |
| 実機への直接インストール（自分の端末・Personal Team） | 0円（署名に有効期限の制約あり） |
| 実機での長期利用・TestFlight配布等 | Apple Developer Program（有料・年額。最新料金は公式確認） |

実装に必要な主な要素：①録音（AVFoundation）②録音ファイルの保存・管理 ③オンデバイス文字起こしの呼び出し ④結果テキストの表示・保存。バックエンド・認証・課金は不要。所要期間は実装者の習熟度と選択パスにより変動するため、本レポートでは固定値を示さない。

### 6-2. ランニングコスト（月次）

| 構成 | 月額 | 内訳 |
|------|------|------|
| オンデバイス構成（推奨） | 0円 | API料金なし／サーバー不要（自分専用） |
| クラウド構成（参考） | 利用量に比例 | 例：1時間/月の音声で $0.18〜$0.36 程度（モデルによる） |

---

## 7. 推奨技術スタック

要件（iOS／バッチ／自分専用／日本語／低コスト／高精度）に対し、2つの実装パスがある。

| パス | 構成 | 文字起こし | 長所 | 留意点 |
|------|------|-----------|------|--------|
| パスA：既存スキル活用 | React Native（Expo）+ `@react-native-ai/apple` | Apple SpeechAnalyzer をオンデバイスで利用 | JavaScript/TypeScriptの既存スキルを活かせる | iOS 26以上が必要。ストリーミング非対応（バッチ要件には合致） |
| パスB：ネイティブ | Swift / SwiftUI | Apple SpeechAnalyzer（iOS 26+）または WhisperKit（iOS 15+、Whisper large-v3） | 両方式を選択可能。iOS 26未満や、Whisperの精度を使いたい場合に対応 | Swift/SwiftUIの習得が必要 |

- 録音：いずれのパスもiOS標準オーディオフレームワーク（AVFoundation）を使用。
- データ保存：端末内（自分専用のため、DB・クラウドストレージ不要）。
- パスAの `@react-native-ai/apple` はApple SpeechAnalyzerをラップしており、オンデバイスでファイル文字起こしが可能（言語指定可）。Apple SpeechAnalyzer依存のためiOS 26が前提。
- ⚠️ 本端末（iPhone 12 Pro Max / A14）では、SpeechAnalyzerの高精度モデル（SpeechTranscriber）の可否が不確実なため、パスA・パスBとも文字起こしは WhisperKit（小型モデル）を主軸に検討するのが安全（§12参照）。要約はいずれのパスでもクラウドLLMを利用する想定。

---

## 8. リスク評価マトリクス

| 分類 | リスク内容 | 深刻度 | 発生確率 | 優先度 | 対策 |
|------|-----------|--------|---------|--------|------|
| 技術 | 長尺音声で処理時間・メモリ・発熱が増大 | 中 | 中 | 🟡 | モデルサイズの選定、音声のチャンク分割処理 |
| 技術 | Apple SpeechAnalyzer採用時のiOS 26依存 | 中 | 中 | 🟡 | 対象端末/OSが26未満ならWhisperKit（iOS 15+）を選択 |
| 精度 | 固有名詞・専門用語の誤認識 | 中 | 高 | 🔴 | 用途音声での実測、後処理（用語辞書・LLM補正） |
| 運用 | Apple API/モデルの仕様変更 | 低 | 中 | 🟢 | リリースノートのモニタリング |

個人利用のため、市場競合・収益に関するリスクは対象外。

---

## 9. 市場・収益

自分専用のため、市場規模（TAM/SAM/SOM）および収益予測は**対象外（該当なし）**。推測による試算は行わない。

参考：ローカル文字起こしを行う既存アプリも存在するため、「自作せず既製アプリを購入する」選択肢もある。自作の利点は、UI・処理のカスタマイズと、音声/テキストを端末内に閉じてオフラインで完結できる点。

---

## 10. 総評・判断

### 総合スコア

| 評価軸 | スコア（5点満点） | コメント |
|--------|----------------|---------|
| 技術的実現可能性 | 5/5 | 録音・オンデバイス文字起こしとも実用段階 |
| コスト | 5/5 | オンデバイスでランニング0円が可能 |
| 精度 | 4/5 | 無料で高精度が狙えるが、日本語の実測検証が前提 |
| （市場・競合・収益） | 対象外 | 個人利用のため評価外 |

### 判断：✅ Go

iOS・バッチ・自分専用・日本語という条件は、オンデバイス音声認識の適性が高く、「費用を抑える」と「精度を担保する」を同時に満たせる。文字起こしのランニングコストを0円にしたうえで、日本語で高精度が狙える選択肢（オンデバイスWhisper large-v3／Apple SpeechAnalyzer）が無料で利用できる。ただし対象端末（iPhone 12 Pro Max / A14）では、Apple純正の無料オンデバイス要約は非対応で、文字起こしも高精度モデルの可否が不確実。本端末では「文字起こしは無料オンデバイス（小型Whisper）＋要約はクラウドLLM（少額）」のハイブリッドが現実解となる（§11・§12参照）。

### 推奨アクション（次のステップ）

1. **文字起こしの可否を実機で確認する。** iPhone 12 Pro Maxで `SpeechTranscriber.isAvailable` を確認。trueなら無料・高精度のApple純正で利用。falseなら **WhisperKit（base/small等の小型モデル）** を採用（無料、精度はlarge-v3より低下）。
2. **自分の用途の録音サンプルで日本語精度を実測比較する。** 小さなテストセット（良い/悪いマイク、雑音、専門用語を含む）で、利用可能な方式（Apple純正 or 小型Whisper）の精度を確認し、確定する。
3. **要約はクラウドLLMで実装する。** 本端末はApple純正の無料オンデバイス要約が非対応のため、文字起こし結果をクラウドLLM（Claude/GPT/Gemini等）に渡す。利用量が少なければ少額。長文は分割して渡す（§11）。
4. **最小構成を実装する。** 「録音（AVFoundation）→ オンデバイス文字起こし（小型Whisper等）→ クラウドLLMで要約 → 表示・保存」。文字起こしは無料、要約のみ少額課金。

---

## 11. 要約機能（自動要約）の選択肢

文字起こし結果をLLMで自動要約する機能。「必ずAPI課金が必要」ではないが、**対象端末（iPhone 12 Pro Max / A14）では無料のオンデバイス要約（Apple純正）が使えない**ため、選択肢が変わる。

### 11-1. Apple Foundation Models（オンデバイスLLM）── 本端末では非対応

- iOS 26で追加された、開発者が利用できるオンデバイスLLM（約30億パラメータ）。推論は無料・オフライン動作。日本語対応。要約に利用可能。
- ただし利用には **Apple Intelligence対応端末（A17 Pro／A18／Mシリーズ）が必須**。iPhone 15 Pro・iPhone 16シリーズ等が対象で、**iPhone 12 Pro Max（A14）は対象外**。
- → 本端末では利用不可。
- 参考制約（対応端末の場合）：コンテキスト長は入力＋出力の合計4096トークン。長い文字起こしは分割要約→統合（map-reduce的処理）が必要。日本語はトークン消費が多く、英語より4096に収まる文量が少ない。Apple自身も非英語は品質が落ちる傾向と明記。

### 11-2. クラウドLLM API（Claude / GPT / Gemini 等）── 本端末での現実解

- 品質が高く、コンテキストが大きいため長い文字起こしも一括要約でき、日本語も強い。
- コストは入力＋出力トークン量に比例。自分専用の利用量（月数件〜）なら少額。正確な金額はモデルと文字数で決まる。
- 文字起こしは無料オンデバイスのまま、要約だけクラウドに回す構成にすれば、課金は要約部分のみに限定できる。

### 11-3. 自前の小型ローカルLLM（OSS）── 無料だが品質・速度に制約

- llama.cpp / MLX 等で小型のオープンソースLLMを端末上で実行すれば、要約も0円・オフラインで可能。
- ただしA14・小型モデルでは、日本語要約の品質と処理速度がクラウドLLMに劣る。実装の手間も増える。

### 11-4. 構成パターン

| 構成 | 文字起こし | 要約 | 月額 | 備考 |
|------|-----------|------|------|------|
| フル無料 | オンデバイスWhisper（小型モデル） | 自前ローカルLLM（小型） | 0円 | 品質・速度に制約。実装の手間大 |
| ハイブリッド（推奨） | オンデバイスWhisper（小型モデル） | クラウドLLM | 要約分のみ少額 | 文字起こしは無料、要約のみ課金。品質と手間のバランス良 |

注：本端末では文字起こしも「Apple SpeechTranscriber（高精度モデル）が動くか不確実」なため、確実に動くWhisper（小型モデル）を前提にしている。

---

## 12. 端末別の注意（iPhone 12 Pro Max / iOS 26.5）

本端末（A14チップ）固有の制約。

| 項目 | 本端末での状況 | 根拠 |
|------|--------------|------|
| Apple Foundation Models（無料オンデバイス要約） | 利用不可 | Apple Intelligence対応端末（A17 Pro/A18/Mシリーズ）が必須。A14は対象外 |
| Apple SpeechTranscriber（高精度オンデバイス文字起こし） | 可否が不確実（要実機確認） | 全端末対応ではなく、isAvailableがfalseになる端末が報告されている。Appleは非対応端末向けにDictationTranscriberを別途提供 |
| Apple DictationTranscriber（代替の文字起こし） | 利用可能 | SFSpeechRecognizerと同じ端末・モデルに対応。ただし短文向けの旧モデルで、長尺の精度は劣る |
| WhisperKit / whisper.cpp（オンデバイスWhisper） | 利用可能（小型モデル推奨） | iOS 13/15以上・Neural Engine搭載機が対象。A14世代ではlarge-v3は重く、base/small等が現実的。精度はlarge-v3より低下 |
| クラウドLLM要約 | 利用可能（少額課金） | 端末性能に依存しない |

### 本端末での推奨構成

1. 文字起こし：まず実機で `SpeechTranscriber.isAvailable` を確認。trueなら無料・高精度で利用。falseなら **WhisperKit（base/small等の小型モデル）** を使用（無料、精度はlarge-v3より低下）。
2. 要約：**クラウドLLM**（Claude/GPT/Gemini等）に文字起こし結果を渡す。利用量が少なければ少額。長文は分割して渡す。
3. 全体：録音（AVFoundation）→ オンデバイス文字起こし → クラウドLLMで要約。文字起こしは無料、要約のみ少額課金。

---

## 参考情報源（取得時点：2026-06）

- Apple SpeechAnalyzer / SpeechTranscriber（iOS 26、対応言語にja_JP、ファイル文字起こし、オンデバイス）
  - https://antongubarenko.substack.com/p/ios-26-speechanalyzer-guide
  - https://www.theswift.dev/posts/transcribe-audio-with-speechanalyzer-in-swift/
  - https://picovoice.ai/blog/ios-speech-recognition/
- React Native連携（@react-native-ai/apple、オンデバイス、バッチ）
  - https://www.react-native-ai.dev/docs/apple/transcription
  - https://www.callstack.com/blog/on-device-speech-transcription-with-apple-speechanalyzer
- オンデバイスWhisper（WhisperKit / whisper.cpp、CoreML、iOS）
  - https://github.com/argmaxinc/WhisperKit
  - https://transloadit.com/devtips/transcribe-audio-on-ios-macos-whisperkit/
- 日本語精度（Whisper large-v3/v2 WER、kotoba-whisper）
  - https://weel.co.jp/media/tech/whisper/
  - https://qiita.com/Dinn/items/a800f031813746a5ec37
  - https://engineers.ntt.com/entry/202506-whisper-ocr/entry
- クラウドAPI料金
  - https://costgoat.com/pricing/openai-transcription
  - https://lmmarketcap.com/openai-whisper-pricing
  - https://convertaudiototext.com/blog/openai-whisper-api-pricing-2026
- Apple Foundation Models（無料・オンデバイス・要約・日本語対応、iOS 26要件）
  - https://www.apple.com/newsroom/2025/09/apples-foundation-models-framework-unlocks-new-intelligent-app-experiences/
  - https://support.apple.com/en-us/121115
  - https://rudrank.com/exploring-foundation-models-supported-languages-internationalization
- オンデバイスLLMのコンテキスト長（4096トークン・入力＋出力合計）
  - https://developer.apple.com/forums/thread/806542
  - https://artemnovichkov.com/blog/tracking-token-usage-in-foundation-models
- SpeechAnalyzer/SpeechTranscriberの端末要件・DictationTranscriber（代替）
  - https://developer.apple.com/videos/play/wwdc2025/277/
  - https://blakecrosley.com/blog/speech-framework-vs-sfspeechrecognizer
  - https://developer.apple.com/forums/thread/806765
- Apple Intelligence対応端末・日本語対応
  - https://zenn.dev/taku_sid/articles/20250501_apple_intelligence_japanese
- 端末別Whisperモデル選定の目安（小型モデル推奨）
  - https://www.forasoft.com/blog/article/speech-recognition-with-neural-networks-on-ios-1621
