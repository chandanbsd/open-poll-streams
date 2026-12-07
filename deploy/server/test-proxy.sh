#!/usr/bin/env bash
# Checks the proxy trust model through the real Caddyfile in front of the release.
#
# Local check of the proxy trust model: the real deploy/server/Caddyfile in front of the
# real release, in plain-HTTP mode (deploy/local/compose.proxy.yaml on top of compose.yaml,
# Caddy in the app's network namespace as in the server's pod), with every check made through
# port 8080, the way a browser reaches the app in production.
#
#   bash deploy/server/test-proxy.sh
#
# The app limits admin sign-ins per client address and takes that address from the
# LEFTMOST entry of X-Forwarded-For. That is safe only if Caddy replaces whatever the
# client sent with the address the connection came from, so the first check sends six
# sign-ins with six different spoofed addresses and requires the limit to bite on the sixth,
# and another reads the app's own limiter to see which address it counted them under.
#
# What it cannot show: this stack is on a compose bridge network, where rootless Podman makes
# every connection look as if it came from the container's own address, so the address Caddy
# logs here is not a visitor's. Keeping the visitor's own address is the server pod's job
# (pasta), which this test does not run.
#
# Takes a few minutes: it waits out the one-minute sign-in window once. The stack is
# always taken down at the end (the database volume stays, like smoke.sh). SECRET_KEY_BASE
# is made here, lives only in this process's environment and is never written to a file.
# Exits 0 only if every check passes.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$root"
export PODMAN_COMPOSE_WARNING_LOGS=false
SECRET_KEY_BASE="$(openssl rand -base64 48)"
export SECRET_KEY_BASE

proxy="http://127.0.0.1:8080"
direct="http://127.0.0.1:4000"
tmp="$(mktemp -d)"
failures=0
started=0

compose() {
  podman compose --env-file deploy/dev/versions.env \
    -f deploy/local/compose.yaml -f deploy/local/compose.proxy.yaml "$@"
}

cleanup() {
  local status=$?
  if [ "$status" -ne 0 ] && [ "$started" = 1 ]; then
    echo "--- web log (last 20 lines)" >&2
    compose logs --tail 20 web >&2 || true
    echo "--- app log (last 20 lines)" >&2
    compose logs --tail 20 app >&2 || true
  fi
  if [ "$started" = 1 ]; then
    compose down >"$tmp/down.log" 2>&1 || {
      cat "$tmp/down.log" >&2
      echo "warning: compose down failed" >&2
    }
  fi
  rm -rf "$tmp"
  exit "$status"
}
trap cleanup EXIT

pass() { printf 'PASS  %s\n' "$1"; }
fail() {
  printf 'FAIL  %s\n' "$1" >&2
  failures=$((failures + 1))
}
die() {
  printf 'FAIL  %s\n' "$1" >&2
  exit 1
}

# expect NAME EXPECTED ACTUAL
expect() {
  if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (expected '$2', got '$3')"; fi
}

# req CURL_ARGS... prints the HTTP status; the body goes to $tmp/body, the headers to $tmp/headers.
req() { curl -sS --max-time 15 -o "$tmp/body" -D "$tmp/headers" -w '%{http_code}' "$@" || true; }

# location prints the Location header of the last request.
location() { sed -n 's/^[Ll]ocation: *//p' "$tmp/headers" | tr -d '\r' | head -n 1; }

# html_input FILE NAME prints the value of the first <input> called NAME in FILE.
html_input() {
  tr '\n' ' ' <"$1" | grep -o "<input[^>]*name=\"$2\"[^>]*>" | head -n 1 |
    grep -o 'value="[^"]*"' | head -n 1 | cut -d'"' -f2 || true
}

echo "== the proxy override"
services="$(compose config --services)" || die "the proxy override: compose config failed"
printf '%s\n' "$services" | grep -qx web || die "the proxy override defines a web service (deploy/local/compose.proxy.yaml is missing or has none)"
pass "the proxy override defines a web service"

echo "== building and starting the stack with the proxy"
started=1
compose up -d --build >"$tmp/up.log" 2>&1 || {
  tail -n 40 "$tmp/up.log" >&2
  die "stack: compose up failed"
}

