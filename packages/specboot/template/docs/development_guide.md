# Development Guide

This guide provides step-by-step instructions for setting up the development environment and running tests for the LTI ATS system.

## 🚀 Setup Instructions

### Prerequisites

Ensure you have the following installed:
- **Go** (1.27 or higher) and **Make**, for the backend
- **Node.js** (v16 or higher) and **npm** (v8 or higher), for the web frontend
- **Docker** and **Docker Compose**
- **Flutter** (3.50 or higher), with Android Studio and/or Xcode, only for the mobile application
- **Git**

### 1. Clone the Repository

```bash
git clone git@github.com:LIDR-academy/AI4Devs-LTI-extended.git
cd AI4Devs-LTI-extended
```

### 2. Environment Configuration

Create environment files for both backend and frontend:

**Backend Environment** (`backend/.env`):
```env
# Database Configuration
DB_HOST=localhost
DB_PORT=5432
DB_USER=LTIdbUser
DB_PASSWORD=D1ymf8wyQEGthFR1E9xhCq
DB_NAME=LTIdb

# Application Configuration
PORT=3000

# Do not quote this value: Make would keep the quotes
DATABASE_URL=postgresql://LTIdbUser:D1ymf8wyQEGthFR1E9xhCq@localhost:5432/LTIdb?sslmode=disable&pool_max_conns=10
```

**Frontend Environment** (`frontend/.env`):
```env
REACT_APP_API_URL=http://localhost:3000
```

### 3. Database Setup (PostgreSQL with Docker)

Start the PostgreSQL database using Docker Compose:

```bash
# Start PostgreSQL container
docker-compose up -d

# Verify the database is running
docker-compose ps
```

The PostgreSQL database will be available at:
- **Host**: `localhost`
- **Port**: `5432`
- **Database**: `LTIdb`
- **Username**: `LTIdbUser`
- **Password**: `D1ymf8wyQEGthFR1E9xhCq`

### 4. Backend Setup

```bash
# Navigate to backend directory
cd backend

# Install dependencies
go mod download

# Run database migrations
make migrate

# Start the API
make run
```

The backend API will be available at `http://localhost:3000`

### 5. Frontend Setup

```bash
# Navigate to frontend directory (from project root)
cd frontend

# Install dependencies
npm install

# Start the development server
npm start
```

The frontend application will be available at `http://localhost:3001`

### 6. Cypress Testing Suite Setup

```bash
# From the frontend directory
cd frontend

# Install Cypress (if not already installed)
npm install

# Open Cypress Test Runner (Interactive)
npm run cypress:open

# Or run tests headlessly
npm run cypress:run
```

### 7. Mobile Setup

```bash
# Navigate to mobile directory (from project root)
cd mobile

# Check the Flutter installation
flutter doctor

# Install dependencies
flutter pub get

# Run on an Android emulator
flutter run --dart-define=API_URL=http://10.0.2.2:3000

# Run on an iOS simulator
flutter run --dart-define=API_URL=http://localhost:3000
```

## 🧪 Testing

### Backend Testing

```bash
cd backend

# Run all tests (needs Docker, which starts a temporary PostgreSQL)
make test

# Run only the tests that do not need Docker
make test-short

# Run tests with coverage
go test -cover ./...

# Run every check that CI runs: lint, tests, generated code and migrations
make check
```

### Frontend Testing

```bash
cd frontend

# Run unit tests
npm test

# Run E2E tests with Cypress
npm run cypress:run

# Open Cypress Test Runner
npm run cypress:open
```

### Mobile Testing

```bash
cd mobile

# Run static analysis
flutter analyze

# Run unit, widget and layer boundary tests
flutter test

# Run E2E tests (needs a running backend and an emulator, simulator or device)
flutter test integration_test --dart-define=API_URL=http://10.0.2.2:3000
```
