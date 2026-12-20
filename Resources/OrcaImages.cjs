'use strict'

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

module.exports = { imageRows, readImage }
