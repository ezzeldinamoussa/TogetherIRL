# Build a self-contained native binary of the Dart backend, then ship it in a
# minimal image. Used by Render (see render.yaml at the repo root).
#
# Build context must be the REPO ROOT, not backend/: the backend imports
# shared code from lib/services/ (geocoding, places, itinerary, etc.).
FROM dart:stable AS build
WORKDIR /app/backend
COPY backend/pubspec.* ./
RUN dart pub get
COPY backend/ ./
COPY lib/services/ /app/lib/services/
RUN mkdir -p bin && dart pub get --offline && dart compile exe server.dart -o bin/server

FROM scratch
COPY --from=build /runtime/ /
COPY --from=build /app/backend/bin/server /app/bin/server
# Render injects PORT; the server reads it via Env.port.
EXPOSE 3000
CMD ["/app/bin/server"]
