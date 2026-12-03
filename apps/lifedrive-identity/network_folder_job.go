package main

import (
	"errors"
	"log"
	"sort"
	"strconv"
	"strings"
	"time"
)

// A whole-tree copy from a network drive into Files, run by the node itself.
// The phone issues one command and may go away: committed files appear in the
// destination folder whatever happens to the phone, and a client that is open
// can watch progress. Jobs live in memory only; a restarted node drops the ones
// that had not finished, while every file they committed stays.

type importJob struct {
	ID          string
	OperationID string // the client's order, so a repeat finds this job
	UserID      string
	DeviceID    string
	DriveID     string
	Source      string
	Parent      string
	Name        string
	Started     int64
	State       string // copying, complete, failed
	Error       string
	Current     string
	FilesDone   int
	FilesTotal  int
	DoneBytes   int64
	TotalBytes  int64
}

type importStep struct {
	path    string // source path on the share
	version string
	parent  string // destination parent in Files
	name    string
	folder  bool
	size    int64
}

func (j *importJob) report() map[string]any {
	return map[string]any{"job_id": j.ID, "state": j.State, "error": j.Error, "current": j.Current,
		"files_done": j.FilesDone, "files_total": j.FilesTotal, "bytes_done": j.DoneBytes, "bytes_total": j.TotalBytes,
		"destination": joinPath(j.Parent, j.Name)}
}

// One command starts the copy; the reply is immediate so the phone can call it
// done. A clash at the destination root is refused synchronously, because that
// is the one mistake the person can fix right here in the picker.
func (s *service) networkImportFolder(u *user, d *device, r request) (any, error) {
	v := r.Values
	n := s.state.NetworkDrives[v["id"]]
	if n == nil || n.UserID != u.ID {
		return nil, errors.New("Network drive not found.")
	}
	if _, err := networkPath(v["path"]); err != nil || v["path"] == "" || v["path"] == "/" {
		return nil, errors.New("invalid network source")
	}
	name := v["name"]
	parent := v["destination_parent"]
	if parent == "" {
		parent = "/"
	}
	if strings.ContainsAny(name, "/\\") || name == "" || name == "." || name == ".." || len(name) > 255 {
		return nil, errors.New("invalid file name")
	}
	// A client whose reply was lost sends the same order again. It gets the job
	// the first one started, not a second copy, which the destination clash
	// below would refuse as if the copy itself had failed.
	if id := v["operation_id"]; id != "" {
		for _, job := range s.importJobs {
			if job.UserID != u.ID || job.OperationID != id {
				continue
			}
			if job.DriveID != v["id"] || job.Source != v["path"] || job.Parent != parent || job.Name != name {
				return nil, errors.New("operation ID reused with different input")
			}
			return job.report(), nil
		}
	}
	if err := s.ensureCatalog(u); err != nil {
		return nil, err
	}
	// The handler arrives with mu held; a catalog read runs with it released,
	// exactly as the request path does.
	owner, err := storageUser(u, "files")
	if err != nil {
		return nil, err
	}
	s.mu.Unlock()
	_, clash := s.runtime.catalogEntry(owner, "file_get_info", map[string]string{"path": joinPath(parent, name), "operation_id": randomID()})
	s.mu.Lock()
	if clash == nil {
		return nil, errors.New("An item with that name already exists in the destination folder.")
	}
	running := 0
	for _, existing := range s.importJobs {
		if existing.UserID == u.ID && existing.DriveID == v["id"] && existing.State == "copying" {
			running++
		}
	}
	if running >= 2 {
		return nil, errors.New("Two folder copies from this drive are already running.")
	}
	job := &importJob{ID: randomID(), OperationID: v["operation_id"], UserID: u.ID, DeviceID: d.ID, DriveID: v["id"],
		Source: v["path"], Parent: parent, Name: name, Started: now(), State: "copying"}
	if s.importJobs == nil {
		s.importJobs = map[string]*importJob{}
	}
	s.importJobs[job.ID] = job
	log.Printf("import job %s submitted: %s -> %s", job.ID[:8], job.Source, joinPath(parent, name))
	go s.runImportJob(job)
	return job.report(), nil
}

// Watching is optional by design: the job runs either way, and only an open
// client asks where it stands.
func (s *service) networkImportStatus(u *user, d *device, r request) (any, error) {
	job := s.importJobs[r.Values["id"]]
	if job == nil || job.UserID != u.ID {
		return nil, errors.New("This copy is no longer running on the node.")
	}
	return job.report(), nil
}