deadline=$((SECONDS + 150))
until [ "$(curl -s --max-time 2 "$proxy/health" 2>/dev/null || true)" = ok ]; do
  [ "$SECONDS" -lt "$deadline" ] || die "stack: $proxy/health did not answer ok within 150 seconds"
  sleep 1
done
echo "== Caddy and the app answer; running the checks"

# (c) The health check through Caddy.
status="$(req "$proxy/health")"
if [ "$status" = 200 ] && [ "$(cat "$tmp/body")" = ok ]; then
  pass "c /health through Caddy is 200 ok"
else
  fail "c /health through Caddy is 200 ok (got $status '$(cat "$tmp/body")')"
fi

# A new admin, the way smoke.sh makes one (the volume keeps its data between runs, and
# bin/create_admins prints no password for an admin that exists, so each run uses its own email).
email="proxy-$(date +%s)-$RANDOM@example.com"
out="$(compose exec -T -e ADMIN_EMAILS="$email" app bin/create_admins | tr -d '\r' || true)"
password="$(printf '%s\n' "$out" | sed -n "s/^$email: //p" | head -n 1)"
if [ -n "$password" ] && ! printf '%s' "$password" | grep -q ' '; then
  pass "an admin was created with a one-time password"
else
  die "an admin was created with a one-time password (output: '$out')"
fi

# (d) A websocket upgrade, as LiveView sends it, through Caddy. Caddy proxies websockets
# without any setting (its reverse_proxy docs), so the expectation is that the app answers
# the handshake itself: 101 Switching Protocols with a Sec-WebSocket-Accept header, which
# only the Phoenix endpoint can produce. Any answer except a Caddy error (000 no answer,
# 502, 503, 504) would also show Caddy did not reject the upgrade; it is accepted with a note.
ws_status="$(curl -sS --max-time 4 -o "$tmp/ws-body" -D "$tmp/ws-headers" -w '%{http_code}' \
  -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' \
  -H "Sec-WebSocket-Key: $(openssl rand -base64 16)" -H 'Origin: https://localhost' \
  "$proxy/live/websocket?vsn=2.0.0" 2>/dev/null || true)"
case "$ws_status" in
  101)
    if grep -qi '^sec-websocket-accept:' "$tmp/ws-headers"; then
      pass "d a websocket upgrade through Caddy is answered by the app (101 with Sec-WebSocket-Accept)"
    else
      fail "d a websocket upgrade through Caddy is answered by the app (101 without Sec-WebSocket-Accept)"
    fi
    ;;
  000 | 502 | 503 | 504 | "") fail "d a websocket upgrade through Caddy is not rejected by Caddy (got '$ws_status')" ;;
  *) pass "d a websocket upgrade through Caddy reached the app ($ws_status, not a Caddy error)" ;;
esac

# sign_in JAR TOKEN EMAIL PASSWORD URL [CURL_ARGS...] posts the real sign-in form with the
# CSRF token from the same session and prints the status.
sign_in() {
  local jar="$1" token="$2" who="$3" secret="$4" url="$5"
  shift 5
  req -b "$jar" -c "$jar" "$@" --data-urlencode "_csrf_token=$token" \
    --data-urlencode "admin[email]=$who" --data-urlencode "admin[password]=$secret" "$url"
}

# One session and one valid CSRF token per series: a POST without a valid token is refused
# with 403 before the limiter sees it, and the session keeps its token valid.
series() {
  local base="$1" jar="$2" prefix="$3" statuses="" token n
  req -c "$jar" "$base/admins/log-in" >/dev/null
  token="$(html_input "$tmp/body" _csrf_token)"
  for n in 1 2 3 4 5 6; do
    statuses="$statuses $(sign_in "$jar" "$token" nobody@example.com wrong "$base/admins/log-in" \
      -H "X-Forwarded-For: $prefix.$n")"
  done
  # The seventh, from yet another spoofed address, prints on its own.
  printf '%s|%s' "$statuses" "$(sign_in "$jar" "$token" nobody@example.com wrong "$base/admins/log-in" \
    -H "X-Forwarded-For: $prefix.7")"
}

# (a0) The control: straight to the app, a client-chosen X-Forwarded-For IS believed, so six
# different spoofed addresses are six different clients and none is limited. Without this,
# check (a) could pass for a reason other than Caddy.
result="$(series "$direct" "$tmp/direct.jar" 203.0.113)"
expect "a0 control: straight to the app, six spoofed addresses are never limited" \
  " 302 302 302 302 302 302|302" "$result"

