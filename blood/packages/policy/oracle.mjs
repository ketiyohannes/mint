// Records how Electron itself treats web addresses, so policy's tests compare against it
// instead of a reading of the URL standard. Runs Electron's own Node (no window), imports
// src/main/sources/net.ts as it is, and drives safeFetch with a fetch that never connects: the
// real fetch runs up to the network, so its bad-port check still applies, then answers 200 or
// the redirects a case asks for. Writes oracle_tests.blood beside this file.
//
// Run: node blood/packages/policy/oracle.mjs [--electron PATH] [--check]
// PATH defaults to $ELECTRON, then node_modules/electron in this checkout or the main one.
import { spawnSync } from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const HERE = path.dirname(fileURLToPath(import.meta.url))
const REPO = path.resolve(HERE, '../../..')
const OUT = path.join(HERE, 'oracle_tests.blood')

const links = [
  'https://example.com',
  'HTTPS://WWW.Example.COM/Path?Q=1#F',
  'http://example.com:80/',
  'https://example.com:443/x',
  'http://example.com:8080/',
  'http://example.com:00080/',
  'http://example.com:/',
  'http://example.com:65535/',
  'http://example.com:65536/',
  'http://example.com:0/',
  'http://example.com:-1/',
  'http://example.com:8o/',
  'http://example.com:25/',
  'http://example.com:6000/',
  'http://example.com:10080/',
  'https://example.com:22/',
  '  https://example.com/ \n',
  '\u00a0https://example.com/\u3000',
  '\ufeffhttps://example.com/\u2028',
  'http://exa\tmple.com/',
  'http://example.com/a\nb',
  'http://example.com/\u0001',
  '\u0001http://example.com/',
  'http://example.com/\u007f',
  'http://example.com/\u0085',
  'http://ex\u0000ample.com/',
  'http://user@example.com/',
  'http://user:pass@example.com/',
  'http://@example.com/',
  'http://:@example.com/',
  'http://user@/',
  'http://a@b@example.com/',
  'http://example.com/@x',
  'http://example.com?@x',
  'http://127.0.0.1/',
  'http://127.1/',
  'http://0x7f.1/',
  'http://0177.0.0.1/',
  'http://2130706433/',
  'http://0x7f000001/',
  'http://017700000001/',
  'http://127.0.0.1./',
  'http://1.2.3/',
  'http://1.2.3.4.5/',
  'http://1.2.3.09/',
  'http://1.2.3.0x/',
  'http://4294967295/',
  'http://4294967296/',
  'http://0x100000000/',
  'http://256.0.0.1/',
  'http://1.256.0.0/',
  'http://1.2.65536/',
  'http://foo.1/',
  'http://foo.0x1/',
  'http://1.foo/',
  'http://0/',
  'http://0x/',
  'http://8.8.8.8/',
  'http://08.8.8.8/',
  'http://93.184.216.34/',
  'http://10.0.0.1/',
  'http://169.254.169.254/latest/meta-data/',
  'http://100.64.0.1/',
  'http://192.0.0.1/',
  'http://198.18.0.1/',
  'http://224.0.0.1/',
  'http://255.255.255.255/',
  'http://%31%32%37.0.0.1/',
  'http://127.0.0.%31/',
  'http://ex%41mple.com/',
  'http://exa%zzmple.com/',
  'http://ex%2fample.com/',
  'http://ex%25ample.com/',
  'http://%00/',
  'http://[::1]/',
  'http://[::]/',
  'http://[0:0:0:0:0:0:0:1]/',
  'http://[::ffff:127.0.0.1]/',
  'http://[::ffff:7f00:1]/',
  'http://[::ffff:8.8.8.8]/',
  'http://[::127.0.0.1]/',
  'http://[::8.8.8.8]/',
  'http://[64:ff9b::7f00:1]/',
  'http://[64:ff9b::808:808]/',
  'http://[64:ff9b:1::808:808]/',
  'http://[2002:7f00:1::]/',
  'http://[2002:808:808::]/',
  'http://[fe80::1]/',
  'http://[fe80::1%25en0]/',
  'http://[fc00::1]/',
  'http://[fd12:3456::1]/',
  'http://[fec0::1]/',
  'http://[ff02::1]/',
  'http://[2001:db8::1]/',
  'http://[2001::1]/',
  'http://[2001:0:4136:e378:8000:63bf:3fff:fdd2]/',
  'http://[3fff::1]/',
  'http://[5f00::1]/',
  'http://[100::1]/',
  'http://[::ffff:0:808:808]/',
  'http://[2606:4700:4700::1111]/',
  'http://[2606:4700:4700:0:0:0:0:1111]/',
  'http://[2606:4700::]:8080/',
  'http://[2606:4700::1:0:0:1]/',
  'http://[2606:0:0:1:0:0:0:1]/',
  'http://[2606::1:2:3:4:5:6]/',
  'http://[::1.2.3.4]/',
  'http://[::1]x/',
  'http://[::1/',
  'http://[1:2:3:4:5:6:7:8:9]/',
  'http://[1::2::3]/',
  'http://[::ffff:1.2.3.04]/',
  'http://[2606:4700::1111]:443/',
  'http://[GGGG::1]/',
  'http://localhost/',
  'http://LOCALHOST/',
  'http://localhost./',
  'http://localhost../',
  'http://a.localhost/',
  'http://printer.local/',
  'http://db.internal/',
  'http://internal/',
  'http://local/',
  'http://localhost.example.com/',
  'http://./',
  'http://../',
  'http://a..b.com/',
  'http://-x.com/',
  'http://-x.example.com:18099/',
  'http://a.-x.example.com/',
  'http://x_y.com/',
  'http://xn--bcher-kva.de/',
  'http://XN--BCHER-KVA.de/',
  'http://xn--a.com/',
  'http://bücher.de/',
  'http://пример.рф/',
  'http://ｅｘａｍｐｌｅ.com/',
  'http://１２７.0.0.1/',
  'http://a\u3002b.com/',
  'http://%C3%BC.de/',
  'http://%FF.de/',
  'http://ex ample.com/',
  'http://ex<ample.com/',
  'http://ex^ample.com/',
  'http://ex|ample.com/',
  'http://ex`ample.com/',
  'http://ex{ample.com/',
  'http://ex"ample.com/',
  "http://ex'ample.com/",
  'http://ex!$&()*+,;=ample.com/',
  'http://example.com\\path',
  'http:example.com',
  'http:/example.com',
  'http:\\\\example.com',
  'http:///example.com',
  'https:////example.com//',
  'http://example.com/a/./b/../c',
  'http://example.com/%2e%2E/./a/../b',
  'http://example.com/a/.%2e/b',
  'http://example.com/a/%2e./b',
  'http://example.com/a/..',
  'http://example.com/a/.',
  'http://example.com/..',
  'http://example.com/a\\b\\..\\c',
  'http://example.com/a b"c<d>e`f{g}h|i^j',
  'http://example.com/ü/%zz/%41',
  'http://example.com/?a b"c<d>e\'f`g{h}i|j\\k^l',
  'http://example.com/?ü#ü',
  'http://example.com/#a b"c<d>e`f\\g',
  'http://example.com?',
  'http://example.com#',
  'http://example.com?#',
  'http://example.com/?q=1#a#b',
  'http://example.com/??',
  'http://example.com/path;p?x=1&y=2',
  'ftp://example.com/',
  'ftp://',
  'ws://example.com/',
  'wss://example.com/',
  'file:///etc/passwd',
  'file://host/x',
  'file://loc%41lhost/x',
  'file://a b/x',
  'mailto:a@example.com',
  'javascript:alert(1)',
  'data:text/html,hi',
  'foo://example.com/',
  'foo://a b/',
  'foo://[::1]/',
  'foo://[x]/',
  'foo://ho^st/',
  'foo://h:99999/',
  'foo://@/',
  'gopher://example.com/',
  'HTTP://example.com/',
  'hTtPs://example.com/',
  'http+x://example.com/',
  '',
  ' ',
  'garbage',
  'not a url',
  'example.com',
  '//example.com/',
  '/path',
  '?q',
  'http:',
  'https:',
  'http://',
  'http:///',
  'http://?',
  'http://#',
  'http://:80/',
  'http://a:b@:80/',
  'http://example.com:80:80/'
]

