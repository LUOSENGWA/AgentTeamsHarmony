# Third-Party Notices

本文件列出本仓库中**第三方组件、第三方预构建产物与第三方/外部图标资源**及其许可与来源；
**不包含**本项目自身代码的许可声明（项目自身许可尚未在仓库中声明，由项目方另行决定）。
许可全文存放于 `third_party/licenses/`；随仓库分发的第三方文件内原有 `NOTICE`/`LICENSE` 继续保留。

核对日期：2026-12-18。核对方式：仓库文件逐项检查 + 上游公开源取原文/图标 SVG 逐字或几何比对（见各节“核对依据”）。
如果发现本文件与实际来源不符，请以实际来源并更新本文件；未能确认来源的资源单列在 §6，待项目方补充或替换。

---

## 1. OpenSSL 3.5.9（预构建静态库，arm64 + x86_64）

| 项 | 内容 |
| --- | --- |
| 组件 | OpenSSL 3.5.9（29 Sep 2026） |
| 许可 | Apache License 2.0；许可全文见 [`third_party/licenses/Apache-2.0.txt`](third_party/licenses/Apache-2.0.txt) |
| 版权 | Copyright 1998-2026 The OpenSSL Project Authors. All Rights Reserved. |
| 位置（arm64/真机） | `entry/src/main/cpp/third_party/openssl/`（`lib/libcrypto.a`、`lib/libssl.a`、`include/openssl/`、`NOTICE`、`README`） |
| 位置（x86_64/模拟器） | `entry/src/main/cpp/third_party/openssl-x86_64/`（`lib/libcrypto.a`、`lib/libssl.a`、`include/openssl/`、`NOTICE`） |
| 上游 | https://www.openssl.org/ ；源码发布 `openssl-3.5.9.tar.gz`（上游 release tarball，未打补丁） |
| 源码获取/校验 | 上游 tarball SHA-256：`603f5602e2eef00d77fbd429d34dcd5822bb301757a1bc9cdb24c670f1eb859a`（见 `openssl/README`；仓库不随源码 tarball 分发，仅随预构建静态库与头文件） |
| 构建说明 | `entry/src/main/cpp/third_party/openssl/README`、两份 `NOTICE`：含 target、工具链、`Configure` 裁剪参数、产物与头文件说明；`libcrypto.a` 版本串经 `strings` 核对为 `OpenSSL 3.5.9 29 Sep 2026` |

- 两份 `NOTICE` 均保留 OpenSSL 的版权、Apache-2.0 标识与
  “This product includes software developed by the OpenSSL Project for use in the OpenSSL Toolkit” 声明。
  两份核心字段一致、非逐字相同（x86_64 版多一段上游无 ohos target 的构建 Note）。
- 本仓库按 **Apache-2.0 §4(a)** 随附许可全文（`third_party/licenses/Apache-2.0.txt`）。
- `entry/src/main/cpp/atls_http.c`/`atls_http.h`/`napi_init.cpp` 是本项目**自研**的 HTTP/TLS 传输层与 NAPI 胶水
  （见 §5），不是 OpenSSL 的一部分；它们静态链接上述 OpenSSL 库。
- 说明：`entry/src/main/cpp/third_party/openssl/lib/libcrypto.a` 等预构建归档中的 `$compiler:` 构建横幅
  已做本机路径匿名化（等长替换，仅元数据；见 `openssl/README`），不影响许可/版本/功能。

## 2. 内置 CA 信任根 `cacert.h`

| 项 | 内容 |
| --- | --- |
| 文件 | `entry/src/main/cpp/cacert.h`（由 `entry/src/main/cpp/gen_cacert.py` 生成） |
| 内容 | 121 张根/交叉证书（2026-10-14 快照；182140 字节；sha256 `f8e981b771eed68b7441cf8a4860d9d4367d8c872f0166b4f1486843b2f9be36`） |
| 数据来源 | `/etc/ssl/certs/ca-certificates.crt`（Debian `ca-certificates` 软件包，Mozilla 打包） |
| 源许可 | Debian `ca-certificates` 的 `mozilla/certdata.txt` 为 **MPL-2.0**（Mozilla Contributors；原版权 1994-2000 Netscape Communications Corporation 等）；Debian 打包脚本等为 GPL-2+。见 Debian `ca-certificates` 的 `copyright` 文件 |
| 许可全文 | [`third_party/licenses/MPL-2.0.txt`](third_party/licenses/MPL-2.0.txt) |
| 源获取 | Debian `ca-certificates` 源码包（https://packages.debian.org/source/ca-certificates ）；证书列表来自 Mozilla NSS `mozilla/certdata.txt`（https://hg.mozilla.org/projects/nss ） |
| 再生成 | 按 `gen_cacert.py` 从 PEM bundle 生成 `ATLS_CACERT_PEM`；命令与校验见脚本头部注释 |

