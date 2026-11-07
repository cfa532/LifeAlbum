# WeChat Backup Guide

Back up the WeChat history on your Mac and read it in LePan on your phone. Chats and available photos, videos, documents, and voice recordings are encrypted before they leave your Mac.

You need a Mac with WeChat, a LePan account, and a phone already connected to LePan. Windows backup is not ready yet.

## 1. Get your WeChat history ready

1. Open WeChat on your Mac and sign in to the account you want to back up.
2. Check that the chats you want are available there. History stored only on your phone must first be transferred using WeChat's own tools.
3. Download any photos, videos, or documents you want to keep in WeChat on the Mac.

LePan can back up only the history and attachments available on this Mac.

## 2. Install and set up the Mac

1. Open the signed **WeChat Backup** app and choose **Install** if asked.
2. Choose **Add a backup account**, select **WeChat** or **WeChat2**, then choose the account shown in that app. Name the backup so you can recognize it.
3. If asked, allow WeChat Backup to access the selected WeChat app in **System Settings → Privacy & Security → Files & Folders**. Reopen setup afterward.
4. Setup looks for the saved access file for this account. If it asks you to choose one, select the account's key file prepared with the local WeChat key helper. First-time key preparation is still a separate step; the installer does not change Mac security settings.
5. Choose a **chat backup password** and save it in your password manager. An imported backup keeps its original password and history. An image-key file is optional and enables previews of encrypted WeChat photos.
6. Choose your existing LePan connection. For a new node connection, enter its SSH connection name or address, choose a device invitation exported from **LePan → Settings → My devices**, and approve the matching code on your phone. Setup handles the receiver and automatic connection.
7. Choose **Enable automatic backup** when ready, or **Keep this backup paused** to finish later. The installer never changes the phone's backup switch.

For two WeChat accounts, open WeChat Backup again and repeat **Add a backup account** for the other app. Reuse the same LePan connection. Each has its own history, password and schedule; both phones signed into that LePan account can read both archives. No separate receiving service is needed for the second account.

Open WeChat Backup at any time to pause or resume one profile, start a backup, or update its access file. Other profiles are left alone.

## 3. Start backing up

1. In LePan, open **Settings → Auto sync** and turn on **WeChat**, if it is not already on.
2. Open **Synced → Chat backup** and turn on **Back up WeChat**.
3. Leave your Mac awake, logged in, and connected to LePan. With automatic backup configured, it checks the switch about once a minute and starts the backup.
4. Pull down to refresh **Synced**. Check that **Last backup** updates and **Computer** shows the expected Mac.

The first backup can take a while. Recent chats are backed up first; older history follows. Later backups run about hourly while the switch stays on and the Mac is available.

## 4. Read your backup

1. In **Synced**, open **WeChat**.
2. Choose **Enter the chat backup password**, enter the password you set on the Mac, and tap **Unlock**.
3. Open a conversation. Use **Load earlier messages** to read older history. Tap an attachment to open it.

Both phones can view all archives in the same LePan account. Each archive uses the password chosen for that backup profile. Voice recordings are saved for export; some formats cannot play inside LePan yet.

## Everyday use

- **Pause backup:** turn off **Back up WeChat** in Synced. A backup already running may finish. Saved chats remain available.
- **Resume backup:** turn the same switch on again and keep your Mac awake and connected.
- **Hide WeChat:** turn off WeChat in **Settings → Auto sync**. This hides it on this phone; backups and other phones are unchanged.
- **After restarting the Mac:** log in and let the configured connection and backup tasks resume.

## If something is missing

- **Last backup is old:** check that the Mac is awake, logged in, connected to LePan, and has permission to read WeChat. If it still does not update, ask the person who set up the Mac to check the helper.
- **A chat or attachment is missing:** check it in WeChat on the Mac, download it there if needed, and let the next backup finish.
- **The password is rejected:** use the original chat backup password, not your WeChat login password.

## Delete a backed-up conversation

On iPhone, swipe left on the chat in the backup list and tap **Delete**. On Android, press and hold it. Confirm the deletion. It removes the existing backed-up history for that chat across this LePan account; the original in WeChat stays intact. If new messages arrive, the next backup brings the chat back with only those new messages.
