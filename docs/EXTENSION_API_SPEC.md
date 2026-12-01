| Version | Summary |
| :--- | :--- |
| `20261129.01` | Initial Protocol v1.0 self-describing Extension API & standardized schema specification. |

# OwnSoma Extension API Specification (Protocol v1.0)

This specification defines how optional, user-configured datasources plug into the OwnSoma Fastify server and expose their schema, summaries, and read/write endpoints to clients (such as the OwnSoma iOS app, web dashboard, or local scripts).

Extensions are **opt-in**: if no extensions are configured in `server/config.json` (or if a read-only datasource file does not exist), `/api/v1/extensions` returns an empty list and core HealthKit syncing operates unchanged.

---

## 1. Configuration (`server/config.json`)

Each extension binds a logical `extension_id` to any SQLite database path (multiple extensions may share one SQLite file or each use their own):

```json
{
  "extensions": {
    "daily-habits": {
      "enabled": true,
      "database": "./data/habits.sqlite",
      "mode": "readwrite",
      "artifacts_dir": "./data/artifacts/daily-habits"
    }
  }
}
```

| Field | Description |
| :--- | :--- |
| `enabled` | Set `true` to expose the extension in `/api/v1/extensions`. |
| `database` | Relative (to `server/`) or absolute path to the backing SQLite file. |
| `mode` | `readwrite` (allows `POST`/`PATCH`/`DELETE` and initializes tables) or `readonly` (`OPEN_READONLY`; omitted silently if file is absent). |
| `artifacts_dir` | Optional directory for content-addressed binary attachments (`mode 0700` / files `0600`). |

---

## 2. Authentication & Caching

All `/api/v1/extensions/*` endpoints inherit the server's standard authentication and transport rules:
- **HTTPS with pinned TLS**
- **`Authorization: Bearer <api_key>`** header required on every request (`401` if missing, `403` if invalid)
- **`ETag` / `If-None-Match`:** Read endpoints (`GET`) emit strong `ETag` headers and return `304 Not Modified` when unchanged.

---

## 3. Standard Endpoints

| Method & Path | Purpose |
| :--- | :--- |
| `GET /api/v1/extensions` | Discovery catalog listing active extensions, capabilities, date coverage, and UI card hints. |
| `GET /api/v1/extensions/:extId/schema` | Self-describing JSON Schema (Draft 2020-12) + units, enums, and validation rules for the datasource. |
| `GET /api/v1/extensions/:extId/summary` | Pre-shaped, lightweight payload optimized for dashboard/mobile cards. |
| `GET /api/v1/extensions/:extId/records` | Filtered/paginated raw record queries (`?entity=`, `?from=`, `?to=`, `?limit=`). |
| `POST /api/v1/extensions/:extId/records` | Idempotent, schema-validated record upsert. Supports `?dry_run=true` for validation without writing. |
| `PATCH /api/v1/extensions/:extId/records/:id` | Partial in-place record update. |
| `DELETE /api/v1/extensions/:extId/records/:id` | Soft delete (`deleted_at`) when supported by the schema, or direct delete. |
| `POST /api/v1/extensions/:extId/artifacts` | Upload a base64-encoded attachment; returns its SHA-256 digest and metadata. |
| `GET /api/v1/extensions/:extId/artifacts/:sha256` | Retrieve a stored attachment by SHA-256 digest. |

---

## 4. Reference Example: Daily Habit Self-Tracker (`daily-habits`)

Below is a minimal reference example showing how a simple self-hosted **Daily Habit Tracker** extension implements the protocol.

### 4.1 SQLite Schema
```sql
CREATE TABLE IF NOT EXISTS habits (
    id TEXT PRIMARY KEY,               -- e.g. 'stretch', 'hydrate', 'read'
    name TEXT NOT NULL,                -- e.g. '10m Stretching'
    target_per_day REAL DEFAULT 1,     -- 1 for boolean check-in, or a count (e.g. 8 glasses)
    unit TEXT DEFAULT 'check'
);

CREATE TABLE IF NOT EXISTS habit_checkins (
    id TEXT PRIMARY KEY,
    client_entry_uuid TEXT UNIQUE,     -- Idempotency key
    day TEXT NOT NULL,                 -- Local ISO date 'YYYY-MM-DD'
    habit_id TEXT NOT NULL REFERENCES habits(id),
    value REAL NOT NULL DEFAULT 1,     -- 1 = completed, or numeric count
    note TEXT,
    updated_at TEXT DEFAULT CURRENT_TIMESTAMP,
    deleted_at TEXT,
    UNIQUE(day, habit_id)
);
```

### 4.2 Discovery Entry (`GET /api/v1/extensions`)
```json
{
  "protocol_version": "1.0",
  "extensions": [
    {
      "id": "daily-habits",
      "schema_version": "1.0.0",
      "display_name": "Daily Habits",
      "mode": "readwrite",
      "capabilities": ["read", "write", "timeseries"],
      "coverage": {
        "first_date": "2026-11-01",
        "last_date": "2026-11-29",
        "record_count": 84
      },
      "ui_cards": [
        {
          "card_id": "daily-habits.checklist",
          "title": "Daily Habits",
          "subtitle": "Daily check-ins & 7-day consistency",
          "renderer": "generic"
        }
      ],
      "links": {
        "schema": "/api/v1/extensions/daily-habits/schema",
        "summary": "/api/v1/extensions/daily-habits/summary",
        "records": "/api/v1/extensions/daily-habits/records",
        "artifacts": "/api/v1/extensions/daily-habits/artifacts"
      }
    }
  ]
}
```

### 4.3 Self-Describing Shape (`GET /api/v1/extensions/daily-habits/schema`)
```json
{
  "extension_id": "daily-habits",
  "schema_version": "1.0.0",
  "entities": {
    "checkins": {
      "type": "object",
      "required": ["day", "habit_id", "value"],
      "properties": {
        "client_entry_uuid": { "type": "string" },
        "day": { "type": "string", "format": "date" },
        "habit_id": { "type": "string" },
        "value": { "type": "number", "minimum": 0 },
        "note": { "type": "string" }
      }
    }
  }
}
```

### 4.4 Card Summary Output (`GET /api/v1/extensions/daily-habits/summary?day=2026-11-29`)
```json
{
  "extension_id": "daily-habits",
  "day": "2026-11-29",
  "completed_count": 2,
  "total_habits": 3,
  "rolling_7d_completion_pct": 81.0,
  "items": [
    { "habit_id": "stretch", "name": "10m Stretching", "value": 1, "target": 1, "completed": true },
    { "habit_id": "hydrate", "name": "Water", "value": 8, "target": 8, "unit": "glasses", "completed": true },
    { "habit_id": "read", "name": "Read 20 min", "value": 0, "target": 1, "completed": false }
  ]
}
```

### 4.5 Validated Write Input (`POST /api/v1/extensions/daily-habits/records`)
```json
{
  "client_entry_uuid": "a1b2c3d4-e5f6-7890-abcd-ef1234567890",
  "day": "2026-11-29",
  "habit_id": "read",
  "value": 1,
  "note": "Finished chapter 4 before bed"
}
```

---

## 5. Client Discovery & Offline Caching Guidelines

1. Clients query `GET /api/v1/extensions` after verifying server connectivity (`/api/v1/ping`).
2. Extensions absent from the catalog are hidden from card pickers so unconfigured datasources never clutter the UI.
3. Clients should cache `/summary` responses locally with device-lock encryption (`NSFileProtectionComplete` on iOS) and revalidate via `If-None-Match` on refresh.
