FROM rust:1-bookworm AS build
WORKDIR /src
COPY . .
RUN cargo build --release

FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates && rm -rf /var/lib/apt/lists/*
COPY --from=build /src/target/release/tapri-server /usr/local/bin/tapri-server
COPY static /app/static
ENV STATIC_DIR=/app/static
EXPOSE 8080
CMD ["tapri-server"]
