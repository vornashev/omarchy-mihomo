import { POPUP_PATH } from '../manifest.base';
import { ext, sidebarAction, supportsPanel } from '../shared/browser';
import type { ExtensionSettings } from '../shared/types';

export function registerAction() {
  // Firefox requires the gesture to reach toggle() synchronously. Clicks
  // only reach this listener when the popup has been disabled.
  if (sidebarAction) {
    ext.action.onClicked.addListener(() => {
      void sidebarAction?.toggle();
    });
  }
}

export async function applyOpenMode(mode: ExtensionSettings['openMode']) {
  const panel = mode === 'panel';
  if (panel && !supportsPanel) throw new Error('Браузер не поддерживает боковую панель');

  if (ext.sidePanel?.setPanelBehavior) {
    await ext.sidePanel.setPanelBehavior({ openPanelOnActionClick: panel });
  }
  await ext.action.setPopup({ popup: panel ? '' : ext.runtime.getURL(POPUP_PATH) });
}
