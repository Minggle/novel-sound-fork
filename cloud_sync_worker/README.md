# Novel-Sound 个人云端增量同步服务端（Cloudflare Workers + D1）

本服务运行在 **Cloudflare Workers Free + D1 Free** 套餐上：
- **完全免费（\$0）且无需绑定信用卡**（未使用 R2，无超额自动扣费通道）。
- 支持你托管在 Cloudflare 上的自定义域名（如 `sync.yourdomain.com`），国内可直连且自动签发 HTTPS 证书。
- 基于单调递增版本号（`revision`）的增量同步，每次翻页/播放只传输变更的几百字节 JSON。

## 5 分钟部署步骤

### 1. 安装依赖并登录 Cloudflare

```bash
cd cloud_sync_worker
npm install
npx wrangler login
```

### 2. 创建 D1 数据库并初始化表结构

```bash
npx wrangler d1 create novel_sound_sync
```

复制命令输出里的 `database_id`，替换 `cloud_sync_worker/wrangler.toml` 中的 `REPLACE_WITH_YOUR_D1_DATABASE_ID`，然后初始化远程表结构：

```bash
npm run db:init:remote
```

### 3. 设置个人访问密钥（Bearer Token）

自己随机生成一个高强度密钥（例如 `openssl rand -hex 24`），写入 Worker 加密环境变量：

```bash
npx wrangler secret put SYNC_TOKEN
```

### 4. 部署并绑定自定义域名

在 `wrangler.toml` 中取消 `[[routes]]` 注释并改成你的域名（例如 `sync.yourdomain.com`），或者部署后在 Cloudflare 控制台 `Workers & Pages -> novel-sound-sync -> Settings -> Domains & Routes` 中添加 Custom Domain：

```bash
npm run deploy
```

### 5. 在客户端（iPhone / Android / TV）开启同步

打开 App -> **设置 -> 多端同步 -> 私有云增量同步 (Cloudflare)**：
- **服务器地址**：`https://sync.yourdomain.com`
- **访问密钥**：填入第 3 步设置的 `SYNC_TOKEN`
- **设备名称**：如 `iPhone`、`客厅电视`、`主力安卓`
- 点击 **「测试连接并启用」** 即可自动完成全源同步！

## 日常数据备份（可选）

随时可以把 D1 数据库导出成标准 SQLite `.sql` 文件保存在本地：

```bash
npm run db:export
```
