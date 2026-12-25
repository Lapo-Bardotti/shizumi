# Multi-stage build of the portal: one Next.js standalone server, run as a non-root user.
# Migrations are applied at boot (src/instrumentation.ts), before the first request.

FROM node:24-alpine AS deps
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci

FROM node:24-alpine AS build
WORKDIR /app
COPY --from=deps /app/node_modules ./node_modules
COPY . .
ENV NEXT_TELEMETRY_DISABLED=1
# The build never needs real secrets: env() is only read when the server starts.
RUN npm run build

FROM node:24-alpine AS run
WORKDIR /app
ENV NODE_ENV=production NEXT_TELEMETRY_DISABLED=1 PORT=3000 HOSTNAME=0.0.0.0
RUN addgroup -S portal && adduser -S portal -G portal
COPY --from=build --chown=portal:portal /app/.next/standalone ./
COPY --from=build --chown=portal:portal /app/.next/static ./.next/static
# Read from process.cwd() by migrateDatabase().
COPY --from=build --chown=portal:portal /app/drizzle ./drizzle
# A new named volume mounted here takes this owner, so the app can write attachment copies.
RUN mkdir -p /data/attachments && chown portal:portal /data/attachments
USER portal
EXPOSE 3000
HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=3 \
  CMD node -e "fetch('http://127.0.0.1:3000/api/health').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"
CMD ["node", "server.js"]
