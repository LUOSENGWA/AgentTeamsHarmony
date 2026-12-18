/*
 * 团队域 · 频道接入
 * QwenPaw 频道代理端点：配置读写/健康/重启/冲突检查/二维码授权 + 表单行装配与
 * schema 合并纯函数 + 频道中文标签。
 */
import { http } from '@kit.NetworkKit';
import { doAtRequest, okOf, jsonOf, AtRequestError } from '../ConnectionService';
import { AtConnection } from '../ConnectionStore';
import { objOf, strOf, boolOf } from '../JsonUtil';
import { t } from '../I18n';
import { AT_CTRL } from './teamTypes';
// ── 频道接入（QwenPaw 频道代理端点；Web components/WorkerChannels.tsx 761 行 +
// api/domains/worker.ts L35-160 移植；参照源只读）─────────────────────
// base = /workers/{name}/channels（Controller 通用代理白名单路径）
// GET   base                 → 全部频道配置 {channel: config}
//                                （404 = Controller < 频道端点合并版本或无 Worker 访问权 → 版本门）
// GET   base/schemas         → 插件频道 config_fields 元数据 {channel: schema}
//                                （内置频道无条目 → 通用 KV 编辑器兜底）
// GET   base/{ch}            → 单频道配置（编辑前读最新现值 + 写后读回校验）
// PUT  base/{ch}             body = 全量频道配置（官方 PUT 语义 = 全量替换；热加载）
// GET   base/{ch}/health     → 健康记录（读回 .healthy，缺省 true）
// POST base/{ch}/restart     → channel manager stop/start
// POST base/{ch}/conflict-check body = 配置 → {conflict|has_conflict|conflicts[]}（保存前必查）
// GET  base/{ch}/qrcode      → {qrcode_img: base64 PNG, poll_token}（404 = 频道不支持）
// GET  base/{ch}/qrcode/status?token= → {status, credentials}（credentials 非空 = 成功 → 回填表单）
// 错误判别复用本文件口径：非 2xx 抛 AtRequestError('HTTP {code}')，调用方经 httpStatusOf 取状态码。

export class WorkerChannelConfig {
  enabled: boolean = false;
  bot_prefix: string = '';
  isBuiltin: boolean = false;
  // 频道特有字段（自由键值；可能含凭据——表单策略照抄参照「不脱敏」，永不写日志）
  fields: Record<string, Object> = {};
}

export class WorkerChannelEntry {
  key: string = '';
  cfg: WorkerChannelConfig = new WorkerChannelConfig();
}

export class ChannelSchemaField {
  key: string = '';
  name: string = '';
  label: string = '';
  description: string = '';
  type: string = '';
  defaultValue: string = '';
  secret: boolean = false;
  placeholder: string = '';
}

export class ChannelSchema {
  label: string = '';
  description: string = '';
  pluginId: string = '';
  configFields: ChannelSchemaField[] = [];
}

export class ChannelQrcode {
  qrcodeImg: string = '';
  pollToken: string = '';
}

export class ChannelQrcodeStatus {
  status: string = '';
  credentials: Record<string, Object> | null = null;
}

// 频道表单可编辑行（Web FieldRow + schema 元数据合并；value 统一字符串显示——
// bool 存 'true'/'false'、number 字符串化；build 时按 type 还原 wire 类型）
export class ChannelFieldRow {
  key: string = '';
  value: string = '';
  type: string = 'string'; // 'bool' | 'number' | 'string'
  secret: boolean = false;
  removed: boolean = false;
  label: string = '';
  placeholder: string = '';
  description: string = '';
}

// 频道显示名（Web CHANNEL_LABELS_ZH 18 项映射照抄；未知频道 = 分段首字母大写兜底）。
// 8 项中文名（dingtalk/feishu/wecom/wechat/console/xiaoyi/yuanbao/voice）改运行时
// i18n 键取串（at_chan_name_*，channelLabel() 调用期求值——频道面板为页面按需加载，
// initI18n 已注入）；频道 id（key）仍是 wire 值，不参与回传匹配，仅展示文案本地化。
// 其余 10 项为品牌 ASCII，保留静态表。ArkTS 禁无类型对象字面量 → 显式逐键赋值。
const CHANNEL_LABELS_ASCII: Record<string, string> = {};
CHANNEL_LABELS_ASCII['qq'] = 'QQ';
CHANNEL_LABELS_ASCII['matrix'] = 'Matrix';
CHANNEL_LABELS_ASCII['discord'] = 'Discord';
CHANNEL_LABELS_ASCII['telegram'] = 'Telegram';
CHANNEL_LABELS_ASCII['slack'] = 'Slack';
CHANNEL_LABELS_ASCII['onebot'] = 'OneBot';
CHANNEL_LABELS_ASCII['mqtt'] = 'MQTT';
CHANNEL_LABELS_ASCII['sip'] = 'SIP';
CHANNEL_LABELS_ASCII['imessage'] = 'iMessage';
CHANNEL_LABELS_ASCII['mattermost'] = 'Mattermost';

