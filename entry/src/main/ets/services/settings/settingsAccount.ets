/*
 * 设置页 · 账号与服务器分区派生。
 *
 * 分区行摘要 = 当前 `账号 · 部署 host`：
 *   - 账号本地名优先取内存连接的最新 userId（切账号瞬间也先显示目标账号）；未登录/未配置 →
 *     「未登录账号」占位，不伪造账号；
 *   - 部署 host 取统一入口优先（双槽：内网入口 → 外网入口），其次 Matrix / Controller
 *     首个非空地址（空槽跳过）；
 *     全空 = ''（不显示假 host）；host 缺失时只显账号，不拼孤立分隔符。
 * 仅做「conn/cfg → 摘要文案」，弹窗打开/关闭仍由页面壳接线（AccountCenter 复用）。
 */
import { AtConnection } from '../ConnectionStore';
import { AtWorkbenchConfig } from '../AtConfig';
import { hostOfUrl, localPartOf } from '../AccountStore';
import { t } from '../I18n';

// 当前账号本地名（优先取内存连接的最新 userId，切账号瞬间也先显示目标账号；
// 未登录/未配置 → 「未登录账号」占位，不伪造账号）。
export function accountNameTextOf(conn: AtConnection | null, cfg: AtWorkbenchConfig | null): string {
  let raw: string = '';
  if (conn !== null && conn.matrix.userId.length > 0) {
    raw = conn.matrix.userId;
  } else if (cfg !== null) {
    raw = cfg.matrixUserId;
  }
  const local: string = localPartOf(raw);
  return local.length > 0 ? local : t($r('app.string.at_accounts_none'));
}

// 列表里首个非空地址（跳过空槽：分地址两槽允许内网/外网之一为空）。
export function firstUrlOf(list: string[]): string {
  for (const raw of list) {
    const u: string = raw.trim();
    if (u.length > 0) {
      return u;
    }
  }
  return '';
}

// 当前部署 host：统一入口优先，其次 Matrix / Controller 首个非空地址；全空 = ''（不显示假 host）。
export function deployHostTextOf(conn: AtConnection | null, cfg: AtWorkbenchConfig | null): string {
  let url: string = '';
  if (conn !== null) {
    url = conn.entryUrl.trim();
    if (url.length === 0 && conn.entryUrlWan) {
      url = conn.entryUrlWan.trim();
    }
    if (url.length === 0) {
      for (const a of conn.matrixHomeservers) {
        if (a.url.trim().length > 0) {
          url = a.url.trim();
          break;
        }
      }
    }
    if (url.length === 0) {
      for (const a of conn.controllerUrls) {
        if (a.url.trim().length > 0) {
          url = a.url.trim();
          break;
        }
      }
    }
  }
  if (url.length === 0 && cfg !== null) {
    url = cfg.entryUrl.trim();
    if (url.length === 0 && cfg.entryUrlWan) {
      url = cfg.entryUrlWan.trim();
    }
    if (url.length === 0) {
      url = firstUrlOf([cfg.matrixLan, cfg.matrixWan,
        cfg.controllerLan, cfg.controllerWan]);
    }
  }
  return hostOfUrl(url);
}

// 分区行摘要：当前 `账号 · 部署 host`（host 缺失时只显账号，不拼孤立分隔符）。
export function accountSummaryOf(conn: AtConnection | null, cfg: AtWorkbenchConfig | null): string {
  const name: string = accountNameTextOf(conn, cfg);
  const host: string = deployHostTextOf(conn, cfg);
  return host.length > 0 ? `${name} · ${host}` : name;
}
