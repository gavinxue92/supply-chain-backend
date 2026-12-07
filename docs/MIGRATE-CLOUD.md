# 从腾讯云试用机迁到阿里云（一次性迁移清单）

现状：后端 + 管理端 + MySQL + MinIO 全部跑在腾讯云试用机 `212.64.84.45`（2 核 2G），
代码目录 `/opt/mattTest`，编排文件 `docker-compose.lite.yml`，上线脚本在 `ops/`。

目标：换到一台**可备案、长期成本可控**的机器，数据一条不丢，小程序侧只改一次基址。

> **为什么现在迁**：备案和云账号绑定。还没备案时迁移只花半天；等域名备案下来再换厂商，
> 要做接入备案迁移，反而更麻烦。所以**先买机、先迁移，再备案**。

---

## 0. 迁之前先定三件事

### 0.1 买哪台

| | 阿里云 ECS 经济型 e | 阿里云 ECS 通用算力 u1 |
|---|---|---|
| 配置 | 2 核 2G / 3M 固定带宽（不限流量）/ 40G ESSD | 2 核 4G / 5M 固定带宽（不限流量）/ 80G ESSD |
| 价格 | 99 元/年 | 199 元/年 |
| 续费 | **99 元/年同价**，可续至 2029-03 | **199 元/年同价**，可续至 2029-03 |
| CPU | 共享型，邻居会影响峰值 | 独享 100% 算力 |
| 购买资格 | 个人 / 企业均可 | **仅企业实名** |
| 备案 | 可备案 5 个网站/APP | 可备案 5 个网站/APP |
| 适合 | 预算优先，能接受构建慢、偶发卡顿 | **本项目的推荐档** |

结论：
- **公司主体 → 买 u1（199 元/年）**。这套栈稳态要 1.4–1.9G 内存，2G 是贴着上限跑，4G 才不用天天看 `free -h`。
- **只有个人主体 → 买经济型 e（99 元/年）**，下面第 2 步的 swap 必须做。

不建议买阿里云轻量 38/68 元档：那是首年价，次年续费约 459 元/年，且不支持升降配。

### 0.2 下单时必须勾对的东西

| 项 | 选什么 | 选错的后果 |
|---|---|---|
| 地域 | 华北2（北京）/ 华东1（杭州）/ 华南1（深圳），任选内地 | 选香港或海外 → 不能备案，小程序合法域名配不上 |
| 镜像 | **Ubuntu 22.04 LTS** | 选 Alibaba Cloud Linux / CentOS → `ops/https.sh` 里的 `apt-get install certbot` 直接失败 |
| 计费 | **包年包月**，1 年 | 按量付费 / 免费试用 → 拿不到备案服务码 |
| 公网带宽 | 按固定带宽，3M 或 5M（套餐自带） | 带宽为 0 → 拿不到备案服务码 |
| 系统盘 | 40G 起，够用 | —— |
| 安全组 | 放行 22 / 80 / 443 / 8080 / 9000 | 少放 80 → certbot 必失败；少放 8080 → 后端连不上 |

> 99/199 档**买了就别改配置**（升配、扩盘、改带宽）。阿里云规则是一旦变更原始配置，
> 后续续费不再享受同价，会按日常价（经济型 e 日常价 1507.56 元/年）计费。

### 0.3 占位符

抄命令前先把下表替换成你的真实值，全文只用这几个占位符。

| 占位符 | 含义 | 示例 |
|---|---|---|
| `<新机IP>` | 阿里云新机的公网 IP | `47.98.x.x` |
| `<旧机IP>` | 现在的腾讯云试用机 | `212.64.84.45` |
| `<域名>` | 主域，管理端 + API | `sc.example.com` |
| `<邮箱>` | 收证书到期通知的邮箱 | `you@example.com` |

### 0.4 时间线

| 阶段 | 耗时 | 能否并行 |
|---|---|---|
| 第 1–5 步：新机就位 + 数据搬完 | 2–4 小时（首次构建占大头，含 2.1 的 deploy key 与预拉镜像） | —— |
| 第 6 步：验收（IP 直连） | 30 分钟 | —— |
| 第 7 步：备案 | 提交 1 小时，审核 1–20 个工作日（官方口径） | 与小程序备案、域名实名并行 |
| 第 8–9 步：切 HTTPS + 小程序 | 1 小时 | 等备案通过 |

---

## 1. 旧机侧：先备份（不要在旧机上删任何东西）

【旧机】确认当前在跑、且版本是线上那版：

```bash
cd /opt/mattTest && git log --oneline -1
```

