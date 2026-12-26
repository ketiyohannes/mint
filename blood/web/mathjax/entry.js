// TeX to SVG with MathJax's own lite DOM, so formulas render in JavaScriptCore with no web view.
import { mathjax } from 'mathjax-full/js/mathjax.js'
import { liteAdaptor } from 'mathjax-full/js/adaptors/liteAdaptor.js'
import { RegisterHTMLHandler } from 'mathjax-full/js/handlers/html.js'
import { TeX } from 'mathjax-full/js/input/tex.js'
import { AllPackages } from 'mathjax-full/js/input/tex/AllPackages.js'
import { SVG } from 'mathjax-full/js/output/svg.js'

const adaptor = liteAdaptor()
RegisterHTMLHandler(adaptor)
// autoload and require fetch extensions at run time; everything they could load is bundled already.
const packages = AllPackages.filter((p) => p !== 'autoload' && p !== 'require')
const doc = mathjax.document('', { InputJax: new TeX({ packages, formatError: (jax, err) => jax.formatError(err) }), OutputJax: new SVG({ fontCache: 'local' }) })

globalThis.mintTexToSvg = function (tex, display) {
  const svg = adaptor.outerHTML(adaptor.firstChild(doc.convert(tex, { display: !!display, em: 16, ex: 8, containerWidth: 1280 })))
  return JSON.stringify({ svg, error: svg.includes('data-mml-node="merror"') })
}
