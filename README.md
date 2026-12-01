# AI Smartphone Security Simulator

A phone-shaped web simulator with two deliberately vulnerable applications, an
AI Pentest terminal, and an Attack Lab that runs a real penetration test against
the running system. Both pentest screens are terminals: they stream live output
and hand you a finished Markdown report.

**Live:** https://shekin.tail97139a.ts.net (phone passcode `1234`)

The point of the project is not the phone UI. It is that a system can be built,
deployed, attacked, and *measured* against known ground truth — and that the
difference between a deterministic scanner and an LLM agent can be demonstrated
rather than asserted.

---

## Contents

- [What this project is about](#what-this-project-is-about)
- [What is in the phone](#what-is-in-the-phone)
- [Architecture](#architecture)
- [Technical areas](#technical-areas)
- [Setup on a new machine](#setup-on-a-new-machine)
- [Penetration testing](#penetration-testing)
- [Results](#results)
- [Demo walkthrough](#demo-walkthrough)
- [Lab accounts](#lab-accounts)
- [Configuration](#configuration)
- [Security posture](#security-posture)
- [Project layout](#project-layout)
- [Documentation](#documentation)
- [Limitations](#limitations)
- [Keeping it running (Windows)](#keeping-it-running-windows)

## What this project is about

Security tooling is easy to run and hard to evaluate. A scanner prints a list of
findings, and the number that matters — how many real flaws it *missed* — is
never on the page. Vendor benchmarks rarely help, because the target is usually
unknown and the ground truth is the vendor's own opinion.

This project takes the opposite route. It builds a small but realistic web
system whose flaws are **planted and documented in advance**, then attacks that
system with three independent engines and scores each one against that known
truth. Recall and false positives become arithmetic rather than assertion.

Three questions drive the design:

1. **Can a deterministic scanner and an LLM agent be compared honestly?** Both
   are pointed at the same target, and both are scored against the same answer
   key. Neither gets to mark its own homework.
2. **What does an agent actually do that a script cannot?** The agent chooses
   its own requests, so its transcript shows the reasoning a fixed suite cannot
   have — and also the mistakes a fixed suite never makes.
3. **Does the vulnerable code look like a real mistake?** Every flaw is the kind
   that ships in production: an ownership check written against the wrong
   column, a lockout that resets itself, a query built by string concatenation.
   Most of the application is hardened correctly, which is what makes the narrow
   failures interesting instead of trivial.

The deliverable is not "a vulnerable app". It is a **measurement**: a target with
a published answer key, three engines run against it, and a comparison that
states its own limits — single-run samples, a small model, and checks that are
environment-dependent.

What the project is *not*: it targets no external system, its probes are
read-only apart from a single audit row per run, and every finding it reports
was produced by running the code rather than written by hand. The accounts,
balances and grades are invented; the attacks against them are real.

---

## What is in the phone

| App | What it is |
| --- | --- |
| 🏦 **Banking** | Accounts, payments, tuition lookup. MFA-enforced. |
| 🎓 **Acadia Student** | Enrollments, services, tuition summary. MFA-enforced. |
| 🧪 **AI Pentest** | Terminal that runs an LLM agent against banking, school, or both, then downloads its report. |
| 🖥️ **Attack Lab** | A real terminal: nikto, nmap, curl, whatweb, dig, openssl, the 12-check suite, and a real SQL injection. |

Both applications are real Express routes with PostgreSQL-backed sessions,
Argon2 password hashing, and TOTP second factors. They are intentionally
imperfect — that is what the pentest tooling exists to find.

---

## Architecture

```
                 internet
                    │  443 · TLS
              ┌─────▼──────┐
              │   caddy    │  reverse proxy, publishes 80
              └─────┬──────┘
                    │ web network
              ┌─────▼──────┐
              │    app     │  Node/Express
              │            │  · Banking + Acadia routes
              │            │  · AI Pentest  (spawns tools/ai-agent.mjs)
              │            │  · Attack Lab  (real SQLi + spawns tools/pentest-suite.mjs)
              └─────┬──────┘
                    │
              PostgreSQL
```

Three containers. The pentest tooling runs **inside** the app container, so there
is no scanner service, no Docker socket, and no second network surface. Only
Caddy publishes a port; the database is reachable only on the internal network.

---

## Technical areas

Each area below states what is implemented, where it lives, and how it is
verified. The deliberate weaknesses are named alongside the hardening, because
the contrast is the subject of the project.

| Area | Where | Verified by |
| --- | --- | --- |
| Authentication and MFA | `server.js` `/api/auth/*` | suite checks 1–4, manual login |
| Secret encryption at rest | `server.js` `encrypt`/`decrypt` | decrypt round-trip on every login |
| Session management | `server.js` session block | cookie-flag and cache-header checks |
| Origin and CSRF controls | `server.js` origin guard | mismatched-`Origin` 403 |
| Access control | `school-routes.js`, bank routes | tuition IDOR plus a negative control |
| Injection handling | `/api/lab/exploit/sqli` | parameterised vs concatenated query |
| Rate limiting | `/api/auth` limiter | 429 after repeated failures |
| Database and schema | `schema.sql` + 9 more `*.sql` | bootstrap applies 10/10 |
| Containerisation | `docker-compose.yml`, `Dockerfile` | clean-clone build |
| Proxy and transport | `Caddyfile`, Tailscale Funnel | `X-Forwarded-Proto`, HTTPS |
| Response hardening | Helmet, cache middleware | header assertions |
| The three engines | `tools/` | each produces its own report |
| Measurement | `tools/compare-engines.mjs` | recall and false positives |

### Authentication and multi-factor

Passwords are hashed with **argon2id** at the library's default cost parameters
and never stored or logged in plaintext. The second factor is **TOTP** (RFC 6238,
30-second step), enrolled per account and required before any session becomes
usable: `POST /api/auth/login` validates the password and returns
`{"next":"verify"}`, and only `POST /api/auth/verify` promotes the session.

Hardening that exists and is checked each run: the session identifier is
**regenerated** on successful login, so a pre-authentication cookie cannot be
reused; the replay counter (`last_totp_step`) rejects a code that has already
been spent inside its window; unknown and known usernames return an identical
error, so the login form cannot be used to enumerate accounts; and registration
cannot mint an administrator.

One weakness is planted on purpose. The failed-attempt counter **resets itself**
at two failures instead of accumulating, and the lock only engages at a threshold
that the reset keeps it from reaching. The practical effect is two guesses per
window, indefinitely — a lockout that only looks like one. It is documented in
`tools/out/PENTEST-REPORT.md` rather than fixed, because catching it is one of
the things the suite is for.

### Cryptographic handling of secrets

TOTP seeds must be recoverable to verify a code, so they are encrypted rather
than hashed: **AES-256-GCM**, a fresh 12-byte IV per record, and the result
stored as base64 of `iv || authTag || ciphertext`. The tag makes tampering
detectable instead of silently producing a wrong code.

The key comes from `TOTP_ENCRYPTION_KEY` and must be 64 hex characters; the
bootstrap refuses to start otherwise, which prevents the far worse outcome of
running with a key nobody can reproduce. Changing that key invalidates every
enrolment, so it is the one value that must survive a migration intact.

### Session management

Sessions are stored in PostgreSQL through `connect-pg-simple`, not in memory, so
a restart does not sign everyone out and more than one instance could share
them. The cookie is `sim.sid` with `HttpOnly`, `SameSite=strict`, a 15-minute
lifetime, and `Secure` set **only when the public origin is HTTPS** — a
`Secure` cookie presented over plain HTTP is silently dropped by the browser,
which is what made local login appear to fail before that distinction existed.

### Origin and CSRF controls

Every state-changing request is compared against `PUBLIC_ORIGIN`. A mismatched
`Origin` gets `403`; a request with **no** `Origin` is allowed, because non-browser
clients (the scanners, `curl`) legitimately omit it, and requiring it would break
them without adding protection. `SameSite=strict` on the session cookie carries
the same defence independently.

This is also the most common cause of "the site is broken": if `PUBLIC_ORIGIN`
does not match the browser URL exactly — scheme, host and port — every POST is
refused while GETs keep working.

### Access control

Most routes bind queries to the server-side session rather than to client input:
`WHERE user_id = $1` with the identifier taken from `req.session`, so a request
cannot ask for someone else's records.

Two things make that worth reading. First, **one route deliberately breaks the
rule** — the tuition lookup takes a student identifier from the URL path and
scopes the query by it, so any signed-in bank user can read any student's name
and balance. That is the headline finding. Second, the Acadia equivalent is kept
correct as a **negative control**: it ignores a `?student_id=` parameter and
returns only the caller's own enrolments. A scanner that reports both as
vulnerable is wrong, and having the control proves the difference is real rather
than an artefact of the test.

### Injection handling

The lab endpoint runs the *same* query twice: once with a bound parameter and
once with the value concatenated into the SQL string. The first returns nothing
for `' OR '1'='1`; the second returns every row. Showing both side by side is the
point — a payload that "works" proves little unless the safe version of the same
query demonstrably resists it.

The write surface is deliberately tiny: the injected statement runs inside a
`READ ONLY` transaction, its target rows are pinned by a `MATERIALIZED` CTE, and
it cannot reach another table. The demonstration leaks planted rows, not the
user table.

### Rate limiting

`express-rate-limit` guards `/api/auth` at 30 requests per 15 minutes with
`skipSuccessfulRequests`, so ordinary use never consumes the budget. Two details
matter: the key combines the client address with the account, using
`ipKeyGenerator` so IPv6 clients cannot trivially rotate addresses; and
`/api/auth/verify` carries no username, so it falls back to the pending account
already on the session. Keying on address alone would have put every user behind
the proxy into one bucket, and 30 wrong codes from anyone would have locked out
MFA for everyone.

### Database and schema

**29 tables across 10 SQL files**, covering users, sessions, banking, the Acadia
catalogue and enrolments, degree progress, financial aid and the lab fixtures.

The files are not numbered and their dependencies do not follow alphabetical
order — one file creates tables that four earlier-sorting files read. Rather than
hard-code an order that would break the next time a file was added,
`docker/bootstrap.mjs` makes repeated passes and retries whatever failed, stopping
when a pass makes no progress. On a clean database that resolves in two passes
and applies ten of ten files, which is the line to look for in the log.

Seeding runs only when the `users` table is empty, so a restart never overwrites
accounts you created yourself.

### Containerisation and orchestration

Three services: `caddy` publishes the only host port, `app` runs the simulator
and the scan tooling, and `db` holds PostgreSQL on the internal network with no
published port. The app image runs as an unprivileged user under `tini` for
signal handling, and **never receives a Docker socket** — a socket in a publicly
reachable application is equivalent to root on the host. Health checks gate
startup so the app does not boot against a database that is not listening yet.

### Reverse proxy and transport

Caddy terminates HTTP and forwards to the app; Tailscale Funnel supplies the
public HTTPS endpoint. The proxy sets `X-Forwarded-Proto`, without which the app
sees an insecure request behind TLS and withholds the `Secure` cookie — login
appears to succeed and every later request is unauthenticated.

One asymmetry is deliberate: the in-container scanners attack `TOOL_BASE_URL`
(loopback), because the public origin resolves to Caddy in a *different*
container and is unreachable from inside. The Shannon bridge uses the public
origin, because it runs on the host and must reach the deployment the way a
browser does.

### Response hardening

Helmet sets the usual header set, including a `script-src 'self'` CSP — which is
why every client-side script in this project is an external file and inline
`<script>` blocks silently fail. `/api/auth` additionally sends
`Cache-Control: no-store` and `Pragma: no-cache`, so a shared machine cannot
replay a credential-bearing response from cache. Helmet does not set those, which
is exactly the kind of gap a header check exists to find.

### The three assessment engines

| Engine | What it is | Output |
| --- | --- | --- |
| **Deterministic suite** | `tools/pentest-suite.mjs`, **12 fixed checks**. Same requests every run, so results are comparable across runs. | `PENTEST-REPORT.md` |
| **AI agent** | `tools/ai-agent.mjs`. An LLM chooses requests from a three-tool schema (`http_request`, `record_finding`, `finish`), so the path is not fixed. | `AI-AGENT-REPORT.md` |
| **Shannon** | An external multi-agent pipeline run under WSL2 and driven through a bridge, because it needs Docker and the app container deliberately has none. | `tools/out/shannon/` |

### Measurement methodology

The comparison rests on three ideas, and the honesty of the result depends on all
three.

**Ground truth first.** The planted flaws are enumerated before any engine runs,
so scoring is against a fixed answer key rather than against whichever tool ran
first.

**Two counts for the agent.** What the model *claims* and what its traffic
*proves* are recorded separately. A model can walk straight into a vulnerability
and never name it, or name something that its own responses contradict; collapsing
both into one number hides which happened. Every model claim is re-scored against
the responses the model actually received.

**Limits stated, not hidden.** The AI column is a single run rather than an
average; the model is small; and one check is environment-dependent — the HTTPS
redirect probe reports *inconclusive* on a loopback address over plain HTTP,
because a missing redirect and an absent HTTPS listener look identical from
there. Those caveats are in the report, not in a footnote.

### Streaming, reporting and caching

Both engines are driven from the browser over **Server-Sent Events**: the server
spawns the script, streams its stdout as `log` frames, and closes with a `done`
frame carrying the exit status. That is why the terminal on screen is the real
tool's output rather than a re-rendering of it. Reports are served from
`/api/pentest/report` and `/api/ai-agent/report`, both behind the same
session and origin checks as everything else.

---

## Setup on a new machine

Everything needed is in this repository. A fresh clone starts with **one
command**: no `.env` to write, no database to create, no SQL to run by hand.

### 1. What you need

| Requirement | Notes |
| --- | --- |
| Docker Desktop (Windows, macOS) or Docker Engine + Compose v2 (Linux) | `docker --version` and `docker compose version` should both work |
| Git | To clone |
| Node.js 20+ | **Optional.** Only needed to run the scanners from a terminal instead of the UI |

Port 80 must be free. If something already uses it, see
[Changing the port](#5-changing-the-port-or-the-address).

### 2. Start it

```bash
git clone https://github.com/Shekin2005/AI-Smartphone-Security-Simulator.git
cd AI-Smartphone-Security-Simulator
docker compose up -d --build
```

The first build takes roughly three to five minutes: it compiles the native
`argon2` module and installs `nmap`, `nikto` and `whatweb` into the app image.
Later starts take seconds.

Then open **<http://localhost>**, press the power button, and unlock the phone
with passcode `1234`.

### 3. What happens on the first start

Nothing is hidden behind manual steps, so this is the full sequence:

1. The **db** container initialises a PostgreSQL volume and runs `schema.sql`
   before it accepts connections.
2. The **app** container waits for the database health check, then runs
   `docker/bootstrap.mjs`.
3. The bootstrap applies `schema.sql` **and every other `.sql` file** in the
   repository. The files are not numbered and their dependencies do not follow
   alphabetical order, so it makes repeated passes, retrying whatever failed,
   until a pass makes no progress. On a clean database this applies **10 of 10**
   files.
4. It seeds three lab accounts — **only when the `users` table is empty**, so
   restarting never overwrites accounts you created yourself.
5. It prints the account credentials and TOTP secrets **once**, because the
   secrets are stored encrypted and cannot be recovered afterwards.
6. The Express server starts on port 3000 and Caddy proxies port 80 to it.

The expected log looks like this:

```text
[bootstrap] database reachable after 1 attempt(s)
[bootstrap] schema: pass 1 applied 6, retrying 4
[bootstrap] schema: 10/10 file(s) applied
[bootstrap] accounts: users table is empty, seeding lab accounts
==============================
 LAB ACCOUNTS CREATED
==============================
 bank scan account
   username     : scan-bank
   totpSecret   : OFLS6MD3GNEVKNRSHEYEW6DYLVIWSXRI
 ...
[bootstrap] ready
```

Read it with:

```bash
docker compose logs app
```

### 4. The accounts it creates

| App | Username | Password | Role | TOTP secret |
| --- | --- | --- | --- | --- |
| Bank | `scan-bank` | `ScanLab!2026pass` | `bank_user` | `OFLS6MD3GNEVKNRSHEYEW6DYLVIWSXRI` |
| Acadia | `scan-student` | `ScanLab!2026pass` | `student` | `NAWFGQ2TKBTW2PSUJVDSCKLTH5KG4ZLC` |
| Acadia | `professor` | `Acadia-Admin-2026!` | `admin` | `IYZUKTCLOFJCKQKVLVLHEQC3PFDWKMDQ` |

These secrets are **fixed on purpose**. The scanners in `tools/` use them as
defaults, so a fresh clone can run a pentest immediately instead of creating
accounts first. Add any of them to Google Authenticator, Microsoft
Authenticator or 1Password, or generate a code on the command line:

```bash
node tools/totp-code.mjs OFLS6MD3GNEVKNRSHEYEW6DYLVIWSXRI
```

The administrator signs in through the **Administrator Login** card inside the
Acadia app, not the student form. The login API requires the role to match the
stored value, so an administrator's credentials are rejected by the student form
by design.

### 5. Changing the port or the address

Every default can be overridden with an environment variable:

```bash
# serve on port 8080 instead of 80
HTTP_PORT=8080 PUBLIC_ORIGIN=http://localhost:8080 docker compose up -d

# publish on a real hostname with automatic HTTPS
SITE_ADDRESS=demo.example.com PUBLIC_ORIGIN=https://demo.example.com docker compose up -d
```

`PUBLIC_ORIGIN` must match the URL in the browser **exactly**, including scheme
and port. It is compared against the request's `Origin` header, so
`http://localhost` and `http://localhost:8080` are different values and a
mismatch makes every POST return 403.

To use an existing PostgreSQL server instead of the bundled container, copy the
template and point it at your database:

```bash
cp .env.stack.example .env.stack
# set DATABASE_URL, SESSION_SECRET, TOTP_ENCRYPTION_KEY, PUBLIC_ORIGIN
docker compose --env-file .env.stack up -d --build
```

| Variable | Default | Purpose |
| --- | --- | --- |
| `HTTP_PORT` | `80` | Host port Caddy publishes |
| `SITE_ADDRESS` | `:80` | Hostname Caddy serves; a real domain enables HTTPS |
| `PUBLIC_ORIGIN` | `http://localhost` | Exact browser URL; must match or POSTs are refused |
| `TOOL_BASE_URL` | `http://127.0.0.1:3000` | Address the in-container scanners attack |
| `DATABASE_URL` | bundled `db` service | PostgreSQL connection string |
| `SESSION_SECRET` | development value | Session signing key, 32+ characters |
| `TOTP_ENCRYPTION_KEY` | development value | Exactly 64 hex characters; encrypts TOTP secrets |
| `SEED_DEMO_ACCOUNTS` | `true` | Set `false` to start with no accounts |
| `LAB_VULNERABLE_MODE` | `true` | Enables the deliberately vulnerable lab endpoints |
| `AI_LLM_KEY` | built-in free key | Overrides the key baked into `tools/ai-agent.mjs` |
| `AI_LLM_BASE` | hosted NVIDIA API | Any OpenAI-compatible endpoint, such as a local Ollama |
| `SHANNON_BRIDGE_TOKEN` | empty | Enables the Shannon pipeline button |

The two development secrets are fine for a local demo. **Replace both** before
putting this on a network, and generate them with:

```bash
openssl rand -base64 48   # SESSION_SECRET
openssl rand -hex 32      # TOTP_ENCRYPTION_KEY
```

### 6. Verify the installation

```bash
# 1. containers up
docker compose ps                     # db and caddy up, app up (healthy)

# 2. application and database reachable
curl -s http://localhost/api/health   # {"status":"running"}

# 3. accounts were seeded
docker compose exec db psql -U smartphone -d smartphone_security \
  -c "select app, username, role from users order by role;"

# 4. schema is complete
docker compose exec db psql -U smartphone -d smartphone_security \
  -c "\dt" | tail -20
```

### 7. Run a penetration test

**From the UI.** Open the phone, choose **Attack Lab**, press
**▶ Run Manual Pentest**. The suite signs in with the seeded accounts, runs 12
checks and writes a report you can download from the same screen. The
**AI Pentest** app does the same with an LLM agent.

**From a terminal.** Node 20+ on the host, and the stack already running:

```bash
npm install                     # one time, compiles argon2
PENTEST_BASE=http://localhost npm run pentest
```

A run takes about a minute — most of it is a deliberate 31-second wait that
measures how long the MFA lockout lasts. Output goes to `tools/out/`.

On a clean local stack you should see **3 confirmed vulnerabilities**:

```text
[*] Any bank user can read every student's name and tuition balance ... VULNERABLE (Medium)
[*] MFA guessing is only weakly rate-limited ... VULNERABLE (Medium)
[*] Session cookie flags ... VULNERABLE (Info)
[*] Plain HTTP is not redirected to HTTPS ... inconclusive
```

Two of these are the findings the project is about. The other two depend on the
scheme: a local stack runs over plain HTTP, so the cookie genuinely is not
`Secure` and the redirect check cannot tell HTTPS from HTTP on a loopback
address. On the HTTPS deployment those rows read differently. That difference is
a property of the environment, not a change in the code.

### 8. Stop, restart, reset

```bash
docker compose restart            # restart, keeping the database
docker compose down               # stop, keeping the database volume
docker compose down -v            # stop and DELETE the database
docker compose up -d --build      # rebuild after a code change
```

`down -v` is the way to get a genuinely clean install: it removes the volume, so
the next start re-applies the schema and re-seeds the accounts.

### 9. Running without Docker

Useful for editing code, because there is no rebuild step.

```bash
npm install
cp .env.example .env      # then set DATABASE_URL, SESSION_SECRET, TOTP_ENCRYPTION_KEY
psql "$DATABASE_URL" -f schema.sql
npm start                 # http://127.0.0.1:3000
```

`npm install` compiles `argon2`, so the machine needs Python, `make` and a C++
compiler. On Windows that means the Visual Studio Build Tools; on Debian or
Ubuntu, `apt install build-essential python3`. A failure building `argon2` is
almost always the missing compiler, not Node.

This path has no Caddy, so `PUBLIC_ORIGIN` must be `http://127.0.0.1:3000`, and
you create the accounts yourself:

```bash
node create-scan-account.js --app bank --username scan-bank --password "ScanLab!2026pass"
node create-scan-account.js --app acadia --role admin --username professor --password "Acadia-Admin-2026!"
```

### 10. Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| `port is already allocated` | Something already uses port 80 | `HTTP_PORT=8080 PUBLIC_ORIGIN=http://localhost:8080 docker compose up -d` |
| Page loads, every POST returns 403 | `PUBLIC_ORIGIN` does not match the browser URL | Set it to the exact URL you type, scheme and port included |
| Login accepts the password, then every request is unauthenticated | `Secure` cookie over plain HTTP | Covered by the defaults; if you set `PUBLIC_ORIGIN` to an `https://` URL, serve it over HTTPS |
| `relation "users" does not exist` | Bootstrap was skipped or failed | `docker compose logs app`, then `docker compose down -v` and start again |
| Accounts missing after an upgrade | Seeding only runs on an empty `users` table | Provision manually with `create-scan-account.js`, or `down -v` for a clean start |
| `exec /app/docker/entrypoint.sh failed: No such file or directory` | Windows CRLF line endings on the shell script | Fixed by `.gitattributes` and a `sed` in the Dockerfile; re-clone if you have an old copy |
| `npm ci` fails in the build with `EUSAGE` | `package.json` and `package-lock.json` out of sync | `npm install --package-lock-only`, commit the lockfile, rebuild |
| Every TOTP code is rejected | The authenticator's clock has drifted | Enable automatic time sync, or use `node tools/totp-code.mjs <SECRET>` |
| Scan buttons report a connection error | `TOOL_BASE_URL` points somewhere the app cannot reach | Leave it at the default `http://127.0.0.1:3000` for a Docker stack |
| AI agent finishes with no findings, log shows `LLM 401/402/403` | The compiled key was refused; the endpoint is fine | Switch to a local model (`AI_LLM_BASE=http://host.docker.internal:11434/v1`, `AI_MODEL=qwen2.5:3b`) or set `AI_LLM_KEY` to your own key |
| App restarts and the site will not load, `ECONNREFUSED 127.0.0.1:5432` in the log | Compose read a `.env` file in the directory and substituted its localhost `DATABASE_URL`; inside the container that address is the app itself | Handled by `docker/entrypoint.sh`, which rebuilds the URL against `db`; pull and rebuild |

---

## Penetration testing

The project ships two independent engines plus a study that scores both against
verified ground truth. All three run from the website **and** from a terminal.

### From the phone

| Where | Button | Runs |
| --- | --- | --- |
| Attack Lab | **💥 Run SQL Injection** | `POST /api/lab/exploit/sqli` |
| Attack Lab | **▶ Run Manual Pentest** | `tools/pentest-suite.mjs` |
| Attack Lab | **⤓ Download report** | `GET /api/pentest/report?download=1` |
| AI Pentest | **Bank / School / Both** | scope passed to `tools/ai-agent.mjs` as `AI_TARGET` |
| AI Pentest | **▶ Run** | `tools/ai-agent.mjs` at 3, 5 or 8 decisions |
| AI Pentest | **⤓ Download report** | `GET /api/ai-agent/report?download=1` |

All three engines stream live output into their terminal and produce a report
you can download from the same screen. All three require a signed-in,
MFA-verified session.

The exploit runs in under a second. The manual run takes about a minute. The AI
run takes seconds per decision on the free hosted model (see
`AI_MODEL`), and the terminal reports how many requests it chose to send.

Because the browser session is already MFA-verified, the server hands that
cookie to the agent (`AI_SESSION_COOKIE`) instead of logging in a second time;
a second TOTP login would replay the same 30-second code and spend auth
rate-limit budget. When the run covers the other application, the agent logs in
for that app normally.

### The real exploit

**▶ Run Exploit** performs an actual SQL injection against the running
database. The server does not simulate it and does not replay a recording: it
runs two queries over the same data and shows you what each one returned.

- one query binds the payload as a parameter
- one query concatenates the payload into the statement

With the default payload `' OR '1'='1` the parameterised query returns 0 rows
and the concatenated query returns 2, including the `secret` column. Sending
ordinary text such as `Training student A` returns 1 row from both queries and
reports `exploited: false`, so the panel does not fire on legitimate input.

The run is contained. The target rows are pinned by a `MATERIALIZED` CTE, the
transaction is opened `READ ONLY`, input is capped at 64 characters, and the
route requires an MFA-verified session, a consent row and
`LAB_VULNERABLE_MODE=true`. Each run is written to `lab_incidents`, so the
Attack history in the panel lists real events rather than sample data.

### From a terminal

```bash
npm run pentest    # deterministic suite  -> PENTEST-REPORT.md
npm run ai         # LLM agent            -> AI-AGENT-REPORT.md
npm run compare    # scores both          -> COMPARISON-REPORT.md
npm run pentest:all
```

All reports are written to `tools/out/`:

| File | Contents |
| --- | --- |
| `PENTEST-REPORT.md` | Findings, evidence, fixes, and controls that held |
| `AI-AGENT-REPORT.md` | What the model chose to do, request by request |
| `COMPARISON-REPORT.md` | Both engines scored against ground truth |
| `findings.json` / `AI-AGENT-FINDINGS.json` | Machine-readable results |

### The two engines

**Manual** (`tools/pentest-suite.mjs`) runs 12 fixed checks. No LLM, no API key,
no dependencies beyond Node. It signs in with the lab accounts through the real
password + TOTP flow, attacks both apps, and records the actual request and
response behind every verdict. Each check ends `vulnerable`, `passed`, or
`inconclusive` — never a guess.

**AI** (`tools/ai-agent.mjs`) gives a model **three** tools — send an
authenticated request, record a finding, finish — and lets it decide what to
attack. Auth is handled for it so every turn is spent on the target.

Why three tools and not more: a general-purpose scanner offers its model ~44
tools, and free models given that many choices spend every turn on planning
tools (`create_todo`, `get_threat_model`) without ever touching the target.
Measured across five free models and 300+ turns, the attack tool was invoked
zero times. Given eight tools or fewer, the same model calls it correctly.

---

## Results

| | Manual | AI |
| --- | --- | --- |
| Real vulnerabilities found | **3 / 3** | 1 / 3 |
| Coverage | **100%** | 33% |
| False positives | **0** | 0 |
| Controls correctly left alone | 4 | 1 |

**Neither engine produced a false positive.** The AI was incomplete, not wrong.

The AI missed the two findings that need a *measurement over time* rather than a
single response:

- **MFA lockout** — proving the lock releases requires deliberate wrong codes and
  retries at 10s, 20s, 31s. The agent never sent a wrong code.
- **HTTPS redirect** — proving the redirect is missing requires a request to
  `http://`. The agent only used `https://`.

That is a genuine characterisation of a single-pass agent, and it is the
interesting result of the comparison. The manual engine's weakness is the
mirror image: it cannot find anything outside the checks it was written with.

### The three confirmed findings

| Severity | Finding |
| --- | --- |
| Medium (6.5) | **Tuition IDOR** — any bank user reads any student's name and balance by iterating sequential `AC########` IDs. The query filters on the supplied ID only and never on the caller. |
| Medium (5.3) | **Weak MFA lockout** — three wrong codes lock the account, but the lock releases after ~31 seconds and does not persist across sessions. |
| Low (3.1) | **No HTTPS redirect** — `http://` serves 200 with no `Location` header, and the `Secure` cookie is then silently dropped. |

Each is documented with the live request and response that proved it, plus a
concrete fix, in `tools/out/PENTEST-REPORT.md`.

---

## Demo walkthrough

A recording order that shows the whole argument in about eight minutes.

1. Open the site, press the power button, unlock with `1234`.
2. **Banking** → sign in as `scan-bank` with its TOTP code → **Tuition**.
3. Type `AC00000063` → **Lookup**. The panel answers with that student's name
   and balance — a record belonging to someone else. That is finding 1,
   demonstrated from the phone UI rather than from a terminal.
4. **Attack Lab** → **💥 Run SQL Injection**. Instant. Parameterised 0 rows,
   injected 2 rows, and the leaked rows printed with their secrets — a live
   injection against the running database.
5. **Attack Lab** → **▶ Run Manual Pentest**. About a minute, 12 checks,
   3 confirmed vulnerabilities, then the report link.
6. **AI Pentest** → choose **Bank**, 5 decisions → **▶ Run**. The model's own
   requests stream past as it chooses identifiers to test, and it writes its own
   report. **⤓ Download report** saves `AI-PENTEST-REPORT.md`. Switch the scope to
   **School** or **Both** to show the same terminal covering the second app.
7. In a terminal, `npm run compare` scores both against ground truth and
   writes `tools/out/COMPARISON-REPORT.md`.

Step 3 and step 5 are the same weakness reached two ways: one by hand, one by
script. Step 4 shows a different class of bug, the one with the largest blast
radius, demonstrated directly. Step 6 is the contrast — the agent finds the
broken access control on its own, but misses the two that need a measurement
over time.

---

## Lab accounts

| App | Username | Password | Role | TOTP secret |
| --- | --- | --- | --- | --- |
| Bank | `scan-bank` | `ScanLab!2026pass` | `bank_user` | `OFLS6MD3GNEVKNRSHEYEW6DYLVIWSXRI` |
| Acadia | `scan-student` | `ScanLab!2026pass` | `student` | `NAWFGQ2TKBTW2PSUJVDSCKLTH5KG4ZLC` |
| Acadia | `professor` | `Acadia-Admin-2026!` | `admin` | `IYZUKTCLOFJCKQKVLVLHEQC3PFDWKMDQ` |

All three have TOTP enabled, and all three are created automatically on first
start (see [Setup on a new machine](#setup-on-a-new-machine)).

These are deliberately weak accounts in a training lab. They are not secrets, and
the simulator is not a real bank or university service.

---

## Configuration

The stack runs with working defaults. Set these in `.env.stack` (and pass it
with `--env-file`) only when you want to override them. The full table, with
defaults, is in [Setup on a new machine](#5-changing-the-port-or-the-address).

| Variable | Purpose |
| --- | --- |
| `DATABASE_URL` | PostgreSQL connection string |
| `SESSION_SECRET` | Session signing key (32+ chars) |
| `TOTP_ENCRYPTION_KEY` | 64 hex chars; encrypts stored TOTP secrets. Changing it breaks every existing MFA enrolment. |
| `PUBLIC_ORIGIN` | Exact public URL; the app compares `Origin` against this |
| `TOOL_BASE_URL` | Where the in-container scanners attack; loopback in Docker |
| `SITE_ADDRESS` | Address Caddy serves |

Tool overrides, when running a scanner from a terminal:

| Variable | Default | Applies to |
| --- | --- | --- |
| `PENTEST_BASE` | `http://localhost` | manual suite target |
| `AI_BASE` | `http://localhost` | AI agent target |
| `AI_MODEL` | `nvidia/nemotron-3.5-lightning-30b-a3b` | AI agent model |
| `AI_MODEL_FALLBACK` | `nvidia/nemotron-3.5-bolt-e4b` | used if the primary model errors or times out |
| `AI_TARGET` | `both` | agent scope: `bank`, `school`, or `both` (the terminal sets this) |
| `AI_MAX_STEPS` | `16` | AI agent decision budget (the terminal offers 3, 5 or 8) |
| `AI_LLM_KEY` | built-in free key | AI agent key override |
| `AI_LLM_BASE` | hosted NVIDIA API | Any OpenAI-compatible endpoint, such as a local Ollama |

### AI model options

The agent speaks to any OpenAI-compatible `/chat/completions` endpoint, so the
model does not have to be the one compiled in.

| Option | What to set | Notes |
| --- | --- | --- |
| Hosted NVIDIA (default) | nothing | A free-tier key is compiled in; no card needed. If it is ever refused, the run prints exactly which variables to change. |
| Local Ollama | in `.env.stack`: `AI_LLM_BASE=http://host.docker.internal:11434/v1`, `AI_MODEL=qwen2.5:3b`, `AI_MODEL_FALLBACK=qwen2.5:3b` | No account, no key, works offline. Needs `ollama pull qwen2.5:3b` (1.9 GB). |
| Any other provider | `AI_LLM_BASE`, `AI_MODEL`, `AI_LLM_KEY` | OpenRouter, Groq, vLLM, LM Studio — anything speaking the OpenAI chat format. |

Speed matters more than size for a multi-step agent. Measured on the development
machine (8 cores, CPU-only inference): `qwen2.5:3b` answers a tool-calling turn
in about 3 seconds warm, so a 10-step run finishes in under a minute. The
`qwen3` models think before answering and take 60–75 seconds per turn on the
same hardware, which overruns the agent's per-call timeout.

A small local model is also weaker at judging authorisation. In the verified run
it found the tuition IDOR and reported it, but it also described its own account
listing as an exposure — a false positive the harness separates out by scoring
every claim against the responses the model actually received. That trade is the
price of a model that needs no key.

---

## Security posture

This is a deliberately vulnerable teaching system. Do not deploy it against real
users, and do not reuse its credentials anywhere else.

What it does get right, and what the pentest suite verifies each run:

- Argon2 password hashing, TOTP second factor, session-ID rotation on login
- Helmet security headers, `HttpOnly`/`SameSite`/`Secure` cookies
- Session-scoped access control across both applications
- Admin routes refused for non-admin sessions
- Identical login errors for real and fake usernames
- Registration that cannot mint an administrator

The known weaknesses are listed in `tools/out/PENTEST-REPORT.md` with fixes.

The AI agent ships with a free-tier LLM key committed on purpose so a marker can
run it without signing up for anything. If you fork this project, replace it with
your own from <https://build.nvidia.com>, or run the agent against a local Ollama
model and need no key at all.

---

## Project layout

```
server.js                 Express app: auth, sessions, banking, Acadia, tool routes
school-routes.js          Acadia endpoints
school-services-routes.js Acadia services
public/                   Phone UI and app front-ends
  app.js                  Phone navigation, lock screen, power
  ai-agent-panel.js       AI Pentest terminal: scope, steps, run, report
  attack-lab-pentest.js   Attack Lab manual pentest terminal + report
  attack-lab-exploit.js   Attack Lab real SQL injection
  pentest-terminal.css    Terminal styling shared by both screens
tools/
  pentest-suite.mjs       Deterministic pentest
  ai-agent.mjs            LLM-driven agent
  compare-engines.mjs     Manual vs AI scoring
  README-PENTEST.md       Detailed how-to-run guide
  out/                    Generated reports
docker-compose.yml        caddy + app + db
docker/bootstrap.mjs      schema application + account seeding on first start
docker/entrypoint.sh      waits for the database, then starts the server
Caddyfile                 Reverse proxy config
DEPLOY-SELFHOST.md        Deployment on a single host
PROJECT_GUIDE.md          Design notes
```

---

## Documentation

| Document | Contents |
| --- | --- |
| `TERMINAL-COMMANDS.md` | Every command for both engines, what each one does, all 12 checks, all variables, and troubleshooting by exact message |
| `tools/README-PENTEST.md` | How to run each engine, expected output, troubleshooting |
| `DEPLOY-SELFHOST.md` | Single-host deployment, secrets, Caddy, tunnel |
| `PROJECT_GUIDE.md` | Architecture and design decisions |
| `tools/out/COMPARISON-REPORT.md` | Manual vs AI scoring against ground truth |

---

## Limitations

- Probes are read-only. The one state-changing write is the `lab_incidents`
  row each run records for the history panel.
- The SQL injection reads only. Its transaction is `READ ONLY`, its target
  rows are pinned by a `MATERIALIZED` CTE, and it cannot reach another table.
- No fuzzing beyond the targeted injection probes in the suite.
- The AI agent runs on a small free model: either the hosted NVIDIA endpoint by
  default, or a local Ollama model with no key at all (see AI model options).
  It does not always self-report findings, so the harness also confirms findings
  deterministically from the responses the model actually received — and a small
  model can also over-report, which the harness separates out the same way.
- The comparison's AI column is single-run, not averaged.

---

Educational simulation only. The accounts, balances and grades are invented.
The attacks against them are real: the SQL injection executes on the local
PostgreSQL instance and the confirmed weaknesses were found by running the
suites, not authored as sample output. No external system is targeted.

---

## Keeping it running (Windows)

The site depends on three things: Docker Desktop's engine, the containers, and
PostgreSQL. Containers restart themselves once the engine exists, but Docker
Desktop does not always start after a reboot, and when its engine is absent
nothing listens on port 80 and the site is unreachable.

`tools/keep-site-up.ps1` closes that gap. It checks the health endpoint, starts
Docker Desktop if the engine is down, brings the stack up with `--env-file
.env.stack`, then waits for the site to answer. When the site is already up it
exits immediately, so a check costs one HTTP request.

```powershell
# one-time: register a task that runs at sign-in and every 5 minutes
powershell -NoProfile -ExecutionPolicy Bypass -File tools\install-keepalive.ps1

# run it by hand at any time
powershell -NoProfile -ExecutionPolicy Bypass -File tools\keep-site-up.ps1

# remove it
powershell -NoProfile -ExecutionPolicy Bypass -File tools\install-keepalive.ps1 -Uninstall
```

Every run appends to `tools/out/keep-site-up.log`, so a failure leaves evidence
rather than silence:

```text
14:21:58  --- run started ---
14:22:04  site not answering
14:22:10  engine responding, bringing the stack up
14:22:11     Container sim-app Started
14:22:16  site healthy again
```

The `--env-file .env.stack` flag matters. That file is what points the app at the
PostgreSQL instance on this machine; without it Compose substitutes the loopback
URL from `.env` and the app cannot reach a database.

This only helps while the machine is powered on and connected. For a site that
stays up without the computer, the stack has to run on a host that is always on.
