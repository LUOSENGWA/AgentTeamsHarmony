/*
 * 凭据保险库（CredentialVault）—— 账号保存 + 一键切换，安全加固。
 *
 * 目标：账号令牌 / Controller token / 管理员密码 / Console 会话等敏感凭据**不得以明文
 * 落 preferences**。本模块提供最小可用的加密存储：
 *   ① 首选 HarmonyOS Asset Store Kit（@kit.AssetStoreKit，ASSET）：
 *      官方定位 = 密码类（账号/密码）、Token 类（应用凭据）等短敏感数据（≤1KB）的安全
 *      存储；加解密与访问控制校验在安全环境（TEE 等）完成，AES256-GCM，密钥在 HUKS；
 *      按「应用 appId + 别名」唯一索引。账号仓库使用 `at:vault:<scopeId>:account:matrixToken`
 *      / `:account:controllerToken` / `:account:adminPassword` / `:account:consoleSession`
  *      （见 accountVaultAlias；与连接凭据迁移可能使用的 `at:vault:<scopeId>:<field>`
  *      分开，避免连接登出/清理误删账号保存的令牌）。本模块使用
 *      Accessibility.DEVICE_FIRST_UNLOCKED（首次解锁后可访问，支持后台同步）与
 *      ConflictResolution.OVERWRITE（同别名覆盖更新）。
 *      依据：官方《Asset Store Kit简介》《@ohos.security.asset (关键资产存储服务)》
 *      《新增关键资产(ArkTS)》《查询关键资产(ArkTS)》；短敏感数据 ≤1KB，不适用大数据/
 *      高频读写（见 asset-store-kit-overview 约束与限制）。
 *   ② ASSET 不可用/写入失败/凭据超过 1KB 时，回退 HUKS 托管密钥的 AES-256-GCM：
 *      HUKS 内生成并保管对称密钥（别名 at_vault_aes256_gcm_v1，AES-256，用途
 *      ENCRYPT|DECRYPT，GCM/NoPadding；HUKS 加密不指定 NONCE 时输出「密文 + AEAD(16)
 *      + NONCE(12)」，解密时拆出 NONCE/AEAD 传回）；密文以 hex 存 preferences
 *      `agentteams.vault`（key agentteams.vault.enc.v1）。**不回退明文**：两路都失败时
 *      抛出诚实错误，由调用方展示/中止。
 *   ③ 读取：先查 HUKS 密文（回退写入的值是「最新权威」——ASSET 成功写后会清理 HUKS
 *      旧备份；HUKS 有值说明最近一次写走的是回退路径，即使 ASSET 已恢复也不该拿旧值），
 *      无 HUKS 条目再查 ASSET；两处都没有 → null；读不到/解不开 → 抛错（不把「读不到」
 *      谎报成「不存在」）。HUKS 密文损坏且 ASSET 不可用 → 抛错。
 *
 * 安全边界与后续（加密加固）：
 *   - 本模块只负责「单个别名 → 短敏感值」的加密存取，不存账号元数据；账号元数据由
 *     AccountStore 存不含令牌的档案。
 *   - 现有 `agentteams.connection` 仍按既有口径明文落 token/账密（及其备份键/镜像）；
 *     connection 的明文 token/账密迁入本 vault（复用本模块别名约定：
 *     `at:vault:<scopeId>:matrixToken` 等）、清理旧明文与备份/镜像，并做 RDB 加密
 *     （StoreConfig.encrypt/cryptoParam + securityLevel:S3）与导出备份加密（AES-GCM +
 *     PBKDF2）；本模块只保证「账号仓库不落明文」。
 *   - 数据分级参考：口令/Token = 严重（S4），消息文本 = 中（S2）；本 vault 面向 S4 的
 *     短凭据；消息/RDB 的 S2 加密由 RDB encrypt 承担。
 */
