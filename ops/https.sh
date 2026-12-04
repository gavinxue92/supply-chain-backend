#!/usr/bin/env bash
# ============================================================
# 正式版 HTTPS 切换脚本 —— 主域给管理端+API，MinIO 走独立子域
# 作用：申请证书 -> 写 nginx 站点 -> 改 .env 四条 -> 重建 app -> 自检
# 不作用：不改代码、不动数据库、不买域名、不改云安全组
#
# 前置（脚本会检查）：
#   1. 域名已备案，且 A 记录已解析到本机公网 IP
#   2. 云安全组已放行 80 / 443
#   3. 已跑过 deploy.sh，.env 与 docker-compose.lite.yml 在 $APP 下
#   4. 管理端已用 admin.sh 发布过（$DIST 里有 index.html）
#
# 用法：
#   bash https.sh --domain example.com --email you@example.com
#   bash https.sh --domain example.com --email you@example.com --staging
#   bash https.sh --domain example.com --email you@example.com --dry-run
#   bash https.sh --domain example.com --email you@example.com --skip-env
# ============================================================
set -euo pipefail

APP="${APP_DIR:-/opt/mattTest}"
DIST="${ADMIN_DIST:-/opt/admin-dist}"
CF="docker-compose.lite.yml"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TPL="$HERE/nginx-supply-chain.conf.tpl"
LOG_DIR="${LOG_DIR:-/opt/logs}"
BACKUP_DIR="${BACKUP_DIR:-/opt/backups}"
SITE="/etc/nginx/sites-available/supply-chain"
ENABLED="/etc/nginx/sites-enabled/supply-chain"
WEBROOT="/var/www/certbot"
HOOK="/etc/letsencrypt/renewal-hooks/deploy/10-reload-nginx.sh"

DOMAIN=""
MINIO_HOST=""
EMAIL=""
STAGING=0
FORCE_RENEW=0
SKIP_ENV=0
SKIP_DNS_CHECK=0
DRY_RUN=0

while [ $# -gt 0 ]; do
  case "$1" in
    --domain)         DOMAIN="$2"; shift 2 ;;
    --minio-host)     MINIO_HOST="$2"; shift 2 ;;
    --email)          EMAIL="$2"; shift 2 ;;
    --app)            APP="$2"; shift 2 ;;
    --admin-dist)     DIST="$2"; shift 2 ;;
    --staging)        STAGING=1; shift ;;
    --force-renewal)  FORCE_RENEW=1; shift ;;
    --skip-env)       SKIP_ENV=1; shift ;;
    --skip-dns-check) SKIP_DNS_CHECK=1; shift ;;
    --dry-run)        DRY_RUN=1; shift ;;
    -h|--help)        sed -n '2,18p' "$0"; exit 0 ;;
    *)                echo "未知参数：$1（用 --help 查看）" >&2; exit 1 ;;
  esac
done

[ -n "$DOMAIN" ] || { echo "缺少 --domain（例如 --domain example.com）" >&2; exit 1; }
[ -n "$EMAIL" ]  || { echo "缺少 --email（Let's Encrypt 到期通知邮箱）" >&2; exit 1; }
[ -n "$MINIO_HOST" ] || MINIO_HOST="minio.$DOMAIN"

CERT_DIR="/etc/letsencrypt/live/$DOMAIN"
CERT="$CERT_DIR/fullchain.pem"

mkdir -p "$LOG_DIR" "$BACKUP_DIR"
TS="$(date +%F-%H%M%S)"
LOG="$LOG_DIR/https-$TS.log"
exec > >(tee -a "$LOG") 2>&1

step() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
ok()   { printf '\033[32m  [OK] %s\033[0m\n' "$*"; }
warn() { printf '\033[33m  [!!] %s\033[0m\n' "$*"; }
die()  { printf '\033[31m  [XX] %s\033[0m\n' "$*"; exit 1; }
run()  {
  if [ "$DRY_RUN" = 1 ]; then
    printf '  [dry-run] %s\n' "$*"
  else
    "$@"
  fi
}

dc() { ( cd "$APP" && docker compose -f "$CF" "$@" ); }

resolve_ip() { getent ahostsv4 "$1" 2>/dev/null | awk 'NR==1{print $1}'; }
public_ip()  {
  curl -s -m 6 https://ifconfig.me 2>/dev/null \
    || curl -s -m 6 https://api.ipify.org 2>/dev/null \
    || true
}

