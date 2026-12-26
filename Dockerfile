# syntax=docker/dockerfile:1
ARG CADDY_VERSION=2.11.9
FROM caddy:${CADDY_VERSION}-builder AS builder
ARG CADDY_VERSION
ARG TENCENTCLOUD_REF=v0.4.3
ARG CLOUDFLARE_REF=v0.2.4
ARG CLOUDFLARE_IP_REF=v0.0.0-20231130002422-f53b62aa13cb
ARG L4_REF=v0.1.3
ARG CACHE_HANDLER_REF=v0.17.0
ARG SIMPLEFS_REF=v0.0.23
ARG RATELIMIT_REF=v0.1.0
ARG REDIS_STORAGE_REF=v1.9.0
ARG CROWDSEC_REF=v0.15.2
ARG GEOIP_REF=v1.2.0
# 缓存插件间接依赖的旧版 lz4 已被上游撤回，固定到修复版本。
ARG LZ4_REF=v4.2.0
# 使用官方 Go 代理；本地构建可通过 build-arg 覆盖。
ARG GOPROXY=https://proxy.golang.org,direct
ENV GOPROXY=${GOPROXY}
RUN --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build \
    xcaddy build "v${CADDY_VERSION#v}" \
      --with github.com/caddy-dns/tencentcloud@${TENCENTCLOUD_REF} \
      --with github.com/caddy-dns/cloudflare@${CLOUDFLARE_REF} \
      --with github.com/WeidiDeng/caddy-cloudflare-ip@${CLOUDFLARE_IP_REF} \
      --with github.com/mholt/caddy-l4@${L4_REF} \
      --with github.com/caddyserver/cache-handler@${CACHE_HANDLER_REF} \
      --with github.com/darkweak/storages/simplefs/caddy@${SIMPLEFS_REF} \
      --with github.com/mholt/caddy-ratelimit@${RATELIMIT_REF} \
      --with github.com/pberkel/caddy-storage-redis@${REDIS_STORAGE_REF} \
      --with github.com/hslatman/caddy-crowdsec-bouncer/http@${CROWDSEC_REF} \
      --with github.com/hslatman/caddy-crowdsec-bouncer/appsec@${CROWDSEC_REF} \
      --with github.com/davidscarth/caddy-geoip@${GEOIP_REF} \
      --replace github.com/pierrec/lz4/v4=github.com/pierrec/lz4/v4@${LZ4_REF}

FROM caddy:${CADDY_VERSION}
ARG CADDY_VERSION
LABEL org.opencontainers.image.source="https://github.com/yuehei/caddy" \
      org.opencontainers.image.description="Caddy with Tencent Cloud DNS, Cloudflare DNS, Cloudflare trusted proxy IPs, Layer 4, cache-handler, simplefs, rate limiting, CrowdSec HTTP and AppSec, GeoIP, and Redis storage modules" \
      org.opencontainers.image.version="${CADDY_VERSION}"
COPY --from=builder /usr/bin/caddy /usr/bin/caddy
