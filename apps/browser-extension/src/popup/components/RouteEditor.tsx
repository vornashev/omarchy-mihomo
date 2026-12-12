import { Activity, ArrowLeft, ChevronDown, ChevronUp } from 'lucide-preact';
import { useCallback, useEffect, useMemo, useState } from 'preact/hooks';
import { buildScopes, isIpHost } from '../../shared/scopes';
import type {
  ExplainResponse,
  ProxyGroup,
  RouteEditorTarget,
  RouteTestOutcome,
  RouteTestResponse,
  RulePreviewResponse,
  RuleSaveResponse,
} from '../../shared/types';

interface Props {
  editing: RouteEditorTarget;
  rpc: <T = unknown>(method: string, params?: unknown) => Promise<T>;
  onClose: () => void;
  onSaved: (message: string, canReloadTab: boolean) => void;
}

interface TargetEntry {
  name: string;
  kind: string;
  now: string;
  group?: ProxyGroup;
}

function delayClass(delay?: number, ok?: boolean): string {
  if (ok === false || delay === 0) return 'delay-err';
  if (delay === undefined) return 'delay-dim';
  if (delay < 350) return 'delay-ok';
  if (delay < 900) return 'delay-warn';
  return 'delay-err';
}

export function RouteEditor({ editing, rpc, onClose, onSaved }: Props) {
  const { scopes, defaultIndex } = useMemo(
    () =>
      buildScopes({
        host: editing.host,
        domainHint: editing.domainHint,
        name: editing.name,
      }),
    [editing.host, editing.domainHint, editing.name]
  );

  const [scopeIndex, setScopeIndex] = useState(defaultIndex);
  const [targets, setTargets] = useState<TargetEntry[]>([]);
  const [selectedTarget, setSelectedTarget] = useState('');
  const [results, setResults] = useState<Record<string, RouteTestOutcome>>({});
  const [probeUrl, setProbeUrl] = useState('');
  const [testing, setTesting] = useState(false);
  const [saving, setSaving] = useState(false);
  const [preview, setPreview] = useState<RulePreviewResponse | null>(null);
  const [explain, setExplain] = useState<ExplainResponse | null>(null);
  const [error, setError] = useState('');

  // Per-group expanded node ping results against THIS domain's URL.
  const [expandedGroup, setExpandedGroup] = useState<string | null>(null);
  const [nodeDelays, setNodeDelays] = useState<Record<string, Record<string, number>>>({});
  const [testingGroupNodes, setTestingGroupNodes] = useState<string | null>(null);

  const scope = scopes[scopeIndex] ?? scopes[0];
  const testHost = useMemo(() => {
    if (!scope) return editing.host;
    if (scope.kind === 'ip-cidr') return scope.value.split('/')[0];
    if (!isIpHost(editing.host)) return editing.host;
    return scope.value;
  }, [scope, editing.host]);
  const testPort = editing.port ?? 443;
  const domainProbeUrl =
    probeUrl ||
    (testPort === 80
      ? `http://${testHost}/`
      : testPort === 443
        ? `https://${testHost}/`
        : `https://${testHost}:${testPort}/`);

  const runTest = useCallback(
    async (names: string[]) => {
      if (!testHost || names.length === 0) return;
      setTesting(true);
      setError('');
      try {
        // Chunk by 64 to stay within daemon limit.
        const merged: Record<string, RouteTestOutcome> = {};
        for (let i = 0; i < names.length; i += 64) {
          const chunk = names.slice(i, i + 64);
          const res = await rpc<RouteTestResponse>('rules.test', {
            host: testHost,
            port: testPort,
            targets: chunk,
          });
          if (res.probe?.url) setProbeUrl(res.probe.url);
          for (const item of res.results) {
            merged[item.target] = item;
          }
        }
        setResults((prev) => ({ ...prev, ...merged }));
      } catch (e) {
        setError(e instanceof Error ? e.message : String(e));
      } finally {
        setTesting(false);
      }
    },
    [rpc, testHost, testPort]
  );

  // Load groups, current route explanation, and automatically ping all targets.
  useEffect(() => {
    let cancelled = false;
    void (async () => {
      try {
        const [groups, exp] = await Promise.all([
          rpc<ProxyGroup[]>('proxies.list'),
          rpc<ExplainResponse>('rules.explain', { host: editing.host, port: testPort }).catch(
            () => null
          ),
        ]);
        if (cancelled) return;
        if (exp) setExplain(exp);

        const list: TargetEntry[] = [{ name: 'DIRECT', kind: 'Direct', now: '' }];
        for (const g of groups) {
          if (g.name === 'GLOBAL') continue;
          list.push({ name: g.name, kind: g.kind, now: g.now ?? '', group: g });
        }
        setTargets(list);

        const current = editing.currentTarget || exp?.matched?.target || '';
        const initialTarget =
          current === 'DIRECT' && list.length > 1
            ? list[1].name
            : (list.find((t) => t.name !== current)?.name ?? list[0]?.name ?? 'DIRECT');
        setSelectedTarget(initialTarget);

        void runTest(list.map((t) => t.name));
      } catch (e) {
        if (!cancelled) setError(e instanceof Error ? e.message : String(e));
      }
    })();

    return () => {
      cancelled = true;
    };
  }, [editing.host, editing.currentTarget, testPort, rpc, runTest]);

  // Live rule preview when scope or target changes.
  useEffect(() => {
    if (!scope || !selectedTarget) return;
    let cancelled = false;
    void rpc<RulePreviewResponse>('rules.preview', {
      kind: scope.kind,
      value: scope.value,
      target: selectedTarget,
    })
      .then((res) => {
        if (!cancelled) {
          setPreview(res);
          setError('');
        }
      })
      .catch((e) => {
        if (!cancelled) setError(e instanceof Error ? e.message : String(e));
      });
    return () => {
      cancelled = true;
    };
  }, [scope, selectedTarget, rpc]);

  async function toggleGroupNodes(groupName: string) {
    if (expandedGroup === groupName) {
      setExpandedGroup(null);
      return;
    }
    setExpandedGroup(groupName);
    setTestingGroupNodes(groupName);
    try {
      const delays = await rpc<Record<string, number>>('group.delay', {
        name: groupName,
        url: domainProbeUrl,
        timeout: 5000,
      });
      setNodeDelays((prev) => ({ ...prev, [groupName]: delays ?? {} }));
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setTestingGroupNodes(null);
    }
  }

  async function selectGroupNode(groupName: string, nodeName: string) {
    try {
      await rpc('proxies.select', { group: groupName, name: nodeName });
      setTargets((prev) => prev.map((t) => (t.name === groupName ? { ...t, now: nodeName } : t)));
      setSelectedTarget(groupName);
      // Re-test this group now that its active node changed.
      void runTest([groupName]);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  }

  async function saveRule() {
    if (!scope || !selectedTarget || saving) return;
    setSaving(true);
    setError('');
    try {
      const res = results[selectedTarget];
      const test = res
        ? {
            target: selectedTarget,
            ok: Boolean(res.ok),
            delay: res.delay ?? null,
            error: res.error ?? null,
            at: Date.now(),
          }
        : null;
      const saved = await rpc<RuleSaveResponse>('rules.save', {
        kind: scope.kind,
        value: scope.value,
        target: selectedTarget,
        test,
        reconnect: true,
      });
      const closedNote = saved.closed > 0 ? ` · закрыто соед.: ${saved.closed}` : '';
      onSaved(
        `Сохранено: ${scope.value} → ${selectedTarget}${closedNote}`,
        editing.tabId !== undefined
      );
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setSaving(false);
    }
  }

  // Sort targets: working ones by fastest latency first, then untested, then failed.
  const sortedTargets = useMemo(() => {
    return [...targets].sort((a, b) => {
      const ra = results[a.name];
      const rb = results[b.name];
      const rank = (r?: RouteTestOutcome) => (!r ? 1 : r.ok ? 0 : 2);
      const diff = rank(ra) - rank(rb);
      if (diff !== 0) return diff;
      if (ra?.ok && rb?.ok) {
        return (ra.delay ?? 99999) - (rb.delay ?? 99999);
      }
      return 0;
    });
  }, [targets, results]);

  return (
    <>
      <div class="editor-header">
        <button class="icon" title="Назад" aria-label="Назад" onClick={onClose}>
          <ArrowLeft size={19} />
        </button>
        <div class="editor-title">
          <h1>Маршрут</h1>
          <div class="sub truncate" title={editing.host}>
            {editing.host}
          </div>
        </div>
        <button
          disabled={testing || targets.length === 0}
          onClick={() => void runTest(targets.map((t) => t.name))}
        >
          <Activity />
          {testing ? 'Проверка…' : 'Пинг всех'}
        </button>
      </div>

      {(explain?.matched || editing.lastError) && (
        <div class="row-meta">
          {editing.lastError && <span class="chip err">{editing.lastError}</span>}
          {explain?.matched && (
            <>
              <span>Сейчас:</span>
              <span class="chip">{explain.matched.line}</span>
            </>
          )}
        </div>
      )}

      <div class="section-label">Область правила</div>
      <div class="scope-grid">
        {scopes.map((s, idx) => (
          <button
            key={`${s.kind}:${s.value}`}
            class={`scope-btn ${idx === scopeIndex ? 'selected' : ''}`}
            aria-pressed={idx === scopeIndex}
            onClick={() => setScopeIndex(idx)}
          >
            <div>
              <div class="scope-val">{s.title}</div>
              <div class="scope-sub">{s.subtitle}</div>
            </div>
            <span class="chip">{s.kind}</span>
          </button>
        ))}
      </div>

      <div class="section-label">
        Прокси <span class="muted">{domainProbeUrl}</span>
      </div>

      <div class="target-list">
        {sortedTargets.map((t) => {
          const outcome = results[t.name];
          const isSelected = selectedTarget === t.name;
          const isExpanded = expandedGroup === t.name;
          const canExpand = Boolean(t.group && t.group.members.length > 0);
          const groupNodeDelays = nodeDelays[t.name] ?? {};

          const sortedMembers = canExpand
            ? [...(t.group?.members ?? [])].sort((a, b) => {
                const da = groupNodeDelays[a.name];
                const db = groupNodeDelays[b.name];
                const aOk = typeof da === 'number' && da > 0;
                const bOk = typeof db === 'number' && db > 0;
                if (aOk !== bOk) return aOk ? -1 : 1;
                if (aOk && bOk) return da - db;
                return 0;
              })
            : [];

          return (
            <div key={t.name} class={`target-row ${isSelected ? 'selected' : ''}`}>
              <div class="target-head">
                <button
                  class="target-info"
                  aria-pressed={isSelected}
                  onClick={() => setSelectedTarget(t.name)}
                >
                  <div class="target-name">
                    <span class="truncate" title={t.name}>
                      {t.name}
                    </span>
                    {t.kind && <span class="chip">{t.kind}</span>}
                  </div>
                  {t.now && <div class="target-now">{t.now}</div>}
                </button>

                <div class="row-actions">
                  <span
                    title={outcome?.error}
                    class={`delay-badge ${delayClass(outcome?.delay, outcome?.ok)}`}
                  >
                    {testing && !outcome
                      ? '...'
                      : outcome?.ok
                        ? outcome.delay != null
                          ? `${outcome.delay} мс`
                          : 'OK'
                        : outcome
                          ? 'Сбой'
                          : '—'}
                  </span>
                  {canExpand && (
                    <button
                      class="icon"
                      aria-expanded={isExpanded}
                      aria-label={`Узлы группы ${t.name}`}
                      title="Пропинговать узлы группы к этому домену"
                      onClick={() => void toggleGroupNodes(t.name)}
                    >
                      {isExpanded ? <ChevronUp /> : <ChevronDown />}
                    </button>
                  )}
                </div>
              </div>

              {isExpanded && canExpand && (
                <div class="nodes-box">
                  {testingGroupNodes === t.name && Object.keys(groupNodeDelays).length === 0 ? (
                    <div class="row-meta" style="grid-column: 1 / -1; padding: 4px;">
                      Пингуем узлы к {domainProbeUrl}...
                    </div>
                  ) : (
                    sortedMembers.map((m) => {
                      const d = groupNodeDelays[m.name];
                      const active = t.now === m.name;
                      const isSelector = t.kind.toLowerCase() === 'selector';
                      return (
                        <button
                          key={m.name}
                          class={`node-pill ${active ? 'active' : ''}`}
                          aria-pressed={active}
                          disabled={!isSelector}
                          title={
                            isSelector
                              ? `Выбрать ${m.name} в группе ${t.name}`
                              : `${m.name} (${t.kind})`
                          }
                          onClick={() => void selectGroupNode(t.name, m.name)}
                        >
                          <span class="truncate">{m.name}</span>
                          <span
                            class={`delay-badge ${delayClass(
                              d,
                              typeof d === 'number' ? d > 0 : undefined
                            )}`}
                          >
                            {typeof d === 'number' ? (d > 0 ? `${d} мс` : 'Сбой') : '—'}
                          </span>
                        </button>
                      );
                    })
                  )}
                </div>
              )}
            </div>
          );
        })}
      </div>

      {preview && (
        <div class="preview-bar">
          {preview.line}
          {preview.existing ? ` (обновит правило #${preview.existing.rule.id})` : ''}
        </div>
      )}

      {error && <div class="banner">{error}</div>}

      <div class="toolbar save-bar">
        <button onClick={onClose}>Отмена</button>
        <button
          class="primary"
          disabled={saving || !scope || !selectedTarget}
          onClick={() => void saveRule()}
        >
          <span class="truncate">{saving ? 'Сохранение…' : `Сохранить → ${selectedTarget}`}</span>
        </button>
      </div>
    </>
  );
}
