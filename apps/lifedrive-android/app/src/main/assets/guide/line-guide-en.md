# LINE Backup Guide

Back up the LINE chats on your iPhone and read them in LePan on your phone. Messages and the other person's photo in one-to-one chats are encrypted before they leave your Mac. Files you export from LINE are included too.

You need a Mac, an iPhone with LINE, an encrypted backup of that iPhone on the Mac, a LePan account, and a phone already connected to LePan.

## 1. Get your LINE data ready

LePan reads your LINE messages from the iPhone's own backup on your Mac, not from LINE's servers. Prepare that backup first.

1. Connect your iPhone to the Mac and open **Finder** (or the Apple Devices app).
2. Choose **Back up all of the data on your iPhone to this Mac**, and turn on **Encrypt local backup**. Set a backup‑encryption password and save it in your password manager. LePan needs an encrypted backup to read LINE's data.
3. Choose **Back up now** and let it finish. Back up again whenever you want newer chats captured.

Message files — documents, and media that has expired — are not kept in the iPhone backup. To save a file, open it in LINE, use **Save** or **Share**, and put it in your Mac's **Downloads** folder. LePan matches an exported file to its message by size, so export it before the next backup.

## 2. Install and set up the Mac

1. Open the signed **LINE Backup** app and choose **Install** if asked.
2. If asked, allow LINE Backup **Full Disk Access** in **System Settings → Privacy & Security → Full Disk Access**. It needs this to read the iPhone backup. Reopen setup afterward.
3. Enter the **backup‑encryption password** you set in Finder, so the Mac can read LINE's data from the backup. It is stored in a protected file on your Mac; LePan never sends it anywhere.
4. Choose a **chat backup password** and save it in your password manager. Your chats are encrypted with it before they leave the Mac; you enter it on your phone to read them.
5. Choose your existing LePan connection. For a new node connection, enter its SSH connection name or address, choose a device invitation exported from **LePan → Settings → My devices**, and approve the matching code on your phone.
6. Choose **Enable automatic backup** when ready, or finish later. The installer never changes the phone's backup switch.

Once set up, the Mac checks for a newer iPhone backup about every six hours and sends any new LINE chats to your node. It runs only while the switch on your phone is on.

## 3. Start backing up

1. In LePan, open **Settings → Auto sync** and turn on **LINE**, if it is not already on.
2. Open **Synced → LINE backup** and turn on **Back up LINE**.
3. Keep your Mac awake, logged in, and connected to LePan, and keep **Back up this iPhone to this Mac** on so fresh chats land in the backup.
4. Pull down to refresh **Synced**. Check that **Last backup** and **Computer** update.

The first backup can take a while. Later backups run after each new iPhone backup, about every six hours, while the switch stays on and the Mac is available.

## 4. Read your backup

1. In **Synced**, open **LINE**.
2. If asked, enter the **chat backup password** you set on the Mac, and unlock.
3. Open a conversation. Use **Load earlier messages** to read older history. Tap an attachment to open it.

Both phones signed into the same LePan account can read the archive with that password.

## Everyday use

- **Pause backup:** turn off **Back up LINE** in Synced. Saved chats remain available.
- **Resume backup:** turn the same switch on again, and keep your Mac awake and connected.
- **Hide LINE:** turn off LINE in **Settings → Auto sync**. This hides it on this phone; backups and other phones are unchanged.
- **After restarting the Mac:** log in and let the connection and backup tasks resume.

## If something is missing

- **Last backup is old:** check that the Mac is awake, logged in, and connected to LePan, and that a recent **encrypted** iPhone backup exists. The Mac cannot read chats newer than the last iPhone backup.
- **A file attachment is missing:** LINE does not keep message files in the iPhone backup. Open it in LINE, save it to your Mac's **Downloads**, and let the next backup finish.
- **The password is rejected:** use the chat backup password you set on the Mac, not your LINE login or your iPhone backup‑encryption password.
