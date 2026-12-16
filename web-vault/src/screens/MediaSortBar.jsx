// Vault › Media's Sort and Grid/List (MediaGalleryToolbar's "Sort by" and "List/Grid View"): a sort pill with the
// app's menu, not the browser's own select, and the layout as a two-icon segment. Styled by styles/blossom.css.
import { ICONS, Icon, Chevron, Menu, MenuItem } from "./vault-ui.jsx"

const LIST_ICON = "M8 6h12M8 12h12M8 18h12M4 6h.01M4 12h.01M4 18h.01"

export function MediaSortBar({ sorts, sort, onSort, layouts, layout, onLayout }) {
  const current = sorts.find(x => x.id === sort) ?? sorts[0]
  return (
    <div class="blossom-bar">
      <Menu label={<><Icon d={ICONS.filter} /><span>{current.label}</span><Chevron /></>} title={`Sort by: ${current.label}`}>
        {sorts.map(x => <MenuItem key={x.id} on={x.id === sort} onClick={() => onSort(x.id)}>{x.label}</MenuItem>)}
      </Menu>
      <span class="blossom-layout" role="group" aria-label="Layout">
        {layouts.map(l => <button key={l} type="button" class={layout === l ? "on" : ""} aria-pressed={layout === l} aria-label={l === "grid" ? "Grid" : "List"}
          title={l === "grid" ? "Grid" : "List"} onClick={() => onLayout(l)}><Icon d={l === "grid" ? ICONS.grid : LIST_ICON} size={18} /></button>)}
      </span>
    </div>
  )
}
