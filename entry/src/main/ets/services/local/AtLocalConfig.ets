/*
 * 本地插件 · 配置与登录族（AtLocalConfig）（barrel）
 * 实现位于 services/local/config/，本文件仅再导出。
 * 域划分：
 *   - cfgTypes.ets         共享类型与小工具（WireAuth/ProbeRow + wire helper + 诊断类型）
 *   - cfgAuth.ets          鉴权头与摘要族
 *   - cfgAddress.ets       地址合并与凭据视图
 *   - cfgHandlers.ets      配置读写与登录
 *   - cfgImportExport.ets  导出与导入
 *   - cfgProbe.ets         地址探测与分步诊断
 *   - cfgVerify.ets        连通性测试与双验证器
 * 消费方 import 路径零改动：import { ... } from '.../services/local/AtLocalConfig'。
 */

export { WireAuth, ProbeRow } from './config/cfgTypes';
export { handleGetConfig, handleAuthStatus, handlePutConfig, handleLogin } from './config/cfgHandlers';
export { handleExport, handleImport } from './config/cfgImportExport';
export { diagTarget, probeMatrix, probeController } from './config/cfgProbe';
export { handleConfigTest, handleVerifyHigress, handleVerifyController } from './config/cfgVerify';
