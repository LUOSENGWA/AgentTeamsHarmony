/*
 * 本地插件 · 配置域 · 每次导出密码自包含 v4 信封加解密
 *
 * 背景：移除持久门（export_key.json 门密码文件，旧 v2 形状）全链，改为
 * **导出时对本次导出单独设密码**（用户本次自选、绝不落盘）：
 *
 *   导出信封 v4 形状（/config/export 返回、用户保存的文件）：
 *     { v: 4, alg: 'AES-256-GCM', salt, iter, wrappedKey, iv, ct }
 *     - salt        : 16B 随机盐 hex（32 个 hex 字符）
 *     - iter        : PBKDF2-SHA256 轮数（恒 100000）
 *     - KEK         : PBKDF2-SHA256(password, salt, iter) → 32B（仅内存，不落盘）
 *     - CEK         : 32B 随机内容密钥（每次导出新生成）
 *     - wrappedKey  : KEK 用 AES-256-GCM 包裹 CEK；hex = iv(12B) || ct(32B) || tag(16B)；
 *                     AAD 固定 `agentteams-export-gate-v4`
 *     - iv / ct     : CEK 对「完整配置 JSON（含凭据）」做 AES-256-GCM；
 *                     ct = 密文 || tag(16B)；AAD 固定 `agentteams-export-v4`；
 *     - **自包含**：salt/iter/wrappedKey 全在文件内、密码永不落盘 → 导入该文件必须
 *       输入同一密码；旧文件（v3/v2/v1）不再可导入（给可读错误，提示用新版 App 重导）。
 *
 *   加密/解密失败一律抛错（不回落明文）；密码值绝不进日志/导出明文（铁律）。
 *
 * 依据：官方《使用AES对称密钥（GCM模式）加解密(ArkTS)》
 * （cryptoFramework：createSymKeyGenerator('AES256').convertKey、createCipher('AES256|GCM')、
 * GcmParamsSpec{iv,aad,authTag}、update + doFinal(null) 取 authTag；解密 doFinal 验 tag）
 * 与 PBKDF2-SHA256 既有用法（createKdf('PBKDF2|SHA256')）。
 */
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import { errMsg } from '../ErrorText';
import { t, tf } from '../I18n';

// 导出密码强度下限（插件同口径：8 位）
export const EXPORT_PW_MIN_LEN: number = 8;
// 导出/导入路由的私有头：传递导出密码（仅进程内本地派发，不经网络；不进日志）
export const EXPORT_PW_HEADER: string = 'X-AT-Export-Password';
// 导出信封版本/算法/AAD
export const EXPORT_ENVELOPE_V: number = 4;
const EXPORT_ALG: string = 'AES-256-GCM';
const EXPORT_AAD: string = 'agentteams-export-v4';
// wrappedKey 包裹 AAD（与内容密文域分离：内容被篡改不得解出 CEK，反之亦然）
const ENVELOPE_GATE_AAD: string = 'agentteams-export-gate-v4';
const PBKDF2_ALG: string = 'PBKDF2|SHA256';
const PBKDF2_ITER: number = 100000;
// 允许的迭代下限/上限（防降级/防 DoS；自包含信封的 iter 恒为 100000）
const MIN_ITER: number = 100000;
const MAX_ITER: number = 2000000;
const SALT_BYTES: number = 16;
const KEY_BYTES: number = 32;
const IV_BYTES: number = 12;
const TAG_BYTES: number = 16;

interface GcmSealed {
  iv: Uint8Array;
  ct: Uint8Array; // 密文 || tag(16B)
}

function bytesToHex(bytes: Uint8Array): string {
  let out: string = '';
  for (let i = 0; i < bytes.length; i++) {
    out += bytes[i].toString(16).padStart(2, '0');
  }
  return out;
}

function hexToBytes(hex: string): Uint8Array {
  if (hex.length === 0 || hex.length % 2 !== 0 || !/^[0-9a-fA-F]+$/.test(hex)) {
    throw new Error(t($r('app.string.at_gate_err_bad_hex')));
  }
  const out: Uint8Array = new Uint8Array(hex.length / 2);
  for (let i = 0; i < out.length; i++) {
    out[i] = parseInt(hex.substring(i * 2, i * 2 + 2), 16);
  }
  return out;
}

function utf8Bytes(s: string): Uint8Array {
  return new util.TextEncoder().encodeInto(s);
}

function bytesToStr(b: Uint8Array): string {
  return util.TextDecoder.create('utf-8', { ignoreBOM: true }).decodeToString(b, { stream: false });
}

function concatBytes(a: Uint8Array, b: Uint8Array): Uint8Array {
  const out: Uint8Array = new Uint8Array(a.length + b.length);
  out.set(a);
  out.set(b, a.length);
  return out;
}

function randomBytes(n: number): Uint8Array {
  const rand: cryptoFramework.Random = cryptoFramework.createRandom();
  const blob: cryptoFramework.DataBlob = rand.generateRandomSync(n);
  return blob.data;
}

