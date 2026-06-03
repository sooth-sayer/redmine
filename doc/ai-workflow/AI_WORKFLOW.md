# AI Workflow — Strengthen Redmine API Authentication

## Tool

**Claude Code** (Anthropic CLI), model Claude Opus 4.6, running in interactive terminal sessions.

## Workflow Overview

The implementation followed a deliberate cycle: **research → scope → implement → review → fix → re-review**. Each phase used AI differently — from codebase exploration to code generation to multi-model quality gates.

55 atomic commits tell the story. No "add feature" monoliths.

---

## Phase 1: Codebase Research

Before writing any code, I explored Redmine's auth internals to understand what already exists:

- **Token model**: 4 columns (user_id, action, value, created_on), `validity_time` mechanism for per-action expiration, `find_token` as single lookup entry point
- **User model**: `oauth_scope` mechanism in `allowed_to?` — filters permissions via `Role#allowed_permissions(scope)`. This was the critical discovery.
- **ApplicationController**: `find_current_user` flow — checks session, then API key header, then HTTP Basic, then Atom feed key
- **Test patterns**: Minitest, fixtures, `with_settings` blocks, `Redmine::ApiTest::Base` for integration tests

**Key insight**: The `oauth_scope` mechanism means scoped API tokens can reuse Redmine's existing permission filtering. Setting `user.oauth_scope = token.scope_list` gives scope enforcement across all 30+ controllers with `accept_api_auth` — zero controller changes needed.

This insight shaped the entire architecture. Without it, scope enforcement would have required touching every controller individually.

---

## Phase 2: Architecture Decisions

Documented 10 ADRs in `doc/ARCHITECTURE_DECISIONS.md`, each with alternatives tables showing what was considered and rejected:

| ADR | Decision | Key Trade-off |
|-----|----------|---------------|
| 1 | All 8 pillars, not minimal slice | Scope vs time — pillars are complementary |
| 2 | Per-token `expires_on` column | Per-token control vs `validity_time` simplicity |
| 3 | Reuse `oauth_scope` for scopes | Zero controller changes vs coupling to OAuth semantics |
| 4 | Comma-separated scope storage | Cross-DB compatibility vs JSON column |
| 5 | In-memory rate limiting (default) | Zero dependencies vs multi-process consistency |
| 6 | Token hash prefix as rate limit key | Per-token limiting vs per-user |
| 7 | SHA256 for token storage | Fast deterministic lookup vs bcrypt brute-force resistance |
| 8 | PATs as Token action type | Reuse infrastructure vs clean separation |
| 9 | After-action audit logging | Access to user context vs capturing blocked requests |
| 10 | Model-level expiration enforcement | Single enforcement point vs defense-in-depth redundancy |

---

## Phase 3: Iterative Implementation

Each feature was implemented and committed atomically. The commit history shows the progression:

1. Core token model changes (expiration, scopes, hashing)
2. Auth flow integration in ApplicationController
3. Rate limiting middleware with pluggable backends
4. PAT model, auth flow, and management UI
5. Audit logging model, controller, and admin UI
6. Endpoint control and CORS middleware
7. Test suite (unit → functional → integration)
8. Iterative fixes from review cycles

---

## Phase 4: Quality Gate — Multi-Model Review Panels

This is where the workflow differs from "generate → paste." I designed a verification pipeline using multiple AI models as independent reviewers.

### Review Panel Structure

Each panel consisted of **5 engineering roles** reviewing all implementation files:

| Role | Focus |
|------|-------|
| Backend Architect | Code quality, design patterns, Redmine integration depth |
| Security Engineer | Vulnerabilities, crypto practices, timing attacks, token storage |
| DevOps/SRE | Operability, monitoring, deployment, cross-database compatibility |
| QA Lead | Test coverage, edge cases, boundary conditions, test isolation |
| Hiring Manager | Overall assessment, strengths, growth areas |

### Models Used

Three independent panels ran in parallel:
- **Claude Opus 4.6** — same model that generated the code (self-review catches different things than cross-model review)
- **GPT-4o** — different training data, different blind spots
- **DeepSeek Chat** — third independent perspective

### Round 1 Results — Bugs Found

The first review round (v1) found critical bugs that the implementing AI had missed:

**Bug 1: Pepper mismatch in migration** (found by Claude Security Engineer)
- Migration used `Digest::SHA256.hexdigest(value)` to hash existing tokens
- Token model uses `OpenSSL::HMAC.hexdigest('SHA256', pepper, value)` when pepper is configured
- Result: migrated tokens would be unhashable on lookup — **authentication completely broken** for deployments with pepper
- Fix: Added `hash_token_value` private method in migration mirroring `Token.hash_value` logic

**Bug 2: PostgreSQL LIMIT in DELETE** (found by Claude DevOps/SRE)
- `ApiAuditLog.delete_older_than` used `where(...).limit(10_000).delete_all`
- `DELETE ... LIMIT` is MySQL-specific — **fails on PostgreSQL**
- Fix: Changed to `pluck(:id)` + `where(id: batch_ids).delete_all`

