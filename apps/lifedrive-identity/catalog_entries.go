package main

import (
	"errors"
	"fmt"
	"sort"
	"strconv"
	"strings"
	"time"
)

func (ix *catalogIndex) list(area string, v map[string]string, driveMID, catalogMID string) (map[string]any, error) {
	root, err := normalizeDirectory(v["path"])
	if err != nil {
		return nil, err
	}
	o, err := catalogResolve(ix, area, root)
	if err != nil || o.Kind != "folder" {
		return nil, errors.New("lifedrive.drive.list_failed")
	}
	recursive := v["recursive"] != "false"
	folders := v["folders_only"] == "true"
	limit := int(parseInt64(v["limit"], 1000))
	if limit < 1 || limit > maxItems {
		return nil, errors.New("invalid page size")
	}
	cur, err := ix.cursor(v["cursor"], digest(area+root+fmt.Sprint(recursive, folders)), area, []string{o.ID})
	if err != nil {
		return nil, err
	}
	rows := []map[string]any{}
	sorted := map[string][]string{} // each folder's children, sorted once per page
	// Opt-in: a folder's own row has no size and changes only when the folder
	// itself does, so Synced asks for what is inside each one.
	var totals map[string]folderTotal
	if v["folder_totals"] == "true" {
		totals = ix.folderTotals(area)
	}
	for len(cur.Queue) > 0 && len(rows) < limit {
		frame := &cur.Queue[len(cur.Queue)-1]
		parent, err := ix.object(frame.ID)
		if err != nil || parent.Area != area || parent.Kind != "folder" {
			return nil, errors.New("catalog_cursor_changed: restart listing")
		}
		ids, ok := sorted[frame.ID]
		if !ok {
			ids = ix.childIDs(frame.ID)
			sorted[frame.ID] = ids
		}
		start := sort.Search(len(ids), func(i int) bool { return ix.objects[ids[i]].Name > frame.After })
		if start >= len(ids) {
			cur.Queue = cur.Queue[:len(cur.Queue)-1]
			continue
		}
		child := *ix.objects[ids[start]]
		frame.After = child.Name
		if folders && child.Kind != "folder" {
			continue
		}
		view, err := catalogView(ix, child)
		if err != nil {
			return nil, err
		}
		if totals != nil && child.Kind == "folder" {
			total := totals[child.ID]
			view["tree_size"] = total.size
			if total.modified > 0 {
				view["tree_modified_at"] = time.Unix(total.modified, 0).UTC().Format(time.RFC3339)
			}
		}
		rows = append(rows, view)
		if recursive && child.Kind == "folder" {
			if len(cur.Queue) > 256 {
				return nil, errors.New("folder hierarchy is too deep")
			}
			cur.Queue = append(cur.Queue, catalogFrame{ID: child.ID})
		}
	}
	next := ""
	if len(cur.Queue) > 0 {
		next = cursorEncode(cur)
	}
	return map[string]any{"drive_id": driveID, "drive_mid": driveMID, "catalog_mid": catalogMID, "storage_type": "database",
		"storage_model": "hybrid/v1", "storage_area": area, "root_path": root, "objects": rows, "recursive": recursive,
		"truncated": next != "", "next_cursor": next, "catalog_revision": fmt.Sprint(ix.revision), "node_staging": 1}, nil
}

// What a folder holds: the bytes in the live files anywhere below it, and the
// latest time one of them was committed on this node (a file's Modified is set
// when its row is written, so for a device backup that is when it last synced).
type folderTotal struct {
	size     int64
	modified int64
}

// One pass over the in-memory catalog, adding each live file to every folder
// above it. A file under a trashed folder is not live, so it counts nowhere.
func (ix *catalogIndex) folderTotals(area string) map[string]folderTotal {
	totals := map[string]folderTotal{}
	for _, o := range ix.objects {
		if o.Area != area || o.Trash || o.Kind == "folder" {
			continue
		}
		var above []string
		live := true
		for id, depth := o.Parent, 0; id != "" && depth < 256; depth++ {
			parent, ok := ix.objects[id]
			if !ok {
				break
			}
			if parent.Trash {
				live = false
				break
			}
			above = append(above, id)
			id = parent.Parent
		}
		if !live {
			continue
		}
		for _, id := range above {
			total := totals[id]
			total.size += o.Size
			if o.Modified > total.modified {
				total.modified = o.Modified
			}
			totals[id] = total
		}
	}
	return totals
}

