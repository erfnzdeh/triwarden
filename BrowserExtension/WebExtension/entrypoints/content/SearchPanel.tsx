import { createSignal, For, onCleanup, onMount, Show } from 'solid-js';
import { t } from '../../lib/i18n';
import type { Reply, Row } from '../../lib/protocol';
import { send } from '../../lib/send';
import { Avatar } from './Avatar';

/** Nothing is saved for this site: look through every login, then fill it once or also remember the site. */
export default function SearchPanel(props: {
  /** A one-time-code field: only logins that have a code. */
  codes: boolean;
  onFill: (row: Row, remember: boolean) => void;
  onError: (reply: Reply) => void;
}) {
  const [query, setQuery] = createSignal('');
  const [rows, setRows] = createSignal<Row[] | null>(null); // null until an answer for the text arrives
  const [active, setActive] = createSignal(0);
  const [picked, setPicked] = createSignal<Row | null>(null);
  let list: HTMLDivElement | undefined;
  let timer: number | undefined;
  let asking = 0; // drops answers to text that has since changed

  onCleanup(() => {
    asking++;
    clearTimeout(timer);
  });

  function type(text: string) {
    setQuery(text);
    clearTimeout(timer);
    const mine = ++asking;
    if (!text.trim()) return void setRows(null);
    timer = window.setTimeout(async () => {
      const reply = await send({ command: 'search', query: text.trim(), codes: props.codes });
      if (mine !== asking) return;
      if (!reply.ok) return props.onError(reply);
      setActive(0);
      setRows(reply.rows ?? []);
    }, 180);
  }

  function keys(e: KeyboardEvent) {
    if (e.isComposing) return; // Enter and the arrows belong to the input method
    const last = (rows()?.length ?? 0) - 1;
    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
      e.preventDefault();
      setActive((i) => Math.max(0, e.key === 'ArrowDown' ? Math.min(i + 1, last) : i - 1));
      list?.children[active()]?.scrollIntoView({ block: 'nearest' });
    } else if (e.key === 'Enter') {
      e.preventDefault();
      setPicked(rows()?.[active()] ?? null);
    }
  }

  // What is typed here is not for the page's own shortcuts.
  const keep = (e: Event) => e.stopPropagation();

  return (
    <div class="search" on:keydown={keep} on:keyup={keep} on:keypress={keep}>
      <Show
        when={picked()}
        fallback={
          <>
            <input
              ref={(el) => onMount(() => el.focus())}
              class="search-field"
              type="text"
              dir="auto"
              autocomplete="off"
              spellcheck={false}
              role="combobox"
              aria-expanded={!!rows()?.length}
              aria-controls="search-results"
              aria-activedescendant={rows()?.length ? `search-${active()}` : undefined}
              aria-label={t('overlay.searchAll')}
              placeholder={t('overlay.searchAll')}
              value={query()}
              on:input={(e) => type(e.currentTarget.value)}
              on:keydown={keys}
            />
            <Show
              when={rows()?.length}
              fallback={
                <div class="note" role="status" dir="auto">
                  {rows() ? t('overlay.searchNone') : t('overlay.searchHint')}
                </div>
              }
            >
              <div class="list" id="search-results" role="listbox" ref={list}>
                <For each={rows()}>
                  {(row, i) => (
                    <div
                      class="row"
                      id={`search-${i()}`}
                      role="option"
                      aria-selected={i() === active()}
                      data-active={i() === active()}
                      onMouseEnter={() => setActive(i())}
                      on:mousedown={(e) => e.preventDefault()}
                      on:click={() => setPicked(row)}
                    >
                      <Avatar row={row} />
                      <span class="text">
                        <span class="name" dir="auto">
                          {row.name}
                        </span>
                        <Show when={row.detail}>
                          <span class="detail" dir="auto">
                            {row.detail}
                          </span>
                        </Show>
                      </span>
                    </div>
                  )}
                </For>
              </div>
            </Show>
          </>
        }
      >
        {(row) => (
          <>
            <div class="search-pick" role="status">
              <div class="search-question" dir="auto">
                {t('overlay.notSavedFor', [row().name, location.hostname])}
              </div>
              <Show when={row().detail}>
                <div class="detail" dir="auto">
                  {row().detail}
                </div>
              </Show>
              <div class="search-why" dir="auto">
                {t('overlay.rememberHint')}
              </div>
            </div>
            <div class="save-actions search-actions">
              <button type="button" class="search-back" on:click={() => setPicked(null)}>
                {t('overlay.back')}
              </button>
              <button type="button" class="save-later" on:click={() => props.onFill(row(), false)}>
                {t('overlay.fillOnce')}
              </button>
              <button
                type="button"
                class="save-go"
                ref={(el) => onMount(() => el.focus())}
                on:click={() => props.onFill(row(), true)}
              >
                {t('overlay.fillRemember')}
              </button>
            </div>
          </>
        )}
      </Show>
    </div>
  );
}
