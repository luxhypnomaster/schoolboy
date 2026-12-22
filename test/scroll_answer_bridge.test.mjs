import test from 'node:test';
import assert from 'node:assert/strict';
import { finalAnswer } from '../linux/pi-extensions/scroll-answer.ts';

const msg = (role, stopReason, content) => ({
  type: 'message', id: 'm', message: { role, stopReason, content, timestamp: 1797926400000 }
});
const text = (value) => ({ type: 'text', text: value });
const old = msg('assistant', 'stop', [text('Часть 4/5')]);
const final = msg('assistant', 'stop', [
  { type: 'thinking', thinking: 'hidden reasoning' }, text('Часть 5/5 завершена ✅')
]);
test('only final text, not earlier answer, tool calls, thinking or tool logs', () => {
  const branch = [old, msg('user', undefined, [text('5/5')]),
    msg('assistant','toolUse',[text('intermediate'), {type:'toolCall'}]),
    msg('toolResult',undefined,[text('technical diagnostics')]), final];
  assert.equal(finalAnswer(branch).text, 'Часть 5/5 завершена ✅');
});
test('new or failed work never falls back to 4/5', () => {
  for (const entry of [
    msg('user',undefined,[text('5/5')]),
    msg('toolResult',undefined,[text('log')]),
    msg('assistant','aborted',[text('partial')]),
    msg('assistant','error',[text('error')]),
    msg('assistant','length',[text('truncated')]),
    msg('assistant','toolUse',[{ type:'toolCall' }]),
    msg('assistant','stop',[{ type:'toolCall' },text('not final')]),
  ]) {
    const result = finalAnswer([old,entry]);
    assert.notEqual(result.status,'ready');
    assert.equal(result.text,undefined);
  }
});
test('empty, over-limit, control characters, timestamps', () => {
  assert.equal(finalAnswer([]).status,'no_answer');
  assert.equal(finalAnswer([msg('assistant','stop',[{type:'thinking'}])]).status,'no_answer');
  assert.equal(finalAnswer([msg('assistant','stop',[text('я'.repeat(300000))])]).status,'too_large');
  assert.equal(finalAnswer([msg('assistant','stop',[text('a\r\nb\x00')])]).text,'a\nb');
  assert.match(finalAnswer([final]).answeredAt,/^2026-12-/);
});

test('extension publishes atomic current state and ignores delegated non-TTY workers', async () => {
  const { default: install } = await import('../linux/pi-extensions/scroll-answer.ts');
  const { mkdtempSync, readFileSync, rmSync, existsSync } = await import('node:fs');
  const { tmpdir } = await import('node:os');
  const { join } = await import('node:path');
  const home = mkdtempSync(join(tmpdir(), 'scroll-answer-test-'));
  const keys = ['HOME', 'TMUX', 'TMUX_PANE'];
  const oldEnv = Object.fromEntries(keys.map(k=>[k,process.env[k]]));
  const oldIn = Object.getOwnPropertyDescriptor(process.stdin, 'isTTY');
  const oldOut = Object.getOwnPropertyDescriptor(process.stdout, 'isTTY');
  try {
    Object.assign(process.env, { HOME: home, TMUX: '/test,101,0', TMUX_PANE: '%2' });
    Object.defineProperty(process.stdin, 'isTTY', { value: false, configurable: true });
    const handlers = {};
    install({ on: (name, fn) => { handlers[name] = fn; } });
    assert.equal(Object.keys(handlers).length, 0);
    Object.defineProperty(process.stdin, 'isTTY', { value: true, configurable: true });
    Object.defineProperty(process.stdout, 'isTTY', { value: true, configurable: true });
    install({ on: (name, fn) => { handlers[name] = fn; } });
    const path = join(home, '.local/state/scroll/answers-v1/101-2.json');
    let branch = [old], sid = 'old';
    const ctx = { sessionManager: { getBranch: () => branch, getSessionId: () => sid } };
    const get = () => JSON.parse(readFileSync(path, 'utf8'));
    handlers.session_start({}, ctx);
    assert.equal(get().text, 'Часть 4/5');
    handlers.agent_start({}, ctx);
    assert.equal(get().status, 'running');
    assert.equal(get().text, undefined);
    handlers.agent_end({ messages: [final.message] }, ctx);
    assert.equal(get().text, 'Часть 5/5 завершена ✅');
    sid = 'new'; branch = [];
    handlers.session_switch({}, ctx);
    assert.equal(get().status, 'no_answer');
    assert.equal(get().sessionId, 'new');
    assert.ok(existsSync(path));
  } finally {
    for (const k of keys) {
      if (oldEnv[k] === undefined) delete process.env[k]; else process.env[k] = oldEnv[k];
    }
    if (oldIn) Object.defineProperty(process.stdin, 'isTTY', oldIn);
    else delete process.stdin.isTTY;
    if (oldOut) Object.defineProperty(process.stdout, 'isTTY', oldOut);
    else delete process.stdout.isTTY;
    rmSync(home, { recursive: true, force: true });
  }
});