import { asset } from '@kit.AssetStoreKit';
import { huks } from '@kit.UniversalKeystoreKit';
import { util } from '@kit.ArkTS';
import { preferences } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Context } from '@kit.AbilityKit';
import { getCoreContext } from '../local/AtLocalCore';
import { objOf, strOf, arrOf } from '../JsonUtil';
import { errMsg } from '../ErrorText';
import { t, tf } from '../I18n';

const LOG_DOMAIN: number = 0xFF00;
const LOG_TAG: string = 'atVault';

// 别名约定（connection 迁移可复用）：at:vault:<scopeId>:<kind>
export const VAULT_PREFIX: string = 'at:vault:';
export const SECRET_KIND_MATRIX_TOKEN: string = 'matrixToken';
export const SECRET_KIND_CONTROLLER_TOKEN: string = 'controllerToken';
export const SECRET_KIND_ADMIN_PASSWORD: string = 'adminPassword';
export const SECRET_KIND_CONSOLE_SESSION: string = 'consoleSession';

export const VAULT_BACKEND_ASSET: string = 'asset';
export const VAULT_BACKEND_HUKS: string = 'huks';
export const VAULT_BACKEND_NONE: string = 'none';

// 回退 HUKS 密文存储（prefs；只存密文 hex，不存明文）
const STORE_NAME: string = 'agentteams.vault';
const KEY_ENC: string = 'agentteams.vault.enc.v1';
const ENC_VERSION: number = 1;
// HUKS 密钥别名（应用内唯一；AES-256-GCM；密钥不出 HUKS）
const HUKS_KEY_ALIAS: string = 'at_vault_aes256_gcm_v1';

// ASSET 限制与错误码（官方 js-apis-asset / errorcode-asset）
const ASSET_SECRET_MAX_BYTES: number = 1024;
const ASSET_ALIAS_MAX_BYTES: number = 256;
const ASSET_NOT_FOUND: number = 24000002;
const ASSET_ALREADY_EXISTS: number = 24000003;
// HUKS GCM 无 NONCE 输出格式：密文 + AEAD(16) + NONCE(12)
const GCM_TAG_LEN: number = 16;
const GCM_NONCE_LEN: number = 12;

// 最近一次成功使用的后端（asset / huks / none）；预留，不参与业务判断
let lastBackend: string = VAULT_BACKEND_NONE;

// 最近一次成功使用的凭据后端（asset / huks / none）
function vaultBackend(): string {
  return lastBackend;
}

// 凭据别名：at:vault:<scopeId>:<kind>（scopeId = serverKey:matrixUserId）
export function vaultAlias(scopeId: string, kind: string): string {
  return `${VAULT_PREFIX}${scopeId}:${kind}`;
}

// 账号仓库专用别名：at:vault:<scopeId>:account:<kind>
// （与 connection 迁移的 at:vault:<scopeId>:<field> 分开；避免连接登出清理误删账号令牌）
export function accountVaultAlias(scopeId: string, kind: string): string {
  return `${VAULT_PREFIX}${scopeId}:account:${kind}`;
}

// ── 基础工具 ─────────────────────────────────────────────────────────────

function strToBytes(s: string): Uint8Array {
  return new util.TextEncoder().encodeInto(s);
}

function bytesToStr(b: Uint8Array): string {
  return util.TextDecoder.create('utf-8', { ignoreBOM: true }).decodeToString(b, { stream: false });
}

function errCodeOf(e: Error): number {
  const be: BusinessError = e as BusinessError;
  return typeof be.code === 'number' ? be.code : -1;
}

function isAssetNotFound(e: Error): boolean {
  return errCodeOf(e) === ASSET_NOT_FOUND;
}

function bytesToHex(bytes: Uint8Array): string {
  let out: string = '';
  for (let i = 0; i < bytes.length; i++) {
    const h: string = bytes[i].toString(16);
    out += h.length === 1 ? '0' + h : h;
  }
  return out;
}