/** 频道显示名（按当前 locale 取串；zh 侧与迁移前逐字一致）。 */
export function channelLabel(key: string): string {
  switch (key) {
    case 'dingtalk':
      return t($r('app.string.at_chan_name_dingtalk'));
    case 'feishu':
      return t($r('app.string.at_chan_name_feishu'));
    case 'wecom':
      return t($r('app.string.at_chan_name_wecom'));
    case 'wechat':
      return t($r('app.string.at_chan_name_wechat'));
    case 'console':
      return t($r('app.string.at_chan_name_console'));
    case 'xiaoyi':
      return t($r('app.string.at_chan_name_xiaoyi'));
    case 'yuanbao':
      return t($r('app.string.at_chan_name_yuanbao'));
    case 'voice':
      return t($r('app.string.at_chan_name_voice'));
    default:
      break;
  }
  const known: string = CHANNEL_LABELS_ASCII[key];
  if (known !== undefined) {
    return known;
  }
  // 未知频道兜底：下划线/连字符分段、段首大写（Web cap 同款）
  let out: string = '';
  let capNext: boolean = true;
  for (let i = 0; i < key.length; i++) {
    const ch: string = key.charAt(i);
    if (ch === '_' || ch === '-') {
      out += ' ';
      capNext = true;
    } else if (capNext) {
      out += ch.toUpperCase();
      capNext = false;
    } else {
      out += ch;
    }
  }
  return out;
}

// 凭据类键名（Web isSecretKey 正则等价：忽略大小写子串匹配；密码框回显控制）
export function isSecretKey(key: string): boolean {
  const k: string = key.toLowerCase();
  const marks: string[] = ['token', 'secret', 'password', 'passwd', 'apikey', 'api_key',
    'appkey', 'app_secret', 'appsecret', 'credential', 'authorization'];
  for (const m of marks) {
    if (k.indexOf(m) >= 0) {
      return true;
    }
  }
  return false;
}

// 配置值类型推断（Web inferType 同款）：bool / number / string
export function channelInferType(v: Object): string {
  if (typeof v === 'boolean') {
    return 'bool';
  }
  if (typeof v === 'number') {
    return 'number';
  }
  return 'string';
}

// 值 → 显示字符串（非标量 = 空串，KV 编辑器不展示对象值）
export function channelValueToString(v: Object): string {
  if (typeof v === 'string') {
    return v as string;
  }
  if (typeof v === 'number' || typeof v === 'boolean') {
    return `${v}`;
  }
  return '';
}

// 已知频道字段专属标签（Web FIELD_LABELS：布尔开关必须有语义化名字，否则用户不敢动）
export function channelFieldLabel(key: string): string {
  if (key === 'share_session_in_group') {
    return t($r('app.string.at_chan_field_share_session'));
  }
  if (key === 'show_thinking') {
    return t($r('app.string.at_chan_field_show_thinking'));
  }
  if (key === 'show_tool_calls') {
    return t($r('app.string.at_chan_field_show_tool_calls'));
  }
  if (key === 'show_tool_results') {
    return t($r('app.string.at_chan_field_show_tool_results'));
  }
  return key;
}

// 逐频道隐藏键（Web CHANNEL_HIDDEN_KEYS 同表：wechat = Console 抽屉不暴露的
// 框架内部字段）。隐藏 = 编辑器不出行（configToRows 跳过）+ schema 元数据补行
// 同样跳过（mergeSchema）→ 全量 PUT 自然不回写这些键（buildConfig 只序列化
// 活行，Web 同款口径）
const WECHAT_HIDDEN_KEYS: string[] = [
  'base_url', 'dm_policy', 'group_policy', 'allow_from',
  'deny_message', 'dm_disabled', 'group_disabled'
];

