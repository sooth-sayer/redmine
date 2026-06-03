# Architecture Decision Record — Strengthen Redmine API Authentication

## ADR-1: Scope Selection — Which Pillars to Implement

### Context
Redmine issue #43881 proposes six pillars: Personal Access Tokens (with expiration), scopes, rate limiting, audit logging, granular endpoint control, and CORS configuration. The task asks to "pick a defensible slice and ship that."

### Options Considered

| Option | Scope | Security Impact | Integration Risk | Time Estimate |
|--------|-------|----------------|-----------------|---------------|
| A. Token expiration only | Small | High | Low | ~45 min |
| B. Token expiration + scopes | Medium | Very High | Medium | ~90 min |
| C. All three: expiration + scopes + rate limiting | Large | Maximum | Medium | ~2-3 hrs |
| D. Rate limiting only | Small | Medium | Low | ~45 min |
| E. Everything from the ticket | Very Large | Maximum | High | ~8+ hrs |

### Decision: Option C — All three pillars

### Rationale
- **Expiration** addresses the most critical gap (tokens never expire = permanent access on leak)
- **Scopes** enforce least-privilege, reducing blast radius of a compromised token
- **Rate limiting** protects against brute-force and abuse
- These three are complementary layers of defense-in-depth: expiration limits time, scopes limit permissions, rate limiting limits throughput
- Deferred pillars (audit, endpoint control, CORS) each need their own UI surface and are more "bolt-on" than core auth

### What I explicitly rejected
- **Option A** (expiration only): Too narrow. A "defensible slice" should demonstrably improve security posture, not just patch one hole. Expiration alone doesn't help when tokens have unlimited permissions.
- **Option D** (rate limiting only): "Bolted on" — a Rack middleware that doesn't integrate deeply with Redmine's auth model. Easy but shallow.
- **Option E** (everything): Audit logging needs a dedicated table + query UI + export. Endpoint control requires routing-level changes. These would be sprawling and half-finished.

---

## ADR-2: Token Expiration — Per-Token `expires_on` vs Global `validity_time`

### Context
Redmine's Token model already has dynamic expiration via `validity_time` — a class-level setting per action type. API tokens currently have `validity_time: nil` (never expire).

### Options Considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| A. Set `validity_time` for 'api' action | Add a proc that reads Setting | Minimal change, uses existing pattern | No per-token control; all tokens share same lifetime; can't set a specific expiry date |
| B. Add `expires_on` column | Explicit per-token expiration datetime | Per-token control; admin can set policy AND users see exact date; compatible with future PATs | Requires migration; `expired?` needs modification |
| C. Both: `validity_time` as default + `expires_on` as override | Belt and suspenders | Maximum flexibility | Confusing interaction between two expiry mechanisms |

### Decision: Option B — `expires_on` column

### Rationale
- Per-token `expires_on` is forward-compatible with future PAT support (each PAT would have its own expiration)
- Admin policy is enforced at creation time via `Setting.api_token_max_lifetime` → `expires_on`
- Users see a concrete date in the UI, not "will expire sometime based on when it was created"
- The existing `validity_time` mechanism continues to work for other token types (autologin, recovery, etc.) without interference
- `expired?` checks `expires_on` first, then falls back to `validity_time` — clean precedence

### Backward compatibility
Tokens without `expires_on` (all existing tokens) continue to work exactly as before. No migration that breaks existing deployments.

---

## ADR-3: Scopes — Reuse `oauth_scope` vs New Authorization Layer

### Context
Redmine already has an `oauth_scope` mechanism (added for Doorkeeper OAuth2 integration). When `user.oauth_scope` is set, `User#allowed_to?` filters permissions by intersecting them with the scope list via `Role#allowed_permissions(scope)`.

### Options Considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| A. New scope-checking system | Before-action filter in each controller checking token scopes | Explicit control per endpoint | Requires touching 20+ controllers; parallel auth system; maintenance burden |
| B. Reuse `oauth_scope` | Set `user.oauth_scope = token.scope_list` in `find_current_user` | Zero changes to controllers; battle-tested code; same behavior as OAuth tokens | Scopes must be permission symbols (not custom); couples API token scopes to OAuth semantics |
| C. Middleware-level scope enforcement | Rack middleware that blocks requests based on HTTP method/path | No model changes needed | Doesn't understand Redmine permissions; brittle URL matching; would need to duplicate permission logic |

