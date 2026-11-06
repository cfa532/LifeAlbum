# 微信備份設定和操作說明

## 在手機上啟用功能

1. 開啟樂盤 → 設定 → 自動同步，開啟「微信」。
2. 「已同步 → 聊天備份」會顯示微信。「備份微信」開關仍保持關閉。
3. 完成下方節點和 Mac 設定後，再開啟「備份微信」。

啟用功能時，如果「檔案」中沒有任何語言版本的微信指南，會建立英文版和目前應用程式語言版。只要已有其中一份，就不會建立或覆寫任何指南。關閉設定中的微信開關，會隱藏已同步頁面的微信項目並暫停後續備份；已有備份和指南會保留。

## 備份範圍

Mac 會擷取選定桌面帳號中已有的聊天文字、圖片、影片、文件及快取語音，使用聊天備份密碼加密後上傳。資料庫金鑰、圖片金鑰和備份密碼不會傳到節點。手機首次解鎖後會安全儲存衍生金鑰。

先同步最近月份的聊天及附件，再逐月往前備份歷史記錄。更新時，既有備份仍可查看。點選聊天中的附件即可開啟；完整歷史同步完成後，也可透過迴紋針瀏覽全部附件。遺失的原件需先在 Mac 微信中下載。SILK 語音會保留，可匯出，但暫不支援應用程式內播放。

圖片會以一般解碼圖片開啟及分享，無須另行下載原始檔；微信原始容器保留在備份中。文件保留原始檔名及檔案類型，讓手機選擇適合的應用程式開啟。

再次開啟聊天列表、聊天訊息或附件列表時，會先顯示快取內容，再於背景重新整理。聊天會保留已載入的歷史記錄與閱讀位置。快取頁面以加密方式儲存，重新啟動應用程式後也能還原。清除快取或登出會移除本機副本，不影響節點上的備份。

在聊天頂部下拉可載入更早一個月的訊息；在底部上拉可取得最新已備份的訊息。頂部按鈕同樣可載入更早的訊息。一般更新應用程式會保留加密聊天快取；重新啟動只會重建記憶體快取。

原始 `.dat` 圖片會保留；可查看的解碼預覽需要在 Mac 私下儲存獨立圖片金鑰。本機快取的本人、聯絡人、群組及發言人頭像會單獨加密並重複使用，每張最多 200 KB，不限制數量或總大小。

Windows 仍需開發和測試；下列電腦步驟適用於 macOS。僅儲存在手機的歷史記錄，需先透過微信的遷移功能移到電腦。

## 準備 LifeDrive 節點

1. 安裝或升級到包含加密聊天接收器的 LifeDrive 版本。節點不必另外安裝微信接收服務；Mac 擷取工具仍需獨立安裝。
2. 在手機「設定 → 我的裝置」新增裝置，將邀請檔私下交給節點管理員。
3. 管理員以執行 LifeDrive 的使用者執行以下指令。將目錄佔位符替換為實際帳號服務安裝目錄，以及私有設定中的 `state_dir`。範例為 Linux AMD64；其他平台請用對應檔名。

```sh
RECEIVER="<LifeDrive identity directory>/lifedrive-wechat-receiver-linux-amd64"
STATE_DIR="<identity configuration state_dir>"
"$RECEIVER" -configure -config "$STATE_DIR/wechat-receiver.json" \
  -invitation "/private/path/invitation.json"
```

4. 核對節點和手機的驗證碼，在手機核准「WeChat backup」。指令會建立私有裝置檔、權杖檔與接收器設定。LifeDrive 約五秒內自動啟動接收器。
5. 管理員將連線權杖與節點 SSH 位址私下交給 Mac 使用者。不要把權杖貼到聊天或原始碼。從舊版遷移時，先停止原本的 `wci-serve.service` 以釋放 8787 連接埠；不必重新啟動 Leither。

權杖檔通常是 `wechat-receiver.json` 同目錄中的 `wechat-token`。已有接收器可用 `-device <原 device.json> -token-file <原權杖檔>` 取代 `-invitation`，保留原裝置身分和封存。

## 準備 Mac

1. 將簽署的 `WeChat Backup.app` 安裝至 `~/Applications/`，將獨立腳本 `wci-chat-push.sh` 安裝至 `~/.local/bin/` 並給予執行權限，確認可用 `sqlite3`。
2. 選擇正確微信帳號，透過外部金鑰工具在本機取得資料庫金鑰。LifeDrive 不包含金鑰擷取；目前 macOS 工具需要獨立設定並變更 SIP。資料庫金鑰應留在 Mac。

