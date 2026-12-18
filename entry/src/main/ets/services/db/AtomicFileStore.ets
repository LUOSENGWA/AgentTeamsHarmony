/*
 * AtomicFileStore.ets —— 关键配置落盘的原子写（tmp + rename）与读回。
 *
 * 背景（「配置会莫名其妙可能崩溃后丢」）：preferences flush 是异步入原文件的写，
 * 进程中途被杀可能留下半写文件；且备份键与主键同处一个 prefs 文件，文件损坏时两份同灭。
 * 配置双写第二份用原子写：目标文件恒为「整份旧内容」或「整份新内容」
 * （POSIX rename(2) 同卷原子），永远不会半写——启动自愈阶梯的兜底副本。
 *
 * tmp 文件必须与目标同目录（同一文件系统 / 同一卷），否则 rename 退化为
 * 跨设备 copy+delete，原子性丢失。
 */

import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { errMsg } from '../ErrorText';

const LOG_DOMAIN: number = 0xFF00;
const LOG_TAG: string = 'atFileStore';

// 原子写文本：同目录 tmp → 写全 → close → rename 覆盖目标。
// 失败抛错（调用方定降级策略）；失败不留残渣（tmp 清理）。
export function atomicWriteText(dirPath: string, fileName: string, data: string): void {
  const target: string = `${dirPath}/${fileName}`;
  const tmp: string = `${dirPath}/${fileName}.tmp`;
  let f: fileIo.File | null = null;
  try {
    f = fileIo.openSync(tmp, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    const written: number = fileIo.writeSync(f.fd, data);
    if (written !== data.length) {
      throw new Error(`partial write: ${written}/${data.length}`);
    }
    fileIo.closeSync(f);
    f = null;
    fileIo.renameSync(tmp, target);
  } catch (e) {
    if (f !== null) {
      try {
        fileIo.closeSync(f);
      } catch (ce) {
        // close 失败不覆盖原错误
      }
    }
    try {
      fileIo.unlinkSync(tmp);
    } catch (ue) {
      // tmp 可能尚未创建
    }
    hilog.error(LOG_DOMAIN, LOG_TAG, 'atomicWrite %{public}s FAIL: %{public}s', fileName, errMsg(e as Error));
    throw new Error(`atomicWrite ${fileName} failed`);
  }
}

// 读全文；缺失 / 不可读 / 读不全 → null（半读内容不可用，宁缺毋滥）。
export function readTextOrNull(dirPath: string, fileName: string): string | null {
  const path: string = `${dirPath}/${fileName}`;
  let f: fileIo.File | null = null;
  try {
    f = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    const stat: fileIo.Stat = fileIo.statSync(path);
    if (stat.size === 0) {
      return '';
    }
    const buf: ArrayBuffer = new ArrayBuffer(stat.size);
    let off: number = 0;
    while (off < stat.size) {
      const got: number = fileIo.readSync(f.fd, buf, { offset: off });
      if (got <= 0) {
        break;
      }
      off += got;
    }
    if (off !== stat.size) {
      return null;
    }
    return util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buf));
  } catch (e) {
    return null;
  } finally {
    if (f !== null) {
      try {
        fileIo.closeSync(f);
      } catch (ce) {
        // 忽略
      }
    }
  }
}

// 删文件；缺失 / 删除失败静默（清理场景不因此阻塞）。
export function deleteTextFile(dirPath: string, fileName: string): void {
  try {
    fileIo.unlinkSync(`${dirPath}/${fileName}`);
  } catch (e) {
    // 缺失或删不掉：不阻塞
  }
}