预期：一个 7 位 SHA + 提交说明。记下来，回滚要用。

【旧机】建备份目录（已存在会提示，无所谓）：

```bash
mkdir -p /opt/backups
```

预期：无输出。

【旧机】导出数据库：

```bash
cd /opt/mattTest && docker compose -f docker-compose.lite.yml exec -T mysql sh -c 'exec mysqldump -uroot -p"$MYSQL_ROOT_PASSWORD" --single-transaction --add-drop-table --default-character-set=utf8mb4 supply_chain' > /opt/backups/pre-migrate-$(date +%F).sql
```

预期：无输出，退出码 0。若有 `Warning: Using a password on the command line` 属正常，不用管。

【旧机】确认文件不是 0 字节：

```bash
ls -lh /opt/backups/pre-migrate-*.sql
```

预期：一行，大小几百 KB 到几十 MB。**0 字节说明 root 密码和容器不一致，停下排查，别继续。**

【旧机】把 MinIO 的数据目录复制出来（图片都在这里）：

```bash
cd /opt/mattTest && docker cp "$(docker compose -f docker-compose.lite.yml ps -q minio):/data" /opt/backups/minio-data
```

预期：无输出，命令要跑几秒到几十秒。

【旧机】打包：

```bash
cd /opt/backups && tar czf minio-data-$(date +%F).tar.gz minio-data
```

预期：无输出。

【旧机】看包多大：

```bash
du -sh /opt/backups/minio-data-*.tar.gz
```

预期：和图片总量相当。几百张、压缩后 1440 长边的 JPEG，通常 200 MB – 1.5 GB。

【旧机】生成校验值，后面用它确认传输没坏：

```bash
md5sum /opt/backups/pre-migrate-*.sql /opt/backups/minio-data-*.tar.gz
```

预期：两行 `<md5>  <路径>`。**抄到记事本里**，第 5 步要用它确认传输没坏。

---

## 2. 新机侧：装环境

【新机】确认系统对（必须是 Ubuntu）：

```bash
head -2 /etc/os-release
```

预期：`NAME="Ubuntu"`，`VERSION="22.04.x LTS"` 或 24.04。不是就重装系统，别在这台上硬改。

【新机】装基础包：

```bash
apt-get update && apt-get install -y git curl nginx unzip
```

预期：结尾 `Setting up nginx ...`。`nginx -v` 能出版本。

【新机】装 Docker：

```bash
curl -fsSL https://get.docker.com | bash -s docker --mirror Aliyun
```

预期：结尾 `Docker version 2x.x.x`。

【新机】确认 compose 插件在（不是老的 docker-compose）：

```bash
docker compose version
```

预期：`Docker Compose version v2.x.x`。

【新机】加 2G swap（**2 核 2G 必做，2 核 4G 也建议做**，防构建 OOM）：

```bash
fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile && echo '/swapfile none swap sw 0 0' >> /etc/fstab
```

预期：`Setting up swapspace version 1, size = 2 GiB`。

【新机】确认 swap 生效：

```bash
free -h
```

预期：`Swap:` 一行显示 `2.0Gi`。

【新机】可选：配置镜像加速（3M 带宽拉镜像很慢时才需要，地址在阿里云控制台「容器镜像服务 → 镜像工具 → 镜像加速器」拿）：

```bash
printf '{"registry-mirrors":["https://<你的ID>.mirror.aliyuncs.com"]}\n' > /etc/docker/daemon.json && systemctl restart docker
```

预期：无输出，`docker info | grep -A2 Mirrors` 能看到刚写的地址。没有这个需求就跳过。

### 2.1 三个实测坑（先看再往下走）

这三条是 2026-12 在新机上实际踩到的。按对应步骤处理完再往下走，别等到 `deploy.sh` 报错回头查。

#### 坑 A｜GitHub HTTPS 被污染，clone 必须走 SSH

【新机】实测：`github.com` 被解析到 `57.155.223.240`（不是真实 GitHub IP），`curl https://github.com` 443 超时；
但 `codeload.github.com`、`github.com:22`、`ssh.github.com:443` 都通。
所以 HTTPS 形式的 `git clone` 一定会卡死，**不要等它超时**，直接走 SSH deploy key。

【新机】生成专用部署密钥（无口令，只用于拉代码）：

```bash
test -f /root/.ssh/github_deploy || ssh-keygen -t ed25519 -N "" -f /root/.ssh/github_deploy -C "aliyun-<新机IP>"
```

