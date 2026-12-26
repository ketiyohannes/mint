// Starts Python for a code exercise from the Pyodide files copied next to this bundle, so a run
// never loads code from the network.
import { loadPyodide } from 'pyodide/pyodide.mjs'

globalThis.mintStartPython = (indexURL) => loadPyodide({ indexURL, fullStdLib: false })
