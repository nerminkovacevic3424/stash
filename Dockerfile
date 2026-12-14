# Railway (and any Docker host): builds the Flutter web app from app/ and
# serves it from the Node backend, so the web app is always the latest code.

# 1. Web app
# Flutter comes straight from its stable branch, the same one the APK workflow
# uses; prebuilt Flutter images lag behind it and fail the app's SDK constraint.
FROM debian:bookworm-slim AS web
RUN apt-get update \
 && apt-get install -y --no-install-recommends git curl unzip xz-utils ca-certificates \
 && rm -rf /var/lib/apt/lists/*
RUN git clone --depth 1 --branch stable https://github.com/flutter/flutter.git /opt/flutter
ENV PATH="/opt/flutter/bin:$PATH"
RUN flutter config --no-analytics --enable-web && flutter precache --web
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