function hexToBytes(hex: string): Uint8Array {
  if (hex.length === 0 || hex.length % 2 !== 0 || !/^[0-9a-fA-F]+$/.test(hex)) {
    throw new Error(t($r('app.string.at_vault_bad_hex')));
  }
  const len: number = hex.length / 2;
  const out: Uint8Array = new Uint8Array(len);
  for (let i = 0; i < len; i++) {
    const n: number = Number.parseInt(hex.substring(i * 2, i * 2 + 2), 16);
    if (isNaN(n)) {
      throw new Error(t($r('app.string.at_vault_hex_parse_fail')));
    }
    out[i] = n;
  }
  return out;
}

// ── 后端 ①：Asset Store Kit（ASSET）────────────────────────────────────

async function assetGet(alias: string): Promise<string | null> {
  const q: asset.AssetMap = new Map();
  q.set(asset.Tag.ALIAS, strToBytes(alias));
  q.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
  let list: Array<asset.AssetMap>;
  try {
    list = await asset.query(q);
  } catch (e) {
    if (isAssetNotFound(e as Error)) {
      return null;
    }
    throw e as Error;
  }
  if (list.length === 0) {
    return null;
  }
  const secret = list[0].get(asset.Tag.SECRET);
  if (secret === undefined || typeof secret !== 'object' || secret === null) {
    return null;
  }
  return bytesToStr(secret as Uint8Array);
}

async function assetPut(alias: string, value: string): Promise<void> {
  const attr: asset.AssetMap = new Map();
  attr.set(asset.Tag.SECRET, strToBytes(value));
  attr.set(asset.Tag.ALIAS, strToBytes(alias));
  attr.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
  attr.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
  await asset.add(attr);
}

async function assetRemove(alias: string): Promise<void> {
  const q: asset.AssetMap = new Map();
  q.set(asset.Tag.ALIAS, strToBytes(alias));
  try {
    await asset.remove(q);
  } catch (e) {
    if (isAssetNotFound(e as Error)) {
      return;
    }
    throw e as Error;
  }
}

async function assetHas(alias: string): Promise<boolean> {
  const q: asset.AssetMap = new Map();
  q.set(asset.Tag.ALIAS, strToBytes(alias));
  q.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ATTRIBUTES);
  try {
    const list: Array<asset.AssetMap> = await asset.query(q);
    return list.length > 0;
  } catch (e) {
    if (isAssetNotFound(e as Error)) {
      return false;
    }
    throw e as Error;
  }
}

// ── 后端 ②：HUKS AES-256-GCM + prefs 密文 ───────────────────────────────

interface VaultEncEntry {
  alias: string;
  cipher: string;
}

interface VaultEncDoc {
  version: number;
  entries: VaultEncEntry[];
}

function emptyEncDoc(): VaultEncDoc {
  const d: VaultEncDoc = { version: ENC_VERSION, entries: [] };
  return d;
}

function encContext(): Context {
  const ctx: Context | null = getCoreContext();
  if (ctx === null) {
    throw new Error(t($r('app.string.at_vault_ctx_unavailable')));
  }
  return ctx;
}

function parseEncDoc(raw: string): VaultEncDoc {
  const out: VaultEncDoc = emptyEncDoc();
  if (raw.length === 0) {
    return out;
  }
  let parsed: Object;
  try {
    parsed = JSON.parse(raw) as Object;
  } catch (e) {
    return out;
  }
  const rec: Record<string, Object> | null = objOf(parsed);
  if (rec === null) {
    return out;
  }
  const list: Object[] = arrOf(rec, 'entries');
  for (const item of list) {
    const r: Record<string, Object> | null = objOf(item);
    if (r === null) {
      continue;
    }
    const alias: string = strOf(r, 'alias', '');
    const cipher: string = strOf(r, 'cipher', '');
    if (alias.length > 0 && cipher.length > 0) {
      const e: VaultEncEntry = { alias: alias, cipher: cipher };
      out.entries.push(e);
    }
  }
  return out;
}

