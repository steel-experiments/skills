#!/usr/bin/env bash
# ABOUTME: Automated Gmail reply script using Steel browser with self-healing patterns.
# ABOUTME: Designed for use inside coding agents that can retry on transient failures.

set -euo pipefail

# ---------------------------------------------------------------------------
# Configuration — override via environment or arguments
# ---------------------------------------------------------------------------
PROFILE="${STEEL_PROFILE:-default}"
SESSION="gmail-reply-$$"
SESSION_TIMEOUT="${STEEL_SESSION_TIMEOUT:-3600000}"
MAX_RETRIES="${STEEL_MAX_RETRIES:-3}"
SNAPSHOT_DELAY="${STEEL_SNAPSHOT_DELAY:-2}"

# ---------------------------------------------------------------------------
# Usage
# ---------------------------------------------------------------------------
usage() {
  cat <<'EOF'
Usage: gmail-reply.sh [OPTIONS] <search_query> <reply_body>

Reply to the first matching Gmail thread.

Arguments:
  search_query   Text to match in inbox (subject, sender, or snippet)
  reply_body     Plain text reply body (newlines preserved)

Options:
  --profile NAME    Steel browser profile (default: $STEEL_PROFILE or "default")
  --dry-run         Compose reply but do not send
  --help            Show this help

Environment:
  STEEL_PROFILE           Browser profile name
  STEEL_SESSION_TIMEOUT   Session timeout in ms (default: 3600000)
  STEEL_MAX_RETRIES       Retry attempts per action (default: 3)
  STEEL_SNAPSHOT_DELAY    Seconds to wait before snapshot (default: 2)

Examples:
  gmail-reply.sh "Cal Hacks" "Thanks for reaching out! Could you share more details?"
  gmail-reply.sh --dry-run "invoice" "Got it, thanks."
  STEEL_PROFILE=work gmail-reply.sh "meeting recap" "Looks good to me."
EOF
  exit 0
}

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
DRY_RUN=false
log()   { echo "[gmail-reply] $*" >&2; }
die()   { log "ERROR: $*"; cleanup; exit 1; }
json()  { echo "$1" | jq -r "$2" 2>/dev/null; }

cleanup() {
  log "Cleaning up session: $SESSION"
  steel browser stop --session "$SESSION" 2>/dev/null || true
}
trap cleanup EXIT

# Retry a command up to MAX_RETRIES times. Between retries, take a fresh
# snapshot so element refs are current. The caller can inspect $LAST_OUTPUT.
LAST_OUTPUT=""
retry() {
  local description="$1"; shift
  local attempt=0
  while (( attempt < MAX_RETRIES )); do
    attempt=$((attempt + 1))
    log "$description (attempt $attempt/$MAX_RETRIES)"
    if LAST_OUTPUT=$("$@" 2>&1); then
      local success
      success=$(json "$LAST_OUTPUT" '.success // empty')
      if [[ "$success" == "true" ]]; then
        return 0
      fi
    fi
    log "Failed: $(json "$LAST_OUTPUT" '.error // empty' 2>/dev/null || echo "$LAST_OUTPUT")"
    if (( attempt < MAX_RETRIES )); then
      log "Retrying after fresh snapshot..."
      sleep "$SNAPSHOT_DELAY"
      fresh_snapshot >/dev/null 2>&1 || true
    fi
  done
  die "$description failed after $MAX_RETRIES attempts. Last output: $LAST_OUTPUT"
}

# Take a snapshot and wait for DOM to settle. Returns compact interactive snapshot.
fresh_snapshot() {
  sleep "$SNAPSHOT_DELAY"
  steel browser snapshot -i -c --session "$SESSION" 2>&1
}