// Filename search scans the in-memory catalog in object-ID order; nothing
// about names is stored beyond each object's own row.
func (ix *catalogIndex) search(area string, v map[string]string) (map[string]any, error) {
	query := strings.ToLower(strings.TrimSpace(v["query"]))
	if query == "" || len(query) > 256 {
		return nil, errors.New("enter a search query")
	}
	limit := int(parseInt64(v["limit"], 100))
	if limit < 1 || limit > 1000 {
		return nil, errors.New("invalid page size")
	}
	cur, err := ix.cursor(v["cursor"], digest("names/v3:"+area+query), area, nil)
	if err != nil {
		return nil, err
	}
	matches := []uint64{}
	after, _ := strconv.ParseUint(strings.TrimPrefix(cur.After, "n"), 36, 64)
	for id, o := range ix.objects {
		n, _ := strconv.ParseUint(id[1:], 36, 64)
		if n > after && o.Area == area && !o.Trash && strings.Contains(strings.ToLower(o.Name), query) {
			matches = append(matches, n)
		}
	}
	sort.Slice(matches, func(i, j int) bool { return matches[i] < matches[j] })
	objects := []map[string]any{}
	next := ""
	for _, n := range matches {
		if len(objects) == limit {
			next = cursorEncode(cur)
			break
		}
		o := *ix.objects["n"+strconv.FormatUint(n, 36)]
		cur.After = o.ID
		path, err := catalogPath(ix, o)
		if err != nil {
			return nil, err
		}
		if strings.HasPrefix(path, trashRoot+"/") {
			continue // inside a trashed folder
		}
		view, err := catalogView(ix, o)
		if err != nil {
			return nil, err
		}
		objects = append(objects, view)
	}
	return map[string]any{"objects": objects, "next_cursor": next, "catalog_revision": fmt.Sprint(ix.revision), "search_scope": "filenames"}, nil
}

func (ix *catalogIndex) trashList(area string, v map[string]string) (map[string]any, error) {
	cur, err := ix.cursor(v["cursor"], "trash:"+area, area, nil)
	if err != nil {
		return nil, err
	}
	after, _ := strconv.ParseUint(strings.TrimPrefix(cur.After, "n"), 36, 64)
	roots := []uint64{}
	for id, o := range ix.objects {
		n, _ := strconv.ParseUint(id[1:], 36, 64)
		if o.Trash && o.Area == area && n > after {
			roots = append(roots, n)
		}
	}
	sort.Slice(roots, func(i, j int) bool { return roots[i] < roots[j] })
	objects := []map[string]any{}
	next := ""
	for _, n := range roots {
		if len(objects) == 1000 {
			next = cursorEncode(cur)
			break
		}
		o := *ix.objects["n"+strconv.FormatUint(n, 36)]
		view, err := catalogView(ix, o)
		if err != nil {
			return nil, err
		}
		objects = append(objects, view)
		cur.After = o.ID
	}
	return map[string]any{"objects": objects, "next_cursor": next, "truncated": next != "", "catalog_revision": fmt.Sprint(ix.revision)}, nil
}

func checkRevision(o catalogObject, v map[string]string) error {
	if expected := v["expected_revision"]; expected != "" && expected != fmt.Sprint(o.Revision) {
		return fmt.Errorf("object_revision_conflict: current revision %d", o.Revision)
	}
	if expected := v["logical_id"]; expected != "" && expected != o.ID {
		return errors.New("object_revision_conflict: path now belongs to another object")
	}
	return nil
}

