import { describe, expect, it } from 'vitest';
import { buildScopes, formatBytesPerSec, isIpHost, parentDomain } from '../src/shared/scopes';

describe('scopes', () => {
  it('computes parentDomain for subdomains and keeps 2-part public suffixes', () => {
    expect(parentDomain('api.sub.example.com')).toBe('sub.example.com');
    expect(parentDomain('cdn.example.com')).toBe('example.com');
    expect(parentDomain('example.com')).toBe('example.com');
    expect(parentDomain('bbc.co.uk')).toBe('bbc.co.uk');
  });

  it('builds domain, domain-suffix, and ip-cidr scopes matching RouteEditor.qml', () => {
    const sub = buildScopes({ host: 'api.github.com' });
    expect(sub.defaultIndex).toBe(1);
    expect(sub.scopes.map((s) => `${s.kind}:${s.value}`)).toEqual([
      'domain:api.github.com',
      'domain-suffix:github.com',
      'domain-suffix:api.github.com',
    ]);

    const ip = buildScopes({ host: '1.1.1.1', domainHint: 'cloudflare.com' });
    expect(isIpHost('1.1.1.1')).toBe(true);
    expect(ip.scopes.map((s) => `${s.kind}:${s.value}`)).toEqual([
      'domain-suffix:cloudflare.com',
      'domain:cloudflare.com',
      'ip-cidr:1.1.1.1',
    ]);
  });

  it('formats bytes per second cleanly', () => {
    expect(formatBytesPerSec(0)).toBe('0 B/s');
    expect(formatBytesPerSec(512)).toBe('512 B/s');
    expect(formatBytesPerSec(1536)).toBe('1.5 KB/s');
    expect(formatBytesPerSec(2 * 1024 * 1024)).toBe('2.0 MB/s');
  });
});
