# Spec: キー入力フロー

> Trigger: GyaimController.swift, GyaimController+FastContextRerank.swift
> Last updated: 2026-12-19 (Secure Input 検出中も変換できていれば通知を繰り返さない — BUG-051)

## 概要

GyaimControllerはIMKInputControllerのサブクラスで、全キー入力の処理を担う。

## 入力状態

| 変数 | 型 | 意味 |
|------|---|------|
| `inputPat` | String | 現在のローマ字入力 |
| `candidates` | [SearchCandidate] | 現在の候補リスト |
| `nthCand` | Int | 選択中の候補インデックス |
| `searchMode` | Int | 0=前方一致, 1=完全一致, 2=Google結果 |
| `converting` | Bool (computed) | `!inputPat.isEmpty` |

## イベント処理の流れ

```
handle(_:client:) → routeEvent() → HandleResult
                         ↓
            handleResultに応じた副作用実行
            ├─ 文字入力 → searchAndShowCands()
            ├─ Space → 候補サイクル or searchMode遷移
            ├─ Enter → fix() で確定
            ├─ ESC → resetState()
            ├─ BS → inputPat末尾削除
            ├─ F6/F7/shortcut → fixAsKana()
            ├─ Tab → Google Transliterate を起動（ADR-024）
            └─ Google Transliterate suffix/shortcut → Google候補を取得
```

## routeEvent() の設計意図

`handle(_:client:)` から副作用のない純粋な分岐ロジックを抽出し、`routeEvent()` static methodとして独立させた（ADR-009）。これによりMockIMKTextInputを使わずにユニットテスト可能。

## 確定パス

| パス | メソッド | 学習 | 用途 |
|------|---------|------|------|
| Enter/数字キー | `fix(client:)` | あり | 通常確定（prefix mode の先頭候補が raw `inputPat` の場合のみ Enter は完全一致検索へ遷移）。study と同時に ContextDict へ `(文脈末尾, reading, word)` を記録。`aiRerankFastContextLoggingEnabled=true` かつ prefix mode の意図的確定では `Fast context accepted: ... rank=N` と、preference抽出用の `Fast context accepted detail: ... payload={...}`（表示上位8件+確定候補のメタデータJSON。加えて `controller` / `composition` / `generation` / `modelState` / `heuristicRank` / `proposedRank` を持ち、heuristic 単独順に対する確定順位の改善・悪化を集計できる — ai-rerank.md 評価ループ）を出力する。同じ設定では、完全一致モード・Google・かな確定・deactivation を含む全確定で `Commit outcome: ... payload={...}`（確定経路、直前 prefix list 上の順位、モデル採点集合に含まれたか）も出す。完全一致モード・Google へ移る直前の prefix trace と候補語は退避し、確定時の照合に使う |
| F6/`;` | `fixAsKana(hiragana: true)` | **なし**（`kanaConfirmStudyEnabled=true` で従来どおり学習） | ひらがな確定。出力は常に再生成可能な素のかな表記のため、学習はランキングノイズとtypoの温床にしかならない。学習はしないが、直前の確定の取り消し（下記）は行う。入力がまだかなにならない（`kljf`）ときは何も挿入せず、クライアントのマーク済みテキストを空にして終える（BUG-048） |
| F7/`q` | `fixAsKana(hiragana: false)` | あり | カタカナ確定。表記選択として価値がある（辞書提案workflowの源泉） |
| IME切替 | `fix(client:sender, skipStudy: true)` | **なし** | deactivation確定。打ち直し判定の対象にも記録にもならない |
| Shift+X | `deleteCurrentCandidate(client:)` | - | 候補削除（ADR-015） |

**打ち直しによる学習の取り消し（ADR-037）**: 全確定（deactivation を除く）は `StudyCorrectionTracker.shared` に読みのかな形・語・bundle・学習の種類（study+ContextDict / localdict 登録 / なし）・時刻を残す。確定時に、直前の記録が同じ読みで別の語、同じ bundle（両方分かる場合）、`studyUndoOnRetypeSeconds`（既定 15 秒、0 で無効）以内なら、その学習を取り消してから今回の学習を行う（`WordSearch.unstudy` + `ContextDict.unrecord`、登録なら `deleteFromUserDictionaries`）。`Commit outcome` payload に `correctedWord` を付け、`Learning undone (retyped): "起きました" -> "おきました" (reading: "okimasita")` を出す。判定も記録も `logCommitOutcome` の直後、学習の前に行う。

## AI rerank

