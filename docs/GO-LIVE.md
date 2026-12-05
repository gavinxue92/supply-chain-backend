# 小程序正式版上线清单

面向本项目：后端 + 管理端跑在腾讯云 `212.64.84.45`，小程序直连同一台机器的 API。
体验版（http + IP）已经能跑通，这份清单只讲**从体验版走到正式版**要补的东西。

---

## 0. 一句话结论

正式版的唯一硬门槛是 **已备案的域名 + HTTPS**。微信要求小程序请求的域名必须同时满足：
`https`、443 端口、域名已完成 ICP 备案、不能是 IP、不能带端口号。没有替代方案。

其余所有工作（改配置、传代码、配后台）加起来不到 1 小时，只有备案是 7–20 个工作日的长尾。
**所以先启动备案，其他事在旁边并行做。**

### 当前状态的缺口

| 项 | 现状 | 正式版要求 |
|---|---|---|
| 访问方式 | `http://212.64.84.45:8080` | `https://<已备案域名>` |
| nginx | 只有 `listen 80 default_server`（`admin.sh:201`） | 80 跳转 + 443 站点 |
| 图片地址 | `APP_MEDIA_PUBLIC_BASE_URL=http://IP:8080` | `https://域名` |
| 图片上传 | `APP_MEDIA_STORAGE_PUBLIC_ENDPOINT=http://IP:9000` | `https://minio.域名` |
| 管理端 Cookie | `APP_COOKIE_SECURE=false` | `true` |
| 小程序基址 | `production: https://api.example.invalid`（占位符） | `https://域名` |
| 会员接口 | 服务器可能还停在 `a13c5a1`，线上无会员接口 | 部署到 `6f6311e` |

---

## 1. 阶段一：服务器先就位

会员登录/注册/登出是 `6f6311e` 才有的，服务器没更新的话小程序点登录直接 404。

### 1.1 看当前版本

```bash
cd /opt/mattTest && git log --oneline -1
```

预期：`6f6311e` 或更新。如果是 `a13c5a1` 一带，继续下一步。

### 1.2 更新后端（会备份数据库 + 跑 v4 会员表迁移）

```bash
cd /opt/mattTest && bash ops/update.sh
```

预期结尾：`当前 OpenAPI 路径数：46`，且三个健康检查都是 200。

### 1.3 重建管理端

```bash
cd /opt/mattTest && bash ops/admin.sh --detach
```

```bash
tail -f /opt/logs/admin-*.log
```

预期结尾：`发布完成`。

### 1.4 确认会员接口存在

```bash
curl -s -o /dev/null -w '%{http_code}\n' -X POST http://127.0.0.1:8080/api/v1/members/register
```

预期：`400`（参数校验失败）或 `405`。**只要是 404 就说明后端没更新到位。**

---

## 2. 阶段二：域名（最长的一步，今天就该开始）

### 2.1 买域名

在腾讯云买，和服务器同账号，备案时不用来回授权。建议 `.com`，`api.` 这种子域不用单独买。

### 2.2 确认这台服务器有没有备案资格

腾讯云备案要求云服务器是**包年包月、剩余时长 ≥3 个月**。
本项目用的是「国内试用机」，试用机通常**不具备备案资格**。

到控制台的备案入口看有没有可用实例；没有就把这台机器续费成包年包月（最低配够用），再提交备案。**这一步不确认，后面全白做。**

### 2.3 提交备案

- 路径：腾讯云控制台 → 备案 → 首次备案
- 主体：域名实名主体、服务器实名主体、小程序主体，三者必须是同一个
- 个人主体能备案，但个人备案不得用于经营性内容；如果这个小程序是卖货的，主体应为**企业**
- 材料：身份证/营业执照、法人或负责人人脸核验、域名证书

**周期**：管局受理后通常 7–20 个工作日，以实际为准。期间可以正常做其他事。

### 2.4 备案通过后再加解析

```bash
dig +short example.com
```

预期：返回 `212.64.84.45`。没有输出说明解析未生效，等 10 分钟再试。

MinIO 子域也加一条 A 记录，同样指向 `212.64.84.45`。

```bash
dig +short minio.example.com
```

### 2.5 安全组放行 80 与 443

腾讯云控制台 → 服务器 → 安全组 → 入站规则：放行 `80` 和 `443`。
**没放行的话证书申请一定失败**，而且报错信息不会告诉你原因。

---

## 3. 阶段三：小程序备案（可与阶段二并行）

2023-09 起，小程序本身也必须完成备案才能发布，它和域名备案是两件独立的事。