// PBKDF2-SHA256 → 32B hex（SDK 按 UTF-8 编码 password；salt 为原始字节）
async function deriveKeyHex(password: string, salt: Uint8Array, iter: number): Promise<string> {
  const kdf: cryptoFramework.Kdf = cryptoFramework.createKdf(PBKDF2_ALG);
  const spec: cryptoFramework.PBKDF2Spec = {
    algName: 'PBKDF2',
    password: password,
    salt: salt,
    iterations: iter,
    keySize: KEY_BYTES
  };
  const derived: cryptoFramework.DataBlob = await kdf.generateSecret(spec);
  return bytesToHex(derived.data);
}

// AES-256-GCM 加密：返回 iv + ct（ct = 密文 || tag16）。key = 32B 原始字节。
async function aesGcmEncrypt(key: Uint8Array, plain: Uint8Array, aad: Uint8Array): Promise<GcmSealed> {
  const gen: cryptoFramework.SymKeyGenerator = cryptoFramework.createSymKeyGenerator('AES256');
  const symKey: cryptoFramework.SymKey = await gen.convertKey({ data: key });
  const iv: Uint8Array = randomBytes(IV_BYTES);
  const zeroTag: Uint8Array = new Uint8Array(TAG_BYTES);
  const params: cryptoFramework.GcmParamsSpec = {
    iv: { data: iv },
    aad: { data: aad },
    authTag: { data: zeroTag },
    algName: 'GcmParamsSpec'
  };
  const cipher: cryptoFramework.Cipher = cryptoFramework.createCipher('AES256|GCM');
  await cipher.init(cryptoFramework.CryptoMode.ENCRYPT_MODE, symKey, params);
  let cipherData: Uint8Array = new Uint8Array(0);
  if (plain.length > 0) {
    const upd: cryptoFramework.DataBlob = await cipher.update({ data: plain });
    if (upd !== null && upd !== undefined && upd.data !== undefined) {
      cipherData = upd.data;
    }
  }
  const tagBlob: cryptoFramework.DataBlob = await cipher.doFinal(null);
  if (tagBlob === null || tagBlob === undefined || tagBlob.data === undefined || tagBlob.data.length !== TAG_BYTES) {
    throw new Error(t($r('app.string.at_gate_err_gcm_tag')));
  }
  return { iv: iv, ct: concatBytes(cipherData, tagBlob.data) };
}

// AES-256-GCM 解密：ct = 密文 || tag16；tag 校验失败/密钥错 → doFinal 抛错（不返回半截明文）
async function aesGcmDecrypt(key: Uint8Array, iv: Uint8Array, ct: Uint8Array, aad: Uint8Array): Promise<Uint8Array> {
  if (ct.length <= TAG_BYTES) {
    throw new Error(t($r('app.string.at_gate_err_ct_len')));
  }
  const data: Uint8Array = ct.slice(0, ct.length - TAG_BYTES);
  const tag: Uint8Array = ct.slice(ct.length - TAG_BYTES);
  const gen: cryptoFramework.SymKeyGenerator = cryptoFramework.createSymKeyGenerator('AES256');
  const symKey: cryptoFramework.SymKey = await gen.convertKey({ data: key });
  const params: cryptoFramework.GcmParamsSpec = {
    iv: { data: iv },
    aad: { data: aad },
    authTag: { data: tag },
    algName: 'GcmParamsSpec'
  };
  const cipher: cryptoFramework.Cipher = cryptoFramework.createCipher('AES256|GCM');
  await cipher.init(cryptoFramework.CryptoMode.DECRYPT_MODE, symKey, params);
  let plain: Uint8Array = new Uint8Array(0);
  if (data.length > 0) {
    const upd: cryptoFramework.DataBlob = await cipher.update({ data: data });
    if (upd !== null && upd !== undefined && upd.data !== undefined) {
      plain = upd.data;
    }
  }
  // doFinal(null) 触发 tag 校验；失败抛错
  await cipher.doFinal(null);
  return plain;
}

// 本次导出的内容密钥（每次随机生成；永不落盘）
function cekOf(): Uint8Array {
  return randomBytes(KEY_BYTES);
}

// 构建自包含 v4 信封（密码仅进程内使用，不落盘）。密码低于最短长度 → 抛可读错误。
export async function buildSelfContainedEnvelope(password: string, plainJson: string): Promise<string> {
  if (password.length < EXPORT_PW_MIN_LEN) {
    throw new Error(t($r('app.string.at_gate_pw_min_len')));
  }
  const salt: Uint8Array = randomBytes(SALT_BYTES);
  const saltHex: string = bytesToHex(salt);
  const cek: Uint8Array = cekOf();
  const kekHex: string = await deriveKeyHex(password, salt, PBKDF2_ITER);
  const wrapped: GcmSealed = await aesGcmEncrypt(hexToBytes(kekHex), cek, utf8Bytes(ENVELOPE_GATE_AAD));
  const wrappedKey: string = bytesToHex(wrapped.iv) + bytesToHex(wrapped.ct);
  const sealed: GcmSealed = await aesGcmEncrypt(cek, utf8Bytes(plainJson), utf8Bytes(EXPORT_AAD));
  const env: Record<string, Object> = {
    'v': EXPORT_ENVELOPE_V,
    'alg': EXPORT_ALG,
    'salt': saltHex,
    'iter': PBKDF2_ITER,
    'wrappedKey': wrappedKey,
    'iv': bytesToHex(sealed.iv),
    'ct': bytesToHex(sealed.ct)
  };
  return JSON.stringify(env);
}