変換中に Tab を押すと Google Transliterate を起動する（`triggerGoogleTransliterate`、suffix・設定ショートカットと同じ経路）。かつてはローカルAI候補生成パイプライン（CandidateGenerator による lattice/補完候補 + Zenz制約付き生成 + rerank）を起動していたが、辞書部品の合成しかできず未知語（例: `syutuji` → 「種辻」「手辻」）でゴミ候補を量産したため削除した（ADR-024、ADR-022をsupersede）。Shift+Tab は従来どおり副作用なしで消費する。`` ` `` は既定の Google Transliterate suffix として扱う。パイプライン用の設定キーと設定画面の「Zenz生成」トグルも削除済み（settings.md「削除済みキー」）。

通常入力では、`aiRerankFastContextEnabled=true`（デフォルトON）のとき、生成を伴わない軽量な `fast-context-rerank` だけを同期実行する。対象は prefix mode の辞書候補上位24件（`aiRerankFastContextCandidateLimit` で 2〜48 に調整可能）で、raw input と外部候補（クリップボード/選択テキスト）は順序固定。既定では `AIReranker.localRerank` の Swift heuristic のみを使い、読み完全一致候補を長い予測候補より優先しつつ、直前文脈に強い否定命令 cue（例: `決して`, `禁止`, `してはいけ`）がある場合だけ `従うな` のような予測候補を上げられる。候補には `ContextDict.shared.affinity`（文脈条件付き学習、ADR-020）と study頻度が `contextAffinity` / `studyFrequency` として付与され、同じ文脈で過去に選んだ同音異義語はモデルなしで先頭化できる。ただし入力の生ひらがな表記（例: `bunsyou -> ぶんしょう`）はかな確定キーから常に到達できるため affinity bonus を適用せず、一度の文脈履歴が頻出漢字候補を上書きし続けることを防ぐ。`aiRerankUseModelForFastContext=true` の場合だけ in-process model backend を使うが、短い入力では走らせない（`aiRerankFastContextModelMinInputLength`、デフォルト4）。モデル経路では候補ごとの全件scoringではなく、Swift heuristic の最上位候補をZenzで1回だけreviewし、必要な場合だけ既存候補内のprefix一致候補を先頭へ移動する。読み完全一致の `.exact` / `.compound` 最上位候補はモデルで沈めない。ただし、左文脈があり、同じ読みの `.exact` / `.compound` 候補が複数ある場合（例: `muki` の `向き` / `無機`）は exact 同音異義語レビュー（ADR-021）として、protected exact 候補同士（既定上位3件）を条件付き平均logprobで直接比較し、margin（既定0.10）以上勝る候補だけを先頭へ入れ替える。prefix予測候補、`ください` があるときの `くださ` のような未完成語幹、入力の生かな表記に一致するひらがな候補（best以外。BUG-024: 文字LMのかなバイアスで `こみ` が `込み` に勝つ）は比較対象に入らないため、モデルが不正な候補を昇格させることはできない。bestの `contextAffinity` が閾値（既定0.75）以上ならレビュー自体をスキップする（outcome `affinity-skip`）。通常reviewの1文字prefixは、候補textが完全一致する protected exact 候補に限り昇格できる。文脈は末尾だけに制限する（`aiRerankFastContextMaxContextLength`、デフォルト20）。

**非同期レビュー（ADR-029）**: モデル経路が有効な入力でも、打鍵時の `searchAndShowCands` は `buildPrefixCandidates(allowModelReview: false)` で heuristic 順を即座に表示する（ログ outcome `heuristic-prereview`）。同時に `startAsyncModelReview` が `FastContextReviewTicket` を作り、専用直列 queue で同じ入力（`FastContextPrefixInput` の snapshot）のモデルレビューを走らせる。結果はメインスレッドの `applyReview` で、ticket が最新・`inputGeneration` 一致・`inputPat` / `searchMode == 0` / `nthCand == 0` 不変のときだけ `candidates` を差し替えて `showCands` する。`handle()` の先頭と `resetState()` は `cancelDeferredModelReview()` で ticket を cancelled にし世代を進めるため、連続打鍵中は最新の入力だけがモデルを呼ぶ（worker は開始前に cancelled を確認）。先頭候補を選ぶ Space（`nthCand == 0`）では、cancel の前に `joinInFlightReviewBeforeSelection` が `aiRerankFastContextSelectionWaitMs`（既定30ms）だけ結果を待って適用する。`aiRerankFastContextReviewDelayMs`（既定0）はレビュー開始前のスロットル。入力ごとの latency・before/after ログは `aiRerankFastContextLoggingEnabled=true` のときだけ出す。通常review（非同音異義語）は追加で入力長5以上を要求する（`aiRerankFastContextNormalReviewMinInputLength`。入力長4はfix実績0のため）。ログには `outcome=heuristic|protected-exact-skip|affinity-skip|short-input-skip|review-fixed|review-passed|review-kept-local|review-unavailable|exact-homophone-fixed|exact-homophone-passed|exact-homophone-kept-local|exact-homophone-unavailable` と `topChanged` を含め、dogfood時にmodel reviewの効果と無駄撃ちを集計できるようにする。

**評価と下位候補（ADR-028）**: 検索開始前にリクエスト世代を確定し、レビュー予約時には進めない。controllerごとのUUIDとcomposition IDを含む同じ識別子でprereview/review/確定を紐付ける。確定キーで保留分をcancelしても、比較対象のtraceは元の世代とheuristic順位を保持する。同期実行（delay=0）もheuristic単独順を保存する。実際の採点なしのskip/fallbackと採点失敗を、モデル承認から区別する。確定detailはclient取得・insertText等の後、辞書学習の前に記録する（clientなしの確定試行を品質ラベルにしない）。詳細スキーマと指標はai-rerank.mdを参照。

**LLM 主体の並べ替え（ADR-032）**: 背景 queue のレビューは、辞書候補すべてを同梱モデルで一括採点し、LLM スコア + 学習頻度 + 文脈学習 + heuristic の安全策で並べる（ai-rerank.md）。以下は ADR-032 以前の同音異義語レビューの記述（コードは残置・未使用）。同音異義語レビューでは、従来の先頭ガードを適用した後、採点済み候補の2位以下のスロット同士だけをスコア順へ並べる。先頭・未採点候補の位置はこの追加操作で変更せず、同点は元順。採点件数/頻度係数/affinity skipは変更しない。先頭不変で下位のみ変われば `exact-homophone-tail-reranked`。`topChanged` は辞書の先頭変更を表し、下位だけの変更は含めない。

モデル推論は引き続きメインスレッド。80ms待機中のキャンセルで呼び出し回数は減るが、採点開始後の打鍵待ちを解消したわけではない。バックグラウンド化・設定/affinityまで含むsnapshot化は別作業とする。

## Google Transliterate

`GoogleTransliterate.triggerSuffix`（デフォルト `` ` ``）を入力末尾に付けるか、設定画面で登録した Google Transliterate shortcut を押すと、現在の読みをひらがな化して Google Input Tools API に送る。API応答後は `searchMode = 2` として Google候補・ひらがな・カタカナを表示する。suffix入力時は `inputPat` からsuffixを取り除いてから検索し、API応答時に `pendingGoogleQuery` と現在の `inputPat` が一致しない古い結果は破棄する。

