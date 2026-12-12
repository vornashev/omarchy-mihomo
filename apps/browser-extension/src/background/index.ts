import { ext, supportsPanel } from '../shared/browser';
import type { BackgroundSnapshot, BgMessage, ExtensionSettings } from '../shared/types';
import { NativeClient } from './native-client';
import { applyOpenMode, registerAction } from './open-mode';
import { TabTracker } from './tab-tracker';

const SETTINGS_KEY = 'omm_ext_settings';
const DEFAULT_SETTINGS: ExtensionSettings = {
  openMode: 'popup',
  includeHttpErrors: true,
};

let settings: ExtensionSettings = { ...DEFAULT_SETTINGS };
const tracker = new TabTracker();
const views = new Map<chrome.runtime.Port, number>();

const client = new NativeClient({
  onStateChange: () => {
    void updateActiveTabBadge();
    broadcastSnapshot();
  },
});

async function loadSettings(): Promise<void> {
  const stored = await ext.storage.local.get(SETTINGS_KEY).catch(() => null);
  const saved = stored?.[SETTINGS_KEY] as Partial<ExtensionSettings> | undefined;
  settings = {
    openMode: supportsPanel && saved?.openMode === 'panel' ? 'panel' : 'popup',
    includeHttpErrors: saved?.includeHttpErrors ?? DEFAULT_SETTINGS.includeHttpErrors,
  };
  tracker.setIncludeHttpErrors(settings.includeHttpErrors);
  try {
    await applyOpenMode(settings.openMode);
  } catch {
    settings.openMode = 'popup';
    await applyOpenMode('popup').catch(console.error);
  }
}

async function saveSettings(patch: Partial<ExtensionSettings>): Promise<void> {
  const next = { ...settings, ...patch };
  const changeMode = next.openMode !== settings.openMode;
  try {
    if (changeMode) await applyOpenMode(next.openMode);
    await ext.storage.local.set({ [SETTINGS_KEY]: next });
  } catch (error) {
    if (changeMode) await applyOpenMode(settings.openMode).catch(console.error);
    throw error;
  }
  settings = next;
  tracker.setIncludeHttpErrors(settings.includeHttpErrors);
  await updateActiveTabBadge();
  broadcastSnapshot();
}

registerAction();
const ready = loadSettings();
let settingsWrite = ready;
// Wake the event page on browser restart to restore the saved toolbar action.
ext.runtime.onStartup.addListener(() => ready);

async function updateBadgeForTab(tabId: number): Promise<void> {
  if (tabId < 0) return;
  try {
    const badge = tracker.badgeFor(tabId);
    if (!client.connection.daemonConnected && badge.text === '') {
      await ext.action.setBadgeText({ tabId, text: '!' });
      await ext.action.setBadgeBackgroundColor({ tabId, color: '#64748b' });
      return;
    }
    await ext.action.setBadgeText({ tabId, text: badge.text });
    if (badge.text) {
      await ext.action.setBadgeBackgroundColor({ tabId, color: badge.color });
    }
  } catch {
    // Tab may have been closed between event and badge update.
  }
}

async function updateActiveTabBadge(): Promise<void> {
  try {
    const tabs = await ext.tabs.query({ active: true, currentWindow: true });
    if (tabs[0]?.id !== undefined) {
      await updateBadgeForTab(tabs[0].id);
    }
  } catch {
    // ignore
  }
}

async function buildSnapshot(
  requestedTabId?: number,
  windowId?: number
): Promise<BackgroundSnapshot> {
  await ready;
  let tabId = requestedTabId;
  let fallbackUrl = '';
  if (tabId === undefined) {
    try {
      const tabs = await ext.tabs.query(
        windowId === undefined ? { active: true, currentWindow: true } : { active: true, windowId }
      );
      tabId = tabs[0]?.id;
      fallbackUrl = tabs[0]?.url ?? '';
    } catch {
      // ignore
    }
  }
  return {
    connection: client.connection,
    status: client.status,
    traffic: client.traffic,
    problemCounts: client.problemCounts,
    tab: tabId !== undefined ? tracker.getSnapshot(tabId, fallbackUrl) : null,
    settings,
  };
}