async function readEncDoc(): Promise<VaultEncDoc> {
  const ctx: Context = encContext();
  try {
    const store: preferences.Preferences = await preferences.getPreferences(ctx, STORE_NAME);
    const v: preferences.ValueType = await store.get(KEY_ENC, '');
    return parseEncDoc(typeof v === 'string' ? v : '');
  } catch (e) {
    throw new Error(tf($r('app.string.at_vault_huks_read_fail'), errMsg(e as Error)));
  }
}

async function writeEncDoc(doc: VaultEncDoc): Promise<void> {
  const ctx: Context = encContext();
  try {
    const store: preferences.Preferences = await preferences.getPreferences(ctx, STORE_NAME);
    await store.put(KEY_ENC, JSON.stringify(doc));
    await store.flush();
  } catch (e) {
    throw new Error(tf($r('app.string.at_vault_huks_write_fail'), errMsg(e as Error)));
  }
}

async function huksEnsureKey(): Promise<void> {
  const emptyOpts: huks.HuksOptions = { properties: [] };
  const exists: boolean = await huks.hasKeyItem(HUKS_KEY_ALIAS, emptyOpts);
  if (exists) {
    return;
  }
  // 生成密钥：AES-256，用途 = 加密|解密（官方 AES/GCM/NoPadding 示例的生成参数）
  const props: huks.HuksParam[] = [
    { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_AES },
    { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_256 },
    {
      tag: huks.HuksTag.HUKS_TAG_PURPOSE,
      value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_ENCRYPT | huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_DECRYPT
    }
  ];
  const opts: huks.HuksOptions = { properties: props };
  await huks.generateKeyItem(HUKS_KEY_ALIAS, opts);
}

async function huksEncrypt(plain: string): Promise<string> {
  await huksEnsureKey();
  // 不指定 NONCE：HUKS GCM 输出 = 密文 + AEAD(16) + NONCE(12)（官方算法规格）
  const props: huks.HuksParam[] = [
    { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_AES },
    { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_256 },
    { tag: huks.HuksTag.HUKS_TAG_PURPOSE, value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_ENCRYPT },
    { tag: huks.HuksTag.HUKS_TAG_PADDING, value: huks.HuksKeyPadding.HUKS_PADDING_NONE },
    { tag: huks.HuksTag.HUKS_TAG_BLOCK_MODE, value: huks.HuksCipherMode.HUKS_MODE_GCM }
  ];
  const opts: huks.HuksOptions = { properties: props, inData: strToBytes(plain) };
  const sess: huks.HuksSessionHandle = await huks.initSession(HUKS_KEY_ALIAS, opts);
  const res: huks.HuksReturnResult = await huks.finishSession(sess.handle, opts);
  const data: Uint8Array | undefined = res.outData;
  if (data === undefined || data.length < GCM_TAG_LEN + GCM_NONCE_LEN + 1) {
    throw new Error(t($r('app.string.at_vault_gcm_enc_empty')));
  }
  return bytesToHex(data);
}

async function huksDecrypt(hex: string): Promise<string> {
  const blob: Uint8Array = hexToBytes(hex);
  if (blob.length < GCM_TAG_LEN + GCM_NONCE_LEN + 1) {
    throw new Error(t($r('app.string.at_vault_ct_len')));
  }
  const nonce: Uint8Array = blob.slice(blob.length - GCM_NONCE_LEN);
  const tag: Uint8Array = blob.slice(blob.length - GCM_NONCE_LEN - GCM_TAG_LEN, blob.length - GCM_NONCE_LEN);
  const cipher: Uint8Array = blob.slice(0, blob.length - GCM_NONCE_LEN - GCM_TAG_LEN);
  await huksEnsureKey();
  const props: huks.HuksParam[] = [
    { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_AES },
    { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_256 },
    { tag: huks.HuksTag.HUKS_TAG_PURPOSE, value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_DECRYPT },
    { tag: huks.HuksTag.HUKS_TAG_PADDING, value: huks.HuksKeyPadding.HUKS_PADDING_NONE },
    { tag: huks.HuksTag.HUKS_TAG_BLOCK_MODE, value: huks.HuksCipherMode.HUKS_MODE_GCM },
    { tag: huks.HuksTag.HUKS_TAG_NONCE, value: nonce },
    { tag: huks.HuksTag.HUKS_TAG_AE_TAG, value: tag }
  ];
  const opts: huks.HuksOptions = { properties: props, inData: cipher };
  const sess: huks.HuksSessionHandle = await huks.initSession(HUKS_KEY_ALIAS, opts);
  const res: huks.HuksReturnResult = await huks.finishSession(sess.handle, opts);
  const data: Uint8Array | undefined = res.outData;
  if (data === undefined) {
    throw new Error(t($r('app.string.at_vault_gcm_dec_empty')));
  }
  return bytesToStr(data);
}