# ------------------------------------------------------------
step "0/9 环境检查"

[ "$(id -u)" = "0" ] || die "需要 root 执行（要写 /etc/nginx 与 /etc/letsencrypt）"
for c in nginx curl docker; do
  command -v "$c" >/dev/null 2>&1 || die "缺少 $c"
done
docker compose version >/dev/null 2>&1 || die "缺少 docker compose 插件"
[ -d "$APP" ]   || die "代码目录不存在：$APP（用 --app 指定）"
[ -f "$APP/.env" ] || die "$APP/.env 不存在，先跑 deploy.sh"
[ -f "$APP/$CF" ]  || die "$APP/$CF 不存在，先跑 deploy.sh"
[ -f "$TPL" ]   || die "缺少模板：$TPL"
[ -f "$DIST/index.html" ] || warn "$DIST/index.html 不存在，管理端可能还没发布（跑 admin.sh）"

ok "nginx $(nginx -v 2>&1 | awk -F/ '{print $2}')"
ok "主域 $DOMAIN / MinIO 子域 $MINIO_HOST"
[ "$STAGING" = 1 ] && warn "staging 模式：签发的是测试证书，浏览器不信任，仅用于验证流程"

# ------------------------------------------------------------
step "1/9 域名解析校验"

MY_IP="$(public_ip)"
A_MAIN="$(resolve_ip "$DOMAIN")"
A_MINIO="$(resolve_ip "$MINIO_HOST")"
printf '  本机公网 IP : %s\n  %-12s: %s\n  %-12s: %s\n' \
  "${MY_IP:-未知}" "$DOMAIN" "${A_MAIN:-未解析}" "$MINIO_HOST" "${A_MINIO:-未解析}"

if [ "$SKIP_DNS_CHECK" = 0 ]; then
  [ -n "$A_MAIN" ]  || die "$DOMAIN 未解析。先去 DNS 添加 A 记录指向本机公网 IP"
  [ -n "$A_MINIO" ] || die "$MINIO_HOST 未解析。加一条同样指向本机公网 IP 的 A 记录"
  if [ -n "$MY_IP" ] && { [ "$A_MAIN" != "$MY_IP" ] || [ "$A_MINIO" != "$MY_IP" ]; }; then
    die "解析结果与本机公网 IP（$MY_IP）不一致。若用了 CDN/代理，请加 --skip-dns-check"
  fi
  ok "解析一致"
else
  warn "已跳过解析一致性检查"
fi

# ------------------------------------------------------------
step "2/9 准备 webroot 与续期钩子"

run mkdir -p "$WEBROOT"
if [ "$DRY_RUN" = 0 ]; then
  mkdir -p /etc/letsencrypt/renewal-hooks/deploy
  printf '#!/bin/sh\nsystemctl reload nginx\n' > "$HOOK"
  chmod +x "$HOOK"
fi
ok "webroot=$WEBROOT，续期后自动 reload nginx"

if ! command -v certbot >/dev/null 2>&1; then
  warn "未安装 certbot，开始安装"
  run apt-get update -qq
  run apt-get install -y -qq certbot
  command -v certbot >/dev/null 2>&1 || [ "$DRY_RUN" = 1 ] || die "certbot 安装失败"
fi
[ "$DRY_RUN" = 1 ] || ok "certbot $(certbot --version 2>&1 | awk '{print $2}')"

# ------------------------------------------------------------
step "3/9 写入临时 80 配置（只为让 ACME 能验证）"

if [ -f "$CERT" ] && [ "$FORCE_RENEW" = 0 ]; then
  ok "证书已存在，跳过临时配置与签发：$CERT"
else
  if [ "$DRY_RUN" = 1 ]; then
    printf '  [dry-run] 写 %s（仅 80 + acme-challenge，不占 default_server）\n' "$SITE"
  else
    cat > "$SITE" <<NGXEOF
