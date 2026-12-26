// The libraries a diagram sketch may use, as the globals today's sketches expect.
import p5 from 'p5'
import * as THREE from 'three'
import { OrbitControls } from 'three/addons/controls/OrbitControls.js'

globalThis.p5 = p5
globalThis.THREE = { ...THREE, OrbitControls }
