/*
 * 日志脱敏工具（安全加固）。
 *
 * 安全规则：hilog / console 只允许打印「非敏感摘要」——
 * 绝不打印 token / 密码 / secret / Authorization 头 / Cookie / 会话；地址只打印
 * 去凭据后的 URL（userinfo、query、fragment 全部剥掉，防止用户误把
 * `user:pass@host` 或 `?token=...` 填进地址后进日志/证据截图）。
 *
 * 本文件零依赖（不引任何 kit），供 ConnectionStore / AccountStore / cfgProbe /
 * cfgVerify / AtLocalTeams 等日志点共用；纯函数可被 Node 自测抽取验证。
 */

// 日志用 URL 脱敏：剥 query / fragment / userinfo；保留 scheme + host[:port] + path。
export function redactUrlForLog(raw: string): string {
  let s: string = raw.trim();
  if (s.length === 0) {
    return '';
  }
  const q: number = s.indexOf('?');
  if (q >= 0) {
    s = s.substring(0, q);
  }
  const h: number = s.indexOf('#');
  if (h >= 0) {
    s = s.substring(0, h);
  }
  const scheme: number = s.indexOf('://');
  if (scheme >= 0) {
    const hostStart: number = scheme + 3;
    const slash: number = s.indexOf('/', hostStart);
    const hostEnd: number = slash >= 0 ? slash : s.length;
    const at: number = s.lastIndexOf('@', hostEnd - 1);
    if (at >= hostStart) {
      s = s.substring(0, hostStart) + s.substring(at + 1);
    }
  } else {
    // 无 scheme 的 `user:pass@host` 形态同样剥掉 userinfo（host 段首个 '/' 之前）
    const slash2: number = s.indexOf('/');
    const hostEnd2: number = slash2 >= 0 ? slash2 : s.length;
    const at2: number = s.lastIndexOf('@', hostEnd2 - 1);
    if (at2 >= 0) {
      s = s.substring(at2 + 1);
    }
  }
  return s;
}
