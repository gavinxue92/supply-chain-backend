# ============================================================
# 正式版 HTTPS 站点模板 —— 由 ops/https.sh 生成
# 占位符（写入前替换）：
#   __DOMAIN__      主域，例如 example.com      管理端 + /api
#   __MINIO_HOST__  MinIO 子域，例如 minio.example.com
#   __ADMIN_DIST__  管理端静态目录，默认 /opt/admin-dist
#   __CERT_DIR__    证书目录，默认 /etc/letsencrypt/live/__DOMAIN__
#
# 生成的落地路径：/etc/nginx/sites-available/supply-chain
#
# 为什么 MinIO 必须单独一个子域、不能用 /minio/ 路径反代：
#   S3 预签名（SigV4）把 canonical URI 和 Host 一起算进了签名，
#   nginx 一旦改写路径或 Host，MinIO 验签就会 403。
# ============================================================

# ---------- 1) 主域 80：ACME 验证 + 跳转 HTTPS ----------
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    server_name __DOMAIN__;

    # certbot webroot 续期走这里，必须放在 301 之前
    location /.well-known/acme-challenge/ {
        root /var/www/certbot;
    }

    location / {
        return 301 https://$host$request_uri;
    }
}

# ---------- 2) MinIO 子域 80：同样只做验证 + 跳转 ----------
server {
    listen 80;
    listen [::]:80;
    server_name __MINIO_HOST__;

    location /.well-known/acme-challenge/ {
        root /var/www/certbot;
    }

    location / {
        return 301 https://$host$request_uri;
    }
}

# ---------- 3) 主域 443：管理端静态 + API 反代 ----------
server {
    listen 443 ssl http2;
    listen [::]:443 ssl http2;
    server_name __DOMAIN__;

    ssl_certificate     __CERT_DIR__/fullchain.pem;
    ssl_certificate_key __CERT_DIR__/privkey.pem;
    ssl_protocols       TLSv1.2 TLSv1.3;
    ssl_ciphers         HIGH:!aNULL:!MD5;
    ssl_session_cache   shared:SSL:10m;
    ssl_session_timeout 1d;

    # 默认不开 HSTS：证书万一过期，开了会锁死浏览器一年无法降级。
    # 确认长期稳定后可手工放开这一行。
    # add_header Strict-Transport-Security "max-age=31536000" always;

    root __ADMIN_DIST__;
    index index.html;
    client_max_body_size 20m;

    gzip on;
    gzip_min_length 1024;
    gzip_types text/css application/javascript application/json image/svg+xml;

    location /api/ {
        proxy_pass http://127.0.0.1:8080;
        proxy_http_version 1.1;
        proxy_set_header Host              $host;
        proxy_set_header X-Real-IP         $remote_addr;
        proxy_set_header X-Forwarded-For   $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_read_timeout 60s;
    }

    location / {
        try_files $uri $uri/ /index.html;
    }
}

# ---------- 4) MinIO 子域 443：浏览器预签名直传 ----------
server {
    listen 443 ssl http2;
    listen [::]:443 ssl http2;
    server_name __MINIO_HOST__;

    ssl_certificate     __CERT_DIR__/fullchain.pem;
    ssl_certificate_key __CERT_DIR__/privkey.pem;
    ssl_protocols       TLSv1.2 TLSv1.3;
    ssl_ciphers         HIGH:!aNULL:!MD5;
    ssl_session_cache   shared:SSL:10m;
    ssl_session_timeout 1d;

    # 图片原图上传，给小视频/大图留余量
    client_max_body_size 50m;

    location / {
        proxy_pass http://127.0.0.1:9000;
        proxy_http_version 1.1;
        # Host 必须原样透传，否则 SigV4 验签失败（403）
        proxy_set_header Host              $host;
        proxy_set_header X-Real-IP         $remote_addr;
        proxy_set_header X-Forwarded-For   $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        # 直传大文件：关掉缓冲，边收边转
        proxy_buffering         off;
        proxy_request_buffering off;
        proxy_read_timeout 300s;
        proxy_send_timeout 300s;
    }
}
