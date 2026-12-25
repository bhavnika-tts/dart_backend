# ── Stage 1: Build & AOT-compile Dart Frog server ────────────────────────────
FROM dart:stable AS build

WORKDIR /app

# Install dart_frog CLI
RUN dart pub global activate dart_frog_cli
ENV PATH="$PATH:/root/.pub-cache/bin"

# Cache dependencies first (pubspec.lock is optional / may be gitignored)
COPY pubspec.yaml pubspec.loc[k] ./
RUN dart pub get

# Copy application source
COPY . .

# Generate production server bundle & AOT native binary
RUN dart_frog build
WORKDIR /app/build
RUN dart pub get
RUN dart compile exe bin/server.dart -o bin/server

# ── Stage 2: Minimal production runtime ───────────────────────────────────────
FROM debian:bookworm-slim AS runtime

RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates \
      curl \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd -r appgroup && useradd -r -g appgroup -d /app appuser

WORKDIR /app

# Copy compiled Dart AOT native executable (debian:bookworm-slim provides libc/libm/libdl/libpthread)
COPY --from=build /app/build/bin/server /app/server

# Writable public/uploads directory
RUN mkdir -p /app/public && chown -R appuser:appgroup /app

USER appuser

ENV PORT=8080
ENV NODE_ENV=prod
ENV UPLOADS_ROOT=/app/public

EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD curl -fsS "http://127.0.0.1:${PORT:-8080}/health" || exit 1

ENTRYPOINT ["/app/server"]
