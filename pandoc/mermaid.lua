-- mermaid.js wants the diagram source as the direct text of `pre.mermaid`, without pandoc's inner <code>
local found = false

function CodeBlock(el)
  if not el.classes:includes('mermaid') then return end
  found = true
  local text = el.text:gsub('&', '&amp;'):gsub('<', '&lt;'):gsub('>', '&gt;')
  return pandoc.RawBlock('html', '<pre class="mermaid">' .. text .. '</pre>')
end

-- body, not header-includes: `--include-in-header` overrides the latter
function Pandoc(doc)
  if not found then return end
  doc.blocks:insert(pandoc.RawBlock('html', [[<script type="module">
import mermaid from 'https://cdn.jsdelivr.net/npm/mermaid@11/dist/mermaid.esm.min.mjs'
mermaid.initialize({ startOnLoad: false, theme: matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'default' })
await mermaid.run()
document.dispatchEvent(new Event('mermaid-done'))
</script>]]))
  return doc
end
