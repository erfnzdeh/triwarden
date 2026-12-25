// @vitest-environment jsdom
import { createComponent, render } from 'solid-js/web';
import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import type { Reply, Request } from '../../lib/protocol';

vi.mock('wxt/browser', () => ({
  browser: { runtime: { onMessage: { addListener: vi.fn(), removeListener: vi.fn() } } },
}));
let canSearch = true;
let searchReply: Reply;
const send = vi.fn(async (r: Request): Promise<Reply> => {
  if (r.command === 'match') return { ok: true, rows: [], canSearch };
  if (r.command === 'search') return searchReply;
  if (r.command === 'fill') return { ok: true, username: 'ann', password: 'pw' };
  return { ok: true };
});
vi.mock('../../lib/send', () => ({ send }));
const { default: Overlay } = await import('./Overlay');
HTMLElement.prototype.getBoundingClientRect = () => new DOMRect(0, 300, 300, 40);
Element.prototype.scrollIntoView = () => {};

const wait = (ms = 0) => new Promise((r) => setTimeout(r, ms));
let host: HTMLElement;
let dispose: () => void;
const $ = <T extends HTMLElement>(css: string) => host.querySelector<T>(css);
const sent = (command: string) => send.mock.calls.map(([r]) => r).filter((r) => r.command === command);

beforeEach(async () => {
  send.mockClear();
  canSearch = true;
  searchReply = { ok: true, rows: [{ id: '1', name: 'Shop', detail: 'ann' }, { id: '2', name: 'Shopping', detail: 'bob' }] };
  document.body.innerHTML = '<form><input name=user><input type=password name=pass><button type=submit>Log in</button></form>';
  host = document.createElement('div');
  document.body.append(host);
  dispose = render(() => createComponent(Overlay, {}), host);
  await wait();
});
afterEach(() => dispose());

async function search(text: string) {
  $('.key')!.click();
  await wait();
  const field = $<HTMLInputElement>('.search-field')!;
  field.value = text;
  field.dispatchEvent(new InputEvent('input', { bubbles: true }));
  await wait(220);
  return field;
}
const press = (el: HTMLElement, key: string, init = {}) =>
  el.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true, ...init }));

it('searches when the site has no login, asks, then fills and remembers the site', async () => {
  const field = await search(' shop ');
  expect(sent('search')).toEqual([{ command: 'search', query: 'shop', codes: false }]);
  press(field, 'ArrowDown');
  press(field, 'Enter');
  expect($('.search-question')!.textContent).toContain('Shopping');
  expect(sent('fill')).toEqual([]);
  $('.save-go')!.click();
  await wait();
  expect(sent('fill')).toMatchObject([{ query: '2', anySite: true, remember: true }]);
  expect(sent('remember')).toEqual([{ command: 'remember', query: '2' }]);
  expect(document.querySelector<HTMLInputElement>('[name=pass]')!.value).toBe('pw');
});

it('fills once without remembering', async () => {
  await search('shop');
  $('.row')!.click();
  $('.save-later')!.click();
  await wait();
  expect(sent('fill')).toMatchObject([{ query: '1', anySite: true, remember: false }]);
  expect(sent('remember')).toEqual([]);
});

it('goes back to the results', async () => {
  await search('shop');
  $('.row')!.click();
  $('.search-back')!.click();
  expect(host.querySelectorAll('.row')).toHaveLength(2);
  expect($<HTMLInputElement>('.search-field')!.value).toBe('shop');
});

it('leaves Enter to the input method, and typing away from the page', async () => {
  const heard = vi.fn();
  document.addEventListener('keydown', heard);
  const field = await search('shop');
  press(field, 'Enter', { isComposing: true });
  expect($('.search-question')).toBeNull();
  press(field, 's');
  document.removeEventListener('keydown', heard);
  expect(heard).not.toHaveBeenCalled();
});

it('says why when the vault locked meanwhile', async () => {
  searchReply = { ok: false, error: 'locked', code: 'vault_locked' };
  await search('shop');
  expect($('.note-action')).not.toBeNull();
});

it('only says so when the app is too old to search', async () => {
  canSearch = false;
  $('.key')!.click();
  await wait();
  expect($('.search-field')).toBeNull();
  expect($('.note')!.textContent).toBe('No logins for this site.');
});
