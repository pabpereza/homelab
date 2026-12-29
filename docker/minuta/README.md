# Minuta

Private web app, reachable only through its own Tailscale node. It publishes no ports.

Runs on the tower with Docker Compose, deployed by doco-cd: PostgreSQL, a one-shot migration, the
app and the Tailscale node. The image is private and pinned by digest, so updates are explicit.

## Secrets (manual, never in git)

`infraestructure/castle.yml` creates the folders. Run this once on the tower, in bash. It asks for
the values that can't be generated, without echoing them:

```bash
sudo bash <<'EOF'
set -euo pipefail
umask 077
cd /opt/secrets/minuta
[ ! -e bd.env ] || { echo "Already configured"; exit 1; }
read -rp  'Origin (https://<node>.<tailnet>.ts.net): ' ORIGIN </dev/tty
read -rsp 'Tailscale auth key (single use): ' TS </dev/tty; echo
ADMIN=$(openssl rand -hex 24); APP=$(openssl rand -hex 24)
printf 'POSTGRES_PASSWORD=%s\nPOSTGRES_DB=minuta\n' "$ADMIN" > bd.env
printf 'DATABASE_URL_ADMIN=postgres://postgres:%s@bd:5432/minuta\nCONTRASENA_APP=%s\nORIGEN=%s\n' "$ADMIN" "$APP" "$ORIGIN" > migra.env
printf 'DATABASE_URL=postgres://minuta_app:%s@bd:5432/minuta\nORIGEN=%s\nCLAVE_CIFRADO=%s\n' "$APP" "$ORIGIN" "$(openssl rand -hex 32)" > app.env
printf 'TS_AUTHKEY=%s\n' "$TS" > tailscale.env
if [ ! -e /opt/secrets/doco-cd/config.json ]; then
  read -rp  'Docker Hub user: ' HUB_USER </dev/tty
  read -rsp 'Docker Hub token (read only): ' HUB_TOKEN </dev/tty; echo
  printf '{"auths":{"https://index.docker.io/v1/":{"auth":"%s"}}}\n' "$(printf '%s:%s' "$HUB_USER" "$HUB_TOKEN" | base64 -w0)" > /opt/secrets/doco-cd/config.json
fi
echo Done
EOF
```
