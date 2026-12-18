/*
 * SecretBox —— preferences 里敏感文本的 HUKS AES-256-GCM 加密封装。
 *
 * 用途：草稿正文（AtDraftPersist）等「不适合作 ASSET 短凭据、但也不该明文落 prefs」的
 * 敏感字符串。官方口径：HUKS 管密钥全生命周期（密钥不出安全环境），AES-256-GCM
 * 提供机密性 + 完整性（篡改/错密钥 → 解密失败，不返回垃圾明文）。
 *
 * 密钥：HUKS 别名 `at_box_aes256_gcm_v1`（AES-256；用途 ENCRYPT|DECRYPT；GCM/NoPadding；
 * 与 CredentialVault 的 `at_vault_aes256_gcm_v1` 分开，避免凭据与草稿共用一把密钥）。
 *
 * 密文格式（存 prefs 的字符串）：`sb1:<hex>`；hex 载荷 = HUKS GCM 输出
 * `密文 || aeTag(16B) || nonce(12B)`（官方：不指定 NONCE 时 HUKS 输出「密文 + AEAD + NONCE」，
 * 解密时拆出 NONCE/AE_TAG 传回）。前缀即版本 v1；nonce/tag 随密文一起封装。
 *
 * 降级纪律：加密失败 → 抛错（调用方丢弃本次落盘，绝不回退写明文）；解密失败/格式
 * 不符 → 抛错（调用方按「旧明文/损坏」清键，不展示半截内容）。
 * 依据：官方《使用AES对称密钥（GCM模式）加解密(ArkTS)》《HUKS加解密》(huks-encryption-
 * decryption-arkts / huks-encryption-decryption-overview / huks-key-generation-arkts)。
 */
import { huks } from '@kit.UniversalKeystoreKit';
import { util } from '@kit.ArkTS';
import { errMsg } from '../ErrorText';
import { t, tf } from '../I18n';

const HUKS_BOX_KEY_ALIAS: string = 'at_box_aes256_gcm_v1';
const BOX_PREFIX: string = 'sb1:';
// HUKS GCM 无 NONCE 输出格式：密文 + AEAD(16) + NONCE(12)
const GCM_TAG_LEN: number = 16;
const GCM_NONCE_LEN: number = 12;
// 密钥初始化单飞（并发 seal 首用时不重复 generateKeyItem）；失败复位允许重试
let keyReady: boolean = false;
let keyInit: Promise<void> | null = null;

const SECRET_BOX_PREFIX: string = BOX_PREFIX;

function strToBytes(s: string): Uint8Array {
  return new util.TextEncoder().encodeInto(s);
}

function bytesToStr(b: Uint8Array): string {
  return util.TextDecoder.create('utf-8', { ignoreBOM: true }).decodeToString(b, { stream: false });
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
    throw new Error(t($r('app.string.at_sec_bad_hex')));
  }
  const len: number = hex.length / 2;
  const out: Uint8Array = new Uint8Array(len);
  for (let i = 0; i < len; i++) {
    const n: number = Number.parseInt(hex.substring(i * 2, i * 2 + 2), 16);
    if (isNaN(n)) {
      throw new Error(t($r('app.string.at_sec_hex_parse_fail')));
    }
    out[i] = n;
  }
  return out;
}

async function huksEnsureKey(): Promise<void> {
  if (keyReady) {
    return;
  }
  if (keyInit === null) {
    keyInit = (async (): Promise<void> => {
      const emptyOpts: huks.HuksOptions = { properties: [] };
      const exists: boolean = await huks.hasKeyItem(HUKS_BOX_KEY_ALIAS, emptyOpts);
      if (exists) {
        return;
      }
      const props: huks.HuksParam[] = [
        { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_AES },
        { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_256 },
        {
          tag: huks.HuksTag.HUKS_TAG_PURPOSE,
          value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_ENCRYPT | huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_DECRYPT
        }
      ];
      await huks.generateKeyItem(HUKS_BOX_KEY_ALIAS, { properties: props });
    })();
  }
  const pending: Promise<void> = keyInit;
  try {
    await pending;
    keyReady = true;
    keyInit = null;
  } catch (e) {
    keyInit = null;
    throw e as Error;
  }
}

async function huksEncrypt(plain: string): Promise<Uint8Array> {
  await huksEnsureKey();
  const props: huks.HuksParam[] = [
    { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_AES },
    { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_256 },
    { tag: huks.HuksTag.HUKS_TAG_PURPOSE, value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_ENCRYPT },
    { tag: huks.HuksTag.HUKS_TAG_PADDING, value: huks.HuksKeyPadding.HUKS_PADDING_NONE },
    { tag: huks.HuksTag.HUKS_TAG_BLOCK_MODE, value: huks.HuksCipherMode.HUKS_MODE_GCM }
  ];
  const opts: huks.HuksOptions = { properties: props, inData: strToBytes(plain) };
  const sess: huks.HuksSessionHandle = await huks.initSession(HUKS_BOX_KEY_ALIAS, opts);
  const res: huks.HuksReturnResult = await huks.finishSession(sess.handle, opts);
  const data: Uint8Array | undefined = res.outData;
  if (data === undefined || data.length < GCM_TAG_LEN + GCM_NONCE_LEN + 1) {
    throw new Error(t($r('app.string.at_sec_gcm_enc_empty')));
  }
  return data;
}

async function huksDecrypt(blob: Uint8Array): Promise<string> {
  if (blob.length < GCM_TAG_LEN + GCM_NONCE_LEN + 1) {
    throw new Error(t($r('app.string.at_sec_ct_len')));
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
  const sess: huks.HuksSessionHandle = await huks.initSession(HUKS_BOX_KEY_ALIAS, opts);
  const res: huks.HuksReturnResult = await huks.finishSession(sess.handle, opts);
  const data: Uint8Array | undefined = res.outData;
  if (data === undefined) {
    throw new Error(t($r('app.string.at_sec_gcm_dec_empty')));
  }
  return bytesToStr(data);
}

// 是否为本模块封装的密文（旧版明文值 = false → 调用方按「旧明文丢弃/迁移」处理）
export function isSealed(value: string): boolean {
  return value.startsWith(BOX_PREFIX) && value.length > BOX_PREFIX.length;
}

// 加密（空串 → 空串；失败抛错，绝不回退明文）
export async function seal(plain: string): Promise<string> {
  if (plain.length === 0) {
    return '';
  }
  try {
    const blob: Uint8Array = await huksEncrypt(plain);
    return BOX_PREFIX + bytesToHex(blob);
  } catch (e) {
    throw new Error(tf($r('app.string.at_sec_seal_fail'), errMsg(e as Error)));
  }
}

// 解密（格式不符/篡改/错密钥 → 抛错，不返回半截明文）
export async function open(sealed: string): Promise<string> {
  if (sealed.length === 0) {
    return '';
  }
  if (!isSealed(sealed)) {
    throw new Error(t($r('app.string.at_sec_prefix_missing')));
  }
  try {
    const blob: Uint8Array = hexToBytes(sealed.substring(BOX_PREFIX.length));
    return await huksDecrypt(blob);
  } catch (e) {
    throw new Error(tf($r('app.string.at_sec_open_fail'), errMsg(e as Error)));
  }
}
