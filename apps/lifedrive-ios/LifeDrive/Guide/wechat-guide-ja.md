# WeChatバックアップの設定と操作

## スマートフォンで機能を有効にする

1. LePan → 設定 → 自動同期でWeChatをオンにします。
2. 同期済み → チャットのバックアップにWeChatが表示されます。「WeChatをバックアップ」はオフのままです。
3. 以下のノードとMacの設定を終えてから、バックアップスイッチをオンにしてください。

ファイルにWeChatガイドが一つもない場合、英語版とアプリの言語版を作成します。いずれかの言語版が既にあれば、追加作成や上書きはしません。設定のWeChatをオフにすると同期済みの項目が非表示になり、以降のバックアップを停止します。保存済みの履歴とガイドは残ります。

## バックアップの対象

Mac上の選択したWeChatアカウントに存在するチャット本文を取得し、チャットバックアップ用パスワードで暗号化してアップロードします。ノードは暗号化されたアーカイブを保存します。各スマートフォンは初回にパスワードを求め、派生キーを安全に保存します。暗号化された添付ファイルのバックアップは開発中で、写真、動画、音声は種類の表示のみになることがあります。

ローカルにキャッシュされた連絡先とグループのアイコンも、暗号化されたチャット索引に保存され、ロック解除後に会話一覧へ表示されます。取得できない場合は既定のアイコンを表示し、インターネットから画像URLを取得することはありません。

Windowsは開発とテストが必要です。以下のコンピュータ手順はmacOS用です。スマートフォンにしかない履歴は、先にWeChatの移行機能でコンピュータに用意してください。

## LifeDriveノードを準備する

1. 暗号化チャット受信機能を含むLifeDriveをインストール、または更新します。ノードに別のWeChat受信サービスをインストールする必要はありません。Macの取得ツールは別途インストールします。
2. スマートフォンの設定 → 自分のデバイスでデバイスを追加し、招待ファイルをノード管理者に安全に渡します。
3. 管理者はLifeDriveの実行ユーザーで次のコマンドを実行します。ディレクトリの例を実際のアカウントサービスの場所と非公開設定の `state_dir` に置き換えます。Linux AMD64の例なので、他の環境では適切な実行ファイル名を使ってください。

```sh
RECEIVER="<LifeDrive identity directory>/lifedrive-wechat-receiver-linux-amd64"
STATE_DIR="<identity configuration state_dir>"
"$RECEIVER" -configure -config "$STATE_DIR/wechat-receiver.json" \
  -invitation "/private/path/invitation.json"
```

4. ノードとスマートフォンの確認コードを照合し、スマートフォンで「WeChat backup」を承認します。デバイスファイル、トークンファイルと受信設定が作成され、LifeDriveが約5秒以内に受信機能を起動します。
5. 管理者は接続トークンとノードのSSHアドレスをMacのユーザーに安全に渡します。トークンをチャットやソースコードに貼り付けないでください。従来の `wci-serve.service` がある場合は、一度停止してポート8787を解放します。Leitherの再起動は不要です。

通常、トークンは `wechat-receiver.json` と同じディレクトリの `wechat-token` に保存されます。既存の登録を使う場合は `-invitation` の代わりに `-device <既存 device.json> -token-file <既存トークンファイル>` を指定すると、登録とアーカイブを維持できます。

## Macを準備する

1. 署名済みの `WeChat Backup.app` を `~/Applications/` に、専用スクリプト `wci-chat-push.sh` を `~/.local/bin/` に配置して実行権限を付け、`sqlite3` が使えることを確認します。
2. 対象のWeChatアカウントを選び、外部キーツールでローカルのデータベースキーを取得します。LifeDriveはキー取得機能を含みません。現在のmacOS向け方法には専用の設定とSIPの変更が必要です。データベースキーはMacに保管します。

バックアップ開始前に「システム設定 → プライバシーとセキュリティ → ファイルとフォルダ → WeChat Backup」でWeChatへのアクセスを許可してください。この権限はSIPとは別で、本人による許可が必要です。通常のバックアップは保存済みキーを読み取ります。データベースを開く際の「operation not permitted」は、SIPを無効にする必要があることを意味しません。ツール更新後に権限をオンに保てない場合は、管理者に同じDeveloper IDで署名した`WeChat Backup.app`バンドルの使用を依頼し、システム設定を開き直してWeChatへのアクセスを再許可してください。

