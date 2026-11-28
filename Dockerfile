FROM rust:1-bookworm AS build
WORKDIR /src
COPY . .
RUN cargo build --release --locked --bin my-relay

FROM debian:bookworm-slim
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates \
 && rm -rf /var/lib/apt/lists/*
COPY --from=build /src/target/release/my-relay /usr/local/bin/my-relay
# Certificates, the entitlements cache.
VOLUME /var/lib/my-relay
EXPOSE 80/tcp 443/tcp 7842/udp
ENTRYPOINT ["my-relay"]
CMD ["--config", "/etc/my-relay/relay.toml"]