async function huksPut(alias: string, value: string): Promise<void> {
  const cipher: string = await huksEncrypt(value);
  const doc: VaultEncDoc = await readEncDoc();
  let found: boolean = false;
  for (const e of doc.entries) {
    if (e.alias === alias) {
      e.cipher = cipher;
      found = true;
      break;
    }
  }
  if (!found) {
    const entry: VaultEncEntry = { alias: alias, cipher: cipher };
    doc.entries.push(entry);
  }
  await writeEncDoc(doc);
}

async function huksGet(alias: string): Promise<string | null> {
  const doc: VaultEncDoc = await readEncDoc();
  for (const e of doc.entries) {
    if (e.alias === alias) {
      return await huksDecrypt(e.cipher);
    }
  }
  return null;
}

async function huksHas(alias: string): Promise<boolean> {
  const doc: VaultEncDoc = await readEncDoc();
  for (const e of doc.entries) {
    if (e.alias === alias) {
      return true;
    }
  }
  return false;
}

async function huksRemove(alias: string): Promise<void> {
  const doc: VaultEncDoc = await readEncDoc();
  const next: VaultEncEntry[] = [];
  for (const e of doc.entries) {
    if (e.alias !== alias) {
      next.push(e);
    }
  }
  if (next.length !== doc.entries.length) {
    doc.entries = next;
    await writeEncDoc(doc);
  }
}

// ── 对外 API ─────────────────────────────────────────────────────────────

// 写入（覆盖）凭据；value 为空 = 删除。优先 ASSET；失败/超长回退 HUKS；两路都失败抛错（绝不存明文）。
export async function putSecret(alias: string, value: string): Promise<void> {
  if (alias.length === 0) {
    throw new Error(t($r('app.string.at_vault_alias_empty')));
  }
  if (value.length === 0) {
    await removeSecret(alias);
    return;
  }
  const aliasBytes: number = strToBytes(alias).length;
  if (aliasBytes > ASSET_ALIAS_MAX_BYTES) {
    throw new Error(tf($r('app.string.at_vault_alias_too_long'), aliasBytes, ASSET_ALIAS_MAX_BYTES));
  }
  const valueBytes: number = strToBytes(value).length;
  if (valueBytes > ASSET_SECRET_MAX_BYTES) {
    // ASSET 面向 ≤1KB 短敏感数据；超长凭据直接走 HUKS（不截断、不退明文）
    try {
      await huksPut(alias, value);
      lastBackend = VAULT_BACKEND_HUKS;
      hilog.info(LOG_DOMAIN, LOG_TAG, 'putSecret ok backend=huks (too long for asset) alias=%{public}s bytes=%{public}d',
        alias, valueBytes);
      return;
    } catch (e) {
      throw new Error(tf($r('app.string.at_vault_put_huks_fail'), errMsg(e as Error)));
    }
  }
  try {
    await assetPut(alias, value);
    lastBackend = VAULT_BACKEND_ASSET;
    // 清掉可能残留的 HUKS 旧备份（best-effort；ASSET 为权威）
    try {
      await huksRemove(alias);
    } catch (e) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'cleanup huks backup after asset put FAIL: %{public}s', errMsg(e as Error));
    }
    hilog.info(LOG_DOMAIN, LOG_TAG, 'putSecret ok backend=asset alias=%{public}s bytes=%{public}d',
      alias, valueBytes);
    return;
  } catch (e) {
    const assetErr: string = errMsg(e as Error);
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'ASSET put FAIL → fallback HUKS: %{public}s', assetErr);
    try {
      await huksPut(alias, value);
      lastBackend = VAULT_BACKEND_HUKS;
      hilog.info(LOG_DOMAIN, LOG_TAG, 'putSecret ok backend=huks alias=%{public}s bytes=%{public}d',
        alias, valueBytes);
      return;
    } catch (e2) {
      throw new Error(tf($r('app.string.at_vault_put_both_fail'), assetErr, errMsg(e2 as Error)));
    }
  }
}

