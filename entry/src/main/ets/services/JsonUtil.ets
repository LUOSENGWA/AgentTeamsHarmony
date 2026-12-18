/*
 * JSON 取值小工具 —— ArkTS 里 JSON.parse 的返回值是 Object，动态形状只能按
 * Record<string, Object> 逐字段取（平台/社区接口字段名多为 snake_case）。
 * 统一收口，避免各处重复写类型判定。
 */

export function objOf(value: Object): Record<string, Object> | null {
  if (value === undefined || value === null || typeof value !== 'object' || Array.isArray(value)) {
    return null;
  }
  return value as Record<string, Object>;
}

export function strOf(o: Record<string, Object>, key: string, fallback: string): string {
  const v: Object = o[key];
  return typeof v === 'string' ? v as string : fallback;
}

export function numOf(o: Record<string, Object>, key: string, fallback: number): number {
  const v: Object = o[key];
  return typeof v === 'number' ? v as number : fallback;
}

export function boolOf(o: Record<string, Object>, key: string, fallback: boolean): boolean {
  const v: Object = o[key];
  return typeof v === 'boolean' ? v as boolean : fallback;
}

// presence 标志：boolOf 的 fallback 会吞掉「字段缺失」与「字段=false」两种
// 语义（envEditable 三态门控需要区分，Web WorkerEnvPanel.tsx:373-376 同）
export function hasBoolField(o: Record<string, Object>, key: string): boolean {
  return typeof o[key] === 'boolean';
}

export function strArrOf(o: Record<string, Object>, key: string): string[] {
  const v: Object = o[key];
  const out: string[] = [];
  if (Array.isArray(v)) {
    for (const item of v as Object[]) {
      if (typeof item === 'string') {
        out.push(item as string);
      }
    }
  }
  return out;
}

// Record 取值形式（AtConfig / AtWorkflow / ConnectionStore 三处同文私拷贝收口）：缺失/非数组 = []
export function arrOf(o: Record<string, Object>, key: string): Object[] {
  const v: Object = o[key];
  return Array.isArray(v) ? v as Object[] : [];
}

// ---------- 对任意取值点的 wire 判定（原 services/local 五处同文私拷贝收口） ----------

export function recOf(v: Object | undefined): Record<string, Object> | null {
  if (v === undefined || v === null) {
    return null;
  }
  return objOf(v);
}

export function arrVal(v: Object | undefined): Object[] | null {
  if (v === undefined || v === null || !Array.isArray(v)) {
    return null;
  }
  return v as Object[];
}

export function strVal(v: Object | undefined, fallback: string): string {
  return typeof v === 'string' ? v as string : fallback;
}

export function numVal(v: Object | undefined, fallback: number): number {
  return typeof v === 'number' ? v as number : fallback;
}
