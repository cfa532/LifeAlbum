package chatarchive

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"wechat-ingester/internal/archive"
	"wechat-ingester/internal/lifedrive"
)

type Deletions struct {
	Revision int64            `json:"revision"`
	Cutoffs  map[string]int64 `json:"cutoffs"`
}

func FetchDeletions(endpoint, token, app, account string) (Deletions, error) {
	var policy Deletions
	q := url.Values{"app": {app}, "account": {account}}
	request, err := http.NewRequest(http.MethodGet, strings.TrimSuffix(endpoint, "/chat-ingest")+"/chat-deletions?"+q.Encode(), nil)
	if err != nil {
		return policy, err
	}
	request.Header.Set("Authorization", "Bearer "+token)
	response, err := (&http.Client{Timeout: 30 * time.Second}).Do(request)
	if err != nil {
		return policy, err
	}
	defer response.Body.Close()
	if response.StatusCode == 404 {
		return policy, nil
	} // pre-deletion receiver; the identity service still rejects stale uploads once a deletion exists.
	if response.StatusCode != 200 {
		return policy, fmt.Errorf("could not read the chat deletion policy (HTTP %d)", response.StatusCode)
	}
	err = json.NewDecoder(io.LimitReader(response.Body, 8<<20)).Decode(&policy)
	return policy, err
}
func ReadDeletions(c *lifedrive.Client, app, account string) (Deletions, error) {
	var out Deletions
	if app != "WeChat" {
		return out, nil
	}
	if !accountRE.MatchString(account) {
		return out, fmt.Errorf("invalid chat account")
	}
	value, err := c.Backup("chat.deletions", map[string]string{"archive": path.Join(c.Device.SyncRoot, app, account)}, nil)
	if err != nil {
		if strings.Contains(err.Error(), "not available in household mode") {
			return out, nil
		}
		return out, err
	}
	b, err := json.Marshal(value)
	if err != nil {
		return out, err
	}
	err = json.Unmarshal(b, &out)
	return out, err
}
func checkDeletions(c *lifedrive.Client, m *Manifest) error {
	p, err := ReadDeletions(c, m.App, m.Account)
	if err != nil {
		return err
	}
	if m.DeletionRevision != p.Revision {
		return fmt.Errorf("chat history changed after this capture; capture again so deleted history is not restored")
	}
	c.ChatRevision = p.Revision
	return nil
}

// ApplyCutoffs affects this capture's temporary plaintext only, never the user's original WeChat databases.
func ApplyCutoffs(root string, p Deletions) error {
	paths, err := filepath.Glob(filepath.Join(root, "conversations", "*.json"))
	if err != nil {
		return err
	}
	for _, file := range paths {
		id := strings.TrimSuffix(filepath.Base(file), ".json")
		cutoff := p.Cutoffs[id]
		if cutoff == 0 {
			continue
		}
		data, err := os.ReadFile(file)
		if err != nil {
			return err
		}
		var conversation archive.Conversation
		if err = json.Unmarshal(data, &conversation); err != nil {
			return err
		}
		kept := conversation.Messages[:0]
		for _, message := range conversation.Messages {
			if message.Time.Unix() > cutoff {
				kept = append(kept, message)
			}
		}
		conversation.Messages = kept
		// Per-message attachments in the retained messages are the only references to this conversation's past data.
		conversation.Media = nil
		data, err = json.Marshal(conversation)
		if err != nil {
			return err
		}
		if err = os.WriteFile(file, data, 0600); err != nil {
			return err
		}
	}
	return nil
}
func attachmentAllowed(item *archive.Attachment, cutoffs map[string]int64) bool {
	ids := append([]string{item.ConversationID}, item.ConversationIDs...)
	hasReference := false
	for _, id := range ids {
		if id == "" {
			continue
		}
		hasReference = true
		cutoff := cutoffs[id]
		if cutoff == 0 {
			return true
		}
		if t, ok := item.ConversationTimes[id]; ok {
			if t > cutoff {
				return true
			}
		}
	}
	return !hasReference
}

// Cache only public salt/check-file fingerprints, never a password or derived key.
var archiveKeyFingerprints sync.Map

func checkArchiveKey(c *lifedrive.Client, m *Manifest, existing map[string]string) error {
	if m.KeyFingerprint == "" {
		return nil
	}
	cid := existing[path.Join(c.Device.SyncRoot, m.App, m.Account, "key.json")]
	if cid == "" {
		return nil
	}
	fingerprint, ok := archiveKeyFingerprints.Load(cid)
	if !ok {
		data, err := ReadCiphertext(c, m.App, m.Account, "key.json")
		if err != nil {
			return err
		}
		sum := sha256.Sum256(data)
		fingerprint = hex.EncodeToString(sum[:])
		archiveKeyFingerprints.Store(cid, fingerprint)
	}
	if fingerprint.(string) != m.KeyFingerprint {
		return fmt.Errorf("this account already has a backup with different encryption settings; restore the original archive state and password before backing it up")
	}
	return nil
}
