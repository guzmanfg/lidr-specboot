---
description: Deployment standards for the LTI backend including the container image, Kubernetes manifests, network exposure, health checks, graceful shutdown, migrations and release order
globs: ["backend/Dockerfile", "backend/.dockerignore", "backend/deploy/**/*"]
alwaysApply: true
---

# Deployment Standards

## Table of Contents

- [Container Image](#container-image)
- [Application Requirements](#application-requirements)
- [Kubernetes](#kubernetes)
  - [Migrations](#migrations)
  - [API](#api)
  - [Network Exposure](#network-exposure)
  - [Choosing the Values](#choosing-the-values)
- [Release Order](#release-order)

---

The backend runs as a container on Kubernetes. These rules cover the image and the manifests; see [Backend Standards](./backend-standards.md) for the code.

## Container Image

- **Multi-stage build**: compile in the Go image, and run on distroless, which has no shell or package manager.
- **One image for every environment.** Only the configuration changes.
- The image contains the **`api` and `migrate` commands**, so the schema and the code always match.
- Run as a **non-root user**.
- **Tag with the version or commit**, never `latest`, and scan the image in CI.

```dockerfile
FROM golang:1.27-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 go build -trimpath -o /out/ ./cmd/api ./cmd/migrate

FROM gcr.io/distroless/static-debian13:nonroot
COPY --from=build /out/ /app/
EXPOSE 3000
ENTRYPOINT ["/app/api"]
```

## Application Requirements

A pod can stop at any time, and several run at once. So the API must:

- **Keep no state** in memory or on disk that another request needs. Uploaded files go to object storage.
- **Stop gracefully**: on `SIGTERM`, stop accepting connections, finish the requests in progress and exit. `cmd/api` in [Composition Root](./backend-standards.md#composition-root) does this.
- **Read its configuration from the environment.**
- **Log to standard output.**
- **Offer two health checks** with different meanings:

| Endpoint | Meaning | If it fails |
| --- | --- | --- |
| `/livez` | The process responds. It must not check the database | Kubernetes restarts the pod |
| `/readyz` | The API can serve requests, so it checks the database | Kubernetes stops sending it traffic |

If liveness checked the database, a database outage would restart every pod without fixing anything.

## Kubernetes

### Migrations

A Job applies the migrations before each release:

```yaml
# deploy/k8s/migrate-job.yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: backend-migrate
spec:
  backoffLimit: 3
  template:
    spec:
      restartPolicy: Never
      automountServiceAccountToken: false
      securityContext:
        runAsNonRoot: true
        seccompProfile:
          type: RuntimeDefault
      containers:
        - name: migrate
          image: registry.example.com/lti/backend:1.0.0
          command: ["/app/migrate"]
          envFrom:
            - secretRef:
                name: backend-database
          resources:
            requests: { cpu: 100m, memory: 64Mi }
            limits: { memory: 128Mi }
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities:
              drop: ["ALL"]
```

A Job cannot be changed once created. Let the deployment tool replace it on each release, for example as a Helm `pre-upgrade` hook or an Argo CD `PreSync` hook.

### API

```yaml
# deploy/k8s/api.yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: backend-api
spec:
  replicas: 2
  selector:
    matchLabels:
      app: backend-api
  strategy:
    rollingUpdate:
      maxUnavailable: 0
      maxSurge: 1
  template:
    metadata:
      labels:
        app: backend-api
    spec:
      automountServiceAccountToken: false
      terminationGracePeriodSeconds: 30 # preStop sleep + shutdownTimeout + margin
      securityContext:
        runAsNonRoot: true
        seccompProfile:
          type: RuntimeDefault
      containers:
        - name: api
          image: registry.example.com/lti/backend:1.0.0
          ports:
            - name: http
              containerPort: 3000
          envFrom:
            - secretRef:
                name: backend-database
          env:
            - name: GOMEMLIMIT
              value: 230MiB # About 90% of the memory limit
          resources:
            requests: { cpu: 100m, memory: 128Mi }
            limits: { memory: 256Mi }
          livenessProbe:
            httpGet: { path: /livez, port: http }
          readinessProbe:
            httpGet: { path: /readyz, port: http }
            periodSeconds: 5
            timeoutSeconds: 3
          lifecycle:
            preStop:
              sleep:
                seconds: 5 # Lets load balancers stop sending traffic first
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities:
              drop: ["ALL"]
---
apiVersion: v1
kind: Service
metadata:
  name: backend-api
spec:
  selector:
    app: backend-api
  ports:
    - name: http
      port: 80
      targetPort: http
---
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: backend-api
spec:
  minAvailable: 1
  selector:
    matchLabels:
      app: backend-api
```

### Network Exposure

By default, every pod in a cluster can call every other pod, so being internal does not protect an API by itself.

- **Internal APIs** have no Ingress, and a `NetworkPolicy` that allows only the expected callers.
- **Public APIs** are reached through an Ingress with TLS, and authenticate users as described in [Authentication and Authorization](./backend-standards.md#authentication-and-authorization). If a BFF or proxy does it, the API itself has no Ingress, and its `NetworkPolicy` allows only that BFF or proxy.
- **mTLS or service tokens** are worth adding when the data is sensitive or several teams share the cluster, because a `NetworkPolicy` does not prove who the caller is.

```yaml
# deploy/k8s/network-policy.yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: backend-api
spec:
  podSelector:
    matchLabels:
      app: backend-api
  policyTypes: ["Ingress"]
  ingress:
    - from:
        - podSelector:
            matchLabels:
              app: example-caller # One entry per service that may call the API
      ports:
        - protocol: TCP
          port: http
```

A `podSelector` only matches pods in the same namespace; add a `namespaceSelector` for callers in another one. The cluster's network plugin must support network policies. Otherwise they are accepted but have no effect, so check that a pod that is not allowed cannot connect.

### Choosing the Values

- **Memory**: always set a limit, and set `GOMEMLIMIT` to about 90% of it, so Go frees memory before Kubernetes kills the pod.
- **CPU**: set a request, and leave the limit out unless the cluster requires it, because it slows down requests during short peaks. Go adjusts to a CPU limit by itself.
- **Replicas**: at least 2. Before increasing them or adding autoscaling, check the [Connection Pool](./database-standards.md#connection-pool) size.
- **Shutdown time**: `terminationGracePeriodSeconds` must be longer than the `preStop` sleep plus the shutdown timeout in the code.
- **Secrets**: create them with the platform's secret manager. Never commit a Secret manifest with real values.

## Release Order

1. CI runs `make check`, then builds and scans the image.
2. The migration Job runs with the new image, while the old version keeps serving. This is why every migration must be [compatible with the running version](./database-standards.md#zero-downtime-changes).
3. If the Job fails, the release stops and the old version stays.
4. The Deployment replaces the pods one by one, waiting for each one to be ready.

To undo a release, deploy the previous image. Do not undo the migrations.
