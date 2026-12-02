#!/usr/bin/env bash
# Publish both LePan websites from this checkout:
#   lepan.org     — Cloudflare Worker (deploy/inoku-deeplink), using your wrangler login
#   lepan.org.cn  — Shanghai mirror (deploy/lepan-china), using the al-sh.pem key
# Usage: deploy/deploy-sites.sh [cloudflare|shanghai]   (no argument: both)
set -euo pipefail
cd "$(dirname "$0")/.."
KEY="${LEPAN_SH_KEY:-$HOME/Documents/GitHub/china-amnezia/al-sh.pem}"
HOST="${LEPAN_SH_HOST:-root@47.103.106.167}"
WEB=/var/www/lepan.org.cn
target="${1:-both}"

if [[ $target == both || $target == cloudflare ]]; then
  echo "== lepan.org (Cloudflare)"
  (cd deploy/inoku-deeplink && ../../apps/inoku-web-demo/node_modules/.bin/wrangler deploy)
fi

if [[ $target == both || $target == shanghai ]]; then
  echo "== lepan.org.cn (Shanghai)"
  python3 deploy/lepan-china/build.py
  release="$(date +%Y%m%d-%H%M%S)-site"
  rsync -a --exclude .DS_Store -e "ssh -i $KEY" deploy/lepan-china/dist/ "$HOST:$WEB/releases/$release/"
  scp -i "$KEY" deploy/lepan-china/nginx.conf "$HOST:/etc/nginx/sites-available/lepan.org.cn"
  # Files are made readable for nginx, the config is validated before anything changes; the release switch is atomic and old releases stay for rollback.
  ssh -i "$KEY" "$HOST" "chmod -R a+rX $WEB/releases/$release && nginx -t && systemctl reload nginx && ln -sfn $WEB/releases/$release $WEB/current.new && mv -T $WEB/current.new $WEB/current && readlink $WEB/current"
fi
echo "Done."
