---
description: Frontend development standards, best practices, and conventions for the LTI React application including pragmatic hexagonal architecture, component patterns, state management, UI/UX guidelines, and testing practices
globs: ["frontend/src/**/*.{js,jsx,ts,tsx}", "frontend/cypress/**/*.{ts,js}", "frontend/tsconfig.json", "frontend/cypress.config.ts", "frontend/package.json"]
alwaysApply: true
---

# Frontend Project Configuration and Best Practices

## Table of Contents

- [Overview](#overview)
- [Technology Stack](#technology-stack)
  - [Core Technologies](#core-technologies)
  - [UI Framework](#ui-framework)
  - [State Management & Data Flow](#state-management--data-flow)
  - [Testing Framework](#testing-framework)
  - [Development Tools](#development-tools)
- [Project Structure](#project-structure)
- [Architecture in React](#architecture-in-react)
  - [Layers](#layers)
  - [Complexity Ladder Examples](#complexity-ladder-examples)
- [Coding Standards](#coding-standards)
  - [Naming Conventions](#naming-conventions)
  - [Component Conventions](#component-conventions)
  - [State Management](#state-management)
- [UI/UX Standards](#uiux-standards)
  - [Bootstrap Integration](#bootstrap-integration)
  - [Form Handling](#form-handling)
  - [Navigation Patterns](#navigation-patterns)
  - [Accessibility](#accessibility)
- [Testing Standards](#testing-standards)
  - [Testing by Layer](#testing-by-layer)
  - [End-to-End Testing with Cypress](#end-to-end-testing-with-cypress)
  - [Test Organization](#test-organization)
- [Configuration Standards](#configuration-standards)
  - [TypeScript Configuration](#typescript-configuration)
  - [ESLint Configuration](#eslint-configuration)
  - [Environment Configuration](#environment-configuration)
- [Performance Best Practices](#performance-best-practices)
  - [Component Optimization](#component-optimization)
  - [Bundle Optimization](#bundle-optimization)
  - [API Efficiency](#api-efficiency)
- [Development Workflow](#development-workflow)
  - [Git Workflow](#git-workflow)
  - [Development Scripts](#development-scripts)
  - [Code Quality](#code-quality)
- [Migration Strategy](#migration-strategy)
  - [Migrating to the Feature Structure](#migrating-to-the-feature-structure)
  - [TypeScript Migration](#typescript-migration)

---

## Overview

This document outlines the best practices, conventions, and standards used in the LTI frontend application. These practices ensure code consistency, maintainability, and optimal development experience.

## Technology Stack

### Core Technologies
- **React 18.3.1**: Modern React with functional components and hooks
- **TypeScript 4.9.5**: For type safety and better development experience
- **Create React App 5.0.1**: Build tooling and development server
- **React Router DOM 6.23.1**: Client-side routing and navigation

### UI Framework
- **Bootstrap 5.3.3**: CSS framework for responsive design
- **React Bootstrap 2.10.2**: Bootstrap components for React
- **React Bootstrap Icons 1.11.4**: Icon library
- **React DatePicker 6.9.0**: Date input components

### State Management & Data Flow
- **TanStack Query 5**: Server state (queries, mutations, caching)
- **React Hooks**: useState for local UI state
- **React Beautiful DND 13.1.1**: Drag and drop functionality
- **Axios**: HTTP client for API communication

### Testing Framework
- **Cypress 14.4.1**: End-to-end testing
- **Jest**: Unit testing (via Create React App)
- **React Testing Library**: Component testing utilities

### Development Tools
- **ESLint**: Code linting with React-specific rules
- **TypeScript**: Static type checking
- **Web Vitals**: Performance monitoring

## Project Structure

The layers are defined in [Client Architecture](./client-architecture.md):

```
frontend/
├── public/                      # Static assets
├── src/
│   ├── app/                     # Composition root: App.tsx, routes, providers
│   ├── features/
│   │   └── positions/
│   │       ├── domain/          # Pure rules, types, value objects
│   │       ├── data/            # API adapter, DTO mapping, query/mutation hooks
│   │       ├── use-cases/       # Only for multi-step workflows (see the ladder)
│   │       └── ui/              # Pages, components and UI-only hooks
│   ├── shared/
│   │   ├── api/                 # Configured HTTP client
│   │   └── ui/                  # Components and UI-only hooks used by several features
│   ├── assets/                  # Images, fonts, static resources
│   ├── index.tsx                # Application entry point
│   └── index.css                # Global styles
├── cypress/
│   └── e2e/                     # End-to-end test files
├── package.json                 # Dependencies and scripts
├── tsconfig.json                # TypeScript configuration
└── cypress.config.ts            # Cypress configuration
```

Keep unit tests next to the file they test (`position.ts`, `position.test.ts`).

## Architecture in React

[Client Architecture](./client-architecture.md) is mandatory reading: it defines the layers and their allowed imports, the complexity ladder and the guardrails. This section only shows how to apply them in React.

### Layers

| Layer | In React |
| --- | --- |
| `domain/` | Plain TypeScript, with no React imports |
| `data/` | axios functions, DTO types and mappers, TanStack Query hooks |
| `use-cases/` | Plain async functions |
| `ui/` | Pages, components and UI-only hooks |

ESLint enforces the allowed imports, see [ESLint Configuration](#eslint-configuration).

### Complexity Ladder Examples

#### Level 1: Pure Domain Function

```typescript
// src/features/positions/domain/position.ts
export type PositionStatus = 'open' | 'hired' | 'closed' | 'draft';

export type Position = {
    id: number;
    title: string;
    status: PositionStatus;
    salaryMin: number | null;
    salaryMax: number | null;
};

export type PositionChanges = Pick<Position, 'title' | 'salaryMin' | 'salaryMax'>;
export type PositionErrors = Partial<Record<keyof PositionChanges, string>>;

export const MAX_TITLE_LENGTH = 100;

export const validatePositionChanges = ({ title, salaryMin, salaryMax }: PositionChanges): PositionErrors => {
    const errors: PositionErrors = {};

    if (title.trim() === '') {
        errors.title = 'Title is required';
    } else if (title.length > MAX_TITLE_LENGTH) {
        errors.title = `Title cannot exceed ${MAX_TITLE_LENGTH} characters`;
    }
    if (salaryMin !== null && salaryMin < 0) {
        errors.salaryMin = 'Minimum salary cannot be negative';
    }
    if (salaryMax !== null && salaryMax < 0) {
        errors.salaryMax = 'Maximum salary cannot be negative';
    } else if (salaryMin !== null && salaryMax !== null && salaryMax < salaryMin) {
        errors.salaryMax = 'Maximum salary cannot be lower than minimum salary';
    }

    return errors;
};
```

#### Level 2: Query/Mutation Hooks

All features share one HTTP client:

```typescript
// src/shared/api/httpClient.ts
import axios from 'axios';

export const httpClient = axios.create({
    baseURL: process.env.REACT_APP_API_URL
});
```

The adapter owns the DTO types, and is the only place that knows the API's status values:

```typescript
// src/features/positions/data/positionApi.ts
import { httpClient } from '../../../shared/api/httpClient';
import { Position, PositionChanges, PositionStatus } from '../domain/position';

type PositionDto = {
    id: number;
    title: string;
    status: string;
    salaryMin?: number | null;
    salaryMax?: number | null;
};

const STATUS_BY_API_VALUE = new Map<string, PositionStatus>([
    ['Open', 'open'],
    ['Contratado', 'hired'],
    ['Cerrado', 'closed'],
    ['Borrador', 'draft'],
    ['Draft', 'draft'] // Database default, see data-model.md
]);

const toPosition = (dto: PositionDto): Position => {
    const status = STATUS_BY_API_VALUE.get(dto.status);
    if (status === undefined) {
        throw new Error(`Unknown position status: ${dto.status}`);
    }

    return {
        id: dto.id,
        title: dto.title,
        status,
        salaryMin: dto.salaryMin ?? null,
        salaryMax: dto.salaryMax ?? null
    };
};

export const fetchPosition = async (id: number): Promise<Position> => {
    const response = await httpClient.get<PositionDto>(`/positions/${id}`);
    return toPosition(response.data);
};

export const updatePosition = async (id: number, changes: PositionChanges): Promise<Position> => {
    const response = await httpClient.put<{ data: PositionDto }>(`/positions/${id}`, changes);
    return toPosition(response.data.data);
};
```

Hooks are what the UI consumes. Keep query keys in the same file as the hooks that use them:

```typescript
// src/features/positions/data/positionQueries.ts
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { PositionChanges } from '../domain/position';
import { fetchPosition, updatePosition } from './positionApi';

const positionKeys = {
    all: ['positions'] as const,
    detail: (id: number) => ['positions', id] as const
};

export const usePosition = (id: number) =>
    useQuery({
        queryKey: positionKeys.detail(id),
        queryFn: () => fetchPosition(id)
    });

export const useUpdatePosition = (id: number) => {
    const queryClient = useQueryClient();

    return useMutation({
        mutationFn: (changes: PositionChanges) => updatePosition(id, changes),
        onSuccess: () => queryClient.invalidateQueries({ queryKey: positionKeys.all })
    });
};
```

The component only renders state and dispatches events:

```tsx
// src/features/positions/ui/PositionTitleForm.tsx
import React, { useState } from 'react';
import { Alert, Button, Form } from 'react-bootstrap';
import { useUpdatePosition } from '../data/positionQueries';
import { Position, validatePositionChanges } from '../domain/position';

type PositionTitleFormProps = {
    position: Position;
};

export const PositionTitleForm: React.FC<PositionTitleFormProps> = ({ position }) => {
    const [title, setTitle] = useState(position.title);
    const { mutate: savePosition, isPending, isError } = useUpdatePosition(position.id);

    const changes = { title, salaryMin: position.salaryMin, salaryMax: position.salaryMax };
    const errors = validatePositionChanges(changes);
    const hasErrors = Object.keys(errors).length > 0;

    const handleSubmit = (event: React.FormEvent) => {
        event.preventDefault();
        savePosition(changes);
    };

    return (
        <Form onSubmit={handleSubmit}>
            {isError && <Alert variant="danger">Unable to save the position. Please try again later.</Alert>}
            <Form.Group className="mb-3" controlId="position-title">
                <Form.Label>Title *</Form.Label>
                <Form.Control
                    value={title}
                    onChange={(event) => setTitle(event.target.value)}
                    isInvalid={errors.title !== undefined}
                />
                <Form.Control.Feedback type="invalid">{errors.title}</Form.Control.Feedback>
            </Form.Group>
            <Button type="submit" disabled={isPending || hasErrors}>
                {isPending ? 'Saving...' : 'Save'}
            </Button>
        </Form>
    );
};
```

#### Level 3: Explicit Use Case

Registering a candidate with a resume qualifies: it uploads a file, creates the candidate with the result, and must tell the user which step failed.

```typescript
// src/features/candidates/use-cases/registerCandidate.ts
import { NewCandidate, UploadedResume } from '../domain/candidate';

type RegisterCandidateDependencies = {
    uploadResume: (file: File) => Promise<UploadedResume>;
    createCandidate: (candidate: NewCandidate, resume: UploadedResume) => Promise<number>;
};

export type RegisterCandidateResult =
    | { status: 'registered'; candidateId: number }
    | { status: 'resume-upload-failed' }
    | { status: 'candidate-creation-failed' };

export const registerCandidate = async (
    candidate: NewCandidate,
    resumeFile: File,
    { uploadResume, createCandidate }: RegisterCandidateDependencies
): Promise<RegisterCandidateResult> => {
    let resume: UploadedResume;
    try {
        resume = await uploadResume(resumeFile);
    } catch {
        return { status: 'resume-upload-failed' };
    }

    try {
        return { status: 'registered', candidateId: await createCandidate(candidate, resume) };
    } catch {
        return { status: 'candidate-creation-failed' };
    }
};
```

A mutation hook in `data/` passes the real API functions as dependencies, so the UI calls it like any other mutation. Tests pass fakes.

## Coding Standards

### Naming Conventions

- **Component Naming**: Use PascalCase for React components (e.g., `CandidateCard`, `PositionDetails`, `RecruiterDashboard`)
- **Variable Naming**: Use camelCase for variables and functions (e.g., `candidateId`, `handleSubmit`, `fetchPositions`)
- **Constants Naming**: Use UPPER_SNAKE_CASE for constants (e.g., `MAX_CANDIDATES_PER_PAGE`, `API_BASE_URL`)
- **Type/Interface Naming**: Use PascalCase for types and interfaces (e.g., `CandidateData`, `PositionProps`)
- **File Naming**: Use PascalCase for component files (e.g., `CandidateCard.tsx`, `PositionDetails.tsx`) and camelCase for all other files (e.g., `position.ts`, `positionApi.ts`, `positionQueries.ts`)
- **CSS Class Naming**: Use kebab-case for CSS classes (e.g., `candidate-card`, `position-details`)
- **Hook Naming**: Use camelCase starting with "use" prefix (e.g., `useCandidate`, `usePositionData`, `useFormValidation`)

**Examples:**

```typescript
// Good: All in English
import React, { useState } from 'react';

type CandidateCardProps = {
    candidate: Candidate;
    index: number;
    onClick: (candidate: Candidate) => void;
};

const CandidateCard: React.FC<CandidateCardProps> = ({ candidate, index, onClick }) => {
    const [isLoading, setIsLoading] = useState(false);
    
    // Handle candidate card click event
    const handleCardClick = () => {
        onClick(candidate);
    };
    
    return (
        <div className="candidate-card" onClick={handleCardClick}>
            {/* Component JSX */}
        </div>
    );
};

// Avoid: Non-English comments or names
const TarjetaCandidato: React.FC<PropsTarjetaCandidato> = ({ candidato, indice, alHacerClic }) => {
    const [estaCargando, setEstaCargando] = useState(false);
    
    // Manejar evento de clic en la tarjeta de candidato
    const manejarClicTarjeta = () => {
        alHacerClic(candidato);
    };
    
    return (
        <div className="tarjeta-candidato" onClick={manejarClicTarjeta}>
            {/* JSX del componente */}
        </div>
    );
};
```

**Error Messages and Console Logs:**

```typescript
// Good: English error messages
catch (error) {
    console.error('Failed to fetch candidates:', error);
    setError('Unable to load candidates. Please try again later.');
}

// Avoid: Non-English messages
catch (error) {
    console.error('Error al obtener candidatos:', error);
    setError('No se pudieron cargar los candidatos. Por favor, inténtelo de nuevo más tarde.');
}
```

**API Function Examples:**

```typescript
// Good: English naming
export const fetchCandidate = async (id: number): Promise<Candidate> => { /* ... */ };

// Avoid: Non-English naming
export const obtenerCandidato = async (id: number): Promise<Candidato> => { /* ... */ };
```

### Component Conventions

#### Functional Components
- **Always use functional components** with hooks instead of class components
- Write **all new components in TypeScript**
- Keep components **thin**: read data through hooks, call domain functions for rules, and dispatch events

#### Component Props
- **Define a TypeScript type** for component props
- Use **destructuring** for props
- Include **default values** where appropriate

```typescript
type CandidateCardProps = {
    candidate: Candidate;
    index: number;
    onClick: (candidate: Candidate) => void;
};

const CandidateCard: React.FC<CandidateCardProps> = ({ candidate, index, onClick }) => {
    // Component implementation
};
```

### State Management

Choose where state lives by what it represents:

| State | Where it lives |
| --- | --- |
| Data owned by the API | Query/mutation hooks in `data/` |
| Form input, open/closed toggles and other UI state | `useState` in the component |
| Filters, tabs and selections that should survive a reload or be shared by link | URL search params |
| Client state shared across distant components | Feature store, only when the options above do not fit |
| Values computable from other state | Not stored; derive them with a domain function |

- **Do not copy** query results into `useState`, except to initialize an editable form.
- **Do not fetch data in `useEffect`**. Reserve it for synchronizing with systems outside React.
- **Extract custom hooks** for reusable stateful logic, and place them by what they do:

| The hook | Where it goes |
| --- | --- |
| Reads or writes API data (e.g., `usePosition`) | `features/<feature>/data/` |
| Only handles screen behavior (e.g., `useDisclosure`, which tracks whether a modal is open) | `features/<feature>/ui/`, next to the component that uses it |
| Only handles screen behavior and several features use it | `shared/ui/` |

If a hook contains a business rule, move the rule to a `domain/` function and call it from the hook.

#### Loading and Error States
- **Always handle loading and error states** for async operations, using the state exposed by the hook
- **Show user-friendly messages**; do not render raw error messages from the API
- **Use React Bootstrap** `Spinner` and `Alert` components for feedback

```tsx
// src/features/positions/ui/PositionPage.tsx
import React from 'react';
import { Alert, Spinner } from 'react-bootstrap';
import { useParams } from 'react-router-dom';
import { usePosition } from '../data/positionQueries';
import { PositionTitleForm } from './PositionTitleForm';

export const PositionPage: React.FC = () => {
    const { id } = useParams();
    const { data: position, isPending, isError } = usePosition(Number(id));

    if (isPending) {
        return <Spinner animation="border" role="status" aria-label="Loading position" />;
    }
    if (isError) {
        return <Alert variant="danger">Unable to load the position. Please try again later.</Alert>;
    }

    return <PositionTitleForm key={position.id} position={position} />;
};
```

## UI/UX Standards

### Bootstrap Integration
- Use **React Bootstrap components** instead of plain Bootstrap
- **Import Bootstrap CSS** in the main App component
- Follow **Bootstrap responsive grid system** (Container, Row, Col)

```javascript
import { Container, Row, Col, Card, Button, Form, Alert } from 'react-bootstrap';
```

### Form Handling
- Use **controlled components** for form inputs
- Implement **real-time validation** where appropriate, calling domain functions instead of writing rules in the component
- **Disable submit buttons** during form submission
- **Clear form state** after successful submission

See `PositionTitleForm` in [Complexity Ladder Examples](#complexity-ladder-examples) for a complete example.

### Navigation Patterns
- Use **React Router** for all navigation
- **Implement breadcrumbs** with back navigation
- Use **programmatic navigation** with useNavigate hook

```javascript
import { useNavigate } from 'react-router-dom';

const navigate = useNavigate();

// Navigation examples
<Button variant="link" onClick={() => navigate('/')}>
    ← Back to Dashboard
</Button>
```

### Accessibility
- Include **aria-label** attributes for interactive elements
- Use **semantic HTML** elements
- Ensure **keyboard navigation** support
- Provide **alternative text** for images

```javascript
<Form.Control 
    type="text" 
    placeholder="Search by title" 
    aria-label="Search positions by title"
/>
```

## Testing Standards

### Testing by Layer

| Layer | Test with | What to cover |
| --- | --- | --- |
| `domain/` | Jest, no mocks | Every rule and edge case |
| `data/` | Jest, mocked `httpClient` | DTO mapping, unexpected API values, request payloads |
| `use-cases/` | Jest, fake dependencies | Step order and each failure path |
| `ui/` | React Testing Library, mocked `data/` hooks | What the user sees and can do in each state |
| Workflows | Cypress | Critical user journeys end to end |

```typescript
// src/features/positions/domain/position.test.ts
import { validatePositionChanges } from './position';

describe('validatePositionChanges', () => {
    it('should accept valid changes', () => {
        expect(validatePositionChanges({ title: 'Backend Engineer', salaryMin: 30000, salaryMax: 45000 })).toEqual({});
    });

    it('should reject a maximum salary lower than the minimum', () => {
        const errors = validatePositionChanges({ title: 'Backend Engineer', salaryMin: 45000, salaryMax: 30000 });

        expect(errors).toEqual({ salaryMax: 'Maximum salary cannot be lower than minimum salary' });
    });
});
```

```typescript
// src/features/positions/data/positionApi.test.ts
import { httpClient } from '../../../shared/api/httpClient';
import { fetchPosition } from './positionApi';

jest.mock('../../../shared/api/httpClient', () => ({ httpClient: { get: jest.fn() } }));

const mockedGet = httpClient.get as jest.Mock;

describe('fetchPosition', () => {
    it('should map the API status to the domain status', async () => {
        mockedGet.mockResolvedValue({ data: { id: 1, title: 'Backend Engineer', status: 'Contratado' } });

        await expect(fetchPosition(1)).resolves.toEqual({
            id: 1,
            title: 'Backend Engineer',
            status: 'hired',
            salaryMin: null,
            salaryMax: null
        });
    });

    it('should reject an unknown status', async () => {
        mockedGet.mockResolvedValue({ data: { id: 1, title: 'Backend Engineer', status: 'Archived' } });

        await expect(fetchPosition(1)).rejects.toThrow('Unknown position status: Archived');
    });
});
```

### End-to-End Testing with Cypress
- **Test user workflows** rather than implementation details
- Use **data-testid** attributes for reliable element selection
- **Organize tests by feature** (candidates.cy.ts, positions.cy.ts)
- **Include API testing** alongside UI testing

```typescript
describe('Positions API - Update', () => {
    beforeEach(() => {
        cy.window().then((win) => {
            win.localStorage.clear();
        });
    });

    it('should update a position successfully', () => {
        const updateData = {
            title: 'Updated Test Position',
            status: 'Open'
        };

        cy.request({
            method: 'PUT',
            url: `${API_URL}/positions/${testPositionId}`,
            body: updateData
        }).then((response) => {
            expect(response.status).to.eq(200);
            expect(response.body.data.title).to.eq(updateData.title);
        });
    });
});
```

### Test Organization
- **Group related tests** with describe blocks
- **Use descriptive test names** that explain the expected behavior
- **Test both success and error scenarios**
- **Include edge cases** and validation testing

## Configuration Standards

### TypeScript Configuration
- Enable **strict mode** for type checking
- Use **path mapping** with "@/*" for cleaner imports
- Include **both Cypress and Node types**
- Configure **ES5 target** for broader compatibility

```json
{
    "compilerOptions": {
        "strict": true,
        "baseUrl": ".",
        "paths": {
            "@/*": ["src/*"]
        },
        "types": ["cypress", "node"]
    }
}
```

### ESLint Configuration
- Extend the **React App** configuration, including its **Jest rules**
- **Enforce the layer boundaries** with the rules below. They need no extra dependency: Create React App already includes `eslint-plugin-import`
- Set this up when creating the frontend, as `frontend/.eslintrc.json`, and remove the `eslintConfig` block from `package.json`
- Name files that contain API functions `*Api.ts`, because the rules identify them by that suffix

```json
{
  "root": true,
  "extends": ["react-app", "react-app/jest"],
  "settings": { "import/resolver": { "node": { "extensions": [".ts", ".tsx", ".js", ".jsx"] } } },
  "rules": {
    "import/no-restricted-paths": ["error", { "zones": [
      { "target": "./src/features/*/domain/**/*", "from": "./src/features/*/{data,use-cases,ui}/**/*", "message": "domain/ may only import domain code" },
      { "target": "./src/features/*/domain/**/*", "from": "./src/{app,shared}/**/*", "message": "domain/ may only import domain code" },
      { "target": "./src/features/*/use-cases/**/*", "from": "./src/features/*/{data,ui}/**/*", "message": "use-cases/ receive their dependencies as arguments" },
      { "target": "./src/features/*/use-cases/**/*", "from": "./src/{app,shared}/**/*", "message": "use-cases/ may only import domain code" },
      { "target": "./src/features/*/data/**/*", "from": "./src/features/*/ui/**/*", "message": "data/ must not import ui/" },
      { "target": "./src/features/*/ui/**/*", "from": "./src/features/*/data/**/*Api.ts", "message": "ui/ must use hooks, not API functions" },
      { "target": "./src/features/*/ui/**/*", "from": "./src/shared/api/**/*", "message": "ui/ must not use the HTTP client" }
    ] }]
  },
  "overrides": [
    { "files": ["src/features/*/domain/**", "src/features/*/use-cases/**"], "rules": { "no-restricted-imports": ["error", { "patterns": ["react", "react-*", "axios", "@tanstack/*"] }] } },
    { "files": ["src/features/*/ui/**"], "rules": { "no-restricted-imports": ["error", { "patterns": ["axios"] }] } }
  ]
}
```

### Environment Configuration
- Use **environment variables** for API URLs
- **Separate configurations** for development and production
- **Configure Cypress** with environment-specific settings

```javascript
// cypress.config.ts
export default defineConfig({
    e2e: {
        baseUrl: 'http://localhost:3000',
        env: {
            API_URL: 'http://localhost:3010'
        }
    }
});
```

## Performance Best Practices

### Component Optimization
- **Lazy load** components when appropriate
- **Memoize expensive calculations** with useMemo
- **Avoid unnecessary re-renders** with useCallback
- **Extract reusable logic** into custom hooks

### Bundle Optimization
- **Tree shaking** enabled through Create React App
- **Code splitting** at route level
- **Optimize images** and static assets
- **Monitor bundle size** with build tools

### API Efficiency
- **Implement proper error handling** for network requests
- **Cache API responses** through the query hooks; set `staleTime` per query when data changes rarely
- **Use loading states** to improve perceived performance
- **Batch API calls** when possible

## Development Workflow

- **Feature Branches**: Develop features in separate branches, adding descriptive suffix "-frontend" to allow working in parallel and avoid conflicts or collisions
- **Descriptive Commits**: Write descriptive commit messages in English
- **Code Review**: Code review before merging
- **Small Branches**: Keep branches small and focused

### Development Scripts
```bash
npm start          # Development server
npm test           # Run unit tests
npm run build      # Production build
npm run cypress:open    # Open Cypress test runner
npm run cypress:run     # Run Cypress tests headlessly
```

### Code Quality
- **ESLint validation** before commits, including the layer boundary rules
- **TypeScript compilation** without errors
- **All tests passing** before deployment
- **Performance monitoring** with Web Vitals

## Migration Strategy

### Migrating to the Feature Structure

Migrate existing code in `src/components/` and `src/services/` one slice at a time, when a task touches it. Do not move unrelated code in the same change. For each slice:

1. **Cover current behavior** with a test if it has none.
2. **Extract the rules** from components into pure functions in `features/<feature>/domain/`, with unit tests.
3. **Move the API calls** from the service file into `features/<feature>/data/`, mapping DTOs to domain types.
4. **Replace fetching in `useEffect`** with query/mutation hooks.
5. **Move the thinned component** to `features/<feature>/ui/` and convert it to TypeScript.
6. **Delete the old service method or component** once nothing imports it.

Do not add new files to `src/components/` or `src/services/`.

### TypeScript Migration
- **All new files in TypeScript**
- **Maintain existing JavaScript** files until their slice is migrated

This document serves as the foundation for maintaining code quality and consistency across the LTI frontend application. All team members should follow these practices to ensure a maintainable and scalable codebase.
