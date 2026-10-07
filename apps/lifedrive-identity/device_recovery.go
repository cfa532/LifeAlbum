package main

import (
	"encoding/json"
	"errors"
	"os"
)

// Called only by the node-local CLI while holding the exclusive service lock.
// The invitation contains no account authority or existing device key.
func (s *service) issueDeviceRecovery(selector string) error {
	var owner *user
	for _, u := range s.state.Users {
		if u.ID == selector || u.Name == selector {
			if owner != nil {
				return errors.New("more than one user matches; use the exact user ID")
			}
			owner = u
		}
	}
	if owner == nil || owner.State != "active" || owner.Review {
		return errors.New("reconnect requires an existing active household user")
	}
	if len(owner.Devices) >= 256 {
		return errors.New("device history limit reached")
	}
	for id, inv := range s.state.Invitations {
		if inv.NodeRecovery && inv.UserID == owner.ID && inv.State == "pending" {
			delete(s.state.Invitations, id)
		}
	}
	if len(s.state.Invitations) >= 100 {
		return errors.New("too many pending invitations")
	}
	if err := s.prepareFirstFiles(owner); err != nil {
		return err
	}
	result := s.invite("device", owner.ID, "local-node-recovery")
	s.state.Invitations[result["request_id"].(string)].NodeRecovery = true
	result["display_name"] = owner.Name
	s.audit("local-node", owner.ID, "device.recovery.invited")
	if err := s.save(); err != nil {
		return err
	}
	return json.NewEncoder(os.Stdout).Encode(result)
}

// Normal device invitations still require approval by an enrolled manager.
// Only the protected journal entry created by the operator command can take
// this path. The phone proves possession of its new key in the usual request.
func (s *service) acceptDeviceRecovery(inv *invitation, key string, r request) (any, error) {
	u := s.state.Users[inv.UserID]
	if r.Op != "devices.request_binding" || inv.Kind != "device" || inv.Issuer != "local-node-recovery" ||
		u == nil || u.State != "active" || u.Review || (r.Values["platform"] != "ios" && r.Values["platform"] != "android") {
		return nil, errors.New("phone reconnect invitation is unavailable")
	}
	if inv.State != "reserved" {
		if inv.State != "pending" || len(u.Devices) >= 256 {
			return nil, errors.New("phone reconnect invitation is unavailable")
		}
		inv.PublicKey, inv.Label, inv.Platform = key, r.Values["label"], r.Values["platform"]
		inv.DeviceID, inv.State = randomID(), "reserved"
		u.Devices[inv.DeviceID] = &device{ID: inv.DeviceID, PublicKey: key, Label: inv.Label,
			Platform: inv.Platform, Manager: true, State: "active", AddedAt: now()}
		u.Revision++
		if err := s.save(); err != nil {
			return nil, err
		}
	}
	d := u.Devices[inv.DeviceID]
	if d == nil || d.PublicKey != key || !active(d) {
		return nil, errors.New("phone reconnect requires local repair")
	}
	if err := s.syncUser(u); err != nil {
		return nil, err
	}
	inv.State = "active"
	s.audit(d.ID, u.ID, "device.recovery.completed")
	if err := s.save(); err != nil {
		return nil, err
	}
	return s.binding(u, d), nil
}