// 读取凭据：先 HUKS 密文（回退写入=最新权威；ASSET 成功写后会清 HUKS 旧备份），无则 ASSET；
// 两处都没有 → null；读不到/解不开 → 抛错（诚实）。
export async function getSecret(alias: string): Promise<string | null> {
  if (alias.length === 0) {
    return null;
  }
  let huksErr: string = '';
  try {
    const hv: string | null = await huksGet(alias);
    if (hv !== null) {
      lastBackend = VAULT_BACKEND_HUKS;
      return hv;
    }
  } catch (e) {
    huksErr = errMsg(e as Error);
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'HUKS get FAIL → try ASSET: %{public}s', huksErr);
  }
  try {
    const v: string | null = await assetGet(alias);
    if (v !== null) {
      lastBackend = VAULT_BACKEND_ASSET;
      return v;
    }
  } catch (e) {
    const assetErr: string = errMsg(e as Error);
    if (huksErr.length > 0) {
      throw new Error(tf($r('app.string.at_vault_get_both_fail'), huksErr, assetErr));
    }
    throw new Error(tf($r('app.string.at_vault_get_asset_fail'), assetErr));
  }
  if (huksErr.length > 0) {
    throw new Error(tf($r('app.string.at_vault_get_huks_fail'), huksErr));
  }
  return null;
}

// 是否存在（不返回明文；HUKS 密文索引 + ASSET 属性查询；都不存在才 false）
export async function hasSecret(alias: string): Promise<boolean> {
  if (alias.length === 0) {
    return false;
  }
  let huksErr: string = '';
  try {
    const hasH: boolean = await huksHas(alias);
    if (hasH) {
      lastBackend = VAULT_BACKEND_HUKS;
      return true;
    }
  } catch (e) {
    huksErr = errMsg(e as Error);
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'HUKS has FAIL → try ASSET: %{public}s', huksErr);
  }
  try {
    const has: boolean = await assetHas(alias);
    if (has) {
      lastBackend = VAULT_BACKEND_ASSET;
      return true;
    }
  } catch (e) {
    const assetErr: string = errMsg(e as Error);
    if (huksErr.length > 0) {
      throw new Error(tf($r('app.string.at_vault_has_both_fail'), huksErr, assetErr));
    }
    throw new Error(tf($r('app.string.at_vault_has_asset_fail'), assetErr));
  }
  if (huksErr.length > 0) {
    throw new Error(tf($r('app.string.at_vault_has_huks_fail'), huksErr));
  }
  return false;
}

// 删除凭据（ASSET + HUKS 密文均清；ASSET 删除失败仅告警，HUKS 清理失败抛错）。
export async function removeSecret(alias: string): Promise<void> {
  if (alias.length === 0) {
    return;
  }
  try {
    await assetRemove(alias);
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'ASSET remove FAIL (best-effort): %{public}s', errMsg(e as Error));
  }
  try {
    await huksRemove(alias);
  } catch (e2) {
    throw new Error(tf($r('app.string.at_vault_remove_huks_fail'), errMsg(e2 as Error)));
  }
}