- `cacert.h` 是从 Debian 打包的 Mozilla 根证书 PEM bundle 生成的**派生数据文件**；本项目未修改证书内容，仅做 C 字符串编码。
- MPL-2.0 是文件级 copyleft：本项目随附 MPL-2.0 全文、注明来源，并提供 `gen_cacert.py` + 输入 bundle 的再生成方式
  以获取对应源数据；如项目方合规要求更严格，可改为运行时使用系统 CA 或单独分发源 bundle（当前设计为固定内置信任根，见 `atls_http.c` 头注释）。
- `entry/src/main/cpp/gen_cacert.py` 为本项目自写脚本（无第三方代码）。

## 3. `entry/src/main/ets/vendor/markdown`（HMarkdown v3.0.0，含 marked）

| 项 | 内容 |
| --- | --- |
| 组件 | HMarkdown（`@lidary/markdown`）v3.0.0；来源 https://github.com/lidary-byte/HMarkdown |
| 许可 | MIT；版权 `Copyright (c) 2024 lidary-byte`；许可全文见 [`entry/src/main/ets/vendor/markdown/LICENSE`](entry/src/main/ets/vendor/markdown/LICENSE) |
| 状态 | **vendored 源码（未作为独立 ohpm 包安装）**；仓库内为修改版（见下） |
| 底层 | 基于 **marked**（https://github.com/markedjs/marked ，MIT：`Copyright (c) 2018+, MarkedJS`、`Copyright (c) 2011-2018, Christopher Jeffrey`）；上游 marked 的 `LICENSE` 同时含 Marked 的 MIT 与 Markdown（John Gruber，BSD 风格）许可声明。原文见 [`third_party/licenses/MIT-marked.txt`](third_party/licenses/MIT-marked.txt) |
| 本地修改（按 `git log` 与文件头） | `28eb621` 主列表 `Repeat` 与表格/代码 `ForEach` 补内容派生键（修复流式整树重建/复用节点内容冻结）；`cf0270e` 清理未用 import；`3e15ea5` copy 改用 `UIContext`；`Markdown.ets`/`utils.ets` 增加函数成员检测、`parseMarkdownSync` 主线程回退与解析序号保护；`formula_hybrid` 为本地占位实现（见 §5）；`extensions` 数组拷贝修复（`utils.ets` 复制数组后再追加内置扩展）；移除未使用的 `@cangjie-tpc/formula_hybrid` 依赖声明（实际使用本地 `vendor/formula_hybrid` 占位，见 §5）；另以 git 历史为准 |
| 图标 | `vendor/markdown/src/main/resources/base/media/ic_copy.svg` 为 GitHub Octicons `copy` 图标（MIT，见 §4） |

- 本项目保留 HMarkdown 的 MIT 许可与版权声明，并在此补充 marked（及 Markdown）许可原文；HMarkdown 是 MIT 许可，允许修改与再分发。
- `vendor/markdown/oh-package.json5` 仍声明 `@cangjie-tpc/formula_hybrid`，但本仓库不引入该外部包（`vendor/formula_hybrid/Index.ets` 为自写占位）；
  该声明当前未使用，建议清理或加注（另行处理，不在本 NOTICE 范围内）。

## 4. 图标与品牌资源

仓库内 tracked 的 SVG 共 56 个：`entry/src/main/resources/base/media/` 55 个 + vendor markdown 的 `ic_copy.svg` 1 个。
图标为**混合来源**，经公开源核对分类如下；许可全文在 `third_party/licenses/`。

### 4.1 Google Material Icons（Apache-2.0）

- 来源：https://github.com/google/material-design-icons （Apache License 2.0）。
- 核对依据：与上游 `materialicons/24px.svg` 路径/坐标比对：
  - `gear.svg` ↔ `action/settings`（路径一致，仅空白/换行归一化）；
  - `home.svg` ↔ `action/home`（路径一致）；
  - `bell.svg` ↔ `social/notifications`（源路径高度一致，个别坐标小数有版本差异，如 `0.9`/`0.89`、`1.63`/`1.64`，属同源 Material Icons 变体）。
- 许可：Apache-2.0，见 [`third_party/licenses/Apache-2.0.txt`](third_party/licenses/Apache-2.0.txt)。

