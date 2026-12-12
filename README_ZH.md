# KO Reeder (`koreeder.koplugin`)

[English](./README.md) | 简体中文

一款极简、类 Reeder 风格的 **KOReader** **Miniflux** RSS 客户端插件（支持 Kindle、Kobo、Android、PocketBook）。

专为墨水屏设计：把订阅抓取、全文抽取与图片代理这些重活交给自建的 **Miniflux** 服务端，让电子书只做最轻量的本地缓存与极简排版，并与 **iOS Reeder**（通过 Miniflux Google Reader API）保持三端双向同步。

---

## 核心特性

- **Reeder 风格一级分类首页**：顶部智能视图（**未读** / **星标** / **全部**）+ Miniflux 文件夹分类列表（默认开启**隐藏空夹**）。点击进入分类文章，长按可展开单订阅源或一键整夹标已读。
- **极简墨水屏列表 & `● / ○` 未读过滤圆点**：标题严格左对齐（未读纯黑加粗、已读细体浅灰），支持可选 1 行纯文本摘要；底栏内置 Reeder 同款 **`● / ○`** 圆点，任意分类或订阅源内一键切换「仅未读 / 全部」。
- **按时间窗口同步 & 三层墨水屏存储**：支持按时间范围同步（**近 7 天 / 14 天 / 30 天 / 90 天 / 全部**，分页拉取最高 1,000 篇），底层采用三层分离存储：
  - `cache_index.lua`：纯元数据索引（1,000 篇也能毫秒级打开首页）
  - `bodies/<id>.html`：单篇正文独立落盘，点开才懒加载，同步时自动清理孤儿文件
  - `cache_state.lua`：`< 2 KB` 已读/星标覆盖与离线待同步队列，点击秒写盘不卡顿
- **在线即推 + 离线队列双向同步**：
  - Wi-Fi 已连接时，点星标、切已读或退出正文会静默即时回写 Miniflux，iPhone Reeder 立刻联动；
  - 断网离线阅读绝不弹窗强开 Wi-Fi，所有操作记录本地队列，下次连网点同步自动回写。
- **实体翻页键 & 到底自动切下一篇**：原生适配侧边实体翻页键（如 Kindle Voyage 压感键）、点屏与上下滑；读到文章最后一页再翻一页，自动进入下一篇未读并本地记已读。
- **正文内快捷排版（`Aa`）& 真自定义字体**：实时调节字号（`14–36`）、行距（`1.25–2.05`），自动扫描 `/koreader/fonts/` 下的全部 `.ttf / .otf / .ttc` 字体（如霞鹜文楷、思源宋体），通过 `@font-face` 注入 MuPDF 真正生效，且调排版或点星标**绝不跳回第 1 页**。
- **一键原生阅读器打开（📖）**：长文或外文一键导出带本地缓存图的独立 `.html` 并交给 KOReader 原生 crengine 打开，直接使用离线词典划词、划重点和 AI 助手；关闭文档后自动恢复回到 KO Reeder 原分类和页码。
- **离线图片缓存与墨水屏护栏**：同步时自动预缓存最新未读文章配图（单图 `2 MB` 上限、图片魔数校验防 403/HTML、跳过追踪像素、7 天 / `40 MB` LRU 自动清理），完美配合 Miniflux `MEDIA_PROXY_MODE=all`。
- **内置国际化**：支持 **自动（跟随 KOReader 语言）/ 中文 / English**，设置页实时切换。

---

## 安装方法

