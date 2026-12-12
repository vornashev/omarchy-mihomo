import { NATIVE_HOST_NAME } from '../manifest.base';
import { ext } from '../shared/browser';
import type { ConnectionState, DaemonStatus, ProblemCounts, TrafficSample } from '../shared/types';

interface PendingCall {
  resolve: (value: unknown) => void;
  reject: (err: Error) => void;
  timer: ReturnType<typeof setTimeout>;
}

interface DaemonEventFrame {
  event?: string;
  data?: unknown;
  id?: number;
  result?: unknown;
  error?: { code?: string; message?: string };
}

export interface NativeClientHooks {
  onStateChange: () => void;
}

export class NativeClient {
  private port: chrome.runtime.Port | null = null;
  private nextId = 1;
  private pending = new Map<number, PendingCall>();
  private reconnectTimer: ReturnType<typeof setTimeout> | null = null;
  private hooks: NativeClientHooks;

  connection: ConnectionState = {
    hostConnected: false,
    daemonConnected: false,
  };
  status: DaemonStatus | null = null;
  traffic: TrafficSample = { up: 0, down: 0 };
  problemCounts: ProblemCounts = { new: 0, visible: 0, hidden: 0 };

  constructor(hooks: NativeClientHooks) {
    this.hooks = hooks;
  }

  connect(): void {
    if (this.port) return;
    if (this.reconnectTimer) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = null;
    }

    try {
      const port = ext.runtime.connectNative(NATIVE_HOST_NAME);
      this.port = port;
      this.connection = {
        hostConnected: true,
        daemonConnected: false,
      };
      this.hooks.onStateChange();

      port.onMessage.addListener((raw: unknown) => {
        this.handleMessage(raw as DaemonEventFrame);
      });

      port.onDisconnect.addListener(() => {
        const lastErr = ext.runtime.lastError?.message;
        this.port = null;
        this.connection = {
          hostConnected: false,
          daemonConnected: false,
          error: lastErr || 'Native messaging host disconnected',
        };
        this.rejectAllPending(new Error(this.connection.error));
        this.hooks.onStateChange();
        this.scheduleReconnect();
      });
    } catch (err) {
      this.port = null;
      this.connection = {
        hostConnected: false,
        daemonConnected: false,
        error: err instanceof Error ? err.message : String(err),
      };
      this.hooks.onStateChange();
      this.scheduleReconnect();
    }
  }

  reconnectNow(): void {
    if (this.port) {
      try {
        this.port.disconnect();
      } catch {
        // ignore
      }
      this.port = null;
    }
    this.connect();
  }

  async request<T = unknown>(method: string, params: unknown = null, timeoutMs = 15000): Promise<T> {
    if (!this.port) {
      this.connect();
    }
    if (!this.port) {
      throw new Error(this.connection.error || 'Not connected to omm native-host');
    }

    const id = this.nextId++;
    return new Promise<T>((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new Error(`RPC timeout (${method})`));
      }, timeoutMs);

      this.pending.set(id, {
        resolve: resolve as (v: unknown) => void,
        reject,
        timer,
      });

      try {
        const payload: Record<string, unknown> = { id, method };
        if (params !== null && params !== undefined) {
          payload.params = params;
        }
        this.port!.postMessage(payload);
      } catch (err) {
        clearTimeout(timer);
        this.pending.delete(id);
        reject(err instanceof Error ? err : new Error(String(err)));
      }
    });
  }

  private handleMessage(frame: DaemonEventFrame): void {
    if (!frame || typeof frame !== 'object') return;

    // RPC response
    if (typeof frame.id === 'number') {
      const entry = this.pending.get(frame.id);
      if (!entry) return;
      clearTimeout(entry.timer);
      this.pending.delete(frame.id);
      if (frame.error) {
        entry.reject(new Error(frame.error.message || frame.error.code || 'RPC error'));
      } else {
        entry.resolve(frame.result);
      }
      return;
    }

    // Push event
    if (typeof frame.event === 'string') {
      switch (frame.event) {
        case 'host.daemon': {
          const data = (frame.data ?? {}) as { connected?: boolean; error?: string };
          this.connection = {
            hostConnected: true,
            daemonConnected: Boolean(data.connected),
            error: data.error,
          };
          if (data.connected) {
            void this.subscribeTopics();
          }
          this.hooks.onStateChange();
          break;
        }
        case 'status': {
          this.status = frame.data as DaemonStatus;
          this.connection = { hostConnected: true, daemonConnected: true };
          this.hooks.onStateChange();
          break;
        }
        case 'traffic': {
          const t = frame.data as Partial<TrafficSample>;
          this.traffic = { up: Number(t.up ?? 0), down: Number(t.down ?? 0) };
          this.hooks.onStateChange();
          break;
        }
        case 'problems': {
          const p = frame.data as { counts?: ProblemCounts };
          if (p?.counts) {
            this.problemCounts = p.counts;
            this.hooks.onStateChange();
          }
          break;
        }
        case 'profiles': {
          void this.refreshStatus();
          break;
        }
      }
    }
  }

  private async subscribeTopics(): Promise<void> {
    try {
      await this.request('events.subscribe', {
        topics: ['status', 'traffic', 'problems', 'profiles'],
      });
    } catch {
      // Status will still be fetched on demand.
    }
  }

  private async refreshStatus(): Promise<void> {
    try {
      this.status = await this.request<DaemonStatus>('status');
      this.hooks.onStateChange();
    } catch {
      // ignore
    }
  }

  private rejectAllPending(err: Error): void {
    for (const [, p] of this.pending) {
      clearTimeout(p.timer);
      p.reject(err);
    }
    this.pending.clear();
  }

  private scheduleReconnect(): void {
    if (this.reconnectTimer) return;
    this.reconnectTimer = setTimeout(() => {
      this.reconnectTimer = null;
      this.connect();
    }, 5000);
  }
}