// [first link, then the Location of each redirect in turn]
const chains = [
  ['https://example.com/a/b', '/c'],
  ['https://example.com/a/b', 'c?d#e'],
  ['https://example.com/a/b', '../c'],
  ['https://example.com/a/b?q', '?r'],
  ['https://example.com/a/b?q', '#f'],
  ['https://example.com/a/b', ''],
  ['https://example.com/a/b', ' '],
  ['https://example.com/a/b', '//other.example/x'],
  ['https://example.com/a/b', '\\\\other.example/x'],
  ['https://example.com/a/b', '/\\other.example/x'],
  ['https://example.com/a/b', 'http:c'],
  ['https://example.com/a/b', 'https:c'],
  ['https://example.com/a/b', 'https:/c'],
  ['https://example.com/a/b', 'http://169.254.169.254/x'],
  ['https://example.com/a/b', 'http://localhost/'],
  ['https://example.com/a/b', '//[::1]/'],
  ['https://example.com/a/b', 'ftp://example.com/'],
  ['https://example.com/a/b', 'http://u:p@example.com/'],
  ['https://example.com/a/b', 'http://[::1'],
  ['https://example.com/a/b', 'http://example.com:25/'],
  ['https://example.com/a/b', 'mailto:x@example.com'],
  ['https://example.com/a/b', 'http://0x7f.1/'],
  ['https://example.com/a/b', '//-x.example.com/c'],
  ['https://example.com/', '/1', '/2', '/3', '/4', '/5'],
  ['https://example.com/', '/1', '/2', '/3', '/4', '/5', '/6'],
  ['https://example.com:8443/a', '/b'],
  ['https://example.com/a', 'https://example.org:443/b']
]