export function channelHiddenKey(channel: string, key: string): boolean {
  if (channel.length === 0) {
    return false;
  }
  return channel === 'wechat' && WECHAT_HIDDEN_KEYS.indexOf(key) >= 0;
}

// 字段说明（Web FIELD_TIPS 同文；App 无悬停 → 字段下方说明行渲染，
// channelMergeSchema 末段回填到行 description）
export function channelFieldTip(key: string): string {
  if (key === 'share_session_in_group') {
    return t($r('app.string.at_chan_tip_share_session'));
  }
  if (key === 'show_thinking') {
    return t($r('app.string.at_chan_tip_show_thinking'));
  }
  if (key === 'show_tool_calls') {
    return t($r('app.string.at_chan_tip_show_tool_calls'));
  }
  if (key === 'show_tool_results') {
    return t($r('app.string.at_chan_tip_show_tool_results'));
  }
  return '';
}

function parseChannelConfig(rec: Record<string, Object>): WorkerChannelConfig {
  const o: WorkerChannelConfig = new WorkerChannelConfig();
  o.enabled = boolOf(rec, 'enabled', false);
  o.bot_prefix = strOf(rec, 'bot_prefix', '');
  o.isBuiltin = boolOf(rec, 'isBuiltin', false);
  for (const k of Object.keys(rec)) {
    if (k === 'enabled' || k === 'bot_prefix' || k === 'isBuiltin') {
      continue;
    }
    o.fields[k] = rec[k];
  }
  return o;
}

function parseSchemaField(rec: Record<string, Object>): ChannelSchemaField {
  const o: ChannelSchemaField = new ChannelSchemaField();
  o.key = strOf(rec, 'key', '');
  o.name = strOf(rec, 'name', '');
  o.label = strOf(rec, 'label', '');
  o.description = strOf(rec, 'description', '');
  o.type = strOf(rec, 'type', '');
  o.secret = boolOf(rec, 'secret', false);
  o.placeholder = strOf(rec, 'placeholder', '');
  const dv: Object = rec['default'];
  if (typeof dv === 'string') {
    o.defaultValue = dv as string;
  } else if (typeof dv === 'number' || typeof dv === 'boolean') {
    o.defaultValue = `${dv}`;
  }
  return o;
}

function parseChannelSchema(rec: Record<string, Object>): ChannelSchema {
  const o: ChannelSchema = new ChannelSchema();
  o.label = strOf(rec, 'label', '');
  o.description = strOf(rec, 'description', '');
  o.pluginId = strOf(rec, 'plugin_id', '');
  const raw: Object = rec['config_fields'];
  if (Array.isArray(raw)) {
    for (const item of raw as Object[]) {
      const f: Record<string, Object> | null = objOf(item);
      if (f !== null) {
        o.configFields.push(parseSchemaField(f));
      }
    }
  }
  return o;
}

// config → 表单行（Web configToRows 同款）：跳过 enabled/bot_prefix/isBuiltin +
// 逐频道隐藏键（channelHiddenKey）；agentteams_matrix 缺 show_thinking /
// show_tool_calls / show_tool_results → 各缺省注入 false 行（=不把模型思考与
// 工具原始输出丢进房间，三键各自独立生效，Web 同款）；缺 share_session_in_group
// → 缺省注入 false 行（=按发送者隔离，上游 AGENTTEAMS_MATRIX_SHARE_SESSION
// 默认同款；旧 runtime 忽略未知键无害）
export function channelConfigToRows(cfg: WorkerChannelConfig, channel: string): ChannelFieldRow[] {
  const rows: ChannelFieldRow[] = [];
  for (const k of Object.keys(cfg.fields)) {
    if (channelHiddenKey(channel, k)) {
      continue;
    }
    const v: Object = cfg.fields[k];
    const r: ChannelFieldRow = new ChannelFieldRow();
    r.key = k;
    r.value = channelValueToString(v);
    r.type = channelInferType(v);
    r.secret = isSecretKey(k);
    r.label = channelFieldLabel(k);
    rows.push(r);
  }
  if (channel === 'agentteams_matrix') {
    const showKeys: string[] = ['show_thinking', 'show_tool_calls', 'show_tool_results'];
    for (const k of showKeys) {
      if (cfg.fields[k] === undefined) {
        const r: ChannelFieldRow = new ChannelFieldRow();
        r.key = k;
        r.value = 'false';
        r.type = 'bool';
        r.label = channelFieldLabel(k);
        rows.push(r);
      }
    }
    if (cfg.fields['share_session_in_group'] === undefined) {
      const r: ChannelFieldRow = new ChannelFieldRow();
      r.key = 'share_session_in_group';
      r.value = 'false';
      r.type = 'bool';
      r.label = channelFieldLabel(r.key);
      rows.push(r);
    }
  }
  return rows;
}