1. 从 [Releases](https://github.com/xiaoshuaie/koreeder.koplugin/releases) 下载最新 `koreeder.koplugin.zip`，解压出 `koreeder.koplugin` 文件夹放入 KOReader 插件目录：
   - **Kindle**：`/mnt/us/koreader/plugins/koreeder.koplugin`
   - **Kobo**：`.adds/koreader/plugins/koreeder.koplugin`
   - **Android**：`/sdcard/koreader/plugins/koreeder.koplugin`
   - **PocketBook**：`applications/koreader/plugins/koreeder.koplugin`
2. 重启 KOReader。
3. 在顶部菜单 **搜索 → KO Reeder** 打开，或在 **手势管理器 / 快捷菜单** 中绑定 **`KO Reeder (Miniflux)`**（`open_koreeder`）以便一键呼出。
4. 首次打开自动弹出服务器设置页，填入你的 Miniflux 地址与账号密码（或 API Token），点击 **测试并保存** 即可开始同步。

---

## 配置说明

在首页点左上角 **`☰ → 服务器`**（首次启动会自动弹出）：

| 配置项 | 是否必填 | 说明 |
| :--- | :---: | :--- |
| **主服务器地址** | 必填 | Miniflux 服务地址（如 `https://miniflux.example.com` 或内网 `http://192.168.1.10:8080`）。 |
| **备用地址** | 可选（点「高级」） | 收纳在 **高级** 设置里，**默认留空即可**；仅在需要主/备地址切换时填写。 |
| **用户名 / 密码** | 二选一 | Miniflux 登录账号与密码（如使用 API Token 可留空）。 |
| **API Token** | 二选一 | Miniflux 后台生成的 `X-Auth-Token`（推荐，填写后优先于用户名密码）。 |

所有配置仅保存在设备本地的 `<koreader 数据目录>/koreeder/config.lua`。

---

## 标准 Miniflux 兼容性与可选服务端增强

**KO Reeder 完全兼容原生未修改的官方 Miniflux v2，开箱即用。** 所有核心能力（增量滑动队列同步、文件夹/订阅源浏览、离线缓存、已读/未读/星标双向同步、抓取全文、内建速览与 KOReader 原生阅读器、自定义字体、图片缓存、多选批量归档）均**无需**对 Miniflux 做任何魔改。

针对进阶自托管用户，以下服务端增强均为**可选的渐进增强**，标准 Miniflux 环境下会自动优雅降级：

| 增强能力 | 标准官方 Miniflux（默认） | 配合可选服务端增强 |
| :--- | :--- | :--- |
| **双语阅读与秒切**（`双语对照` / `仅看中文` / `仅看原文`） | 无影响，按普通单语文章正常渲染。 | 若服务端预翻译脚本（如本地 Ollama/LLM）生成了 `class="ko-en"` 与 `class="ko-zh"` 段落，插件自动启用墨水屏双语排版并支持阅读页三档秒切。 |
| **归档 / 未读完跳过区分**（多选归档或未读满 100% 退出） | 附带的 `X-KOReeder-Action: skip` 请求头会被官方 Miniflux 安全忽略，文章正常标记为 `read`。 | 若 Miniflux 服务端识别 `X-KOReeder-Action: skip`，可额外打上 `koreeder:skipped` 标签，用于区分「真正读完感兴趣」与「扫标题归档跳过」。 |
| **屏蔽噪音源**（`Hide entries globally`） | Miniflux v2 原生支持（请求带 `globally_visible=true`），在后台勾选「全局隐藏」的源自动不参与 Kindle 同步。 | — |
| **图片代理防裂图**（`MEDIA_PROXY_MODE=all`） | 直接从原站拉图，正常可用。 | 由 Miniflux 统一代拉图片并绕过防盗链，墨水屏图片加载更稳。 |

### 推荐配合 Miniflux 的最佳实践

- **与 iPhone Reeder 双向同步**：在 Reeder 中选择 **Reader（Self-hosted, Google Reader API）**，服务器地址填 Miniflux 根路径（如 `https://miniflux.example.com`，不要加 `/greader.php`）。
- **摘要源自动抓全文**：在 Miniflux 中为仅输出摘要的订阅源开启「抓取原始内容（`crawler = true`）」；偶发摘要文章也可在 KO Reeder 正文页点 **`☰ → 抓取全文`** 现场补全。
- **图片代理防裂图**：在 Miniflux 配置中开启 `MEDIA_PROXY_MODE=all` 与 `MEDIA_PROXY_RESOURCE_TYPES=image`，由服务端统一代拉图片并处理防盗链。

---

## 开发与自动化测试

仓库内置零依赖 LuaJIT 自动化测试套件：

```bash
luajit tests/run_tests.lua
```

完整的端到端交互连贯性与真机验收清单见 [QA_CHECKLIST.md](./QA_CHECKLIST.md)。

## 开源协议

[MIT](./LICENSE)
