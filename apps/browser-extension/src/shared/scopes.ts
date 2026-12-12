export type ScopeKind = 'domain' | 'domain-suffix' | 'ip-cidr';

export interface ScopeOption {
  kind: ScopeKind;
  value: string;
  title: string;
  subtitle: string;
}

export function isIpHost(host: string): boolean {
  const clean = host.replace(/^\[|\]$/g, '');
  return /^[0-9.]+$/.test(clean) || clean.includes(':');
}

/**
 * Mirrors `parentDomain()` from `plugin/RouteEditor.qml`, keeping common two-part
 * public suffixes (e.g. `.co.uk`, `.com.au`) intact.
 */
export function parentDomain(host: string): string {
  const clean = host.trim().toLowerCase().replace(/\.$/, '');
  const parts = clean.split('.').filter(Boolean);
  if (parts.length <= 2) return clean;
  const lastTwo = `${parts[parts.length - 2]}.${parts[parts.length - 1]}`;
  const commonSecondLevel = new Set([
    'co.uk',
    'org.uk',
    'ac.uk',
    'com.au',
    'net.au',
    'co.jp',
    'com.br',
    'com.cn',
    'com.tr',
    'com.ua',
    'co.il',
  ]);
  if (commonSecondLevel.has(lastTwo) && parts.length === 3) {
    return clean;
  }
  return parts.slice(1).join('.');
}

export function buildScopes(input: {
  host: string;
  domainHint?: string;
  name?: string;
}): { scopes: ScopeOption[]; defaultIndex: number } {
  const h = input.host.trim().toLowerCase().replace(/^\[|\]$/g, '');
  const out: ScopeOption[] = [];

  if (isIpHost(h)) {
    if (input.domainHint) {
      const hint = input.domainHint.toLowerCase();
      out.push({
        kind: 'domain-suffix',
        value: hint,
        title: `*.${hint}`,
        subtitle: 'Домен и все поддомены',
      });
      out.push({
        kind: 'domain',
        value: hint,
        title: hint,
        subtitle: 'Только этот хост',
      });
    }
    if (input.name && input.name.toLowerCase() !== input.domainHint?.toLowerCase()) {
      const n = input.name.toLowerCase();
      out.push({
        kind: 'domain',
        value: n,
        title: n,
        subtitle: 'Только этот хост',
      });
    }
    out.push({
      kind: 'ip-cidr',
      value: h,
      title: h,
      subtitle: 'Конкретный IP-адрес',
    });
    return { scopes: out, defaultIndex: 0 };
  }

  const parent = parentDomain(h);
  out.push({
    kind: 'domain',
    value: h,
    title: h,
    subtitle: 'Точный домен',
  });
  out.push({
    kind: 'domain-suffix',
    value: parent,
    title: `*.${parent}`,
    subtitle: 'Домен и все поддомены',
  });
  if (parent !== h) {
    out.push({
      kind: 'domain-suffix',
      value: h,
      title: `*.${h}`,
      subtitle: 'Этот поддомен и ниже',
    });
  }

  return { scopes: out, defaultIndex: 1 };
}

export function formatBytesPerSec(bps: number): string {
  if (!Number.isFinite(bps) || bps <= 0) return '0 B/s';
  const units = ['B/s', 'KB/s', 'MB/s', 'GB/s'];
  let v = bps;
  let i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i += 1;
  }
  return `${v >= 100 || i === 0 ? Math.round(v) : v.toFixed(1)} ${units[i]}`;
}
