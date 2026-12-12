import { Activity, ChevronDown, ChevronUp, Globe, RefreshCw } from 'lucide-preact';
import { useCallback, useEffect, useState } from 'preact/hooks';
import type {
  DaemonStatus,
  ExitIpResponse,
  ProfilesListResponse,
  ProxyGroup,
} from '../../shared/types';

interface Props {
  daemonConnected: boolean;
  status: DaemonStatus | null;
  rpc: <T = unknown>(method: string, params?: unknown) => Promise<T>;
  onNotify: (msg: string) => void;
}

function delayClass(delay?: number): string {
  if (delay === undefined) return 'delay-dim';
  if (delay <= 0) return 'delay-err';
  if (delay < 350) return 'delay-ok';
  if (delay < 900) return 'delay-warn';
  return 'delay-err';
}

export function ProxiesInfoView({ daemonConnected, status, rpc, onNotify }: Props) {
  const [groups, setGroups] = useState<ProxyGroup[]>([]);
  const [profiles, setProfiles] = useState<ProfilesListResponse | null>(null);
  const [exitIp, setExitIp] = useState<string>('');
  const [loadingIp, setLoadingIp] = useState(false);
  const [pingingAll, setPingingAll] = useState(false);
  const [pingingGroup, setPingingGroup] = useState<string | null>(null);
  const [expanded, setExpanded] = useState<Record<string, boolean>>({});

  const loadAll = useCallback(async () => {
    if (!daemonConnected) return;
    try {
      const [g, p] = await Promise.all([
        rpc<ProxyGroup[]>('proxies.list').catch(() => []),
        rpc<ProfilesListResponse>('profiles.list').catch(() => null),
      ]);
      setGroups(g.filter((x) => x.name !== 'GLOBAL'));
      setProfiles(p);
    } catch (e) {
      onNotify(e instanceof Error ? e.message : String(e));
    }
  }, [daemonConnected, rpc, onNotify]);

  useEffect(() => {
    void loadAll();
  }, [loadAll, status?.config?.profile?.id]);

  async function selectProfile(id: string) {
    try {
      await rpc('profiles.select', { id });
      onNotify('Профиль переключён');
      void loadAll();
    } catch (e) {
      onNotify(e instanceof Error ? e.message : String(e));
    }
  }

  async function updateActiveProfile() {
    const id = status?.config?.profile?.id;
    if (!id) return;
    try {
      await rpc('profiles.update', { id, force: true });
      onNotify('Подписка обновлена');
      void loadAll();
    } catch (e) {
      onNotify(e instanceof Error ? e.message : String(e));
    }
  }

  async function toggleTun() {
    if (!status) return;
    try {
      await rpc('tun.set', { enable: !status.core.tun });
      onNotify(`TUN ${!status.core.tun ? 'включён' : 'выключен'}`);
    } catch (e) {
      onNotify(e instanceof Error ? e.message : String(e));
    }
  }

  async function toggleSystemProxy() {
    if (!status) return;
    try {
      await rpc('system_proxy.set', { enable: !status.system_proxy.enabled });
      onNotify(`Системный прокси ${!status.system_proxy.enabled ? 'включён' : 'выключен'}`);
    } catch (e) {
      onNotify(e instanceof Error ? e.message : String(e));
    }
  }

  async function checkExitIp() {
    setLoadingIp(true);
    try {
      const res = await rpc<ExitIpResponse>('proxies.exit_ip');
      setExitIp(res.ip || res.error || '—');
    } catch (e) {
      setExitIp(e instanceof Error ? e.message : 'ошибка');
    } finally {
      setLoadingIp(false);
    }
  }

  async function pingGroup(name: string) {
    setPingingGroup(name);
    try {
      const delays = await rpc<Record<string, number>>('group.delay', { name, timeout: 5000 });
      setGroups((prev) =>
        prev.map((g) =>
          g.name !== name
            ? g
            : {
                ...g,
                members: g.members.map((m) =>
                  m.name in delays ? { ...m, delay: delays[m.name] } : m
                ),
              }
        )
      );
    } catch (e) {
      onNotify(e instanceof Error ? e.message : String(e));
    } finally {
      setPingingGroup(null);
    }
  }

  async function pingAllGroups() {
    setPingingAll(true);
    try {
      await Promise.all(groups.map((g) => pingGroup(g.name)));
      onNotify('Пинг всех групп завершён');
    } finally {
      setPingingAll(false);
    }
  }

  async function selectNode(group: string, name: string) {
    try {
      await rpc('proxies.select', { group, name });
      setGroups((prev) => prev.map((g) => (g.name === group ? { ...g, now: name } : g)));
    } catch (e) {
      onNotify(e instanceof Error ? e.message : String(e));
    }
  }

  if (!daemonConnected) {
    return <div class="empty">Прокси будут доступны после подключения.</div>;
  }

  const activeId = status?.config?.profile?.id ?? profiles?.current ?? '';

  return (
    <>
      <section class="proxy-settings">
        <div class="toolbar">
          <h2>Профиль</h2>
          <button class="ghost" onClick={() => void checkExitIp()} disabled={loadingIp}>
            <Globe />
            {loadingIp ? 'Проверка…' : 'Внешний IP'}
          </button>
        </div>
        {exitIp && <div class="preview-bar">{exitIp}</div>}
        {profiles && profiles.items.length > 0 && (
          <div class="toolbar">
            <select
              aria-label="Активный профиль"
              value={activeId}
              onChange={(e) => void selectProfile(e.currentTarget.value)}
            >
              {profiles.items.map((p) => (
                <option key={p.id} value={p.id}>
                  {p.name}
                </option>
              ))}
            </select>
            <button
              title="Обновить подписку"
              aria-label="Обновить подписку"
              onClick={() => void updateActiveProfile()}
            >
              <RefreshCw />
            </button>
          </div>
        )}
        <div class="switches">
          <label class="setting-row">
            TUN
            <input
              type="checkbox"
              role="switch"
              checked={!!status?.core.tun}
              disabled={!status}
              onChange={() => void toggleTun()}
            />
          </label>
          <label class="setting-row">
            Системный прокси
            <input
              type="checkbox"
              role="switch"
              checked={!!status?.system_proxy.enabled}
              disabled={!status?.system_proxy.available}
              onChange={() => void toggleSystemProxy()}
            />
          </label>
        </div>
        <div class="row-meta">
          Ядро {status?.core.version || '—'} · Порт {status?.core.mixed_port || '—'}
        </div>
      </section>

      <div class="toolbar">
        <h2>
          Группы <span class="muted">{groups.length}</span>
        </h2>
        <button disabled={pingingAll || groups.length === 0} onClick={() => void pingAllGroups()}>
          <Activity />
          {pingingAll ? 'Проверка…' : 'Пинг всех'}
        </button>
      </div>

      <div class="target-list">
        {groups.map((g) => {
          const isOpen = Boolean(expanded[g.name]);
          const isSelector = g.kind.toLowerCase() === 'selector';
          const activeMember = g.members.find((m) => m.name === g.now);

          return (
            <div key={g.name} class="target-row">
              <div class="target-head">
                <button
                  class="target-info"
                  aria-expanded={isOpen}
                  onClick={() => setExpanded((prev) => ({ ...prev, [g.name]: !prev[g.name] }))}
                >
                  <div class="target-name">
                    <span class="truncate" title={g.name}>
                      {g.name}
                    </span>
                    <span class="chip">{g.kind}</span>
                  </div>
                  <div class="target-now">{g.now || `${g.members.length} узлов`}</div>
                </button>
                <div class="row-actions">
                  {activeMember?.delay !== undefined && (
                    <span class={`delay-badge ${delayClass(activeMember.delay)}`}>
                      {activeMember.delay > 0 ? `${activeMember.delay} мс` : 'Сбой'}
                    </span>
                  )}
                  <button
                    class="icon"
                    title="Проверить задержку"
                    aria-label={`Пинг группы ${g.name}`}
                    disabled={pingingGroup === g.name || pingingAll}
                    onClick={() => void pingGroup(g.name)}
                  >
                    {pingingGroup === g.name || pingingAll ? '…' : <Activity />}
                  </button>
                  <button
                    class="icon"
                    aria-label={isOpen ? 'Свернуть группу' : 'Развернуть группу'}
                    aria-expanded={isOpen}
                    onClick={() => setExpanded((prev) => ({ ...prev, [g.name]: !prev[g.name] }))}
                  >
                    {isOpen ? <ChevronUp /> : <ChevronDown />}
                  </button>
                </div>
              </div>

              {isOpen && (
                <div class="nodes-box">
                  {g.members.map((m) => (
                    <button
                      key={m.name}
                      class={`node-pill ${g.now === m.name ? 'active' : ''}`}
                      aria-pressed={g.now === m.name}
                      disabled={!isSelector}
                      onClick={() => void selectNode(g.name, m.name)}
                    >
                      <span title={m.name} class="truncate">
                        {m.name}
                      </span>
                      <span class={`delay-badge ${delayClass(m.delay)}`}>
                        {m.delay !== undefined ? (m.delay > 0 ? `${m.delay} мс` : 'Сбой') : '—'}
                      </span>
                    </button>
                  ))}
                </div>
              )}
            </div>
          );
        })}
      </div>
    </>
  );
}