# (a) The same six sign-ins through Caddy: Caddy replaces the header with the address the
# connection came from, so all of them count against one address and the sixth is limited.
window_start=$SECONDS
result="$(series "$proxy" "$tmp/proxy.jar" 198.51.100)"
expect "a six sign-ins through Caddy with six spoofed X-Forwarded-For values: five answered, the sixth limited" \
  " 302 302 302 302 302 429|429" "$result"

# (e) What Caddy logged for those requests.
if ! compose exec -T web cat /var/log/caddy/access.log >"$tmp/access.log" 2>/dev/null; then
  fail "e Caddy wrote an access log (/var/log/caddy/access.log cannot be read)"
  : >"$tmp/access.log"
fi
spoofed_lines="$(grep -c 'X-Forwarded-For":\["198\.51\.100\.' "$tmp/access.log" || true)"
expect "e the access log has a line for each of the seven spoofed requests" 7 "$spoofed_lines"
remote_ips="$(grep 'X-Forwarded-For":\["198\.51\.100\.' "$tmp/access.log" |
  sed -n 's/.*"remote_ip":"\([^"]*\)".*/\1/p' | sort -u)"
expect "e those lines all have one single remote_ip" 1 "$(printf '%s\n' "$remote_ips" | grep -c . || true)"
case "$remote_ips" in
  198.51.100.* | "") fail "e remote_ip is the address the connection came from, not a spoofed one (got '$remote_ips')" ;;
  *) pass "e remote_ip is the address the connection came from, not a spoofed one ($remote_ips)" ;;
esac
if grep -Eq '"(remote_ip|client_ip)":"198\.51\.100\.' "$tmp/access.log"; then
  fail "e no log line has a spoofed address as remote_ip or client_ip"
else
  pass "e no log line has a spoofed address as remote_ip or client_ip"
fi
# The address the app itself counted the sign-ins under: the keys of its limiter, read from
# the running release. The control's spoofed addresses (203.0.113.x) are its own keys.
keys="$(compose exec -T app bin/open_poll_streams rpc 'for {{:login, ip}, _, _} <- :ets.tab2list(OpenPollStreams.RateLimiter), do: IO.puts("login-key " <> ip)' |
  tr -d '\r' | sed -n 's/^login-key //p' | sort -u || true)"
via_caddy="$(printf '%s\n' "$keys" | grep -v '^203\.0\.113\.' | grep . || true)"
expect "e the app counted the sign-ins under one address, the one Caddy logged as remote_ip" \
  "$remote_ips" "$via_caddy"
if printf '%s\n' "$keys" | grep -q '^198\.51\.100\.'; then
  fail "e no sign-in was counted under a spoofed address"
else
  pass "e no sign-in was counted under a spoofed address"
fi
echo "NOTE  the address above is $remote_ips: on this compose bridge network that is the container's own, not a visitor's (see the top of this file)"
if grep -q '_open_poll_streams_key' "$tmp/access.log" || grep -qi 'x-csrf-token' "$tmp/access.log"; then
  fail "e the access log holds no session cookie"
else
  pass "e the access log holds no session cookie"
fi

# (b) A normal sign-in through Caddy. The window of the limiter is one minute from its
# first hit, so wait until the six attempts above have expired.
wait_s=$((window_start + 63 - SECONDS))
if [ "$wait_s" -gt 0 ]; then
  echo "== waiting ${wait_s}s for the sign-in window to pass"
  sleep "$wait_s"
fi
jar="$tmp/admin.jar"
req -c "$jar" "$proxy/admins/log-in" >/dev/null
token="$(html_input "$tmp/body" _csrf_token)"
status="$(sign_in "$jar" "$token" "$email" "$password" "$proxy/admins/log-in")"
expect "b a normal sign-in through Caddy redirects (302)" 302 "$status"
expect "b ... to /admin" /admin "$(location)"
expect "b ... and /admin then opens through Caddy (200)" 200 "$(req -b "$jar" "$proxy/admin")"

if [ "$failures" -ne 0 ]; then
  echo "== $failures check(s) FAILED" >&2
  exit 1
fi
echo "== all checks passed"