- 路径：微信公众平台 → 设置 → 基本设置 → 小程序备案
- 需要：主体证件、负责人信息、小程序服务内容说明
- 周期：同样 7–20 个工作日

顺序上建议域名备案和小程序备案同时提交，谁先下来都不影响另一条。

---

## 4. 阶段四：切 HTTPS

### 4.1 先用测试证书走一遍流程

`--staging` 签的是 Let's Encrypt 测试证书，浏览器不认，但能验证「解析、安全组、nginx 配置」三件事是否都对，而且不消耗正式证书的签发频率（同域名每周 5 次，调错几次就会锁一天）。

```bash
cd /opt/mattTest && bash ops/https.sh --domain example.com --email you@example.com --staging
```

预期：4 个自检 URL 中，`api/health` 返回 200（curl 会因测试证书报证书错误，可加 `-k` 手动验证）。

先干跑看计划，不改任何东西：

```bash
cd /opt/mattTest && bash ops/https.sh --domain example.com --email you@example.com --dry-run
```

### 4.2 用正式证书跑一遍

```bash
cd /opt/mattTest && bash ops/https.sh --domain example.com --email you@example.com
```

脚本做这些事：写 80 临时配置 → certbot 签证书 → 写完整 443 站点 → 改 `.env` 四条 → 重建 app → 自检。全程可重跑。

换证书（比如换了域名）时强制重签：

```bash
cd /opt/mattTest && bash ops/https.sh --domain new.example.com --email you@example.com --force-renewal
```

### 4.3 它改了什么

| 文件 | 变更 |
|---|---|
| `/etc/nginx/sites-available/supply-chain` | 新增：主域 80→443、443 管理端+`/api`、`minio.` 子域 443 |
| `/etc/nginx/sites-enabled/admin` | **临时禁用**（它占着 `80 default_server`，与新站点冲突），原路径会打印在日志里 |
| `$APP/.env` | 四条地址改成 https（备份在 `/opt/backups/env-<时间戳>.bak`） |
| `docker-compose` 的 app 容器 | 重建一次，让新环境变量生效 |

### 4.4 为什么 MinIO 要单独一个子域

预签名直传的 URL 由后端用 `APP_MEDIA_STORAGE_PUBLIC_ENDPOINT` 生成，S3 签名把 **Host 和路径**一起算进去了。
如果用 `https://域名/minio/` 这种路径前缀反代，nginx 会改写路径，MinIO 验签必然 403。
用独立子域、`proxy_set_header Host $host` 原样透传，签名才对得上。

---

## 5. 阶段五：改小程序

### 5.1 改 production 基址

文件：`miniapp/config/environment.ts`（以及编译产物 `config/environment.js`）

```ts
production: { baseUrl: 'https://example.com' },
```

改完必须重新编译，否则小程序读的还是旧 `.js`：

```bash
cd /d/project/supply-chain/miniapp && npm run build
```

### 5.2 上传前自检

```bash
cd /d/project/supply-chain/miniapp && npm run verify
```

预期：typecheck + 布局检查通过，68 例测试全绿。

### 5.3 上传

微信开发者工具打开 `D:\project\supply-chain\miniapp` → 上传 → 版本号 `2.0.0`，备注「正式版 HTTPS」。

---

## 6. 阶段六：公众平台配置

路径：开发管理 → 开发设置 → 服务器域名。

| 类型 | 填什么 | 说明 |
|---|---|---|
| request 合法域名 | `https://example.com` | 必须，不填所有接口都失败 |
| uploadFile 合法域名 | `https://example.com` | 小程序端若有上传才需要 |
| downloadFile 合法域名 | `https://example.com` | 仅 `wx.downloadFile` 需要；`<image>` 不校验 |

注意：这里**不能填 IP、不能带端口、必须是 https**。

---

## 7. 阶段七：审核前必须修的代码

这三处现在就在代码里，不影响自测，但提审大概率被驳回：

| 位置 | 现状 | 后果 |
|---|---|---|
| `pages/login/login.wxml:24,26` | 《用户使用协议》《隐私协议》点了弹「功能暂未开放」 | 审核员点一下就能驳回，这是最高频驳回原因 |
| 同文件 `:23` | 协议勾选框是纯装饰：没有点击态、不会变勾、`onSubmit` 也不校验 | 等于「强制勾选协议」是摆设 |
| 同文件 `:31,36` | 「验证码登录」「一键登录」都是「暂未开放」入口 | 一键登录还需企业资质 + 运营商接入 |