// schema 元数据合并（Web sortedRows + metaFor 同款）：已存在行回填元数据
// （label/placeholder/description/type/secret；value 以现值为准）；缺失元数据
// 字段补空行（value=default）；元数据字段在前（schema 顺序）、自由字段在后。
// 隐藏键（channelHiddenKey）元数据补行同样跳过（Web metaKeys filter 同形）；
// 末段为四语义键回填 FIELD_TIPS（tip 优先于 schema description——Web 侧
// description 不出 UI、tip 恒显，App 无悬停 → 字段下方说明行，取恒显者）
export function channelMergeSchema(rows: ChannelFieldRow[], schema: ChannelSchema | null,
  channel: string): ChannelFieldRow[] {
  const base: ChannelFieldRow[] = [];
  for (const r of rows) {
    base.push(r);
  }
  if (schema === null) {
    for (const r of base) {
      const tip: string = channelFieldTip(r.key);
      if (tip.length > 0) {
        r.description = tip;
      }
    }
    return base;
  }
  const metaIdx: Record<string, number> = {};
  for (let i = 0; i < schema.configFields.length; i++) {
    const f: ChannelSchemaField = schema.configFields[i];
    const fk: string = f.key.length > 0 ? f.key : f.name;
    if (fk.length === 0 || metaIdx[fk] !== undefined || channelHiddenKey(channel, fk)) {
      continue;
    }
    metaIdx[fk] = i;
    let matched: ChannelFieldRow | null = null;
    for (const r of base) {
      if (r.key === fk && !r.removed) {
        matched = r;
        break;
      }
    }
    if (matched === null) {
      const nr: ChannelFieldRow = new ChannelFieldRow();
      nr.key = fk;
      nr.value = f.defaultValue;
      nr.type = f.type.length > 0 ? f.type : 'string';
      nr.secret = f.secret;
      nr.label = f.label.length > 0 ? f.label : channelFieldLabel(fk);
      nr.placeholder = f.placeholder;
      nr.description = f.description;
      base.push(nr);
    } else {
      if (f.type.length > 0) {
        matched.type = f.type;
      }
      if (f.label.length > 0) {
        matched.label = f.label;
      }
      if (f.placeholder.length > 0) {
        matched.placeholder = f.placeholder;
      }
      if (f.description.length > 0) {
        matched.description = f.description;
      }
      matched.secret = matched.secret || f.secret;
    }
  }
  for (const r of base) {
    const tip: string = channelFieldTip(r.key);
    if (tip.length > 0) {
      r.description = tip;
    }
  }
  return base.sort((a: ChannelFieldRow, b: ChannelFieldRow): number => {
    const ia: number = metaIdx[a.key] !== undefined ? metaIdx[a.key] : -1;
    const ib: number = metaIdx[b.key] !== undefined ? metaIdx[b.key] : -1;
    if (ia >= 0 && ib >= 0) {
      return ia - ib;
    }
    if (ia >= 0) {
      return -1;
    }
    if (ib >= 0) {
      return 1;
    }
    return 0;
  });
}

// 表单 → 全量频道配置（Web buildConfig 同款：removed/空键/空值跳过；
// bool 恒发（'false' 是真实值）、number 解析成功才发、string 非空发）
export function channelBuildConfig(enabled: boolean, botPrefix: string,
  rows: ChannelFieldRow[]): WorkerChannelConfig {
  const cfg: WorkerChannelConfig = new WorkerChannelConfig();
  cfg.enabled = enabled;
  cfg.bot_prefix = botPrefix;
  for (const r of rows) {
    if (r.removed || r.key.length === 0) {
      continue;
    }
    if (r.type === 'bool') {
      cfg.fields[r.key] = r.value === 'true';
      continue;
    }
    if (r.value.length === 0) {
      continue;
    }
    if (r.type === 'number') {
      const n: number = Number(r.value);
      if (!Number.isNaN(n)) {
        cfg.fields[r.key] = n;
      }
      continue;
    }
    cfg.fields[r.key] = r.value;
  }
  return cfg;
}

