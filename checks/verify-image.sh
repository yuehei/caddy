#!/usr/bin/env bash
set -euo pipefail

image=${1:?Usage: verify-image.sh IMAGE}
repo_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
check_dir=$(mktemp -d)
container_id=
cleanup() {
  if [ -n "$container_id" ]; then
    docker rm -f "$container_id" >/dev/null
  fi
  for check_file in "$check_dir/Caddyfile" "$check_dir/Caddyfile.redis" "$check_dir/modules.txt"; do
    if [ -f "$check_file" ]; then
      rm -- "$check_file"
    fi
  done
  rmdir "$check_dir"
}
trap cleanup EXIT

expected=$(sed -n 's/^ARG CADDY_VERSION=//p' "$repo_dir/Dockerfile")
version=$(docker run --rm --network none "$image" caddy version)
test "${version%% *}" = "v${expected}"
docker run --rm --network none "$image" caddy list-modules > "$check_dir/modules.txt"
for module in dns.providers.tencentcloud dns.providers.cloudflare http.ip_sources.cloudflare \
  layer4 layer4.handlers.tls layer4.handlers.proxy http.handlers.cache storages.cache.simplefs \
  http.handlers.rate_limit caddy.storage.redis crowdsec http.handlers.crowdsec http.handlers.appsec \
  http.matchers.geoip_country; do
  grep -Fx "$module" "$check_dir/modules.txt"
done

# 验证只允许指定国家的规则。镜像不内置数据库，缺少挂载时必须拒绝加载。
geoip_config=$(docker run --rm -i --network none "$image" caddy adapt --config - --adapter caddyfile <<'EOF'
http://127.0.0.1:8080 {
	@allowed geoip_country {
		db /etc/geoip/client-country.mmdb
		country CN
	}
	handle @allowed {
		respond "OK"
	}
	handle {
		respond 403
	}
}
EOF
)
for setting in '"geoip_country":' '"db":"/etc/geoip/client-country.mmdb"' '"countries":["CN"]' '"status_code":403'; do
  grep -Fo "$setting" <<< "$geoip_config"
done
if result=$(docker run --rm -i --network none "$image" caddy validate --config - <<< "$geoip_config" 2>&1); then
  echo "GeoIP accepted a missing database" >&2
  exit 1
fi
grep -F 'client-country.mmdb' <<< "$result" | grep -F 'no such file or directory'

# 只解析示例配置，无需 LAPI 或真实密钥。
crowdsec_config=$(docker run --rm -i --network none "$image" caddy adapt --config - --adapter caddyfile <<'EOF'
{
	crowdsec {
		api_url http://127.0.0.1:18080
		api_key {env.CROWDSEC_API_KEY}
		ticker_interval 15s
		appsec_url http://127.0.0.1:7422
	}
}
http://127.0.0.1:8080 {
	route {
		crowdsec
		appsec
		respond "OK"
	}
}
EOF
)
for setting in '"handler":"crowdsec"' '"handler":"appsec"' '"api_key":"{env.CROWDSEC_API_KEY}"'; do
  grep -Fo "$setting" <<< "$crowdsec_config"
done

cloudflare_config=$(docker run --rm -i --network none "$image" caddy adapt --config - --adapter caddyfile <<'EOF'
{
	servers {
		trusted_proxies cloudflare {
			interval 1h
			timeout 15s
		}
		trusted_proxies_strict
	}
}
http://127.0.0.1:8080 {
	respond "OK"
}
EOF
)
# Caddy 将时长序列化为纳秒。
for setting in '"source":"cloudflare"' '"interval":3600000000000' '"timeout":15000000000' '"trusted_proxies_strict":1'; do
  grep -Fo "$setting" <<< "$cloudflare_config"
done

cat > "$check_dir/Caddyfile" <<'EOF'
{
  admin off
  auto_https off
  cache {
    allowed_http_verbs GET HEAD
    mode strict
    ttl 1h
    stale 0s
    default_cache_control no-store
    max_cacheable_body_bytes 2097152
    key {
      hide
    }
    simplefs {
      configuration {
        path /tmp/caddy-cache-smoke
        size 100
        directory_size 16777216
      }
    }
    storers simplefs
  }
}
http://127.0.0.1:8080 {
  bind 127.0.0.1
  @cacheable path /cached
  route {
    respond /health "OK"
    rate_limit {
      zone smoke_per_ip {
        match {
          path /limited
        }
        key {remote_host}
        events 2
        window 1m
      }
    }
    cache @cacheable
    header /cached Cache-Control "public, max-age=60"
    respond "OK"
  }
}
EOF

cat > "$check_dir/Caddyfile.redis" <<'EOF'
{
  admin off
  auto_https off
  storage redis {
    address 127.0.0.1:6379
    db 0
    key_prefix caddy
    skip_connection_check true
  }
}
http://127.0.0.1:8081 {
  bind 127.0.0.1
  respond /health "OK"
}
EOF

# 不发布宿主机端口，通过容器内的 loopback 验证真实限流行为。
container_id=$(docker create --network none \
  "$image" caddy run --config /etc/caddy/Caddyfile --adapter caddyfile)
docker cp "$check_dir/Caddyfile" "$container_id:/etc/caddy/Caddyfile"
docker cp "$check_dir/Caddyfile.redis" "$container_id:/tmp/Caddyfile.redis"
docker start "$container_id" >/dev/null
ready=false
for _attempt in {1..30}; do
  if docker exec "$container_id" wget -q -O /dev/null http://127.0.0.1:8080/health; then
    ready=true
    break
  fi
  sleep 1
done
if [ "$ready" != true ]; then
  docker logs "$container_id"
  exit 1
fi
docker exec "$container_id" netstat -lnt | grep -F '127.0.0.1:8080'

docker exec "$container_id" caddy redis --help >/dev/null
docker exec "$container_id" caddy validate --config /tmp/Caddyfile.redis --adapter caddyfile

first_cached=$(docker exec "$container_id" wget -S -O /dev/null http://127.0.0.1:8080/cached 2>&1)
printf '%s\n' "$first_cached" | grep -iE 'Cache-Status:.*stored'
second_cached=$(docker exec "$container_id" wget -S -O /dev/null http://127.0.0.1:8080/cached 2>&1)
printf '%s\n' "$second_cached" | grep -iE 'Cache-Status:.*hit'

for _attempt in 1 2; do
  docker exec "$container_id" wget -q -O /dev/null http://127.0.0.1:8080/limited
done
# BusyBox wget 在 429 时不输出完整响应头，使用原始 HTTP 检查 Retry-After。
response=$(docker exec "$container_id" sh -c \
  'printf "GET /limited HTTP/1.1\r\nHost: 127.0.0.1:8080\r\nConnection: close\r\n\r\n" | nc -w 5 127.0.0.1 8080')
printf '%s\n' "$response" | grep -E 'HTTP/[0-9.]+ 429'
printf '%s\n' "$response" | grep -iE '^[[:space:]]*Retry-After: [0-9]+'
printf 'Version, modules, GeoIP, CrowdSec, Cloudflare, Redis, SimpleFS caching and per-IP rate limiting verified.\n'