【新机】写 SSH 配置，让 `git@github.com` 使用这把钥匙：

```bash
mkdir -p /root/.ssh && printf 'Host github.com\n  HostName github.com\n  User git\n  IdentityFile /root/.ssh/github_deploy\n  IdentitiesOnly yes\n  StrictHostKeyChecking accept-new\n' >> /root/.ssh/config && chmod 700 /root/.ssh && chmod 600 /root/.ssh/config
```

【新机】打印公钥：

```bash
cat /root/.ssh/github_deploy.pub
```

【本地】把上面这整行公钥登记到 GitHub，**两个仓库都要加**：

```
https://github.com/gavinxue92/supply-chain-backend/settings/keys
https://github.com/gavinxue92/supply-chain-admin/settings/keys
```

点 Add deploy key，Title 写 `aliyun-shenzhen`，**不要勾 Allow write access**（服务器只读拉代码）。

【新机】验证认证：

```bash
timeout 20 ssh -o BatchMode=yes -T git@github.com
```

预期：`Hi gavinxue92! You've successfully authenticated...`；出现 `Permission denied` 说明公钥没加或没加在这个账号下。

于是第 3 步的 clone 用 SSH 地址；第 6 步的 `admin.sh` 也要传 SSH 形式的管理端仓库地址：

```bash
git clone git@github.com:gavinxue92/supply-chain-backend.git /opt/mattTest
```

```bash
REPO_URL=git@github.com:gavinxue92/supply-chain-admin.git bash ops/admin.sh --init-nginx
```

【本地】反过来，如果你自己的 WiFi 封出站 22 但 443 通（本地 `git push` 报 schannel 错误或 22 超时），把**本地仓库**的 origin 改走 443 端口的 SSH：

```bash
git -C <本地仓库目录> remote set-url origin ssh://git@ssh.github.com:443/gavinxue92/supply-chain-backend.git
```

> 这只是本地仓库的 remote 配置。服务器上的 `git pull` 仍用 22 端口的 `git@github.com`，两者互不影响。

#### 坑 B｜`minio/minio` 镜像已从 Docker Hub 下架

现象是 `deploy.sh` 拉镜像时报：

```
Error response from daemon: error from registry: denied
```

时间线：2025-10 MinIO 停发社区版二进制与镜像；2026-04 GitHub 仓库归档；**2026-09-11 Docker Hub 上的 `minio/minio` 被删除**；quay.io 同名仓库匿名拉取现在也返回 401。
旧机因为镜像早就在本地缓存里所以照常跑，但**任何新机、清过缓存的机器都拉不到**。

处置：用 `pgsty/minio`（Pigsty 维护的社区分支），入口同为 `minio server`、证书路径同为 `/root/.minio/certs`、环境变量一致；拉下来后**打回 compose 期望的标签**，`docker-compose.lite.yml` 和 Java 代码都不用改。

【新机】先确认加速器上有这个镜像：

```bash
docker manifest inspect docker.m.daocloud.io/pgsty/minio:latest
```

【新机】拉取并打标签：

```bash
docker pull docker.m.daocloud.io/pgsty/minio:latest && docker tag docker.m.daocloud.io/pgsty/minio:latest minio/minio:latest
```

【新机】确认本地标签就位：

```bash
docker images --format '{{.Repository}}:{{.Tag}} {{.Size}}' | grep minio
```

预期：`minio/minio:latest` 约 216MB。若 daocloud 不可用，把前缀换成 `docker.1ms.run`、`docker.1panel.live`、`hub.rat.dev` 重试。

另外三个镜像（`mysql:8.0`、`maven:3.9.9-eclipse-temurin-21`、`eclipse-temurin:21-jre`）在不同加速器上也可能被拒，建议在跑 `deploy.sh` 前预拉。以 mysql 为例，多加速器逐个回退：

```bash
for m in docker.1ms.run hub.rat.dev docker.m.daocloud.io docker.1panel.live; do timeout 600 docker pull "$m/mysql:8.0" && docker tag "$m/mysql:8.0" mysql:8.0 && break; done
```

> 安全提醒：社区版不会再收到补丁（CVE-2026-39414 只修在商业版 AIStor）。这套系统只做 put/get 图片、不开放 S3 Select，实际风险低。
> 先把迁移和上线走完；以后要换存储就换 RustFS 或 SeaweedFS，都是 S3 兼容，后端只改 endpoint 和密钥两行配置。

#### 坑 C｜Maven Central 直连只有约 35kB/s

