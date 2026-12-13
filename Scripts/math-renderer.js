// Rebuild the offline bundle with MathJax 3.2.2 and esbuild 0.28.2.
import { mathjax } from 'mathjax-full/js/mathjax.js';
import { TeX } from 'mathjax-full/js/input/tex.js';
import { SVG } from 'mathjax-full/js/output/svg.js';
import { SVGmtable } from 'mathjax-full/js/output/svg/Wrappers/mtable.js';
import { liteAdaptor } from 'mathjax-full/js/adaptors/liteAdaptor.js';
import { RegisterHTMLHandler } from 'mathjax-full/js/handlers/html.js';

import 'mathjax-full/js/input/tex/ams/AmsConfiguration.js';
import 'mathjax-full/js/input/tex/amscd/AmsCdConfiguration.js';
import 'mathjax-full/js/input/tex/boldsymbol/BoldsymbolConfiguration.js';
import 'mathjax-full/js/input/tex/braket/BraketConfiguration.js';
import 'mathjax-full/js/input/tex/cancel/CancelConfiguration.js';
import 'mathjax-full/js/input/tex/color/ColorConfiguration.js';
import 'mathjax-full/js/input/tex/mathtools/MathtoolsConfiguration.js';
import 'mathjax-full/js/input/tex/mhchem/MhchemConfiguration.js';
import 'mathjax-full/js/input/tex/newcommand/NewcommandConfiguration.js';
import 'mathjax-full/js/input/tex/textmacros/TextMacrosConfiguration.js';
import 'mathjax-full/js/input/tex/upgreek/UpgreekConfiguration.js';

const adaptor = liteAdaptor();
RegisterHTMLHandler(adaptor);
const packages = [
  'base', 'ams', 'amscd', 'boldsymbol', 'braket', 'cancel', 'color', 'mathtools',
  'mhchem', 'newcommand', 'textmacros', 'upgreek'
];
const svg = new SVG({fontCache: 'none'});
class AppSVGTable extends SVGmtable {
  topTable(element, labels, side) {
    // The standard SVG table uses nested viewport-sized SVGs and web CSS.
    // Use explicit vector coordinates so AppKit and Quartz draw both columns.
    const {w} = this.getBBox();
    const labelWidth = this.getTableData().L;
    const body = this.svg('g', {
      'data-app-math-body': Math.max(w, this.pWidth || 0),
      transform: 'translate(MATH_CENTER_X,0)'
    }, adaptor.childNodes(element).slice());
    adaptor.setAttribute(labels, 'data-app-math-labels', labelWidth);
    adaptor.setAttribute(labels, 'transform', side === 'left' ? '' : 'translate(MATH_END_X,0)');
    adaptor.append(element, body);
    adaptor.append(element, labels);
  }
}
svg.factory.setNodeClass('mtable', AppSVGTable);
const allowedTags = new Set(['svg', 'g', 'path', 'rect', 'line', 'text', 'circle', 'polygon', 'polyline', '#text']);
const allowedAttributes = new Set([
  'xmlns', 'viewBox', 'x', 'y', 'x1', 'x2', 'y1', 'y2', 'width', 'height', 'd', 'transform',
  'fill', 'stroke', 'stroke-width', 'stroke-dasharray', 'stroke-linecap', 'font-size', 'font-family',
  'font-style', 'font-weight', 'text-anchor', 'cx', 'cy', 'r', 'points', 'color',
  'preserveAspectRatio', 'overflow', 'data-c'
]);

