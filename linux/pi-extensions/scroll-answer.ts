// Pi extension: read-only observation of the active conversation.
// No registered tools, network requests, prompt modification or model calls.
import { mkdirSync, readFileSync, renameSync, unlinkSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';

const limit = 512 * 1024;
type Block = { type?: string; text?: string };
type Message = { role?: string; content?: Block[]; stopReason?: string; timestamp?: number };
type Entry = { type?: string; message?: Message; id?: string };
type Result = { status: string; text?: string; messageId?: string; answeredAt?: string };
type Context = {
  sessionManager: { getBranch(): Entry[]; getSessionId(): string };
  hasPendingMessages?: () => boolean;
};
type Host = { on: (event: string, handler: (event: unknown, ctx: Context) => void) => void };

export function finalAnswer(branch: Entry[]): Result {
  // A later tool result, user message, abort or incomplete assistant response
  // must not cause a search backwards into an older successful turn.
  const entry = branch.filter(e => e.type === 'message').at(-1);
  const message = entry?.message;
  if (!message || message.role !== 'assistant') return { status: 'no_answer' };
  if (message.stopReason !== 'stop' || !Array.isArray(message.content) ||
      message.content.some(b => b.type === 'toolCall')) return { status: 'incomplete' };
  const text = message.content.filter(b => b.type === 'text' && typeof b.text === 'string')
    .map(b => b.text!).join('\n').replace(/\r\n?/g, '\n')
    .replace(/[\x00-\x08\x0b-\x1f\x7f-\x9f]/g, '').trim();
  if (!text) return { status: 'no_answer' };
  if (Buffer.byteLength(text, 'utf8') > limit) return { status: 'too_large' };
  return {
    status: 'ready', text, messageId: entry?.id,
    answeredAt: typeof message.timestamp === 'number' && Number.isFinite(message.timestamp)
      ? new Date(message.timestamp).toISOString() : undefined,
  };
}

export default function scrollAnswer(pi: Host) {
  // TMUX = socket-path, server PID, session index. TMUX_PANE = %pane-id.
  // Include server PID to separate custom tmux servers.
  const server = process.env.TMUX?.split(',').at(-2);
  const pane = process.env.TMUX_PANE;
  // Non-interactive delegated Pi workers must never overwrite the dispatcher.
  if (!process.stdin.isTTY || !process.stdout.isTTY || !server || !/^\d+$/.test(server) || !pane || !/^%\d+$/.test(pane)) return;
  const dir = join(homedir(), '.local', 'state', 'scroll', 'answers-v1');
  const file = join(dir, server + '-' + pane.slice(1) + '.json');
  const temp = file + '.' + process.pid + '.tmp';
  // Linux process start time guards against PID reuse after reconnect.
  const stat = readFileSync('/proc/self/stat', 'utf8');
  const start = stat.slice(stat.lastIndexOf(')') + 2).split(' ')[19];
  let running = false;
  function publish(ctx: Context, result: Result) {
    try {
      mkdirSync(dir, { recursive: true, mode: 0o700 });
      const value = JSON.stringify({
        version: 1, server, pane, pid: process.pid, start,
        sessionId: ctx.sessionManager.getSessionId(),
        observedAt: new Date().toISOString(), ...result,
      });
      writeFileSync(temp, value, { mode: 0o600, flag: 'w' });
      renameSync(temp, file);
    } catch {
      // Fail closed rather than retain a previously successful answer.
      try { unlinkSync(file); } catch { /* absent */ }
      try { unlinkSync(temp); } catch { /* absent */ }
    }
  }
  function refresh(ctx: Context) {
    try {
      publish(ctx, running || ctx.hasPendingMessages?.()
        ? { status: 'running' } : finalAnswer(ctx.sessionManager.getBranch()));
    } catch {
      publish(ctx, { status: 'unavailable' });
    }
  }
  pi.on('session_start', (_e, ctx) => { running = false; refresh(ctx); });
  // Older Pi versions emit session_switch/session_fork separately.
  pi.on('session_switch', (_e, ctx) => { running = false; refresh(ctx); });
  pi.on('session_fork', (_e, ctx) => { running = false; refresh(ctx); });
  pi.on('session_tree', (_e, ctx) => refresh(ctx));
  pi.on('agent_start', (_e, ctx) => { running = true; publish(ctx, { status: 'running' }); });
  pi.on('agent_end', (event, ctx) => {
    running = false;
    try {
      const messages = (event as { messages?: Message[] }).messages;
      // The event describes this run, even if the session file is still flushing.
      publish(ctx, ctx.hasPendingMessages?.() ? { status: 'running' } :
        Array.isArray(messages) ? finalAnswer(messages.map(message => ({ type: 'message', message }))) :
        { status: 'unavailable' });
    } catch { publish(ctx, { status: 'unavailable' }); }
  });
  pi.on('session_shutdown', (_e, ctx) => publish(ctx, { status: 'unavailable' }));
}