const ips = [
  '127.0.0.1',
  '8.8.8.8',
  '01.2.3.4',
  '1.2.3',
  '1.2.3.4.5',
  '256.1.1.1',
  '0.0.0.0',
  '192.0.2.1',
  '192.88.99.1',
  '::',
  '::1',
  '::ffff:1.2.3.4',
  '::ffff:10.0.0.1',
  '1:2:3:4:5:6:7:8',
  '1:2:3:4:5:6:7:8:9',
  'fe80::1%en0',
  '::1%',
  '2001:db8::1%25x',
  'fe80::1%en0%x',
  '2606:4700::1111',
  '2606:4700::1111%lo0',
  '::ffff:0:8.8.8.8',
  '64:ff9b:1::1',
  '100::1',
  '100:0:0:1::1',
  '2001::1',
  '2001:200::1',
  '3fff::1',
  '5f00::1',
  '2002:808:808::1',
  '2002:a00:1::1',
  '64:ff9b::808:808',
  'example.com',
  '',
  '1.2.3.4 ',
  ' 1.2.3.4',
  '[::1]',
  '::ffff:1.2.3.04',
  'ABCD::EF',
  '::FFFF:7F00:1'
]

// [link, trusted-list entry]
const trusted = [
  ['https://en.wikipedia.org/x', 'wikipedia.org'],
  ['https://en.wikipedia.org/x', 'https://www.Wikipedia.org/'],
  ['https://ocw.mit.edu/', '*.mit.edu'],
  ['https://mit.edu/', '*.mit.edu'],
  ['https://example.com/', 'example.com:8080'],
  ['https://example.com/', 'example.com/path?x#y'],
  ['https://example.com/', 'example.com.'],
  ['https://example.com/', ' EXAMPLE.COM '],
  ['https://youtu.be/x', 'youtube.com'],
  ['https://youtu.be/x', 'www.youtube.com'],
  ['https://notexample.com/', 'example.com'],
  ['https://example.com.evil.org/', 'example.com'],
  ['https://example.com/', ''],
  ['https://example.com/', '*.'],
  ['https://example.com/', 'ftp://example.com/'],
  ['https://example.com/', 'https://example.com:99999/'],
  ['https://example.com/', 'https://user@example.com/'],
  ['https://www.example.com/', 'www.example.com'],
  ['https://example.com/', 'example.com:'],
  ['https://example.com/', 'HTTPS://EXAMPLE.COM'],
  ['https://www.www.example.com/', 'www.example.com'],
  ['https://sub.example.com./', 'example.com'],
  ['https://[2606:4700::1111]/', '[2606:4700::1111]']
]

const usage = `usage: node blood/packages/policy/oracle.mjs [--electron PATH] [--check]

Runs Electron's own Node (no window) on src/main/sources/net.ts and writes what it answers for
each case to blood/packages/policy/oracle_tests.blood.

--electron PATH  the Electron binary (default: $ELECTRON, then node_modules/electron in this
                 checkout or the main one)
--check          write nothing; exit 1 when oracle_tests.blood differs from what Electron answers
-h, --help       print this and exit

Exit: 0 written (or no difference), 1 Electron failed or a difference, 2 usage.
`

// Reads the arguments before anything runs, so a typo or --help never rewrites the file.
function options(argv) {
  const o = { electron: undefined, check: false }
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    if (a === '-h' || a === '--help') return { help: true }
    if (a === '--check') o.check = true
    else if (a === '--electron' && argv[i + 1] !== undefined && !argv[i + 1].startsWith('--')) o.electron = argv[++i]
    else return { error: a === '--electron' ? '--electron needs a path' : 'unknown argument ' + a }
  }
  return o
}

