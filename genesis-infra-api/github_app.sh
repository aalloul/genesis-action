#!/usr/bin/env bash
# Acts as the customer's GitHub App, with APP_ID and APP_PRIVATE_KEY from the environment.
#   github_app.sh node-id         prints the id that branch protections use to name the App
#   github_app.sh token <owner>   prints a token for the App's installation in <owner>, valid for one hour
#   github_app.sh revoke          revokes the token in GH_TOKEN
# Tokens are masked before they are printed. The key is given to openssl through a pipe, never a file or an argument.
set -euo pipefail

API="${GITHUB_API_URL:-https://api.github.com}"

fail() {
  echo "::error::$1" >&2
  exit 1
}

# call <method> <path> <token>: the token goes through stdin, so that it is not in the arguments of the process
call() {
  local response status
  response=$(printf 'Authorization: Bearer %s' "$3" | curl --silent --show-error --retry 3 --max-time 30 \
    --request "$1" --header @- --header 'Accept: application/vnd.github+json' \
    --write-out '\n%{http_code}' "$API$2") || fail "GitHub could not be reached ($1 $2)."
  status="${response##*$'\n'}"
  response="${response%$'\n'*}"
  if [[ "$status" == 401 && "$2" == /app ]]; then
    fail "GitHub refused the App's credentials: GENESIS_GITHUB_APP_PRIVATE_KEY is not a key of the App GENESIS_GITHUB_APP_ID. A value set in the GitHub environment replaces the one of the repository."
  fi
  if [[ "$status" != 2* ]]; then
    fail "GitHub answered $status to $1 $2: $(jq -r '.message? // empty' <<< "$response" 2>/dev/null || true)"
  fi
  printf '%s' "$response"
}

base64url() {
  openssl base64 -A | tr '+/' '-_' | tr -d '='
}

app_jwt() {
  [[ -n "${APP_ID:-}" ]] || fail "GENESIS_GITHUB_APP_ID is not set."
  [[ -n "${APP_PRIVATE_KEY:-}" ]] || fail "GENESIS_GITHUB_APP_PRIVATE_KEY is not set."
  local now unsigned signature
  now=$(date +%s)
  # Dated one minute back, for clocks that differ. GitHub refuses more than ten minutes
  unsigned="$(printf '{"alg":"RS256","typ":"JWT"}' | base64url).$(jq -cn --arg iss "$APP_ID" --argjson now "$now" \
    '{iat: ($now - 60), exp: ($now + 540), iss: $iss}' | base64url)"
  # A key stored on one line has its line breaks written as \n
  signature=$(printf '%s' "$unsigned" | openssl dgst -sha256 -sign <(printf '%s\n' "${APP_PRIVATE_KEY//\\n/$'\n'}") -binary 2>/dev/null | base64url) \
    || fail "GENESIS_GITHUB_APP_PRIVATE_KEY is not a valid private key: store the whole .pem file."
  printf '%s.%s' "$unsigned" "$signature"
}

case "${1:-}" in
  node-id)
    jwt=$(app_jwt)
    app=$(call GET /app "$jwt")
    jq -er .node_id <<< "$app"
    ;;
  token)
    jwt=$(app_jwt)
    installation=$(call GET "/orgs/$2/installation" "$jwt")
    response=$(call POST "/app/installations/$(jq -er .id <<< "$installation")/access_tokens" "$jwt")
    token=$(jq -er .token <<< "$response")
    echo "::add-mask::$token" >&2
    printf '%s\n' "$token"
    ;;
  revoke)
    call DELETE /installation/token "$GH_TOKEN"
    ;;
  *)
    fail "Usage: github_app.sh node-id | token <owner> | revoke"
    ;;
esac