`Dockerfile` 的构建阶段默认从 `repo1.maven.org` 拉依赖。实测在这台 3M 带宽的新机上只有 **35kB/s**，首次构建会拖到几小时。
当前 `Dockerfile` 已在构建阶段写入阿里云 Maven 镜像（提交 `078059b`，2026-12-07），本项目不用再改。

【新机】确认 clone 下来的 `Dockerfile` 是新版：

```bash
head -4 /opt/mattTest/Dockerfile
```

预期：能看到 `maven.aliyun.com/repository/public`。看不到就先 `git pull` 到 `078059b`，**不要带着旧 Dockerfile 开始构建**。

【新机】可对比验证速度（预期 200、1 秒内）：

```bash
curl -s -m 15 -o /dev/null -w '%{http_code} %{time_total}s\n' https://maven.aliyun.com/repository/public/org/springframework/boot/spring-boot-starter-parent/3.5.7/spring-boot-starter-parent-3.5.7.pom
```

> 这个改动只在构建镜像里写 `settings.xml`，不影响运行时、不改应用配置。
> 判断构建有没有走对源：看日志里的 `Downloaded from aliyun`；看到 `Downloaded from central` 就是 Dockerfile 版本不对。

---

## 3. 拉代码

【新机】clone（**必须走 SSH deploy key**，见 2.1 坑 A；这台机器上 HTTPS 访问 GitHub 超时）：

```bash
git clone git@github.com:gavinxue92/supply-chain-backend.git /opt/mattTest
```

预期：`Cloning into '/opt/mattTest'...`，结尾无报错。若报 `Permission denied (publickey)`，回 2.1 坑 A 检查公钥是否加到了 GitHub。

> 目录名**必须**是 `/opt/mattTest`。`ops/` 下所有脚本的默认值都是它，改名要逐个加 `--app`。

【新机】确认脚本在：

```bash
ls /opt/mattTest/ops/
```

预期：看到 `deploy.sh update.sh admin.sh https.sh docker-compose.lite.yml nginx-supply-chain.conf.tpl`。

---

## 4. 部署后端（会自动生成新的 `.env`）

【新机】执行全量部署：

```bash
cd /opt/mattTest && bash ops/deploy.sh
```

预期：依次打印 `0/8` 到 `8/8`，结尾 `部署完成` 和 `后端健康：{"success":true,...}`。

耗时：5M 带宽约 20–30 分钟，3M 带宽约 30–50 分钟（要拉 maven/jre/mysql/minio 四个镜像），**别中断**。
卡在拉镜像不动是带宽问题，不是机器挂了。

> **跑之前先满足两个前置条件**（否则必然返工，详见 2.1）：
> 1. 坑 B：四个镜像已预拉到本地，特别是 `minio/minio:latest` 已用 `pgsty/minio` 打好标签——上游镜像已下架；
> 2. 坑 C：`Dockerfile` 是含阿里云 Maven 镜像的 `078059b` 或更新版本——否则依赖以 35kB/s 下载。
>
> 建议放进 `tmux` 跑，SSH 断线不会中断构建：
>
> ```bash
> tmux new-session -d -s deploy "cd /opt/mattTest && bash ops/deploy.sh"
> ```
>
> ```bash
> tmux capture-pane -pt deploy | tail -20
> ```

【新机】记下生成的密码（`.env` 里是随机密码，旧机的不再适用，这是刻意的——不复用旧密钥）：

```bash
cd /opt/mattTest && grep -E '^(SPRING_DATASOURCE_PASSWORD|MINIO_ROOT_USER|MINIO_ROOT_PASSWORD)=' .env
```

预期：三行。**立刻把整个 `.env` 下载到本地备份**，丢了连不上库。

【新机】修正管理端来源白名单（脚本默认给的是 `localhost:5173`，不改管理端登录会 403）：

```bash
cd /opt/mattTest && sed -i "s|^APP_ALLOWED_ORIGINS=.*|APP_ALLOWED_ORIGINS=http://<新机IP>|" .env && grep '^APP_ALLOWED_ORIGINS=' .env
```

预期：`APP_ALLOWED_ORIGINS=http://<新机IP>`。

【新机】让改动生效：

```bash
cd /opt/mattTest && docker compose -f docker-compose.lite.yml up -d app
```

预期：`Container mattTest-app-1  Started`。

---

## 5. 搬数据

### 5.1 传文件（旧机 → 新机，直传，不经过你本地）

【新机】先建目录：

```bash
mkdir -p /opt/backups
```

预期：无输出。

【旧机】推过去（会提示输入新机 root 密码，两次）：