function restrictSVG(node, anchors, references) {
  const id = adaptor.getAttribute(node, 'id');
  if (id?.startsWith('mjx-eqn:')) anchors.add(id);
  for (const child of adaptor.childNodes(node).slice()) {
    const type = adaptor.kind(child);
    if (type === 'a') {
      const href = adaptor.getAttribute(child, 'href');
      if (href?.startsWith('#')) {
        const target = decodeURIComponent(href.slice(1));
        if (target.startsWith('mjx-eqn:')) references.add(target);
      }
      // Keep the reference's visible glyphs but never hand an SVG hyperlink to AppKit.
      const replacement = adaptor.node('g', {}, adaptor.childNodes(child).slice(), 'http://www.w3.org/2000/svg');
      adaptor.replace(replacement, child);
      restrictSVG(replacement, anchors, references);
    } else if (!allowedTags.has(type)) adaptor.remove(child);
    else if (type !== '#text') {
      if (type === 'svg') adaptor.setAttribute(child, 'overflow', 'visible');
      restrictSVG(child, anchors, references);
    }
  }
  for (const {name, value} of adaptor.allAttributes(node)) {
    if (!allowedAttributes.has(name) || /url\s*\(/i.test(value)) adaptor.removeAttribute(node, name);
  }
}

function descendantWith(node, attribute) {
  if (adaptor.hasAttribute(node, attribute)) return node;
  for (const child of adaptor.childNodes(node)) {
    if (adaptor.kind(child) === '#text') continue;
    const found = descendantWith(child, attribute);
    if (found) return found;
  }
  return null;
}

function resultFor(container) {
  const node = adaptor.firstChild(container);
  const anchors = new Set();
  const references = new Set();
  const viewBox = adaptor.getAttribute(node, 'viewBox');
  const fullWidth = !viewBox && adaptor.getAttribute(node, 'width') === '100%';
  let width, height, depth, bodyWidth = 0, labelWidth = 0;
  if (fullWidth) {
    const body = descendantWith(node, 'data-app-math-body');
    const labels = descendantWith(node, 'data-app-math-labels');
    if (!body || !labels) return null;
    bodyWidth = Number(adaptor.getAttribute(body, 'data-app-math-body'));
    labelWidth = Number(adaptor.getAttribute(labels, 'data-app-math-labels'));
    width = bodyWidth + 2 * (labelWidth + 0.7);
    height = Number.parseFloat(adaptor.getAttribute(node, 'height')) * svg.font.params.x_height;
    depth = -Number.parseFloat(adaptor.getStyle(node, 'vertical-align')) * svg.font.params.x_height;
    adaptor.setAttribute(adaptor.firstChild(node), 'transform', 'scale(1,-1)');
    adaptor.removeAttribute(adaptor.parent(body), 'transform');
  } else {
    if (!viewBox) return null;
    const bounds = viewBox.trim().split(/\s+/).map(Number);
    if (bounds.length !== 4 || !bounds.every(Number.isFinite)) return null;
    const [, y, w, h] = bounds;
    width = w / 1000;
    height = h / 1000;
    depth = (y + h) / 1000;
  }
  if (![width, height, depth].every(Number.isFinite) || width <= 0 || height <= 0 || width > 240 || height > 140) return null;
  restrictSVG(node, anchors, references);
  adaptor.setAttribute(node, 'width', fullWidth ? 'MATH_IMAGE_WIDTH' : String(width * 16));
  adaptor.setAttribute(node, 'height', String(height * 16));
  if (fullWidth) adaptor.setAttribute(node, 'viewBox', `0 ${(depth - height) * 1000} MATH_VIEWPORT_WIDTH ${height * 1000}`);
  adaptor.setAttribute(node, 'color', 'MATH_TEXT_COLOR');
  return { svg: adaptor.outerHTML(node), width, height, depth, bodyWidth, labelWidth, fullWidth,
    anchors: [...anchors], references: [...references] };
}

function typesetDocument(inputs, numbering) {
  const tex = new TeX({packages, tags: numbering, maxMacros: 2000, maxBuffer: 16384,
    formatError(_jax, error) { throw error; }});
  const doc = mathjax.document('', {InputJax: tex, OutputJax: svg});
  const items = inputs.map(({source, display}) => {
    const item = new doc.options.MathItem(source, tex, display);
    item.start.node = adaptor.body(doc.document);
    item.setMetrics(16, 8, 640, 1000000, 1);
    doc.math.push(item);
    return item;
  });
  // MathDocument recompiles forward references after collecting the document's labels.
  doc.compile();
  let bytes = 0;
  const results = [];
  for (const item of items) {
    let result = null;
    if (!item.inputData.error) {
      try {
        item.typeset(doc);
        result = resultFor(item.typesetRoot);
      } catch (_) {}
    }
    if (result && result.svg.length <= 1048576) {
      bytes += result.svg.length;
      if (bytes > 12 * 1024 * 1024) break;
      results.push(result);
    } else results.push(null);
  }
  return results;
}

globalThis.renderMarkdownMathDocument = (inputs, numbering) => typesetDocument(inputs, numbering);
globalThis.renderMarkdownMath = (source, display) => typesetDocument([{source, display}], 'none')[0];
