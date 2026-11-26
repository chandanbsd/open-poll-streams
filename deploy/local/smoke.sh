#!/usr/bin/env bash
# Builds the release image, runs it and checks it through port 4000.
#
# Builds the release image, runs it with its database and checks the running app
# through the published port. Exits 0 only if every check passes.
#
#   bash deploy/local/smoke.sh                  # keeps the database volume
#   SMOKE_RESET=1 bash deploy/local/smoke.sh    # also deletes the volume at the end
#
# The stack is always taken down at the end. SECRET_KEY_BASE is made here, lives
# only in this process's environment and is never written to a file.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$root"
export PODMAN_COMPOSE_WARNING_LOGS=false
SECRET_KEY_BASE="$(openssl rand -base64 48)"
export SECRET_KEY_BASE

base="http://127.0.0.1:4000"
tmp="$(mktemp -d)"
failures=0

compose() {
  podman compose --env-file deploy/dev/versions.env -f deploy/local/compose.yaml "$@"
}

cleanup() {
  local status=$?
  if [ "$status" -ne 0 ]; then
    echo "--- app log (last 40 lines)" >&2
    compose logs --tail 40 app >&2 || true
  fi
  if [ "${SMOKE_RESET:-0}" = 1 ]; then
    compose down -v || echo "warning: compose down -v failed" >&2
  else
    compose down || echo "warning: compose down failed" >&2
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

# rpc EXPRESSION runs an Elixir expression inside the running release.
rpc() { compose exec -T app bin/open_poll_streams rpc "$1"; }

echo "== building and starting the stack"
compose up -d --build || die "stack: compose up failed"

deadline=$((SECONDS + 120))
until [ "$(curl -s --max-time 2 "$base/health" 2>/dev/null || true)" = ok ]; do
  [ "$SECONDS" -lt "$deadline" ] || die "stack: /health did not answer ok within 120 seconds"
  sleep 1
done
echo "== the app answers; running the checks"

# 1
status="$(req "$base/health")"
if [ "$status" = 200 ] && [ "$(cat "$tmp/body")" = ok ]; then
  pass "1 /health is 200 ok"
else
  fail "1 /health is 200 ok (got $status '$(cat "$tmp/body")')"
fi

# 2
expect "2 / is 200" 200 "$(req "$base/")"

# 3
status="$(req "$base/admin")"
expect "3 /admin without a session redirects (302)" 302 "$status"
expect "3 ... to the sign-in page" /admins/log-in "$(location)"

# 4
uid="$(compose exec -T app id -u | tr -d '\r' || true)"
if [ -n "$uid" ] && [ "$uid" != 0 ]; then
  pass "4 the release runs as a non-root user (uid $uid)"
else
  fail "4 the release runs as a non-root user (uid '$uid')"
fi

# 5
nofile="$(compose exec -T app sh -c 'ulimit -n' | tr -d '\r' || true)"
if [ "${nofile:-0}" -lt 4096 ] 2>/dev/null; then
  fail "5 open-file limit is at least 4096 (is '$nofile')"
else
  pass "5 open-file limit in the app container is $nofile"
  if [ "$nofile" != unlimited ] && [ "$nofile" -lt 65536 ]; then
    echo "WARN  5 the limit is below 65536; rootless Podman may cap it" >&2
  fi
fi

# 6. The volume keeps its data between runs and bin/create_admins prints no
# password for an admin that exists, so every run uses an email of its own.
email="smoke-$(date +%s)-$RANDOM@example.com"
out="$(compose exec -T -e ADMIN_EMAILS="$email" app bin/create_admins | tr -d '\r' || true)"
password="$(printf '%s\n' "$out" | sed -n "s/^$email: //p" | head -n 1)"
if [ -n "$password" ] && ! printf '%s' "$password" | grep -q ' '; then
  pass "6 bin/create_admins printed a one-time password for a new admin"
else
  fail "6 bin/create_admins printed a one-time password (output: '$out')"
fi

# 7. The real sign-in form, with its CSRF token and a cookie jar.
jar="$tmp/admin.jar"
req -c "$jar" "$base/admins/log-in" >/dev/null
token="$(html_input "$tmp/body" _csrf_token)"
status="$(req -b "$jar" -c "$jar" --data-urlencode "_csrf_token=$token" \
  --data-urlencode "admin[email]=$email" --data-urlencode "admin[password]=$password" \
  "$base/admins/log-in")"
expect "7 sign-in with the one-time password redirects (302)" 302 "$status"
expect "7 ... to /admin" /admin "$(location)"
expect "7 ... and /admin then opens (200)" 200 "$(req -b "$jar" "$base/admin")"

wrong="$tmp/wrong.jar"
req -c "$wrong" "$base/admins/log-in" >/dev/null
token="$(html_input "$tmp/body" _csrf_token)"
status="$(req -b "$wrong" -c "$wrong" --data-urlencode "_csrf_token=$token" \
  --data-urlencode "admin[email]=$email" --data-urlencode "admin[password]=not the password" \
  "$base/admins/log-in")"
expect "7 a wrong password redirects (302)" 302 "$status"
expect "7 ... back to the sign-in page" /admins/log-in "$(location)"
req -b "$wrong" "$base/admins/log-in" >/dev/null
if grep -q "Invalid email or password" "$tmp/body"; then
  pass "7 ... with the generic error message"
else
  fail "7 ... with the generic error message"
fi

# 8. A poll to answer. Creating one over HTTP needs a websocket, so the release's rpc does it.
poll_id="$(rpc "admin = OpenPollStreams.Repo.get_by(OpenPollStreams.Accounts.Admin, email: \"$email\"); {:ok, poll} = OpenPollStreams.Polls.create_poll(admin, %{question: \"Smoke test: which one?\", option_labels: [\"First\", \"Second\"], results_visibility: :everyone_live}); IO.puts(poll.id)" |
  tr -d '\r' | grep -E '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' | tail -n 1 || true)"
if [ -n "$poll_id" ]; then
  pass "8 rpc created a poll ($poll_id)"
else
  fail "8 rpc created a poll (no id printed)"
fi

count_answers() {
  rpc "IO.puts(\"$poll_id\" |> OpenPollStreams.Polls.count_answers() |> Map.values() |> Enum.sum())" | tr -d '\r' | tail -n 1
}

# 9. The real voter flow: a plain form POST that needs its CSRF token.
if [ -n "$poll_id" ]; then
  voter="$tmp/voter.jar"
  expect "9 the voter page opens (200)" 200 "$(req -c "$voter" "$base/p/$poll_id")"
  token="$(html_input "$tmp/body" _csrf_token)"
  option="$(html_input "$tmp/body" option_id)"
  if [ -n "$token" ] && [ -n "$option" ]; then
    pass "9 the page has a CSRF token and an option to pick"
  else
    fail "9 the page has a CSRF token and an option to pick (token '${token:+set}', option '$option')"
  fi

  status="$(req -b "$voter" -c "$voter" --data-urlencode "_csrf_token=$token" \
    --data-urlencode "option_id=$option" "$base/p/$poll_id/answer")"
  expect "9 the answer form POST redirects (302)" 302 "$status"
  expect "9 ... back to the poll" "/p/$poll_id" "$(location)"
  req -b "$voter" -c "$voter" "$base/p/$poll_id" >/dev/null
  if grep -q "Your answer was recorded." "$tmp/body"; then
    pass "9 ... and the page says the answer was recorded"
  else
    fail "9 ... and the page says the answer was recorded"
  fi
  expect "9 the stored answer count is 1" 1 "$(count_answers)"

  status="$(req -b "$voter" --data-urlencode "option_id=$option" "$base/p/$poll_id/answer")"
  expect "9 a POST without the CSRF token is refused (403)" 403 "$status"
  expect "9 ... and records nothing (count is still 1)" 1 "$(count_answers)"

  # A browser that never stores the session cookie posts the page's token with no cookie. It
  # must be refused, and told why, with a link back to try again.
  status="$(req --data-urlencode "_csrf_token=$token" --data-urlencode "option_id=$option" \
    "$base/p/$poll_id/answer")"
  expect "9 a POST with the page's token but no session cookie is refused (403)" 403 "$status"
  if grep -q "Nothing was saved" "$tmp/body" && grep -q "Allow cookies for this site" "$tmp/body"; then
    pass "9 ... with a page that says nothing was saved and to allow cookies"
  else
    fail "9 ... with a page that says nothing was saved and to allow cookies (got '$(head -c 200 "$tmp/body")')"
  fi
  if grep -q "href=\"/p/$poll_id\"" "$tmp/body"; then
    pass "9 ... and links back to the poll"
  else
    fail "9 ... and links back to the poll"
  fi
  expect "9 ... and still records nothing (count is 1)" 1 "$(count_answers)"
else
  fail "9 the voter flow (no poll to answer)"
fi

# 10
status="$(req "$base/p/not-a-uuid")"
expect "10 /p/not-a-uuid is 404" 404 "$status"
if grep -q '/admins/' "$tmp/body" || grep -q 'Log in' "$tmp/body"; then
  fail "10 the 404 page shows no admin navigation (found /admins/ or 'Log in')"
else
  pass "10 the 404 page shows no admin navigation"
fi

# 11. force_ssl is on in the release. A probe from another container reaches /health
# over plain HTTP under some other host name; everything else is sent to https.
expect "11 plain-HTTP /health with another Host is 200" 200 \
  "$(req -H 'Host: example.test' "$base/health")"
status="$(req -H 'Host: example.test' "$base/")"
case "$status" in
  301 | 302) pass "11 plain-HTTP / with another Host redirects ($status)" ;;
  *) fail "11 plain-HTTP / with another Host redirects (got $status)" ;;