func (tx *catalogTx) copyTree(source, parent catalogObject, name string, budget *int) (catalogObject, error) {
	if *budget--; *budget < 0 {
		return source, errors.New("copy exceeds operation limit")
	}
	o := source
	o.ID = tx.newID()
	o.Parent = parent.ID
	o.Area = parent.Area
	o.Name = name
	o.Trash = false
	o.OriginalPath = ""
	o.Created = 0
	tx.store(o, nil)
	if source.Kind == "folder" {
		for _, id := range tx.childIDs(source.ID) {
			child, err := tx.object(id)
			if err != nil {
				return o, err
			}
			if _, err = tx.copyTree(child, o, child.Name, budget); err != nil {
				return o, err
			}
		}
	}
	return tx.object(o.ID)
}

// purge removes o and every live descendant. Objects trashed separately from
// inside it stay in Trash; they can be restored only to a chosen folder.
func (tx *catalogTx) purge(o catalogObject, budget *int) error {
	if *budget--; *budget < 0 {
		return errors.New("purge exceeds operation limit")
	}
	if o.Kind == "folder" {
		for _, id := range tx.childIDs(o.ID) {
			child, err := tx.object(id)
			if err != nil {
				return err
			}
			if err = tx.purge(child, budget); err != nil {
				return err
			}
		}
	}
	tx.remove(o)
	return nil
}

func (tx *catalogTx) mutate(area, op string, v map[string]string, driveMID string) (map[string]any, error) {
	result := map[string]any{"storage_area": area, "drive_mid": driveMID}
	var object catalogObject
	switch op {
	case "folder_create":
		name := cleanName(v["name"])
		parent, err := normalizeDirectory(v["parent_path"])
		if err != nil || name == "" {
			return nil, errors.New("invalid folder")
		}
		if object, err = tx.ensureFolder(area, joinPath(parent, name)); err != nil {
			return nil, err
		}
	case "object_move", "object_copy", "backup_copy_to_files":
		sourceArea := area
		if op == "backup_copy_to_files" {
			sourceArea = "backups"
			area = "files"
			result["storage_area"] = area
		}
		source, err := normalizeObjectPath(v["source_path"])
		if err != nil {
			return nil, err
		}
		o, err := catalogResolve(tx, sourceArea, source)
		if err != nil {
			return nil, err
		}
		if err = checkRevision(o, v); err != nil {
			return nil, err
		}
		dest, err := normalizeDirectory(v["destination_parent"])
		if err != nil {
			return nil, err
		}
		p, err := catalogResolve(tx, area, dest)
		if err != nil || p.Kind != "folder" {
			return nil, errors.New("destination folder not found")
		}
		name := cleanName(v["name"])
		if name == "" {
			name = o.Name
		}
		if existing := tx.child(p.ID, name); existing != "" && !(op == "object_move" && existing == o.ID) {
			return nil, errors.New("lifedrive.file.already_exists")
		}
		for ancestor, depth := p, 0; !strings.HasPrefix(ancestor.ID, "root:"); depth++ {
			if ancestor.ID == o.ID || depth > 256 {
				return nil, errors.New("lifedrive.folder.cycle")
			}
			if ancestor, err = tx.object(ancestor.Parent); err != nil {
				return nil, err
			}
		}
		if op == "object_move" {
			old := o
			o.Parent, o.Name = p.ID, name
			tx.store(o, &old)
			object, err = tx.object(o.ID)
		} else {
			budget := 100000
			object, err = tx.copyTree(o, p, name, &budget)
		}
		if err != nil {
			return nil, err
		}
		result["source_path"] = source
		result["destination_path"] = joinPath(dest, name)
	case "object_trash":
		path, err := normalizeObjectPath(v["path"])
		if err != nil {
			path, err = normalizeObjectPath(v["object_id"])
		}
		if err != nil {
			return nil, err
		}
		o, err := catalogResolve(tx, area, path)
		if err != nil {
			return nil, err
		}
		if err = checkRevision(o, v); err != nil {
			return nil, err
		}
		old := o
		o.Trash, o.OriginalPath = true, path
		tx.store(o, &old)
		object, _ = tx.object(o.ID)
		result["trash_path"] = trashRoot + "/" + o.ID
		result["original_path"] = path
	case "trash_restore", "object_purge":
		path := v["trash_path"]
		if path == "" {
			path = v["path"]
		}
		o, err := catalogResolve(tx, area, path)
		if err != nil || !o.Trash {
			return nil, errors.New("trash item not found")
		}
		if err = checkRevision(o, v); err != nil {
			return nil, err
		}
		if op == "object_purge" {
			budget := 100000
			if err = tx.purge(o, &budget); err != nil {
				return nil, err
			}
			result["purged"] = true
			result["trash_path"] = path
			break
		}
		if destination := v["destination_parent"]; destination != "" {
			if destination, err = normalizeDirectory(destination); err != nil {
				return nil, err
			}
			parent, err := catalogResolve(tx, area, destination)
			if err != nil || parent.Kind != "folder" {
				return nil, errors.New("restore destination not found")
			}
			o.Parent = parent.ID
		}
		if name := v["name"]; name != "" {
			if o.Name = cleanName(name); o.Name == "" {
				return nil, errors.New("invalid restore name")
			}
		}
		parent, err := tx.object(o.Parent)
		if err != nil {
			return nil, errors.New("restore destination no longer exists")
		}
		if parentPath, err := catalogPath(tx, parent); err != nil || strings.HasPrefix(parentPath, trashRoot+"/") {
			return nil, errors.New("restore parent folder first")
		}
		if tx.child(o.Parent, o.Name) != "" {
			return nil, errors.New("lifedrive.file.already_exists")
		}
		old, _ := tx.object(o.ID)
		o.Trash, o.OriginalPath = false, ""
		tx.store(o, &old)
		object, _ = tx.object(o.ID)
		result["restored"] = true
		result["trash_path"] = path
		result["path"], _ = catalogPath(tx, object)
	default:
		return nil, errors.New("unsupported catalog mutation")
	}
	if object.ID != "" {
		view, err := catalogView(tx, object)
		if err != nil {
			return nil, err
		}
		result["object"] = view
		result["objects"] = []map[string]any{view}
	}
	return result, nil
}

