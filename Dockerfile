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
 && find apps/web/.next -name '*.nft.json' -delete \
 && rm -f apps/web/.next/trace

# Fresh install of production dependencies only. The runtime never sees
# toolchain/dev packages, without relying on npm prune behaviour.
FROM base AS prod-deps
RUN apt-get update \
 && apt-get install -y --no-install-recommends python3 make g++ \
 && rm -rf /var/lib/apt/lists/*
COPY package.json package-lock.json ./
COPY apps/web/package.json ./apps/web/package.json
COPY packages/agent-bridge/package.json ./packages/agent-bridge/package.json
COPY packages/shared/package.json ./packages/shared/package.json
COPY packages/voice-client/package.json ./packages/voice-client/package.json
RUN OPENUI_TELEMETRY_DISABLED=1 npm ci --omit=dev \
 && find node_modules -maxdepth 2 -type d -iname '*musl*' -exec rm -rf {} +

# Deep slim: assemble only the runtime surface instead of copying /app.
# server.mjs calls next({ dir: <apps/web> }), so the Next app dir needs
# next.config.ts + .next + public; instrumentation reads the drizzle
# migrations via MIGRATIONS_FOLDER; workspace symlinks in node_modules point
# at packages/*, whose TypeScript sources stay importable at runtime.
FROM base AS runner
RUN groupadd --system --gid 1001 nodejs \
 && useradd --system --create-home --home-dir /home/nextjs --uid 1001 --gid nodejs nextjs

COPY --from=prod-deps --chown=nextjs:nodejs /app/package.json /app/package.json
COPY --from=prod-deps --chown=nextjs:nodejs /app/package-lock.json /app/package-lock.json
COPY --from=prod-deps --chown=nextjs:nodejs /app/node_modules /app/node_modules
COPY --from=builder --chown=nextjs:nodejs /app/packages /app/packages
COPY --from=builder --chown=nextjs:nodejs /app/apps/web/package.json /app/apps/web/package.json
COPY --from=builder --chown=nextjs:nodejs /app/apps/web/next.config.ts /app/apps/web/next.config.ts
COPY --from=builder --chown=nextjs:nodejs /app/apps/web/server.mjs /app/apps/web/server.mjs
COPY --from=builder --chown=nextjs:nodejs /app/apps/web/.next /app/apps/web/.next
COPY --from=builder --chown=nextjs:nodejs /app/apps/web/public /app/apps/web/public
COPY --from=builder --chown=nextjs:nodejs /app/apps/web/drizzle /app/apps/web/drizzle
COPY --from=builder --chown=nextjs:nodejs /app/apps/web/drizzle.config.ts /app/apps/web/drizzle.config.ts

RUN test -f /app/apps/web/public/voice/mic-capture.js \
 && test -f /app/apps/web/public/voice/audio-playback.js \
 && mkdir -p /app/data /app/npm-cache /certs \
 && chown -R nextjs:nodejs /app/data /app/npm-cache

USER nextjs
ENV HOSTNAME=0.0.0.0 HTTPS_PORT=8443 DATABASE_URL=/app/data/chat.db MIGRATIONS_FOLDER=/app/apps/web/drizzle NPM_CONFIG_CACHE=/app/npm-cache TLS_CERT=/certs/fullchain.pem TLS_KEY=/certs/privkey.pem
EXPOSE 8443
CMD ["node", "apps/web/server.mjs"]
