export type BrowserTarget = 'chromium' | 'firefox';

export const POPUP_PATH = 'src/popup/index.html';
const PANEL_PATH = 'src/popup/panel.html';

export const NATIVE_HOST_NAME = 'io.github.vornashev.omarchy_mihomo';
export const FIREFOX_ADDON_ID = 'omarchy-mihomo@vornashev.github.io';

export function buildManifest(target: BrowserTarget): Record<string, unknown> {
  const permissions = ['webRequest', 'webNavigation', 'tabs', 'nativeMessaging', 'storage'];
  const base: Record<string, unknown> = {
    manifest_version: 3,
    name: 'Omarchy Mihomo',
    version: '0.3.0',
    description:
      'Monitor failed browser requests, test all mihomo proxies for a domain, and manage routing rules & profiles.',
    icons: {
      '16': 'icons/icon-16.png',
      '32': 'icons/icon-32.png',
      '48': 'icons/icon-48.png',
      '128': 'icons/icon-128.png',
    },
    action: {
      default_title: 'Omarchy Mihomo',
      default_popup: POPUP_PATH,
      default_icon: {
        '16': 'icons/icon-16.png',
        '32': 'icons/icon-32.png',
        '48': 'icons/icon-48.png',
      },
    },
    permissions,
    host_permissions: ['<all_urls>'],
  };

  if (target === 'firefox') {
    base.sidebar_action = {
      default_panel: PANEL_PATH,
      default_title: base.name,
      default_icon: base.icons,
      open_at_install: false,
    };
    base.background = {
      scripts: ['background.js'],
      type: 'module',
    };
    base.browser_specific_settings = {
      gecko: {
        id: FIREFOX_ADDON_ID,
        strict_min_version: '121.0',
      },
    };
  } else {
    permissions.push('sidePanel');
    base.side_panel = { default_path: PANEL_PATH };
    base.background = {
      service_worker: 'background.js',
      type: 'module',
    };
  }

  return base;
}
