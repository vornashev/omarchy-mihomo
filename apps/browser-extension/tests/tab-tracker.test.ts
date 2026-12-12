import { describe, expect, it } from 'vitest';
import { TabTracker } from '../src/background/tab-tracker';

describe('TabTracker', () => {
  it('counts unique failed domains and ignores aborted/adblock errors', () => {
    const t = new TabTracker();
    t.resetTab(1, 'https://example.com/');

    // Ignored noise
    expect(
      t.recordError({
        tabId: 1,
        url: 'https://ads.example.com/pixel.js',
        error: 'net::ERR_BLOCKED_BY_CLIENT',
        isMainFrame: false,
      })
    ).toBe(false);
    expect(
      t.recordError({
        tabId: 1,
        url: 'https://example.com/cancel',
        error: 'net::ERR_ABORTED',
        isMainFrame: false,
      })
    ).toBe(false);

    // Two network errors on the same domain count as 1 failed domain
    expect(
      t.recordError({
        tabId: 1,
        url: 'https://api.blocked.org/v1',
        error: 'net::ERR_CONNECTION_TIMED_OUT',
        isMainFrame: false,
      })
    ).toBe(true);
    expect(
      t.recordError({
        tabId: 1,
        url: 'https://api.blocked.org/v2',
        error: 'net::ERR_CONNECTION_RESET',
        isMainFrame: false,
      })
    ).toBe(true);

    // Separate domain with HTTP 451
    expect(
      t.recordCompleted({
        tabId: 1,
        url: 'https://cdn.geo.net/app.js',
        statusCode: 451,
        isMainFrame: false,
      })
    ).toBe(true);

    // Healthy domain
    expect(
      t.recordCompleted({
        tabId: 1,
        url: 'https://example.com/',
        statusCode: 200,
        isMainFrame: true,
      })
    ).toBe(false);

    const snap = t.getSnapshot(1);
    expect(snap.failedDomainCount).toBe(2);
    expect(snap.networkFailedDomainCount).toBe(1);
    expect(snap.httpFailedDomainCount).toBe(1);
    expect(t.badgeFor(1)).toEqual({ text: '2', color: '#e05252' });

    // Turning off HTTP error counting drops badge to 1 (network only)
    t.setIncludeHttpErrors(false);
    expect(t.getSnapshot(1).failedDomainCount).toBe(1);
    expect(t.badgeFor(1)).toEqual({ text: '1', color: '#e05252' });
  });

  it('uses amber badge when only HTTP 403/451/5xx errors occur and resets on navigation', () => {
    const t = new TabTracker();
    t.resetTab(2, 'https://site.test/');
    t.recordCompleted({
      tabId: 2,
      url: 'https://site.test/api',
      statusCode: 403,
      isMainFrame: false,
    });
    expect(t.badgeFor(2)).toEqual({ text: '1', color: '#d99b26' });

    t.resetTab(2, 'https://other.test/');
    expect(t.getSnapshot(2).failedDomainCount).toBe(0);
    expect(t.badgeFor(2).text).toBe('');
  });
});
