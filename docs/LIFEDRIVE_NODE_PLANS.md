# Deferred paid-node design note

This is a future design note only. Payment products, billing services, node
entitlements, paid-node checks and enforcement switches are intentionally absent
from the current application code. Current backup and photo-upload behavior must
remain unchanged until the commercial service is designed and approved.

The subscription would belong to a node, identified by its exact node ID. A
household member could start the purchase from either the iOS or Android app, but
the phone and household user would not become the entitlement owner.

The eventual authoritative record should live in a LifeDrive billing service:

- A node row keyed by `node_id`, containing the derived access state and
  active-through time.
- Store grant rows keyed by provider and a unique provider purchase identifier,
  containing the node ID, product, environment, state, validity and last
  verification time.

The billing service would verify Apple transactions through Apple's server
interfaces and Google purchase tokens through the Google Play Developer API.
The node could cache a short-lived signed result for display or offline use, but
that cache would not be the payment database. The managed DNS service would
check the billing service directly before creating or renewing a hosted record.

## Deferred provisioning sequence

Installing a node must not create `<node-id>.nodes.lepan.org` or request a
certificate. Managed photo infrastructure should be provisioned lazily:

1. An iPhone is successfully paired with the node.
2. The user explicitly enables Photos in Auto sync and grants Full Access.
3. The paired request proves the node and device relationship.
4. Only then may a future enrollment service create the managed DNS record,
   obtain HTTPS and return readiness to the app.
5. The app enables its PhotoKit background upload extension only after the node
   confirms that HTTPS photo upload is ready.

Pairing alone is a minimum eligibility condition, not consent to photo backup.
An Android-only node does not need the iPhone photo-upload hostname. Disabling
photo sync should revoke that device's photo-upload consent; retention and DNS
cleanup periods still need a product decision before automation is built.

The current iOS implementation already defaults Photos to off and enables the
PhotoKit upload extension only after explicit photo consent and a successful
`photos.configure`/`photos.status` exchange with a paired, HTTPS-ready node.

## Work intentionally deferred

- App Store and Play subscription products.
- StoreKit and Play Billing purchase and restore screens.
- The billing database, store verification, server notifications and refunds.
- Signed node entitlement issuance and verification.
- Paid-node enforcement and its rollout switch.
- Automatic Cloudflare DNS and certificate enrollment.
- Subscription transfer, recovery, cancellation and cross-store duplicate rules.
