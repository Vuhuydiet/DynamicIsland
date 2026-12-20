'use strict'

const test = require('node:test')
const assert = require('node:assert/strict')
const { handle } = require('../Resources/OrcaRuntime.cjs')

const chat = { environment: 'test-host', sessionId: 'test-chat' }
const image = { worktreeId: 'demo', maxBytes: 1024 * 1024 }
const reference = { type: 'image-ref', path: '/tmp/plot.png', alt: 'Plot' }

test('history preserves image positions without exporting tools or subagent messages', async () => {
  const body = { kind: 'message', role: 'assistant', blocks: [
    { type: 'text', text: 'Here' }, reference, { type: 'tool-result', output: 'ignore me' },
    { type: 'image-ref', url: 'https://example.org/photo' }
  ] }
  const items = [{ body }, { body, agentId: 'subagent' }, { body, shortened: true }]
  const page = { sessionId: chat.sessionId, items }
  const call = async (method, params) => {
    assert.equal(method, 'agentSession.history')
    assert.equal(params.sessionId, chat.sessionId)
    return { ok: true, result: { ok: true, page } }
  }
  const { imageRows } = await handle({ call }, { ...chat, includeImages: true })
  assert.deepEqual(imageRows, [{
    role: 'assistant', text: 'Here\n[image]\n[image]',
    images: [{ source: '/tmp/plot.png', alt: 'Plot' }, { source: 'https://example.org/photo', alt: undefined }]
  }])
  page.sessionId = 'different'
  await assert.rejects(handle({ call }, { ...chat, includeImages: true }))
})

test('only the matching Orca runtime resolves workspace, absolute and attachment paths', async () => {
  const calls = []
  const call = async (method, params) => {
    calls.push([method, params])
    return { ok: true, result: { isImage: true, content: 'AQID' } }
  }
  const paths = ['figures/chart.jpg', '/tmp/plot.png', 'C:\\Work\\render.png', '/data/agent-session-attachments/id/upload.png']
  for (const path of paths) {
    const reply = await handle({ call }, { ...chat, image: { ...image, path } })
    assert.equal(reply.imageData, 'AQID')
  }
  assert.deepEqual(calls, [
    ['files.readPreview', { worktree: 'id:demo', relativePath: paths[0] }],
    ['files.readChatImage', { worktree: 'id:demo', path: paths[1] }],
    ['files.readChatImage', { worktree: 'id:demo', path: paths[2] }],
    ['agentSessionAttachment.read', { path: paths[3] }]
  ])
})

test('oversized attachments are read in order and never stitched across revisions', async () => {
  const bytes = Buffer.alloc(300000, 32)
  const path = '/data/agent-session-attachments/id/large.png'
  let changed = false
  const call = async (method, params) => {
    if (method === 'agentSessionAttachment.read') return { ok: false, error: { message: 'file_too_large' } }
    assert.equal(method, 'agentSessionAttachment.readTextChunk')
    const { offset, length, expectedSnapshot } = params
    if (offset) assert.equal(expectedSnapshot, 'snapshot')
    const part = bytes.subarray(offset, offset + length)
    return { ok: true, result: {
      size: bytes.length, bytesRead: part.length, eof: offset + part.length === bytes.length,
      contentBase64: part.toString('base64'), snapshot: offset && changed ? 'new' : 'snapshot'
    } }
  }
  const read = () => handle({ call }, { ...chat, image: { ...image, path } })
  assert.equal((await read()).imageData, bytes.toString('base64'))
  changed = true
  await assert.rejects(read(), /Incomplete image/)
})

test('the helper refuses non-images, traversal and network paths', async () => {
  let reads = 0
  const call = async () => {
    reads++
    return { ok: true, result: { isImage: false, content: 'text' } }
  }
  for (const path of ['../img.png', 'https://example.org/img', '\\\\other\\img', 'text.md']) {
    await assert.rejects(handle({ call }, { ...chat, image: { ...image, path } }))
  }
  assert.equal(reads, 1)
})
