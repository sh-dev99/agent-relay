# Claude Code への送信

## Claude Code 同士で送る

`ListAgents` で開いている相手のセッションを確認し、`SendMessage` で送る。公式仕様では、受信設定が許せば作業中はツール呼び出しの合間に読み、待機中は新しいターンが始まる。実機では作業中に届いた例と、Desktop でターン終了まで保留された例がある。同じターンへの反映が必要な場合は、相手が作業を終える前の反応を確認する。[Claude Code のセッション間メッセージ](https://code.claude.com/docs/en/cross-session-messaging#message-delivery)

同じ端末の対象が空くのを待つなら、`notify_when_idle: true` で通知を受け取れる。通知は相手が次に待機状態になったときか終了したときに一度届く。通知だけを購読することもできる。[待機通知の仕様](https://code.claude.com/docs/en/cross-session-messaging#get-a-notice-when-another-session-goes-idle)

## 他のアプリやシェルから送る

```bash
python3 scripts/claude_send.py list
python3 scripts/claude_send.py send "$session_id" --sender "$sender_name" --message-id "$message_id" < "$body_file"
```

`list` には受信用ソケットのパスが確認できるセッションが出る。Desktop の Code タブが宛先なら、その会話を開いている受信プロセスを選ぶ。`send` では、一覧に出ない会話も探せる。プロセス ID（PID）かセッション ID（sessionId）を指定できる。セッション ID の先頭部分でも検索できる。

名前で指定すると、`~/.claude/sessions/*.json` の名前と会話記録の表示名（`custom-title`）を照合する。同じ sessionId の重複行は一つの会話として扱う。sessionId が異なる同名の候補があれば、起動中かどうかで選ばず、候補を表示して止まる。会話記録を読めなかった場合も名前での送信を見合わせる。候補の sessionId を指定し直す。

古い sessionId で指定したときは、セッション情報やアプリに残った対応記録から同じ会話と確認できる起動中の候補を探す。見つかれば送信先を標準エラー出力に表示する。この対応づけは記録に基づく。アプリの再起動後も同じ対応が残るかは未確認。

### 会話がアプリで開いていない場合

受信用ソケットが使えれば、そのまま送る。会話記録（`~/.claude/projects/<フォルダ名>/<sessionId>.jsonl`）だけが残っている場合、スクリプトはアプリで該当の会話を開いてから送る。この操作で画面がその会話へ切り替わる。画面を変えられないときは `--no-wake` を付ける。`--wake-timeout <秒>` は会話を開くときの待ち時間で、既定は 10 秒。

アプリが終了している、会話を開くための対応情報が残っていないなど、自動で開けない場合は、アプリで該当の会話を開いてから送る。ソケットも記録もない場合は終了コード `3`。

### 保存した会話について一問する場合

停止済みのローカル会話は `claude -p --resume "$session_id" "質問"` で再開できる。元の記録へ追記する必要がなければ `--fork-session` を併用すると、別 ID の会話に文脈を引き継げる。同じセッションを複数プロセスで同時に再開すると、同じ記録への書き込みが競合することがある。開いている相手のターンへ届けるときは、その受信プロセスを対象にする。[Claude Code の会話の分岐](https://code.claude.com/docs/en/sessions#branch-a-session)

### 受け取れない場合

外部プロセスからの送信には、受信側の `crossSessionInbound`（`/config` の「Messages from your other sessions」）が適用される。設定値がなければ両側の権限モードで判定する。既定の判定で保留された文は、対話ターミナルでは承認待ちになる。Desktop では承認ダイアログが出ず、既定で約5分後に期限切れになる。ユーザー設定で `accept` にすると配信を受け入れる範囲が全セッションに広がるため、変更はユーザーが判断する。[受信設定と制約](https://code.claude.com/docs/en/cross-session-messaging#control-inbound-messages)

## 結果を確認する

`--sender` を付けると送り主の行が増える。メッセージ ID は `--sender` を省略しても付く。同じ宛先と ID の `accepted` が記録されている場合は再送を止める。`unknown` の記録があれば、到達を確かめてから判断する。[到達と再送の共通手順](delivery.md)

ローカルの受信用ソケットは、正常に受け付けても応答の本文が空になる場合がある。結果の JSON には受付を示す `status: accepted` と、会話記録に同じ ID があるかを示す `arrival`（`confirmed` / `unconfirmed`）が入る。会話を開いた場合は `wake: opened` も入る。通信断などで送信結果が不明なら終了コード `1`。

## クラウド会話へ送る

```bash
python3 scripts/claude_send.py send "$cloud_session_id_or_url" "本文"
```

`session_01…` または `https://claude.ai/code/session_01...` を指定すると、`claude -p --cloud` を使う。ローカルの受信ソケットや画面を開く処理は使わず、返事を待たずに戻る。結果は `route: claude-cloud`、`arrival: unconfirmed`。Remote Control 宛てでは保留され、受け手の `crossSessionInbound` が `accept` でないと約 5 分で消えたという報告がある。[Claude Code の報告 #110970](https://github.com/anthropics/claude-code/issues/110970)

`claude_send.py` が直接受理するクラウド URL は `session_01...` のみで、`cshk_...` を含む URL の直接渡しは非対応（終了コード `3`）。`cshk_...` を渡された場合は、`~/.claude/sessions/*.json`（`bridgeSessionId`・`cwd`・`name`）や `claude_send.py list` で該当のローカル `sessionId` を特定して送り、1件に絞れなければ送る前に確認する。

## 新しい会話を作る

信頼済みフォルダで `claude --bg -n "$session_name" "最初の指示"` を実行すると、バックグラウンドの新規セッションができる。`claude agents --json` で一覧、`claude logs "$session_id"` で出力、`claude stop "$session_id"` で停止できる。Desktop に新しい会話を作る場合はアプリの新規セッション機能を使う。

## 確認できた範囲

Codex、Cursor、OpenCode、Grok Bot、シェルから届いた例がある。Claude Code 2.1.323 の Desktop では既存会話への受信と Antigravity への返信を確認した。macOS の赤いボタンでウィンドウを閉じても、読み込み済みの会話には届いた。ウィンドウを閉じた状態で未読み込みの会話を開いて送る動作は未確認。