// 解密自包含 v4 信封 → 配置 JSON 明文串。错密码/篡改/形状不符 → 抛可读错误（不返回半截明文）。
export async function decryptSelfContainedEnvelope(password: string, envelopeText: string): Promise<string> {
  const shapeErr: string = validateV4EnvelopeShape(envelopeText);
  if (shapeErr.length > 0) {
    throw new Error(shapeErr);
  }
  let parsed: Object;
  try {
    parsed = JSON.parse(envelopeText) as Object;
  } catch (e) {
    throw new Error(tf($r('app.string.at_export_err_decrypt_fail'), errMsg(e as Error)));
  }
  const rec: Record<string, Object> = parsed as Record<string, Object>;
  const saltHex: string = rec['salt'] as string;
  const iterNum: number = rec['iter'] as number;
  let kekHex: string;
  try {
    kekHex = await deriveKeyHex(password, hexToBytes(saltHex), iterNum);
  } catch (e) {
    throw new Error(tf($r('app.string.at_export_err_decrypt_fail'), errMsg(e as Error)));
  }
  // wrappedKey = iv(12B) || ct(32B) || tag(16B) → 用 KEK 解包 CEK（tag 失败 = 密码错/篡改）
  const blob: Uint8Array = hexToBytes(rec['wrappedKey'] as string);
  const wIv: Uint8Array = blob.slice(0, IV_BYTES);
  const wCt: Uint8Array = blob.slice(IV_BYTES);
  let cek: Uint8Array;
  try {
    cek = await aesGcmDecrypt(hexToBytes(kekHex), wIv, wCt, utf8Bytes(ENVELOPE_GATE_AAD));
  } catch (e) {
    throw new Error(tf($r('app.string.at_export_err_decrypt_fail'), errMsg(e as Error)));
  }
  if (cek.length !== KEY_BYTES) {
    throw new Error(tf($r('app.string.at_export_err_decrypt_fail'), t($r('app.string.at_gate_err_ct_len'))));
  }
  let plain: Uint8Array;
  try {
    plain = await aesGcmDecrypt(cek, hexToBytes(rec['iv'] as string), hexToBytes(rec['ct'] as string),
      utf8Bytes(EXPORT_AAD));
  } catch (e) {
    throw new Error(tf($r('app.string.at_export_err_decrypt_fail'), errMsg(e as Error)));
  }
  return bytesToStr(plain);
}

// 解析 v4 信封的「外观校验」（UI 预校验用；不涉密码/不解密）：
// 返回 '' = 形状合法；否则返回错误说明（已本地化）。
export function validateV4EnvelopeShape(text: string): string {
  let parsed: Object;
  try {
    parsed = JSON.parse(text) as Object;
  } catch (e) {
    return t($r('app.string.at_export_shape_bad_json'));
  }
  if (parsed === null || parsed === undefined || typeof parsed !== 'object' || Array.isArray(parsed)) {
    return t($r('app.string.at_export_shape_not_object'));
  }
  const rec: Record<string, Object> = parsed as Record<string, Object>;
  if (rec['v'] !== EXPORT_ENVELOPE_V) {
    return t($r('app.string.at_export_shape_not_v4'));
  }
  if (rec['alg'] !== EXPORT_ALG) {
    return t($r('app.string.at_export_shape_unsupported_alg'));
  }
  const salt: Object | undefined = rec['salt'];
  if (typeof salt !== 'string' || (salt as string).length !== SALT_BYTES * 2) {
    return t($r('app.string.at_export_shape_salt_bad'));
  }
  const iter: Object | undefined = rec['iter'];
  if (typeof iter !== 'number' || (iter as number) < MIN_ITER || (iter as number) > MAX_ITER) {
    return t($r('app.string.at_export_shape_iter_bad'));
  }
  const wrappedKey: Object | undefined = rec['wrappedKey'];
  if (typeof wrappedKey !== 'string' ||
    (wrappedKey as string).length !== (IV_BYTES + KEY_BYTES + TAG_BYTES) * 2) {
    return t($r('app.string.at_export_shape_wrappedkey_bad'));
  }
  const iv: Object | undefined = rec['iv'];
  if (typeof iv !== 'string' || (iv as string).length !== IV_BYTES * 2) {
    return t($r('app.string.at_export_shape_iv_bad'));
  }
  const ct: Object | undefined = rec['ct'];
  if (typeof ct !== 'string' || (ct as string).length < (TAG_BYTES + 1) * 2) {
    return t($r('app.string.at_export_shape_ct_bad'));
  }
  return '';
}
