// Contents inputs the unit tests do not reach: more items than a list holds, more references than
// an item keeps, ids kept from the list before, titles that slug to nothing, and long titles.

const src = (id, title, sectionLabels) => ({ meta: { id, title }, sectionLabels })
const sources = [src('s1', 'Paper', ['Abstract', 'p. 2', 'Attention', 'Results']), src('s2', 'Empty', []), src('s1', 'Paper again', ['Intro', 'p. 2'])]
const item = (title, sources = [], summary = ' A   summary\n of it ') => ({ title, summary, sources })

const T0 = '2026-01-05T09:00:00.000Z'
const previous = {
  updatedAt: T0,
  summary: '',
  items: [
    { id: 'old-attention', title: 'Attention', summary: '', sources: [] },
    { id: 'x'.repeat(127), title: 'Long id', summary: '', sources: [] },
    { id: 'first', title: 'Twice', summary: '', sources: [] },
    { id: 'second', title: 'twice', summary: '', sources: [] }
  ]
}

const seventy = Array.from({ length: 70 }, (_, i) => item('Item ' + (i % 65), [], 'S' + i))

export default {
  validateContents: [
    [{ summary: '  The   paper\t ', items: seventy }, sources, null],
    [
      {
        summary: 'x'.repeat(700),
        items: [
          item('ATTENTION', [
            { sourceId: ' s1 ', section: 'attention' },
            { sourceId: 's1', section: 'ATTENTION' },
            { sourceId: 's1', section: 'nowhere' },
            { sourceId: 's2', section: 'x' },
            { sourceId: 's3', section: 'x' },
            { sourceId: 's1', section: 'p.2' },
            { sourceId: 's1', section: 'results' }
          ]),
          item('Long id'),
          item('Long id!'),
          item('!!!'),
          item('???'),
          item('twice'),
          item('Ελληνικά'),
          item('A'.repeat(130), [], 'B'.repeat(450)),
          item(' \n\t ')
        ]
      },
      sources,
      previous
    ],
    [{ summary: '', items: [item('Self-attention'), item('Self attention'), item('Self  attention'), item('self-attention-2')] }, [], null],
    [
      {
        summary: '',
        items: [
          item(
            'Refs',
            ['Abstract', 'p. 2', 'Attention', 'Results', 'Abstract'].map((section) => ({ sourceId: 's1', section }))
          )
        ]
      },
      [src('s1', 'Paper', ['Abstract', 'p. 2', 'Attention', 'Results'])],
      null
    ]
  ]
}
