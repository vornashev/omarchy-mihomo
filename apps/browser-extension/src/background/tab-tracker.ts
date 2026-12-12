import { classifyHttpStatus, classifyNetworkError, isIgnoredBrowserError } from '../shared/errors';
import type { DomainRequestRecord, FailureKind, TabSnapshot } from '../shared/types';

interface TabBucket {
  url: string;
  mainHost: string;
  domains: Map<string, DomainRequestRecord>;
}

const MAX_DOMAINS_PER_TAB = 250;

export function parseHttpUrl(raw: string): { host: string; port: number } | null {
  try {
    const u = new URL(raw);
    if (u.protocol !== 'http:' && u.protocol !== 'https:') return null;
    if (!u.hostname) return null;
    const port = u.port ? Number(u.port) : u.protocol === 'https:' ? 443 : 80;
    return { host: u.hostname.toLowerCase(), port };
  } catch {
    return null;
  }
}

export class TabTracker {
  private tabs = new Map<number, TabBucket>();
  private includeHttpErrors = true;

  setIncludeHttpErrors(include: boolean): void {
    this.includeHttpErrors = include;
  }

  getIncludeHttpErrors(): boolean {
    return this.includeHttpErrors;
  }

  resetTab(tabId: number, url = ''): void {
    const parsed = parseHttpUrl(url);
    this.tabs.set(tabId, {
      url,
      mainHost: parsed?.host ?? '',
      domains: new Map(),
    });
  }

  removeTab(tabId: number): void {
    this.tabs.delete(tabId);
  }

  clearTab(tabId: number): void {
    const existing = this.tabs.get(tabId);
    if (!existing) return;
    existing.domains.clear();
  }

  recordCompleted(input: {
    tabId: number;
    url: string;
    statusCode: number;
    isMainFrame: boolean;
    now?: number;
  }): boolean {
    if (input.tabId < 0) return false;
    const parsed = parseHttpUrl(input.url);
    if (!parsed) return false;

    const bucket = this.ensureBucket(input.tabId, input.url, parsed.host, input.isMainFrame);
    const rec = this.ensureDomain(bucket, parsed.host, parsed.port, input.url, input.isMainFrame);
    rec.totalCount += 1;
    rec.lastStatus = input.statusCode;
    rec.lastUrl = input.url;
    rec.lastAt = input.now ?? Date.now();
    if (input.isMainFrame) rec.isMainFrame = true;

    const httpKind = classifyHttpStatus(input.statusCode);
    if (httpKind) {
      rec.httpFailedCount += 1;
      rec.failedCount += 1;
      rec.lastKind = httpKind;
      rec.lastError = `HTTP ${input.statusCode}`;
      rec.kinds[httpKind] = (rec.kinds[httpKind] ?? 0) + 1;
      return true;
    }
    return false;
  }

  recordError(input: {
    tabId: number;
    url: string;
    error: string;
    isMainFrame: boolean;
    now?: number;
  }): boolean {
    if (input.tabId < 0) return false;
    if (isIgnoredBrowserError(input.error)) return false;
    const parsed = parseHttpUrl(input.url);
    if (!parsed) return false;

    const bucket = this.ensureBucket(input.tabId, input.url, parsed.host, input.isMainFrame);
    const rec = this.ensureDomain(bucket, parsed.host, parsed.port, input.url, input.isMainFrame);
    const kind: FailureKind = classifyNetworkError(input.error);

    rec.totalCount += 1;
    rec.failedCount += 1;
    rec.networkFailedCount += 1;
    rec.lastError = input.error;
    rec.lastKind = kind;
    rec.lastUrl = input.url;
    rec.lastAt = input.now ?? Date.now();
    rec.kinds[kind] = (rec.kinds[kind] ?? 0) + 1;
    if (input.isMainFrame) rec.isMainFrame = true;
    return true;
  }

  getSnapshot(tabId: number, fallbackUrl = ''): TabSnapshot {
    const bucket = this.tabs.get(tabId);
    const url = bucket?.url || fallbackUrl;
    const mainHost = bucket?.mainHost || parseHttpUrl(url)?.host || '';
    const all = bucket ? Array.from(bucket.domains.values()) : [];

    let networkFailedDomainCount = 0;
    let httpFailedDomainCount = 0;

    for (const d of all) {
      if (d.networkFailedCount > 0) {
        networkFailedDomainCount += 1;
      } else if (this.includeHttpErrors && d.httpFailedCount > 0) {
        httpFailedDomainCount += 1;
      }
    }

    const failedDomainCount = networkFailedDomainCount + httpFailedDomainCount;

    // Sort: network failures first, then HTTP failures, then main frame, then most recent.
    all.sort((a, b) => {
      const aFail = this.effectiveFailedCount(a) > 0 ? 1 : 0;
      const bFail = this.effectiveFailedCount(b) > 0 ? 1 : 0;
      if (aFail !== bFail) return bFail - aFail;
      if (a.networkFailedCount > 0 !== b.networkFailedCount > 0) {
        return b.networkFailedCount - a.networkFailedCount;
      }
      if (a.isMainFrame !== b.isMainFrame) return a.isMainFrame ? -1 : 1;
      return b.lastAt - a.lastAt;
    });

    return {
      tabId,
      url,
      mainHost,
      domains: all,
      failedDomainCount,
      networkFailedDomainCount,
      httpFailedDomainCount,
    };
  }

  badgeFor(tabId: number): { text: string; color: string } {
    const snap = this.getSnapshot(tabId);
    if (snap.failedDomainCount <= 0) {
      return { text: '', color: '#3b82f6' };
    }
    const text = snap.failedDomainCount > 99 ? '99+' : String(snap.failedDomainCount);
    const color = snap.networkFailedDomainCount > 0 ? '#e05252' : '#d99b26';
    return { text, color };
  }

  effectiveFailedCount(rec: DomainRequestRecord): number {
    return this.includeHttpErrors ? rec.failedCount : rec.networkFailedCount;
  }

  private ensureBucket(tabId: number, url: string, host: string, isMainFrame: boolean): TabBucket {
    let bucket = this.tabs.get(tabId);
    if (!bucket) {
      bucket = { url: isMainFrame ? url : '', mainHost: isMainFrame ? host : '', domains: new Map() };
      this.tabs.set(tabId, bucket);
    } else if (isMainFrame) {
      bucket.url = url;
      bucket.mainHost = host;
    }
    return bucket;
  }

  private ensureDomain(
    bucket: TabBucket,
    host: string,
    port: number,
    url: string,
    isMainFrame: boolean
  ): DomainRequestRecord {
    let rec = bucket.domains.get(host);
    if (!rec) {
      if (bucket.domains.size >= MAX_DOMAINS_PER_TAB) {
        // Evict oldest non-failing entry if possible.
        for (const [k, v] of bucket.domains) {
          if (v.failedCount === 0) {
            bucket.domains.delete(k);
            break;
          }
        }
      }
      rec = {
        host,
        port,
        totalCount: 0,
        failedCount: 0,
        networkFailedCount: 0,
        httpFailedCount: 0,
        kinds: {},
        lastUrl: url,
        lastAt: Date.now(),
        isMainFrame,
      };
      bucket.domains.set(host, rec);
    }
    return rec;
  }
}
