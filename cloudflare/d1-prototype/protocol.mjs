export const UUID = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/
export const OTHER = '10000000-0000-4000-8000-000000000009'
export const now = () => new Date().toISOString().replace('Z', '000Z')
export const json = (body, status = 200) =>
  Response.json(body, { status, headers: { 'Cache-Control': 'no-store' } })

export class RequestError extends Error {
  constructor(status, message) {
    super(message)
    this.status = status
  }
}

export function text(value, limit, label, { required = false } = {}) {
  if (typeof value !== 'string' || [...value.trim()].length > limit || (required && !value.trim())) {
    throw new RequestError(400, `Invalid ${label}`)
  }
  return value.trim()
}

export function utc(value, label) {
  if (value == null) return null
  if (typeof value !== 'string' || !/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,6})?Z$/.test(value) ||
      !Number.isFinite(Date.parse(value))) {
    throw new RequestError(400, `Invalid ${label}`)
  }
  const [clock, fractional = ''] = value.slice(0, -1).split('.')
  return `${clock}.${fractional.padEnd(6, '0')}Z`
}

export async function readJson(request) {
  if (!request.body) throw new RequestError(400, 'Missing request body')
  const stream = request.body.getReader()
  const decoder = new TextDecoder()
  let length = 0
  let input = ''
  while (true) {
    const { done, value } = await stream.read()
    if (done) break
    length += value.byteLength
    if (length > 256 * 1024) {
      await stream.cancel()
      throw new RequestError(413, 'Request body exceeds 256 KiB')
    }
    input += decoder.decode(value, { stream: true })
  }
  const body = JSON.parse(input + decoder.decode())
  if (!body || Array.isArray(body) || typeof body !== 'object') {
    throw new RequestError(400, 'Expected a JSON object')
  }
  return body
}

export function supabaseHeaders(env, token, extra = {}) {
  return { apikey: env.SUPABASE_PUBLISHABLE_KEY, Authorization: `Bearer ${token}`, ...extra }
}
