# Build a self-contained native binary of the Dart backend, then ship it in a
# minimal image. Used by Render (see render.yaml at the repo root).
FROM dart:stable AS build
WORKDIR /app
COPY pubspec.* ./
RUN dart pub get
COPY . .
RUN dart pub get --offline && dart compile exe server.dart -o bin/server

FROM scratch
COPY --from=build /runtime/ /
COPY --from=build /app/bin/server /app/bin/server
# Render injects PORT; the server reads it via Env.port.
EXPOSE 3000
CMD ["/app/bin/server"]