另外，小程序收集手机号 + 密码，需要在公众平台 → 设置 → 服务内容声明 → **用户隐私保护指引**里如实声明。

---

## 8. 阶段八：提审

1. 公众平台 → 版本管理 → 开发版本 → 提交审核
2. 审核通过后 → 全量发布
3. 发布后 24 小时内可在「版本回退」里退回上一版

---

## 9. 验收清单

| 检查 | 命令 | 期望 |
|---|---|---|
| API 健康 | `curl -s https://example.com/api/v1/health` | 200 |
| 管理端首页 | `curl -s -o /dev/null -w '%{http_code}' https://example.com/` | 200 |
| HTTP 跳转 | `curl -s -o /dev/null -w '%{http_code}' http://example.com/` | 301 |
| MinIO 健康 | `curl -s -o /dev/null -w '%{http_code}' https://minio.example.com/minio/health/live` | 200 |
| 图片走新基址 | 管理端复制任一图片地址 | 以 `https://example.com/api/v1/media/` 开头 |
| 上传图片 | 管理端新建产品传一张图 | 成功；DevTools 里预签名请求是 `https://minio.example.com` |
| 小程序登录 | 真机体验版→正式版 | 能注册、登录、退出 |
| 价格可见性 | 未登录浏览列表 | 不显示价格，登录后显示 |

---

## 10. 回滚

只回滚 HTTPS 配置（保留证书）：

```bash
cp -a /opt/backups/nginx-supply-chain-<时间戳>.conf /etc/nginx/sites-available/supply-chain
```

```bash
ln -sf /etc/nginx/sites-available/admin /etc/nginx/sites-enabled/admin && systemctl reload nginx
```

回滚 `.env` 与后端：

```bash
cp -a /opt/backups/env-<时间戳>.bak /opt/mattTest/.env
```

```bash
cd /opt/mattTest && docker compose -f docker-compose.lite.yml up -d app
```

小程序侧回滚：公众平台 → 版本管理 → 版本回退。

---

## 11. 常见卡点

| 现象 | 原因 | 处理 |
|---|---|---|
| `curl http://域名` 超时 | 备案未通过，运营商封 80 | 等备案；或用 `--staging` 前先确认 80 通 |
| certbot 报 `Timeout during connect` | 安全组没放行 80，或解析未生效 | 查安全组 + `dig` |
| certbot 报 `too many failed authorizations` | 调试次数超限 | 改用 `--staging` 调试，1 小时后再试正式 |
| 管理端登录后又跳回登录页 | `APP_COOKIE_SECURE` 没生效 | `docker compose ... up -d app` 重建容器（改 `.env` 不会热生效） |
| 管理端能打开但接口 502 | app 容器没起来 | `docker compose -f docker-compose.lite.yml logs --tail 100 app` |
| 上传图片报 403 | MinIO 反代改了 Host 或路径 | 确认 `proxy_set_header Host $host`，且用子域不用路径前缀 |
| 小程序图片全白 | 图片地址还是 http | 查 `.env` 的 `APP_MEDIA_PUBLIC_BASE_URL` 是否已改 https |
| 小程序接口全失败 | 合法域名没配或配成 IP | 公众平台重新配置，改完要重新编译上传 |
| 切完 HTTPS 后，`admin.sh` 自检显示两个 `301` | 属正常。`admin.sh` 仍用 `http://127.0.0.1/` 探活，而 80 已改成跳转 | 可以忽略；要真验证就手动 `curl https://example.com/` |

---

## 附：脚本与文档分工

| 文件 | 职责 |
|---|---|
| `ops/deploy.sh` | 全新服务器 / 灾难恢复 |
| `ops/update.sh` | 每次发版：后端 + 数据库迁移 |
| `ops/admin.sh` | 每次发版：管理端页面 |
| `ops/https.sh` | **一次性**：从 http+IP 切到 https+域名 |
| `ops/nginx-supply-chain.conf.tpl` | `https.sh` 用的 nginx 模板 |
| `ops/RUNBOOK.md` | 日常发版照着抄的命令清单 |
| `docs/MIGRATE-CLOUD.md` | **一次性**：从腾讯云试用机迁到阿里云（含买机、搬数据、备案服务码） |
| 本文档 | 正式版上线的一次性清单 |

> `https.sh` 只在"上正式版"时跑一次；日常发版仍然只用 `update.sh` + `admin.sh`。
> 切换完成后**不要**再跑 `admin.sh --init-nginx`，那会把 80 `default_server` 写回去，和新站点冲突。