let broadcastPending = false;
function broadcastSnapshot(): void {
  if (views.size === 0 || broadcastPending) return;
  broadcastPending = true;
  setTimeout(() => {
    broadcastPending = false;
    for (const [port, windowId] of views) {
      void sendSnapshot(port, windowId);
    }
  }, 120);
}

// Reset per-tab tracker on top-level navigation.
ext.webNavigation.onBeforeNavigate.addListener((details) => {
  if (details.frameId !== 0 || details.tabId < 0) return;
  tracker.resetTab(details.tabId, details.url);
  void updateBadgeForTab(details.tabId);
  broadcastSnapshot();
});

// Track completed HTTP responses (403/451/5xx + normal domain inventory).
ext.webRequest.onCompleted.addListener(
  (details) => {
    const failed = tracker.recordCompleted({
      tabId: details.tabId,
      url: details.url,
      statusCode: details.statusCode,
      isMainFrame: details.type === 'main_frame',
    });
    if (failed) {
      void updateBadgeForTab(details.tabId);
    }
    broadcastSnapshot();
  },
  { urls: ['<all_urls>'] }
);

// Track network-level failures (timeout, reset, refused, DNS, TLS, proxy).
ext.webRequest.onErrorOccurred.addListener(
  (details) => {
    const recorded = tracker.recordError({
      tabId: details.tabId,
      url: details.url,
      error: details.error,
      isMainFrame: details.type === 'main_frame',
    });
    if (recorded) {
      void updateBadgeForTab(details.tabId);
      broadcastSnapshot();
    }
  },
  { urls: ['<all_urls>'] }
);

ext.tabs.onRemoved.addListener((tabId) => {
  tracker.removeTab(tabId);
});

ext.tabs.onActivated.addListener((info) => {
  void updateBadgeForTab(info.tabId);
  broadcastSnapshot();
});

// A persistent side panel follows the active tab of its own browser window.
async function sendSnapshot(port: chrome.runtime.Port, windowId: number) {
  const data = await buildSnapshot(undefined, windowId);
  try {
    port.postMessage({ type: 'snapshot', data });
  } catch {
    views.delete(port);
  }
}

ext.runtime.onConnect.addListener((port) => {
  const match = /^view:(\d+)$/.exec(port.name);
  if (!match) return;
  const windowId = Number(match[1]);
  views.set(port, windowId);
  void sendSnapshot(port, windowId);
  port.onDisconnect.addListener(() => views.delete(port));
});

// RPC and control messages from the popup and side panel.
ext.runtime.onMessage.addListener((msg: BgMessage, _sender, sendResponse) => {
  void (async () => {
    try {
      switch (msg.type) {
        case 'get_snapshot': {
          const snap = await buildSnapshot(msg.tabId);
          sendResponse({ ok: true, data: snap });
          break;
        }
        case 'rpc': {
          const res = await client.request(msg.method, msg.params ?? null);
          sendResponse({ ok: true, data: res });
          break;
        }
        case 'clear_tab': {
          tracker.clearTab(msg.tabId);
          await updateBadgeForTab(msg.tabId);
          broadcastSnapshot();
          sendResponse({ ok: true });
          break;
        }
        case 'update_settings': {
          const write = settingsWrite.then(() => saveSettings(msg.patch));
          settingsWrite = write.catch(() => {});
          await write;
          sendResponse({ ok: true, data: settings });
          break;
        }
        case 'reconnect': {
          client.reconnectNow();
          sendResponse({ ok: true });
          break;
        }
        default:
          sendResponse({ ok: false, error: 'Unknown message type' });
      }
    } catch (err) {
      sendResponse({
        ok: false,
        error: err instanceof Error ? err.message : String(err),
      });
    }
  })();
  return true;
});

void ready.then(() => {
  client.connect();
});
