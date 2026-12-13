---
description: Database standards for the LTI Go backend including schema design, goose migrations, zero-downtime changes, sqlc, query builder, transactions, connection pooling and database testing
globs: ["backend/db/**/*", "backend/sqlc.yaml", "backend/internal/**/adapters/postgres/**/*"]
alwaysApply: true
---

# Database Standards

## Table of Contents

- [Choosing a Tool](#choosing-a-tool)
- [Schema Design](#schema-design)
- [Migrations](#migrations)
  - [Rules](#rules)
  - [Zero-Downtime Changes](#zero-downtime-changes)
  - [Locks](#locks)
  - [Running Migrations](#running-migrations)
- [sqlc](#sqlc)
- [Query Builder](#query-builder)
- [Transactions](#transactions)
- [Error Translation](#error-translation)
- [Connection Pool](#connection-pool)
- [Query Performance](#query-performance)
- [Testing](#testing)

---

These rules apply to the PostgreSQL database of the backend. See [Backend Standards](./backend-standards.md) for the architecture, and [Data Model](./data-model.md) for the entities.

## Choosing a Tool

| The query | Use |
| --- | --- |
| Has a fixed shape, even with one or two optional filters | **sqlc** (default) |
| Changes its shape at runtime: many optional filters, variable sorting or columns | **go-sqlbuilder** |
| Changes the schema | **goose** migration |

Do not add an ORM, and do not build SQL by joining strings. All SQL lives in `adapters/postgres`.

## Schema Design

- **Names**: snake_case, plural tables, singular columns (`positions.salary_min`). Name every constraint that the code refers to.
- **Keys**: `bigint GENERATED ALWAYS AS IDENTITY`. Add an index to every foreign key, because PostgreSQL does not create one.
- **Types**: `text` with a `CHECK` for the length instead of `varchar(n)`, `timestamptz` instead of `timestamp`, and `numeric` for money that is added up or charged.
- **Nullability**: `NOT NULL` by default. Allow null only when "unknown" is a real case.
- **Fixed sets of values**: `text` with a `CHECK`, which is easier to change than a PostgreSQL enum.
- **Constraints**: repeat in the database the rules that protect its integrity (uniqueness, references, ranges). The domain gives the friendly message; the constraint covers concurrent writes.

## Migrations

### Rules

- **Plain SQL files** in `db/migrations`, created with `make migration name=add_position_location`.
- **One change per migration**, named after what it does.
- **Never edit or delete a migration that has been merged.** Fix it with a new one.
- **Keep the timestamps in order.** Goose refuses to run if a new migration is older than one already applied. If another branch was merged first, rename yours with a newer timestamp.
- **Write the `Down` section** for local development. In production, roll forward with a new migration: a `Down` can delete data.
- **No development or test data** in migrations. Reference data that the application needs is allowed.
- Update [data-model.md](./data-model.md) and run `make generate` in the same change.

```sql
-- db/migrations/20261201090000_create_positions.sql (some columns omitted)
-- +goose Up
CREATE TABLE positions (
    id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    title      text NOT NULL CHECK (char_length(title) <= 100),
    status     text NOT NULL DEFAULT 'Borrador'
               CHECK (status IN ('Open', 'Contratado', 'Cerrado', 'Borrador')),
    salary_min double precision CHECK (salary_min >= 0),
    salary_max double precision CHECK (salary_max >= 0),
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT positions_salary_range_check CHECK (salary_min <= salary_max)
);

-- +goose Down
DROP TABLE positions;
```

### Zero-Downtime Changes

During a rolling update, the old and the new version of the API use the same database. **Every migration must work with the version that is already running.** Split breaking changes into several deployments:

1. **Expand**: add the new structure without touching the old one.
2. **Migrate**: deploy code that writes to both and reads the new one, and backfill the existing rows.
3. **Contract**: once no running version uses the old structure, remove it.

| Change | Safe way |
| --- | --- |
| Add a column | Nullable or with a constant default |
| Add a required column | Add it as nullable, write it from the code, backfill, then add `NOT NULL` |
| Rename a column or table | Do not rename. Add the new one, copy, switch the code, drop the old one later |
| Drop a column | Remove it from the code first, drop it in a later deployment |
| Change a column's type | Same as a rename |
| Add a constraint to a large table | `ADD CONSTRAINT ... NOT VALID`, then `VALIDATE CONSTRAINT` in another migration |
| Add an index to a table in use | `CREATE INDEX CONCURRENTLY` |

**Backfill large tables in small batches**, outside the migration, so that rows are not locked for long.

### Locks

Most `ALTER TABLE` statements need an exclusive lock. If a long query is running, the statement waits, and every later query waits behind it. The migration command sets a `lock_timeout` so that it fails and can be retried instead.

Concurrent index builds cannot run in a transaction, so they go alone in their own migration:

```sql
-- db/migrations/20261201090200_index_positions_status.sql
-- +goose NO TRANSACTION
-- +goose Up
-- A failed concurrent build leaves an invalid index behind, so remove it before retrying.
DROP INDEX CONCURRENTLY IF EXISTS positions_status_idx;
CREATE INDEX CONCURRENTLY positions_status_idx ON positions (status);

-- +goose Down
DROP INDEX CONCURRENTLY IF EXISTS positions_status_idx;
```

### Running Migrations

- The migrations are **embedded** in the `migrate` command, which ships in the same image as the API, so both always match.
- Run it **once per deployment, before the new version starts**, as a Kubernetes Job. Do not run migrations when the API starts: every replica would try, and a failure would stop the API. See [Deployment Standards](./deployment-standards.md#migrations).
- A **lock in the database** keeps two runs from overlapping.
- Use a database user **with permission to change the schema only for this command**, if the platform allows it.

```go
// db/migrate.go
// Package db embeds the SQL migrations and applies them.
package db

import (
	"context"
	"database/sql"
	"embed"
	"fmt"
	"io/fs"

	"github.com/pressly/goose/v3"
	"github.com/pressly/goose/v3/lock"
)

//go:embed migrations/*.sql
var files embed.FS

// Migrate applies the pending migrations. A lock in the database makes other
// runs wait, so two of them never overlap.
func Migrate(ctx context.Context, conn *sql.DB) ([]*goose.MigrationResult, error) {
	migrations, err := fs.Sub(files, "migrations")
	if err != nil {
		return nil, fmt.Errorf("open migrations: %w", err)
	}
	locker, err := lock.NewPostgresSessionLocker()
	if err != nil {
		return nil, fmt.Errorf("create migration lock: %w", err)
	}
	provider, err := goose.NewProvider(goose.DialectPostgres, conn, migrations, goose.WithSessionLocker(locker))
	if err != nil {
		return nil, fmt.Errorf("load migrations: %w", err)
	}
	results, err := provider.Up(ctx)
	if err != nil {
		return nil, fmt.Errorf("apply migrations: %w", err)
	}
	return results, nil
}
```

```go
// cmd/migrate/main.go
func run(ctx context.Context, logger *slog.Logger) error {
	ctx, stop := signal.NotifyContext(ctx, os.Interrupt, syscall.SIGTERM)
	defer stop()

	cfg, err := config.FromEnv()
	if err != nil {
		return fmt.Errorf("read configuration: %w", err)
	}
	// The pool parser accepts settings such as pool_max_conns, which the API
	// reads from the same URL.
	poolConfig, err := pgxpool.ParseConfig(cfg.DatabaseURL)
	if err != nil {
		return fmt.Errorf("parse DATABASE_URL: %w", err)
	}
	connConfig := poolConfig.ConnConfig
	// Fail instead of queueing behind a long transaction and blocking every later query.
	connConfig.RuntimeParams["lock_timeout"] = "5s"

	conn := stdlib.OpenDB(*connConfig)
	defer func() { _ = conn.Close() }()

	results, err := db.Migrate(ctx, conn)
	if err != nil {
		return err
	}
	for _, result := range results {
		logger.Info("migration applied", "file", result.Source.Path, "duration", result.Duration.String())
	}
	logger.Info("database is up to date")
	return nil
}
```

## sqlc

- Write queries in the `queries.sql` of each feature, and run `make generate`.
- **Commit the generated code** and never edit it. CI runs `sqlc diff` to detect code that is out of date.
- Generated types **stay inside `adapters/postgres`**. Map them to domain types in the store.
- **List the columns**; do not use `SELECT *`.
- Use **`@name`** for parameters and **`sqlc.narg(name)`** for nullable ones.
- Pass lists with **`= ANY(@ids::bigint[])`**, and use `:copyfrom` or `:batchexec` for bulk writes.

```yaml
# sqlc.yaml
version: "2"
sql:
  # One entry per feature, so generated code stays inside its adapter.
  - engine: postgresql
    schema: db/migrations
    queries: internal/position/adapters/postgres/queries.sql
    gen:
      go:
        package: sqlcgen
        out: internal/position/adapters/postgres/sqlcgen
        sql_package: pgx/v5
        emit_pointers_for_null_types: true
        omit_unused_structs: true
```

```sql
-- internal/position/adapters/postgres/queries.sql
-- name: GetPosition :one
SELECT id, title, status, salary_min, salary_max
FROM positions
WHERE id = @id;

-- name: GetPositionForUpdate :one
SELECT id, title, status, salary_min, salary_max
FROM positions
WHERE id = @id
FOR UPDATE;

-- name: UpdatePositionDetails :exec
UPDATE positions
SET title = @title,
    salary_min = sqlc.narg(salary_min),
    salary_max = sqlc.narg(salary_max),
    updated_at = now()
WHERE id = @id;
```

An optional filter does not need a query builder:

```sql
-- name: ListPositions :many
SELECT id, title, status
FROM positions
WHERE (sqlc.narg(status)::text IS NULL OR status = sqlc.narg(status))
ORDER BY id DESC
LIMIT @page_size;
```

The store maps rows to the domain:

```go
// internal/position/adapters/postgres/store.go
// Package postgres stores job positions in PostgreSQL.
package postgres

import (
	"context"
	"errors"
	"fmt"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"lti.dev/backend/internal/position/adapters/postgres/sqlcgen"
	"lti.dev/backend/internal/position/domain"
	"lti.dev/backend/internal/shared/domainerror"
)

// Store reads and writes job positions.
type Store struct {
	pool *pgxpool.Pool
}

// NewStore returns a Store that uses the given connection pool.
func NewStore(pool *pgxpool.Pool) *Store {
	return &Store{pool: pool}
}

// Position returns the position with the given ID.
func (s *Store) Position(ctx context.Context, id int64) (domain.Position, error) {
	row, err := sqlcgen.New(s.pool).GetPosition(ctx, id)
	if err != nil {
		return domain.Position{}, fmt.Errorf("get position %d: %w", id, translateError(err))
	}
	return toPosition(row), nil
}

// UpdatePosition locks the position, applies change and saves the result in one transaction.
func (s *Store) UpdatePosition(
	ctx context.Context, id int64, change func(*domain.Position) error,
) (domain.Position, error) {
	var position domain.Position

	err := pgx.BeginFunc(ctx, s.pool, func(tx pgx.Tx) error {
		queries := sqlcgen.New(tx)

		row, err := queries.GetPositionForUpdate(ctx, id)
		if err != nil {
			return translateError(err)
		}
		position = toPosition(sqlcgen.GetPositionRow(row))

		if err := change(&position); err != nil {
			return err
		}
		return queries.UpdatePositionDetails(ctx, sqlcgen.UpdatePositionDetailsParams{
			ID:        position.ID,
			Title:     position.Title,
			SalaryMin: position.SalaryMin,
			SalaryMax: position.SalaryMax,
		})
	})
	if err != nil {
		return domain.Position{}, fmt.Errorf("update position %d: %w", id, err)
	}
	return position, nil
}

func toPosition(row sqlcgen.GetPositionRow) domain.Position {
	return domain.Position{
		ID:     row.ID,
		Status: domain.Status(row.Status),
		Details: domain.Details{
			Title:     row.Title,
			SalaryMin: row.SalaryMin,
			SalaryMax: row.SalaryMax,
		},
	}
}

func translateError(err error) error {
	if errors.Is(err, pgx.ErrNoRows) {
		return domainerror.ErrNotFound
	}
	return err
}
```

## Query Builder

Use go-sqlbuilder only when the shape of the query changes at runtime. Its compiler checks are weaker than sqlc's, so every dynamic query needs a test against a real database.

- **Values** always go through the builder's methods (`Equal`, `ILike`, `In`), which turn them into parameters. Never put them in the SQL with `fmt.Sprintf`.
- **Column names and sort directions cannot be parameters.** Choose them from a fixed list in the code, never from the request.
- **Escape `%` and `_`** in search terms, or users can match everything.
- **Always add a unique column** to `ORDER BY`, or rows can repeat or disappear between pages.

```go
// internal/candidate/adapters/postgres/search.go (the Store type is omitted)
// Column names cannot be query parameters, so they only come from this list.
var columnBySort = map[app.CandidateSort]string{
	app.SortByFirstName: "first_name",
	app.SortByLastName:  "last_name",
	app.SortByEmail:     "email",
}

var likeEscaper = strings.NewReplacer(`\`, `\\`, `%`, `\%`, `_`, `\_`)

// SearchCandidates returns one page of the candidates that match the filter.
func (s *Store) SearchCandidates(ctx context.Context, filter app.CandidateFilter) (app.CandidatePage, error) {
	sortColumn, ok := columnBySort[filter.Sort]
	if !ok {
		return app.CandidatePage{}, fmt.Errorf("search candidates: unknown sort %q", filter.Sort)
	}

	builder := sqlbuilder.PostgreSQL.NewSelectBuilder().From("candidates")
	if filter.Search != "" {
		pattern := "%" + likeEscaper.Replace(filter.Search) + "%"
		builder.Where(builder.Or(
			builder.ILike("first_name", pattern),
			builder.ILike("last_name", pattern),
			builder.ILike("email", pattern),
		))
	}

	var page app.CandidatePage
	countSQL, countArgs := builder.Select("count(*)").Build()
	if err := s.pool.QueryRow(ctx, countSQL, countArgs...).Scan(&page.Total); err != nil {
		return app.CandidatePage{}, fmt.Errorf("count candidates: %w", err)
	}

	// The ID makes the order stable when several rows share the same value.
	pageSQL, pageArgs := builder.Select("id", "first_name", "last_name", "email").
		OrderBy(sortColumn, "id").
		Limit(filter.Limit).
		Offset((filter.Page - 1) * filter.Limit).
		Build()
	rows, err := s.pool.Query(ctx, pageSQL, pageArgs...)
	if err != nil {
		return app.CandidatePage{}, fmt.Errorf("search candidates: %w", err)
	}
	page.Candidates, err = pgx.CollectRows(rows, pgx.RowToStructByName[domain.Candidate])
	if err != nil {
		return app.CandidatePage{}, fmt.Errorf("read candidates: %w", err)
	}
	return page, nil
}
```

## Transactions

- A transaction **starts and ends inside one store method**. Use cases and handlers never see it.
- To change an aggregate, the store **reads it with `FOR UPDATE`, applies the function it receives, and saves it**, as `UpdatePosition` does. This prevents two requests from overwriting each other.
- If several aggregates must change together, give that operation **its own port method**, implemented in one transaction.
- Use `pgx.BeginFunc`, which commits on success and rolls back on error.
- **Keep transactions short**: no HTTP calls, emails or file uploads inside them.
- When a transaction locks several rows, lock them **in the same order everywhere** to avoid deadlocks.
- If an event or message must be sent when data changes, **store it in the same transaction** (outbox table) and send it afterwards.

## Error Translation

Stores translate the errors that the domain knows, and return the others with context:

| PostgreSQL | Domain |
| --- | --- |
| `pgx.ErrNoRows` | `domainerror.ErrNotFound` |
| `23505` unique violation | A domain error for that constraint, such as a duplicated email |
| `23503` foreign key violation | A `ValidationError` on the field that refers to the missing row |

Read the code and the constraint from `*pgconn.PgError` with `errors.As`. Do not read the message.

Do not check whether an email exists before inserting it: another request can insert it in between. Insert it, and translate the unique violation.

## Connection Pool

- Create **one `pgxpool.Pool` per process**, in `cmd`.
- **Size it across all replicas**: `replicas x pool_max_conns` must stay below the `max_connections` of PostgreSQL, with room for migrations, administration and the extra pod of a rolling update.
- Configure it in the URL: `?pool_max_conns=10&pool_max_conn_lifetime=30m`.
- If the platform uses **PgBouncer in transaction mode**, use version 1.21 or later with prepared statements enabled, or add `default_query_exec_mode=exec` to the URL.

## Query Performance

- **Avoid N+1 queries**: load related rows with a join or with one `= ANY(@ids)` query, not inside a loop.
- **Index for real queries**, and check them with `EXPLAIN (ANALYZE, BUFFERS)` on realistic data. Every index slows down writes.
- **Searches with `ILIKE '%term%'`** cannot use a normal index. On large tables, add a `pg_trgm` GIN index.
- **`OFFSET` gets slower on later pages.** For large or infinite lists, paginate by the last seen key (`WHERE id < @last_id`).

## Testing

Test stores against a real PostgreSQL, started by testcontainers with the real migrations. This also tests the migrations.

```go
// internal/testdb/testdb.go
// Package testdb starts a real PostgreSQL for adapter tests.
package testdb

import (
	"context"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/jackc/pgx/v5/stdlib"
	"github.com/testcontainers/testcontainers-go"
	"github.com/testcontainers/testcontainers-go/modules/postgres"

	"lti.dev/backend/db"
)

// New returns a pool connected to an empty, migrated database. It is removed
// when the test ends.
func New(t *testing.T) *pgxpool.Pool {
	t.Helper()
	if testing.Short() {
		t.Skip("needs Docker")
	}

	container, err := postgres.Run(t.Context(), "postgres:18-alpine", postgres.BasicWaitStrategies())
	testcontainers.CleanupContainer(t, container)
	if err != nil {
		t.Fatalf("start PostgreSQL: %v", err)
	}

	pool, err := pgxpool.New(context.Background(), container.MustConnectionString(t.Context(), "sslmode=disable"))
	if err != nil {
		t.Fatalf("connect to PostgreSQL: %v", err)
	}
	t.Cleanup(pool.Close)

	conn := stdlib.OpenDBFromPool(pool)
	defer func() { _ = conn.Close() }()
	if _, err := db.Migrate(t.Context(), conn); err != nil {
		t.Fatalf("migrate: %v", err)
	}
	return pool
}
```

```go
// internal/position/adapters/postgres/store_test.go
package postgres_test

import (
	"errors"
	"testing"

	"lti.dev/backend/internal/position/adapters/postgres"
	"lti.dev/backend/internal/position/domain"
	"lti.dev/backend/internal/shared/domainerror"
	"lti.dev/backend/internal/testdb"
)

func TestStore_UpdatePosition(t *testing.T) {
	t.Parallel()
	pool := testdb.New(t)
	store := postgres.NewStore(pool)

	var id int64
	err := pool.QueryRow(t.Context(), "INSERT INTO positions (title) VALUES ('Original') RETURNING id").Scan(&id)
	if err != nil {
		t.Fatalf("insert position: %v", err)
	}

	t.Run("saves the change", func(t *testing.T) {
		_, err := store.UpdatePosition(t.Context(), id, func(position *domain.Position) error {
			return position.ChangeDetails(domain.Details{Title: "Updated", SalaryMin: new(30000.0)})
		})
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}

		got, err := store.Position(t.Context(), id)
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if got.Title != "Updated" || got.SalaryMin == nil || *got.SalaryMin != 30000 || got.Status != domain.StatusDraft {
			t.Errorf("unexpected position: %+v", got)
		}
	})

	t.Run("saves nothing when the change fails", func(t *testing.T) {
		errRejected := errors.New("rejected")

		_, err := store.UpdatePosition(t.Context(), id, func(position *domain.Position) error {
			position.Title = "Must not be saved"
			return errRejected
		})
		if !errors.Is(err, errRejected) {
			t.Fatalf("error = %v, want %v", err, errRejected)
		}

		got, err := store.Position(t.Context(), id)
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if got.Title != "Updated" {
			t.Errorf("title = %q, want %q", got.Title, "Updated")
		}
	})

	t.Run("reports a missing position", func(t *testing.T) {
		if _, err := store.Position(t.Context(), id+1); !errors.Is(err, domainerror.ErrNotFound) {
			t.Errorf("error = %v, want ErrNotFound", err)
		}
	})
}
```

Start one database per test function and share it between its subtests. `go test -short` skips these tests.
