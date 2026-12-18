# AgentTeams 鸿蒙客户端

AgentTeams 的原生鸿蒙客户端（ArkTS / ArkUI，Stage 模型）。连接已有的 AgentTeams 服务，用 Matrix 账号登录，在 HarmonyOS 设备上使用团队聊天、工作流与日常管理。

Native HarmonyOS client for AgentTeams — connect to an existing AgentTeams deployment and work with teams, chat, workflows and artifacts.

- 版本：**0.5.1 beta1**（versionCode `1000121`）
- 应用包名：`io.agentscope.agentteams.hmos`
- 本仓库只含客户端；服务端、Agent 运行内核与任务调度不在其中。

## 功能

- **连接与账号**：统一入口（填一个地址，自动派生 Controller / Matrix / 模型网关）或分地址高级配置；Matrix 账号登录；多账号保存与一键切换。
- **聊天**：房间列表与房间页、话题线程、@ 提及、审批卡、消息搜索、成员与房间详情。
- **工作流**：项目看板与拓扑、任务详情、产物。
- **团队与管理**：团队 / Worker / 人员管理、模型网关、技能中心、知识库、个人文件、运维与审计。
- **自检**：L0–L4 分层自检（本地环境 / 连通性 / 认证与 API / 房间实连 / 端到端）。
- **其他**：中文 / English 双语；主题色与深浅色切换；凭据存系统安全存储；配置导出为加密信封（v4）。

## 快速开始

前置：HarmonyOS 命令行工具（hvigor / codelinter / hdc）与 JDK 21。

`build-profile.json5` 含本机签名材料，不入库；从模板复制并填入自己的签名：

```bash
cp build-profile.example.json5 build-profile.json5
bash scripts/build-gate.sh                 # 构建 + codelinter + 仓内自测
# 产物：entry/build/<product>/outputs/default/entry-default-signed.hap
bash scripts/dev-install.sh <hdc-target>   # 可选：构建 → 安装 → 版本校验
```

## 目录结构

```
AppScope/                应用配置（包名 / 版本 / 图标）
entry/src/main/
  ets/                   ArkTS 源码：pages / components / services / theme / vendor
  resources/             图标、字符串（base + en）、路由表、rawfile（许可文本）
  cpp/                   原生传输层（libatls.so）与 OpenSSL 预构建静态库
scripts/                 build-gate.sh、dev-install.sh、selftest/
third_party/licenses/    第三方许可全文
```

## 第三方组件与许可

第三方组件、图标 / 品牌资源与许可全文见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)；应用内「设置 → 关于 → 开源许可」也可查看。

本仓库尚未声明自身开源许可（根 `LICENSE` 待定）。

## 已知局限

- release 签名与上架流程未做（当前走调试签名）；无 CI，构建与自测在本地 `scripts/build-gate.sh` 完成。
- 个人文件同步默认写应用沙箱；公共「文档 / AgentTeams」同步仅在平板 / 2in1 等支持设备可用，在「同步设置 → 同步目录」开启（受限权限，发布前需补 ACL/Profile）；手机端不支持。
- 系统备份 / 迁移默认关闭（`allowToBackupRestore=false`）；换机请用应用内「配置导出（v4 密文信封）→ 新机导入」。
- 应用内隐私政策页待补；部分功能目前仅源码级 / mock 级验证，真机端到端仍在补。
- 任务写操作（只读状态与取消之外的写动作）与独立任务页签尚未并入当前构建。
