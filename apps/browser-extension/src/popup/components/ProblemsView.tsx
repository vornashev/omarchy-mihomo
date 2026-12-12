import {
  CheckCheck,
  CircleAlert,
  CircleCheck,
  EyeOff,
  Route,
  SearchX,
  Trash2,
} from 'lucide-preact';
import { Search } from './Search';
import { useCallback, useEffect, useState } from 'preact/hooks';
import type {
  ProblemCounts,
  ProblemItem,
  ProblemsListResponse,
  RouteEditorTarget,
} from '../../shared/types';

interface Props {
  daemonConnected: boolean;
  problemCounts: ProblemCounts;
  rpc: <T = unknown>(method: string, params?: unknown) => Promise<T>;
  onOpenEditor: (target: RouteEditorTarget) => void;
  onNotify: (msg: string) => void;
}

export function ProblemsView({
  daemonConnected,
  problemCounts,
  rpc,
  onOpenEditor,
  onNotify,
}: Props) {
  const [tab, setTab] = useState<'new' | 'all' | 'hidden'>('new');
  const [search, setSearch] = useState('');
  const [items, setItems] = useState<ProblemItem[]>([]);
  const [counts, setCounts] = useState<ProblemCounts>(problemCounts);
  const [loading, setLoading] = useState(false);

  const reload = useCallback(async () => {
    if (!daemonConnected) return;
    setLoading(true);
    try {
      const res = await rpc<ProblemsListResponse>('problems.list', {
        only_new: tab === 'new',
        hidden: tab === 'hidden',
        search: search.trim() || null,
        limit: 200,
      });
      setItems(res.items ?? []);
      if (res.counts) setCounts(res.counts);
    } catch (e) {
      onNotify(e instanceof Error ? e.message : String(e));
    } finally {
      setLoading(false);
    }
  }, [daemonConnected, tab, search, rpc, onNotify]);

  useEffect(() => {
    void reload();
  }, [reload, problemCounts.new, problemCounts.visible, problemCounts.hidden]);

  async function markSeen() {
    try {
      await rpc('problems.mark_seen');
      void reload();
    } catch (e) {
      onNotify(e instanceof Error ? e.message : String(e));
    }
  }

  async function clearAll() {
    try {
      const res = await rpc<{ removed?: number }>('problems.clear', {});
      onNotify(`Очищено проблем: ${res?.removed ?? 0}`);
      void reload();
    } catch (e) {
      onNotify(e instanceof Error ? e.message : String(e));
    }
  }

  async function hideHost(host: string) {
    try {
      await rpc('problems.hide', { kind: 'host', value: host });
      onNotify(`Скрыт: ${host}`);
      void reload();
    } catch (e) {
      onNotify(e instanceof Error ? e.message : String(e));
    }
  }

  if (!daemonConnected) {
    return <div class="empty">Список проблем будет доступен после подключения.</div>;
  }

  return (
    <>
      <div class="toolbar">
        <Search value={search} placeholder="Поиск по домену или приложению" onChange={setSearch} />
        <div class="row-actions">
          <button
            class="icon"
            title="Отметить все как прочитанные"
            aria-label="Отметить все как прочитанные"
            disabled={counts.new === 0}
            onClick={() => void markSeen()}
          >
            <CheckCheck />
          </button>
          <button
            class="icon"
            title="Очистить все проблемы"
            aria-label="Очистить все проблемы"
            disabled={counts.visible + counts.hidden === 0}
            onClick={() => void clearAll()}
          >
            <Trash2 />
          </button>
        </div>
      </div>
      <div class="seg problem-tabs" role="group" aria-label="Проблемы">
        <button aria-pressed={tab === 'new'} onClick={() => setTab('new')}>
          Новые <span>{counts.new}</span>
        </button>
        <button aria-pressed={tab === 'all'} onClick={() => setTab('all')}>
          Все <span>{counts.visible}</span>
        </button>
        <button aria-pressed={tab === 'hidden'} onClick={() => setTab('hidden')}>
          Скрытые <span>{counts.hidden}</span>
        </button>
      </div>

      {loading && items.length === 0 ? (
        <div class="empty">Загрузка проблем…</div>
      ) : items.length === 0 ? (
        <div class="empty">
          {search.trim() ? <SearchX size={34} /> : <CircleCheck size={34} class="ok" />}
          <h2>
            {search.trim()
              ? 'Ничего не найдено'
              : tab === 'new'
                ? 'Новых проблем нет'
                : 'Список пуст'}
          </h2>
        </div>
      ) : (
        <div class="list">
          {items.map((p) => {
            const topKind = Object.entries(p.kinds ?? {}).sort((a, b) => b[1] - a[1])[0]?.[0];
            const apps = Object.keys(p.apps ?? {}).slice(0, 2);
            return (
              <div key={p.host} class="row-item">
                <CircleAlert class="err" />
                <div class="row-main">
                  <div class="row-host truncate" title={p.name || p.host}>
                    {p.host}
                  </div>
                  <div class="row-meta">
                    <span class="err">
                      {topKind || 'Ошибка'} ×{p.count}
                    </span>
                    {p.route?.target && <span class="truncate">→ {p.route.target}</span>}
                    {apps.map((a) => (
                      <span key={a} class="truncate">
                        {a}
                      </span>
                    ))}
                  </div>
                </div>
                <div class="row-actions">
                  {tab !== 'hidden' && (
                    <button
                      class="icon"
                      aria-label={`Скрыть ${p.host}`}
                      title="Скрыть хост"
                      onClick={() => void hideHost(p.host)}
                    >
                      <EyeOff />
                    </button>
                  )}
                  <button
                    class="rule"
                    onClick={() =>
                      onOpenEditor({
                        host: p.host,
                        port: p.ports?.[0] ?? 443,
                        domainHint: p.domain_hint,
                        name: p.name,
                        currentTarget: p.route?.target,
                        problem: p,
                      })
                    }
                  >
                    <Route />
                    Правило
                  </button>
                </div>
              </div>
            );
          })}
        </div>
      )}
    </>
  );
}
