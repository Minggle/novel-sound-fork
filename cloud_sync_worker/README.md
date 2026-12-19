# Novel-Sound 个人云端增量同步服务端（Cloudflare Workers + D1）

本服务运行在 **Cloudflare Workers Free + D1 Free** 套餐上：
- **完全免费（\$0）且无需绑定信用卡**（未使用 R2，无超额自动扣费通道）。
- 绑定你托管在 Cloudflare 上的自定义域名（如 `sync.yourdomain.com`），国内可直连且自动签发 HTTPS 证书。
- 基于单调递增版本号（`revision`）的增量同步，每次翻页/播放只传输变更的几百字节 JSON。

---

## 方式一：纯 Cloudflare 网页端操作（推荐，零命令行）

打开 [Cloudflare 控制台](https://dash.cloudflare.com/) 登录你的账号，按以下 6 步点选即可完成全部配置：

### 第 1 步：创建 D1 数据库并建表
1. 左侧菜单进入 **Storage & Databases（存储和数据库）-> D1 SQL Database**。
2. 点击 **Create（创建）**，数据库名称填 `novel_sound_sync`，地区选 `Auto`（或 `APAC` 亚太），点击创建。
3. 进入刚创建的 `novel_sound_sync` 数据库详情页，点击顶部 **Console（控制台）** 标签页。
4. 复制本仓库 [`cloud_sync_worker/schema.sql`](./schema.sql) 里的全部 SQL 语句粘贴到输入框，点击 **Execute（执行）**，提示成功即完成建表（共 3 张表：`sync_state`、`sync_records`、`sync_devices`）。
5. 切回 **Overview**，顺手复制一下该数据库的 **Database ID**（后面备用，如果用网页直接绑定甚至可以不改 `wrangler.toml`）。

### 第 2 步：关联 GitHub 自动部署 Worker
1. 左侧菜单进入 **Compute (Workers) -> Workers & Pages**，点击右上角 **Create（创建）**。
2. 选择 **Workers** -> 点击 **Import a repository（导入 Git 仓库）**，授权并选中你的 Fork 仓库 `Minggle/novel-sound-fork`。
3. 填写项目构建配置：
   - **Project name（项目名）**：`novel-sound-sync`
   - **Production branch（分支）**：`master`
   - **Path / Root directory（根目录）**：点击 *Advanced / Path*，填入 `cloud_sync_worker`
   - **Build command（构建命令）**：留空（不需要构建步骤）
   - **Deploy command（部署命令）**：`npx wrangler deploy`
4. 点击 **Save and Deploy**（首次部署如果提示 `REPLACE_WITH_YOUR_D1_DATABASE_ID` 无效，先跳过或把第 1 步复制的 Database ID 填进 `cloud_sync_worker/wrangler.toml` 再推一次即可；也可直接走下方第 3 步在网页端绑定后点一次 Retry Deployment）。

> **备选（不想连 GitHub）**：也可以点 **Create Worker -> Deploy** 先建一个空 Worker，然后点 **Edit code**，把 [`cloud_sync_worker/src/index.ts`](./src/index.ts) 的内容直接粘贴替换进去（删掉开头的 TypeScript `interface` 类型标注，或用本地 `npx wrangler deploy` 推送）。推荐上面的 **Import a repository**，无需手动删类型且自动跟随仓库更新。

### 第 3 步：在网页端绑定 D1 数据库
1. 进入 `novel-sound-sync` Worker 详情页 -> 顶部 **Settings（设置）-> Bindings（绑定）**。
2. 点击 **Add（添加）-> D1 database**。
3. **Variable name（变量名）** 严格填大写 `DB`，**D1 database** 下拉选择 `novel_sound_sync`，点击 **Save**。

### 第 4 步：设置个人访问密钥（`SYNC_TOKEN`）
1. 在同一个 Worker 详情页 -> **Settings（设置）-> Variables and Secrets（变量和机密）**。
2. 点击 **Add（添加）**：
   - **Type（类型）**：选 **Secret（机密）**（加密保存，部署后不可明文回看）
   - **Variable name（变量名）**：严格填大写 `SYNC_TOKEN`
   - **Value（值）**：填一段你自己生成的随机高强度密码（如 32 位随机字母数字，记住它，稍后要填进 App）
3. 点击 **Deploy / Save** 使环境变量生效。

### 第 5 步：绑定你的 Cloudflare 自定义域名（关键：国内直连必做）
> Cloudflare 默认分配的 `*.workers.dev` 域名在国内被阻断，必须绑定你托管在 Cloudflare 上的自有域名。

1. 在 Worker 详情页 -> **Settings（设置）-> Domains & Routes（域和路由）**。
2. 点击 **Add（添加）-> Custom Domain（自定义域）**。
3. 输入你要分配给同步服务的子域名，例如：`sync.你的域名.com`（Cloudflare 会自动在你的 DNS 中添加解析并签发免费 HTTPS 证书，通常 30 秒内生效）。
4. 浏览器访问 `https://sync.你的域名.com/health`，看到返回 `{"ok":true,"service":"novel-sound-sync"}` 即说明服务端已上线！

### 第 6 步：在 iPhone / Android / TV 客户端启用同步
打开 App -> **设置 -> 多端同步 -> 私有云增量同步 (Cloudflare)**（电视端在 **设置 -> 云端同步 (Cloudflare)**）：
- **Cloudflare 自定义域名地址**：`https://sync.你的域名.com`
- **访问密钥 (SYNC_TOKEN)**：填入第 4 步设置的密钥
- **本机设备名称**：如 `iPhone`、`客厅电视`、`主力安卓`
- 点击 **「测试连接」** 确认成功，再点击 **「保存并启用」** 即可自动完成全源同步！

---

## 方式二：本地 Wrangler CLI 命令行部署（备选）

如果你更习惯在终端一键部署，也可以在本地执行：

```bash
cd cloud_sync_worker
npm install
npx wrangler login

# 1. 创建 D1 数据库，将输出的 database_id 填进 wrangler.toml
npx wrangler d1 create novel_sound_sync

# 2. 初始化远程表结构
npm run db:init:remote

# 3. 设置加密密钥 SYNC_TOKEN
npx wrangler secret put SYNC_TOKEN

# 4. 部署上线（之后在 Cloudflare 网页端 Domains & Routes 绑定自定义域名即可）
npm run deploy
```

## 日常数据备份（可选）

- **网页端备份**：Cloudflare 控制台 -> `D1 SQL Database -> novel_sound_sync -> Backups / Time Travel`（Cloudflare D1 免费自带 7 天 Time Travel 任意时间点恢复能力）。
- **本地导出 SQL**：
  ```bash
  cd cloud_sync_worker && npm run db:export
  ```