function electronPath(given) {
  if (given) return given
  if (process.env.ELECTRON) return process.env.ELECTRON
  const tail = 'node_modules/electron/dist/Electron.app/Contents/MacOS/Electron'
  const common = spawnSync('git', ['rev-parse', '--path-format=absolute', '--git-common-dir'], { cwd: REPO, encoding: 'utf8' }).stdout.trim()
  for (const root of [REPO, path.dirname(common)]) if (fs.existsSync(path.join(root, tail))) return path.join(root, tail)
  throw new Error('no Electron found; pass --electron PATH or set ELECTRON (npm ci in the main checkout provides one)')
}

async function record() {
  const net = await import(path.join(REPO, 'src/main/sources/net.ts'))
  const never = {
    dispatch() {
      throw new Error('mint-oracle: not connecting')
    }
  }
  const run = async (first, locations) => {
    let i = 0
    const fetchImpl = async (url, init) => {
      try {
        await fetch(url, { ...init, dispatcher: never })
      } catch (e) {
        if (!String(e.cause?.message).includes('mint-oracle')) throw e
      }
      if (i < locations.length) return new Response(null, { status: 302, headers: { location: locations[i++] } })
      return new Response('', { status: 200 })
    }
    try {
      return 'ok ' + (await net.safeFetch(first, { fetchImpl, timeoutMs: 2000 })).finalUrl
    } catch (e) {
      return 'no ' + e.message
    }
  }
  const { isIP } = await import('node:net')
  return {
    electron: process.versions.electron,
    links: await Promise.all(links.map(async (l) => [l, await run(l, [])])),
    chains: await Promise.all(chains.map(async ([first, ...rest]) => [first, rest, await run(first, rest)])),
    ips: ips.map((ip) => [ip, isIP(ip) ? (net.isPrivateAddress(ip) ? 'private' : 'public') : 'not an ip']),
    trusted: trusted.map(([url, entry]) => [url, entry, String(net.isDomainAllowed(url, [entry]))])
  }
}

const lit = (s) =>
  '"' +
  [...s]
    .map((ch) => {
      const c = ch.codePointAt(0)
      if (ch === '"' || ch === '\\') return '\\' + ch
      if (ch === '$') return '$$'
      if (c < 0x20 || c >= 0x7f) return '\\u{' + c.toString(16) + '}'
      return ch
    })
    .join('') +
  '"'

function blood(r) {
  const rows = (name, doc, type, list, row) => `/// ${doc}\npub fn ${name}() -> Vec<${type}> {\n    [\n${list.map((x) => '        ' + row(x)).join(',\n')}\n    ]\n}\n`
  return `// Generated by oracle.mjs from Electron ${r.electron}'s own net.ts; regenerate, never edit.
namespace policy.oracle_tests

${rows('links', 'Each link and what safeFetch made of it: "ok " and the final address, or "no " and its message.', '(str, str)', r.links, ([l, o]) => `(${lit(l)}, ${lit(o)})`)}
${rows('chains', 'A first link, the Location of each redirect after it, and how the import ended.', '(str, Vec<str>, str)', r.chains, ([f, rest, o]) => `(${lit(f)}, [${rest.map(lit).join(', ')}], ${lit(o)})`)}
${rows('ips', "Text, and whether Node's isIP reads it and isPrivateAddress refuses it.", '(str, str)', r.ips, ([ip, o]) => `(${lit(ip)}, ${lit(o)})`)}
${rows('trusted', 'A link, one trusted-list entry, and whether isDomainAllowed lets it through.', '(str, str, str)', r.trusted, ([u, e, o]) => `(${lit(u)}, ${lit(e)}, ${lit(o)})`)}`
}

if (process.env.ELECTRON_RUN_AS_NODE) {
  process.stdout.write(JSON.stringify(await record()))
} else {
  const o = options(process.argv.slice(2))
  if (o.help) {
    process.stdout.write(usage)
    process.exit(0)
  }
  if (o.error) {
    process.stderr.write('oracle: ' + o.error + '\n' + usage)
    process.exit(2)
  }
  const r = spawnSync(electronPath(o.electron), [fileURLToPath(import.meta.url)], {
    env: { PATH: process.env.PATH, HOME: process.env.HOME, ELECTRON_RUN_AS_NODE: '1' },
    encoding: 'utf8',
    timeout: 60_000
  })
  if (r.status !== 0) {
    process.stderr.write(r.stderr)
    process.exit(1)
  }
  const text = blood(JSON.parse(r.stdout))
  if (o.check) {
    const same = fs.existsSync(OUT) && fs.readFileSync(OUT, 'utf8') === text
    console.log(same ? 'oracle: no difference' : 'oracle: oracle_tests.blood differs from what Electron answers now; rerun without --check')
    process.exit(same ? 0 : 1)
  }
  fs.writeFileSync(OUT, text)
  console.log('oracle: wrote ' + path.relative(REPO, OUT) + ' from Electron ' + JSON.parse(r.stdout).electron)
}
