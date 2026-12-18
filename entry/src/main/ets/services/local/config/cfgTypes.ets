/*
 * 本地插件 · 配置域 · 共享类型与小工具
 * wire 取值 helper（wireStr/isObj/truthyOf）；errMsg 共享自 services/ErrorText；鉴权诊断日志常量 +
 * WireAuth/CredGap/FAM_LABELS/TokenResolve/ProbeRow/DiagStep/DiagReport/HostPort 域内类型。
 * WireAuth 与 ProbeRow 经 barrel 公开；其余为域内共享（不再导出）。
 */

// 应用沙箱配置展示路径（插件为磁盘文件路径；此处对应 preferences 存储）
// i18n 化（at_cfg_path_label），调用时惰性解析
import { t } from '../../I18n';

export function configPathLabel(): string {
  return t($r('app.string.at_cfg_path_label'));
}

// ── wire 取值 helper ──

export function wireStr(v: Object | undefined): string {
  return typeof v === 'string' ? v as string : '';
}

export function isObj(v: Object | undefined): boolean {
  return v !== undefined && v !== null && typeof v === 'object' && !Array.isArray(v);
}

// Python truthy 语义（update_config 对 sglang.enabled 等键是 existing.update 直存，
// 无类型门——字符串 "false" 在 Python 为 truthy；app 侧存 boolean，按同口径归一）
export function truthyOf(v: Object | undefined): boolean {
  if (v === undefined || v === null) {
    return false;
  }
  if (typeof v === 'boolean') {
    return v as boolean;
  }
  if (typeof v === 'number') {
    return (v as number) !== 0;
  }
  if (typeof v === 'string') {
    return (v as string).length > 0;
  }
  if (Array.isArray(v)) {
    return (v as Object[]).length > 0;
  }
  return true;
}

// 鉴权诊断日志（tag=atAuth）：401/403 只记摘要——scheme + 值长度（不记凭据值），
// 附响应 Server 头（判别真网关 Caddy 还是中间设备应答）
export const AUTH_LOG_DOMAIN: number = 0xFF00;
export const AUTH_LOG_TAG: string = 'atAuth';

// 归一化 auth 块（插件 _normalize_auth：basic 需 user+pass≠'***'，bearer 需 token≠'***'）
// （导出：AtLocalSelfcheck 的 L1 探测复用同一份凭据结构）
export interface WireAuth {
  type: string;       // basic | bearer
  username: string;
  secret: string;     // basic=password / bearer=token
}

// 凭据意图检查（插件 credential_gaps）：选了覆盖凭据但凭据空、且同位置无同类型
// 旧凭据可继承 → 该条目会静默降级为无凭据（网关恒 401）——保存前拦截
export interface CredGap {
  index: number;
  type: string;
  username: string;
}

export const FAM_LABELS: Record<string, string> = {
  'matrix': 'Matrix',
  'controller': 'Controller',
  'sglang': 'SGLang',
  'gateway': 'Higress'
};

// ── controller token（插件 _sanitize_token / _resolve_controller_token 语义；
// token 归一用 AtLocalCore.sanitizeToken，与后台扫描共用同一份口径）──

export interface TokenResolve {
  token: string;
  source: string;   // config | ''（应用内无 env 注入渠道，来源只有 config）
}

// ── POST /config/test（逐地址并行探测 + 列表一致时自动重排）──

// （导出：AtLocalSelfcheck 的 L1 连通性探测与 /config/test 共用同一份实现）
export interface ProbeRow {
  url: string;
  ok: boolean;       // 网络层连通（收到 HTTP 响应即连通，401/403 也算）
  httpOk: boolean;   // 状态码 <400（才具备当选生效地址的资格）
  ms: number;        // -1 = 无测值
  detail: string;
  challenge: string; // basic | key | token | forbidden | ''
  auth: string;      // none | basic | bearer（该地址实际生效的凭据类型）
  diag?: DiagReport | null; // 分步详情（仅手动 /config/test 路径产出）
}

// ── 分步诊断（插件 v0.4.95 diagnose_target 移植口径：独立连接、逐步计时、
// 失败即停 + 客户端环境锚点）。本 SDK 无 @ohos.net.dns / RemoteCommunicationKit，
// 步骤取实际可用的三步——裸 TCP（DNS+TCP 连接，getRemoteAddress 反查解析 IP）/
// TLS 握手（同一 socket 栈带证书校验）/ HTTP 请求（net.http 全量）；
// 失败行经 classifyError 分类（含 fake-ip / TLS 中断 / DNS 失败判别）。──

export interface DiagStep {
  name: string;
  ok: boolean;
  ms: number;        // -1 = 未执行（跳过）
  detail: string;
}

export interface DiagReport {
  steps: DiagStep[];
  env: string;       // 设备/系统锚点（排障时对照放行/拦截指纹）
  at: string;        // 本地时间戳
}

export interface HostPort {
  host: string;
  port: number;
  tls: boolean;
}
