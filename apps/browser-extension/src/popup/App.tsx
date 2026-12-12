import { useCallback, useEffect, useState } from 'preact/hooks';
import { reloadTab } from '../shared/browser';
import type { RouteEditorTarget } from '../shared/types';
import { Header } from './components/Header';
import { ProblemsView } from './components/ProblemsView';
import { ProxiesInfoView } from './components/ProxiesInfoView';
import { RouteEditor } from './components/RouteEditor';
import { ConnectionHelp, SettingsView } from './components/SettingsView';
import { TabRequestsView } from './components/TabRequestsView';
import { useDaemon } from './hooks/useDaemon';

type NavTab = 'tab' | 'problems' | 'proxies';

export function App() {
  const { snapshot, rpc, clearTab, updateSettings, reconnect } = useDaemon();
  const [activeTab, setActiveTab] = useState<NavTab>('tab');
  const [settingsOpen, setSettingsOpen] = useState(false);
  const [editing, setEditing] = useState<RouteEditorTarget | null>(null);
  const [toast, setToast] = useState<{ text: string; reloadId?: number } | null>(null);

  const notify = useCallback((text: string, reloadId?: number) => {
    const message = { text, reloadId };
    setToast(message);
    setTimeout(() => setToast((prev) => (prev === message ? null : prev)), 4500);
  }, []);

  useEffect(() => {
    if (!settingsOpen && !editing) return;
    function onKey(event: KeyboardEvent) {
      if (event.key !== 'Escape') return;
      event.preventDefault();
      setSettingsOpen(false);
      setEditing(null);
    }
    document.addEventListener('keydown', onKey);
    return () => document.removeEventListener('keydown', onKey);
  }, [settingsOpen, editing]);

  if (!snapshot)
    return (
      <div class="empty" role="status">
        Подключение…
      </div>
    );

  const { tab, settings, connection, problemCounts, status } = snapshot;
  const { daemonConnected } = connection;
  const navigation = [
    { id: 'tab', label: 'Вкладка', count: tab?.failedDomainCount },
    { id: 'problems', label: 'Проблемы', count: daemonConnected ? problemCounts.new : 0 },
    { id: 'proxies', label: 'Прокси', count: 0 },
  ] as const;

  return (
    <>
      {settingsOpen ? (
        <SettingsView
          snapshot={snapshot}
          onBack={() => setSettingsOpen(false)}
          onUpdate={updateSettings}
          reconnect={reconnect}
          onNotify={notify}
        />
      ) : editing ? (
        <main class="content editor">
          <RouteEditor
            editing={editing}
            rpc={rpc}
            onClose={() => setEditing(null)}
            onSaved={(msg, canReload) => {
              setEditing(null);
              notify(msg, canReload ? editing.tabId : undefined);
            }}
          />
        </main>
      ) : (
        <>
          <Header
            snapshot={snapshot}
            rpc={rpc}
            onSettings={() => setSettingsOpen(true)}
            onNotify={notify}
          />
          <nav class="nav-tabs" aria-label="Разделы">
            {navigation.map(({ id, label, count }) => (
              <button
                key={id}
                aria-current={activeTab === id ? 'page' : undefined}
                onClick={() => setActiveTab(id)}
              >
                {label}
                {!!count && <span class="tab-count">{count}</span>}
              </button>
            ))}
          </nav>
          <main class="content" key={activeTab}>
            {!daemonConnected && (
              <ConnectionHelp connection={connection} reconnect={reconnect} onNotify={notify} />
            )}
            {activeTab === 'tab' ? (
              <TabRequestsView
                key={tab?.tabId}
                tab={tab}
                settings={settings}
                daemonConnected={daemonConnected}
                rpc={rpc}
                onClearTab={clearTab}
                onOpenEditor={setEditing}
              />
            ) : activeTab === 'problems' ? (
              <ProblemsView
                daemonConnected={daemonConnected}
                problemCounts={problemCounts}
                rpc={rpc}
                onOpenEditor={setEditing}
                onNotify={notify}
              />
            ) : (
              <ProxiesInfoView
                daemonConnected={daemonConnected}
                status={status}
                rpc={rpc}
                onNotify={notify}
              />
            )}
          </main>
        </>
      )}

      {toast && (
        <div class="toast" role="status">
          <span>{toast.text}</span>
          {toast.reloadId !== undefined && toast.reloadId === tab?.tabId && (
            <button
              class="primary"
              onClick={() => {
                void reloadTab(tab.tabId);
                setToast(null);
              }}
            >
              Обновить вкладку
            </button>
          )}
        </div>
      )}
    </>
  );
}