### Decision: Option B — Reuse `oauth_scope`

### Rationale
This is the most impactful architectural decision in the implementation. The key insight came from reading the codebase:

```ruby
# User#allowed_to? already calls:
role.allowed_to?(action, @oauth_scope)

# Role#allowed_permissions does the intersection:
scope.present? ? unscoped & scope : unscoped
```

By setting `user.oauth_scope = token.scope_list` in `find_current_user`, scoped API tokens get the exact same permission filtering that OAuth tokens get — with zero changes to any controller or view.

This means:
- **30+ controllers** that use `accept_api_auth` all get scope enforcement for free
- An admin with a `[:view_issues]` scoped token loses admin powers (tested)
- The behavior is consistent with Redmine's existing OAuth integration
- Future changes to the permission system automatically apply to API token scopes

### Trade-off acknowledged
API token scopes use Redmine permission symbols (`:view_issues`, `:add_issues`, etc.). This is less intuitive than higher-level scopes like "read-only" or "issues:read". But it aligns with the existing permission model and avoids inventing a new abstraction layer. A future enhancement could map high-level labels to permission groups.

---

## ADR-4: Scope Storage — Comma-Separated Text vs JSON vs Join Table

### Options Considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| A. Comma-separated text column | `scopes = "view_issues,add_issues"` | Simple; works with SQLite/MySQL/PostgreSQL; easy to read | No referential integrity; parsing needed |
| B. JSON column | `scopes = ["view_issues", "add_issues"]` | Native array support in PostgreSQL | SQLite support is limited; MySQL JSON before 5.7 is problematic; Redmine supports all three |
| C. Join table `token_scopes` | Normalized: token_id + scope_name | Proper relational modeling; queryable | Requires two migrations; more complex queries; overkill for a short string list |

### Decision: Option A — Comma-separated text

### Rationale
- Redmine uses SQLite/MySQL/PostgreSQL. A text column works identically across all three.
- Token scopes are typically a short list (3–10 permissions). No need for queryable individual scopes.
- Matches the simplicity of Redmine's existing data model (no JSON columns anywhere in the schema).
- `scope_list` and `scope_list=` helpers provide clean API for reading/writing.
- Future migration to JSON or join table is straightforward if needed.

---

## ADR-5: Rate Limiting — In-Memory vs Redis vs Database

### Options Considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| A. In-memory sliding window | Hash of timestamps per client key | Zero dependencies; works out of the box; fast | Not shared across processes/servers; memory grows with clients |
| B. Redis-based | Store counters in Redis | Distributed; precise; battle-tested pattern | Adds Redis dependency; most Redmine installs don't have Redis |
| C. Database-based | Store request counts in a table | Shared across processes; no new dependency | Write amplification; table growth; cleanup overhead |
| D. Rack::Attack gem | Feature-rich rate limiting library | Extensive configuration; community maintained | New gem dependency; needs cache store configuration |

### Decision: Option A — In-memory sliding window

### Rationale
- **Redmine typically runs as a single process** (Puma single-worker or Passenger). In-memory is sufficient for the common case.
- **Zero new dependencies** — critical for a core Redmine change that must work on any deployment.
- **Automatic cleanup** via periodic garbage collection of stale entries.
- **Thread-safe** with Mutex (Puma uses threads).
- Rate limit state is ephemeral by design — a server restart resets counters, which is acceptable behavior.

### Trade-off acknowledged
Multi-process deployments (Puma with multiple workers, or multiple servers behind a load balancer) will have per-process rate limits, not global. This means the effective limit is `N × configured_limit` where N is the number of processes. This is explicitly documented. A Redis-backed implementation would solve this but adds operational complexity that most Redmine deployments don't need.

---

## ADR-6: Rate Limit Key — API Token vs IP vs Both

### Decision
Requests are keyed by **API token (SHA256 hash prefix)** when a token is present in headers/params, falling back to **IP address** for unauthenticated or password-authenticated requests.