```bash
scp /opt/backups/pre-migrate-*.sql /opt/backups/minio-data-*.tar.gz root@<新机IP>:/opt/backups/
```

预期：两个进度条，最后各 100%。

【新机】核对校验值，必须和 5 步前记下的完全一致：

```bash
md5sum /opt/backups/pre-migrate-*.sql /opt/backups/minio-data-*.tar.gz
```

预期：两行 md5，与第 1 步旧机上记下的逐字符相同。**不一致就重传，别往下走。**

### 5.2 导数据库

【新机】导入（dump 里带 `DROP TABLE IF EXISTS`，会覆盖 `deploy.sh` 刚建的空表，属预期）：

```bash
cd /opt/mattTest && docker compose -f docker-compose.lite.yml exec -T mysql sh -c 'exec mysql -uroot -p"$MYSQL_ROOT_PASSWORD" --default-character-set=utf8mb4 supply_chain' < /opt/backups/pre-migrate-<日期>.sql
```

预期：无输出（除非加 `-v`）。

【新机】核对条数，和旧机应该一致：

```bash
cd /opt/mattTest && docker compose -f docker-compose.lite.yml exec -T mysql sh -c 'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -N -B -e "SELECT COUNT(*) FROM products; SELECT COUNT(*) FROM media_resources; SELECT COUNT(*) FROM members;" supply_chain'
```

预期：三行数字（商品数 / 图片记录数 / 会员数）。

【旧机】同样跑一遍对比：

```bash
cd /opt/mattTest && docker compose -f docker-compose.lite.yml exec -T mysql sh -c 'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -N -B -e "SELECT COUNT(*) FROM products; SELECT COUNT(*) FROM media_resources; SELECT COUNT(*) FROM members;" supply_chain'
```

预期：三行数字，与新机完全相同。

> **管理端登录用旧账号密码**。`deploy.sh` 建的 `admin / Admin123!` 已被 dump 里的 `admin_users` 覆盖掉了，
> 迁移后继承的是旧库的管理员账号，不需要重设密码。

### 5.3 恢复图片

【新机】确认数据卷名（先看，别猜）：

```bash
cd /opt/mattTest && docker volume ls | grep minio-data
```

预期：一行 `local   matttest_minio-data`（Compose 会把目录名 `mattTest` 全部小写成项目名）。**名字以这条命令的输出为准**，不一样就把下面命令里的卷名换成实际的。

【新机】停 MinIO：

```bash
cd /opt/mattTest && docker compose -f docker-compose.lite.yml stop minio
```

预期：`Container mattTest-minio-1  Stopped`。

【新机】把图片灌回卷里：

```bash
docker run --rm -v matttest_minio-data:/data -v /opt/backups:/backup alpine sh -c "cd /data && tar xzf /backup/minio-data-<日期>.tar.gz --strip-components=1"
```

预期：无输出（首次会先拉一个 5 MB 的 alpine 镜像）。

【新机】启动并重启后端：

```bash
cd /opt/mattTest && docker compose -f docker-compose.lite.yml up -d
```

预期：`minio` 和 `app` 都是 `Started`。

【新机】确认图片真的能读（拿一张库里的图走一遍）：

```bash
cd /opt/mattTest && docker compose -f docker-compose.lite.yml exec -T mysql sh -c 'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -N -B -e "SELECT id FROM media_resources WHERE resource_status=\"READY\" LIMIT 1;" supply_chain'
```

预期：一个 id。把 `<id>` 换成这个数字（`https` 还没有，先走 `127.0.0.1:8080`）。

【新机】按缩略图档位取一次（`w=320` 走的是实时转码 + 内存缓存，能返回就说明 MinIO 文件在）：

```bash
curl -s -o /dev/null -w '%{http_code} %{content_type} %{size_download}\n' "http://127.0.0.1:8080/api/v1/media/<id>?w=320"
```

预期：`200 image/jpeg 20000` 这种，**大小不是 0**。

【新机】再取一次原图：

```bash
curl -s -o /dev/null -w '%{http_code} %{content_type} %{size_download}\n' "http://127.0.0.1:8080/api/v1/media/<id>"
```

预期：`200 image/jpeg 300000` 上下。返回 404 或 500 说明 MinIO 数据没对上，回 5.3 重灌。

---

## 6. 发布管理端 + nginx（IP 阶段）

【新机】构建并发布管理端，同时写 nginx 站点：

```bash
cd /opt/mattTest && REPO_URL=git@github.com:gavinxue92/supply-chain-admin.git bash ops/admin.sh --init-nginx
```

