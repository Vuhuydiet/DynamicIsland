'use strict'

const test = require('node:test')
const assert = require('node:assert/strict')
const { handle } = require('../Resources/OrcaPrompts.cjs')

// The test client has no Orca installation, pairing, network or UI dependencies.
function fixture() {
  const chat = { environment: 'sample-host', sessionId: 'sample-chat' }
  const item = {
    itemId: 'question-1', revision: 3,
    body: {
      kind: 'question', question: 'Pick a theme', resolution: { state: 'pending' },
      options: [{ id: 'sky', label: 'Sky' }, { id: 'sand', label: 'Sand' }],
      freeTextQuestionId: 'theme'
    }
  }
  const page = {
    sessionId: chat.sessionId, epoch: 'epoch-a', fence: 8,
    items: [item], actionablePromptIds: [item.itemId]
  }
  const writes = []
  const runtime = {
    mutation: {
      createStructuredAgentSessionOperationId: () => 'test-operation',
      structuredAgentSessionPayloadFingerprint: ({ method }) => method
    },
    async call(method, params) {
      if (method === 'agentSession.history') {
        assert.equal(params.sessionId, chat.sessionId)
        return { ok: true, result: { ok: true, page } }
      }
      writes.push({ method, params })
      item.body.resolution = { state: 'resolved' }
      return { ok: true, result: { ok: true, value: { itemId: item.itemId, resolution: item.body.resolution } } }
    }
  }
  return {
    page, item, writes,
    read: async () => (await handle(runtime, chat)).prompt,
    submit: (target, answers) => handle(runtime, { ...chat, reply: { target, answers } })
  }
}

test('an explicit answer targets the displayed question and cannot be applied twice', async () => {
  const { read, submit, writes } = fixture()
  const { questions, target } = await read()
  assert.deepEqual(questions[0].options.map(o => o.label), ['Sky', 'Sand'])
  assert.equal(writes.length, 0)
  const answers = [{ questionId: questions[0].id, optionIds: ['sand'] }]
  assert.equal((await submit(target, answers)).status, 'accepted')
  assert.equal((await submit(target, answers)).status, 'stale')
  assert.deepEqual(writes, [{
    method: 'agentSession.respondToQuestion',
    params: {
      envelope: { sessionId: 'sample-chat', expectedRuntimeFence: 8,
                  clientOperationId: 'test-operation', payloadFingerprint: 'agentSession.respondTo:question' },
      itemId: 'question-1', expectedRevision: 3, answers
    }
  }])
})

test('a changed target, a truncated prompt or an inactive request never triggers a write', async () => {
  const { read, submit, page, item, writes } = fixture()
  const { target } = await read()
  const answers = [{ questionId: 'theme', optionIds: [], other: 'Fern' }]
  for (const change of [{ environment: 'local' }, { sessionId: 'another-chat' }, { epoch: 'epoch-b' },
                        { itemId: 'question-2' }, { revision: 4 }, { fence: 9 }, { kind: 'approval' }]) {
    assert.equal((await submit({ ...target, ...change }, answers)).status, 'stale')
  }
  item.shortened = true
  assert.equal((await submit(target, answers)).status, 'stale')
  item.shortened = false
  page.actionablePromptIds = []
  assert.equal((await submit(target, answers)).status, 'stale')
  assert.equal(writes.length, 0)
})

test('permissions expose only one-time decisions with full details', async () => {
  const { read, submit, item, writes } = fixture()
  item.body = {
    kind: 'approval', title: 'Read the sample palette?', detail: 'Read colors.json',
    resolution: { state: 'pending' },
    options: [
      { id: 'once', intent: 'allow_once', label: 'Allow once' },
      { id: 'always', intent: 'allow_always', label: 'Always allow' }
    ]
  }
  const { target, questions } = await read()
  assert.deepEqual(questions[0].options.map(o => o.id), ['once'])
  const decide = id => submit(target, [{ questionId: 'permission', optionIds: [id] }])
  assert.equal((await decide('always')).status, 'stale')
  item.body.personOnly = true
  assert.equal(await read(), null)
  item.body.personOnly = false
  assert.equal((await decide('once')).status, 'accepted')
  assert.equal(writes.length, 1)
  assert.equal(writes[0].method, 'agentSession.respondToApproval')
  assert.equal(writes[0].params.optionId, 'once')
})
