import { ArrowDown, ArrowUp, Globe, MoveRight, Route, Settings } from 'lucide-preact';
import { useState } from 'preact/hooks';
import { formatBytesPerSec } from '../../shared/scopes';
import type { BackgroundSnapshot } from '../../shared/types';

interface Props {
  snapshot: BackgroundSnapshot;
  rpc: <T = unknown>(method: string, params?: unknown) => Promise<T>;
  onSettings: () => void;
  onNotify: (msg: string) => void;
}

const MODES = [
  { id: 'rule', label: 'Правила', Icon: Route },
  { id: 'global', label: 'Глобально', Icon: Globe },
  { id: 'direct', label: 'Напрямую', Icon: MoveRight },
];

export function Header({ snapshot, rpc, onSettings, onNotify }: Props) {
  const [busy, setBusy] = useState(false);
  const { connection, status, traffic } = snapshot;
  const connected = connection.daemonConnected;
  const core = status?.core;
  const mode = core?.mode?.toLowerCase();
  const profile = status?.config?.profile;
  const state = !connected
    ? 'Нет подключения'
    : !core?.running
      ? 'Ядро остановлено'
      : profile?.name || 'Профиль не выбран';

  async function setMode(next: string) {
    if (busy || next === mode) return;
    setBusy(true);
    try {
      await rpc('mode.set', { mode: next });
    } catch (e) {
      onNotify(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  }

  return (
    <header class="header">
      <div class="toolbar">
        <img class="logo" src="/icons/icon.svg" width="38" height="38" alt="" />
        <div class="brand">
          <h1>Omarchy Mihomo</h1>
          <div class="profile" title={connected ? profile?.name : connection.error}>
            <span class={`status-dot ${!connected ? 'err' : core?.running ? 'ok' : 'warn'}`} />
            <span class="truncate">{state}</span>
            {connected && core?.tun && <span class="indicator">TUN</span>}
            {connected && status?.system_proxy?.enabled && <span class="indicator">Proxy</span>}
          </div>
        </div>
        {connected && (
          <div class="traffic">
            <span title="Скачивание">
              <ArrowDown class="ok" />
              {formatBytesPerSec(traffic.down)}
            </span>
            <span title="Отправка">
              <ArrowUp class="accent" />
              {formatBytesPerSec(traffic.up)}
            </span>
          </div>
        )}
        <button class="icon" title="Настройки" aria-label="Настройки" onClick={onSettings}>
          <Settings size={19} />
        </button>
      </div>
      {connected && (
        <div class="seg modes" role="group" aria-label="Режим маршрутизации">
          {MODES.map(({ id, label, Icon }) => (
            <button
              key={id}
              aria-pressed={mode === id}
              disabled={busy || !core?.running}
              onClick={() => void setMode(id)}
            >
              <Icon />
              {label}
            </button>
          ))}
        </div>
      )}
    </header>
  );
}
