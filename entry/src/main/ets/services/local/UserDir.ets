/*
 * 个人目录（公共 Documents）访问 —— 权限申请 / 路径解析 / 镜像根切换。
 *
 * 路线依据 = 真机验证结论（tablet，API 26）：
 *  - requestPermissionsFromUser(READ_WRITE_DOCUMENTS_DIRECTORY) → authResults=[0]
 *    且弹系统授权窗；重启后 checkAccessTokenSync 仍 GRANTED（无需重复申请）
 *  - 设备能力：canIUse(FolderObtain)=true，getUserDocumentDir()=/storage/Users/currentUser/Documents
 *  - mkdir(<Documents>/AgentTeams) 成功（二次调用 EEXIST 忽略）；写 probe.txt 成功
 *  - listFileSync 看到 probe.txt
 * 与 picker 目录 URI 不同，公共目录是**真实路径**：mkdir/open 都可用（picker 的
 * ENOENT 只在 URI 上复现）。
 *
 * 权限声明见 module.json5（user_grant / normal；PC/2in1 | Tablet）。设备不支持
 * 能力或用户拒绝时一律回落到沙箱根，调用方（FileSyncState.fsMirrorRoot）无需感知。
 */

import { common, abilityAccessCtrl, bundleManager, Permissions, PermissionRequestResult } from '@kit.AbilityKit';
import { Environment, fileIo } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fsSetUserMirrorRoot, fsUserMirrorRoot } from './FileSyncState';

const LOG_DOMAIN: number = 0xFF00;
const LOG_TAG: string = 'atUserDir';

// 公共目录下本应用的同步子目录（用户可见：个人/文档/AgentTeams）
const USER_SUB_DIR: string = 'AgentTeams';
// fileIo EEXIST（已存在 = 目标态）
const ERR_EXIST: number = 13900015;

export const USER_DIR_PERM: Permissions = 'ohos.permission.READ_WRITE_DOCUMENTS_DIRECTORY';

// 失败三分类（UI 文案按此分支；ok 只在成功时出现）
export enum UserDirReason {
  OK = 'ok',
  UNSUPPORTED = 'unsupported',
  DENIED = 'denied',
  IO = 'io'
}

export class UserDirAccess {
  ok: boolean = false;
  // 成功时的同步根（<Documents>/AgentTeams）
  path: string = '';
  reason: UserDirReason = UserDirReason.OK;
}

function errDesc(e: Object): string {
  const be: BusinessError = e as BusinessError;
  const code: number = typeof be.code === 'number' ? be.code : -1;
  return `code=${code} msg=${be.message}`;
}

// 设备能力：FolderObtain（2in1 13+ / tablet 26.0.0+；phone 无）
export function userDirSupported(): boolean {
  return canIUse('SystemCapability.FileManagement.File.Environment.FolderObtain');
}

// 当前授权态（纯查询，不弹窗）：checkAccessTokenSync 需要本应用 tokenId
export function userDirGranted(): boolean {
  try {
    const info: bundleManager.BundleInfo = bundleManager.getBundleInfoForSelfSync(
      bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
    const st: abilityAccessCtrl.GrantStatus = abilityAccessCtrl.createAtManager()
      .checkAccessTokenSync(info.appInfo.accessTokenId, USER_DIR_PERM);
    return st === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'check grant fail: %{public}s', errDesc(e as Object));
    return false;
  }
}

// 同步根 = <Documents>/AgentTeams（确保存在；EEXIST 视为成功）。
// 返回 '' = 不可用（不支持 / 无权限导致 IO 失败），调用方回落沙箱。
export function userSyncRoot(): string {
  if (!userDirSupported()) {
    return '';
  }
  try {
    const doc: string = Environment.getUserDocumentDir();
    if (doc.length === 0) {
      return '';
    }
    const root: string = `${doc}/${USER_SUB_DIR}`;
    try {
      fileIo.accessSync(root);
    } catch (e) {
      try {
        fileIo.mkdirSync(root);
      } catch (e2) {
        const be: BusinessError = e2 as BusinessError;
        if (be.code !== ERR_EXIST) {
          hilog.warn(LOG_DOMAIN, LOG_TAG, 'mkdir sync root fail: %{public}s', errDesc(e2 as Object));
          return '';
        }
      }
    }
    return root;
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'get user document dir fail: %{public}s', errDesc(e as Object));
    return '';
  }
}

// 申请/确认访问并解析同步根。已有授权不弹窗（spike 验证：重启后即 GRANTED）。
export async function ensureUserDirAccess(ctx: common.UIAbilityContext): Promise<UserDirAccess> {
  const res: UserDirAccess = new UserDirAccess();
  if (!userDirSupported()) {
    res.reason = UserDirReason.UNSUPPORTED;
    return res;
  }
  if (!userDirGranted()) {
    try {
      const mgr: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager();
      const r: PermissionRequestResult = await mgr.requestPermissionsFromUser(ctx, [USER_DIR_PERM]);
      if (r.authResults.length === 0 || r.authResults[0] !== 0) {
        res.reason = UserDirReason.DENIED;
        return res;
      }
    } catch (e) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'request permission fail: %{public}s', errDesc(e as Object));
      res.reason = UserDirReason.DENIED;
      return res;
    }
  }
  const root: string = userSyncRoot();
  if (root.length === 0) {
    res.reason = UserDirReason.IO;
    return res;
  }
  res.ok = true;
  res.path = root;
  return res;
}

// 按「用户偏好 + 当前授权态」切换镜像根（不申请权限，纯判定）。
// 返回 true = 生效根为公共目录；false = 沙箱。
export function applyMirrorRoot(preferUserDir: boolean): boolean {
  if (preferUserDir) {
    const root: string = userDirGranted() ? userSyncRoot() : '';
    if (root.length > 0) {
      fsSetUserMirrorRoot(root);
      return true;
    }
  }
  fsSetUserMirrorRoot('');
  return false;
}

// 当前生效的用户目录根（'' = 沙箱）
export function activeUserSyncRoot(): string {
  return fsUserMirrorRoot();
}
