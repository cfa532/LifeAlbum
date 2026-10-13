package main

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
	owner := *u
	owner.CatalogArea = "files"
	_, err := s.runtime.catalogEntry(&owner, "drive_list", map[string]string{})
	return err
}
