/*
 * 本地插件 · 远端团队知识库（AtLocalKb）（barrel）
 * 实现位于 services/local/kb/，本文件仅再导出。
 * 域划分：
 *   - kbTypes.ets      共享常量与基础类型
 *   - kbUtil.ets       通用小工具
 *   - kbCtl.ets        Controller/Docker 拨号面
 *   - kbWsf.ets        工作区探测与兜底/批量读
 *   - kbCompute.ets    端点计算体
 *   - kbGraph.ets      图谱计算与 TTL 缓存门
 *   - kbHandlers.ets   八端点 handler
 * 消费方 import 路径零改动：import { ... } from '.../services/local/AtLocalKb'。
 */

export { KB_MAX_FILE, KbHttpError, Entry, CtlJsonResult, DockerResult, TarFirstFile, KbTokenBase } from './kb/kbTypes';
export { kbErr, kbIsSensitive } from './kb/kbUtil';
export { kbRequireToken, kbDocker, kbExecFull, ctlJson, kbFindList, tarFirstFile } from './kb/kbCtl';
export { handleKbAgents, handleKbTree, handleKbLs, handleKbFile, handleKbFilesBatch, handleKbGraph, handleKbSearch, handleKbGraphMerged } from './kb/kbHandlers';
