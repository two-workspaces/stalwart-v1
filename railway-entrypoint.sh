#!/bin/sh
# Stalwart persists two paths: /etc/stalwart holds config.json (the pointer to
# the store) and /var/lib/stalwart holds the RocksDB store itself — accounts,
# mail, and every setting made in the web UI. Railway allows one volume per
# service, so relocate both onto /data. Without this, a redeploy starts the
# server in bootstrap mode again and the previous mailboxes are gone.
set -e

# The image's WORKDIR is one of the paths replaced below; don't sit in it.
cd /

if [ -d /data ]; then
  for pair in etc:/etc/stalwart data:/var/lib/stalwart; do
    target="/data/${pair%%:*}"
    path="${pair#*:}"
    mkdir -p "$target"
    if [ ! -L "$path" ]; then
      # First boot: the image ships both paths empty, nothing to preserve.
      rm -rf "$path"
      ln -sfn "$target" "$path"
    fi
  done
fi

# Stalwart 1.0's setup wizard can't be reached on Railway. Until setup is done
# the admin page only trusts a client id whose scheme matches the connection,
# and Railway ends TLS before the container, so its sign-in fails with "Client
# metadata documents are disabled". Finish setup over loopback on the first boot
# instead; after that the server trusts its hostname and the admin page works.
# Only ever runs without a config.json, so it can't touch an existing store.
first_boot_setup() {
  port="${STALWART_RECOVERY_MODE_PORT:-8080}"
  domain="${STALWART_DEFAULT_DOMAIN:-$RAILWAY_PUBLIC_DOMAIN}"
  /usr/local/bin/stalwart "$@" &
  server=$!

  tries=0
  until curl -fsS -o /dev/null "http://127.0.0.1:$port/healthz/live" 2>/dev/null; do
    tries=$((tries + 1))
    if [ "$tries" -gt 60 ]; then break; fi
    sleep 1
  done

  # The response holds a generated password for admin@<domain>, so it stays out
  # of the logs unless the request failed. Sign in with STALWART_RECOVERY_ADMIN.
  body='{"using":["urn:ietf:params:jmap:core","urn:stalwart:jmap"],"methodCalls":[["x:Bootstrap/set",{"update":{"singleton":{"defaultHostname":"'"$RAILWAY_PUBLIC_DOMAIN"'","defaultDomain":"'"$domain"'","requestTlsCertificate":false,"generateDkimKeys":true,"tracer":{"@type":"Stdout","enable":true,"level":"info"}}}},"0"]]}'
  response=$(curl -sS -m 120 -u "$STALWART_RECOVERY_ADMIN" -H 'Content-Type: application/json' \
    -d "$body" "http://127.0.0.1:$port/jmap/" 2>&1) || true
  case "$response" in
    *'"updated":{"singleton"'*) echo "railway-entrypoint: first-boot setup done for $RAILWAY_PUBLIC_DOMAIN" ;;
    *) echo "railway-entrypoint: first-boot setup failed: $response" >&2 ;;
  esac

  kill "$server" 2>/dev/null || true
  wait "$server" 2>/dev/null || true
}

# Stalwart 1.0 can't open a 0.16 store, but it writes to the store before it
# refuses, and mail not yet flushed to disk is gone afterwards, even after going
# back to 0.16. So never start it on a store that isn't known to be 1.0: a store
# is marked when a fresh install creates it, or by hand after stalwart-migrate.
marker=/etc/stalwart/.stalwart-v1-store
# These two names change whenever a release adds permissions or needs a newer
# WebUI, so a store that already ran the step for an earlier release runs it again.
roles_marker=/etc/stalwart/.role-permissions-1.3
webui_marker=/etc/stalwart/.webui-2.3
if [ ! -s /etc/stalwart/config.json ]; then
  # A fresh store gets the current default roles and the current WebUI already.
  touch "$marker" "$roles_marker" "$webui_marker"
elif [ ! -e "$marker" ]; then
  echo "railway-entrypoint: this volume holds a Stalwart 0.16 store, which this version must not open." >&2
  echo "railway-entrypoint: not starting, and nothing was changed. Roll this service back to its previous deployment." >&2
  echo "railway-entrypoint: moving to 1.0 needs stalwart-migrate: https://github.com/stalwartlabs/stalwart-migrate" >&2
  exit 1
fi

if [ ! -s /etc/stalwart/config.json ] && [ -n "$RAILWAY_PUBLIC_DOMAIN" ] && [ -n "$STALWART_RECOVERY_ADMIN" ]; then
  first_boot_setup "$@"
fi

# Stalwart releases add permissions that default roles made by an earlier version
# lack (1.2: mail rules, junk e-mail lists, calendar settings, Exchange; 1.2.4:
# branding and messaging gateways for the Administrator role; 1.3: booking pages,
# meeting polls and video providers), and their new pages need a newer WebUI
# (2.2 for 1.2.4, 2.3 for 1.3), while a stored WebUI bundle is only fetched
# again after 90 days.
# Do both once on a store from an earlier version. STALWART_UPDATE_ROLE_PERMISSIONS
# only adds permissions a default role lacks and skips any in its disabledPermissions,
# but left set it would re-add removed ones on every boot, so a marker on the volume
# keeps it to boots before the first healthy one.
upgrade_after_start() {
  port=8080
  tries=0
  until curl -fsS -o /dev/null "http://127.0.0.1:$port/healthz/live" 2>/dev/null; do
    tries=$((tries + 1))
    if [ "$tries" -gt 600 ]; then return; fi
    sleep 1
  done
  if [ ! -e "$roles_marker" ]; then
    touch "$roles_marker"
    echo "railway-entrypoint: added Stalwart 1.3's new permissions to the default roles"
  fi
  if [ ! -e "$webui_marker" ]; then
    if [ -z "$STALWART_RECOVERY_ADMIN" ]; then
      echo "railway-entrypoint: to get WebUI 2.3, run Management > Actions > Update applications in the admin" >&2
      touch "$webui_marker"
      return
    fi
    body='{"using":["urn:ietf:params:jmap:core","urn:stalwart:jmap"],"methodCalls":[["x:Action/set",{"create":{"a1":{"@type":"UpdateApps"}}},"0"]]}'
    response=$(curl -sS -m 300 -u "$STALWART_RECOVERY_ADMIN" -H 'Content-Type: application/json' \
      -d "$body" "http://127.0.0.1:$port/jmap/" 2>&1) || true
    case "$response" in
      *'"created":{"a1"'*)
        touch "$webui_marker"
        echo "railway-entrypoint: updated the WebUI for Stalwart 1.3" ;;
      *) echo "railway-entrypoint: WebUI update failed, will retry on the next boot: $response" >&2 ;;
    esac
  fi
}

if [ ! -e "$roles_marker" ] && [ -z "$STALWART_UPDATE_ROLE_PERMISSIONS" ]; then
  export STALWART_UPDATE_ROLE_PERMISSIONS=true
fi
if [ ! -e "$roles_marker" ] || [ ! -e "$webui_marker" ]; then
  upgrade_after_start &
fi

exec /usr/local/bin/stalwart "$@"