// 全量配置序列化（PUT/conflict-check body = Web buildConfig 输出形：
// enabled/bot_prefix + 非空字段键值；isBuiltin 不回发）
export function channelConfigToRecord(cfg: WorkerChannelConfig): Record<string, Object> {
  const rec: Record<string, Object> = {};
  rec['enabled'] = cfg.enabled;
  rec['bot_prefix'] = cfg.bot_prefix;
  for (const k of Object.keys(cfg.fields)) {
    rec[k] = cfg.fields[k];
  }
  return rec;
}

// 保存前冲突判定（Web save() 三分支同款）：
// conflict===true 或 has_conflict===true 或 conflicts 数组非空 → 拦截保存
export function channelConflictDetected(rec: Record<string, Object> | null): boolean {
  if (rec === null) {
    return false;
  }
  if (rec['conflict'] === true || rec['has_conflict'] === true) {
    return true;
  }
  const c: Object = rec['conflicts'];
  if (Array.isArray(c) && (c as Object[]).length > 0) {
    return true;
  }
  return false;
}

// 读回校验（治 MinIO 丢 secret 类历史故）：关键字段比对——提交值每个键必须在
// 读回值中在场且值相等（服务端多出的键忽略；strict JSON 全等会因键序误报）
export function channelPersistedCheck(submitted: Record<string, Object>,
  readBack: Record<string, Object> | null): string {
  if (readBack === null) {
    return 'skipped';
  }
  for (const k of Object.keys(submitted)) {
    if (readBack[k] === undefined) {
      return 'false';
    }
    if (JSON.stringify(submitted[k]) !== JSON.stringify(readBack[k])) {
      return 'false';
    }
  }
  return 'true';
}

// QR 状态判定（Web pollQrStatus 同款）：'done' = credentials 非空（回填表单）/
// 'dead' = expired|fail|failed（停止 + 提示重新生成）/ 'wait' = 继续轮询
export function channelQrStatusVerdict(status: string, credentials: Record<string, Object> | null): string {
  if (credentials !== null && Object.keys(credentials).length > 0) {
    return 'done';
  }
  if (status === 'expired' || status === 'fail' || status === 'failed') {
    return 'dead';
  }
  return 'wait';
}

// 全部频道配置（Web fetchWorkerChannels 同形；404/其他非 2xx 抛错，调用方判别）
export async function fetchWorkerChannels(conn: AtConnection, name: string): Promise<WorkerChannelEntry[]> {
  const path: string = `${AT_CTRL}/workers/${encodeURIComponent(name)}/channels`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: WorkerChannelEntry[] = [];
  for (const k of Object.keys(data)) {
    const rec: Record<string, Object> | null = objOf(data[k]);
    if (rec !== null) {
      const e: WorkerChannelEntry = new WorkerChannelEntry();
      e.key = k;
      e.cfg = parseChannelConfig(rec);
      out.push(e);
    }
  }
  return out;
}

// 插件频道表单 schema（Web fetchWorkerChannelSchemas 同形；内置频道无条目）
export async function fetchWorkerChannelSchemas(conn: AtConnection,
  name: string): Promise<Record<string, ChannelSchema>> {
  const path: string = `${AT_CTRL}/workers/${encodeURIComponent(name)}/channels/schemas`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: Record<string, ChannelSchema> = {};
  for (const k of Object.keys(data)) {
    const rec: Record<string, Object> | null = objOf(data[k]);
    if (rec !== null) {
      out[k] = parseChannelSchema(rec);
    }
  }
  return out;
}

// 单频道配置读回（Web fetchWorkerChannel 同形：编辑前现值 + 写后校验）
export async function fetchWorkerChannel(conn: AtConnection, name: string,
  ch: string): Promise<WorkerChannelConfig> {
  const path: string =
    `${AT_CTRL}/workers/${encodeURIComponent(name)}/channels/${encodeURIComponent(ch)}`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  return parseChannelConfig(jsonOf(resp));
}

