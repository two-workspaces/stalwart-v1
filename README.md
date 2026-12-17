# Deploy and Host Stalwart on Railway

[![Deploy on Railway](https://railway.com/button.svg)](https://railway.com/new/template/stalwart-1?referralCode=sLjDXb&utm_medium=integration&utm_source=button&utm_campaign=stalwart-1)

[Stalwart](https://stalw.art/) is an all-in-one mail and collaboration server written in Rust — SMTP, IMAP, POP3, JMAP, CalDAV, CardDAV, and a full web admin in a single binary, with built-in spam filtering, DKIM/SPF/DMARC/ARC, and encryption at rest.

**Read this before deploying: on Railway this is a mailbox server, not an MX.** Inbound mail from the internet cannot reach it — Railway's TCP proxy answers on a port it assigns you, and an MX record cannot carry a port, so other mail servers have no way to connect. Outbound SMTP is blocked entirely below the Pro plan. What works well here is JMAP and the web admin over your Railway domain, IMAP and submission for your own clients through TCP proxies, and CalDAV/CardDAV. For a public mail domain that receives on port 25, run Stalwart somewhere you control the ports.

## About Hosting Stalwart

Stalwart keeps its entire state in two places: `/etc/stalwart` holds the pointer to the store, and `/var/lib/stalwart` holds the RocksDB store itself — accounts, mailboxes, and every setting made in the web UI. Railway attaches one volume per service, so this template relocates both onto a single volume at `/data` before the server starts. Without that, a redeploy would drop the server back into first-run bootstrap mode with the previous mailboxes gone. The web admin is served over plain HTTP on port 8080, which is exactly what Railway's edge wants to talk to; TLS is terminated at Railway's proxy on your public domain.

## Common Use Cases

- A JMAP backend for a webmail front-end, served over your Railway domain with no extra ports involved.
- A CalDAV/CardDAV server for calendars and contacts, without a second service to run.
- A mailbox host for your own IMAP clients, each configured with the port Railway's TCP proxy hands out.
- An internal mail sink for staging: point an app's SMTP client at the submission proxy and inspect what it sends.

## Dependencies for Stalwart Hosting

- A Railway volume (created by this template) for the mail store.
- A Railway domain for the web admin and JMAP; a TCP proxy per protocol you want to reach from a client.
- The Pro plan, if the server needs to send mail at all.

### Deployment Dependencies

- [Stalwart documentation](https://stalw.art/docs/)
- [Stalwart source](https://github.com/stalwartlabs/stalwart)
- [Railway TCP proxy docs](https://docs.railway.com/networking/tcp-proxy)
- [Railway outbound networking docs](https://docs.railway.com/networking/outbound-networking)

### Implementation Details

**The app lives in a thin wrapper around the official `stalwartlabs/stalwart` image. The wrapper relocates the two persistent paths onto the single Railway volume mounted at `/data`, and finishes Stalwart's first-run setup for you.**

1. Deploy, then open the generated domain at `/admin`. Sign in as `admin`. The password is the part after `admin:` in the `STALWART_RECOVERY_ADMIN` variable.
2. There is no setup wizard to go through. Stalwart's wizard can't sign in behind Railway's TLS, so the first boot does the same job: **Server Hostname** is your Railway domain, TLS certificates stay with Railway's edge, logs go to Railway's log pane, and DKIM keys are generated. The first mail domain is your Railway domain, unless you set `STALWART_DEFAULT_DOMAIN` before the first deploy. You can add more domains in the admin afterwards.
3. Create your accounts under **Directory** in the admin.
4. JMAP and the web admin need nothing further — both are served over the Railway domain. For IMAP or SMTP submission clients, add a TCP proxy per protocol (Settings → Networking → TCP Proxy): 993 for IMAP over TLS, 465 for submission over TLS. Railway answers on a port of its choosing, such as `shuttle.proxy.rlwy.net:15140`, and that port is what your client must use. Pointing a custom domain at the proxy replaces the hostname only — the port stays.

**OAuth clients:** Stalwart 1.0 refuses clients it doesn't know. A webmail or other app signing in with OAuth needs a client under Directory → OAuth Clients that lists every scope the app asks for, or sign-in fails with `invalid_scope`. The [JMAP Webmail template](https://railway.com/deploy/stalwart-webmail?referralCode=sLjDXb) needs mail, contacts, calendars, files and security.

**Upgrading to 1.3.1:** nothing to do. Mail, accounts and settings carry over. 1.3.0 and 1.3.1 fix 18 security advisories, among them outbound mail to MTA-STS domains that skipped certificate checks and spoofed `From` addresses passing DMARC. The first boot adds the booking page, meeting poll and video provider permissions to the default roles once and fetches WebUI 2.3, which their pages need. Custom roles aren't changed. What you may notice:
- Public booking, poll, video and RSVP pages are served under `/book`, `/poll`, `/video` and `/rsvp` on your domain.
- RSVP links in invitations sent before 1.3 keep working until they expire (90 days by default).
- An OpenID Connect directory no longer has the `trustedProvider` setting. If your identity provider sits on a private address, list its host name or address under the `tenantTrustedDestinations` system setting.
- Events now allow up to 100 attendees by default (was 20), unless you set `maxAttendees` yourself.

**Upgrading to 1.2.4:** nothing to do. Mail, accounts and settings carry over. The first boot adds the new branding and messaging gateway permissions to the Administrator role once and fetches WebUI 2.2, which the new Branding page needs. Custom roles aren't changed. What you may notice:
- A server first deployed between 7 and 9 December 2026 has no web admin (`/admin` answers 404), because the WebUI released on 7 December needs Stalwart 1.2.4. This update brings the admin back.
- Settings are now migrated at startup, and the log says `Configuration migrated from version 0 to 1` once.
- Custom calendar templates (`emailTemplate`, the alarm `template` and `httpRsvpTemplate`) are removed. Invitation and alarm emails and the RSVP page use the built-in templates with your branding, set under Settings → Branding.
- Logos set on tenants, domains or in the Enterprise settings move to the branding settings by themselves.
- Alerts: `emailAlert` is now `channel`. Existing email alerts keep working, but any JSON config or script that sets the old name must use the new one.

**Upgrading to 1.2.3 (from 1.2.1 or earlier):** mail, accounts and settings carry over, and the role permissions need nothing new. Three things to check:
- Update the spam filter rules once, so the new QR-code tags are scored: run a Spam filter maintenance task of type "Update rules" in the admin, or `curl -u "$STALWART_RECOVERY_ADMIN" -H 'Content-Type: application/json' -d '{"using":["urn:ietf:params:jmap:core","urn:stalwart:jmap"],"methodCalls":[["x:Task/set",{"create":{"t1":{"@type":"SpamFilterMaintenance","maintenanceType":"updateRules"}}},"0"]]}' https://<your-domain>/jmap/`.
- SMTP relay routes that sign in with `authUsername` and `authSecret` lose those credentials: enter them again under the route's new `auth` setting.
- `archiveDeletedItemsFor` is now `archiveDeletedEmailsFor` and covers email only. Stored settings are kept, but any JSON config or script that sets the old name must use the new one.

From 1.2.2 the log shows a warning at every start that `STALWART_RECOVERY_ADMIN` is set outside recovery mode. This template uses that variable as the admin sign-in, so the warning is expected. If you protect the admin with two-factor authentication, create a separate administrator account and remove the variable, because it bypasses two-factor.

**Upgrading to 1.2:** nothing to do. Mail rules, junk e-mail lists, calendar settings and Exchange need permissions that the default roles on an existing server don't have, so the first boot on 1.2 adds them once, together with the passkey permissions from 1.1.0 if they're still missing, and fetches the WebUI 2.1 its new pages need. Custom roles aren't changed, and a permission listed in a role's disabled permissions is never added. Exchange stays off until you enable it.

**Upgrading to 1.1.0:** passkeys need new permissions that the default roles on an existing server don't have. To use passkeys, add the variable `STALWART_UPDATE_ROLE_PERMISSIONS=true`, let the service restart once, then remove it. Everything else works without that step.

**Upgrading to 1.0.3:** new permissions don't reach the default roles on an existing server. Add the variable `STALWART_UPDATE_ROLE_PERMISSIONS=true`, let the service restart once, then remove it. 1.0.3 also removes the First-party setting, which its release notes don't mention. Those clients become ordinary ones with no scopes, so list their scopes before upgrading, or sign-in fails with `invalid_scope`. Their existing sessions sign in again once either way. The web admin needs nothing.

**Limits worth knowing before you deploy:**

- **No inbound mail from the internet.** MX records name a host, and every sending server connects to port 25 on it. Railway's TCP proxy only answers on the port it assigned, so there is no way for an outside mail server to reach this one. A proxy on 25 gets you a public port like `:15140`, which no MTA will ever dial.
- **No outbound mail below Pro.** Railway blocks outbound SMTP on Free, Trial, and Hobby plans; the Pro plan lifts the block. Direct-to-MX delivery on port 25 is not something Railway documents as available even there, so configure a smarthost relay under SMTP → Routing and send through it.
- **One replica.** Everything runs in one container against one volume, and RocksDB will not tolerate two replicas pointed at the same data.

**Already running a copy on Stalwart 0.16?** It stays on 0.16.27 and isn't offered this version as an update. Stalwart 1.0 can't open a 0.16 store, so the move is a migration: see [MIGRATING.md](https://github.com/two-workspaces/stalwart-v1/blob/main/MIGRATING.md).

## Why Deploy Stalwart on Railway?

Railway is a singular platform to deploy your infrastructure stack. Railway will host your infrastructure so you don't have to deal with configuration, while allowing you to vertically and horizontally scale it.

By deploying Stalwart on Railway, you are one step closer to supporting a complete full-stack application with minimal burden. Host your servers, databases, AI agents, and more on Railway.
