# Railway (and any Docker host): builds the Flutter web app from app/ and
# serves it from the Node backend, so the web app is always the latest code.

# 1. Web app
FROM ghcr.io/cirruslabs/flutter:stable AS web
# Railway passes service variables with these names into the build.
ARG SUPABASE_URL=""
ARG SUPABASE_ANON_KEY=""
ARG STASH_APP_KEY=""
WORKDIR /src/app
COPY app/pubspec.yaml app/pubspec.lock ./
RUN flutter pub get
COPY app/ ./
RUN flutter build web --release \
      --dart-define=SUPABASE_URL="$SUPABASE_URL" \
      --dart-define=SUPABASE_ANON_KEY="$SUPABASE_ANON_KEY" \
      --dart-define=STASH_APP_KEY="$STASH_APP_KEY" \
 # CanvasKit loads from Google's CDN, so its local copy is left out.
 && rm -rf build/web/canvaskit

# 2. Server
FROM node:22-alpine
WORKDIR /app
COPY backend/package*.json ./
RUN npm ci --omit=dev
COPY backend/server.js ./
COPY backend/lib ./lib
COPY --from=web /src/app/build/web ./public
ENV NODE_ENV=production TRUST_PROXY=1
# Railway sets PORT; 8787 is the local default.
ENV PORT=8787
EXPOSE 8787
USER node
CMD ["node", "server.js"]
