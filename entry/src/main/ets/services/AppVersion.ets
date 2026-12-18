/*
 * 应用版本单一事实源（0.5.1 起）。
 *
 * 背景：早期版本号曾分散在多处且不一致；现统一收口到本模块：
 *   · 首页版本串（HomePane）来自 manifest versionName = AppScope/app.json5；
 *   · 自检页（AtLocalSelfcheck）与本地 /health（AtLocalOps）来自本常量；
 * 两处必须与 AppScope/app.json5 的 versionName 保持一致，换版本时同步：
 *   本文件 APP_VERSION、AppScope/app.json5 的 versionName + versionCode（必须递增，
 *   否则 launcher 按 bundleName+versionCode 缓存的图标不刷新）。
 */
export const APP_VERSION: string = '0.5.1 beta1';
