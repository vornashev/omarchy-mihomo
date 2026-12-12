import { useCallback, useEffect, useState } from 'preact/hooks';
import { ext } from '../../shared/browser';
import type { BackgroundSnapshot, ExtensionSettings } from '../../shared/types';

export function useDaemon() {
  const [snapshot, setSnapshot] = useState<BackgroundSnapshot | null>(null);

  useEffect(() => {
    let port: chrome.runtime.Port | undefined;
    let retry: ReturnType<typeof setTimeout>;
    let closed = false;

    async function connect() {
      const current = await ext.windows.getCurrent();
      if (closed) return;
      port = ext.runtime.connect({ name: `view:${current.id}` });
      port.onMessage.addListener((msg: { type?: string; data?: BackgroundSnapshot }) => {
        if (msg.type === 'snapshot' && msg.data) setSnapshot(msg.data);
      });
      port.onDisconnect.addListener(() => {
        if (!closed) retry = setTimeout(connect, 1000);
      });
    }
    void connect();

    return () => {
      closed = true;
      clearTimeout(retry);
      port?.disconnect();
    };
  }, []);

  const rpc = useCallback(
    async <T = unknown>(method: string, params: unknown = null): Promise<T> => {
      const res = (await ext.runtime.sendMessage({ type: 'rpc', method, params })) as {
        ok: boolean;
        data?: T;
        error?: string;
      };
      if (!res?.ok) {
        throw new Error(res?.error || `RPC failed: ${method}`);
      }
      return res.data as T;
    },
    []
  );

  const clearTab = useCallback(async (tabId: number) => {
    await ext.runtime.sendMessage({ type: 'clear_tab', tabId });
  }, []);

  const updateSettings = useCallback(async (patch: Partial<ExtensionSettings>) => {
    const res = await ext.runtime.sendMessage({ type: 'update_settings', patch });
    if (!res?.ok) throw new Error(res?.error || 'Не удалось сохранить настройки');
    setSnapshot((prev) => prev && { ...prev, settings: res.data });
  }, []);

  const reconnect = useCallback(async () => {
    await ext.runtime.sendMessage({ type: 'reconnect' });
  }, []);

  return { snapshot, rpc, clearTab, updateSettings, reconnect };
}