# Find an element ref by grep pattern in the latest snapshot.
# Sets REF to the matched ref (e.g., "e123") or empty string.
REF=""
find_ref() {
  local pattern="$1"
  local snapshot
  snapshot=$(fresh_snapshot)
  REF=$(echo "$snapshot" | jq -r '.data' 2>/dev/null | grep -iE "$pattern" | grep -oE 'ref=e[0-9]+' | head -1 | sed 's/ref=//' || true)
  if [[ -z "$REF" ]]; then
    log "Could not find element matching: $pattern"
    return 1
  fi
  log "Found ref @$REF for pattern: $pattern"
  return 0
}

# Click an element found by pattern, with retry + re-snapshot on failure.
click_by_pattern() {
  local description="$1"
  local pattern="$2"
  local attempt=0
  while (( attempt < MAX_RETRIES )); do
    attempt=$((attempt + 1))
    log "$description — finding element (attempt $attempt/$MAX_RETRIES)"
    if find_ref "$pattern"; then
      log "Clicking @$REF"
      local result
      result=$(steel browser click "@$REF" --session "$SESSION" 2>&1)
      local success
      success=$(json "$result" '.success // empty')
      if [[ "$success" == "true" ]]; then
        log "$description — clicked successfully"
        return 0
      fi
      log "Click failed: $(json "$result" '.error // empty')"
    fi
    sleep "$SNAPSHOT_DELAY"
  done
  die "$description — could not click after $MAX_RETRIES attempts"
}

# Insert text into Gmail's compose area via execCommand (bypasses TrustedHTML).
# This is the most reliable method — fill/type commands fail on stale refs in Gmail.
insert_text_via_eval() {
  local selector="$1"
  local text="$2"
  # Escape single quotes and backslashes for JS string
  local escaped
  escaped=$(printf '%s' "$text" | sed "s/\\\\/\\\\\\\\/g; s/'/\\\\'/g")
  local js="(() => {
    const el = document.querySelector('$selector');
    if (!el) return 'element_not_found';
    el.focus();
    document.execCommand('insertText', false, '$escaped');
    return 'done';
  })()"
  local result
  result=$(steel browser eval "$js" --session "$SESSION" 2>&1)
  local data
  data=$(json "$result" '.data // empty')
  if [[ "$data" == "done" ]]; then
    return 0
  fi
  log "insert_text_via_eval failed: $result"
  return 1
}

# Verify text was inserted by checking the compose area content.
verify_compose_content() {
  local expected_snippet="$1"
  local snapshot
  snapshot=$(fresh_snapshot)
  if echo "$snapshot" | jq -r '.data' 2>/dev/null | grep -qF "$expected_snippet"; then
    log "Verified: reply body contains expected text"
    return 0
  fi
  log "Verification failed: expected text not found in compose area"
  return 1
}

wait_idle() {
  steel browser wait --load networkidle --session "$SESSION" 2>&1 >/dev/null
}

# ---------------------------------------------------------------------------
# Parse arguments
# ---------------------------------------------------------------------------
SEARCH_QUERY=""
REPLY_BODY=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile)  PROFILE="$2"; shift 2;;
    --dry-run)  DRY_RUN=true; shift;;
    --help|-h)  usage;;
    -*)         die "Unknown option: $1";;
    *)
      if [[ -z "$SEARCH_QUERY" ]]; then
        SEARCH_QUERY="$1"
      elif [[ -z "$REPLY_BODY" ]]; then
        REPLY_BODY="$1"
      else
        die "Too many arguments"
      fi
      shift;;
  esac
done

[[ -n "$SEARCH_QUERY" ]] || die "Missing required argument: search_query"
[[ -n "$REPLY_BODY" ]]   || die "Missing required argument: reply_body"

# ---------------------------------------------------------------------------
# Main workflow
# ---------------------------------------------------------------------------
log "Starting session '$SESSION' with profile '$PROFILE'"
steel browser start --session "$SESSION" --session-timeout "$SESSION_TIMEOUT" --profile "$PROFILE" 2>&1 \
  | jq -r '.success' | grep -q true || die "Failed to start browser session"

