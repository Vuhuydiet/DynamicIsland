'use strict'

// One-shot requests for the prompt and image details that "agent read" omits.
const { imageRows, readImage } = require('./OrcaImages.cjs')
const { join } = require('node:path')
const { createRequire } = require('node:module')
const { randomUUID } = require('node:crypto')
const { isDeepStrictEqual } = require('node:util')

async function connect(environment) {
  const root = join(process.execPath, '../../Resources/app.asar.unpacked/out')
  const orca = createRequire(join(root, 'cli-entry.cjs'))
  const { RuntimeClient } = orca('./cli/runtime/client')
  const mutation = orca('./shared/agent-session/lifecycle/operations/structured-agent-session-mutation')
  const local = environment === 'local'
  const client = new RuntimeClient(undefined, undefined, null, local ? null : environment)
  if (local) return { call: client.call.bind(client), mutation }

  // Use Orca's saved pairing, compatibility checks and WSL routing. Its CLI
  // advertises structured chat support for agent.read but not for history.
  const runtime = orca('./shared/agent-session/capabilities/agent-session-runtime-capabilities')
  const surface = orca('./shared/agent-session/capabilities/structured-agent-session-surface-capabilities')
  const { CLI_CLIENT_CAPABILITIES } = orca('./cli/runtime/connection/websocket-transport')
  const { sendRemoteRuntimeRequestOnSocket } = orca('./shared/remote-runtime/requests/remote-runtime-request-socket')
  const { readRuntimeRpcStagedReply } = orca('./shared/remote-runtime/requests/runtime-rpc-staged-reply-read')
  const { RUNTIME_RPC_READ_STAGED_REPLY_METHOD } = orca('./shared/remote-runtime/rpc/runtime-rpc-staged-reply')
  const capabilities = [...CLI_CLIENT_CAPABILITIES,
    runtime.STRUCTURED_AGENT_SESSION_RUNTIME_CAPABILITY,
    runtime.CLAUDE_STRUCTURED_AGENT_SESSION_RUNTIME_CAPABILITY,
    surface.STRUCTURED_AGENT_SESSION_REGISTERED_AGENTS_RUNTIME_CAPABILITY,
    surface.PI_STRUCTURED_DIALOGS_RUNTIME_CAPABILITY]
  if (capabilities.some(c => typeof c !== 'string')) throw Error('Unsupported runtime')
  async function request(conn, method, params, timeout, validate, envelope, select, signal) {
    const send = sendRemoteRuntimeRequestOnSocket
    const reply = await send(conn, method, params, timeout, envelope, validate, signal, capabilities, select)
    return readRuntimeRpcStagedReply(reply, part =>
      send(conn, RUNTIME_RPC_READ_STAGED_REPLY_METHOD, part, timeout, undefined, undefined, signal, capabilities))
  }
  const transport = {
    sendWebSocketRequestWithStatusPreflight: request,
    sendWebSocketRequest: (conn, method, params, timeout, envelope, signal) =>
      request(conn, method, params, timeout, undefined, envelope, undefined, signal)
  }
  const gate = await client.getRemoteCompat()
  const connection = await client.resolveRemote()
  const call = (method, params) => gate.send({
    transport, connection, method, params, timeoutMs: client.requestTimeoutMs, relayedStatusProbe: true
  })
  return { call, mutation }
}

function questionsFor(body) {
  if (body.kind === 'question') {
    return body.questions ?? [{
      id: body.freeTextQuestionId ?? 'q1', question: body.question, multiSelect: false,
      options: body.options, freeTextQuestionId: body.freeTextQuestionId, freeTextInput: body.freeTextInput
    }]
  }
  // Keep persistent grants and specialized approval flows in Orca.
  if (body.kind !== 'approval' || body.personOnly || body.subject || body.matchedAskRule ||
      !body.detail?.trim()) return []
  const options = body.options.filter(o => ['allow_once', 'reject_once'].includes(o.intent))
  if (!options.length) return []
  const details = [body.toolName, body.description, body.decisionReason, body.blockedPath, body.detail]
  return [{ id: 'permission', question: body.title, detail: details.filter(Boolean).join('\n'),
            options, multiSelect: false }]
}

function current(page, environment, sessionId) {
  if (!Number.isSafeInteger(page.fence) || page.fence < 1 || !page.epoch ||
      !Array.isArray(page.actionablePromptIds)) return null
  for (const item of page.items) {
    if (!page.actionablePromptIds.includes(item.itemId) || item.shortened ||
        item.body?.resolution?.state !== 'pending') continue
    const questions = questionsFor(item.body)
    if (questions.length) {
      const target = { environment, sessionId, epoch: page.epoch, fence: page.fence,
                       itemId: item.itemId, revision: item.revision, kind: item.body.kind }
      return { target, questions }
    }
  }
  return null
}

async function handle({ call, mutation }, { environment, sessionId, reply, includeImages, image }) {
  if (image) return readImage(call, image)
  const history = await call('agentSession.history', {
    sessionId, direction: 'tail', limit: includeImages ? 100 : 40
  })
  const page = history.result?.page
  if (!history.ok || !history.result?.ok || page?.sessionId !== sessionId) throw Error('No matching session')
  const prompt = current(page, environment, sessionId)
  if (!reply) return { prompt, imageRows: includeImages ? imageRows(page) : undefined }
  if (!prompt || !isDeepStrictEqual(prompt.target, reply.target)) return { status: 'stale' }
  const { itemId, revision, fence, kind } = prompt.target
  const fields = { itemId, expectedRevision: revision }
  if (kind === 'approval') {
    const choice = reply.answers[0]?.optionIds
    if (choice?.length !== 1 || !prompt.questions[0].options.some(o => o.id === choice[0])) {
      return { status: 'stale' }
    }
    fields.optionId = choice[0]
  } else {
    fields.answers = reply.answers
  }
  const envelope = {
    sessionId,
    expectedRuntimeFence: fence,
    clientOperationId: mutation.createStructuredAgentSessionOperationId(randomUUID),
    payloadFingerprint: mutation.structuredAgentSessionPayloadFingerprint({
      method: 'agentSession.respondTo:' + kind, sessionId, fields
    })
  }
  const method = kind === 'approval' ? 'agentSession.respondToApproval' : 'agentSession.respondToQuestion'
  const response = await call(method, { envelope, ...fields })
  const result = response.result
  if (response.ok && result?.ok && result.value?.itemId === itemId &&
      result.value.resolution?.state === 'resolved') return { status: 'accepted' }
  if (result?.refusal && result.refusal.code !== 'agent_session_operation_unknown') return { status: 'rejected' }
  return { status: 'unconfirmed' }
}

if (require.main === module) {
  const input = JSON.parse(require('node:fs').readFileSync(0, 'utf8'))
  connect(input.environment).then(client => handle(client, input))
    .then(result => process.stdout.write(JSON.stringify({ ok: true, result })))
    .catch(() => { process.exitCode = 1 })
}
module.exports = { handle }