# 临时配置，由 https.sh 生成；证书签发后会被完整配置覆盖
server {
    listen 80;
    listen [::]:80;
    server_name $DOMAIN $MINIO_HOST;

    location /.well-known/acme-challenge/ {
        root $WEBROOT;
    }

    location / {
        add_header Content-Type text/plain;
        return 200 "waiting for certificate\n";
    }
}
NGXEOF
    ln -sf "$SITE" "$ENABLED"
    nginx -t || die "临时配置校验失败，未 reload"
    systemctl reload nginx
    ok "临时配置已生效"
  fi

  # ---------------- 4/9 申请证书 ----------------
  step "4/9 申请证书（Let's Encrypt）"
  CERTBOT_ARGS=(certonly --webroot -w "$WEBROOT"
    --cert-name "$DOMAIN"
    -d "$DOMAIN" -d "$MINIO_HOST"
    --email "$EMAIL" --agree-tos --non-interactive)
  [ "$STAGING" = 1 ] && CERTBOT_ARGS+=(--staging)
  [ "$FORCE_RENEW" = 1 ] && CERTBOT_ARGS+=(--force-renewal)

  if [ "$DRY_RUN" = 1 ]; then
    printf '  [dry-run] certbot %s\n' "${CERTBOT_ARGS[*]}"
  else
    certbot "${CERTBOT_ARGS[@]}" || die "证书申请失败。常见原因：①备案未通过导致 80 被封 ②安全组未放行 80 ③解析未生效"
    [ -f "$CERT" ] || die "证书文件未生成：$CERT"
    ok "证书就绪：$CERT"
  fi
fi

# ------------------------------------------------------------
step "5/9 写入完整 HTTPS 站点配置"

if [ "$DRY_RUN" = 1 ]; then
  printf '  [dry-run] 渲染模板 -> %s，并 reload\n' "$SITE"