### Rationale
- Token-based keying prevents a single compromised token from being used at unlimited rate, even from multiple IPs
- IP-based fallback protects against credential stuffing (many username/password attempts from one IP)
- The token value is hashed before using as a key (defense in depth — rate limit store doesn't hold raw tokens)
- Different tokens from the same IP get independent rate limits (correct behavior for shared-IP scenarios like corporate NAT)

---

## ADR-7: Token Storage — SHA256 Hash vs Plaintext vs bcrypt

### Context
API tokens stored in plaintext in the database are a significant risk. If the database is compromised, all tokens are immediately usable.

### Options Considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| A. SHA256 hash | Store `SHA256(token)`, hash input on lookup | Fast; deterministic lookup; industry standard for API tokens | Not resistant to offline brute force (mitigated by token length) |
| B. bcrypt/scrypt | Store slow hash of token | Brute-force resistant | Cannot look up by hash (bcrypt adds salt); requires scanning all tokens; O(N) lookup |
| C. Plaintext (current) | Store raw token | Simple | Database compromise = full token leak |

### Decision: Option A — SHA256

### Rationale
- 40-character random hex tokens have 160 bits of entropy — offline brute force is infeasible regardless of hash speed
- SHA256 is deterministic, enabling `WHERE value = SHA256(input)` — O(1) lookup, same as current behavior
- GitHub, GitLab, and Slack all use SHA256 for token storage
- `attr_accessor :plain_value` stores the plaintext in memory during creation only — shown once, then discarded
- Migration rake task (`redmine:tokens:hash_existing`) handles existing plaintext tokens

### Backward compatibility
- `Token.find_token` hashes the input before DB lookup — callers don't change
- Existing plaintext tokens must be migrated (one-time rake task)
- `Token.value` column limit changed from 40 to 64 (SHA256 hex = 64 chars)

---

## ADR-8: Personal Access Tokens — New Model vs New Action Type

### Options Considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| A. New `PersonalAccessToken` model | Separate table | Clean separation | Duplicate logic; separate auth path; migration complexity |
| B. New action type on Token | `add_action :pat, max_instances: 10` | Reuses all Token infrastructure (hashing, expiration, scopes, find_token) | Shared table; need `name` column |

### Decision: Option B — New action type

### Rationale
- PATs are fundamentally tokens with a name, optional expiration, and optional scopes — exactly what Token already supports
- `max_instances: 10` allows multiple PATs per user (vs API key's `max_instances: 1`)
- `User.has_many :personal_access_tokens` provides clean association
- Auth flow change is minimal: `Token.find_token('api', key) || Token.find_token('pat', key)`
- `last_used_on` column tracks when each token was last used for audit purposes

---

## ADR-9: Audit Logging — After-Action vs Middleware

### Options Considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| A. After-action callback | `after_action :log_api_request` in ApplicationController | Access to controller context (user, token, response status) | Only logs requests that reach Rails |
| B. Rack middleware | Log before/after app.call | Captures all requests including rate-limited/blocked | No access to user context; would duplicate auth logic |

### Decision: Option A — After-action callback

### Rationale
- The primary audit need is "who did what via API" — requires knowing the authenticated user and token
- Rate-limited requests (429) are not meaningful for user audit — they're already visible in rate limit headers
- `@current_api_token` set during auth is available for `token_id` in the log entry
- `rescue StandardError` ensures logging failures never break API requests

---

## ADR-10: Where to Enforce Expiration — Model vs Controller vs Both

### Options Considered

| Option | Description |
|--------|-------------|
| A. Model only | `Token.find_token` returns nil for expired tokens |
| B. Controller only | `find_current_user` checks `token.expired?` after finding |
| C. Both | Redundant check for defense in depth |

### Decision: Option A — Model level (`Token.find_token`)

### Rationale
- `find_token` is the single entry point for all token lookups (API key, atom, basic auth)
- Checking at the model level means expiration is enforced regardless of which controller or authentication path is used
- No risk of a controller forgetting to check expiration
- Consistent with how `find_token` already checks `validity_days` and user existence
- Added `return if token.expired?` right after the existing validation chain in `find_token`
