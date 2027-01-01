import mermaid from 'mermaid';
import {math} from '@mermaid-js/plugin-math';
import {createDiagramSanitizer} from './diagram-sanitizer.mjs';

const cleanDiagram = createDiagramSanitizer(window);
mermaid.initialize({
  startOnLoad: false, securityLevel: 'strict', linkSchemes: [],
  // The sanitizer drops custom properties. Emit the resolved theme colors on SVG elements.
  output: {cssVariables: false},
  limits: {maxSourceLength: 100000, maxEdges: 1000}
});
const ready = mermaid.registerPlugins([math]);
window.renderStickyDiagram = async (id, source, dark) => {
  await ready;
  const {svg} = await mermaid.render(id, source, {config: {theme: dark ? 'dark' : 'default'}});
  return cleanDiagram(svg);
};
