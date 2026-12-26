# Caddy 插件

Caddy 基线为 **2.11.9**。以下插件均固定版本，未发布版本标签的插件固定到具体提交。

| 插件 | 模块 | 固定版本 |
| --- | --- | --- |
| [Tencent Cloud DNS](https://github.com/caddy-dns/tencentcloud) | `dns.providers.tencentcloud` | `v0.4.3` |
| [Cloudflare DNS](https://github.com/caddy-dns/cloudflare) | `dns.providers.cloudflare` | `v0.2.4` |
| [Cloudflare 可信代理 IP](https://github.com/WeidiDeng/caddy-cloudflare-ip) | `http.ip_sources.cloudflare` | `v0.0.0-20231130002422-f53b62aa13cb` |
| [Caddy Layer 4](https://github.com/mholt/caddy-l4) | `layer4`、`layer4.handlers.tls`、`layer4.handlers.proxy` 等 | `v0.1.3` |
| [Cache Handler](https://github.com/caddyserver/cache-handler) | `http.handlers.cache` 等 | `v0.17.0` |
| [SimpleFS Cache Storage](https://github.com/darkweak/storages) | `storages.cache.simplefs` | `v0.0.23` |
| [Caddy Rate Limit](https://github.com/mholt/caddy-ratelimit) | `http.handlers.rate_limit` | `v0.1.0` |
| [CrowdSec Bouncer](https://github.com/hslatman/caddy-crowdsec-bouncer) | `crowdsec`、`http.handlers.crowdsec`、`http.handlers.appsec` | `v0.15.2` |
| [GeoIP](https://github.com/davidscarth/caddy-geoip) | `http.matchers.geoip_country`、`http.matchers.geoip_subdivision`、`http.matchers.geoip_asn`、`http.matchers.geoip_anonymous` | `v1.2.0` |
| [Caddy Redis Storage](https://github.com/pberkel/caddy-storage-redis) | `caddy.storage.redis` | `v1.9.0` |

缓存插件间接依赖的 `lz4 v4.1.29` 已被上游撤回，原因是特定读取路径可能丢失数据；构建通过 `--replace` 固定使用修复版本 `v4.2.0`。

## 拉取镜像

支持 `linux/amd64` 和 `linux/arm64`，Docker 会自动选择对应架构。

```bash
docker pull ghcr.io/yuehei/caddy:2.11.9
```

同一 Caddy 版本可能包含不同插件构建。部署时建议使用镜像摘要或 `sha-<完整提交号>` 标签。

## 验证版本与插件

```bash
docker run --rm ghcr.io/yuehei/caddy:2.11.9 caddy version
docker run --rm ghcr.io/yuehei/caddy:2.11.9 caddy list-modules
```

验证脚本检查版本和模块、GeoIP 规则解析及缺失数据库时的启动保护、CrowdSec、Cloudflare 和 Redis 配置、SimpleFS 缓存命中及限流响应。验证容器不发布宿主机端口，CI 在两个架构发布前都会执行。

```bash
bash checks/verify-image.sh ghcr.io/yuehei/caddy:2.11.9
```

## Cloudflare 可信代理 IP

当 Cloudflare 代理直接连接 Caddy 时，在 `Caddyfile` 的全局选项中启用插件。Caddy 需要能访问 `https://www.cloudflare.com`。此配置每小时获取 Cloudflare 的 IPv4 和 IPv6 网段，单次请求超时为 15 秒，无需 API Token。

```caddyfile
{
    servers {
        trusted_proxies cloudflare {
            interval 1h
            timeout 15s
        }
        trusted_proxies_strict
    }
}
```

Caddy 会对来自这些网段的连接从右向左解析 `X-Forwarded-For`。访问日志和使用 `{client_ip}` 的限流规则可读取解析出的客户端 IP。

## GeoIP 国家匹配

镜像只包含插件。将本地数据库目录以只读方式挂载到 `/etc/geoip`，使用含 IPv4、IPv6 及 `country.iso_code` 字段的 Country MMDB。只在有需要的站点启用匹配器。

```caddyfile
example.com {
    @allowed geoip_country {
        db /etc/geoip/client-country.mmdb
        country CN
    }
    handle @allowed {
        reverse_proxy app:8080
    }
    handle {
        respond 403
    }
}
```

示例仅放行数据库标记为 `CN` 的客户端，未命中及未知地址返回 403。匹配使用 Caddy 解析的 `client_ip`，有前置代理时仅信任实际代理地址。数据库更新时先校验新文件，再原子替换并用 `caddy reload --force` 重新加载。不要原地改写正在使用的 MMDB。

## CrowdSec

全局 `crowdsec` 负责同步 LAPI 的决策，站点内的 `crowdsec` 执行 IP 检查。以下示例只保护一个站点，假设 LAPI 在同一网络命名空间的回环地址。每个实例通过环境变量注入独立的 Bouncer 密钥。

```caddyfile
{
    crowdsec {
        api_url http://127.0.0.1:18080
        api_key {env.CROWDSEC_API_KEY}
        ticker_interval 15s
    }
}
example.com {
    route {
        crowdsec
        reverse_proxy 127.0.0.1:3000
    }
}
```

启用实时 WAF 前先部署 AppSec 服务，再配置全局 `appsec_url` 并在需要检查的路由中将 `appsec` 放到 `crowdsec` 之后。按业务限制送检的请求体大小并验证超时策略。仅编译插件不会开启拦截。

## 单 IP 请求限流

安装插件后仍需显式配置才会生效。以下仅为配置示例，表示每个客户端 IP 在任意连续一分钟内最多允许 120 次请求：

```caddyfile
example.com {
    route {
        rate_limit {
            zone per_client {
                key {client_ip}
                events 120
                window 1m
            }
        }
        reverse_proxy 127.0.0.1:3000
    }
}
```

反向代理后应正确配置 `trusted_proxies`，仅信任实际的代理来源，避免直接信任任意客户端传入的转发头。若限流位于缓存之前，缓存命中的请求同样计数，可按需调整 `route` 内的指令顺序。超限返回 `429`，插件自动提供 `Retry-After`。

此插件限制请求频率，不限制正在处理的并发请求数量；共享同一出口 IP 的用户共享额度。IPv6 网段聚合等选项以所固定版本对应的插件文档为准。

## Redis 存储

`caddy.storage.redis` 可替代本地文件系统保存证书与状态，适合多实例共享存储。以下为单机 Redis 配置示例，敏感参数通过环境变量传入：

```caddyfile
{
    storage redis {
        address        127.0.0.1:6379
        password       {env.REDIS_PASSWORD}
        db             0
        key_prefix     caddy
        encryption_key {env.CADDY_REDIS_ENCRYPTION_KEY}
        tls_enabled    false
    }
}
```

也支持 Redis Cluster 与 Sentinel / Failover 模式，详见 [pberkel/caddy-storage-redis](https://github.com/pberkel/caddy-storage-redis) 文档。

## Docker 快速使用

使用镜像内置的默认配置启动静态文件服务，仅通过宿主机回环地址访问：

```bash
docker run -d --name caddy \
  --restart unless-stopped \
  -p 127.0.0.1:8080:80 \
  -v caddy_data:/data \
  -v caddy_config:/config \
  ghcr.io/yuehei/caddy:2.11.9
```

打开 `http://127.0.0.1:8080`。默认配置的监听行为沿用官方镜像；宿主机只映射回环地址。
如需自定义配置，使用下方 Compose 方式。

## Docker Compose

在同一目录创建 `compose.yaml`、`Caddyfile` 和用于静态文件的 `site/` 目录。

```yaml
services:
  caddy:
    image: ghcr.io/yuehei/caddy:2.11.9
    restart: unless-stopped
    ports:
      - "127.0.0.1:8080:80"
    volumes:
      - ./Caddyfile:/etc/caddy/Caddyfile:ro
      - ./site:/srv:ro
      - caddy_data:/data
      - caddy_config:/config

volumes:
  caddy_data:
  caddy_config:
```

`Caddyfile` 示例：

```caddyfile
:80 {
    root * /srv
    file_server
}
```

将静态文件放入 `site/`，启动前校验配置：

```bash
mkdir -p site
docker compose run --rm --no-deps caddy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
docker compose up -d
docker compose logs --tail=100 caddy
```

修改配置后校验并重载，无需重新构建镜像：

```bash
docker compose exec caddy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
docker compose exec caddy caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile
```

此示例仅提供本机 HTTP 服务。HTTPS、DNS 验证和 Layer 4 需要自行配置；镜像只提供对应模块。
凭证通过环境变量或密钥文件传入，不要写入镜像或提交到仓库。
`/data` 保存证书等持久化数据，升级时应保留。

## 更新镜像

```bash
docker compose pull
docker compose up -d
```

使用固定版本时，先修改 Compose 中的镜像标签；上述命令不会自动跳到其他版本。
