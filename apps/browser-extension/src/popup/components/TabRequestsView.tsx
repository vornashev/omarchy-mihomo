import {
  CircleAlert,
  CircleCheck,
  Globe,
  Inbox,
  RefreshCw,
  Route,
  SearchX,
  Trash2,
} from 'lucide-preact';
import { Search } from './Search';
import { useEffect, useMemo, useState } from 'preact/hooks';
import { reloadTab } from '../../shared/browser';
import { failureKindLabel } from '../../shared/errors';
import type {
  DomainRequestRecord,
  ExplainResponse,
  ExtensionSettings,
  RouteEditorTarget,
  TabSnapshot,
} from '../../shared/types';

interface Props {
  tab: TabSnapshot | null;
  settings: ExtensionSettings;
  daemonConnected: boolean;
  rpc: <T = unknown>(method: string, params?: unknown) => Promise<T>;
  onClearTab: (tabId: number) => Promise<void>;
  onOpenEditor: (target: RouteEditorTarget) => void;
}

function shortUrlPath(raw: string): string {
  try {
    const u = new URL(raw);
    const p = u.pathname + (u.search ? '?…' : '');
    return p.length > 44 ? p.slice(0, 43) + '…' : p;
  } catch {
    return '';
  }
}

export function TabRequestsView({
  tab,
  settings,
  daemonConnected,
  rpc,
  onClearTab,
  onOpenEditor,
}: Props) {
  const [filter, setFilter] = useState<'failed' | 'all'>('failed');
  const [search, setSearch] = useState('');
  const [routes, setRoutes] = useState<Record<string, ExplainResponse>>({});

  const effectiveFail = (d: DomainRequestRecord) =>
    settings.includeHttpErrors ? d.failedCount : d.networkFailedCount;

  const visible = useMemo(() => {
    const domains = tab?.domains ?? [];
    const q = search.trim().toLowerCase();
    return domains.filter((d) => {
      if (filter === 'failed' && effectiveFail(d) === 0) return false;
      if (q && !d.host.includes(q)) return false;
      return true;
    });
  }, [tab, filter, search, settings.includeHttpErrors]);

  // Explain current mihomo route for top failing domains (capped to avoid bursts).
  useEffect(() => {
    if (!daemonConnected || visible.length === 0) return;
    const missing = visible.slice(0, 12).filter((d) => !routes[d.host]);
    if (missing.length === 0) return;

    let cancelled = false;
    void Promise.all(
      missing.map(async (d) => {
        try {
          const res = await rpc<ExplainResponse>('rules.explain', {
            host: d.host,
            port: d.port,
          });
          return [d.host, res] as const;
        } catch {
          return null;
        }
      })
    ).then((pairs) => {
      if (cancelled) return;
      const patch: Record<string, ExplainResponse> = {};
      for (const p of pairs) {
        if (p) patch[p[0]] = p[1];
      }
      if (Object.keys(patch).length > 0) {
        setRoutes((prev) => ({ ...prev, ...patch }));
      }
    });

    return () => {
      cancelled = true;
    };
  }, [daemonConnected, visible.map((d) => d.host).join('|')]);

  const failedCount = tab?.failedDomainCount ?? 0;
  const totalDomains = tab?.domains.length ?? 0;

  const searching = Boolean(search.trim());
  const noRequests = totalDomains === 0;
  const emptyTitle = searching
    ? 'Ничего не найдено'
    : noRequests
      ? 'Пока нет запросов'
      : 'Ошибок нет';
  const EmptyIcon = searching ? SearchX : noRequests ? Inbox : CircleCheck;

  return (
    <>
      <div class="toolbar site">
        <Globe class="accent" size={18} />
        <h2 class="truncate" title={tab?.url}>
          {tab?.mainHost || 'Текущая вкладка'}
        </h2>
        <div class="row-actions">
          <button
            class="icon"
            title="Обновить вкладку"
            aria-label="Обновить вкладку"
            disabled={!tab}
            onClick={() => tab && void reloadTab(tab.tabId)}
          >
            <RefreshCw />
          </button>
          <button
            class="icon"
            title="Очистить список"
            aria-label="Очистить список"
            disabled={!tab || noRequests}
            onClick={() => tab && void onClearTab(tab.tabId)}
          >
            <Trash2 />
          </button>
        </div>
      </div>
      <div class="toolbar filters">
        <div class="seg" role="group" aria-label="Домены">
          <button aria-pressed={filter === 'failed'} onClick={() => setFilter('failed')}>
            Ошибки <span>{failedCount}</span>
          </button>
          <button aria-pressed={filter === 'all'} onClick={() => setFilter('all')}>
            Все <span>{totalDomains}</span>
          </button>
        </div>
        <Search value={search} placeholder="Поиск по домену" onChange={setSearch} />
      </div>

      {visible.length === 0 ? (
        <div class="empty">
          <EmptyIcon size={34} class={!searching && !noRequests ? 'ok' : ''} />
          <h2>{emptyTitle}</h2>
          {searching ? (
            <button onClick={() => setSearch('')}>Сбросить поиск</button>
          ) : noRequests ? (
            tab?.mainHost ? (
              <button onClick={() => void reloadTab(tab.tabId)}>Обновить вкладку</button>
            ) : (
              <p>Откройте сайт, чтобы увидеть его запросы.</p>
            )
          ) : (
            <button onClick={() => setFilter('all')}>Показать все домены</button>
          )}
        </div>
      ) : (
        <div class="list">
          {visible.map((d) => {
            const fails = effectiveFail(d);
            const route = routes[d.host]?.matched;
            const tone = d.networkFailedCount > 0 ? 'err' : fails > 0 ? 'warn' : 'ok';
            const Icon = fails > 0 ? CircleAlert : CircleCheck;

            return (
              <div key={d.host} class="row-item">
                <Icon class={tone} />
                <div class="row-main">
                  <div class="row-host truncate" title={d.lastUrl}>
                    {d.host}
                  </div>
                  <div class="row-meta">
                    <span class={tone} title={d.lastError}>
                      {fails > 0 ? failureKindLabel(d.lastKind, d.lastError) : 'OK'} ×
                      {fails || d.totalCount}
                    </span>
                    {route && (
                      <span class="truncate" title={route.line}>
                        → {route.target}
                      </span>
                    )}
                    {d.isMainFrame && <span class="accent">Главная</span>}
                  </div>
                  {fails > 0 && d.lastError && (
                    <div class="row-error-detail truncate" title={`${d.lastError}\n${d.lastUrl}`}>
                      {shortUrlPath(d.lastUrl)}
                    </div>
                  )}
                </div>
                <button
                  class="rule"
                  title={
                    daemonConnected ? `Маршрут для ${d.host}` : 'Требуется подключение к Mihomo'
                  }
                  disabled={!daemonConnected}
                  onClick={() =>
                    onOpenEditor({
                      host: d.host,
                      port: d.port,
                      currentTarget: route?.target,
                      lastError: fails > 0 ? d.lastError : undefined,
                      tabId: tab?.tabId,
                    })
                  }
                >
                  <Route />
                  Правило
                </button>
              </div>
            );
          })}
        </div>
      )}
    </>
  );
}