### 4.2 Material Design Icons / Pictogrammers（图标 Apache-2.0）

- 来源：https://github.com/Templarian/MaterialDesign （Material Design Icons / `@mdi/svg`；图标为 Apache-2.0；Pictogrammers 许可说明见
  [`third_party/licenses/Pictogrammers-Free-License.txt`](third_party/licenses/Pictogrammers-Free-License.txt)）。
- 核对依据：`pin.svg` 的完整 path 与 `mdi:pin`
  （`M16,12V4H17V2H7V4H8V12L6,14V16H11.2V22H12.8V16H18V14L16,12Z`）逐字一致。
- 许可：Apache-2.0，见 [`third_party/licenses/Apache-2.0.txt`](third_party/licenses/Apache-2.0.txt)。

### 4.3 Lucide + Feather（ISC / MIT）

- 大量图标名与 **Lucide**（https://github.com/lucide-icons/lucide ，ISC）图标同名（43/55 个文件名将 `_` 替换为 `-` 后存在于 Lucide 0.400.0），
  其中 26 个同时存在于 **Feather**（https://github.com/feathericons/feather ，MIT）；图标形态为描边图标转填充轮廓的派生形式。
  在 55 个 entry 图标中：已单列/明确归入其他来源的有 `gear`/`home`/`bell`（Google Material Icons）、`pin`（MDI）、`ic_copy`（Octicons）、
  `ATlogo_only`/`millforge_logo`（品牌）与 7 个未确认自绘（见 §4.5）；其余 41 个（含 `star`）按 Lucide/Feather 系处理。
- 核对依据（抽样）：
  - `star.svg`：path `M12 2l3.09 6.26L22 9.27l-5 4.87 1.18 6.88L12 17.77l-6.18 3.25L7 14.14 2 9.27l6.91-1.01L12 2z`
    与 Feather `icons/star.svg` 的 polygon 顶点逐点一致（由 `<polygon>` 转为 `<path>`）；
  - `check.svg`、`pause.svg`、`history.svg`、`user.svg`、`trash_2.svg`、`square_pen.svg` 等与 Lucide/Feather 同名图标的
    描边几何/圆角端点一致（描边转填充后的轮廓）；
  - 典型同名：`trash_2` ↔ `trash-2`、`square_pen` ↔ `square-pen`、`shield_check` ↔ `shield-check`、
    `triangle_alert` ↔ `triangle-alert`、`users_round` ↔ `users-round`、`circle_check`/`circle_x`/`circle_dot` ↔ `circle-check`/`circle-x`/`circle-dot`、
    `layout_grid` ↔ `layout-grid`、`message_square`/`message_circle` ↔ `message-square`/`message-circle`、
    `file_text` ↔ `file-text`、`folder_open` ↔ `folder-open`、`refresh_cw` ↔ `refresh-cw`、`book_open` ↔ `book-open` 等。
- 许可：
  - Lucide：**ISC License**，`Copyright (c) 2026 Lucide Icons and Contributors`，全文见 [`third_party/licenses/ISC-Lucide.txt`](third_party/licenses/ISC-Lucide.txt)
    （该文件同时列出 Lucide 中源自 Feather 的图标及其 MIT 条款）；
  - Feather：**MIT**，`Copyright (c) 2013-present Cole Bemis`，全文见 [`third_party/licenses/MIT-Feather.txt`](third_party/licenses/MIT-Feather.txt)。
- 说明：仓库未记录图标抓取时的 Lucide/Feather 具体版本，无法逐字锁定到某一 release；按名称/几何核对归入 Lucide/Feather 系。
  若后续逐项确认某些来自其他图标集，请更新本节与许可文件。

### 4.4 GitHub Octicons（MIT）

- `entry/src/main/resources/base/media/ic_copy.svg` 与 `vendor/markdown/src/main/resources/base/media/ic_copy.svg`：
  内容含 `class="octicon octicon-copy js-clipboard-copy-icon"`，为 GitHub Octicons `copy`（16×16）。
- 来源：https://github.com/primer/octicons ；许可：MIT，`Copyright (c) 2026 GitHub Inc.`，全文见
  [`third_party/licenses/MIT-Octicons.txt`](third_party/licenses/MIT-Octicons.txt)。

### 4.5 项目自绘 / 设计资源（含鸿蒙风格系统图标）

