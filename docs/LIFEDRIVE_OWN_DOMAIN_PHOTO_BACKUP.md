# Use your own domain for iPhone photo backup

Each node owner can use an address such as `photos.example.com`. The domain can
be managed by any DNS provider. No record in `lepan.org`, shared upload server,
or Cloudflare API key is required. All phones paired with that node discover the
same address through their existing authenticated connection.

This setup is for iPhone photo-change backup. Files backup and Android backup
continue to use their existing connection. It does not change iOS scheduling
or guarantee an immediate upload after a photo is taken.

Do not create the DNS record as part of node installation. First pair at least
one iPhone with the node. Create the record only when that paired iPhone will use
photo-change backup. The app still keeps Photos off until the user explicitly
enables it and grants photo access.

## Availability

The owner-domain setup command is implemented in source but has not yet been
published in an npm release. Use the updated `setup-photo-https.sh` and identity
service from this source revision. The iPhone must have a build containing
`LifeDrivePhotos`; the previously approved App Store app does not contain it.

Automatic certificate setup is built into the LifeDrive identity service and
works on Linux and macOS without nginx, Certbot or a DNS-provider credential.
The same ACME implementation is portable to Windows; packaging the Windows
identity service is separate work. Existing external-certificate configurations
remain supported through the [manual PEM setup](../apps/lifedrive-identity/README.md#configure-an-owners-node).

## Owner setup

1. Pair the iPhone with the node through the normal LifeDrive invitation flow.
   Pairing does not enable photo sync or iOS background photo upload.
2. Choose an unused hostname in a domain you control, for example
   `photos.example.com`. Use a dedicated hostname rather than the address of an
   existing website. The setting belongs to the node, so each phone does not
   need its own hostname.
3. At your DNS provider, create an **A record** pointing that hostname to the
   node's public IPv4 address. With Cloudflare, select **DNS only**. If you also
   publish an AAAA record, its IPv6 address must reach the same service.
4. Forward public TCP port **443** to the identity service's photo listener on
   the node and allow it through the firewall. The default private listener is
   port 8443, so a typical rule is WAN 443 → node 8443. Certificate validation,
   renewal and photo transfers all use this route; port 80 is not needed. A DNS
   record alone cannot get through
   carrier-grade NAT. Such nodes need a reachable endpoint or a TLS pass-through
   tunnel; this helper does not set up a tunnel. Keep the DNS record current if
   the public IP changes.
5. In the node's `lifedrive-identity` directory, run:

   ```bash
   bash setup-photo-https.sh \
     --domain photos.example.com \
     --agree-acme-terms
   ```

   Replace the example hostname with yours. The last option accepts Let's
   Encrypt's subscriber agreement. Run it as the account that runs Leither; it
   uses administrator access only to restart the LifeDrive identity service.
   Use `--photo-listen ADDRESS:PORT` only when the private listener should differ
   from `0.0.0.0:8443`.

   The identity service obtains the certificate with TLS-ALPN-01 on public 443,
   stores the ACME account and certificates in its private state directory, and
   renews them automatically. The helper restarts only LifeDrive identity and
   requires a publicly trusted local HTTPS handshake before reporting success.
   It does not restart Leither or modify a web server. The certificate authority's
   validation also confirms that public 443 reaches this node.
6. Open LePan on each paired iPhone. Under **Settings → Auto sync**, enable
   Photos and allow **Full Access**. Below **Wi-Fi only**, confirm that the
   photo-change backup status says enabled. No separate address needs to be
   entered on the phone. If LePan was already open during setup, close and reopen
   it to rediscover the endpoint.

The PhotoKit background upload extension is enabled only after this final app
step succeeds: the app must have an active paired credential, explicit Photos
consent, Full Access, and a successful readiness response from the HTTPS node.

## Changing the address later

Point the new hostname at the same node, then rerun the command with the new
`--domain`. Finish pending uploads first. If activation or certificate issuance
fails, the helper restores the previous private identity configuration and
restarts the identity service. ACME cache entries and timestamped configuration
backups may remain in the private state directory after an attempt.

After successful activation, the old hostname is no longer served by the photo
listener. Reopen LePan on each phone so it discovers the new address. Jobs
already queued against the old address may need to fail and retry; a domain
change is not a seamless migration of in-flight transfers. The helper does not
delete old DNS records or revoke old certificates.

The generated `nodes.lepan.org` hostname remains available through the identity
binary's `-configure-photo-acme auto` option when the corresponding DNS record
has been provisioned.

## Validation status

The implementation and helpers were checked statically. The TLS-ALPN-01
provisioning and domain-change paths have not yet been run against a live second
domain. The earlier MiniPC/cPhone background upload remains the
[recorded live verification](LIFEDRIVE_PHOTO_UPLOAD_FOLLOWUP.md).