開始備份前，開啟「系統設定 → 隱私權與安全性 → 檔案與檔案夾 → WeChat Backup」，允許存取微信。此權限與 SIP 分開，必須由你親自授權。日常備份讀取已儲存的金鑰；開啟資料庫時出現「operation not permitted」不表示需要關閉 SIP。如果更新工具後權限無法保持開啟，請讓安裝管理員使用固定 Developer ID 簽署的 `WeChat Backup.app` 應用程式套件，重新開啟系統設定並重新授予微信存取權限。

3. 在私有檔案 `~/.wci-chat-password` 第一行儲存聊天備份密碼，並另存於密碼管理器。它與微信登入密碼及連線權杖不同。
4. 用私有編輯器建立 `~/.wci-chat.env`，替換帳號、資料庫完整路徑及權杖。`WCI_OWNER` 是實際微信 ID，不含帳號資料夾的額外後綴。

```sh
WCI_OWNER='wxid_example'
WCI_DBDIR='/Users/yourname/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_example_abcd/db_storage'
WCI_TOKEN='<shared token from the node>'
WCI_KEYS="$HOME/.config/wxcli/config.json"
WCI_PASSWORD_FILE="$HOME/.wci-chat-password"
WCI_STATE="$HOME/.lifealbum-wechat/chat"
WCI_ENDPOINT='http://127.0.0.1:18787/chat-ingest'
```

5. 將兩個私有檔案權限設為 600。保留 `~/.lifealbum-wechat/chat`，其中存有封存加密參數。更改密碼檔不會重設已有封存的密碼。
6. 替換 SSH 使用者和節點位址，建立加密連線：

```sh
ssh -N -o ExitOnForwardFailure=yes -o ServerAliveInterval=60 \
  -L 18787:127.0.0.1:8787 <user>@<node-address>
```

保持連線開啟。本機 HTTP 位址透過 SSH 通道傳輸，不要換成遠端明文 HTTP。也可用既有 SSH 金鑰和節點位址設定 `com.inoku.wci-tunnel.plist` 自動重新連線。

## 首次備份

1. 在手機「已同步 → 聊天備份」開啟「備份微信」。
2. 確認 Mac 可連接節點，然後執行：

```sh
"$HOME/.local/bin/wci-chat-push.sh"
```

3. 等待指令結束。在手機已同步頁面下拉重新整理，檢查「上次備份」和「電腦」。
4. 開啟微信項目，選擇「輸入聊天備份密碼」，輸入 Mac 上設定的密碼並點「解鎖」。
5. 開啟會話，用「載入更早的訊息」讀取較早月份。「搜尋聊天」只篩選會話名稱和最新訊息預覽，不會搜尋全部歷史訊息。

設定好排程後，Mac 每分鐘檢查開關，發現開啟後開始擷取，之後保持開啟時約每小時擷取。照片和檔案的「立即同步」不會啟動微信擷取。

## 啟用每小時備份

首次備份成功後，在包含 `com.inoku.wci-chat-push.plist` 的目錄執行一次：

```sh
mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
umask 077
touch "$HOME/Library/Logs/wci-chat-push.log"
sed "s|__HOME__|$HOME|g" com.inoku.wci-chat-push.plist \
  > "$HOME/Library/LaunchAgents/com.inoku.wci-chat-push.plist"
launchctl bootstrap "gui/$(id -u)" \
  "$HOME/Library/LaunchAgents/com.inoku.wci-chat-push.plist"
```

Mac 必須已登入、保持喚醒且可連接節點。工作每分鐘檢查開關，發現開啟後開始擷取，之後約每小時擷取；睡眠中的電腦無法嚴格按小時執行。結果儲存在 `~/Library/Logs/wci-chat-push.log`。

## 日常操作和疑難排解

- 立即備份：保持「備份微信」開啟，在 Mac 手動執行擷取指令。
- 暫停：關閉已同步中的「備份微信」。正在執行的擷取可能仍會完成。關閉自動同步設定中的微信，也會隱藏其項目。
- 重新顯示：在自動同步設定開啟微信，準備好後再開啟已同步中的「備份微信」。已有指南不變。
- 重新啟動後：登入 Mac、恢復 SSH 通道，或等待已設定的通道工作自動重連。節點接收器會隨 LifeDrive 服務執行。
- 備份時間未更新時，檢查電腦連線並手動執行指令查看錯誤。連線失敗不代表備份已關閉。
- 權杖錯誤時，核對 Mac 和節點的私有權杖；資料庫錯誤時，檢查帳號、路徑及金鑰；密碼錯誤時，使用該封存原先的聊天備份密碼。
- 上次備份代表成功接收封存，包括沒有新訊息的執行；它不保證電腦擁有手機全部歷史。發布未完成時請稍後重新整理。
- 保留密碼和封存狀態資料夾。新手機需再次解鎖封存。在「我的裝置」撤銷接收器權限，不會刪除既有備份。
