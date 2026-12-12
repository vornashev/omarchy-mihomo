import { ArrowLeft, Copy, RefreshCw, Unplug } from 'lucide-preact';
import { useState } from 'preact/hooks';
import { getExtensionId, sidebarAction, supportsPanel } from '../../shared/browser';
import type { BackgroundSnapshot, ConnectionState, ExtensionSettings } from '../../shared/types';

interface Props {
  snapshot: BackgroundSnapshot;
  onBack: () => void;
  onUpdate: (patch: Partial<ExtensionSettings>) => Promise<void>;
  reconnect: () => Promise<void>;
  onNotify: (msg: string) => void;
}

export function ConnectionHelp({
  connection,
  reconnect,
  onNotify,
}: Pick<Props, 'reconnect' | 'onNotify'> & {
  connection: ConnectionState;
}) {
  const id = getExtensionId();
  const command =
    id && !sidebarAction ? `omm browser install --chrome-id ${id}` : 'omm browser install';

  async function copyCommand() {
    try {
      await navigator.clipboard.writeText(command);
      onNotify('Команда скопирована');
    } catch {
      onNotify('Выделите команду и скопируйте её вручную');
    }
  }

  return (
    <section class="connection-help">
      <div class="toolbar">
        <Unplug class="warn" />
        <strong>{connection.hostConnected ? 'Демон не отвечает' : 'Нет связи с Mihomo'}</strong>
        <button
          class="icon"
          title="Переподключить"
          aria-label="Переподключить"
          onClick={() => void reconnect()}
        >
          <RefreshCw />
        </button>
      </div>
      {connection.hostConnected ? (
        <p>Проверьте, запущен ли omarchy-mihomod.</p>
      ) : (
        <>
          <p>Для подключения выполните в терминале</p>
          <div class="command">
            <code>{command}</code>
            <button
              class="icon"
              title="Скопировать команду"
              aria-label="Скопировать команду"
              onClick={() => void copyCommand()}
            >
              <Copy />
            </button>
          </div>
        </>
      )}
      {connection.error && (
        <details>
          <summary>Подробности</summary>
          {connection.error}
        </details>
      )}
    </section>
  );
}

export function SettingsView({ snapshot, onBack, onUpdate, reconnect, onNotify }: Props) {
  const [saving, setSaving] = useState(false);
  const { connection, settings, status } = snapshot;

  async function save(patch: Partial<ExtensionSettings>) {
    setSaving(true);
    try {
      await onUpdate(patch);
    } catch (error) {
      onNotify(error instanceof Error ? error.message : String(error));
    } finally {
      setSaving(false);
    }
  }

  return (
    <>
      <header class="page-title">
        <button class="icon" aria-label="Назад" title="Назад" onClick={onBack}>
          <ArrowLeft size={19} />
        </button>
        <h1>Настройки</h1>
      </header>
      <main class="content settings">
        <fieldset disabled={saving}>
          <legend>По клику на иконку расширения</legend>
          <div class="open-options">
            {(['popup', 'panel'] as const).map((mode) => (
              <label class="open-option" key={mode}>
                <input
                  type="radio"
                  name="openMode"
                  value={mode}
                  checked={settings.openMode === mode}
                  disabled={mode === 'panel' && !supportsPanel}
                  onChange={() => void save({ openMode: mode })}
                />
                <span class={`window-demo ${mode}`} aria-hidden="true">
                  <i />
                </span>
                {mode === 'popup' ? 'Всплывающее окно' : 'Боковая панель'}
              </label>
            ))}
          </div>
          <p>
            {!supportsPanel
              ? 'Этот браузер не поддерживает боковую панель.'
              : settings.openMode === 'panel'
                ? 'Панель останется открытой при смене вкладки.'
                : 'Окно закроется при клике за его пределами.'}
          </p>
        </fieldset>

        <section>
          <h2>Запросы вкладки</h2>
          <label class="setting-row">
            <span>
              Учитывать ошибки HTTP
              <small>
                Коды 403, 451, 502–504, 522 и 524 в списке ошибок и на счётчике расширения.
              </small>
            </span>
            <input
              type="checkbox"
              role="switch"
              disabled={saving}
              checked={settings.includeHttpErrors}
              onChange={(e) => void save({ includeHttpErrors: e.currentTarget.checked })}
            />
          </label>
        </section>

        <section>
          <h2>Подключение</h2>
          {connection.daemonConnected ? (
            <div class="setting-row">
              <span>
                omarchy-mihomod
                <small>
                  Демон {status?.daemon_version || '—'} · Ядро {status?.core.version || '—'}
                </small>
              </span>
              <button
                class="icon"
                title="Переподключить"
                aria-label="Переподключить"
                onClick={() => void reconnect()}
              >
                <RefreshCw />
              </button>
            </div>
          ) : (
            <ConnectionHelp connection={connection} reconnect={reconnect} onNotify={onNotify} />
          )}
        </section>
      </main>
    </>
  );
}