else
  OLD_SITE_BAK=""
  if [ -f "$SITE" ]; then
    OLD_SITE_BAK="$BACKUP_DIR/nginx-supply-chain-$TS.conf"
    cp -a "$SITE" "$OLD_SITE_BAK"
  fi

  # 先记下被临时挪走的 default_server 站点，失败时原样恢复。
  # 用 mv 而不是 rm -f：sites-enabled 里通常是软链，mv 只搬链接本身；
  # 万一有人放的是普通文件，mv 同样安全。
  DISABLED_LOG="/tmp/https-disabled-$TS.list"
  : > "$DISABLED_LOG"
  for f in /etc/nginx/sites-enabled/*; do
    [ -e "$f" ] || continue
    [ "$(basename "$f")" = "supply-chain" ] && continue
    if grep -qs 'default_server' "$f"; then
      mv "$f" "$f.disabled-$TS"
      printf '%s\n' "$f" >> "$DISABLED_LOG"
      warn "临时禁用 $(basename "$f")（它占着 80 default_server，与新站点冲突）"
    fi
  done

  sed -e "s|__DOMAIN__|$DOMAIN|g" \
      -e "s|__MINIO_HOST__|$MINIO_HOST|g" \
      -e "s|__ADMIN_DIST__|$DIST|g" \
      -e "s|__CERT_DIR__|$CERT_DIR|g" \
      "$TPL" > "$SITE"
  ln -sf "$SITE" "$ENABLED"

  if ! nginx -t; then
    warn "完整配置校验失败，开始回滚"
    while IFS= read -r link; do
      [ -n "$link" ] || continue
      mv "$link.disabled-$TS" "$link"
    done < "$DISABLED_LOG"
    if [ -n "$OLD_SITE_BAK" ]; then cp -a "$OLD_SITE_BAK" "$SITE"; else rm -f "$SITE" "$ENABLED"; fi
    rm -f "$DISABLED_LOG"
    die "nginx -t 未通过，已恢复原配置，未 reload"
  fi
  rm -f "$DISABLED_LOG"
  systemctl reload nginx
  ok "HTTPS 站点已生效"
  [ -n "$OLD_SITE_BAK" ] && ok "旧配置备份：$OLD_SITE_BAK"
fi

# ------------------------------------------------------------
step "6/9 改 .env 的四条地址"

ENV_BAK="$BACKUP_DIR/env-$TS.bak"
set_env() {
  local key="$1" val="$2"
  if grep -q "^${key}=" "$APP/.env"; then
    sed -i "s|^${key}=.*|${key}=${val}|" "$APP/.env"
  else
    printf '%s=%s\n' "$key" "$val" >> "$APP/.env"
  fi
}

if [ "$SKIP_ENV" = 1 ]; then
  warn "已跳过 .env 修改（--skip-env）"
elif [ "$DRY_RUN" = 1 ]; then
  printf '  [dry-run] APP_MEDIA_PUBLIC_BASE_URL=https://%s\n' "$DOMAIN"
  printf '  [dry-run] APP_MEDIA_STORAGE_PUBLIC_ENDPOINT=https://%s\n' "$MINIO_HOST"
  printf '  [dry-run] APP_COOKIE_SECURE=true\n'
  printf '  [dry-run] APP_ALLOWED_ORIGINS=https://%s\n' "$DOMAIN"
else
  cp -a "$APP/.env" "$ENV_BAK"
  chmod 600 "$ENV_BAK"
  set_env APP_MEDIA_PUBLIC_BASE_URL      "https://$DOMAIN"
  set_env APP_MEDIA_STORAGE_PUBLIC_ENDPOINT "https://$MINIO_HOST"
  set_env APP_COOKIE_SECURE              "true"
  set_env APP_ALLOWED_ORIGINS            "https://$DOMAIN"
  chmod 600 "$APP/.env"
  ok ".env 已更新，备份：$ENV_BAK"
  grep -E '^(APP_MEDIA_PUBLIC_BASE_URL|APP_MEDIA_STORAGE_PUBLIC_ENDPOINT|APP_COOKIE_SECURE|APP_ALLOWED_ORIGINS)=' "$APP/.env" | sed 's/^/    /'
fi

# ------------------------------------------------------------
step "7/9 重建 app 容器（让新 .env 生效）"

if [ "$SKIP_ENV" = 1 ]; then
  warn "跳过（.env 未改）"
else
  run dc up -d app
  [ "$DRY_RUN" = 1 ] || ok "app 已重建"
fi

# ------------------------------------------------------------
step "8/9 自检"

check_code() {
  local c
  # curl 连不上时会通过 -w 打出 000 并返回非 0，这里统一兜住，避免叠加成 000000
  c="$(curl -s -o /dev/null -m 20 -w '%{http_code}' "$1" 2>/dev/null || true)"
  printf '%s' "${c:-000}"
}

if [ "$DRY_RUN" = 1 ]; then
  printf '  [dry-run] curl https://%s/api/v1/health\n' "$DOMAIN"
  printf '  [dry-run] curl https://%s/minio/health/live\n' "$MINIO_HOST"
else
  # app 重启后要等它起来，最多 3 分钟
  HEALTH="000"
  for _ in $(seq 1 36); do
    HEALTH="$(check_code "https://$DOMAIN/api/v1/health")"
    [ "$HEALTH" = "200" ] && break
    sleep 5
  done

  ADMIN="$(check_code "https://$DOMAIN/")"
  MINIO="$(check_code "https://$MINIO_HOST/minio/health/live")"
  REDIR="$(check_code "http://$DOMAIN/")"

  printf '\n  %-52s %s\n' "https://$DOMAIN/api/v1/health"        "$HEALTH"
  printf '  %-52s %s\n' "https://$DOMAIN/"                        "$ADMIN"
  printf '  %-52s %s\n' "https://$MINIO_HOST/minio/health/live"   "$MINIO"
  printf '  %-52s %s\n' "http://$DOMAIN/（期望 301）"             "$REDIR"

  [ "$HEALTH" = "200" ] || warn "后端健康检查未通过，看 docker compose logs app"
  [ "$ADMIN"  = "200" ] || warn "管理端首页未返回 200，检查 $DIST 与 nginx root"
  [ "$MINIO"  = "200" ] || warn "MinIO 健康检查未通过，检查 9000 是否在监听"
  [ "$REDIR"  = "301" ] || warn "HTTP 未跳转 HTTPS"
fi

# ------------------------------------------------------------
step "9/9 完成"

cat <<EOF

  站点配置 : $SITE
  证书目录 : $CERT_DIR
  日志文件 : $LOG

  回滚（三条，按需执行）：
    cp -a $ENV_BAK $APP/.env
    cp -a ${BACKUP_DIR}/nginx-supply-chain-$TS.conf $SITE
    cd $APP && docker compose -f $CF up -d app && systemctl reload nginx

  接下来（脚本管不到的部分）：
    1. 小程序 config/environment.ts 的 production 改成 https://$DOMAIN，重新上传
    2. 公众平台 -> 开发管理 -> 开发设置 -> 服务器域名 -> request 合法域名填 https://$DOMAIN
    3. 云安全组收敛：只留 22 / 80 / 443，关掉 8080 与 9000 的公网入站

EOF
