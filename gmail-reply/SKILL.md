---
name: gmail-reply
allowed-tools:
  - "Bash(steel:*)"
  - "Bash(*gmail-reply*)"
description: >-
  Check Gmail inbox for unread emails, read email content, and send replies
  using Steel browser with a persistent profile session. Use this skill whenever
  the user asks about their email, wants to check Gmail, read messages, reply to
  someone, or manage their inbox. Also triggers for: "do I have new mail",
  "reply to that email", "what did X send me", "check my unread", "respond to
  the hackathon email", or any Gmail-related task. This skill handles Gmail's
  dynamic DOM, login-gated access, and TrustedHTML restrictions automatically.
---

# Gmail Reply

> Read and reply to Gmail messages via Steel browser. Bundles a self-healing
> bash script that handles Gmail's notoriously flaky DOM — stale element refs,
> TrustedHTML blocks, and login gates.

## When to use this vs steel-browser

Use **this skill** for Gmail tasks — it knows Gmail's specific quirks and has a
battle-tested script. Use **steel-browser** for general web browsing tasks.

## Prerequisites

- `steel` CLI installed and authenticated (`steel --version` to check)
- A Steel browser profile with an active Gmail session
- `jq` available on PATH

If the profile isn't logged into Gmail, the script will fail fast and tell you
how to fix it (start a manual session, open the live viewer, log in).

## Quick reference

### Reply to an email (one command)

```bash
bash <skill-path>/scripts/gmail-reply.sh "search term" "Your reply text here"
```

### Dry run (compose but don't send)

```bash
bash <skill-path>/scripts/gmail-reply.sh --dry-run "search term" "Draft reply"
```

### Use a specific profile

```bash
bash <skill-path>/scripts/gmail-reply.sh --profile work "subject line" "Reply body"
```

## Full workflow for agents

When the user asks you to check their email and reply, follow this sequence:

### Step 1: List unread emails

Start a Steel browser session with their profile and navigate to Gmail to see
what's in the inbox. Use snapshot to read the inbox grid:

```bash
SESSION="gmail-read-$$"
steel browser start --session "$SESSION" --session-timeout 3600000 --profile "$STEEL_PROFILE"
steel browser open https://mail.google.com --session "$SESSION"
steel browser wait --load networkidle --session "$SESSION"
steel browser snapshot -i -c --session "$SESSION" 2>&1 | jq -r '.data' | grep -i 'gridcell'
```

Parse the gridcell lines to extract sender, subject, date, and unread status.
Present them to the user in a table.

### Step 2: Read a specific email

Click into the email, then use `eval` to extract the body text (more reliable
than snapshot for email content):

```bash
steel browser eval "document.querySelector('[role=main]')?.innerText" --session "$SESSION"
```

### Step 3: Reply

For replies, use the bundled script — it handles all the self-healing retry
logic:

```bash
bash <skill-path>/scripts/gmail-reply.sh "search query" "Reply body"
```

If you already have a session open from Steps 1-2, stop it first so there's no
session conflict:

```bash
steel browser stop --session "$SESSION"
```

### Step 4: Always confirm before sending

Present the draft reply to the user and ask for confirmation before sending.
Use `--dry-run` if the user wants to preview in the browser. Only send when the
user explicitly approves.

## Gmail-specific gotchas (lessons learned)

These patterns were discovered through real usage and are encoded into the
bundled script. If you're doing manual Steel browser interactions with Gmail
instead of using the script, keep these in mind:

1. **Element refs expire instantly.** Gmail's DOM updates aggressively. Always
   take a fresh `snapshot -i -c` immediately before every click. Never reuse a
   ref from a previous snapshot.

2. **`fill` and `type` commands fail on Gmail compose.** The contenteditable
   Message Body element loses its ref between snapshot and action. Use
   `document.execCommand('insertText')` via `steel browser eval` instead.

3. **`innerHTML` is blocked.** Gmail enforces TrustedHTML policy.
   `execCommand('insertText')` is the only reliable text insertion method.

4. **Login detection matters.** If the profile session expired, Gmail redirects
   to `accounts.google.com`. Check the URL after navigation — if it contains
   `accounts.google.com`, stop and tell the user to re-authenticate.

5. **Verify after every critical action.** After composing, check the snapshot
   contains your text. After sending, check for "Message sent" in the page.

## Script details

The `scripts/gmail-reply.sh` script accepts these environment overrides:

| Variable | Default | Purpose |
|----------|---------|---------|
| `STEEL_PROFILE` | `default` | Browser profile name |
| `STEEL_SESSION_TIMEOUT` | `3600000` | Session timeout (ms) |
| `STEEL_MAX_RETRIES` | `3` | Retry attempts per action |
| `STEEL_SNAPSHOT_DELAY` | `2` | Seconds to wait before snapshot |

The script outputs structured JSON on success/failure so agents can parse results:

```json
{"success": true, "action": "sent", "search_query": "Cal Hacks"}
```