// The caller is the job's goroutine, which owns no locks; each call below takes
// the service lock exactly as the phone-driven request it replaces did.
func (s *service) runImportJob(job *importJob) {
	steps, err := s.planImportJob(job)
	if err == nil {
		s.mu.Lock()
		planned := job.FilesTotal
		total := job.TotalBytes
		s.mu.Unlock()
		log.Printf("import job %s planned: %d steps, %d bytes", job.ID[:8], planned, total)
		err = s.copyImportJob(job, steps)
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	job.Current = ""
	if err != nil {
		job.State, job.Error = "failed", err.Error()
		log.Printf("import job %s failed: %s", job.ID[:8], job.Error)
	} else {
		job.State = "complete"
		log.Printf("import job %s complete: %d files", job.ID[:8], job.FilesDone)
	}
	s.trimImportJobs(job.UserID)
}

// A stale phone listing is not the truth; plan from what the share shows now.
// A file source is one step; a folder is walked whole.
func (s *service) planImportJob(job *importJob) ([]importStep, error) {
	stat, err := s.jobStat(job, job.Source)
	if err != nil {
		return nil, err
	}
	if stat["folder"] != true {
		size := number(stat["size"])
		s.mu.Lock()
		job.TotalBytes += max(size, 1)
		job.FilesTotal++
		s.mu.Unlock()
		return []importStep{{path: job.Source, version: str(stat, "version"),
			parent: job.Parent, name: job.Name, folder: false, size: size}}, nil
	}
	var steps []importStep
	visited := map[string]bool{}
	var walk func(source, parent, name string, depth int) error
	walk = func(source, parent, name string, depth int) error {
		if depth > 128 || name == "" || name == "." || name == ".." || strings.ContainsAny(name, "/\\") {
			return errors.New("invalid file name")
		}
		if visited[source] {
			return errors.New("Repeated network folder")
		}
		visited[source] = true
		entries, err := s.jobBrowse(job, source)
		if err != nil {
			return err
		}
		destination := joinPath(parent, name)
		steps = append(steps, importStep{path: source, parent: parent, name: name, folder: true})
		for _, row := range entries {
			childName, childPath := str(row, "name"), str(row, "path")
			if row["folder"] == true {
				if err := walk(childPath, destination, childName, depth+1); err != nil {
					return err
				}
				continue
			}
			size := number(row["size"])
			steps = append(steps, importStep{path: childPath, version: str(row, "version"),
				parent: destination, name: childName, folder: false, size: size})
			s.mu.Lock()
			job.TotalBytes += max(size, 1)
			job.FilesTotal++
			s.mu.Unlock()
		}
		return nil
	}
	err = walk(job.Source, job.Parent, job.Name, 0)
	if err == nil && len(steps) == 0 {
		err = errors.New("This folder is empty.")
	}
	return steps, err
}

// jobStat shares jobBrowse's patience: the source may sit on a drive that is
// briefly unreachable, and an unattended copy should outlast that.
func (s *service) jobStat(job *importJob, path string) (map[string]any, error) {
	const attempts = 12
	for attempt := 0; ; attempt++ {
		u, d := s.jobDevice(job)
		if u == nil || d == nil {
			return nil, errors.New("device access revoked or not enrolled")
		}
		result, err := s.jobCall(func() (any, error) {
			return s.networkOperation(u, d, request{Op: "network.stat", Values: map[string]string{"id": job.DriveID, "path": path}})
		})
		if err != nil {
			permanent := strings.Contains(err.Error(), "revoked") || strings.Contains(err.Error(), "disconnected")
			if attempt < attempts && !permanent {
				time.Sleep(5 * time.Second)
				continue
			}
			return nil, err
		}
		return result, nil
	}
}

func (s *service) copyImportJob(job *importJob, steps []importStep) error {
	for _, step := range steps {
		if step.folder {
			if err := s.jobFolderCreate(job, step.parent, step.name); err != nil {
				return err
			}
			continue
		}
		if _, err := s.jobImportFile(job, step); err != nil {
			return err
		}
	}
	return nil
}

// The phone-driven copy checked clashes against a full Files listing before
// copying anything. The job has no listing to hold, so it asks the catalog for
// each target as it reaches it; the first clash stops the job with the same
// sentence, and whatever was committed stays.
func (s *service) jobImportFile(job *importJob, step importStep) (bool, error) {
	u, d := s.jobDevice(job)
	if u == nil || d == nil {
		return false, errors.New("device access revoked or not enrolled")
	}
	s.mu.Lock()
	job.Current = step.name
	s.mu.Unlock()
	if _, err := s.jobCatalogEntry(u, "file_get_info", map[string]string{"path": joinPath(step.parent, step.name)}); err == nil {
		return false, errors.New("An item with that name already exists in the destination folder.")
	}
	begin, err := s.jobCallRetry(func() (any, error) {
		return s.networkImport(u, d, request{Op: "network.import", Values: map[string]string{
			"id": job.DriveID, "path": step.path, "version": step.version, "size": strconv.FormatInt(step.size, 10),
			"destination_parent": step.parent, "name": step.name, "operation_id": randomID()}})
	})
	if err != nil {
		return false, err
	}
	uploadID := str(begin, "upload_id")
	if uploadID == "" {
		return false, errors.New("network import could not be prepared")
	}
	for {
		result, err := s.jobCallRetry(func() (any, error) {
			return s.networkImport(u, d, request{Op: "network.import_step", Values: map[string]string{
				"upload_id": uploadID, "operation_id": randomID()}})
		})
		if err != nil {
			return false, err
		}
		if str(result, "storage_state") == "committed" {
			s.mu.Lock()
			job.FilesDone++
			job.DoneBytes += max(step.size, 1)
			s.mu.Unlock()
			log.Printf("import job %s committed %s (%d bytes, %d/%d)", job.ID[:8], step.name, step.size, job.FilesDone, job.FilesTotal)
			return true, nil
		}
		// An accepted upload waits for the catalog worker to commit it, and that
		// worker needs the service lock this loop would otherwise hold: poll it
		// gently, exactly as the phone-driven copy did.
		if str(result, "storage_state") != "receiving" {
			time.Sleep(time.Second)
		}
	}
}

func (s *service) jobFolderCreate(job *importJob, parent, name string) error {
	u, _ := s.jobDevice(job)
	if u == nil {
		return errors.New("device access revoked or not enrolled")
	}
	result, err := s.jobCatalogEntry(u, "folder_create", map[string]string{
		"name": name, "parent_path": parent, "operation_id": randomID()})
	if err != nil {
		return err
	}
	if result["changed"] == false {
		return errors.New("An item with that name already exists in the destination folder.")
	}
	return nil
}

// Browse through the same operation a phone uses, including its SMB pool and
// busy gate. A share that is briefly unavailable -- a waking NAS, a hiccup on
// the LAN -- is worth waiting for, not failing an unattended copy on; only the
// answers that retrying cannot change end the job at once.
func (s *service) jobBrowse(job *importJob, path string) ([]map[string]any, error) {
	const attempts = 12
	for attempt := 0; ; attempt++ {
		u, d := s.jobDevice(job)
		if u == nil || d == nil {
			return nil, errors.New("device access revoked or not enrolled")
		}
		result, err := s.jobCall(func() (any, error) {
			return s.networkOperation(u, d, request{Op: "network.browse", Values: map[string]string{"id": job.DriveID, "path": path}})
		})
		if err != nil {
			permanent := strings.Contains(err.Error(), "revoked") || strings.Contains(err.Error(), "disconnected")
			if attempt < attempts && !permanent {
				time.Sleep(5 * time.Second)
				continue
			}
			return nil, err
		}
		rows, _ := result["entries"].([]map[string]any)
		return rows, nil
	}
}

// A catalog call in the request path's order: the drive lock for a mutation,
// the service lock released around the catalog itself.
func (s *service) jobCatalogEntry(u *user, op string, values map[string]string) (map[string]any, error) {
	if values["operation_id"] == "" {
		values["operation_id"] = randomID()
	}
	s.mu.Lock()
	owner, err := storageUser(u, "files")
	if err != nil {
		s.mu.Unlock()
		return nil, err
	}
	if err := s.ensureCatalog(u); err != nil {
		s.mu.Unlock()
		return nil, err
	}
	var unlock func()
	if !catalogReadOperation(op) {
		unlock = s.lockDrive(u.DriveMID)
	}
	s.mu.Unlock()
	result, err := s.runtime.catalogEntry(owner, op, values)
	if unlock != nil {
		s.mu.Lock()
		unlock()
		s.mu.Unlock()
	}
	return result, err
}

// One service-locked call, with the reply unwrapped to a map.
func (s *service) jobCall(body func() (any, error)) (map[string]any, error) {
	s.mu.Lock()
	result, err := body()
	s.mu.Unlock()
	if err != nil {
		return nil, err
	}
	m, _ := result.(map[string]any)
	return m, nil
}

// jobCall that waits out a busy share instead of failing an unattended copy.
func (s *service) jobCallRetry(body func() (any, error)) (map[string]any, error) {
	for attempt := 0; ; attempt++ {
		result, err := s.jobCall(body)
		if err == nil || attempt >= 60 || !strings.Contains(err.Error(), "busy") {
			return result, err
		}
		time.Sleep(time.Second)
	}
}

// Re-resolve the user and device on every step: pointers captured at submit
// time would go stale under state changes the job did not see.
func (s *service) jobDevice(job *importJob) (*user, *device) {
	s.mu.Lock()
	defer s.mu.Unlock()
	u := s.state.Users[job.UserID]
	if u == nil || u.State != "active" {
		return nil, nil
	}
	d := u.Devices[job.DeviceID]
	if d == nil || !active(d) {
		return nil, nil
	}
	return u, d
}

// Finished jobs linger only so a reopened client can see how they ended.
func (s *service) trimImportJobs(userID string) {
	var finished []*importJob
	for _, job := range s.importJobs {
		if job.UserID == userID && job.State != "copying" {
			finished = append(finished, job)
		}
	}
	sort.Slice(finished, func(i, j int) bool { return finished[i].Started < finished[j].Started })
	for len(finished) > 8 {
		delete(s.importJobs, finished[0].ID)
		finished = finished[1:]
	}
}
