# NightlingAI（OllamaFloat）

macOS 菜单栏 / 悬浮球 AI 助手：支持本地 Ollama 与 OpenAI 兼容服务，流式回复、多会话历史、全局快捷键。

支持图片/文件输入（多模态）：应用会对所有服务、所有子模型探测图片/文件能力。一个服务下可以有多个模型，能力按「服务 + 模型」分别保存与勾选——只有探测确认支持的项才会在「子模型能力…」面板里显示勾选框并允许选择。聊天窗可粘贴、拖入或点 📎 选择图片与文件。图片按 base64 发给视觉模型（Ollama `images` / OpenAI `image_url`）；文本与代码类文件、PDF 在本地提取文字后拼进正文。多图可一次粘贴/选择，超限图片会等比压缩，历史消息使用缩略图渲染；会话可从菜单栏导出为 Markdown（可选把附件一起打包成 zip）。

## 环境要求

- macOS 12+
- Swift 5.9+（Xcode Command Line Tools）
- 可选：本地 [Ollama](https://ollama.com)，默认地址 `http://localhost:11434`

## 构建与运行

```bash
# 编译 Release 并组装 NightlingAI.app
./build.sh

# 只生成本目录的 bundle，不覆盖 /Applications 里的已安装版本
./build.sh --no-install

# 直接启动（优先使用 /Applications 里已安装的版本）
open NightlingAI.app
# 或双击「启动助手.command」
```

> `build.sh` 检测到 `/Applications/NightlingAI.app` 已存在时会覆盖安装，并先退出正在运行的实例；使用 `--no-install` 可跳过这一步。

## 测试

```bash
swift test

# 可选：校验内嵌聊天页 JS 语法与 Markdown 增量渲染一致性（需要 Node.js）
node scripts/test-js.js
```

覆盖范围：上下文裁剪/token 估算、配置向后兼容与校验、损坏 JSON 备份、会话后台写入/迁移、密钥文件权限、SSE/NDJSON 流解析、流式 chunk 合并、历史列表数据源。

## 数据目录

`~/Library/Application Support/OllamaFloat/`

| 文件 | 内容 |
| --- | --- |
| `sessions.json` | 多会话聊天记录 |
| `providers.json` | 自定义模型配置（不含密钥） |
| `secrets.json` | API Key（明文 JSON，权限 0600） |
| `attachments/` | 附件二进制（图片/文件），元数据记在 `sessions.json`，避免会话文件膨胀 |
| `attachments/thumbs/` | 历史消息用的缩略图缓存（按需生成，删除会话时随之清理） |
| `*.corrupt-*.json` | 读取失败时自动备份的损坏文件 |

其余界面设置（模型、上下文长度、快捷键、窗口位置等）保存在 `UserDefaults`。

## 代码结构

```
Sources/OllamaFloat/
  ChatWindowController.swift   聊天窗口、流式状态机、模型下拉、会话切换
  AttachmentProcessing.swift   附件限制、图片压缩与缩略图（纯函数）
  ModelCapabilityProbe.swift   所有模型的图片/文件能力探测与缓存
  ModelCapabilitySheet.swift   单个服务的子模型能力列表（逐模型勾选）
  AttachmentStore.swift        附件二进制与缩略图缓存
  SessionExporter.swift        会话导出（Markdown / Markdown + 附件 zip）
  ModelServiceRouter.swift     本地/自定义服务路由、模型列表缓存、上下文预算
  OllamaService.swift          Ollama NDJSON 流式接口
  OpenAICompatibleService.swift OpenAI 兼容 SSE 流式接口
  ModelConfigWindowController.swift 自定义服务配置窗口（含子模型能力探测）
  ChatHistoryStore.swift       会话持久化（后台合并写入、旧格式迁移）
  ProviderStore.swift          自定义配置持久化（进程内缓存）
  KeychainStore.swift          API Key 本地存储（0600）
  AtomicJSONFile.swift         原子读写、损坏文件备份
  LocalHTML.swift              聊天页 HTML/CSS/JS、Markdown 渲染与流式打字
  ChatContext.swift            历史裁剪与 token 预算
  ThinkMode.swift              思考模式 / 模型来源枚举（含旧设置迁移）
  StreamChunkBuffer.swift      流式 chunk 合并与迟到响应过滤
  Settings.swift               UserDefaults 设置
```

## 已知限制

- 自定义服务的图片/文件能力由应用自动探测：Ollama 读取 `/api/show` 的 `capabilities`，OpenAI 兼容服务用最小的文字对话判断文件能力，再用一张完整的 256×128 PNG 挑战图判断视觉能力——只有真正读出固定代码才算支持；模型明确回复“看不到图片”时，即使猜中代码也按不支持处理（只看 HTTP 200 会把“接受图片但看不到”的文本模型误判为支持）。
- 一个服务下的子模型列表来自服务的 `/models`（OpenAI 兼容）或 `/api/tags`（Ollama），逐个探测后按模型保存偏好；列表拉取失败时只回落到配置里的默认模型。设置窗口的「探测全部」负责拉列表并探测，「子模型能力…」面板逐行显示结果：只有探测明确支持的项才出现勾选框；未确认（网络/密钥异常）保留原有值但不可改；明确不支持的项强制关闭。内置 Ollama 的文件附件恒关闭，图片输入按模型的 `vision` 能力自动判定。
- 「探测全部」会为每个子模型发送最多 2～3 个最小请求，服务模型多时可能耗时十几秒；结果按「协议 + 地址 + 模型」缓存 30 分钟。
- 一条消息最多 6 个附件；单个文件上限 10 MB，图片原始文件上限 25 MB，长边超过 1920 或体积偏大时会自动压缩（压缩后上限 4 MB）。
- 图片以 base64 随请求发送，超大图片会明显增加请求体；附件二进制存本地磁盘，删除会话时自动清理不再引用的文件与缩略图。
- 开发版未签名、未公证；`secrets.json` 为本地明文存储（权限 0600），发布版建议改用 Keychain。
- 自定义服务的上下文长度需在「模型配置」中填写，用于发送前裁剪历史。
- 流式 Markdown 以空行/闭合代码块为界做增量渲染；最后一段仍会随打字重渲，超长单段（如超长列表）性能略降。
