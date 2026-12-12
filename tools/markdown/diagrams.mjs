import mermaid from 'mermaid';
import {createDiagramSanitizer} from './diagram-sanitizer.mjs';

window.stickyLibraries.diagrams = {mermaid, cleanDiagram: createDiagramSanitizer(window)};
