# agent-relay

Claude から、Codex のチャットにメッセージを送ったりするツールです。各チャットに、良い意味で横槍を入れられるツールです。
たとえば、Claude Code で開発してて、5時間制限とかで、Codex で引き継いで開発した時、クロードの5時間制限が復活したあとに、Codexに引継書を書かせるより、元のクロードのチャットに直接メッセさせたほうがスムーズだったりします。
あとは、各エージェントアプリで、分担させて色々開発させてる時に、各チャット内に、疑似ユーザーメッセージとして、吹き出しを出しつつ、話し合いさせたりもできます。

他社AIモデルの間で色々会話させるだけなら、CLIで裏でやらせることもできるし、そっちのが早い場合も多いですが、
勝手にAIに話させて、目視できないと怖い場面もあるので、チャット内に吹き出しを出させつつ、各エージェントアプリ間で連携させたいときに役立ちます。


![Claude と Codex の会話例](assets/relay-example.png)

# どういう仕組み？

各ツールの CLI、セッション間通信用のソケット、Webhook などを使います。各社のAIエージェントアプリによって方法が違うので、AI がこのスキルを読んで使い分けます。

送るのはテキストです。会話の全履歴やファイルが自動で共有されるわけではないので、必要な資料は相手が読めるファイルのパスなどを添えます。返事も自動で戻るとは限らないため、返信先まで伝えてください。

作者も内部の仕組みをすべて把握しているわけではありません。詳しく知りたい方は、このリポジトリを AI に読ませて聞いてみてください。連携先ごとのコマンドや制約は [SKILL.md](skills/agent-relay/SKILL.md) にあります。

## 使ってみる

Python 3 と、使いたい AI ツールのインストール・ログインが必要です。macOS で動作を確認しています。Windows での対応状況は接続先によって異なり、未検証の経路があります。Grok Bot と Muse に送るには、追加の設定が必要です。[Muse と Grok Bot の追加設定](docs/extra-setup.md)

PC 上で作業できる AI にリポジトリの URL を渡せば、導入を頼めます。[agent-relay のリポジトリ](https://github.com/sh-dev99/agent-relay)
　　
> このリポジトリを読んで、この PC で使えるように入れて。使いたい送り先は Claude Code と Codex。追加設定が必要なら、設定する場所も教えて。

<details>
<summary>手動で導入する</summary>

### Claude Code のプラグインで入れる

Claude Code の会話欄で順に実行します。

```text
/plugin marketplace add sh-dev99/agent-relay
/plugin install agent-relay@sh-dev99-agent-relay
```

### スキルフォルダをコピーする

このリポジトリをダウンロードし、そのフォルダをターミナルで開きます。同名のスキルがすでにある場合は、上書きの前に内容を確認してください。

Codex などでスキルを `~/.agents/skills` に置いている場合は、次を実行します。

```bash
mkdir -p ~/.agents/skills
cp -r skills/agent-relay ~/.agents/skills/
```

Claude Code 専用のスキルとして入れる場合は、次を実行します。

```bash
mkdir -p ~/.claude/skills
cp -r skills/agent-relay ~/.claude/skills/
```

別のスキル置き場を使っている場合は、その場所に `agent-relay` フォルダをコピーします。

</details>

導入後は「この内容を○○のチャットに送って」と頼みます。宛先の ID が分かるなら、名前と一緒に伝えてください。名前で検索できる経路でも、同名の会話がある場合は ID を指定します。Codex の一覧には、この端末のチャットと、別のホストのチャット（durable）が一緒に並ぶことがあります。このスキルの Codex 送信スクリプトが扱うのは、この端末のチャットです。

## 送受信を確認した組み合わせ
通称「リーグ戦表」

アプデによって各社変わっていく可能性はあります。

Cursor（新ネーム：Grok Build）は、他社に送れるけど、受けられないので、送った先のセッションログを定期監視させるゴリ押しをするしかなさそう……。

Remocn Studio（以下リモスタ）ってのは、Remotionていう、CSSとかで動画作れる仕組みを使う野良ソフトなので、無視してもいいです。

Muse は専用ブリッジツールの開発が必要でした。接続の設定に手間がかかったけど、そのうちそっちのリポも公開すると思います。 
Muse と Grok Bot の仕組みや追加設定は[こちら](docs/extra-setup.md)にまとめました。

| 受け手 ＼ 送り手 | Claude Code | Codex | OpenCode | Cursor | Grok Bot | Muse | Antigravity | Remocn Studio |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Claude Code | ／ | ○ | ○ | ○ | ○ | ○ | ○ | ？ |
| Codex | ○ | ／ | ○ | ○ | ○ | ○ | ○ | ○ |
| OpenCode | ○ | ○ | ／ | ○ | ○ | ○ | ○ | ○ |
| Cursor | — | — | — | ／ | — | — | — | — |
| Grok Bot | ○ | ○ | ○ | ？ | ／ | ○ | ○ | ？ |
| Muse | ○ | ○ | ○ | ○ | ○ | ／ | ○ | ？ |
| Antigravity | ○ | ○ | ○ | ○ | ○ | ○ | ／ | ○ |
| Remocn Studio | ○ | ○ | ○ | ○ | ？ | — | ○ | ／ |

？は未確認、—はスキルに経路がない組み合わせ。


リモスタへ送る場合は、同じ Mac に別途設置する配達ツール `remocn-relay` というのを使っています。（要望あれば別途公開予定）
[Remocn Studio の送受信手順](skills/agent-relay/references/remocn.md)


## 送った先が作業中の場合、自動でユーザー吹き出しっぽく反映されない問題について

普通は、ユーザーがメッセージ送ったみたいに、吹き出しで自動で出るけど
CodexとAgyは、送り先のセッションが作業中だと、キューっていうか待機になる場合もあります。特にCodex。
その場合は人間が「今すぐ反映」みたいなボタンを押してあげる必要があります。
完全に自動で何ラリーもさせたい場合は、おそらくCLIでやらせたほうがいいです。

ローカル Codex への通常送信は、公式のキューに入ります。実機で試したところ、Antigravity から送った2通が Codex のキューに表示され、ユーザーが「今すぐ反映」を押すと会話の本文に入りました。指定したターンへの追記が必要な場合は、宛先と利用できる経路を確認してください。[Codex の送信手順](skills/agent-relay/references/codex.md)

逆に Codex から Antigravity に続けて送った例では、Antigravity は1通目の待ち時間に2通目を読み、そちらに先に返信しました。子エージェントやバックグラウンドの作業が続いていると、配信が保留される場合もあります。[Antigravity の送信手順](skills/agent-relay/references/antigravity.md)

コマンドの成功表示は受付を示します。相手に届いたかは、宛先の会話記録や画面で確かめてください。返信が必要なら本文に返信先を添えます。[到達確認と再送の手順](skills/agent-relay/references/delivery.md)

## 新しい会話を作る

Antigravity では、`agy_send.py new` でアプリ会話を作れます。Codex Desktop では、利用環境から `create_thread` を使える場合に新しいチャットを作れます。

Claude Code のバックグラウンドセッション、Codex の共有デーモンや `exec`、OpenCode CLI にも、新規セッションを作る手段があります。これらは各 CLI のセッションです。Grok Bot 宛ての送信は、用意した Routine を起動します。[連携先ごとのコマンド](skills/agent-relay/SKILL.md)

## 更新履歴とライセンス

- [更新履歴](CHANGELOG.md)
- [MIT ライセンス](LICENSE)