3. `~/.wci-chat-password` の最初の行にチャットバックアップ用パスワードを保存し、パスワードマネージャーにも保管します。WeChatのログインパスワードや接続トークンとは別です。
4. 非公開のエディタで `~/.wci-chat.env` を作成し、アカウント、データベースの絶対パス、トークンを置き換えます。`WCI_OWNER` はアカウントフォルダの追加サフィックスを除いた実際のWeChat IDです。

```sh
WCI_OWNER='wxid_example'
WCI_DBDIR='/Users/yourname/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_example_abcd/db_storage'
WCI_TOKEN='<shared token from the node>'
WCI_KEYS="$HOME/.config/wxcli/config.json"
WCI_PASSWORD_FILE="$HOME/.wci-chat-password"
WCI_STATE="$HOME/.lifealbum-wechat/chat"
WCI_ENDPOINT='http://127.0.0.1:18787/chat-ingest'
```

5. 二つの非公開ファイルの権限を600にします。`~/.lifealbum-wechat/chat` には暗号化設定があるため保持してください。パスワードファイルを変更しても既存のアーカイブのパスワードは変わりません。
6. SSHユーザーとノードアドレスを置き換えて暗号化接続を確立します。

```sh
ssh -N -o ExitOnForwardFailure=yes -o ServerAliveInterval=60 \
  -L 18787:127.0.0.1:8787 <user>@<node-address>
```

接続を開いたままにします。ローカルのHTTPはSSH内を通るので、リモートの平文HTTPに変更しないでください。既存のSSHキーとノードアドレスを使って `com.inoku.wci-tunnel.plist` を設定すれば、自動再接続も利用できます。

## 最初のバックアップ

1. スマートフォンの同期済み → チャットのバックアップで「WeChatをバックアップ」をオンにします。
2. Macからノードに接続できる状態で実行します。

```sh
"$HOME/.local/bin/wci-chat-push.sh"
```

3. 完了を待ち、スマートフォンの同期済みを下に引いて更新します。前回のバックアップとコンピュータを確認します。
4. WeChatを開き、チャットバックアップ用パスワードを入力して「ロック解除」を押します。
5. 会話を開き、必要に応じて「以前のメッセージを読み込む」を使います。チャット検索は会話名と最新のプレビューを絞り込み、全メッセージの本文検索は行いません。

スマートフォンのスイッチは次回以降の取得を許可しますが、その場でMacの取得を開始しません。写真やファイルの「今すぐ同期」もWeChat取得を開始しません。

## 1時間ごとの取得を設定する

最初のバックアップ成功後、`com.inoku.wci-chat-push.plist` があるディレクトリで一度実行します。

```sh
mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
umask 077
touch "$HOME/Library/Logs/wci-chat-push.log"
sed "s|__HOME__|$HOME|g" com.inoku.wci-chat-push.plist \
  > "$HOME/Library/LaunchAgents/com.inoku.wci-chat-push.plist"
launchctl bootstrap "gui/$(id -u)" \
  "$HOME/Library/LaunchAgents/com.inoku.wci-chat-push.plist"
```

Macへのログイン、スリープしていないこと、ノードへの接続が必要です。読み込み時と約1時間ごとに実行します。スリープ中は正確な毎時実行はできません。結果は `~/Library/Logs/wci-chat-push.log` に保存されます。

## 日常操作と問題への対処

- 今すぐ保存する場合は、バックアップスイッチをオンにしたままMacで取得スクリプトを実行します。
- 一時停止する場合は、同期済みのバックアップスイッチをオフにします。実行中の取得は完了する場合があります。自動同期設定のWeChatをオフにすると項目も非表示になります。
- 再表示する場合は、自動同期設定でWeChatをオンにし、準備後に同期済みのバックアップスイッチをもう一度オンにします。既存のガイドは保持します。
- 再起動後はMacにログインしてSSH接続を戻すか、設定済みのトンネルの自動再接続を待ちます。ノード側はLifeDriveサービスに従って起動します。
- バックアップ時刻が古い場合は、接続を確認し、Macのスクリプトを手動実行してエラーを調べます。接続エラーはスイッチがオフという意味ではありません。
- トークンエラーはMacとノードの値を照合します。データベースエラーはアカウント、パス、キーを確認します。パスワードエラーはそのアーカイブに最初に設定したパスワードを使います。
- 前回のバックアップは新着がない実行も含む受信成功時刻です。スマートフォンの全履歴がMacにあることの保証ではありません。公開処理中は少し待って更新してください。
- パスワードと状態フォルダを保持します。新しいスマートフォンでは再びロック解除が必要です。自分のデバイスで受信側の権限を取り消しても、既存のバックアップは削除しません。
