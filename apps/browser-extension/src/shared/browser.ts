/**
 * Minimal cross-browser shim for Chromium (`chrome.*`) and Firefox (`browser.*`).
 */
export const ext: typeof chrome =
  (globalThis as unknown as { browser?: typeof chrome }).browser ?? globalThis.chrome;

export const sidebarAction = (
  ext as typeof chrome & {
    sidebarAction?: { toggle(): Promise<void> };
  }
).sidebarAction;
export const supportsPanel = Boolean(ext.sidePanel?.setPanelBehavior || sidebarAction?.toggle);

export function getExtensionId(): string {
  try {
    return ext.runtime?.id ?? '';
  } catch {
    return '';
  }
}

export async function getActiveTab(): Promise<chrome.tabs.Tab | null> {
  const tabs = await ext.tabs.query({ active: true, currentWindow: true });
  return tabs[0] ?? null;
}

export async function reloadTab(tabId: number): Promise<void> {
  await ext.tabs.reload(tabId);
}
