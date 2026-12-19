# BUG-051: Secure Event Input が報告されたまま変換できている間、「変換不能」の通知が出続ける

- **Issue**: なし（2026-12 のログの集計で発見。診断の元は issue #85）
- **発見日**: 2026-12-19
- **影響**: `gyaim.log` に「Secure Event Input is active ... Japanese conversion is unavailable」が 12 月だけで 361 回（所有者 loginwindow、10 分おき）。その間も変換は通常どおり動いており、通知と通知の間に数十件ずつ確定している（例: 12/01 17:33〜17:55 の 3 区間で 64 / 66 / 63 件）。`notice` はログ設定に関係なく常時書かれるので、設定を切っていても増える。本当に入力不能になったときの通知が埋もれる。
- **原因**: `SecureInputDiagnostics.checkAndLog()` は `IsSecureEventInputEnabled()` が true なら「キーがIMEを迂回して変換不能」と断定していた。loginwindow が所有者として残っていても、キーがIMEへ届く状態がある（12/01〜12/15 の 2 週間、解除の記録なしに続いた）。同一所有者は 10 分ごとに再出力する作りなので、同じ内容が出続けた。
- **修正**: 検出後に確定が通ったら（`recordCommittedText` → `noteConversion()`）、その所有者はIMEを止めていないとみなす。次の activate で「still reported ... but the IME still converts」を 1 回だけ記録し、所有者が変わるか解除されるまで黙る。確定が 1 件も通っていない間は従来どおり 10 分おきに再出力する。最初の通知の文面は「If key events bypass the IME, ...」と断定をやめた。判定は純粋関数 `report(...)` に分けた。
- **検証**: `SecureInputDiagnosticsTests.testOwnerThatLetsConversionThroughIsReportedOnceThenLeftAlone` が、初回・確定あり・記録済み・確定なしで時間経過・所有者交代の各場合を固定する。実機での再現（loginwindow 所有の状態を作る）はしていない。
- **教訓**: OS の状態フラグから症状を断定しない。症状そのもの（確定が通るか）を観測できるなら、それで確かめる。
- **関連ADR / PR**: ADR-023、issue #85