> 脚本默认的 `REPO` 是 HTTPS 地址，在这台机器上会卡死（2.1 坑 A），必须用 `REPO_URL=git@...` 覆盖。

预期：Node 就绪 → `依赖安装完成` → `构建通过` → `已发布 N 个 assets 文件` → `首页 200` 与 `/api 反代 -> 200`。
2 核 2G 上要 5–15 分钟。网页终端里怕断线就改用下面这条，然后 `tail -f /opt/logs/admin-*.log` 看进度：

```bash
cd /opt/mattTest && REPO_URL=git@github.com:gavinxue92/supply-chain-admin.git bash ops/admin.sh --init-nginx --detach
```

【新机】三条自检：

```bash
curl -s http://127.0.0.1:8080/api/v1/health
```

预期：`{"success":true,...}`。

```bash
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1/
```

预期：`200`。

```bash
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1/api/v1/health
```

预期：`200`（这条走 nginx 反代，200 才说明 80 端口链路通了）。

【本地电脑】浏览器打开 `http://<新机IP>/`，用原来的管理员账号登录，随手做四件事：看商品列表 → 打开一个有图商品 → 上传一张新图 → 退出重登。

预期：全部成功。**上传能成功 = MinIO 预签名直传链路正确；退出重登能成 = Cookie 域正确。**

---

## 7. 备案（最长的一步，越早提交越好）

【旧机/本地】这段时间旧机继续对外服务，新机用 IP 待命，两边互不影响。

### 7.1 备案服务码（本项目不需要）

**备案账号和服务器在同一个阿里云账号时无需服务码**，系统在备案订单里自动关联 ECS 实例。
原来的机器也是这个账号买的，所以这一步**直接跳过**。

只有当"备案主体所在账号"和"服务器所在账号"是**两个不同账号**时，才需要去服务器所在账号申请服务码授权：

```
服务器所在账号 → 备案 → 可备案实例管理 → 找到 ECS → 授权其他账号备案
```

一台包年包月的 ECS 可授权 5 个服务码。要求（阿里云官方口径）：内地节点 + 包年包月 + 购买时长 >3 个月 + 已购公网带宽。
**免费试用机、按量付费无法作为备案接入实例**。剩余期限阿里云不看，只看购买时长。

### 7.2 域名

- 域名必须已完成实名认证，且**持有人与备案主体一致**。
- 域名在腾讯云注册也能在阿里云备案，但**信息同步到工信部要等 2–3 天**，刚买就提交会提示"域名不存在"。
- 备案通过前**不要把域名解析到服务器**。管局抽查时域名能访问但没备案，会被驳回甚至封禁。

### 7.3 提交

阿里云控制台 → 备案 → 首次备案 → 填主体 → 填网站/APP → 选择接入的 ECS 实例（同账号自动关联）→ 上传材料（身份证/营业执照、人脸核验）。

- 一个账号同时只能有 1 个备案中的订单。
- 审核链路：阿里云初审（1–2 天）→ 工信部短信核验 → 管局（**1–20 个工作日**，官方口径，因省份而异）。
- **主体一致性的准确规则**（三对关系，别搞混）：

| 关系 | 是否必须一致 | 依据 |
|---|---|---|
| 域名持有人 ↔ ICP 备案负责人 | **必须一致**（姓名 / 证件类型 / 证件号逐项比对） | 管局硬校验，不一致直接驳回 |
| 小程序备案主体 ↔ 小程序微信认证主体 | **必须一致** | 微信平台规则 |
| 域名 ICP 备案主体 ↔ 小程序主体 | **不强制一致** | 微信官方社区：域名只要完成 ICP 备案，任何主体小程序都可配为合法域名 |

> 本项目三者本来就是同一个人（个人实名 → 自己买域名 → 自己备案 → 自己的小程序），
> 不受最后一条影响。如果域名是别人实名的，只能以对方身份备案，域名控制权不在自己手上，不推荐。

### 7.4 小程序备案（并行走）

微信公众平台 → 设置 → 基本设置 → 小程序备案。它和域名备案是两件独立的事，两边同时提交。

> 小程序备案主体必须与**小程序微信认证主体**一致（个人主体用本人身份证，企业主体用营业执照），
> 但不要求与域名 ICP 备案主体是同一人。小程序**服务器域名**的配置只要求域名已完成 ICP 备案、已配 HTTPS，
> 并且能通过微信下发的 `MP_verify_*.txt` 文件校验域名所有权。

