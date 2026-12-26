# syntax=docker/dockerfile:1.7

FROM node:22-bookworm-slim AS base
WORKDIR /app
ENV NODE_ENV=production
RUN corepack enable \
 && corepack prepare npm@10.9.8 --activate

FROM base AS deps
RUN apt-get update \
 && apt-get install -y --no-install-recommends python3 make g++ \
 && rm -rf /var/lib/apt/lists/*
COPY package.json package-lock.json ./
COPY apps/web/package.json ./apps/web/package.json
COPY packages/agent-bridge/package.json ./packages/agent-bridge/package.json
COPY packages/shared/package.json ./packages/shared/package.json
COPY packages/voice-client/package.json ./packages/voice-client/package.json
# @openuidev/lang-core reports every install to its vendor from a postinstall
# script unless this is set.
RUN OPENUI_TELEMETRY_DISABLED=1 npm ci --include=dev

FROM deps AS builder
COPY . .
RUN DATABASE_URL=:memory: \
    BETTER_AUTH_SECRET=container-build-secret-123456789012345 \
    BETTER_AUTH_URL=http://localhost:4717 \
    NEXT_TELEMETRY_DISABLED=1 \
    npm run build -w apps/web \
 && rm -rf apps/web/.next/cache .next/cache \
 && npm prune --omit=dev

FROM base AS runner
RUN groupadd --system --gid 1001 nodejs \
 && useradd --system --create-home --home-dir /home/nextjs --uid 1001 --gid nodejs nextjs

# Custom server and standalone output cannot be used together, so copy the whole
# build (deps + .next + sources + custom server) instead of the standalone tree.
COPY --from=builder --chown=nextjs:nodejs /app /app

RUN test -f /app/apps/web/public/voice/mic-capture.js \
 && test -f /app/apps/web/public/voice/audio-playback.js \
 && mkdir -p /app/data /app/npm-cache /certs \
 && chown -R nextjs:nodejs /app/data /app/npm-cache

USER nextjs
ENV HOSTNAME=0.0.0.0 HTTPS_PORT=8443 DATABASE_URL=/app/data/chat.db MIGRATIONS_FOLDER=/app/apps/web/drizzle NPM_CONFIG_CACHE=/app/npm-cache TLS_CERT=/certs/fullchain.pem TLS_KEY=/certs/privkey.pem
EXPOSE 8443

CMD ["node", "apps/web/server.mjs"]
