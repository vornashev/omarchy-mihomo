import { afterEach, describe, expect, it, vi } from 'vitest';
import { buildManifest, POPUP_PATH } from '../src/manifest.base';
import type { BgMessage, ExtensionSettings } from '../src/shared/types';

afterEach(() => {
  vi.unstubAllGlobals();
  vi.resetModules();
});

async function start(
  target: 'chromium' | 'firefox' | 'unsupported',
  stored?: Partial<ExtensionSettings>
) {
  const event = () => ({ addListener: vi.fn() });
  const onMessage = event();
  const onClicked = event();
  const setPopup = vi.fn();
  const setPanelBehavior = vi.fn();
  const toggle = vi.fn();
  const set = vi.fn();
  const api = {
    runtime: {
      onMessage,
      onConnect: event(),
      onStartup: event(),
      getURL: (path: string) => 'extension://test/' + path,
      connectNative: () => ({ onMessage: event(), onDisconnect: event() }),
    },
    tabs: { query: async () => [], onActivated: event(), onRemoved: event() },
    webRequest: { onCompleted: event(), onErrorOccurred: event() },
    webNavigation: { onBeforeNavigate: event() },
    storage: { local: { get: async () => ({ omm_ext_settings: stored }), set } },
    action: { onClicked, setPopup },
    sidePanel: target === 'chromium' ? { setPanelBehavior } : undefined,
    sidebarAction: target === 'firefox' ? { toggle } : undefined,
  };
  vi.stubGlobal(target === 'firefox' ? 'browser' : 'chrome', api);
  await import('../src/background/index');
  const message = (msg: BgMessage) =>
    new Promise((resolve) => onMessage.addListener.mock.calls[0][0](msg, {}, resolve));
  const update = (patch: Partial<ExtensionSettings>) => message({ type: 'update_settings', patch });
  await message({ type: 'get_snapshot' });
  return { setPopup, setPanelBehavior, onClicked, toggle, set, update };
}

describe('toolbar action', () => {
  it('only declares panel APIs for the target browser', () => {
    const chrome = buildManifest('chromium');
    const firefox = buildManifest('firefox');
    expect(chrome.permissions).toContain('sidePanel');
    expect(chrome.sidebar_action).toBeUndefined();
    expect(chrome.side_panel).toEqual({ default_path: 'src/popup/panel.html' });
    expect(firefox.permissions).not.toContain('sidePanel');
    expect(firefox.side_panel).toBeUndefined();
    expect(firefox.sidebar_action).toMatchObject({
      default_panel: 'src/popup/panel.html',
      open_at_install: false,
    });
  });

  it('keeps older settings and switches Chromium in both directions', async () => {
    const { setPopup, setPanelBehavior, set, update } = await start('chromium', {
      includeHttpErrors: false,
    });
    expect(setPopup).toHaveBeenCalledWith({ popup: 'extension://test/' + POPUP_PATH });
    await update({ openMode: 'panel' });
    expect(set).toHaveBeenCalledWith({
      omm_ext_settings: { includeHttpErrors: false, openMode: 'panel' },
    });
    expect(setPanelBehavior).toHaveBeenLastCalledWith({ openPanelOnActionClick: true });
    expect(setPopup).toHaveBeenLastCalledWith({ popup: '' });
    await update({ openMode: 'popup' });
    expect(setPanelBehavior).toHaveBeenLastCalledWith({ openPanelOnActionClick: false });
    expect(setPopup).toHaveBeenLastCalledWith({ popup: 'extension://test/' + POPUP_PATH });
  });

  it('restores Firefox panel mode and toggles only on user action', async () => {
    const { setPopup, toggle, onClicked, update } = await start('firefox', { openMode: 'panel' });
    expect(setPopup).toHaveBeenCalledWith({ popup: '' });
    expect(toggle).not.toHaveBeenCalled();
    onClicked.addListener.mock.calls[0][0]();
    expect(toggle).toHaveBeenCalledOnce();
    await update({ openMode: 'popup' });
    expect(setPopup).toHaveBeenLastCalledWith({ popup: 'extension://test/' + POPUP_PATH });
  });

  it('restores the last working action if storage fails', async () => {
    const { setPopup, setPanelBehavior, set, update } = await start('chromium');
    set.mockRejectedValueOnce(new Error('storage error'));
    expect(await update({ openMode: 'panel' })).toEqual({ ok: false, error: 'storage error' });
    expect(setPanelBehavior).toHaveBeenLastCalledWith({ openPanelOnActionClick: false });
    expect(setPopup).toHaveBeenLastCalledWith({ popup: 'extension://test/' + POPUP_PATH });
    expect(await update({ includeHttpErrors: false })).toMatchObject({
      ok: true,
      data: { openMode: 'popup' },
    });
  });

  it('keeps the popup accessible where panels are unavailable', async () => {
    const { setPopup, update } = await start('unsupported', { openMode: 'panel' });
    expect(await update({ openMode: 'panel' })).toMatchObject({ ok: false });
    expect(setPopup).not.toHaveBeenCalledWith({ popup: '' });
  });
});