> **旧机到期风险**：试用机若在备案期间到期，体验版会断。过渡办法是让小程序临时连新机 IP——
> 开发者工具「详情 → 本地设置」勾上「不校验合法域名」，`config/environment.ts` 指到 `http://<新机IP>:8080`。
> 只用于自测，不能提审。

---

## 8. 切 HTTPS（备案通过后）

【本地】先加解析，主域和 MinIO 子域都要 A 记录指向新机：

```bash
dig +short <域名>
```

预期：`<新机IP>`。

```bash
dig +short minio.<域名>
```

预期：`<新机IP>`。没输出就等 10 分钟再试。

【新机】先用测试证书走一遍流程（不消耗正式证书的签发频率）：

```bash
cd /opt/mattTest && bash ops/https.sh --domain <域名> --email <邮箱> --staging
```

预期：`证书就绪`，四个自检里 `api/health` 因测试证书报错属正常，用 `curl -k` 手动确认 200。

> **跑过 staging 的话，正式之前必须先删掉测试证书**。certbot 把测试证书存在同一个 lineage 目录
> （`/etc/letsencrypt/live/<域名>`），不删的话 `https.sh` 会认为"证书已存在"直接跳过签发，
> 正式站上挂的还是浏览器不认的测试证书。

【新机】删掉测试证书（没跑过 staging 就跳过这一步）：

```bash
certbot delete --cert-name <域名> --non-interactive
```

预期：`Deleted all files relating to certificate <域名>`。

【新机】正式签发：

```bash
cd /opt/mattTest && bash ops/https.sh --domain <域名> --email <邮箱>
```

预期结尾：

```text
https://<域名>/api/v1/health                     200
https://<域名>/                             200
https://minio.<域名>/minio/health/live          200
http://<域名>/（期望 301）                      301
```

四条全对才算成功。脚本做的事：写 80 临时配置 → certbot 签证书 → 写 443 站点 → 改 `.env` 四条 → 重建 app → 自检。可重跑。

---

## 9. 改小程序

【本地】改基址（`config/environment.ts` 和编译产物 `config/environment.js` 都要改）：

```ts
production: { baseUrl: 'https://<域名>' },
```

【本地】重新编译（不改 `.js` 小程序读的还是旧地址）：

```bash
cd /d/project/supply-chain/miniapp && npm run build
```

预期：`build complete`，无报错。

【本地】跑自检：

```bash
cd /d/project/supply-chain/miniapp && npm run verify
```

预期：typecheck + 布局检查通过，68 例测试全绿。

【本地】微信开发者工具打开 `D:\project\supply-chain-miniapp` → 上传，版本号 `2.0.0`，备注「正式版 HTTPS」。

【本地】公众平台 → 开发管理 → 开发设置 → 服务器域名：

| 类型 | 填 |
|---|---|
| request 合法域名 | `https://<域名>` |
| uploadFile 合法域名 | `https://<域名>` |
| downloadFile 合法域名 | `https://<域名>`（只有用 `wx.downloadFile` 才需要） |

不能填 IP、不能带端口、必须 https。

---

## 10. 收敛与下线

【新机】确认图片地址已经是 https 开头（否则小程序图片全白）：

```bash
cd /opt/mattTest && grep -E '^(APP_MEDIA_PUBLIC_BASE_URL|APP_MEDIA_STORAGE_PUBLIC_ENDPOINT|APP_COOKIE_SECURE|APP_ALLOWED_ORIGINS)=' .env
```

预期：两条 `https://`、`APP_COOKIE_SECURE=true`、`APP_ALLOWED_ORIGINS=https://<域名>`。

阿里云控制台 → 安全组 → 入站规则：**只留 22 / 80 / 443**，删掉 8080 和 9000 的公网规则。
（这两个端口现在由 nginx 反代，不需要直接暴露。）

旧机**先别退**：观察 7 天，确认新机稳定、小程序无异常，再退订。试用机到期会自动回收，不影响新机。

---

## 11. 回滚

旧机在 7 天观察期内一直是完整的，所以回滚最快的一条路是**把 DNS 指回旧机**：

【本地】域名 A 记录改回 `<旧机IP>`，等 TTL 生效。

若只想回滚 HTTPS 配置、保留证书：

【新机】恢复 nginx 站点：

```bash
cp -a /opt/backups/nginx-supply-chain-<时间戳>.conf /etc/nginx/sites-available/supply-chain && systemctl reload nginx
```

【新机】恢复 `.env`（四条地址退回 http）：

```bash
cp -a /opt/backups/env-<时间戳>.bak /opt/mattTest/.env
```

