FROM rust:1-bookworm AS build
WORKDIR /src
COPY . .
RUN cargo build --release --locked

FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates && rm -rf /var/lib/apt/lists/* \
    && useradd --system --uid 10001 --no-create-home tapri
COPY --from=build /src/target/release/tapri-server /usr/local/bin/tapri-server
COPY static /app/static
ENV STATIC_DIR=/app/static
# Runs as a normal user, so a bug in the server can't act as root in the box.
USER tapri
EXPOSE 8080
CMD ["tapri-server"]
