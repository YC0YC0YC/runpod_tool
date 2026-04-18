# runpod_tool

RunPod 一键开机初始化脚本。跑一行，新 Pod 秒变熟悉的开发环境。

## 为什么要有这东西

在 RunPod 上用 Pod 跑实验有一个不太舒服的地方：**只有挂载的 Network Volume（`/workspace`）是持久的**，Pod 一重启，系统盘上的所有东西都会被清掉，包括：

- `~/.ssh` ——（每次都要重新配 GitHub SSH）
- `~/.claude`、`~/.codex` ——（Claude Code 和 Codex CLI 的登录态、聊天记录、配置全没了）
- `npm` 全局装过的包和缓存 ——（每次都要重新 `npm i -g`）

结果就是：每开一次 Pod，先花十几分钟做一堆重复劳动，才能回到真正能写代码的状态。又因为 Claude / Codex 登录要开浏览器跳转，在 Pod 里尤其折腾，不想再经历第二次。

这个脚本就是为了把这一段"开机仪式"压缩到**一行命令 + 几秒钟**：

```bash
bash /workspace/.bootstrap/setup-runpod.sh
```

跑完之后，GitHub 能直接推代码，Claude 和 Codex 打开就是登录状态，连之前的聊天记录都在。

## 它具体做了什么

1. **GitHub SSH**：从 `/workspace/.bootstrap/ssh-key/` 把预先生成好的私钥拷回 `~/.ssh`，写好 `~/.ssh/config` 和 `known_hosts`，再把 git 的 `https://github.com/` 全局改写成 `git@github.com:`，`git clone/pull/push` 直接能用。
2. **Node.js / npm**：没装 node 就装一个 20 LTS；把 npm 全局目录和缓存都指向 `/workspace/.npm-global` 和 `/workspace/.npm-cache`，这样 `npm i -g` 装的东西也能跨 Pod 重启保留下来。
3. **Codex CLI**：`~/.codex` 软链到 `/workspace/.codex`，装好 `@openai/codex`。登录凭据（`auth.json`）和 SQLite 历史都落在持久盘上。
4. **Claude Code**：`~/.claude` 软链到 `/workspace/.claude`，装好 `@anthropic-ai/claude-code`。`.credentials.json`、projects 聊天记录、settings 等全部从持久盘直接加载。

脚本是幂等的，重复跑不会把东西搞乱，检测到已有软链会直接跳过。

## 使用方式

### 第一次配置（新账号）

生成一把 RunPod 专用的 SSH key，加到 GitHub：

```bash
mkdir -p /workspace/.bootstrap/ssh-key
ssh-keygen -t ed25519 -C "runpod" -f /workspace/.bootstrap/ssh-key/github_runpod_ed25519 -N ""
cat /workspace/.bootstrap/ssh-key/github_runpod_ed25519.pub
```

把输出的 pub 内容粘到 GitHub → Settings → SSH and GPG keys → New SSH key。

然后 Claude / Codex 各跑一次登录流程，登录态会自动落盘到 `/workspace/.claude` 和 `/workspace/.codex`：

```bash
claude   # 按提示完成 OAuth 登录
codex    # 同上
```

到这里持久盘上就有了一整套"已登录"的状态。之后每开一个新 Pod：

### 日常（Pod 重启之后）

```bash
bash /workspace/.bootstrap/setup-runpod.sh
source ~/.bashrc
```

完事，直接开工。

### 只初始化其中一个

```bash
bash /workspace/.bootstrap/setup-runpod.sh codex     # 只装 codex
bash /workspace/.bootstrap/setup-runpod.sh claude    # 只装 claude
bash /workspace/.bootstrap/setup-runpod.sh all       # 显式全装
```

GitHub SSH 和 npm 持久化这两步是每次都会执行的前置动作。

## 为什么私钥直接放 `/workspace`

这是一个**便利性优先的妥协**。更"规范"的做法是用 RunPod Secrets 或者自定义 Pod Template 来注入密钥，但那样会：

- 绑死在特定的 Pod Template 上
- 换镜像就得重新配
- 本质上还是要把密钥写进某个地方

把私钥放在持久盘上，好处是**跨镜像、跨 Template 都能用**，脚本一跑就恢复，思想负担最低。

代价是：这把私钥的安全边界 = 你的 RunPod 账号 + 这块 Network Volume。所以强烈建议：

- 用一把**专门给 RunPod 用的 SSH key**，不要和本地机器的 key 混用
- 万一账号有异常，直接去 GitHub 把这把 key 撤掉就行，损失可控

## 目录结构

跑完之后 `/workspace` 下大概长这样：

```text
/workspace/
├── .bootstrap/                     # 这个仓库
│   ├── README.md
│   ├── setup-runpod.sh
│   ├── .gitignore
│   └── ssh-key/
│       ├── github_runpod_ed25519       # ← 本地生成，不进 git
│       └── github_runpod_ed25519.pub   # ← 同上
├── .claude/                        # Claude Code 配置 + 聊天记录
├── .codex/                         # Codex 配置 + SQLite 历史
├── .npm-global/                    # 全局安装的 npm 包
└── .npm-cache/                     # npm 缓存
```

## 一些细节

- 脚本写在 `set -Eeuo pipefail` 下，任何一步失败都会直接中止，不会留下半成品状态。
- 已经是正确软链的目录不会重做；如果 `~/.claude` 原本是个真实目录而不是软链，会把内容合并进持久盘再做备份（`~/.claude.pre-runpod-backup.<timestamp>`），不会丢数据。
- 如果 `/workspace/.bootstrap/ssh-key/` 下没有私钥，脚本只会打一行 warn，然后继续装 Codex 和 Claude，不会因为 SSH 没配好就整个退出。
- `.gitignore` 已经把 `ssh-key/` 下的密钥排除了。往这个仓库提交东西之前自己再扫一眼，别把 key push 出去。

## License

MIT，随便用。有更好的写法欢迎开 PR。
