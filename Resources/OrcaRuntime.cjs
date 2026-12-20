'use strict'

// One-shot requests for the prompt and image details that "agent read" omits.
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

const { isAbsolute, win32 } = require('node:path')

// Mirror agent.read's text projection so an image can only replace the
// matching [image] in the same role's message. Never expose tool output.
function imageRows(page) {
  const rows = []
  for (const { body, agentId, shortened } of page.items) {
    if (agentId != null || shortened || body?.kind !== 'message' ||
        !['user', 'assistant'].includes(body.role) || !Array.isArray(body.blocks)) continue
    const images = []
    const text = body.blocks.map(block => {
      if (block.type === 'text') return block.text
      if (block.type !== 'image-ref') return ''
      images.push({ source: block.path || block.url || '', alt: block.alt })
      return '[image]'
    }).filter(Boolean).join('\n').trim()
    if (images.length) rows.push({ role: body.role, text, images })
  }
  return rows
}

// Orca serves large stored attachments in ranges pinned to one snapshot.
// Full ranges are divisible by three so their base64 can be joined directly.
async function readRanges(call, path, maxBytes) {
  const length = Math.floor(256 * 1024 / 3) * 3
  let offset = 0
  let snapshot, size
  const chunks = []
  do {
    const response = await call('agentSessionAttachment.readTextChunk',
      { path, offset, length, expectedSnapshot: snapshot })
    const part = response.result
    if (!response.ok || !part?.snapshot || !Number.isSafeInteger(part.size) ||
        part.size < 1 || part.size > maxBytes) throw Error('Image unavailable')
    snapshot ??= part.snapshot
    size ??= part.size
    const count = Math.min(length, size - offset)
    if (part.snapshot !== snapshot || part.size !== size || part.bytesRead !== count ||
        part.contentBase64?.length !== 4 * Math.ceil(count / 3) ||
        part.eof !== (offset + count === size)) throw Error('Incomplete image')
    chunks.push(part.contentBase64)
    offset += count
  } while (offset < size)
  return chunks.join('')
}

async function readImage(call, { path, worktreeId, maxBytes }) {
  if (typeof path !== 'string' || !path || path.length > 4096 || path.includes('\0') ||
      !Number.isSafeInteger(maxBytes) || maxBytes <= 0) throw Error('Invalid image request')
  const segments = path.split(/[\\/]/)
  const absolute = isAbsolute(path) || win32.isAbsolute(path)
  if (segments.includes('..') || /^(?:[a-z]+:)?[\\/]{2}/i.test(path)) throw Error('Invalid image path')
  const stored = absolute && segments.includes('agent-session-attachments')
  if (!stored && !worktreeId) throw Error('Missing workspace')
  const worktree = 'id:' + worktreeId
  let result
  try {
    const response = stored ? await call('agentSessionAttachment.read', { path })
      : absolute ? await call('files.readChatImage', { worktree, path })
        : await call('files.readPreview', { worktree, relativePath: path })
    if (!response.ok) throw Error(response.error?.message || 'Image unavailable')
    result = response.result
  } catch (error) {
    if (stored && (error.code === 'file_too_large' || error.message === 'file_too_large')) {
      return { imageData: await readRanges(call, path, maxBytes) }
    }
    throw error
  }
  if (result?.isImage !== true || !result.content || result.truncated ||
      result.content.length > 4 * Math.ceil(maxBytes / 3)) throw Error('No image preview')
  return { imageData: result.content }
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
