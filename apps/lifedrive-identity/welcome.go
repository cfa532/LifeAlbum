package main

import "errors"

const welcomeName = "Getting started with LePan.txt"
const welcomeText = `Welcome to LePan

Your phone is connected to your personal Files and Backups on this computer.

Files
Upload documents, create folders, and open or share items from the Files tab.
This guide is an ordinary file. You can move, rename, or delete it.

Backups
Choose the photos or folders you want to back up in Settings. Give LePan the
requested access on your phone. Check backup progress before deleting originals.
Files and Backups are separate areas of the same account.

Connect another phone
On a paired phone, open My devices and create a device invitation. Scan it on
the other phone, then approve that phone from My devices. Keep invitations private.
Pairing a second phone does not create another copy of this guide.

Keep access to your account
Forget this device removes this phone's saved identity; it does not delete your
files on the node. Keep another paired device manager before forgetting your
only phone. If every device has been forgotten, the node operator can reconnect
a phone to your existing account. An old first-setup QR code cannot do that.

Keep the server available
Leave the computer running Leither switched on and connected to the network.
If Files is unavailable, check the connection and try refreshing before removing
your identity or reinstalling the app.

Installer help (run on the computer hosting Leither)
npx --yes @inoku/lepan@latest --help

Upgrade LePan:
npx --yes @inoku/lepan@latest --upgrade

Renew an expired invitation before the first account is created:
npx --yes @inoku/lepan@latest --household

Reconnect a phone to an existing account (replace Owner with the account name):
npx --yes @inoku/lepan@latest --recover-device Owner

More help:
https://github.com/cfa532/lifedrive-installer/blob/main/USER_MANUAL.md
`

// A first login must arrive at a ready catalog, rather than racing a background
// migration on its first file listing. Called under the service's account lock.
func (s *service) prepareFirstFiles(u *user) error {
	if s.state.Version < catalogStateVersion {
		s.state.Version = catalogStateVersion
		if err := s.save(); err != nil {
			return err
		}
	}
	if u.CatalogMID == "" {
		// migrateCatalog resolves its MiMei before import/publication finishes.
		// Keep that tentative ID off the live account until migration succeeds,
		// so an interrupted attempt must resume import instead of skipping it.
		owner := *u
		mid, err := s.runtime.migrateCatalog(&owner, s.backupContainers(u))
		if err != nil {
			return err
		}
		u.CatalogMID = mid
		if err := s.save(); err != nil {
			return err
		}
	}
	if !u.WelcomeProvided {
		if err := s.runtime.addWelcomeFile(u); err != nil {
			return err
		}
		u.WelcomeProvided = true
		if err := s.save(); err != nil {
			return err
		}
	}
	owner := *u
	owner.CatalogArea = "files"
	_, err := s.runtime.catalogEntry(&owner, "drive_list", map[string]string{})
	return err
}

func (rt *runtime) addWelcomeFile(u *user) error {
	sid, err := rt.login(u)
	if err != nil {
		return err
	}
	// Use a dedicated private MiMei; never borrow or overwrite the avatar or
	// a user's document. The catalog transaction owns the file's reference.
	mid, err := rt.rpc.MMCreate(sid, rt.cfg.AppID, "lifedrive.welcome/v1", "welcome:"+u.ID, fileType, rt.cfg.PrivateRight)
	if err != nil || !validMID(mid) {
		return errors.New("could not create the getting-started file")
	}
	h, err := rt.rpc.MMOpen(sid, mid, "cur")
	if err != nil {
		return err
	}
	if err = rt.rpc.MFTruncate(h, 0); err == nil {
		var written int
		written, err = rt.rpc.MFSetData(h, []byte(welcomeText), 0)
		if err == nil && written != len(welcomeText) {
			err = errors.New("getting-started file was not saved completely")
		}
	}
	_ = rt.rpc.MMClose(h)
	if err != nil {
		return err
	}
	if _, err = rt.rpc.MMBackup(sid, mid, "Getting started", "delref=false"); err != nil {
		return err
	}
	stat, err := rt.rpc.FilesStat(sid, mimeiURL(mid, "last", "/"))
	cid := statHash(stat)
	if err != nil || !validSharedCID(cid) {
		return errors.New("could not read back the getting-started file")
	}
	_, err = rt.writeCatalog(u, "welcome-v1-"+u.ID, digest(welcomeText), func(tx *catalogTx) (map[string]any, error) {
		if tx.child(catalogRoot("files"), welcomeName) != "" {
			return map[string]any{"preserved_existing": true}, nil
		}
		_, err := tx.attach("files", "/"+welcomeName, "", cid, "file", int64(len(welcomeText)), "")
		return map[string]any{"created": err == nil}, err
	})
	if err != nil {
		return err
	}
	_, err = rt.publishCatalog(rt.userCatalog(u))
	return err
}
