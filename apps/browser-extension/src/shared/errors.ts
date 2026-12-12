import type { FailureKind } from './types';

/**
 * Browser-internal or user/adblocker cancellations that should NOT count as failed proxy requests.
 */
const IGNORED_ERRORS = new Set([
  'net::ERR_ABORTED',
  'net::ERR_BLOCKED_BY_CLIENT',
  'net::ERR_BLOCKED_BY_ADMINISTRATOR',
  'net::ERR_BLOCKED_BY_RESPONSE',
  'net::ERR_BLOCKED_BY_ORB',
  'net::ERR_CACHE_MISS',
  'net::ERR_FILE_NOT_FOUND',
  'NS_BINDING_ABORTED',
  'NS_ERROR_ABORT',
]);

export function isIgnoredBrowserError(error: string): boolean {
  if (!error) return true;
  if (IGNORED_ERRORS.has(error)) return true;
  const upper = error.toUpperCase();
  if (upper.includes('BLOCKED_BY_CLIENT')) return true;
  return false;
}

export function classifyNetworkError(error: string): FailureKind {
  const e = error.toUpperCase();
  if (e.includes('TIMED_OUT') || e.includes('TIMEOUT')) return 'timeout';
  if (
    e.includes('RESET') ||
    e.includes('CONNECTION_CLOSED') ||
    e.includes('CONNECTION_ABORTED') ||
    e.includes('EMPTY_RESPONSE')
  ) {
    return 'reset';
  }
  if (e.includes('REFUSED')) return 'refused';
  if (
    e.includes('NAME_NOT_RESOLVED') ||
    e.includes('DNS') ||
    e.includes('UNKNOWN_HOST') ||
    e.includes('ADDRESS_UNREACHABLE')
  ) {
    return 'dns';
  }
  if (e.includes('SSL') || e.includes('CERT') || e.includes('TLS') || e.includes('SEC_ERROR')) {
    return 'tls';
  }
  if (e.includes('PROXY') || e.includes('TUNNEL') || e.includes('SOCKS')) {
    return 'proxy';
  }
  return 'other';
}

export function classifyHttpStatus(statusCode: number): FailureKind | null {
  if (statusCode === 403 || statusCode === 451) return 'http_block';
  if (statusCode === 502 || statusCode === 503 || statusCode === 504 || statusCode === 522 || statusCode === 524) {
    return 'http_5xx';
  }
  return null;
}

export function failureKindLabel(kind?: FailureKind, rawError?: string): string {
  switch (kind) {
    case 'timeout':
      return 'Timeout';
    case 'reset':
      return 'Reset';
    case 'refused':
      return 'Refused';
    case 'dns':
      return 'DNS';
    case 'tls':
      return 'TLS';
    case 'proxy':
      return 'Proxy';
    case 'http_block':
      return rawError && rawError.startsWith('HTTP ') ? rawError : 'HTTP 403/451';
    case 'http_5xx':
      return rawError && rawError.startsWith('HTTP ') ? rawError : 'HTTP 5xx';
    default:
      return formatRawErrorShort(rawError);
  }
}

export function formatRawErrorShort(rawError?: string): string {
  if (!rawError) return 'Error';
  const cleaned = rawError.replace(/^net::/, '').replace(/^NS_ERROR_/, '');
  if (cleaned === 'ERR_HTTP2_PROTOCOL_ERROR') return 'HTTP/2 err';
  if (cleaned === 'ERR_QUIC_PROTOCOL_ERROR') return 'QUIC err';
  if (cleaned === 'ERR_INTERNET_DISCONNECTED') return 'Offline';
  if (cleaned === 'ERR_NETWORK_CHANGED') return 'Net changed';
  if (cleaned === 'ERR_CONTENT_DECODING_FAILED') return 'Decode err';
  if (cleaned === 'ERR_INCOMPLETE_CHUNKED_ENCODING') return 'Chunked err';
  return cleaned.length > 22 ? cleaned.slice(0, 21) + '…' : cleaned;
}