log "Navigating to Gmail inbox"
steel browser open "https://mail.google.com" --session "$SESSION" 2>&1 >/dev/null
wait_idle

# Step 1: Verify we landed in the inbox (not a login page)
log "Checking login status..."
CURRENT_URL=$(steel browser get url --session "$SESSION" 2>&1 | jq -r '.data // empty')
if echo "$CURRENT_URL" | grep -q "accounts.google.com"; then
  die "Not logged in. Ensure the '$PROFILE' profile has an active Gmail session. Run: steel browser start --profile $PROFILE --session manual-login && steel browser live --session manual-login"
fi
log "Logged in — URL: $CURRENT_URL"

# Step 2: Find and click the target email
log "Looking for email matching: $SEARCH_QUERY"
click_by_pattern "Open target email" "$SEARCH_QUERY"
wait_idle
sleep "$SNAPSHOT_DELAY"

# Step 3: Verify we opened an email (look for Reply button)
log "Verifying email opened..."
REPLY_FOUND=false
for i in $(seq 1 "$MAX_RETRIES"); do
  if fresh_snapshot 2>&1 | jq -r '.data' 2>/dev/null | grep -qiE 'button "Reply"'; then
    REPLY_FOUND=true
    break
  fi
  log "Reply button not found yet, waiting... ($i/$MAX_RETRIES)"
  sleep "$SNAPSHOT_DELAY"
done
$REPLY_FOUND || die "Could not verify email was opened (no Reply button found)"

# Step 4: Click Reply
click_by_pattern "Click Reply" 'button "Reply"'
wait_idle
sleep "$SNAPSHOT_DELAY"

# Step 5: Insert reply text via eval (most reliable method for Gmail)
log "Composing reply..."
COMPOSE_SELECTOR='[aria-label="Message Body"]'
attempt=0
INSERTED=false
while (( attempt < MAX_RETRIES )); do
  attempt=$((attempt + 1))
  log "Inserting text (attempt $attempt/$MAX_RETRIES)"
  if insert_text_via_eval "$COMPOSE_SELECTOR" "$REPLY_BODY"; then
    INSERTED=true
    break
  fi
  sleep "$SNAPSHOT_DELAY"
done
$INSERTED || die "Failed to insert reply text"

# Step 6: Verify the reply was composed
FIRST_LINE=$(echo "$REPLY_BODY" | head -1 | cut -c1-30)
verify_compose_content "$FIRST_LINE" || die "Reply text verification failed"

# Step 7: Send (or skip in dry-run mode)
if $DRY_RUN; then
  log "DRY RUN — reply composed but not sent"
  log "View live session: $(steel browser live --session "$SESSION" 2>&1 | jq -r '.data // empty')"
  echo '{"success":true,"action":"dry_run","message":"Reply composed, not sent"}'
  trap - EXIT  # keep session alive for inspection
  exit 0
fi

log "Sending reply..."
click_by_pattern "Click Send" 'button "Send"'
wait_idle
sleep "$SNAPSHOT_DELAY"

# Step 8: Verify send succeeded
SENT=false
for i in $(seq 1 "$MAX_RETRIES"); do
  VERIFY=$(steel browser eval "document.body.innerText.includes('Message sent') || document.body.innerText.includes('Your message has been sent')" --session "$SESSION" 2>&1)
  if [[ "$(json "$VERIFY" '.data')" == "true" ]]; then
    SENT=true
    break
  fi
  log "Send confirmation not found yet, waiting... ($i/$MAX_RETRIES)"
  sleep "$SNAPSHOT_DELAY"
done

if $SENT; then
  log "Reply sent successfully!"
  echo '{"success":true,"action":"sent","search_query":"'"$SEARCH_QUERY"'"}'
else
  log "WARNING: Could not confirm send. Check manually."
  echo '{"success":false,"action":"unconfirmed","search_query":"'"$SEARCH_QUERY"'"}'
  exit 1
fi
