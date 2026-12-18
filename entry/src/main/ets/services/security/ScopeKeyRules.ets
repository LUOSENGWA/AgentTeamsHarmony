/*
 * 存储作用域键规则 —— 纯函数、零依赖，供 SecurityMigration 与
 * 源码级自测共用。
 *
 * 新 key 形态：`<prefix>:s<12 hex serverKey>:<mxid>...`（storageAcctOf = serverKey:mxid）；
 * 旧 key（裸 mxid / 全局 / 无 serverKey）不匹配新形态 → 升级时整清（不迁移，避免把
 * 旧部署内容带进新作用域）。新键一律保留（幂等，重复迁移不误删当前数据）。
 */
const NEW_SCOPE_PREFIX: RegExp = /^[a-z-]+:s[0-9a-f]{12}:/;
const NEW_SCOPE_ROOM_TOOLS: RegExp = /^room-tools:s[0-9a-f]{12}:/;
const NEW_SCOPE_KB: RegExp = /^kb-state-v1:s[0-9a-f]{12}:/;
const NEW_SCOPE_DRAFT: RegExp = /^room-draft:s[0-9a-f]{12}:/;

// UI 账号作用域偏好（收藏/置顶/排序）：files-view / dag-* 设备级键不在本函数范围
export function isLegacyUiPrefKey(key: string): boolean {
  const isAccountPref: boolean = key === 'favorites' || key.startsWith('favorites:') ||
    key === 'pinned' || key.startsWith('pinned:') ||
    key === 'room-sort' || key.startsWith('room-sort:');
  return isAccountPref && !NEW_SCOPE_PREFIX.test(key);
}

export function isLegacyDraftKey(key: string): boolean {
  return key.startsWith('room-draft:') && !NEW_SCOPE_DRAFT.test(key);
}

export function isLegacyRoomToolsKey(key: string): boolean {
  return key.startsWith('room-tools:') && !NEW_SCOPE_ROOM_TOOLS.test(key);
}

export function isLegacyKbStateKey(key: string): boolean {
  // 旧版还有无账号后缀的全局键 `kb-state-v1`；一并按旧键清
  const oldKb: boolean = key === 'kb-state-v1' || key.startsWith('kb-state-v1:');
  return oldKb && !NEW_SCOPE_KB.test(key);
}
