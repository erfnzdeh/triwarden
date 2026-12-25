import { Show } from 'solid-js';
import type { Row } from '../../lib/protocol';

/** The site's icon on a white tile, or its first letter when the app has no icon: the same tile as the vault list. */
export const Avatar = (props: { row: Row }) => (
  <span class="avatar" aria-hidden="true">
    <Show when={props.row.icon} fallback={<span class="letter">{props.row.name.trim().charAt(0)}</span>}>
      {(icon) => <img src={`data:image/png;base64,${icon()}`} alt="" draggable={false} />}
    </Show>
  </span>
);
