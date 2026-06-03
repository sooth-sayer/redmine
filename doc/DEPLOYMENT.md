# Deployment Guide — Strengthen Redmine API Authentication

## Prerequisites

- Redmine 6.1.2 on the `feature/strengthen-api-auth` branch
- Database backup taken before deployment
- Maintenance window recommended for the hashing migration (step 4)

## Deployment Steps

### 1. Back up the database

```bash
# PostgreSQL
pg_dump -U redmine redmine_production > backup_$(date +%Y%m%d).sql

# MySQL
mysqldump -u redmine -p redmine_production > backup_$(date +%Y%m%d).sql
```

**Critical:** Back up the `tokens` table separately — the hashing migration is irreversible:

```sql
CREATE TABLE tokens_backup AS SELECT * FROM tokens;
```

### 2. Deploy the application code

```bash
cd /path/to/redmine
git fetch origin
git checkout feature/strengthen-api-auth
bundle install --without development test
```

### 3. Run migrations (steps 1, 2, 4 are safe for zero-downtime)

```bash
RAILS_ENV=production bundle exec rake db:migrate
```

Migration details:
- `000001` — adds `expires_on`, `scopes` columns (nullable, no lock risk)
- `000002` — adds `name`, `last_used_on`; widens `value` to 64 chars; creates `api_audit_logs` table
- `000003` — **IRREVERSIBLE**: hashes existing plaintext API/PAT tokens with SHA256
- `000004` — adds index on `api_audit_logs.token_id`
- `20260528000001` — adds composite index on `tokens(action, value)`

### 4. Hashing migration notes

Migration `000003` hashes existing tokens. During this migration:
- Tokens being hashed become accessible only via the new code (which hashes input before lookup)
- The new application code must be deployed **before** or **atomically with** this migration
- If old code is still running on some app servers, tokens that have been hashed will fail authentication on those servers

**Recommended approach:**
1. Deploy new code to all app servers (code handles both plaintext and hashed lookups)
2. Run migrations
3. Verify authentication works

**Rollback (if needed before hashing):**
```bash
RAILS_ENV=production bundle exec rake db:rollback STEP=3
```
After hashing migration has run, rollback requires restoring from `tokens_backup`.

### 5. Configure new settings

In **Admin > Settings > API**:
- **Token max lifetime**: set to 90 days (recommended) or leave at 0 (unlimited)
- **Rate limiting**: enable and set requests/minute (default: 100). Note: rate limiting is per-process — with N Puma workers the effective limit is N × configured value. Adjust accordingly.
- **Audit logging**: enabled by default
- **CORS origins**: leave empty unless browser-based API clients are needed
- **Endpoint control**: leave all enabled unless specific controllers should be blocked

### 6. Set up scheduled tasks

```bash
# Clean up expired tokens (daily)
0 2 * * * cd /path/to/redmine && RAILS_ENV=production bundle exec rake redmine:tokens:destroy_expired

# Clean up old audit logs (weekly, keep 90 days)
0 3 * * 0 cd /path/to/redmine && RAILS_ENV=production bundle exec rake redmine:audit_logs:cleanup[90]
```

### 7. Verify deployment

```bash
# Check migrations ran
RAILS_ENV=production bundle exec rake db:migrate:status

# Verify no unhashed tokens remain
RAILS_ENV=production bundle exec rails runner "puts Token.where(action: %w[api pat]).where('LENGTH(value) = 40').count"
# Should output: 0

# Test API authentication
curl -s -o /dev/null -w "%{http_code}" -H "X-Redmine-API-Key: YOUR_KEY" https://redmine.example.com/users/current.json
# Should return: 200
```

## Rollback Procedure

### Before hashing migration ran:
```bash
RAILS_ENV=production bundle exec rake db:rollback STEP=5
git checkout 6.1.2
bundle install
```

### After hashing migration ran:
1. Restore tokens table from backup: `INSERT INTO tokens SELECT * FROM tokens_backup`
2. Roll back remaining migrations: `bundle exec rake db:rollback STEP=5`
3. Deploy previous code version

## Monitoring

### Key metrics to watch:
- `api_audit_logs` table size: `SELECT COUNT(*) FROM api_audit_logs`
- Rate limit hits: check application logs for 429 responses
- Token authentication failures: `SELECT COUNT(*) FROM api_audit_logs WHERE response_status = 401 AND created_at > NOW() - INTERVAL '1 hour'`

### Alerts to configure:
- Audit log table exceeds 10M rows
- More than 100 failed auth attempts per hour (potential brute force)
- Rate limiter returning 429 for a single IP more than 50 times per minute

## Advanced Configuration

### Rate Limiter Backend

By default, the rate limiter uses an **in-memory backend** (per-process). For multi-worker deployments where you need shared state across all workers:

```bash
# In your environment or .env file:
REDMINE_RATE_LIMIT_BACKEND=redis
REDMINE_RATE_LIMIT_REDIS_URL=redis://localhost:6379/1
```

With Redis backend, the configured rate limit is shared across all workers (not multiplied by N).

### Token Hash Pepper (HMAC)

For additional security, configure a server-side pepper for token hashing. When set, tokens are hashed using HMAC-SHA256 instead of plain SHA256:

```yaml
# config/configuration.yml
production:
  token_hash_pepper: "your-secret-pepper-value"
```

**Warning:** Changing the pepper after deployment will invalidate all existing hashed tokens. Set this before the initial hashing migration.

### Token Creation Rate Limiting

Token creation endpoints (`reset_api_key`, `create_personal_access_token`) are rate-limited to **5 creations per hour per user** to prevent abuse. This is enforced at the controller level independently of the API rate limiter.

### Audit Log Table Partitioning

For high-traffic instances where `api_audit_logs` grows beyond millions of rows, consider time-based partitioning:

```sql
-- PostgreSQL native partitioning (recommended for new installs)
CREATE TABLE api_audit_logs_partitioned (
  LIKE api_audit_logs INCLUDING ALL
) PARTITION BY RANGE (created_at);

CREATE TABLE api_audit_logs_2026_q1 PARTITION OF api_audit_logs_partitioned
  FOR VALUES FROM ('2026-01-01') TO ('2026-04-01');
-- Create quarterly partitions as needed
```

The batched `delete_older_than` method in `ApiAuditLog` already processes 10,000 rows per batch. With partitioning, old partitions can be dropped instantly instead:

```sql
DROP TABLE api_audit_logs_2025_q1;
```

### Stale Scopes Cleanup

PAT tokens may reference permissions that were later removed from Redmine. Run periodically:

```bash
RAILS_ENV=production bundle exec rake redmine:tokens:cleanup_stale_scopes
```