var errCatalogUploadConflict = errors.New("upload conflict")

// attach places content at path. An existing file is replaced only when the
// caller names the content it expects there; identical content is a repeat.
// parentID, when set, is the folder the upload was bound to at its start.
func (tx *catalogTx) attach(area, path, parentID, cid, kind string, size int64, expected string) (catalogObject, error) {
	var parent catalogObject
	var err error
	if parentID != "" {
		if parent, err = tx.object(parentID); err != nil {
			return parent, fmt.Errorf("%w: destination no longer exists", errCatalogUploadConflict)
		}
		if p, err := catalogPath(tx, parent); err != nil || strings.HasPrefix(p, trashRoot+"/") {
			return parent, fmt.Errorf("%w: destination was deleted", errCatalogUploadConflict)
		}
	} else if parent, err = tx.ensureFolder(area, parentPath(path)); err != nil {
		return parent, err
	}
	name := baseName(path)
	o := catalogObject{Parent: parent.ID, Area: area, Name: name, CID: cid, Kind: kind, Size: size}
	var previous *catalogObject
	if existing := tx.child(parent.ID, name); existing != "" {
		old, err := tx.object(existing)
		if err != nil {
			return o, err
		}
		if old.Kind == "folder" || ((expected == "" || expected != old.CID) && old.CID != cid) {
			return o, fmt.Errorf("%w: a different file already uses this name", errCatalogUploadConflict)
		}
		previous = &old
		o.ID, o.Created = old.ID, old.Created
	} else if expected != "" {
		return o, fmt.Errorf("%w: file changed before replacement", errCatalogUploadConflict)
	} else {
		o.ID = tx.newID()
	}
	if previous != nil && previous.CID == o.CID && previous.Size == o.Size && previous.Kind == o.Kind {
		return *previous, nil // the same file again: nothing to change
	}
	tx.store(o, previous)
	return tx.object(o.ID)
}
