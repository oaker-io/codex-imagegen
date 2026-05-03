# Codex Imagegen

一个可交付给其他 Codex 用户的稳定图像生成方案：

- 主逻辑在 `scripts/codex-imagegen.sh`
- 对比脚本在 `scripts/benchmark-codex-imagegen.sh`
- Codex slash command 模板在 `codex-prompts/imagegen.md`
- 安装脚本在 `scripts/install-codex-imagegen.sh`

## 设计目标

- 用 `bash` 脚本承载逻辑，避免把复杂流程堆在 prompt 里
- 兼容 Codex 的 bash 工具和普通 shell 直接调用
- 同时支持 Upthos Relay 的异步任务接口和 Responses API 生图
- 严格用 `jq` 解析返回结构
- 处理常见鉴权、余额、限流和超时场景

## 前置条件

1. 已安装 Codex，并已配置 `~/.codex/config.toml`
2. `base_url` 已指向 `https://relay.upthos.com`
3. API Key 属于 Codex / OpenAI 系列分组
4. 当前环境可以访问 `relay.upthos.com`
5. 已安装 `bash`、`curl`、`jq`

脚本会按以下优先级读取 Key：

1. `OPENAI_API_KEY`
2. `~/.codex/auth.json` 中的 `.OPENAI_API_KEY`

## 安装

在仓库根目录执行：

```bash
bash scripts/install-codex-imagegen.sh
```

它会：

- 把 slash command prompt 安装到 `~/.codex/prompts/imagegen.md`
- 自动把 prompt 中的脚本路径替换成当前仓库里的绝对路径
- 给主脚本补上可执行权限

安装完成后，重启 Codex 或开启一个新会话，再输入：

```text
/imagegen 一只赛博朋克风格的猫，霓虹背光，2k，16:9
```

## 直接调用脚本

自然语言输入：

```bash
bash scripts/codex-imagegen.sh --raw-args "一只赛博朋克风格的猫，霓虹背光，2k，16:9"
```

自然语言输入里切到 Responses 模式：

```bash
bash scripts/codex-imagegen.sh --raw-args "一只赛博朋克风格的猫，霓虹背光，responses，1k，1:1"
```

显式参数：

```bash
bash scripts/codex-imagegen.sh \
  --prompt "一只赛博朋克风格的猫，霓虹背光" \
  --mode async \
  --size 16:9 \
  --resolution 2k
```

Responses 模式：

```bash
bash scripts/codex-imagegen.sh \
  --prompt "一只赛博朋克风格的猫，霓虹背光" \
  --mode responses \
  --size 1:1 \
  --resolution 1k
```

附加参考图：

```bash
bash scripts/codex-imagegen.sh \
  --prompt "把这张图改成水彩风格" \
  --image-url "https://example.com/source.png"
```

下载到本地文件：

```bash
bash scripts/codex-imagegen.sh \
  --raw-args "一只赛博朋克风格的猫，霓虹背光，2k，16:9" \
  --output "generated/cyberpunk-cat.png"
```

输出 JSON：

```bash
bash scripts/codex-imagegen.sh \
  --raw-args "一只赛博朋克风格的猫，霓虹背光，2k，16:9" \
  --json
```

只校验解析结果，不发请求：

```bash
bash scripts/codex-imagegen.sh \
  --raw-args "一只赛博朋克风格的猫，霓虹背光，2k，16:9" \
  --dry-run
```

## 脚本行为

- 强制使用 `bash`
- 支持 `--mode async` 和 `--mode responses`
- 默认参数：`size=1:1`、`resolution=1k`
- 支持从自然语言里提取 `mode`、`size` 和 `resolution`
- 支持 `--dry-run`，便于交付前做本地验收
- 提交前开始计时
- 提交和轮询都带重试
- 轮询间隔默认 3 秒，最多 60 次
- 成功后默认输出 markdown 图片和元信息
- 如果传了 `--output`，会顺手把图片下载到本地
- `responses` 模式默认把图片保存为本地 PNG，因为接口返回的是流式 base64，不是 URL

## 模式差异

- `async`：使用 `POST /v1/images/generations`，返回 `task_id`，再轮询 `/v1/tasks/<id>` 直到拿到图片 URL
- `responses`：使用 `POST /v1/responses`，通过 `image_generation` 工具流式返回 `partial_image_b64`，脚本会自动解码成 PNG
- `async` 更适合 slash command 稳定交付，因为最终拿到的是 URL
- `responses` 更适合追求更快的首帧反馈和做接口兼容性验证

## 基准对比

同一提示词、同一尺寸下跑两种模式：

```bash
bash scripts/benchmark-codex-imagegen.sh \
  --prompt "一只赛博朋克风格的猫，霓虹背光" \
  --size 1:1 \
  --resolution 1k
```

输出 JSON：

```bash
bash scripts/benchmark-codex-imagegen.sh \
  --prompt "一只赛博朋克风格的猫，霓虹背光" \
  --size 1:1 \
  --resolution 1k \
  --json
```

## 交付建议

如果你要把它交给别的团队成员，建议直接交付整个仓库，或者至少交付这三个文件：

- `scripts/codex-imagegen.sh`
- `scripts/benchmark-codex-imagegen.sh`
- `scripts/install-codex-imagegen.sh`
- `codex-prompts/imagegen.md`

这样他们只要执行一次安装脚本，就能在自己的 Codex 里复用 `/imagegen`。
