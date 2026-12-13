---
description: Backend development standards, best practices, and conventions for the LTI Go application including pragmatic hexagonal architecture, use cases, HTTP API, error handling, security, and testing practices
globs: ["backend/**/*.go", "backend/go.mod", "backend/Makefile", "backend/.golangci.yml"]
alwaysApply: true
---

# Backend Project Standards and Best Practices

## Table of Contents

- [Overview](#overview)
- [Technology Stack](#technology-stack)
- [Project Structure](#project-structure)
- [Architecture: Pragmatic Hexagonal & DDD](#architecture-pragmatic-hexagonal--ddd)
  - [Layers and Dependency Rule](#layers-and-dependency-rule)
  - [Domain](#domain)
  - [Use Cases and Ports](#use-cases-and-ports)
  - [HTTP Adapter](#http-adapter)
  - [Composition Root](#composition-root)
  - [Guardrails](#guardrails)
- [Coding Standards](#coding-standards)
  - [Naming Conventions](#naming-conventions)
  - [Error Handling](#error-handling)
  - [Context and Concurrency](#context-and-concurrency)
  - [Logging](#logging)
- [API Design Standards](#api-design-standards)
- [Security](#security)
  - [Authentication and Authorization](#authentication-and-authorization)
- [Testing Standards](#testing-standards)
  - [Testing by Layer](#testing-by-layer)
  - [Test Conventions](#test-conventions)
  - [Layer Boundary Test](#layer-boundary-test)
- [Configuration Standards](#configuration-standards)
- [Development Workflow](#development-workflow)

---

## Overview

This document defines how to build the LTI backend, a Go HTTP API in the `backend/` folder. Two companion documents complete it:

- [Database Standards](./database-standards.md) - migrations, sqlc, query building, transactions and connection pooling
- [Deployment Standards](./deployment-standards.md) - container image and Kubernetes

## Technology Stack

- **Go 1.27**: language and toolchain
- **net/http**: routing and server. The standard router supports methods and path parameters, so do not add a web framework
- **PostgreSQL** with **pgx 5**: database and driver
- **sqlc**: typed Go code generated from SQL
- **go-sqlbuilder**: queries whose shape changes at runtime
- **goose 3**: SQL migrations
- **log/slog**: structured logging
- **testing** and **testcontainers-go**: tests, with a real PostgreSQL for database code
- **golangci-lint 2**: linting and formatting

Prefer the standard library. Add a dependency only when it saves significant work, and not for assertions, mocking or dependency injection.

## Project Structure

Code is organized by feature first, then by layer:

```
backend/
├── cmd/
│   ├── api/                     # Composition root of the HTTP API
│   └── migrate/                 # Applies the pending migrations and exits
├── db/
│   ├── migrate.go               # Embeds the migrations
│   └── migrations/              # Only goose SQL files
├── internal/
│   ├── position/                # One folder per feature
│   │   ├── domain/              # Entities, value objects and rules
│   │   ├── app/                 # Use cases and the ports they need
│   │   └── adapters/
│   │       ├── httpapi/         # Handlers, requests and responses
│   │       └── postgres/        # Store, queries.sql and generated sqlcgen/
│   ├── shared/                  # Code used by several features
│   ├── testdb/                  # PostgreSQL for tests
│   └── architecture_test.go     # Enforces the layer boundaries
├── deploy/k8s/                  # Kubernetes manifests
├── tools/go.mod                 # Pinned versions of the development tools
├── .golangci.yml
├── Dockerfile
├── Makefile
└── sqlc.yaml
```

Create a folder only when it has a file to hold.

## Architecture: Pragmatic Hexagonal & DDD

### Layers and Dependency Rule

Dependencies point inward, towards the domain:

| Layer | Contains | May import | Must not import |
| --- | --- | --- | --- |
| `domain` | Entities, value objects, rules, state transitions | Standard library without I/O, other `domain` packages, shared domain errors | Any other layer, HTTP, SQL, logging |
| `app` | Use cases, the ports they need, commands and filters | `domain`, other `app` packages | Adapters, HTTP, SQL |
| `adapters/httpapi` | Handlers, request and response types | `app`, `domain` | `adapters/postgres`, database packages |
| `adapters/postgres` | Queries, row mapping, transactions | `app`, `domain` | `adapters/httpapi`, HTTP |
| `cmd` | Wiring, configuration, startup and shutdown | Everything | - |

The [Layer Boundary Test](#layer-boundary-test) enforces these rules. Do not weaken it to make an import work; move the code to the right layer instead. It only checks imports, so rules written inside a handler or a SQL query still have to be caught in code review.

Choose where code goes by what the task needs:

| The task needs | Use |
| --- | --- |
| A rule, calculation, validation or state transition | A function or method in `domain` |
| To read or change one aggregate | A method in the feature's `app` service |
| Several aggregates, or an external system such as email or file storage | An `app` method that coordinates one port per system |
| A read that applies no rules, such as a list or report | A query that returns a read model defined in `app`, without loading aggregates |

### Domain

- Use **plain structs and functions**. Entities do not save themselves and know nothing about the database.
- Change state **through methods that enforce the rules** and leave the entity unchanged when they fail.
- Pass the **current time, random values and IDs as arguments**, so rules stay deterministic.
- An **aggregate** is what must be consistent after each change. Keep it small, and refer to other aggregates by ID.

```go
// internal/position/domain/position.go
// Package domain holds the rules of job positions.
package domain

import (
	"fmt"
	"strings"
	"unicode/utf8"

	"lti.dev/backend/internal/shared/domainerror"
)

// Status is the publication state of a position. Its values are part of the API contract.
type Status string

// Valid position statuses.
const (
	StatusOpen   Status = "Open"
	StatusHired  Status = "Contratado"
	StatusClosed Status = "Cerrado"
	StatusDraft  Status = "Borrador"
)

// MaxTitleLength is the maximum number of characters in a title.
const MaxTitleLength = 100

// Details are the fields that a recruiter can edit.
type Details struct {
	Title     string
	SalaryMin *float64
	SalaryMax *float64
}

// Position is a job offer that candidates can apply to.
type Position struct {
	ID     int64
	Status Status
	Details
}

// ChangeDetails replaces the details, or returns a ValidationError and leaves
// the position unchanged.
func (p *Position) ChangeDetails(details Details) error {
	if err := details.validate(); err != nil {
		return err
	}
	p.Details = details
	return nil
}

func (d Details) validate() error {
	fields := map[string]string{}

	if strings.TrimSpace(d.Title) == "" {
		fields["title"] = "Title is required"
	} else if utf8.RuneCountInString(d.Title) > MaxTitleLength {
		fields["title"] = fmt.Sprintf("Title cannot exceed %d characters", MaxTitleLength)
	}
	if d.SalaryMin != nil && *d.SalaryMin < 0 {
		fields["salaryMin"] = "Minimum salary cannot be negative"
	}
	if d.SalaryMax != nil && *d.SalaryMax < 0 {
		fields["salaryMax"] = "Maximum salary cannot be negative"
	} else if d.SalaryMin != nil && d.SalaryMax != nil && *d.SalaryMax < *d.SalaryMin {
		fields["salaryMax"] = "Maximum salary cannot be lower than minimum salary"
	}

	if len(fields) > 0 {
		return &domainerror.ValidationError{Fields: fields}
	}
	return nil
}
```

### Use Cases and Ports

- One `Service` per feature, with **one method per use case**. Do not create one type per use case.
- Define **interfaces where they are used**, with only the methods needed. Do not create generic repositories or interfaces for types with a single consumer that needs no fake.
- A use case **coordinates**; the rules it applies live in `domain`.
- Accept interfaces and **return concrete types**.

```go
// internal/position/app/service.go
// Package app holds the use cases of job positions.
package app

import (
	"context"

	"lti.dev/backend/internal/position/domain"
	"lti.dev/backend/internal/shared/optional"
)

// PositionStore is the port that the use cases need from persistence.
type PositionStore interface {
	Position(ctx context.Context, id int64) (domain.Position, error)
	// UpdatePosition locks the position, applies change and saves the result in
	// one transaction. It saves nothing if change returns an error.
	UpdatePosition(ctx context.Context, id int64, change func(*domain.Position) error) (domain.Position, error)
}

// Service runs the use cases of job positions.
type Service struct {
	positions PositionStore
}

// NewService returns a Service that uses the given store.
func NewService(positions PositionStore) *Service {
	return &Service{positions: positions}
}

// UpdatePositionCommand holds the fields to change. Absent fields keep their value.
type UpdatePositionCommand struct {
	Title     *string
	SalaryMin optional.Value[float64]
	SalaryMax optional.Value[float64]
}

// Position returns the position with the given ID.
func (s *Service) Position(ctx context.Context, id int64) (domain.Position, error) {
	return s.positions.Position(ctx, id)
}

// UpdatePosition changes the details of a position.
func (s *Service) UpdatePosition(ctx context.Context, id int64, cmd UpdatePositionCommand) (domain.Position, error) {
	return s.positions.UpdatePosition(ctx, id, func(position *domain.Position) error {
		details := position.Details
		if cmd.Title != nil {
			details.Title = *cmd.Title
		}
		if cmd.SalaryMin.Set {
			details.SalaryMin = cmd.SalaryMin.Pointer
		}
		if cmd.SalaryMax.Set {
			details.SalaryMax = cmd.SalaryMax.Pointer
		}
		return position.ChangeDetails(details)
	})
}
```

`UpdatePosition` receives a function so that the store can read, change and save in one transaction without exposing the transaction to the use case. See [Transactions](./database-standards.md#transactions).

Absent and null JSON fields mean different things in partial updates, and a plain pointer cannot tell them apart:

```go
// internal/shared/optional/optional.go
// Package optional tells apart a JSON field that is absent from one that is null.
package optional

import "encoding/json"

// Value is the zero value when the field is absent. When the field is present,
// Set is true and Pointer is nil only if the field was null.
type Value[T any] struct {
	Set     bool
	Pointer *T
}

// UnmarshalJSON is only called when the field is present.
func (v *Value[T]) UnmarshalJSON(data []byte) error {
	v.Set = true
	return json.Unmarshal(data, &v.Pointer)
}
```

### HTTP Adapter

- Handlers **parse the request, call one use case and write the response**. They contain no rules.
- Define **request and response types** here, and do not add JSON tags to domain types.
- **Return errors** from handlers, and let one shared function translate them into responses.

```go
// internal/position/adapters/httpapi/handler.go
// Package httpapi exposes job positions over HTTP.
package httpapi

import (
	"context"
	"fmt"
	"log/slog"
	"net/http"
	"strconv"

	"lti.dev/backend/internal/position/app"
	"lti.dev/backend/internal/position/domain"
	"lti.dev/backend/internal/shared/httpjson"
	"lti.dev/backend/internal/shared/optional"
)

type positionService interface {
	Position(ctx context.Context, id int64) (domain.Position, error)
	UpdatePosition(ctx context.Context, id int64, cmd app.UpdatePositionCommand) (domain.Position, error)
}

type handler struct {
	positions positionService
}

// Register adds the position routes to mux.
func Register(mux *http.ServeMux, logger *slog.Logger, positions positionService) {
	h := handler{positions: positions}
	mux.HandleFunc("GET /positions/{id}", httpjson.Handle(logger, h.get))
	mux.HandleFunc("PUT /positions/{id}", httpjson.Handle(logger, h.update))
}

type positionResponse struct {
	ID        int64    `json:"id"`
	Title     string   `json:"title"`
	Status    string   `json:"status"`
	SalaryMin *float64 `json:"salaryMin"`
	SalaryMax *float64 `json:"salaryMax"`
}

type updateRequest struct {
	Title     *string                 `json:"title"`
	SalaryMin optional.Value[float64] `json:"salaryMin"`
	SalaryMax optional.Value[float64] `json:"salaryMax"`
}

type updateResponse struct {
	Message string           `json:"message"`
	Data    positionResponse `json:"data"`
}

func (h handler) get(w http.ResponseWriter, r *http.Request) error {
	id, err := positionID(r)
	if err != nil {
		return err
	}
	position, err := h.positions.Position(r.Context(), id)
	if err != nil {
		return err
	}
	return httpjson.Write(w, http.StatusOK, toResponse(position))
}

func (h handler) update(w http.ResponseWriter, r *http.Request) error {
	id, err := positionID(r)
	if err != nil {
		return err
	}
	var request updateRequest
	if err := httpjson.Read(w, r, &request); err != nil {
		return err
	}
	position, err := h.positions.UpdatePosition(r.Context(), id, app.UpdatePositionCommand(request))
	if err != nil {
		return err
	}
	return httpjson.Write(w, http.StatusOK, updateResponse{
		Message: "Position updated successfully",
		Data:    toResponse(position),
	})
}

func positionID(r *http.Request) (int64, error) {
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil {
		return 0, fmt.Errorf("%w: invalid position ID", httpjson.ErrBadRequest)
	}
	return id, nil
}

func toResponse(position domain.Position) positionResponse {
	return positionResponse{
		ID:        position.ID,
		Title:     position.Title,
		Status:    string(position.Status),
		SalaryMin: position.SalaryMin,
		SalaryMax: position.SalaryMax,
	}
}
```

### Composition Root

`cmd/api` creates the dependencies and connects them by hand. Do not use a dependency injection library, global variables or `init` functions.

```go
// cmd/api/main.go
// Command api serves the LTI HTTP API.
package main

import (
	"context"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"

	positionhttp "lti.dev/backend/internal/position/adapters/httpapi"
	positionpg "lti.dev/backend/internal/position/adapters/postgres"
	positionapp "lti.dev/backend/internal/position/app"
	"lti.dev/backend/internal/shared/config"
)

const (
	readinessTimeout = 2 * time.Second
	shutdownTimeout  = 20 * time.Second
)

func main() {
	logger := slog.New(slog.NewJSONHandler(os.Stdout, nil))
	if err := run(context.Background(), logger); err != nil {
		logger.Error("api stopped", "error", err)
		os.Exit(1)
	}
}

func run(ctx context.Context, logger *slog.Logger) error {
	ctx, stop := signal.NotifyContext(ctx, os.Interrupt, syscall.SIGTERM)
	defer stop()

	cfg, err := config.FromEnv()
	if err != nil {
		return fmt.Errorf("read configuration: %w", err)
	}
	pool, err := pgxpool.New(ctx, cfg.DatabaseURL)
	if err != nil {
		return fmt.Errorf("create connection pool: %w", err)
	}
	defer pool.Close()

	server := &http.Server{
		Addr:              net.JoinHostPort("", cfg.Port),
		Handler:           newRouter(logger, pool),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       15 * time.Second,
		WriteTimeout:      30 * time.Second,
		IdleTimeout:       2 * time.Minute,
	}

	serverErr := make(chan error, 1)
	go func() { serverErr <- server.ListenAndServe() }()
	logger.Info("api started", "port", cfg.Port)

	select {
	case err := <-serverErr:
		return fmt.Errorf("serve: %w", err)
	case <-ctx.Done():
	}

	logger.Info("api stopping")
	shutdownCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), shutdownTimeout)
	defer cancel()
	if err := server.Shutdown(shutdownCtx); err != nil {
		return fmt.Errorf("shut down: %w", err)
	}
	return nil
}

func newRouter(logger *slog.Logger, pool *pgxpool.Pool) http.Handler {
	mux := http.NewServeMux()

	mux.HandleFunc("GET /livez", func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
	})
	mux.HandleFunc("GET /readyz", func(w http.ResponseWriter, r *http.Request) {
		ctx, cancel := context.WithTimeout(r.Context(), readinessTimeout)
		defer cancel()
		if err := pool.Ping(ctx); err != nil {
			logger.WarnContext(ctx, "not ready", "error", err)
			w.WriteHeader(http.StatusServiceUnavailable)
			return
		}
		w.WriteHeader(http.StatusOK)
	})

	positionhttp.Register(mux, logger, positionapp.NewService(positionpg.NewStore(pool)))

	return mux
}
```

### Guardrails

- Do not introduce abstractions, interfaces, or new layers unless needed by the current task.
- Reuse existing domain functions, use cases and queries before creating new files.
- Move code to `shared` only when a second feature needs it, and name the package after what it provides, never `utils` or `common`.
- Keep diffs focused on the requested slice.

## Coding Standards

### Naming Conventions

- **Packages**: short, lowercase, singular, without underscores (e.g., `position`, `httpapi`)
- **Files**: snake_case (e.g., `position_store.go`)
- **Exported and unexported names**: PascalCase and camelCase, constants included (e.g., `MaxTitleLength`)
- **Initialisms**: keep their case (e.g., `candidateID`, `baseURL`)
- **No repetition**: the package name is part of the name, so use `postgres.Store`, not `postgres.PostgresStore`
- **Getters**: no `Get` prefix (e.g., `service.Position`)
- **Import aliases**: only in `cmd`, where several features meet, as feature plus layer (e.g., `positionapp`)
- **English only**: names, comments, error messages and logs. The API's status values are an exception, because they are part of the contract

### Error Handling

- **Handle an error once**: either return it or log it, not both.
- **Add context when returning**: `fmt.Errorf("get position %d: %w", id, err)`. Do not start with "failed to".
- **Check with `errors.Is` and `errors.As`**, never by comparing messages.
- **Adapters translate** technical errors into domain errors (e.g., `pgx.ErrNoRows` into `domainerror.ErrNotFound`).
- **Do not panic** for expected failures.

```go
// internal/shared/domainerror/domainerror.go
// Package domainerror defines the errors that the domain reports and the HTTP
// layer translates into status codes.
package domainerror

import "errors"

// ErrNotFound means the requested entity does not exist.
var ErrNotFound = errors.New("not found")

// ValidationError lists the broken rules by field name.
type ValidationError struct {
	Fields map[string]string
}

func (e *ValidationError) Error() string {
	return "validation failed"
}
```

One function maps errors to HTTP responses, so every endpoint answers alike:

```go
// internal/shared/httpjson/httpjson.go
// Package httpjson reads and writes JSON requests, responses and errors.
package httpjson

import (
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"maps"
	"net/http"
	"slices"
	"strings"

	"lti.dev/backend/internal/shared/domainerror"
)

const maxBodyBytes = 1 << 20

// ErrBadRequest marks requests that cannot be parsed.
var ErrBadRequest = errors.New("bad request")

type errorResponse struct {
	Message string `json:"message"`
	Error   string `json:"error,omitempty"`
}

// Handle adapts a handler that returns an error, and translates that error
// into a response. The handler must not write the response before failing.
func Handle(logger *slog.Logger, handler func(http.ResponseWriter, *http.Request) error) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		err := handler(w, r)
		if err == nil {
			return
		}

		status, body := toErrorResponse(err)
		if status == http.StatusInternalServerError {
			logger.ErrorContext(r.Context(), "request failed", "method", r.Method, "route", r.Pattern, "error", err)
		}
		_ = Write(w, status, body)
	}
}

// Write sends body as JSON.
func Write(w http.ResponseWriter, status int, body any) error {
	payload, err := json.Marshal(body)
	if err != nil {
		return fmt.Errorf("encode response: %w", err)
	}
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	// The client is gone if this fails, so there is nobody left to answer.
	_, _ = w.Write(payload)
	return nil
}

// Read parses the request body into target.
func Read(w http.ResponseWriter, r *http.Request, target any) error {
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, maxBodyBytes)).Decode(target); err != nil {
		return fmt.Errorf("%w: invalid JSON body", ErrBadRequest)
	}
	return nil
}

func toErrorResponse(err error) (int, errorResponse) {
	var validationErr *domainerror.ValidationError
	switch {
	case errors.As(err, &validationErr):
		return http.StatusBadRequest, errorResponse{Message: "Validation failed", Error: joinFields(validationErr.Fields)}
	case errors.Is(err, ErrBadRequest):
		return http.StatusBadRequest, errorResponse{Message: "Invalid request", Error: err.Error()}
	case errors.Is(err, domainerror.ErrNotFound):
		return http.StatusNotFound, errorResponse{Message: "Resource not found"}
	default:
		return http.StatusInternalServerError, errorResponse{Message: "Internal server error"}
	}
}

func joinFields(fields map[string]string) string {
	messages := make([]string, 0, len(fields))
	for _, name := range slices.Sorted(maps.Keys(fields)) {
		messages = append(messages, name+": "+fields[name])
	}
	return strings.Join(messages, "; ")
}
```

### Context and Concurrency

- Pass **`ctx context.Context` as the first argument** of every function that does I/O, and never store it in a struct.
- Use the **request's context**, so work stops when the client disconnects.
- Start a goroutine only when you know **how it ends and who waits for it**. Work that must survive the request belongs in a queue or a job, not in a goroutine: the pod can stop at any time.
- Set a **timeout on every external call**. Never use `http.DefaultClient`, which has none.
- Run tests with the **race detector**.

### Logging

- Write **JSON to standard output** with `slog`. The platform collects it; do not write log files.
- Use a **constant message and key-value attributes**: `logger.Info("migration applied", "file", file)`.
- Pass the logger as a **dependency**; do not log from `domain` or `app`.
- **Never log** passwords, tokens, connection strings or candidates' personal data.

## API Design Standards

- [api-spec.yml](./api-spec.yml) is the **contract**. Update it before the code, and match its paths, field names and error format.
- Use **nouns for resources and HTTP methods for actions**.
- **Errors** use the `ErrorResponse` schema: `message` is safe to show, `error` gives the detail. Never return internal errors to the client.

| Status | When |
| --- | --- |
| 200 / 201 / 204 | Success / created / success without content |
| 400 | The request cannot be parsed or breaks a validation rule |
| 404 | The resource does not exist |
| 409 | Conflict with the current state, if the contract defines it |
| 500 | Unexpected error, logged with its cause |

- **Collections** are always paginated, with a maximum page size.
- **Return empty arrays**, not `null`: a nil slice becomes `null` in JSON, so create it with `make` or `[]T{}`.
- **Avoid CORS** by serving the web application and the API under the same origin through the Ingress. If that is not possible, allow only the configured origins, never `*`.

## Security

- **Validate all input** at the boundary (format) and in the domain (rules).
- **Limit** the body size and set every server timeout, as the examples do.
- **SQL**: always pass values as parameters. See [Query Builder](./database-standards.md#query-builder).
- **Secrets** come from the environment and are never committed, logged or baked into the image.
- **Uploads**: check the size and detect the type from the content, not from the name. Store files in object storage under a generated name, never on the container's disk.
- **Dependencies**: run `govulncheck ./...` in CI and keep Go updated.

### Authentication and Authorization

What an API needs depends on who can reach it. State in its documentation whether it is public or internal:

| API | Requires |
| --- | --- |
| **Public**: reachable from outside the cluster | User authentication, with one of the choices below |
| **Internal**: reachable only by other services | No user login. Restrict the callers as described in [Network Exposure](./deployment-standards.md#network-exposure) |
| **Public or internal, with data that depends on the user** | A verified user identity, and permission checks in the service |

Each project chooses where a public API authenticates users:

| Choice | How it works | Consider |
| --- | --- | --- |
| **BFF** (backend for frontend) | A service per client signs the user in, keeps the tokens on the server and gives the browser a session cookie | Can also shape the data for its client. One more service to build and operate. The cookie needs CSRF protection |
| **Authenticating proxy** | A ready-made proxy or gateway signs the user in before forwarding the request | No code to write. Nothing may reach the API without going through the proxy |
| **OIDC in the client** | The client signs in with OpenID Connect and PKCE, and the API verifies the access token | No extra service. The client stores the tokens, which in a browser are exposed to injected scripts |

Whatever the choice:

- **Check permissions in the service**, in `app` or `domain`. Whoever authenticates the user knows who they are, not whether they may see a given candidate.
- **Pass the identity between services as a signed token**, and verify its signature, issuer, audience and expiry. Do not trust a plain header such as `X-User-Id`, which any pod could send.
- **Read the identity in the HTTP adapter**, and pass it to the use case as an argument. `domain` and `app` know about users and permissions, not about tokens or cookies.
- **Do not store passwords.** Use an identity provider.

## Testing Standards

### Testing by Layer

Follow TDD and put most tests where the rules are:

| Layer | Test with | What to cover |
| --- | --- | --- |
| `domain` | Plain tests, no fakes | Every rule and edge case |
| `app` | Hand-written fakes of the ports | Coordination, partial updates and failure paths |
| `adapters/httpapi` | `httptest` with a fake service | Parsing, status codes and JSON shape |
| `adapters/postgres` | A real PostgreSQL | Queries, mapping, transactions and constraints |

Do not mock the database: a mock only proves that the code sends the SQL you wrote, not that the SQL works.

### Test Conventions

- Use **table-driven tests** with named cases, and keep the arrange, act and assert steps visible.
- Test **behavior through the exported API**, from a `_test` package.
- Run tests in **parallel** with `t.Parallel()`, and use `t.Context()` and `t.Cleanup()`.
- Compare with `==`, `errors.Is` and the standard library. Write messages as `got X, want Y`.
- Keep **coverage at 90% or higher**, excluding `cmd` and generated code.

```go
// internal/position/domain/position_test.go
package domain_test

import (
	"errors"
	"maps"
	"strings"
	"testing"

	"lti.dev/backend/internal/position/domain"
	"lti.dev/backend/internal/shared/domainerror"
)

func TestPosition_ChangeDetails(t *testing.T) {
	t.Parallel()

	tests := map[string]struct {
		details    domain.Details
		wantFields map[string]string
	}{
		"accepts valid details": {
			details: domain.Details{Title: "Backend Engineer", SalaryMin: new(30000.0), SalaryMax: new(45000.0)},
		},
		"accepts a title at the limit, counting characters instead of bytes": {
			details: domain.Details{Title: strings.Repeat("ñ", domain.MaxTitleLength)},
		},
		"rejects an empty title": {
			details:    domain.Details{Title: " "},
			wantFields: map[string]string{"title": "Title is required"},
		},
		"rejects a maximum salary lower than the minimum": {
			details:    domain.Details{Title: "Backend Engineer", SalaryMin: new(45000.0), SalaryMax: new(30000.0)},
			wantFields: map[string]string{"salaryMax": "Maximum salary cannot be lower than minimum salary"},
		},
	}

	for name, tt := range tests {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			original := domain.Position{ID: 1, Details: domain.Details{Title: "Original"}}
			position := original

			err := position.ChangeDetails(tt.details)

			if tt.wantFields == nil {
				if err != nil {
					t.Fatalf("unexpected error: %v", err)
				}
				if position.Details != tt.details {
					t.Errorf("details = %+v, want %+v", position.Details, tt.details)
				}
				return
			}
			var validationErr *domainerror.ValidationError
			if !errors.As(err, &validationErr) {
				t.Fatalf("error = %v, want a ValidationError", err)
			}
			if !maps.Equal(validationErr.Fields, tt.wantFields) {
				t.Errorf("fields = %v, want %v", validationErr.Fields, tt.wantFields)
			}
			if position != original {
				t.Errorf("position changed to %+v after an error", position)
			}
		})
	}
}
```

A fake is enough to test a use case:

```go
// internal/position/app/service_test.go
package app_test

import (
	"context"
	"testing"

	"lti.dev/backend/internal/position/app"
	"lti.dev/backend/internal/position/domain"
	"lti.dev/backend/internal/shared/domainerror"
	"lti.dev/backend/internal/shared/optional"
)

type fakePositionStore map[int64]domain.Position

func (f fakePositionStore) Position(_ context.Context, id int64) (domain.Position, error) {
	position, ok := f[id]
	if !ok {
		return domain.Position{}, domainerror.ErrNotFound
	}
	return position, nil
}

func (f fakePositionStore) UpdatePosition(
	ctx context.Context, id int64, change func(*domain.Position) error,
) (domain.Position, error) {
	position, err := f.Position(ctx, id)
	if err != nil {
		return domain.Position{}, err
	}
	if err := change(&position); err != nil {
		return domain.Position{}, err
	}
	f[id] = position
	return position, nil
}

func TestService_UpdatePosition_KeepsAbsentFieldsAndClearsNullOnes(t *testing.T) {
	t.Parallel()
	salaryMin, salaryMax := new(30000.0), new(45000.0)
	store := fakePositionStore{1: {ID: 1, Details: domain.Details{Title: "Original", SalaryMin: salaryMin, SalaryMax: salaryMax}}}

	_, err := app.NewService(store).UpdatePosition(t.Context(), 1, app.UpdatePositionCommand{
		SalaryMax: optional.Value[float64]{Set: true, Pointer: nil},
	})
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}

	want := domain.Details{Title: "Original", SalaryMin: salaryMin, SalaryMax: nil}
	if got := store[1].Details; got != want {
		t.Errorf("details = %+v, want %+v", got, want)
	}
}
```

[Database Standards](./database-standards.md#testing) shows how to test a store.

### Layer Boundary Test

Add this test when creating the backend. It covers every feature without further configuration.

```go
// internal/architecture_test.go
package internal_test

import (
	"go/parser"
	"go/token"
	"io/fs"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"testing"
)

const anyFeature = `^lti\.dev/backend/internal/[^/]+/`

var (
	domain      = regexp.MustCompile(anyFeature + `domain$`)
	app         = regexp.MustCompile(anyFeature + `app$`)
	anyLayer    = regexp.MustCompile(anyFeature + `(domain|app|adapters)(/|$)`)
	httpAdapter = regexp.MustCompile(anyFeature + `adapters/httpapi$`)
	pgAdapter   = regexp.MustCompile(anyFeature + `adapters/postgres(/|$)`)
	pureShared  = regexp.MustCompile(`^lti\.dev/backend/internal/shared/(domainerror|optional)$`)

	standardLibrary = regexp.MustCompile(`^[^./]+(/|$)`)
	inputOutput     = regexp.MustCompile(`^(net|os|database|log)(/|$)`)
	netHTTP         = regexp.MustCompile(`^net/http$`)
	database        = regexp.MustCompile(`^(database/sql|github\.com/jackc/pgx/.*)$`)
)

// isAllowed reports whether a file in the given folder of internal/ may import path.
func isAllowed(folder, path string) bool {
	matches := func(patterns ...*regexp.Regexp) bool {
		for _, pattern := range patterns {
			if pattern.MatchString(path) {
				return true
			}
		}
		return false
	}

	feature, layer, _ := strings.Cut(filepath.ToSlash(folder), "/")
	switch {
	case feature == "shared":
		return !matches(anyLayer)
	case layer == "domain":
		return matches(standardLibrary, domain, pureShared) && !matches(inputOutput)
	case layer == "app":
		return matches(standardLibrary, domain, app, pureShared) && !matches(inputOutput)
	case strings.HasPrefix(layer, "adapters/httpapi"):
		return !matches(database, pgAdapter)
	case strings.HasPrefix(layer, "adapters/postgres"):
		return !matches(netHTTP, httpAdapter)
	default:
		return true
	}
}

func TestLayerBoundaries(t *testing.T) {
	t.Parallel()

	err := filepath.WalkDir(".", func(file string, entry fs.DirEntry, err error) error {
		if err != nil || entry.IsDir() || !strings.HasSuffix(file, ".go") || strings.HasSuffix(file, "_test.go") {
			return err
		}
		source, err := parser.ParseFile(token.NewFileSet(), file, nil, parser.ImportsOnly)
		if err != nil {
			return err
		}
		for _, spec := range source.Imports {
			path, err := strconv.Unquote(spec.Path.Value)
			if err != nil {
				return err
			}
			if !isAllowed(filepath.Dir(file), path) {
				t.Errorf("%s must not import %s", file, path)
			}
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
}
```

## Configuration Standards

- Read settings **from the environment, once, at startup**, and fail immediately if a required one is missing.
- Pass each component only the settings it needs.

| Variable | Required | Meaning |
| --- | --- | --- |
| `DATABASE_URL` | Yes | PostgreSQL URL. It can include pool settings, such as `pool_max_conns` |
| `PORT` | No | HTTP port, 3000 by default |

Lint configuration:

```yaml
version: "2"

linters:
  default: standard
  enable:
    - bodyclose
    - errorlint
    - exhaustive
    - gosec
    - misspell
    - noctx
    - revive
    - sloglint
    - unconvert
    - unparam

formatters:
  enable:
    - gofmt
    - goimports
  settings:
    goimports:
      local-prefixes:
        - lti.dev/backend
```

Disable a lint rule only on the affected line, with the reason: `//nolint:gosec // reason`.

## Development Workflow

- **Feature Branches**: Develop features in separate branches, adding descriptive suffix "-backend" to allow working in parallel and avoid conflicts or collisions
- **Descriptive Commits**: Write descriptive commit messages in English
- **Code Review**: Code review before merging
- **Small Branches**: Keep branches small and focused

Development tools are pinned in their own module, so their dependencies do not mix with the application's:

```bash
mkdir tools && cd tools
go mod init lti.dev/backend/tools
go get -tool github.com/sqlc-dev/sqlc/cmd/sqlc@v1.31.1
go get -tool github.com/pressly/goose/v3/cmd/goose@v3.30.2
go get -tool github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v2.16.0
```

```makefile
-include .env
export

TOOL := go tool -modfile=tools/go.mod

.PHONY: run migrate migration generate lint test test-short check

run: ## Start the API
	go run ./cmd/api

migrate: ## Apply pending migrations
	go run ./cmd/migrate

migration: ## Create a migration: make migration name=add_position_location
	$(TOOL) goose -dir db/migrations create $(name) sql

generate: ## Regenerate the sqlc code
	$(TOOL) sqlc generate

lint:
	$(TOOL) golangci-lint run

test: ## Run every test (needs Docker)
	go test -race ./...

test-short: ## Run the tests that do not need Docker
	go test -short ./...

check: lint test ## Run every check that CI runs
	go mod tidy -diff
	$(TOOL) sqlc diff
	$(TOOL) goose -dir db/migrations validate
```

`make check` must pass before committing, and CI runs the same command. Values in `.env` must not be quoted, because Make keeps the quotes.