【新机】重建 app：

```bash
cd /opt/mattTest && docker compose -f docker-compose.lite.yml up -d app
```

数据层面：迁移是「dump 导入」，旧机数据没动，所以最坏情况是回到旧机，不涉及数据回滚。

---

## 12. 卡点

| 现象 | 原因 | 处理 |
|---|---|---|
| `deploy.sh` 卡在拉镜像 | 3M 带宽 + 四个镜像约 2 GB | 等，或配镜像加速器，或本地 `docker save` 后 `docker load` |
| `minio/minio:latest ... denied` | 上游 2026-09-11 把镜像从 Docker Hub 删了 | 按 2.1 坑 B 拉 `pgsty/minio` 并打回原标签，compose 不用改 |
| Maven 日志出现 `Downloaded from central`，速率几十 kB/s | `Dockerfile` 不是含阿里云镜像的版本 | `git pull` 到 `078059b` 后重跑，详见 2.1 坑 C |
| `git clone https://github.com/...` 一直卡住 | 境内出站 GitHub HTTPS 被污染（DNS 指向 `57.155.223.240`） | 改用 SSH deploy key，详见 2.1 坑 A |
| 本地 `git push` 报 schannel 错误或 22 超时 | 本地 WiFi 封出站 22 | origin 改 `ssh://git@ssh.github.com:443/...`，详见 2.1 坑 A |
| 连服务器 22 超时但 80 正常、ping 正常 | **本地 WiFi 封出站 22**，不是安全组问题 | 换手机热点；先用 `github.com:22` 做对照测试再判断 |
| `deploy.sh` 报构建 OOM | 2G 内存 + Maven 编译 | 确认 `free -h` 有 swap；或本地构建镜像后 push |
| 管理端登录 403 | `APP_ALLOWED_ORIGINS` 还是 localhost | 第 4 步那条 `sed`，然后重建 app |
| 管理端能开、接口 502 | app 没起来 | `docker compose -f docker-compose.lite.yml logs --tail 100 app` |
| 图片 404 / 全白 | MinIO 卷没灌进去，或卷名写错 | `docker volume ls \| grep minio-data` 核对，重跑 5.3 |
| `https.sh` 报 certbot 安装失败 | 镜像是 Alibaba Cloud Linux，没有 apt | 重装成 Ubuntu 22.04 再来 |
| certbot 报 `Timeout during connect` | 安全组没放行 80，或解析未生效 | 查安全组 + `dig` |
| certbot 报 `too many failed authorizations` | 调试次数超限 | 用 `--staging` 调，1 小时后再签正式 |
| 证书装完浏览器仍报不安全 | 跑过 `--staging` 没删 lineage，`https.sh` 跳过了正式签发 | `certbot delete --cert-name <域名>`，再重跑 `https.sh` |
| 切完 HTTPS 后上传图片 403 | 走了 `/minio/` 路径前缀反代 | MinIO 必须独立子域，见 `GO-LIVE.md` 4.4 |
| 备案提示域名不存在 | 域名非阿里云注册，信息未同步 | 等 2–3 天再提交 |

---

## 13. 不要做的事

1. **不要在旧机上删数据或清卷**，7 天内它就是回滚点。
2. **不要在备案通过前解析域名**，会被驳回。
3. **不要给 99/199 档做任何变配**，否则永久失去同价续费。
4. **不要手工敲 `docker compose` 拼部署命令**，`ops/` 下的脚本是唯一入口（回滚和排错除外）。
5. **不要复用旧机的 `.env`**，让 `deploy.sh` 生成新密码。
6. **不要在新机上用 HTTPS 地址 clone/pull GitHub 仓库**（`admin.sh` 默认的 HTTPS 地址要用 `REPO_URL` 覆盖），见 2.1 坑 A。
7. **不要在缺镜像、旧 Dockerfile 的状态下开始构建**：`minio/minio` 已下架，Maven Central 直连只有 35kB/s，见 2.1 坑 B/C。

---

## 附：与其它文档的关系

| 文档 | 管什么 |
|---|---|
| 本文 | 一次性：换机器 + 搬家 + 在新机上走完上线 |
| `docs/GO-LIVE.md` | 上线清单：域名、备案、证书、小程序审核的完整顺序 |
| `ops/README.md` | 日常：脚本原理、边界、排错 |
| `ops/RUNBOOK.md` | 日常：发版照着抄的单行命令 |

迁移完成后的日常发版仍然只有两条：`update.sh`（后端 + 迁移）、`admin.sh`（管理端）。