esac
case "$(location)" in
  https://*) pass "11 ... to https" ;;
  *) fail "11 ... to https (Location: '$(location)')" ;;
esac

# 12. The sign-in limit counts the client address from X-Forwarded-For, not the
# address the request arrives from. A POST without a valid CSRF token is refused
# with 403 before the limiter sees it, so the six POSTs share one session and one
# valid token, which the session keeps valid for as long as it lives.
rl="$tmp/limit.jar"
req -c "$rl" "$base/admins/log-in" >/dev/null
token="$(html_input "$tmp/body" _csrf_token)"
sign_in_as() {
  req -b "$rl" -c "$rl" -H "X-Forwarded-For: $1" --data-urlencode "_csrf_token=$token" \
    --data-urlencode "admin[email]=nobody@example.com" --data-urlencode "admin[password]=wrong" \
    "$base/admins/log-in"
}
statuses=""
for _ in 1 2 3 4 5 6; do statuses="$statuses $(sign_in_as 198.51.100.7)"; done
expect "12 six sign-ins for one forwarded address: five answered, the sixth limited" \
  " 302 302 302 302 302 429" "$statuses"
expect "12 a different forwarded address is not limited" 302 "$(sign_in_as 198.51.100.8)"
expect "12 the first address is still limited" 429 "$(sign_in_as 198.51.100.7)"
expect "12 a malformed X-Forwarded-For is served (200)" 200 \
  "$(req -H 'X-Forwarded-For: not-an-ip' "$base/")"
expect "12 an X-Forwarded-For that is not UTF-8 is served (200)" 200 \
  "$(req -H "$(printf 'X-Forwarded-For: \377\376')" "$base/")"

if [ "$failures" -ne 0 ]; then
  echo "== $failures check(s) FAILED" >&2
  exit 1
fi
echo "== all checks passed"
