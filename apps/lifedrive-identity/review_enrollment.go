package main

import (
	"encoding/json"
	"errors"
	"os"
)

// This operator-only enrollment is disabled on ordinary household nodes. Its
// reusable secret grants access only to a newly created, non-administrator demo
// user. It never enrolls a reviewer into an existing household or exports an
// authority key. Each phone still signs with its own locally generated key.
func (s *service) issueReview(name string) error {
	if !s.cfg.ReviewEnrollment || !label(name) {
		return errors.New("review enrollment must be explicitly enabled and named")
	}
	for _, existing := range s.state.Users {
		if !existing.Review || existing.Admin {
			return errors.New("review enrollment requires a dedicated demo node")
		}
		if existing.Name == name {
			return errors.New("a demo user with that name already exists; preserve its original invitation")
		}
	}
	if len(s.state.Users) >= 64 {
		return errors.New("demo user limit reached")
	}
	u := &user{ID: randomID(), Name: name, Review: true, State: "provisioning", Revision: 1, Devices: map[string]*device{}}
	s.state.Users[u.ID] = u
	if err := s.save(); err != nil {
		return err
	}
	if err := s.runtime.provision(u); err != nil {
		return err
	}
	u.State = "active"
	if err := s.syncUser(u); err != nil {
		return err
	}
	result := s.invite("member", u.ID, "local-review")
	inv := s.state.Invitations[result["request_id"].(string)]
	inv.Review = true
	// Store reviewers need reusable access for future updates as well as the
	// first submission. Operators can revoke it or disable review enrollment.
	inv.Expires = 0
	result["expires"] = inv.Expires
	result["display_name"] = name
	if err := s.save(); err != nil {
		return err
	}
	return json.NewEncoder(os.Stdout).Encode(result)
}

func (s *service) acceptReview(inv *invitation, key string, r request) (any, error) {
	u := s.state.Users[inv.UserID]
	if !s.cfg.ReviewEnrollment || r.Op != "member.accept" || inv.Kind != "member" || inv.State != "pending" || (inv.Expires != 0 && inv.Expires < now()) ||
		u == nil || !u.Review || u.Admin || u.State != "active" {
		return nil, errors.New("review invitation is unavailable")
	}
	v := r.Values
	if !label(v["label"]) || (v["platform"] != "ios" && v["platform"] != "android") {
		return nil, errors.New("use a mobile device with a valid name")
	}
	if existing, d := s.findDevice(key); existing != nil {
		if existing.ID != u.ID || !active(d) {
			return nil, errors.New("device no longer authorized for this demo")
		}
		if err := s.syncUser(u); err != nil {
			return nil, err
		}
		return s.binding(u, d), nil
	}
	if len(u.Devices) >= 256 {
		return nil, errors.New("demo device limit reached; contact support")
	}
	d := &device{ID: randomID(), PublicKey: key, Label: v["label"], Platform: v["platform"], Manager: true, State: "active", AddedAt: now()}
	u.Devices[d.ID] = d
	u.Revision++
	s.audit(d.ID, u.ID, "review.device.enrolled")
	if err := s.syncUser(u); err != nil {
		return nil, err
	}
	return s.binding(u, d), nil
}
