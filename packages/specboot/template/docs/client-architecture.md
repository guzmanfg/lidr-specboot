---
description: Architecture shared by all client applications (React web and Flutter mobile), including layers, allowed imports, the complexity ladder and guardrails
globs: ["frontend/src/**/*.{js,jsx,ts,tsx}", "mobile/**/*.dart"]
alwaysApply: true
---

# Client Architecture: Pragmatic Hexagonal & DDD

This document defines the architecture rules shared by every client application. The stack-specific documents explain how to apply them, with examples:

- [Frontend Standards](./frontend-standards.md) - React web application (`frontend/`)
- [Flutter Standards](./flutter-standards.md) - Flutter mobile application (`mobile/`)

Change a shared rule here, not in the stack-specific documents.

## Core Rule

Keep UI components thin: components render state and dispatch events/callbacks. Do not put business rules, validation logic, state transitions, or direct HTTP/storage I/O inside UI components.

## Layers and Dependency Rule

Organize code by feature first, then by layer. Dependencies point inward, towards the domain:

| Layer | Contains | May import | Must not import |
| --- | --- | --- | --- |
| `domain` | Types, rules, calculations, validation, state transitions | Other domain code | UI framework, router, HTTP client, any other layer |
| `data` | API functions, DTO mapping, and the state that exposes API data to the UI | `domain`, `use-cases`, shared API client | `ui` |
| `use-cases` | Multi-step workflows; ports received as arguments | `domain` | UI framework, HTTP client, `data`, `ui` |
| `ui` | Pages, components and UI-only state | `domain`, the state exposed by `data`, shared UI | HTTP client, API functions, DTO types |

- **App folder**: `app` wires everything together and may import any layer. It holds routes and providers, not business logic.
- **Shared folder**: move code to `shared` only when a second feature needs it.
- **No empty folders**: create a folder only when it has a file to hold. Most features need `domain`, `data` and `ui`; a feature with no rules of its own has no `domain` yet.
- **Automated checks**: each application must enforce these import rules with the check defined in its standards. Do not disable the check to make an import work; move the code to the right layer instead. It only checks imports, so business rules written directly inside a component still have to be caught in code review.

## Complexity Ladder

Avoid creating Use Case classes, generic repository interfaces, or boilerplate wrappers by default. Start at level 1 and move up only when the current task requires it.

| The task needs | Use |
| --- | --- |
| A rule, calculation, validation or state transition | Level 1: pure domain function |
| To read or write through one API call | Level 2: colocated query/mutation state |
| Several steps, side effects or external ports coordinated together | Level 3: explicit use case |

### Level 1 (Default): Pure Domain Functions & Value Objects

- Put business rules, calculations, eligibility checks, formatting/domain invariants, and state transitions in pure functions or lightweight value objects in the domain layer.
- Keep them framework-agnostic (no UI framework/router/HTTP imports) and easy to unit test directly.
- Prefer plain data + pure functions unless strict invariants or encapsulated value types add clear value.
- Pass the current date, random values and similar inputs as arguments so functions stay deterministic.

### Level 2 (Standard Reads & Writes): Colocated Query/Mutation State

- For typical API reads and mutations, use query/mutation hooks, providers or feature stores colocated in `data` and backed by a typed API client/adapter.
- Validate/map external DTOs at the adapter/data boundary so raw API shapes do not leak into UI components.
- Use pure domain functions for derived state and UI/view rules. Do not wrap every simple CRUD endpoint in a Use Case.

### Level 3 (Last Resort): Explicit Use Cases

- Create an explicit Use Case only when a workflow coordinates multiple steps, side effects, or external ports (e.g., multi-step checkout, offline queue + sync, cross-aggregate orchestration with rollback/error translation).
- Prefer simple, composable functions with explicit dependencies over heavy class hierarchies or DI boilerplate.

## Guardrails

- Do not introduce abstractions, interfaces, or new layers unless needed by the current task.
- Reuse existing domain helpers, value objects, and data hooks or providers before creating new files.
- Keep diffs focused on the requested slice.

## Testing Principle

Follow TDD and put most tests where the rules are. Test each layer at its own boundary: the domain without mocks, the data layer with a mocked HTTP client, use cases with fake dependencies, and the UI with a faked data layer.
