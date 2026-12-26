// Quick-course inputs the unit tests do not reach: tool-call markup in every form the check names,
// inside and outside code, budgets for the parts written so far, lengths asked in odd forms, and
// plans whose parts do not add up.

const fence = (body, open = '```') => open + '\n' + body + '\n' + open[0].repeat(open.length) + '\n'
const call = '<invoke name="Read">\n<parameter name="file_path">x</parameter>\n</invoke>'

const part = (i, body) => ({ id: 'p' + (i + 1), title: 'Part ' + (i + 1), covers: 'Covers ' + (i + 1), minutes: 5, ...(body === undefined ? {} : { body }) })
const text = (n, seed) => Array.from({ length: n }, (_, i) => 'w' + ((i * 7 + seed) % 97)).join(' ')

const sections = (n, size) => Array.from({ length: n }, (_, i) => part(i, text(size, i)))
const plan = (title, minutes, parts, summary = ' Short   read ') => ({ title, summary, minutes, sections: parts.map(([t, m]) => ({ title: t, covers: ' covers  ' + t, minutes: m })) })

export default {
  hasToolCallMarkup: [
    ['<INVOKE NAME="Read"><Parameter name="x">'],
    ['<invoke name="Read"><parameter name="x">'],
    ['<invoke name="Read" >tail</invoke>'],
    ["<invoke name='Read'>x</INVOKE>"],
    ['<invoke name="">x</invoke>'],
    ['<invoke name="a"b">x</invoke>'],
    ['<invoke name="R>ead">x</invoke>'],
    ['<invoke data-name="Read">x</invoke>'],
    ['<invoke\nname = "Read"\n>\n\n<parameter'],
    ['<invokename="Read"><parameter>'],
    ['<invoke_x name="Read"><parameter>'],
    ['<invoke name="Read"><parameters>'],
    ['<invoke name="Read"><parameter>'],
    ['<invoke name="Read"></invoke >'],
    ['<invoke name="Read">'],
    ['<tool_call>'],
    ['<tool_calls>'],
    ['<tool_call'],
    ['<function_calls x="1">'],
    ['<FUNCTION_CALLS>'],
    ['<function_calls'],
    ['text <function_calls>'],
    ['`<function_calls>`'],
    ['``a`<function_calls>``'],
    ['``a`<function_calls>```'],
    ['```a`<function_calls>`'],
    ['`<function_calls>'],
    ['``x`<function_calls>`'],
    [fence(call)],
    [fence(call, '~~~~')],
    ['````\n' + call + '\n```\n'],
    ['```js `x`\n' + call],
    ['  ```\n' + call + '\n  ``` \n<function_calls>'],
    ['~~~\n<function_calls>\n~~~~~\nafter <tool_call>'],
    ['```\n<function_calls>'],
    ['<invoke name="Read">\n```\n<parameter>\n```'],
    ['<invoke name="Read">\n`<parameter>`'],
    ['a < b and c > d'],
    ['no markup at all']
  ],
  earlierPartsContext: [
    [sections(5, 400), 5, 3000],
    [sections(5, 400), 5, 20000],
    [sections(3, 2000), 2, 1000],
    [sections(2, 3000), 1, 500],
    [sections(2, 3000), 1, 60],
    [sections(3, 50), 3, 40],
    [sections(4, 50), 4, 0],
    [[part(0, '   '), part(1, '  Alpha  '), part(2), part(3, 'Gamma ' + text(800, 3))], 4, 1500],
    [[part(0, text(1000, 1)), part(1, 'short')], 2, 2000],
    [[part(0, 'word'.repeat(800)), part(1, text(900, 2))], 2, 1200],
    [sections(3, 400), 0, 100]
  ],
  cleanMinutes: [['12'], ['  7 '], [2.5], [239.5], [-1], ['Infinity'], [null], [true], [[5]], [2], [3.4], ['']],
  validateQuickPlan: [
    [
      plan(' ', 0, [
        ['A', 0],
        ['B', -2],
        ['  ', 5],
        ['C', 7]
      ]),
      '  Learn   CSS grid  ',
      null
    ],
    [
      plan('T', 5, [
        ['A', 1],
        ['B', 1],
        ['C', 1],
        ['D', 1],
        ['E', 1],
        ['F', 1],
        ['G', 1]
      ]),
      'r',
      null
    ],
    [
      plan(
        'T',
        100,
        Array.from({ length: 16 }, (_, i) => ['P' + i, 10 + i])
      ),
      'r',
      null
    ],
    [
      plan('T', 30, [
        ['A', 10],
        ['B', 10],
        ['C', 10]
      ]),
      'r',
      240
    ],
    [
      plan('T', 30, [
        ['A', 1],
        ['B', 1],
        ['C', 98]
      ]),
      'r',
      45
    ],
    [
      plan('T', 30, [
        ['A', 3],
        ['B', 3],
        ['C', 3]
      ]),
      'r',
      3
    ],
    [plan('', 30, [['A', 30]]), '   ', null],
    [plan('x'.repeat(120), 30, [['A', 30]], 'y'.repeat(600)), 'z'.repeat(4100), null]
  ],
  cleanSectionBody: [['####### x\n\ny'], ['# only'], ['#\tx\ny'], ['  ### Title  \n\n\nBody  '], ['#x\ny'], ['## A\n## B\nC'], ['\n\n## A\nB']]
}