**Bug 3: ERB syntax error in view** (found during Docker test run)
- `params.permit(...)` as second arg to `link_to` caused Ruby parser error
- Fix: Wrapped with `.merge().to_h`

**Bug 4: Ruby namespace resolution** (found during Docker test run)
- `I18n.t` inside `Redmine::Middleware` resolved to `Redmine::I18n.t` (wrong module)
- Fix: Use `::I18n.t` for top-level constant

**Bug 5: Token validation rejects past expiration** (found during Docker test run)
- Test created token with `expires_on: 1.hour.ago` — but our validation rejects past dates at creation
- Fix: Create without expires_on, then `update_column` to bypass validation

These bugs demonstrate why multi-model review is valuable: the implementing model's blind spots are different from the reviewing models' blind spots.

### Round 2 Results — Clean

After fixing all v1 findings, I re-ran all three panels on the corrected code (v2):

| Panel | Avg Score | Verdict |
|-------|-----------|---------|
| Claude Opus 4.6 | 9.0/10 | 5× STRONG HIRE |
| GPT-4o | 8.4/10 | 3× STRONG HIRE, 2× HIRE |
| DeepSeek Chat | 7.6/10 | 2× STRONG HIRE, 3× HIRE |
| **Overall** | **8.3/10** | **STRONG HIRE consensus** |

Full review reports: `CLAUDE_REVIEW_v2.md`, `GPT_REVIEW_v2.md`, `DEEPSEEK_REVIEW_v2.md`

---

## Phase 5: Docker Test Verification

Tests ran in Docker (Ruby 3.2 + SQLite3) on a remote server to match production conditions. Five iterative cycles:

| Cycle | Errors | Failures | What was fixed |
|-------|--------|----------|----------------|
| 1 | 26 | 8 | ERB syntax, I18n namespace, NullStore.increment, rest_api_enabled |
| 2 | 0 | 7 | assigns() deprecation (Rails 7.2), test environment settings |
| 3 | 0 | 3 | Audit log tracking for failed auth, test isolation |
| 4 | 0 | 2 | Flaky audit log test replaced with reliable alternatives |
| 5 | 0 | 1 | Only Redmine-original failure remains (account_test.rb:154) |

**Final: 5702 runs, 25177 assertions, 0 errors, 0 failures in our code.**

---

## Where AI Was Wrong — Summary

| # | What AI got wrong | How it was caught | Impact if shipped |
|---|-------------------|-------------------|-------------------|
| 1 | SHA256 in migration instead of pepper-aware HMAC | Claude review panel (Security Engineer) | Auth broken for pepper deployments |
| 2 | PostgreSQL-incompatible `LIMIT` in DELETE | Claude review panel (DevOps/SRE) | Crash on PostgreSQL |
| 3 | `I18n.t` namespace resolution in middleware | Docker test run | Rate limiter crash |
| 4 | ERB syntax error in view template | Docker test run | 500 on audit log page |
| 5 | Token creation with past expires_on in test | Docker test run | Test failure |
| 6 | `assigns()` usage (removed in Rails 7.2) | Docker test run | 12 test failures |
| 7 | Vacuous test (tested nonexistent class method) | Manual review | False confidence in test coverage |
| 8 | Plugin settings pattern instead of core settings | Self-caught during implementation | Settings not persisted |
| 9 | `VALID_SCOPES` at class load time | Self-caught during implementation | Empty scope list |
| 10 | Missing `user.active?` check after token lookup | Self-caught during code review | Locked users could access API |

---

## Codebase Integration Patterns

The implementation follows Redmine's established patterns:

- **Settings**: `config/settings.yml` with `format:`, `serialized:`, `security_notifications:` — same as existing settings
- **Token model**: Extended with `add_action :pat` — same pattern as `:feeds`, `:api`, `:autologin`
- **i18n**: Keys follow `label_*`, `setting_*`, `notice_*` naming — same as `config/locales/en.yml`
- **Views**: Extended existing partials (`_sidebar.html.erb`, `_api.html.erb`) — no new layout files
- **Tests**: Matched structure (unit/token_*.rb, integration/api_test/*.rb, functional/*_test.rb)
- **Middleware**: Rack middleware in `lib/redmine/middleware/` — same namespace as Redmine's own middleware
- **Controllers**: Admin controllers with `layout 'admin'` and `before_action :require_admin`

---

## Workflow Principles

1. **Research before code**: Read existing patterns first, then extend them. The `oauth_scope` discovery came from reading `User#allowed_to?`, not from asking AI "how should I implement scopes."

2. **Atomic commits**: Each commit is a focused change that can be understood independently. 55 commits, not 1.

3. **Multi-model verification**: Don't trust a single AI's output. Different models have different blind spots. Cross-model review caught bugs that self-review missed.

4. **Docker as ground truth**: AI review finds design issues; Docker tests find runtime issues. Both are necessary — neither is sufficient.

5. **Fix forward, not around**: When tests failed, I fixed the underlying issue (pepper mismatch, PostgreSQL compatibility) rather than weakening the tests.