以下文件未能在上述公开图标集中逐字匹配；**按项目方确认，属鸿蒙风格图标 / 项目自绘素材，可在本鸿蒙应用内自由使用**
（HarmonyOS Symbol 是系统内置图标资源库，官方 `SymbolGlyph($r('sys.symbol.*'))` 即直接引用系统预置符号；
见官方文档《HarmonyOS Symbol》`https://developer.huawei.com/consumer/cn/doc/design-guides/system-icons-0000001929854962`
与《图标小符号 (SymbolGlyph/SymbolSpan)》；这些图标不附带第三方许可署名要求）：

- `entry/src/main/resources/base/media/`（7 个，名称均为用途通用词；如需替换可直接换成 §4.3 的 Lucide/Feather 同名图标，
  或改为 `SymbolGlyph($r('sys.symbol.*'))` 使用系统预置符号）：
  - `at_thread.svg` —— 讨论串/会话气泡（带尾角的圆角气泡，内两条横线），24×24；
  - `exclamation.svg` —— 圆形感叹号（提示/警告），24×24；
  - `ic_view_list.svg` —— 列表视图（3 圆点 + 3 横条），24×24；
  - `ic_view_tree.svg` —— 树形/层级视图（节点 + 连线），24×24；
  - `icon_add_file.svg` —— 添加文件（文档 + 加号），24×24；
  - `icon_card_more.svg` —— 卡片「更多」三点（⋯），18×18；
  - `magnifyingglass.svg` —— 放大镜（搜索），24×24。
  其中 `magnifyingglass` 与 HarmonyOS Symbol 同名（`sys.symbol.magnifyingglass`）；`ic_view_list`/`ic_view_tree`
  为同风格自绘（由既有 ListIcon/TreeIcon 几何转填充色）；其余为同风格自绘/设计素材。
- 品牌资源（**项目方已确认可用**）：`ATlogo_only.svg`（AgentTeams logo）；`millforge_logo.svg`（含 RDF 元数据
  `<dc:title>千锻 MILLFORGE</dc:title>`，Inkscape 生成，属项目品牌/合作方素材）。
- 除 §4.1–§4.4 与上述文件外的其余图标（41 个，含 `star`）：按 Lucide/Feather 同名/同系处理；
  仓库无逐文件来源记录，如项目方掌握确切来源，请补充。

> 提醒：若这些“未确认”图标实际来自其他第三方图标集（例如 Iconfont/其他设计库），需按该来源补充许可与署名，
> 或替换为上述已确认许可的图标；本文件不声称覆盖未知来源。

## 5. 自有组件与其它资源

- **`libatls.so` 原生传输层**：`entry/src/main/cpp/atls_http.c`、`atls_http.h`、`napi_init.cpp`、`CMakeLists.txt`
  为本项目**自研**（文件头注明“自研 HTTP/TLS 传输层”）；仅链接 OpenSSL 静态库（§1）与系统 `libace_napi.z.so`。
  `entry/src/main/cpp/types/libatls/` 为其 NAPI 类型声明与本地包元数据。源码随仓库分发，构建产物 `libatls.so` 不入库。
- **`entry/src/main/ets/vendor/formula_hybrid/Index.ets`**：本项目自写的最小占位实现（不引入 `@cangjie-tpc/formula_hybrid`）。
- **`entry/src/main/ets/entrybackupability/EntryBackupAbility.ets`**：DevEco Studio 模板文件，文件头保留
  `Copyright (c) 2026 Huawei Device Co., Ltd.` 与 Apache-2.0 声明；Apache-2.0 全文见
  [`third_party/licenses/Apache-2.0.txt`](third_party/licenses/Apache-2.0.txt)。
- **字体**：仓库未包含任何 `.ttf/.otf/.woff/.woff2` 字体文件；应用使用系统字体，无随包字体许可问题。
- **开发依赖（不随 HAP 分发）**：根 `oh-package.json5` 的 `devDependencies` 为 `@ohos/hypium@1.0.25` 与
  `@ohos/hamock@1.0.0`（均为 Apache-2.0；仅本地测试用，`oh_modules/` 不入库、不进入 HAP，`entry/src` 下当前无测试源码）。
- **无遥测/统计 SDK**：运行时代码未发现第三方分析/上报 SDK 或硬编码外部上报地址（仅用户配置的服务器地址）。
- **`EntryBackupAbility` 的备份/恢复**：`onBackup`/`onRestore` 为空实现；`backup_config.json` 设 `allowToBackupRestore: false`（不参与系统备份/克隆/迁移；换机迁移用应用内导出 v4 密文信封）。
- **未包含**：本项目自身代码的许可声明（见文件开头）；根 `LICENSE` 待项目方决定后另行添加。

---

## 6. 待项目方确认 / 后续处理