// 单频道更新（Web putWorkerChannel 同形：body = 全量频道配置；PUT 热加载）
export async function putWorkerChannel(conn: AtConnection, name: string, ch: string,
  cfg: WorkerChannelConfig): Promise<WorkerChannelConfig> {
  const path: string =
    `${AT_CTRL}/workers/${encodeURIComponent(name)}/channels/${encodeURIComponent(ch)}`;
  const resp: http.HttpResponse =
    await doAtRequest(path, http.RequestMethod.PUT, JSON.stringify(channelConfigToRecord(cfg)), conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  return parseChannelConfig(jsonOf(resp));
}

// 频道健康检查（Web fetchWorkerChannelHealth 同形：读回 .healthy，缺省 true）
export async function fetchWorkerChannelHealth(conn: AtConnection, name: string,
  ch: string): Promise<boolean> {
  const path: string =
    `${AT_CTRL}/workers/${encodeURIComponent(name)}/channels/${encodeURIComponent(ch)}/health`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  return boolOf(jsonOf(resp), 'healthy', true);
}

// 频道重启（Web restartWorkerChannel 同形：stop/start channel manager）
export async function restartWorkerChannel(conn: AtConnection, name: string, ch: string): Promise<void> {
  const path: string =
    `${AT_CTRL}/workers/${encodeURIComponent(name)}/channels/${encodeURIComponent(ch)}/restart`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.POST, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
}

// 冲突检查（Web conflictCheckWorkerChannel 同形；404/501 = 端点不可用由调用方跳过）
export async function conflictCheckWorkerChannel(conn: AtConnection, name: string, ch: string,
  cfg: WorkerChannelConfig): Promise<Record<string, Object>> {
  const path: string =
    `${AT_CTRL}/workers/${encodeURIComponent(name)}/channels/${encodeURIComponent(ch)}/conflict-check`;
  const resp: http.HttpResponse =
    await doAtRequest(path, http.RequestMethod.POST, JSON.stringify(channelConfigToRecord(cfg)), conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  return jsonOf(resp);
}

// 二维码授权（Web fetchWorkerChannelQrcode 同形；404 = 频道不支持 → 调用方隐藏入口提示）
export async function fetchWorkerChannelQrcode(conn: AtConnection, name: string,
  ch: string): Promise<ChannelQrcode> {
  const path: string =
    `${AT_CTRL}/workers/${encodeURIComponent(name)}/channels/${encodeURIComponent(ch)}/qrcode`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: ChannelQrcode = new ChannelQrcode();
  out.qrcodeImg = strOf(data, 'qrcode_img', '');
  out.pollToken = strOf(data, 'poll_token', '');
  return out;
}

// 二维码状态轮询（Web fetchWorkerChannelQrcodeStatus 同形：credentials 非空 = 授权成功）
export async function fetchWorkerChannelQrcodeStatus(conn: AtConnection, name: string, ch: string,
  token: string): Promise<ChannelQrcodeStatus> {
  const path: string = `${AT_CTRL}/workers/${encodeURIComponent(name)}/channels/${encodeURIComponent(ch)}` +
    `/qrcode/status?token=${encodeURIComponent(token)}`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: ChannelQrcodeStatus = new ChannelQrcodeStatus();
  out.status = strOf(data, 'status', '');
  out.credentials = objOf(data['credentials']);
  return out;
}

// 加载门纯函数（Web gate 状态机同款）：404 = 版本门占位；
// 其他非 2xx/网络错误（httpStatusOf 回 0）= 通用失败（可重试）
export function channelLoadGateOf(status: number): string {
  return status === 404 ? '404' : 'err';
}

// 写门纯函数（Web 403 门同款）：403 = 转只读（Leader 只读 / L2 跨团队写）
export function channelWriteGateOf(status: number): string {
  return status === 403 ? 'readonly' : 'err';
}

// ── 时间格式化（与 AtOps 同风格，独立一份避免跨模块耦合私有函数）──────

function pad2(n: number): string {
  return `${n}`.padStart(2, '0');
}

// MM-DD HH:mm（Web spawn 行 fmtTime 同款）
export function shortTimeOf(ms: number): string {
  if (ms <= 0) {
    return '';
  }
  const d: Date = new Date(ms);
  return `${pad2(d.getMonth() + 1)}-${pad2(d.getDate())} ${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
}
