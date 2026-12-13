---
description: Flutter development standards, best practices, and conventions for the LTI mobile application including architecture, Riverpod state management, widget patterns, navigation, and testing practices
globs: ["mobile/**/*.dart", "mobile/pubspec.yaml", "mobile/analysis_options.yaml"]
alwaysApply: true
---

# Flutter Project Configuration and Best Practices

## Table of Contents

- [Overview](#overview)
- [Technology Stack](#technology-stack)
- [Project Structure](#project-structure)
- [Architecture in Flutter](#architecture-in-flutter)
  - [Layers](#layers)
  - [Complexity Ladder Examples](#complexity-ladder-examples)
- [Coding Standards](#coding-standards)
  - [Naming Conventions](#naming-conventions)
  - [Widget Conventions](#widget-conventions)
  - [State Management](#state-management)
- [UI/UX Standards](#uiux-standards)
- [Testing Standards](#testing-standards)
  - [Testing by Layer](#testing-by-layer)
  - [Integration Testing](#integration-testing)
- [Configuration Standards](#configuration-standards)
  - [Static Analysis](#static-analysis)
  - [Layer Boundary Test](#layer-boundary-test)
  - [Environment Configuration](#environment-configuration)
- [Performance Best Practices](#performance-best-practices)
- [Development Workflow](#development-workflow)

---

## Overview

This document outlines the practices used in the LTI mobile application, which targets Android and iOS from the `mobile/` folder. The web application has its own [Frontend Standards](./frontend-standards.md).

## Technology Stack

- **Flutter 3.50 / Dart 3.14**: Application framework and language
- **material_ui**: Material widgets. Import `package:material_ui/material_ui.dart`, not `package:flutter/material.dart`: Material was moved to its own package
- **flutter_riverpod 3**: State management and dependency wiring, without code generation
- **dio 5**: HTTP client
- **go_router**: Navigation and deep links
- **flutter_test**, **mocktail**, **integration_test**: Unit, widget and end-to-end testing
- **flutter_lints**: Lint rules

## Project Structure

The layers are defined in [Client Architecture](./client-architecture.md):

```
mobile/
├── android/                     # Android host project
├── ios/                         # iOS host project
├── lib/
│   ├── app/                     # Composition root: app widget, router, theme
│   ├── features/
│   │   └── positions/
│   │       ├── domain/          # Pure rules, types, value objects
│   │       ├── data/            # API adapter, DTO mapping, providers
│   │       ├── use_cases/       # Only for multi-step workflows (see the ladder)
│   │       └── ui/              # Pages and widgets of the feature
│   ├── shared/
│   │   ├── api/                 # Configured HTTP client
│   │   └── ui/                  # Widgets used by several features
│   └── main.dart                # Application entry point
├── test/                        # Unit and widget tests, mirroring lib/
├── integration_test/            # End-to-end tests
├── analysis_options.yaml        # Static analysis configuration
└── pubspec.yaml                 # Dependencies
```

## Architecture in Flutter

[Client Architecture](./client-architecture.md) is mandatory reading: it defines the layers and their allowed imports, the complexity ladder and the guardrails. This section only shows how to apply them in Flutter. The folder is named `use_cases/` because Dart requires snake_case.

### Layers

| Layer | In Flutter |
| --- | --- |
| `domain/` | Plain Dart, with no Flutter or Riverpod imports |
| `data/` | API classes using dio, JSON mapping, Riverpod providers and notifiers |
| `use_cases/` | Plain async functions |
| `ui/` | Pages, widgets and the state used only by them |

A test enforces the allowed imports, see [Layer Boundary Test](#layer-boundary-test).

### Complexity Ladder Examples

#### Level 1: Pure Domain Function

```dart
// lib/features/positions/domain/position.dart
enum PositionStatus { open, hired, closed, draft }

enum PositionField { title, salaryMin, salaryMax }

final class Position {
  const Position({
    required this.id,
    required this.title,
    required this.status,
    this.salaryMin,
    this.salaryMax,
  });

  final int id;
  final String title;
  final PositionStatus status;
  final double? salaryMin;
  final double? salaryMax;
}

typedef PositionChanges = ({String title, double? salaryMin, double? salaryMax});

const maxTitleLength = 100;

Map<PositionField, String> validatePositionChanges(PositionChanges changes) {
  final (:title, :salaryMin, :salaryMax) = changes;
  final errors = <PositionField, String>{};

  if (title.trim().isEmpty) {
    errors[PositionField.title] = 'Title is required';
  } else if (title.length > maxTitleLength) {
    errors[PositionField.title] = 'Title cannot exceed $maxTitleLength characters';
  }
  if (salaryMin != null && salaryMin < 0) {
    errors[PositionField.salaryMin] = 'Minimum salary cannot be negative';
  }
  if (salaryMax != null && salaryMax < 0) {
    errors[PositionField.salaryMax] = 'Maximum salary cannot be negative';
  } else if (salaryMin != null && salaryMax != null && salaryMax < salaryMin) {
    errors[PositionField.salaryMax] = 'Maximum salary cannot be lower than minimum salary';
  }

  return errors;
}
```

#### Level 2: Providers and Notifiers

All features share one HTTP client:

```dart
// lib/shared/api/http_client.dart
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

final httpClientProvider = Provider<Dio>(
  (ref) => Dio(BaseOptions(baseUrl: const String.fromEnvironment('API_URL'))),
);
```

The API class maps JSON to domain types, and is the only place that knows the API's status values. It is a concrete class: tests replace it through its provider, so it does not need an interface.

```dart
// lib/features/positions/data/position_api.dart
import 'package:dio/dio.dart';
import 'package:lti_mobile/features/positions/domain/position.dart';

const _statusByApiValue = {
  'Open': PositionStatus.open,
  'Contratado': PositionStatus.hired,
  'Cerrado': PositionStatus.closed,
  'Borrador': PositionStatus.draft,
  'Draft': PositionStatus.draft, // Database default, see data-model.md
};

class PositionApi {
  const PositionApi(this._httpClient);

  final Dio _httpClient;

  Future<Position> fetchPosition(int id) async {
    final response = await _httpClient.get<Map<String, dynamic>>('/positions/$id');
    return _toPosition(response.data!);
  }

  Future<Position> updatePosition(int id, PositionChanges changes) async {
    final response = await _httpClient.put<Map<String, dynamic>>(
      '/positions/$id',
      data: {
        'title': changes.title,
        'salaryMin': changes.salaryMin,
        'salaryMax': changes.salaryMax,
      },
    );
    return _toPosition(response.data!['data'] as Map<String, dynamic>);
  }
}

Position _toPosition(Map<String, dynamic> json) {
  final status = _statusByApiValue[json['status']];
  if (status == null) {
    throw FormatException('Unknown position status: ${json['status']}');
  }

  return Position(
    id: json['id'] as int,
    title: json['title'] as String,
    status: status,
    salaryMin: (json['salaryMin'] as num?)?.toDouble(),
    salaryMax: (json['salaryMax'] as num?)?.toDouble(),
  );
}
```

Providers are what the UI consumes:

```dart
// lib/features/positions/data/position_providers.dart
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lti_mobile/features/positions/data/position_api.dart';
import 'package:lti_mobile/features/positions/domain/position.dart';
import 'package:lti_mobile/shared/api/http_client.dart';

final positionApiProvider = Provider<PositionApi>(
  (ref) => PositionApi(ref.watch(httpClientProvider)),
);

final positionProvider = AsyncNotifierProvider.autoDispose.family<PositionNotifier, Position, int>(
  PositionNotifier.new,
);

class PositionNotifier extends AsyncNotifier<Position> {
  PositionNotifier(this.positionId);

  final int positionId;

  @override
  Future<Position> build() {
    return ref.watch(positionApiProvider).fetchPosition(positionId);
  }

  Future<void> save(PositionChanges changes) async {
    final updatedPosition = await ref.read(positionApiProvider).updatePosition(positionId, changes);
    if (ref.mounted) {
      state = AsyncData(updatedPosition);
    }
  }
}
```

The widget only renders state and dispatches events:

```dart
// lib/features/positions/ui/position_title_form.dart
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lti_mobile/features/positions/data/position_providers.dart';
import 'package:lti_mobile/features/positions/domain/position.dart';
import 'package:material_ui/material_ui.dart';

class PositionTitleForm extends ConsumerStatefulWidget {
  const PositionTitleForm({required this.position, super.key});

  final Position position;

  @override
  ConsumerState<PositionTitleForm> createState() => _PositionTitleFormState();
}

class _PositionTitleFormState extends ConsumerState<PositionTitleForm> {
  late final _titleController = TextEditingController(text: widget.position.title);
  bool _isSaving = false;
  bool _hasSaveFailed = false;

  @override
  void dispose() {
    _titleController.dispose();
    super.dispose();
  }

  Future<void> _save(PositionChanges changes) async {
    setState(() {
      _isSaving = true;
      _hasSaveFailed = false;
    });

    var hasFailed = false;
    try {
      await ref.read(positionProvider(widget.position.id).notifier).save(changes);
    } on Exception {
      hasFailed = true;
    }

    if (!mounted) return;
    setState(() {
      _isSaving = false;
      _hasSaveFailed = hasFailed;
    });
  }

  @override
  Widget build(BuildContext context) {
    final changes = (
      title: _titleController.text,
      salaryMin: widget.position.salaryMin,
      salaryMax: widget.position.salaryMax,
    );
    final errors = validatePositionChanges(changes);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_hasSaveFailed) const Text('Unable to save the position. Please try again later.'),
        TextField(
          controller: _titleController,
          decoration: InputDecoration(labelText: 'Title *', errorText: errors[PositionField.title]),
          onChanged: (_) => setState(() {}),
        ),
        FilledButton(
          onPressed: _isSaving || errors.isNotEmpty ? null : () => _save(changes),
          child: Text(_isSaving ? 'Saving...' : 'Save'),
        ),
      ],
    );
  }
}
```

#### Level 3: Explicit Use Case

Registering a candidate with a resume qualifies: it uploads a file, creates the candidate with the result, and must tell the user which step failed.

```dart
// lib/features/candidates/use_cases/register_candidate.dart
import 'package:lti_mobile/features/candidates/domain/candidate.dart';

sealed class RegisterCandidateResult {
  const RegisterCandidateResult();
}

final class CandidateRegistered extends RegisterCandidateResult {
  const CandidateRegistered(this.candidateId);

  final int candidateId;
}

final class ResumeUploadFailed extends RegisterCandidateResult {
  const ResumeUploadFailed();
}

final class CandidateCreationFailed extends RegisterCandidateResult {
  const CandidateCreationFailed();
}

Future<RegisterCandidateResult> registerCandidate({
  required NewCandidate candidate,
  required String resumePath,
  required Future<UploadedResume> Function(String resumePath) uploadResume,
  required Future<int> Function(NewCandidate candidate, UploadedResume resume) createCandidate,
}) async {
  final UploadedResume resume;
  try {
    resume = await uploadResume(resumePath);
  } on Exception {
    return const ResumeUploadFailed();
  }

  try {
    return CandidateRegistered(await createCandidate(candidate, resume));
  } on Exception {
    return const CandidateCreationFailed();
  }
}
```

A notifier in `data/` passes the real API methods as dependencies. Tests pass fakes.

## Coding Standards

### Naming Conventions

- **Files and folders**: snake_case (e.g., `position_api.dart`, `position_title_form.dart`)
- **Classes, enums and typedefs**: PascalCase (e.g., `PositionApi`, `PositionStatus`)
- **Variables, functions and constants**: camelCase (e.g., `fetchPosition`, `maxTitleLength`)
- **Providers**: camelCase ending in `Provider` (e.g., `positionProvider`)
- **API files**: files that call the API end in `_api.dart`, because the layer boundary test identifies them by that suffix
- **Pages**: widgets that a route points to end in `Page` (e.g., `PositionPage`)
- **English only**: all names, comments, error messages and log messages

### Widget Conventions

- Keep widgets **thin**: read data through providers, call domain functions for rules, and dispatch events
- Extract **widget classes** instead of helper methods that return widgets
- Use **`const` constructors** wherever possible
- Use `StatelessWidget` by default, `ConsumerWidget` to read providers, and a stateful widget only for UI state or controllers
- **Dispose** controllers, focus nodes and subscriptions
- After an `await`, check `mounted` before using `context` or `setState`, and `ref.mounted` before using `ref` or `state` in a notifier

### State Management

Choose where state lives by what it represents:

| State | Where it lives |
| --- | --- |
| Data owned by the API | Riverpod providers and notifiers in `data/` |
| Form input, animations, saving flags and other state of one widget | `State` of that widget, in `ui/` |
| Filters, tabs and selections that should be reachable by deep link | Route parameters |
| Client state shared across distant widgets | Notifier, only when the options above do not fit |
| Values computable from other state | Not stored; derive them with a domain function |

- **Keep rules out of notifiers**: a notifier loads data, calls domain functions or use cases, and publishes the result.
- **Use `ref.watch`** in `build` methods and **`ref.read`** in callbacks.
- **Use `autoDispose`** for data tied to a screen.
- **Do not use legacy providers** (`StateProvider`, `StateNotifierProvider`, `ChangeNotifierProvider`) or experimental APIs such as mutations.
- **Know the automatic retry**: by default Riverpod retries a provider whose `build` throws an `Exception`. It does not retry methods such as `save`.

#### Loading and Error States

Handle loading and error states explicitly, with user-friendly messages. Do not render raw exceptions.

```dart
// lib/features/positions/ui/position_page.dart
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lti_mobile/features/positions/data/position_providers.dart';
import 'package:lti_mobile/features/positions/ui/position_title_form.dart';
import 'package:material_ui/material_ui.dart';

class PositionPage extends ConsumerWidget {
  const PositionPage({required this.positionId, super.key});

  final int positionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final position = ref.watch(positionProvider(positionId));

    return Scaffold(
      appBar: AppBar(title: const Text('Position')),
      body: switch (position) {
        AsyncValue(:final value?) => PositionTitleForm(key: ValueKey(value.id), position: value),
        AsyncValue(hasError: true) => const Center(
          child: Text('Unable to load the position. Please try again later.'),
        ),
        _ => const Center(child: CircularProgressIndicator(semanticsLabel: 'Loading position')),
      },
    );
  }
}
```

## UI/UX Standards

- **Theme**: define colors, text styles and shapes in `lib/app/`, and read them with `Theme.of(context)`. Do not hardcode them in widgets
- **Forms**: show validation messages from domain functions, and disable the submit button while saving or while there are errors
- **Navigation**: declare all routes in one `GoRouter` in `lib/app/`, and parse route parameters there before passing them to the page
- **Screen sizes**: support small phones, tablets and landscape; use `SafeArea` and avoid fixed heights around text
- **Accessibility**: provide semantic labels for icons and images, keep touch targets at least 48x48, and check screens with large text sizes
- **Connectivity**: expect slow or missing connections, and always offer a way to retry

## Testing Standards

### Testing by Layer

| Layer | Test with | What to cover |
| --- | --- | --- |
| `domain/` | `flutter_test`, no mocks | Every rule and edge case |
| `data/` | `flutter_test`, mocked `Dio` | JSON mapping, unexpected API values, request payloads |
| `use_cases/` | `flutter_test`, fake dependencies | Step order and each failure path |
| `ui/` | Widget tests, API provider overridden with a fake | What the user sees and can do in each state |
| Workflows | `integration_test` | Critical user journeys end to end |

```dart
// test/features/positions/domain/position_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:lti_mobile/features/positions/domain/position.dart';

void main() {
  group('validatePositionChanges', () {
    test('should accept valid changes', () {
      final errors = validatePositionChanges((
        title: 'Backend Engineer',
        salaryMin: 30000,
        salaryMax: 45000,
      ));

      expect(errors, isEmpty);
    });

    test('should reject a maximum salary lower than the minimum', () {
      final errors = validatePositionChanges((
        title: 'Backend Engineer',
        salaryMin: 45000,
        salaryMax: 30000,
      ));

      expect(errors, {
        PositionField.salaryMax: 'Maximum salary cannot be lower than minimum salary',
      });
    });
  });
}
```

```dart
// test/features/positions/data/position_api_test.dart
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lti_mobile/features/positions/data/position_api.dart';
import 'package:lti_mobile/features/positions/domain/position.dart';
import 'package:mocktail/mocktail.dart';

class MockDio extends Mock implements Dio {}

void main() {
  late MockDio httpClient;

  void respondWithStatus(String status) {
    when(() => httpClient.get<Map<String, dynamic>>('/positions/1')).thenAnswer(
      (_) async => Response<Map<String, dynamic>>(
        requestOptions: RequestOptions(),
        data: {'id': 1, 'title': 'Backend Engineer', 'status': status},
      ),
    );
  }

  setUp(() => httpClient = MockDio());

  test('should map the API status to the domain status', () async {
    respondWithStatus('Contratado');

    final position = await PositionApi(httpClient).fetchPosition(1);

    expect(position.status, PositionStatus.hired);
  });

  test('should reject an unknown status', () async {
    respondWithStatus('Archived');

    await expectLater(PositionApi(httpClient).fetchPosition(1), throwsFormatException);
  });
}
```

```dart
// test/features/positions/ui/position_page_test.dart
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lti_mobile/features/positions/data/position_api.dart';
import 'package:lti_mobile/features/positions/data/position_providers.dart';
import 'package:lti_mobile/features/positions/domain/position.dart';
import 'package:lti_mobile/features/positions/ui/position_page.dart';
import 'package:material_ui/material_ui.dart';

class FakePositionApi extends Fake implements PositionApi {
  @override
  Future<Position> fetchPosition(int id) async =>
      Position(id: id, title: 'Backend Engineer', status: PositionStatus.open);
}

void main() {
  testWidgets('should show an error when the title is empty', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [positionApiProvider.overrideWithValue(FakePositionApi())],
        child: const MaterialApp(home: PositionPage(positionId: 1)),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '');
    await tester.pump();

    expect(find.text('Title is required'), findsOneWidget);
  });
}
```

### Integration Testing

- Use `integration_test` on an emulator, simulator or device for critical user journeys, not for every state
- Run against a backend with known data, and restore the data afterwards
- Find widgets by visible text or semantics label; use a `Key` only when neither is stable

## Configuration Standards

### Static Analysis

```yaml
# mobile/analysis_options.yaml
include: package:flutter_lints/flutter.yaml

analyzer:
  exclude:
    - build/**
    - android/**
    - ios/**
  language:
    strict-casts: true
    strict-inference: true
    strict-raw-types: true

formatter:
  page_width: 100

linter:
  rules:
    - always_use_package_imports
```

The layer boundary test relies on `always_use_package_imports`.

### Layer Boundary Test

Add this test when creating the app. It runs with `flutter test` and needs no extra dependency. `domain/` and `use_cases/` use an allow list, so add a pure Dart package there explicitly when one is needed.

```dart
// test/architecture_test.dart
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _package = 'package:lti_mobile';
const _anyFeature = '$_package/features/[^/]+';

final _pureDart = RegExp('^dart:(?!io|ui)');
final _domain = RegExp('^$_anyFeature/domain/');
final _useCases = RegExp('^$_anyFeature/use_cases/');
final _apiFiles = RegExp('^$_anyFeature/data/.*_api\\.dart\$');
final _ui = RegExp('^$_anyFeature/ui/');
final _sharedApi = RegExp('^$_package/shared/api/');
final _httpPackage = RegExp('^package:dio/');
final _packageImport = RegExp('^(dart|package):');

final _importStatement = RegExp('^(?:import|export)\\s+[\'"]([^\'"]+)[\'"]', multiLine: true);

bool _isAllowed(String layer, String uri) {
  bool matchesAny(List<RegExp> patterns) => patterns.any((pattern) => pattern.hasMatch(uri));

  // Relative imports would bypass the rules below.
  if (!_packageImport.hasMatch(uri)) return false;

  return switch (layer) {
    'domain' => matchesAny([_pureDart, _domain]),
    'use_cases' => matchesAny([_pureDart, _domain, _useCases]),
    'data' => !matchesAny([_ui]),
    'ui' => !matchesAny([_httpPackage, _sharedApi, _apiFiles]),
    _ => true,
  };
}

void main() {
  test('should respect the layer boundaries', () {
    final violations = <String>[];
    final dartFiles = Directory('lib/features')
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.endsWith('.dart'));

    for (final file in dartFiles) {
      // lib/features/<feature>/<layer>/...
      final layer = file.uri.pathSegments[3];
      for (final match in _importStatement.allMatches(file.readAsStringSync())) {
        final uri = match.group(1)!;
        if (!_isAllowed(layer, uri)) {
          violations.add('${file.path} must not import $uri');
        }
      }
    }

    expect(violations, isEmpty);
  });
}
```

### Environment Configuration

- Pass configuration with `--dart-define`, and read it with `String.fromEnvironment`
- **Never put secrets in the app**: anything compiled into it can be extracted
- Store tokens in the platform's secure storage, not in shared preferences
- The Android emulator reaches the host machine at `10.0.2.2`; the iOS simulator uses `localhost`

```bash
flutter run --dart-define=API_URL=http://10.0.2.2:3000   # Android emulator
flutter run --dart-define=API_URL=http://localhost:3000  # iOS simulator
```

## Performance Best Practices

- Use **`ListView.builder`** for lists that can grow
- Watch only what a widget needs, with **`select`** for part of an object
- Keep **`build` methods** free of I/O and expensive work
- Cache and resize **network images**
- Measure with **DevTools in profile mode** before optimizing

## Development Workflow

- **Feature Branches**: Develop features in separate branches, adding descriptive suffix "-mobile" to allow working in parallel and avoid conflicts or collisions
- **Descriptive Commits**: Write descriptive commit messages in English
- **Small Branches**: Keep branches small and focused

```bash
flutter pub get                 # Install dependencies
flutter run                     # Run on an emulator, simulator or device
dart format .                   # Format code
flutter analyze                 # Static analysis
flutter test                    # Unit, widget and layer boundary tests
flutter test integration_test   # End-to-end tests, needs a device
```

Before committing, code must be formatted, and `flutter analyze` and `flutter test` must pass.
