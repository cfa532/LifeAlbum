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

Automatic certificate setup supports an existing Linux/systemd node with nginx,
the LifeDrive identity service, and Python 3.9 or later. Other platforms or HTTPS
servers can use the [manual certificate setup](../apps/lifedrive-identity/README.md#configure-an-owners-node).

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
4. Forward public TCP ports **80 and 443** to nginx on the node, and allow them
   through its firewall. Port 80 is used for certificate issuance and renewal;
   photo transfers use HTTPS on port 443. A DNS record alone cannot get through
   carrier-grade NAT. Such nodes need a reachable endpoint or a TLS pass-through
   tunnel; this helper does not set up a tunnel. Keep the DNS record current if
   the public IP changes.
5. In the node's `lifedrive-identity` directory, run:

   ```bash
   sudo bash setup-photo-https.sh \
     --domain photos.example.com \
     --agree-acme-terms
   ```

   Replace the example hostname with yours. The last option accepts Let's
   Encrypt's subscriber agreement. The command detects the existing service's
   installation directory, service account and IPv4 HTTPS bind. If it reports
   several possible binds, add `--https-listen 192.168.1.10:443`, using the
   address on which your nginx should serve this hostname.

   The helper obtains a trusted certificate, enables automatic renewal, configures
   the photo route, and restarts only the LifeDrive identity service. It verifies
   the local nginx-to-identity HTTPS route before reporting success. It does not
   restart Leither. An external connection from the phone confirms public
   reachability; a successful local check alone does not verify router forwarding.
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
`--domain`. Finish pending uploads first. The helper keeps the old HTTPS route
available while requesting the new certificate, and keeps certificate copies in
separate directories for each hostname. If activation fails, it restores the
previous route, identity binary/configuration and any replaced renewal hook.
Issued certificates and setup backups may remain on disk after a failed attempt.

After successful activation, the old hostname is no longer served by the managed
photo route. Reopen LePan on each phone so it discovers the new address. Jobs
already queued against the old address may need to fail and retry; a domain
change is not a seamless migration of in-flight transfers. The helper does not
delete old DNS records or revoke old certificates.

Existing commands using the generated `nodes.lepan.org` hostname remain valid.
Operators deploying a candidate identity binary can also append
`--domain photos.example.com` to the original positional setup command.

## Validation status

Shell and embedded Python syntax and the patch were checked statically. The
owner-domain provisioning and domain-change paths have not been run against a
second live domain, and no automated tests were run. The earlier MiniPC/cPhone
background upload remains the [recorded live verification](LIFEDRIVE_PHOTO_UPLOAD_FOLLOWUP.md).
