# Pinned at or above 22.23.4: Oct 2026 Node security release (Brotli RCE CVE-2026-111497,
# TLS hostname bypass CVE-2026-106069). Bump the patch as new releases ship.
FROM node:22.23.4-alpine

LABEL maintainer="Veriscope"

WORKDIR /app

# Install build dependencies for native modules
RUN apk add --no-cache python3 make g++

# Copy package files first for better caching
COPY ./veriscope_ta_node/package*.json ./

# Install dependencies
RUN npm install --production

# Copy application code. The .env file stays out of the image; compose mounts it.
COPY --chown=node:node ./veriscope_ta_node/ ./

# Create logs directory with correct permissions
RUN mkdir -p logs && chown -R node:node logs

# Switch to non-root user
USER node

EXPOSE 4000

CMD ["node", "http-api.js"]