## 入力モード（ADR-023）

Info.plistには日本語モードのほか、Secure Event Input対策の非表示ASCII対応英数モード `com.apple.inputmethod.Roman` が登録されている。IMKは `setValue(_:forTag:client:)`（`kTextServiceInputModePropertyTag`）で現在のモードを通知してくる。

- `inputMode == .roman` の間、`handle(_:client:)` は先頭で `false` を返し全キーをクライアントへパススルーする（変換なし）
- Romanモードへの切替時、未確定入力があれば `fix(client:sender, skipStudy: true)` で確定し、候補ウィンドウを隠す
- 未知のモードIDは `.japanese` にフォールバックする（`GyaimController.inputMode(forTISIdentifier:)`、InputModeTestsで検証）

## IMEライフサイクル

```
activateServer(_:) → クリップボード取得, Secure Input診断, 文脈の引き継ぎ（後述）, 辞書start, モデル先読み（`aiRerankUseModelForFastContext` 時、`InProcessAIReranker.warmUp` をバックグラウンドで1回）, showWindow（位置計算は `showWindow: reportedLineRect=… source=…` として info で gyaim.log に残る。candidate-window.md）
deactivateServer(_:) → hideWindow, inputPatが空でなければfix(skipStudy: true), 辞書finish
```

**左文脈の寿命（ADR-035）**: モデルと ContextDict に渡す左文脈 `recentCommittedText`（確定語の連結、末尾80文字）はコントローラのインスタンス変数だが、IMK はアプリ・入力欄のフォーカス移動のたびにコントローラを作り直す（dogfood 10日間で1,887回、直前の確定から中央値14秒）。確定のたびに `CommittedContextStore.shared` へクライアントの bundle identifier をキーに同じテキストを記録し、まだ何も確定していないコントローラは `activateServer` で、同じ bundle の最終確定が `aiRerankFastContextCarryOverSeconds`（既定300秒、0で無効）以内なら、そのテキストを初期値として引き継ぐ。引き継いだコントローラは `Commit outcome` / `Fast context accepted detail` の payload に `contextInherited=true` を付け、`Fast context inherited: bundle=... chars=N` を1行出す。bundle が取れないクライアントは記録も引き継ぎもしない。deactivation 確定（skipStudy）は従来どおり文脈に加えない。保管庫は追記のたびに既存の本文の鮮度を見て、窓の外なら捨ててから追記する（BUG-044。以前は失効しても本文が残り、次の確定の後ろに 35 分前の文が付いて引き継がれた）。エントリには最後に確定した語と読み（`lastWord` / `lastReading`）も入り、コントローラの `lastCommittedWord` とともに引き継ぐ。`updatePrefixCandidates` はこれと今の入力から `WordSearch.compoundCompletions` を引き、該当候補を `compoundCompletions` として `buildPrefixCandidates` と背景レビューの入力に渡す（ADR-040、dictionary-system.md / ai-rerank.md）。

