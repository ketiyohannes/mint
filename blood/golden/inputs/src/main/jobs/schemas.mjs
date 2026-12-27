export default {
  'ReferenceDraftSchema.safeParse': [[{ title: 'Eigen: reference', body: '## Key ideas' }], [{ title: 'Eigen: reference' }], [{ title: 1, body: '' }], [null]],
  'ReferenceDraftSchema.fromText': [
    // Invalid UTF-8 inside a string, and a duplicate key: JSON.parse keeps the last one.
    [Buffer.from('{"title":"a","title":"Eigen \xff","body":"b"}', 'latin1')],
    // A trailing comma, which JSON.parse refuses before the schema sees anything.
    ['{"title":"a","body":"b",}']
  ]
}
