/*
 * 同步范围目录选择的纯逻辑（无 UI/网络依赖，node 可抽测）。
 *
 * 语义对齐业界选择性同步（Dropbox Selective sync / OneDrive Choose folders）：
 * 只列文件夹、逐个开关；关掉 = 该文件夹不再同步到本机，云端文件保留。
 * 「递归同步子文件夹」总开关决定导出 glob 是 `<dir>/**`（递归）还是
 * `<dir>/*`（仅直接文件）；引擎 fsInScope 是权威判定。
 *
 * glob 口径与引擎一致：files 根相对路径**全串匹配**（无 files/ 前缀）、
 * `*` 不跨目录、`**` 跨目录、exclude 优先、include 为空回退全量。
 */

export class FsScopeDirNode {
  name: string;
  path: string;
  depth: number;
  children: FsScopeDirNode[];

  constructor(name: string, path: string, depth: number, children: FsScopeDirNode[]) {
    this.name = name;
    this.path = path;
    this.depth = depth;
    this.children = children;
  }
}

// 去重 + 过滤空串 + 排序（ArkTS 禁 Set 展开，用循环）
function fsScopeSortDirs(dirs: string[]): string[] {
  const seen: Set<string> = new Set();
  const out: string[] = [];
  for (const d of dirs) {
    if (d.length > 0 && !seen.has(d)) {
      seen.add(d);
      out.push(d);
    }
  }
  out.sort();
  return out;
}

/** 目录集合 → 树（根节点不入树，根下目录 depth=0；父在前 DFS）。 */
export function fsScopeBuildTree(dirs: string[]): FsScopeDirNode[] {
  const index: Map<string, FsScopeDirNode> = new Map();
  const rootChildren: FsScopeDirNode[] = [];
  const sorted: string[] = fsScopeSortDirs(dirs);
  for (const d of sorted) {
    const segs: string[] = d.split('/').filter((s: string) => s.length > 0);
    let parent: FsScopeDirNode[] = rootChildren;
    let acc: string = '';
    for (let i = 0; i < segs.length; i += 1) {
      acc = acc.length > 0 ? `${acc}/${segs[i]}` : segs[i];
      let node: FsScopeDirNode | undefined = index.get(acc);
      if (node === undefined) {
        node = new FsScopeDirNode(segs[i], acc, i, []);
        index.set(acc, node);
        parent.push(node);
      }
      parent = node.children;
    }
  }
  return rootChildren;
}

/** 树 → 全路径列表（父在前，便于整枝开关）。 */
export function fsScopeFlattenTree(nodes: FsScopeDirNode[], out: string[] = []): string[] {
  for (const n of nodes) {
    out.push(n.path);
    fsScopeFlattenTree(n.children, out);
  }
  return out;
}

/** 镜像/列表条目 rel 集合（files 根相对，如 'docs/a.md'）→ 目录集合。
 * 最后一段 = 文件，其前缀段 join 才是目录；根下文件不产生目录。 */
export function fsScopeEntriesToDirs(rels: string[]): string[] {
  const out: Set<string> = new Set();
  for (const rel of rels) {
    const p: string = String(rel ?? '').replace(/^\/+/, '');
    const segs: string[] = p.split('/').filter((s: string) => s.length > 0);
    for (let i = 1; i < segs.length; i += 1) {
      out.add(segs.slice(0, i).join('/'));
    }
  }
  const arr: string[] = [];
  out.forEach((d: string): void => {
    arr.push(d);
  });
  return arr.sort();
}

/** 目录开关 → include glob（引擎权威判定；递归/非递归两态，无 files/ 前缀）。
 *
 * 规则（selection 键缺失 = 开；'' = 根）：
 * - 根与全部目录都开 + 递归 → 单条 `**`（覆盖全部含根下文件）；
 * - 否则：根开 → `*`（根下直接文件）；每个「生效且在递归模式下未被已选
 *   祖先覆盖」的目录 d → `d/**`（递归）或 `d/*`（非递归）；
 * - 全关 → `[]`（调用方配 exclude=`**` 表达「一个都不同步」，
 *   因为 include 为空时引擎回退默认 `**`）。
 */
export function fsScopeSelectionToInclude(
  selection: Map<string, boolean>,
  recursive: boolean,
  dirs: string[],
): string[] {
  const all: string[] = fsScopeSortDirs(dirs);
  const rawOn = (p: string): boolean => selection.get(p) !== false;
  const ancestorOff = (p: string): boolean => {
    // 根开关（''）是全部目录的祖先：根关 → 其后代一律不同步。
    if (p !== '' && !rawOn('')) {
      return true;
    }
    const segs: string[] = p.split('/');
    for (let i = 1; i < segs.length; i += 1) {
      if (!rawOn(segs.slice(0, i).join('/'))) {
        return true;
      }
    }
    return false;
  };
  const isOn = (p: string): boolean => rawOn(p) && !ancestorOff(p);
  const rootOn: boolean = rawOn('');
  if (rootOn && all.every((d: string) => isOn(d)) && recursive) {
    return ['**'];
  }
  const inc: Set<string> = new Set();
  if (rootOn) {
    inc.add('*');
  }
  for (const d of all) {
    if (!isOn(d)) {
      continue;
    }
    if (recursive) {
      // 递归：任一祖先已选 → 覆盖，跳过。
      let covered: boolean = false;
      const segs: string[] = d.split('/');
      for (let i = 1; i < segs.length; i += 1) {
        if (isOn(segs.slice(0, i).join('/'))) {
          covered = true;
          break;
        }
      }
      if (covered) {
        continue;
      }
      inc.add(`${d}/**`);
    } else {
      inc.add(`${d}/*`);
    }
  }
  const res: string[] = [];
  inc.forEach((g: string): void => {
    res.push(g);
  });
  return res.sort();
}