**左文脈診断（Left context probe）**: 変換の最初の打鍵（`startComposition`）で、`leftContextProbeEnabled`（既定 true）のとき `client.selectedRange()` とカーソル前 20 文字の `attributedSubstring(from:)` を試し、`Left context probe: bundle=… selectedRange=loc/len got=N commonSuffix=M ours=K` を info で 1 行残す。got は取れた文字数（取れなければ -1、selectedRange が NSNotFound なら `selectedRange=notFound`）、commonSuffix は取れた文字列と自前の文脈 `recentCommittedText` の末尾一致長。本文は記録しない。確定語の連結の代わりにクライアントの本文を文脈に使えるアプリがどれだけあるかを測るための診断で、集計が済んだら外す。

`SecureInputDiagnostics.checkAndLog()` はSecure Event Inputが有効なとき、所有PID・プロセス名（終了済みなら stale と明記）・復旧手順を `notice` レベルで記録する。`notice` は `loggingEnabled` に関係なく常時 `gyaim.log` へ書かれる（再発が稀で予期できないため）。同一所有者は10分間隔でしか再出力しない。検出後に確定が1回でも通れば（`recordCommittedText` が `noteConversion()` を呼ぶ）、その所有者はIMEを止めていないので、「変換は動いている」を1回だけ記録し、所有者が変わるか解除されるまで何も出さない（BUG-051）。

**重要**: deactivationで未確定入力がある場合はsenderをfix()に渡すこと。渡さないとクライアント取得に失敗しテキストが破棄される（Issue #13で修正済み）。一方、`inputPat` が空（`converting == false`）なら `fix()` を呼ばず状態だけリセットする。アプリ・入力欄間のフォーカス移動で `insertText("")` を繰り返さないため（BUG-032）。

## showCands() のページ送り

`showCands()` は `nthCand + 1` から `maxVisible` 個の候補を `CandidateWindow.updateCandidates()` に渡す。スペースキーで `nthCand` が進むと表示がスクロールする。

ページ情報の計算:
- `hasMore = (nthCand + 1 + maxCandList) < words.count`
- `hasPrev = nthCand > 0`

ひらがなフォールバック: 候補数が `CandidateDisplayMode.current.maxVisible` 未満の場合、ひらがなを候補に追加。

Prefix mode の候補順: `buildPrefixCandidates()` は raw `inputPat` を先頭に保ち、その後に辞書検索結果の先頭候補、外部候補（クリップボード、選択テキスト）、残りの辞書検索結果、ひらがなフォールバックを並べる（ADR-036。辞書候補が無ければ外部候補が raw の直後）。raw `inputPat` を先頭にすることで、短い prefix 入力や完全一致前の入力で `gu` → `具体的`、`maeno` → `前のめり` のような長い prefix 候補が Enter / deactivate で誤確定されるのを防ぐ。候補ウィンドウは `nthCand + 1` 以降を表示するため、打っている語が表示上の先頭、コピー後5秒以内のクリップボード候補や選択テキスト候補は 2 番目に出る。外部候補を確定すると `inputPat` を読みとして localdict に登録するが、改行を含むか 30 文字を超える文字列は登録しない（`shouldRegisterExternalCandidate`、ADR-036。挿入はする）。ただし、URLや `chrome-extension://...` のような URL scheme 形式の文字列、`sns_origination_identity_arn` のような snake_case 風ASCII識別子は外部候補から除外する。また `inputPat` に `?` / `!` / `？` / `！` が含まれる場合は、句読点付き文としての確定を優先し、外部候補を挿入・登録しない。`ha?` のように句読点付きで入力した場合は、fast-context heuristic が句読点を含まない長い local/study 候補を抑制し、`は？` のような句読点付き候補を守る。

## 既知の制約

- `handle(_:client:)` のclientはIMKTextInputだが、ターミナルアプリではCtrl+keyを横取りされる
- `routeEvent()` はstaticだがGyaimControllerのインスタンス状態に依存する引数を受け取る
