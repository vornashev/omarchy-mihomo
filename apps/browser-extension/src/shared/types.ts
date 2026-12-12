export interface ProfileRef {
  id: string;
  name: string;
}

export interface CoreStatus {
  running: boolean;
  socket: string;
  version?: string;
  mode?: string;
  tun: boolean;
  tun_stack?: string;
  mixed_port?: number;
  error?: string;
}

export interface SystemProxyStatus {
  available: boolean;
  enabled: boolean;
  wanted: boolean;
  port: number;
  error?: string;
}

export interface ConfigStatus {
  profile?: ProfileRef;
  applied_at?: number;
  orphans?: number[];
  error?: string;
}

export interface NetworkStatus {
  offline: boolean;
  settling: boolean;
}

export interface Issue {
  id: string;
  level: 'info' | 'warn' | 'error';
  detail?: string;
}

export interface DaemonStatus {
  platform: string;
  daemon_version: string;
  protocol: number;
  core: CoreStatus;
  system_proxy: SystemProxyStatus;
  config: ConfigStatus;
  network: NetworkStatus;
  issues?: Issue[];
}

export interface TrafficSample {
  up: number;
  down: number;
}

export interface ProxyMember {
  name: string;
  kind: string;
  delay?: number;
  alive?: boolean;
}

export interface ProxyGroup {
  name: string;
  kind: string;
  now?: string;
  members: ProxyMember[];
}

export interface ProfileItem {
  id: string;
  name: string;
  kind?: string;
  url?: string;
  active?: boolean;
  updated_at?: number;
}

export interface ProfilesListResponse {
  current?: string;
  items: ProfileItem[];
}

export interface ProblemRoute {
  rule?: string;
  payload?: string;
  target?: string;
}

export interface ProblemItem {
  host: string;
  name?: string;
  domain_hint?: string;
  is_ip?: boolean;
  count: number;
  kinds?: Record<string, number>;
  apps?: Record<string, number>;
  ports?: number[];
  route?: ProblemRoute;
  last_at?: number;
  ok_since_error?: number;
  hidden?: boolean;
  is_new?: boolean;
}

export interface ProblemCounts {
  new: number;
  visible: number;
  hidden: number;
}

export interface ProblemsListResponse {
  items: ProblemItem[];
  counts: ProblemCounts;
}

export interface RouteTestOutcome {
  target: string;
  ok: boolean;
  delay?: number;
  error?: string;
}

export interface RouteTestResponse {
  probe: {
    url: string;
    inconclusive: boolean;
  };
  results: RouteTestOutcome[];
}

export interface ExplainRule {
  index: number;
  type: string;
  payload: string;
  target: string;
  line: string;
}

export interface ExplainResponse {
  mode: string;
  host?: string;
  ip?: string;
  port?: number;
  matched?: ExplainRule;
  unknown_before: ExplainRule[];
  total_rules: number;
}

export interface RulePreviewResponse {
  value: string;
  line: string;
  existing?: {
    rule: {
      id: number;
      kind: string;
      value: string;
      target: string;
      enabled: boolean;
    };
  };
}

export interface RuleSaveResponse {
  rule?: {
    rule?: {
      id: number;
      kind: string;
      value: string;
      target: string;
    };
  };
  apply?: {
    reloaded: boolean;
  };
  closed: number;
}

export interface ExitIpResponse {
  ip?: string;
  error?: string;
}

export type FailureKind =
  | 'timeout'
  | 'reset'
  | 'refused'
  | 'dns'
  | 'tls'
  | 'proxy'
  | 'http_block'
  | 'http_5xx'
  | 'other';

export interface DomainRequestRecord {
  host: string;
  port: number;
  totalCount: number;
  failedCount: number;
  networkFailedCount: number;
  httpFailedCount: number;
  lastStatus?: number;
  lastError?: string;
  lastKind?: FailureKind;
  kinds: Partial<Record<FailureKind, number>>;
  lastUrl: string;
  lastAt: number;
  isMainFrame: boolean;
}

export interface TabSnapshot {
  tabId: number;
  url: string;
  mainHost: string;
  domains: DomainRequestRecord[];
  failedDomainCount: number;
  networkFailedDomainCount: number;
  httpFailedDomainCount: number;
}

export interface ConnectionState {
  hostConnected: boolean;
  daemonConnected: boolean;
  error?: string;
}

export interface BackgroundSnapshot {
  connection: ConnectionState;
  status: DaemonStatus | null;
  traffic: TrafficSample;
  problemCounts: ProblemCounts;
  tab: TabSnapshot | null;
  settings: ExtensionSettings;
}

export interface ExtensionSettings {
  openMode: 'popup' | 'panel';
  includeHttpErrors: boolean;
}

export interface RouteEditorTarget {
  host: string;
  port?: number;
  domainHint?: string;
  name?: string;
  currentTarget?: string;
  lastError?: string;
  tabId?: number;
  problem?: ProblemItem;
}

export type BgMessage =
  | { type: 'get_snapshot'; tabId?: number }
  | { type: 'rpc'; method: string; params?: unknown }
  | { type: 'clear_tab'; tabId: number }
  | { type: 'update_settings'; patch: Partial<ExtensionSettings> }
  | { type: 'reconnect' };