1. **项目自身许可**：仓库尚无根 `LICENSE`；公开仓在无许可声明时默认保留所有权利。是否开源、选择何种许可（需与上游
   QwenPaw/QwenPawHarmony 的许可兼容）由项目方决定。
2. **§4.5 图标**：品牌资源 `ATlogo_only`、`millforge_logo`（千锻 MILLFORGE）与 7 个鸿蒙风格/自绘图标
   （`at_thread`/`exclamation`/`ic_view_list`/`ic_view_tree`/`icon_add_file`/`icon_card_more`/`magnifyingglass`）
   项目方已确认可用（鸿蒙风格/自绘素材，无需第三方许可署名）；如需统一为系统符号可改用 `SymbolGlyph($r('sys.symbol.*'))`。
3. **CA bundle**：`cacert.h` 快照（2026-10-14，Debian `ca-certificates`）随系统 CA 轮换可能过期；按 `README`/`gen_cacert.py` 流程更新即可。
4. **`vendor/markdown/oh-package.json5`**：未使用的 `@cangjie-tpc/formula_hybrid` 依赖声明已移除（实际使用本地 `vendor/formula_hybrid` 占位；不影响本 NOTICE）。
5. **`EntryBackupAbility.ets` 模板头**：如项目方不希望保留 Huawei 模板版权头，可按 DevEco 模板要求确认后处理（本文件按现状保留并署名）。
6. **备份策略（已定）**：`allowToBackupRestore: false`（关闭系统备份/迁移）；换机用导出 v4 密文信封。
7. **应用内开源许可页（已做）**：`设置 → 关于 → 开源许可`（rawfile 文本由 `scripts/gen-licenses.mjs` 从本文件与 `third_party/licenses/` 生成）；隐私政策页暂不做（项目方决定先不做 in-app）。

---

## 7. 许可文件索引

| 文件 | 适用 | 来源/核对 |
| --- | --- | --- |
| [`third_party/licenses/Apache-2.0.txt`](third_party/licenses/Apache-2.0.txt) | OpenSSL、Google Material Icons、Material Design Icons/Pictogrammers、EntryBackupAbility 模板 | 本机 `/usr/share/common-licenses/Apache-2.0`（Debian 标准文本；与 Google Material Icons 上游 LICENSE 内容一致，去尾部换行/URL 细节差异）；sha256 `cfc7749b…` |
| [`third_party/licenses/MPL-2.0.txt`](third_party/licenses/MPL-2.0.txt) | 内置 Mozilla 根证书 `cacert.h` | 本机 `/usr/share/common-licenses/MPL-2.0`；sha256 `fab3dd6b…` |
| [`third_party/licenses/MIT-marked.txt`](third_party/licenses/MIT-marked.txt) | marked（及 Markdown） | 上游 https://raw.githubusercontent.com/markedjs/marked/master/LICENSE （2026-12-18 取；含 Marked MIT + Markdown 许可）；sha256 `8e3a3f82…` |
| [`third_party/licenses/ISC-Lucide.txt`](third_party/licenses/ISC-Lucide.txt) | Lucide 图标（含 Feather 衍生 MIT 列表） | 上游 https://raw.githubusercontent.com/lucide-icons/lucide/main/LICENSE ；sha256 `b495047b…` |
| [`third_party/licenses/MIT-Feather.txt`](third_party/licenses/MIT-Feather.txt) | Feather 图标（如 `star.svg`） | 上游 https://raw.githubusercontent.com/feathericons/feather/master/LICENSE ；sha256 `308028e9…` |
| [`third_party/licenses/MIT-Octicons.txt`](third_party/licenses/MIT-Octicons.txt) | GitHub Octicons（`ic_copy.svg`） | 上游 https://raw.githubusercontent.com/primer/octicons/main/LICENSE ；sha256 `da259c8b…` |
| [`third_party/licenses/Pictogrammers-Free-License.txt`](third_party/licenses/Pictogrammers-Free-License.txt) | Material Design Icons / Pictogrammers 图标许可说明 | 上游 https://raw.githubusercontent.com/Templarian/MaterialDesign/master/LICENSE ；sha256 `3bae6305…` |
| [`entry/src/main/ets/vendor/markdown/LICENSE`](entry/src/main/ets/vendor/markdown/LICENSE) | HMarkdown v3.0.0（MIT） | 随 vendor 目录保留（Copyright (c) 2024 lidary-byte） |
| `entry/src/main/cpp/third_party/openssl{,-x86_64}/NOTICE` | OpenSSL 版权/构建/许可标识 | 仓库原有 |
